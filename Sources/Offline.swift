import AVKit
import SwiftUI

// Offline: a film or game shrunk on the PC (1080p HEVC, ~2 GB an hour, stereo; HDR turned to SDR) and kept on
// the iPhone to watch with no connection. The PC makes the copy (GET /offline/make, /offline/status), the phone
// downloads it (/offline/file/<id>.mp4) over the home network. Apple TV has no offline use, so it shows nothing.

enum CopyQuality: String, Codable, CaseIterable, Identifiable {
    case compact = "720p", high = "1080p", ultra = "2160p"
    var id: String { rawValue }
    var label: String { self == .ultra ? "4K" : rawValue }
    func estimate(_ seconds: Double) -> String {
        let rate = self == .compact ? 2360 : self == .high ? 4660 : 14160
        return seconds > 0 ? " · about " + sizeLabel(Int64(seconds * Double(rate) * 125)) : ""
    }
}

struct OfflineItem: Codable, Identifiable, Hashable {
    let id: String
    let title: String
    let subtitle: String?
    let duration: Double
    var bytes: Int64
    let savedAt: Date
    var hasPoster: Bool
    /// A TV episode: its show and number (downloads from 2026-11-29), for Up next and the next downloads.
    var episodeOf: OfflineEpisode? = nil
    /// Played to its end on this iPhone: removed a day later (OfflineStore.sweep) unless kept or played again.
    var finishedAt: Date? = nil
    var keep: Bool? = nil
    var quality: CopyQuality? = nil
}

/// Which show and episode a download is (HolyArrs' title id when known).
struct OfflineEpisode: Codable, Hashable {
    let show: String
    let titleId: Int?
    let season: Int
    let episode: Int
    var code: String { "S\(season) E\(episode)" }
}

@MainActor
final class OfflineStore: NSObject, ObservableObject, URLSessionDownloadDelegate {
    static let shared = OfflineStore()
    static let sessionID = "tv.holyarrs.offline"

    enum Phase: Equatable {
        case preparing(Double), downloading(Double), failed(String)
    }

    /// One download, carried in the task's description so it survives the app being closed (background session).
    struct Job: Codable, Hashable {
        let id: String
        let title: String
        let subtitle: String?
        let duration: Double
        var quality: CopyQuality? = nil
        var nonce: UUID? = nil
        var bytes: Int64? = nil
        var poster: String? = nil
        var episodeOf: OfflineEpisode? = nil
    }

    @Published private(set) var items: [OfflineItem] = []
    @Published private(set) var phases: [String: Phase] = [:]
    /// Set by the app delegate when iOS wakes the app for finished background downloads; called once handled.
    var backgroundDone: (() -> Void)?

    private let folder: URL
    private var session: URLSession!
    // If the system transfer service rejects a job before it even opens a connection,
    // the active app can still fetch the prepared file once. Keep the same Wi-Fi policy.
    private lazy var foreground: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.allowsCellularAccess = false
        config.timeoutIntervalForResource = 6 * 3600
        return URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }()
    private var preparing: [String: UUID] = [:]

    override init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        folder = base.appendingPathComponent("Offline", isDirectory: true)
        super.init()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Not backed up to iCloud: these are copies the PC can make again.
        var f = folder
        var rv = URLResourceValues()
        rv.isExcludedFromBackup = true
        try? f.setResourceValues(rv)
        #if os(iOS)
        // A background session: the download carries on with the phone locked or the app closed, and iOS wakes
        // the app when it's done (2026-11-22; before, leaving the app mid-download lost a multi-GB download).
        let c = URLSessionConfiguration.background(withIdentifier: Self.sessionID)
        c.sessionSendsLaunchEvents = true
        c.isDiscretionary = false
        c.allowsCellularAccess = false
        #else
        let c = URLSessionConfiguration.default
        #endif
        c.timeoutIntervalForResource = 6 * 3600
        session = URLSession(configuration: c, delegate: self, delegateQueue: .main)
        load()
        // Downloads still running from before the app was last closed: show their progress again.
        session.getAllTasks { tasks in
            let running = tasks.compactMap { t in Self.job(t).map { ($0, t.progress.fractionCompleted) } }
            Task { @MainActor in for (job, p) in running where OfflineStore.shared.active(job) { OfflineStore.shared.phases[job.id] = .downloading(p) } }
        }
    }

    func file(_ id: String) -> URL { folder.appendingPathComponent("\(id).mp4") }
    func poster(_ id: String) -> URL { folder.appendingPathComponent("\(id).jpg") }
    private func resumeData(_ id: String) -> URL { folder.appendingPathComponent("\(id).resume") }
    private var index: URL { folder.appendingPathComponent("index.json") }

    func has(_ id: String) -> Bool { items.contains { $0.id == id } }

    private func load() {
        guard let d = try? Data(contentsOf: index), let list = try? JSONDecoder().decode([OfflineItem].self, from: d) else { return }
        items = list.filter { FileManager.default.fileExists(atPath: file($0.id).path) }
    }

    private func save() {
        if let d = try? JSONEncoder().encode(items) { try? d.write(to: index, options: .atomic) }
    }

    // Asked-for downloads not finished yet. Kept across launches: the PC goes on making a copy while the app is
    // closed, and the download starts (or picks up where it stopped) the next time the app is open at home.
    private var wanted: [Job] {
        get { (UserDefaults.standard.data(forKey: "offline.wanted")).flatMap { try? JSONDecoder().decode([Job].self, from: $0) } ?? [] }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "offline.wanted") }
    }

    var queue: [Job] { wanted }
    private func active(_ job: Job) -> Bool { wanted.contains { $0.id == job.id && $0.nonce == job.nonce } }

    private func forget(_ id: String) { wanted = wanted.filter { $0.id != id } }

    /// Asks the PC for the copy, waits while it is made, then downloads it.
    func download(_ film: RTXFilm, title: String, subtitle: String?, rtx: URL?, episodeOf: OfflineEpisode? = nil, quality: CopyQuality = .high) async {
        guard preparing[film.id] == nil else { return }
        if case .downloading = phases[film.id] { return }
        if let old = wanted.first(where: { $0.id == film.id }), (old.quality ?? .high) == quality {
            Task { await fetch(old, rtx: rtx) }
            return
        }
        try? FileManager.default.removeItem(at: resumeData(film.id))
        let job = Job(id: film.id, title: title, subtitle: subtitle, duration: film.duration, quality: quality, nonce: UUID(), poster: film.poster,
                      episodeOf: episodeOf)
        wanted = wanted.filter { $0.id != job.id } + [job]
        phases[film.id] = .preparing(0)
        Task { await fetch(job, rtx: rtx) }
    }

    /// Picks up every asked-for download that isn't running (app opened again, back on the home network).
    func resumeWanted(rtx: URL?) async {
        guard rtx != nil, !wanted.isEmpty, !Away.shared.active else { return }
        let running = await session.allTasks.compactMap { Self.job($0) }
        for job in wanted {
            if running.contains(where: { $0.id == job.id && $0.nonce == job.nonce }) { continue }
            if case .downloading = phases[job.id] { continue }
            Task { await fetch(job, rtx: rtx) }
        }
    }

    func fetch(_ requested: Job, rtx: URL?) async {
        var job = requested
        guard active(job), preparing[job.id] == nil else { return }
        guard let rtx, !Away.shared.active else {
            phases[job.id] = .failed("Waiting for home Wi-Fi.")
            return
        }
        if case .downloading = phases[job.id] { return }
        let poll = UUID()
        preparing[job.id] = poll
        defer { if preparing[job.id] == poll { preparing[job.id] = nil } }
        // A download that stopped part-way (network dropped): carry on from where it was.
        if let data = try? Data(contentsOf: resumeData(job.id)) {
            try? FileManager.default.removeItem(at: resumeData(job.id))
            let task = session.downloadTask(withResumeData: data)
            task.taskDescription = Self.describe(job)
            phases[job.id] = .downloading(0)
            task.resume()
            return
        }
        phases[job.id] = .preparing(0)
        let api = RTXAPI(base: rtx)
        let quality = job.quality ?? .high
        let q = [URLQueryItem(name: "id", value: job.id), URLQueryItem(name: "quality", value: quality.rawValue)]
        do {
            var st = try await api.get("offline/make", q)
            guard active(job) else { return }
            while st["state"].string != "ready" {
                if st["state"].string == "failed" { throw OfflineError(st["error"].string ?? "The PC couldn't make the copy.") }
                if st["state"].string == "none" { throw OfflineError("The PC dropped the copy. Try again.") }
                phases[job.id] = .preparing(st["progress"].double ?? 0)
                try await Task.sleep(nanoseconds: 3_000_000_000)
                guard active(job), !Away.shared.active else { throw CancellationError() }
                st = try await api.get("offline/status", q)
                guard active(job) else { return }
            }
            guard (st["quality"].string ?? "1080p") == quality.rawValue else {
                throw OfflineError("Update the PC server to use this quality.")
            }
            job.bytes = st["bytes"].int.map { Int64($0) }
            if let bytes = job.bytes,
               let capacity = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity,
               Int64(capacity) < bytes + 100_000_000 {
                throw OfflineError("Free up space on this iPhone. The current copy is safe.")
            }
            if let p = job.poster, let u = URL(string: p, relativeTo: rtx), let r = try? await URLSession.shared.data(from: u) {
                guard active(job) else { return }
                try? r.0.write(to: poster(job.id))
            }
            guard active(job), !Away.shared.active else { throw CancellationError() }
            phases[job.id] = .downloading(0)
            let suffix = quality == .high ? "" : "-" + quality.rawValue
            let task = session.downloadTask(with: rtx.appendingPathComponent("offline/file/\(job.id)\(suffix).mp4"))
            task.taskDescription = Self.describe(job)
            task.resume()
        } catch is CancellationError {
            guard active(job) else { return }
            phases[job.id] = nil  // the app went away while the PC was making it: carries on next time
        } catch {
            guard active(job) else { return }
            phases[job.id] = .failed((error as? OfflineError)?.text ?? "Couldn't reach the PC: \(error.localizedDescription)")
        }
    }

    func isFailed(_ id: String) -> Bool { if case .failed = phases[id] { return true }; return false }

    func cancel(_ id: String) {
        preparing[id] = nil
        let nonce = wanted.first { $0.id == id }?.nonce
        forget(id)
        for transport in [session!, foreground] {
            transport.getAllTasks { tasks in
                tasks.filter { Self.job($0)?.id == id && Self.job($0)?.nonce == nonce }.forEach { $0.cancel() }
            }
        }
        try? FileManager.default.removeItem(at: resumeData(id))
        phases[id] = nil
    }

    func remove(_ id: String) {
        cancel(id)
        try? FileManager.default.removeItem(at: file(id))
        try? FileManager.default.removeItem(at: poster(id))
        try? FileManager.default.removeItem(at: resumeData(id))
        items.removeAll { $0.id == id }
        phases[id] = nil
        forget(id)
        save()
    }

    var totalBytes: Int64 { items.reduce(0) { $0 + $1.bytes } }

    // Episodes roll forward on the iPhone (Luke, 2026-11-29): one played to its end is removed a day later (unless
    // kept, or played again), and the next two of the show come down while at home.
    static let ahead = 2

    func item(_ id: String) -> OfflineItem? { items.first { $0.id == id } }

    private func update(_ id: String, _ change: (inout OfflineItem) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[i])
        save()
    }

    /// A downloaded episode played to its end here.
    func finished(_ id: String) {
        update(id) { if $0.episodeOf != nil && $0.keep != true { $0.finishedAt = Date() } }
    }

    /// Playing it again keeps it (the day's countdown stops).
    func started(_ id: String) { if item(id)?.finishedAt != nil { update(id) { $0.finishedAt = nil } } }

    func keep(_ id: String) { update(id) { $0.keep = true; $0.finishedAt = nil } }

    /// Removes episodes finished more than a day ago (not kept). Returns what it removed.
    @discardableResult func sweep(now: Date = Date()) -> [String] {
        let old = items.filter { EpisodeOrder.expired(finishedAt: $0.finishedAt, keep: $0.keep, now: now) }
        for i in old { remove(i.id) }
        return old.map(\.id)
    }

    /// The downloaded episode straight after `id` on this iPhone (same show), for Up next with no connection.
    func nextLocal(after id: String) -> OfflineItem? {
        guard let cur = item(id)?.episodeOf else { return nil }
        return items.first { i in
            guard let e = i.episodeOf, e.show == cur.show else { return false }
            return UpNext.follows((cur.season, cur.episode), (e.season, e.episode))
        }
    }

    /// The next `ahead` episodes after `film` (the PC's list), asked for here if not yet on the iPhone. At home
    /// only: a multi-GB download over the phone's data plan is never started by itself.
    func downloadAhead(after film: RTXFilm, of ep: OfflineEpisode, rtx: RTXServer) async {
        guard !Away.shared.active, let titleId = ep.titleId, rtx.base != nil else { return }
        let eps = await rtx.show(titleId: titleId)
        var cur = film.id
        var queued = 0
        while queued < Self.ahead, let next = UpNext.after(cur, in: eps) {
            cur = next.id
            queued += 1
            if has(next.id) { continue }
            if case .downloading = phases[next.id] { continue }
            if case .preparing = phases[next.id] { continue }
            await download(next.film, title: "\(ep.show) \(next.code)", subtitle: next.name, rtx: rtx.base,
                           episodeOf: OfflineEpisode(show: ep.show, titleId: titleId, season: next.season, episode: next.episode))
        }
    }

    nonisolated private static func describe(_ job: Job) -> String {
        String(data: (try? JSONEncoder().encode(job)) ?? Data(), encoding: .utf8) ?? ""
    }

    nonisolated private static func job(_ task: URLSessionTask) -> Job? {
        task.taskDescription.flatMap { $0.data(using: .utf8) }.flatMap { try? JSONDecoder().decode(Job.self, from: $0) }
    }

    // MARK: URLSessionDownloadDelegate (delegate queue is main)

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                                totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let p = totalBytesExpectedToWrite > 0 ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) : 0
        guard let job = Self.job(downloadTask) else { return }
        MainActor.assumeIsolated { if active(job) { phases[job.id] = .downloading(p) } }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The temporary file goes away when this returns: move it first.
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        try? FileManager.default.moveItem(at: location, to: tmp)
        let code = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        guard let job = Self.job(downloadTask) else { try? FileManager.default.removeItem(at: tmp); return }
        MainActor.assumeIsolated {
            defer { try? FileManager.default.removeItem(at: tmp) }
            guard active(job) else { return }
            let size = (try? FileManager.default.attributesOfItem(atPath: tmp.path)[.size] as? Int64) ?? 0
            guard (code == 200 || code == 206), size > 0, job.bytes == nil || job.bytes == size else {
                phases[job.id] = .failed("Incomplete copy. Try again on home Wi-Fi.")
                return
            }
            let dest = file(job.id)
            let previous = item(job.id)
            do {
                if FileManager.default.fileExists(atPath: dest.path) {
                    _ = try FileManager.default.replaceItemAt(dest, withItemAt: tmp)
                } else {
                    try FileManager.default.moveItem(at: tmp, to: dest)
                }
                items.removeAll { $0.id == job.id }
                items.insert(OfflineItem(id: job.id, title: job.title, subtitle: job.subtitle, duration: job.duration, bytes: size,
                                         savedAt: Date(), hasPoster: FileManager.default.fileExists(atPath: poster(job.id).path),
                                         episodeOf: job.episodeOf, finishedAt: previous?.finishedAt,
                                         keep: previous?.keep, quality: job.quality), at: 0)
                phases[job.id] = nil
                forget(job.id)
                save()
            } catch {
                phases[job.id] = .failed("Couldn't save it: \(error.localizedDescription)")
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let job = Self.job(task) else { return }
        let resume = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        let cancelled = (error as NSError).code == NSURLErrorCancelled && resume == nil
        MainActor.assumeIsolated {
            guard active(job), !cancelled else { return }
            #if os(iOS)
            // Only the background session can trigger this fallback. Don't replay a partial
            // transfer or a server rejection, and never switch to cellular or an Away URL.
            if session === self.session, resume == nil, task.response == nil, task.countOfBytesReceived == 0,
               UIApplication.shared.applicationState == .active, !Away.shared.active,
               let url = task.originalRequest?.url {
                let retry = foreground.downloadTask(with: url)
                retry.taskDescription = Self.describe(job)
                phases[job.id] = .downloading(0)
                retry.resume()
                return
            }
            #endif
            if let resume {
                wanted = wanted.map { $0.id == job.id ? job : $0 }
                try? resume.write(to: resumeData(job.id))
                phases[job.id] = .failed("Paused part-way. It carries on by itself next time the app is open at home.")
            } else {
                phases[job.id] = .failed("The download stopped: \(error.localizedDescription) (\((error as NSError).code)). Try again on home Wi-Fi.")
            }
        }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        MainActor.assumeIsolated {
            backgroundDone?()
            backgroundDone = nil
        }
    }
}

struct OfflineError: Error {
    let text: String
    init(_ t: String) { text = t }
}

func sizeLabel(_ bytes: Int64) -> String {
    bytes >= 1 << 30 ? String(format: "%.1f GB", Double(bytes) / Double(1 << 30)) : String(format: "%.0f MB", Double(bytes) / Double(1 << 20))
}

/// "Download" on a movie or game page (iPhone only), with its progress, or "Downloaded".
struct OfflineButton: View {
    let film: RTXFilm
    let title: String
    var subtitle: String? = nil
    /// A TV episode (rolls forward on the iPhone: OfflineStore.finished / downloadAhead).
    var episodeOf: OfflineEpisode? = nil
    @EnvironmentObject private var rtx: RTXServer
    @ObservedObject private var store = OfflineStore.shared
    @State private var confirmRemove = false

    var body: some View {
        if !Device.isTV {
            VStack(alignment: .leading, spacing: 4) {
                if store.has(film.id) {
                    Button { confirmRemove = true } label: { Label("Downloaded", systemImage: "checkmark.circle.fill") }
                        .confirmationDialog("Remove the download?", isPresented: $confirmRemove) {
                            Button("Remove from this iPhone", role: .destructive) { store.remove(film.id) }
                        }
                } else {
                    switch store.phases[film.id] {
                    case let .preparing(p):
                        Label("PC is preparing it, \(Int(p * 100))%", systemImage: "hourglass")
                    case let .downloading(p):
                        Label("Downloading, \(Int(p * 100))%", systemImage: "arrow.down.circle")
                    case let .failed(why):
                        Button {
                            Task {
                                if let job = store.queue.first(where: { $0.id == film.id }) {
                                    await store.fetch(job, rtx: rtx.base)
                                }
                            }
                        } label: {
                            Label("Download again", systemImage: "arrow.down.circle")
                        }
                        Text(why).font(.caption).foregroundStyle(Theme.dim)
                    case nil:
                        DownloadMenu(film: film, title: title, subtitle: subtitle, episodeOf: episodeOf)
                        Text("Choose a quality to save for offline playback.").font(.caption).foregroundStyle(Theme.dim)
                    }
                }
            }
            .font(.system(size: F(28), weight: .semibold))
        }
    }

}

struct DownloadMenu: View {
    let film: RTXFilm
    let title: String
    var subtitle: String? = nil
    var episodeOf: OfflineEpisode? = nil
    var replacing = false
    @EnvironmentObject private var rtx: RTXServer
    var body: some View {
        #if os(iOS)
        Menu {
            ForEach(CopyQuality.allCases.filter { $0 != .ultra || film.canDownloadUHD }) { quality in
                Button(quality.label + quality.estimate(film.duration)) {
                    Task {
                        await OfflineStore.shared.download(film, title: title, subtitle: subtitle, rtx: rtx.base,
                                                           episodeOf: episodeOf, quality: quality)
                    }
                }
            }
        } label: {
            Label(replacing ? "Change quality" : "Download", systemImage: "arrow.down.circle")
        }
        #else
        EmptyView()
        #endif
    }
}

extension View {
    /// iPhone list rows with two buttons: each keeps its own tap (a plain list row fires every button in it).
    @ViewBuilder func phoneBorderless() -> some View {
        #if os(iOS)
        buttonStyle(.borderless)
        #else
        self
        #endif
    }
}

/// An episode row's download control (iPhone): an arrow to start, the PC's and the phone's progress while it
/// comes, a check once it's here (press again to remove). Same copies as OfflineButton.
struct OfflineIcon: View {
    let film: RTXFilm
    let title: String
    var subtitle: String? = nil
    /// A TV episode (rolls forward on the iPhone: OfflineStore.finished / downloadAhead).
    var episodeOf: OfflineEpisode? = nil
    @EnvironmentObject private var rtx: RTXServer
    @ObservedObject private var store = OfflineStore.shared
    @State private var confirmRemove = false

    var body: some View {
        if !Device.isTV {
            Group {
                if store.has(film.id) {
                    Button { confirmRemove = true } label: { Image(systemName: "checkmark.circle.fill") }
                        .accessibilityLabel("Downloaded: \(title)")
                        .confirmationDialog("Remove the download?", isPresented: $confirmRemove) {
                            Button("Remove from this iPhone", role: .destructive) { store.remove(film.id) }
                        }
                } else {
                    switch store.phases[film.id] {
                    case let .preparing(p), let .downloading(p):
                        ZStack {
                            Circle().stroke(Color.white.opacity(0.2), lineWidth: 3)
                            Circle().trim(from: 0, to: max(0.05, p)).stroke(Theme.accent, lineWidth: 3).rotationEffect(.degrees(-90))
                        }
                        .frame(width: 22, height: 22)
                        .accessibilityLabel("Downloading \(title), \(Int(p * 100))%")
                    default:
                        Button { Task { await store.download(film, title: title, subtitle: subtitle, rtx: rtx.base, episodeOf: episodeOf) } } label: {
                            Image(systemName: "arrow.down.circle")
                        }
                        .accessibilityLabel("Download \(title)")
                    }
                }
            }
            .font(.system(size: 22, weight: .semibold))
            .foregroundStyle(Theme.accent)
            .buttonStyle(.borderless)  // its own tap inside a list row that plays
            .frame(width: 44, height: 44)
        }
    }
}

#if os(iOS)
/// What's on this iPhone to watch with no connection.
struct OfflineView: View {
    var offlineBanner = false
    var retry: (() -> Void)? = nil
    @ObservedObject private var store = OfflineStore.shared
    @State private var playing: PlayRequest?
    @EnvironmentObject private var rtx: RTXServer
    var embedded = false

    var body: some View {
        List {
            if !store.queue.isEmpty {
                Section("In progress") {
                    ForEach(store.queue, id: \.id) { job in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(job.title).font(.headline)
                            Text((job.quality ?? .high).label).font(.caption)
                            switch store.phases[job.id] {
                            case .preparing(let pct): ProgressView("Preparing on PC", value: pct)
                            case .downloading(let pct): ProgressView("Saving to iPhone", value: pct)
                            case .failed(let why):
                                Text(why).font(.caption)
                                Button("Retry") { Task { await store.fetch(job, rtx: rtx.base) } }
                            case nil: Text("Waiting for home Wi-Fi").font(.caption)
                            }
                            Button("Cancel download", role: .destructive) { store.cancel(job.id) }
                        }.buttonStyle(.borderless)
                    }
                }
            }
            if offlineBanner {
                Section {
                    Text("Can't reach home right now. Here's what's downloaded on this iPhone.")
                    if let retry { Button("Try again", action: retry) }
                }
            }
            if store.items.isEmpty && store.queue.isEmpty {
                Text("Nothing downloaded yet. On a movie or game page at home, tap Download.").foregroundStyle(.secondary)
            }
            ForEach(store.items) { item in
                Button { playing = PlayRequest(local: store.file(item.id), item: item) } label: {
                    HStack(spacing: 14) {
                        Group {
                            if item.hasPoster, let img = UIImage(contentsOfFile: store.poster(item.id).path) {
                                Image(uiImage: img).resizable().scaledToFill()
                            } else {
                                Color.white.opacity(0.1).overlay(Image(systemName: "film"))
                            }
                        }
                        .frame(width: 60, height: 90).clipShape(RoundedRectangle(cornerRadius: 6))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.title).font(.headline)
                            Text([item.subtitle, (item.quality ?? .high).label, sizeLabel(item.bytes), Resume.position(item.id).map { "left at \(Resume.label($0))" }]
                                    .compactMap { $0 }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                            if item.finishedAt != nil {
                                Text("Watched: leaves this iPhone tomorrow. Swipe left to keep it.").font(.caption).foregroundStyle(Theme.accent)
                            }
                        }
                    }
                }
                .contextMenu {
                    if let film = rtx.film(id: item.id) {
                        DownloadMenu(film: film, title: item.title, subtitle: item.subtitle, episodeOf: item.episodeOf, replacing: true)
                    }
                    Button("Remove from iPhone", role: .destructive) { store.remove(item.id) }
                }
                .swipeActions {
                    Button("Remove", role: .destructive) { store.remove(item.id) }
                    if item.finishedAt != nil { Button("Keep") { store.keep(item.id) }.tint(Theme.accent) }
                }
            }
            if !store.items.isEmpty {
                Text("\(sizeLabel(store.totalBytes)) on this iPhone. Hold a title for quality options.").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle(embedded ? "Downloads" : "Downloaded")
        .fullScreenCover(item: $playing) { PlayerScreen(request: $0) }
    }
}
#endif
