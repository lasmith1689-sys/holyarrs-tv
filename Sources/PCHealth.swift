import SwiftUI
#if os(iOS)
import BackgroundTasks
import UserNotifications
#endif

/// The PC's watchdog (rtx-upscale-stream src/health.py, every 10 minutes), read from GET /health (2026-11-28):
/// * Home: a "Needs attention" card while something is wrong (server, HolyArrs, SABnzbd, Sportarr down, downloads
///   stuck, a drive filling up, last night's backup); subscriptions keep their own card. Never over playback.
/// * Settings: everything the watchdog sees, each screen's Afterglow build, and "a newer build is in TestFlight".
/// * iPhone: notifications for the watchdog's alerts (a problem starting, every 12 hours while it lasts, fixed),
///   checked in the background (iOS decides when: minutes to a couple of hours) and never posted while the app is
///   open (Home shows it then). Luke, 2026-11-28: no other app to install.
/// Each request names this screen (device, name, build), so the watchdog lists screens by name, not address.
struct HealthProblem: Identifiable, Hashable {
    let id: String
    let level: String  // critical, warning, info
    let title: String
    let detail: String

    init?(_ j: JSON) {
        guard let id = j["id"].string, let title = j["title"].string else { return nil }
        self.id = id
        level = j["level"].string ?? "info"
        self.title = title
        detail = j["detail"].string ?? ""
    }
}

struct HealthScreen: Identifiable, Hashable {
    let id: String
    let label: String
    let build: Int
    let behind: Bool
}

@MainActor
final class PCHealth: ObservableObject {
    static let shared = PCHealth()
    @Published private(set) var problems: [HealthProblem] = []
    @Published private(set) var screens: [HealthScreen] = []
    @Published private(set) var newestBuild: Int?
    @Published private(set) var checkedAt: Date?
    @Published private(set) var stale = false

    nonisolated static var thisBuild: Int {
        Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0
    }

    /// The newest build some screen of this house runs, when this one is older.
    var updateAvailable: Int? {
        guard let n = newestBuild, n > PCHealth.thisBuild else { return nil }
        return n
    }

    /// For Home: what needs doing (subscriptions have their own card there; old builds are for Settings).
    var attention: [HealthProblem] {
        // upgrades-ask: Home's own card asks with Allow and No (UpgradeAsk.swift)
        problems.filter { ($0.level == "critical" || $0.level == "warning") && !$0.id.hasPrefix("sub-") && $0.id != "upgrades-ask" }
    }

    /// This screen's name for the watchdog.
    static func query() -> [URLQueryItem] {
        var q = [URLQueryItem(name: "build", value: String(thisBuild))]
        #if canImport(UIKit)
        if let id = UIDevice.current.identifierForVendor?.uuidString { q.append(URLQueryItem(name: "device", value: id)) }
        q.append(URLQueryItem(name: "name", value: UIDevice.current.name))
        #endif
        return q
    }

    /// Read the watchdog's report now (foreground): what Home and Settings show. Alerts seen here are not posted
    /// as notifications later.
    func refresh(base: URL?) async {
        guard let base, let j = try? await RTXAPI(base: base, quick: true).get("health", PCHealth.query()) else { return }
        apply(j)
        HealthAlerts.markSeen(j)
    }

    func apply(_ j: JSON) {
        problems = j["problems"].array.compactMap(HealthProblem.init)
        newestBuild = j["newest_build"].int
        stale = j["stale"].bool
        checkedAt = j["at"].double.map { Date(timeIntervalSince1970: $0) }
        screens = j["screens"].array.compactMap { s in
            guard let build = s["build"].int else { return nil }
            let kind = s["kind"].string ?? "Screen"
            let ip = s["ip"].string ?? ""
            let label = s["name"].string.map { "\($0) (\(kind))" } ?? "\(kind) at .\(ip.split(separator: ".").last ?? "")"
            return HealthScreen(id: label + ip, label: label, build: build, behind: s["behind"].bool)
        }
    }
}

/// The watchdog's alerts as iPhone notifications (background app refresh).
enum HealthAlerts {
    static let taskID = "afterglow.health"
    private static let seenKey = "healthAlertsSeen"

    /// The newest alert number in a report; alerts up to it count as seen.
    static func newest(_ j: JSON) -> Int { j["alerts"].array.compactMap { $0["seq"].int }.max() ?? 0 }

    /// Written also when the feed is empty (0): the key's presence is what says "not the first look" (audit
    /// 2026-11-28: with an empty feed it was never written, and each phone's first real alert was dropped).
    static func markSeen(_ j: JSON) {
        let d = UserDefaults.standard
        let n = newest(j)
        if d.object(forKey: seenKey) == nil || n > d.integer(forKey: seenKey) { d.set(n, forKey: seenKey) }
    }

    /// The alerts not yet shown on this phone (the first look ever shows none, so an update doesn't replay old ones).
    static func unseen(_ j: JSON) -> [JSON] {
        let d = UserDefaults.standard
        guard d.object(forKey: seenKey) != nil else { d.set(newest(j), forKey: seenKey); return [] }
        let seen = d.integer(forKey: seenKey)
        return j["alerts"].array.filter { ($0["seq"].int ?? 0) > seen }
    }

    #if os(iOS)
    /// Before the app finishes launching (iOS requires it).
    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskID, using: nil) { task in
            guard let task = task as? BGAppRefreshTask else { return }
            schedule()
            let work = Task { @MainActor in
                await check()
                task.setTaskCompleted(success: true)
            }
            task.expirationHandler = { work.cancel() }
        }
    }

    /// Ask iOS for the next background look (no sooner than 15 minutes; iOS picks the time).
    static func schedule() {
        let r = BGAppRefreshTaskRequest(identifier: taskID)
        r.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(r)
    }

    static func askPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// One background look: the PC at home, else through Tailscale; a notification for each new alert.
    @MainActor
    static func check() async {
        let address = UserDefaults.standard.string(forKey: "rtxAddress") ?? RTXServer.defaultAddress
        guard let home = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)), home.host != nil else { return }
        let q = PCHealth.query()
        var j = try? await RTXAPI(base: home, quick: true).get("health", q)
        if j == nil { j = try? await RTXAPI(base: Away.swap(home, host: Away.shared.effectiveHost), quick: true).get("health", q) }
        guard let j else { return }
        PCHealth.shared.apply(j)
        let new = unseen(j)
        markSeen(j)
        for a in new {
            let c = UNMutableNotificationContent()
            c.title = a["title"].string ?? "Afterglow"
            c.body = a["detail"].string ?? ""
            c.sound = .default
            if c.body.isEmpty { c.body = a["level"].string == "resolved" ? "All clear." : "Open Afterglow for details." }
            let id = "health-\(a["seq"].int ?? 0)"
            try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: c, trigger: nil))
        }
    }
    #endif
}

/// Home: the watchdog's current problems (only while there are some).
struct HealthWarning: View {
    @ObservedObject private var health = PCHealth.shared

    var body: some View {
        let items = health.attention
        if !items.isEmpty {
            HStack(alignment: .top, spacing: S(24)) {
                Image(systemName: items.contains { $0.level == "critical" } ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: F(40))).foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: S(8)) {
                    Text("Needs attention").font(.system(size: F(22), weight: .bold)).foregroundStyle(Theme.dim)
                    ForEach(items) { p in
                        Text(p.title).font(.system(size: F(28), weight: .semibold))
                        if !p.detail.isEmpty {
                            Text(p.detail).font(.system(size: F(22))).foregroundStyle(Theme.dim).lineLimit(2)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(S(28))
            .background(Color(red: 0.23, green: 0.16, blue: 0.03), in: RoundedRectangle(cornerRadius: S(20), style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: S(20), style: .continuous).stroke(Theme.accent.opacity(0.5), lineWidth: 1))
            .padding(.horizontal, Theme.sidePadding)
            .accessibilityElement(children: .combine)
        }
    }
}

/// Settings: the whole report, each screen's build, and the update note.
struct HealthSection: View {
    @ObservedObject private var health = PCHealth.shared
    @EnvironmentObject private var rtx: RTXServer

    var body: some View {
        Section {
            if let n = health.updateAvailable {
                Label("Afterglow \(n) is in TestFlight (this is \(PCHealth.thisBuild)). Open TestFlight to update.",
                      systemImage: "arrow.down.app")
                    .foregroundStyle(Theme.accent)
            }
            if health.problems.isEmpty {
                Text(health.checkedAt == nil ? "Not checked yet" : "Everything is working")
            }
            ForEach(health.problems) { p in
                VStack(alignment: .leading, spacing: 2) {
                    Text(p.title)
                    if !p.detail.isEmpty { Text(p.detail).font(.footnote).foregroundStyle(.secondary) }
                }
            }
            ForEach(health.screens) { s in
                LabeledContent(s.label, value: "\(s.build)" + (s.behind ? " (update)" : ""))
            }
            if health.stale { Text("The PC's watchdog hasn't reported for over 30 minutes.").foregroundStyle(Theme.accent) }
            Button("Check again") { Task { await health.refresh(base: rtx.base) } }
        } header: {
            Text("PC health")
        } footer: {
            Text("The PC checks the RTX server, HolyArrs, SABnzbd, Sportarr, downloads, drives, subscriptions and its nightly backup every 10 minutes. The iPhone gets a notification when something breaks or is fixed. Information courtesy of IMDb (https://www.imdb.com). Used with permission.")
        }
    }
}
