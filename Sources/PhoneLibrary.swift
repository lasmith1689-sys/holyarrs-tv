#if os(iOS)
import SwiftUI

struct PhoneLibrary: View {
    @AppStorage("phoneLibrary") private var selection = "movies"
    var body: some View {
        VStack {
            Picker("Library", selection: $selection) {
                Text("Movies").tag("movies")
                Text("TV Shows").tag("shows")
            }.pickerStyle(.segmented).padding(.horizontal)
            LibraryKindView(kind: selection == "shows" ? .show : .movie).id(selection)
        }
    }
}

/// Only an explicit request from this phone schedules a later offline copy.
@MainActor
final class MovieRequests: ObservableObject {
    struct Pending: Codable, Identifiable {
        var id: String
        var title: String
        var year: Int?
        var user: Int
        var quality: CopyQuality
    }
    static let shared = MovieRequests()
    @Published private(set) var pending: [Pending] = [] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(pending), forKey: "phone.movies") }
    }
    private init() {
        if let data = UserDefaults.standard.data(forKey: "phone.movies"),
           let list = try? JSONDecoder().decode([Pending].self, from: data) { pending = list }
    }
    func cancel(_ item: Pending) { pending.removeAll { $0.user == item.user && $0.id == item.id } }

    func request(_ card: Card, quality: CopyQuality, api: HolyArrs) async throws {
        guard let user = api.me, let id = card.tmdb else { return }
        guard !pending.contains(where: { $0.user == user.id && $0.id == id }) else { return }
        if card.titleId == nil {
            guard user.canAsk else { throw APIError.signedOut }
            _ = try await api.post("asks", ["id": "tmdb:" + id, "kind": "movie"])
        }
        guard api.me?.id == user.id, !pending.contains(where: { $0.user == user.id && $0.id == id }) else { return }
        pending.append(Pending(id: id, title: card.name, year: card.year, user: user.id, quality: quality))
    }

    func resolve(api: HolyArrs, rtx: RTXServer) async {
        guard let user = api.me, !Away.shared.active, rtx.reachable == true,
              pending.contains(where: { $0.user == user.id }),
              let j = try? await api.get("titles") else { return }
        for item in pending where item.user == user.id {
            guard let t = j["titles"].array.first(where: {
                $0["kind"].string == "movie" && $0["ids"]["tmdb"].string == item.id && ($0["size_bytes"].int ?? 0) > 0
            }), let year = t["year"].int ?? item.year else { continue }
            let key = RTXServer.key(t["name"].string ?? item.title)
            let matches = rtx.films.filter { RTXServer.key($0.title) == key && $0.year == year }
            guard matches.count == 1, let film = matches.first, api.me?.id == user.id,
                  pending.contains(where: { $0.id == item.id && $0.user == user.id }) else { continue }
            cancel(item)
            if !OfflineStore.shared.has(film.id) {
                await OfflineStore.shared.download(film, title: film.title, subtitle: String(year), rtx: rtx.base, quality: item.quality)
            }
        }
    }
}

struct PhoneDownloads: View {
    @State private var latest = false
    @EnvironmentObject private var api: HolyArrs
    @ObservedObject private var requests = MovieRequests.shared
    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("Downloads").font(.largeTitle.bold())
                Spacer()
                NavigationLink(value: HomePage.downloads) {
                    Label("PC queue", systemImage: "desktopcomputer").font(.subheadline)
                }
            }.padding(.horizontal)
            Picker("Downloads", selection: $latest) {
                Text("On My iPhone").tag(false)
                Text("Latest Movies").tag(true)
            }.pickerStyle(.segmented).padding(.horizontal)
            if latest {
                LatestMovies()
            } else {
                let waiting = requests.pending.filter { $0.user == api.me?.id }
                if !waiting.isEmpty {
                    ScrollView {
                        ForEach(waiting) { item in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(item.title).font(.headline).lineLimit(1)
                                    Text("Waiting for library · " + item.quality.label).font(.caption)
                                }
                                Spacer()
                                Button("Cancel copy") { requests.cancel(item) }
                            }.padding(.horizontal)
                        }
                    }.frame(maxHeight: 120)
                }
                OfflineView(embedded: true).scrollContentBackground(.hidden)
                Button("Find movies to download") { latest = true }.padding(.bottom, 8)
            }
        }.toolbar(.hidden, for: .navigationBar)
    }
}

private struct LatestMovies: View {
    @EnvironmentObject private var api: HolyArrs
    @EnvironmentObject private var rtx: RTXServer
    @ObservedObject private var store = OfflineStore.shared
    @ObservedObject private var requests = MovieRequests.shared
    @State private var cards: [Card] = []
    @State private var page = 0
    @State private var more = true
    @State private var busy = false
    @State private var problem: String?
    @State private var requestError: String?
    @State private var selected: Card?
    @State private var sending = false
    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 142), spacing: 16, alignment: .top)], spacing: 22) {
                ForEach(cards) { card in
                    VStack(alignment: .leading, spacing: 6) {
                        NavigationLink(value: card.route) {
                            Artwork(raw: card.poster, width: 342, title: card.name, subtitle: card.year.map(String.init))
                                .frame(maxWidth: .infinity).aspectRatio(2/3, contentMode: .fit)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                                .accessibilityLabel(card.name)
                        }
                        Text(card.name).font(.headline).lineLimit(2)
                        if let year = card.year { Text(String(year)).font(.caption).foregroundStyle(.secondary) }
                        controls(card)
                    }.font(.caption.bold())
                    .onAppear {
                        if card.id == cards.last?.id && problem == nil { Task { await load() } }
                    }
                }
            }.padding(.horizontal)
            if busy { ProgressView().padding() }
            if let problem { Text(problem).padding() }
            if more && !busy {
                Button(problem == nil ? "More movies" : "Try again") { Task { await load() } }
                    .padding()
            } else if !busy && cards.isEmpty { Text("No new releases available. Pull to refresh.") }
        }
        .task { if cards.isEmpty { await load() } }
        .refreshable { if !busy { page = 0; more = true; await load() } }
        .confirmationDialog("Request a library copy and save to this iPhone when ready?",
                            isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } }),
                            titleVisibility: .visible, presenting: selected) { card in
            ForEach([CopyQuality.compact, .high]) { quality in
                Button("Request & save · " + quality.label) {
                    Task {
                        sending = true
                        defer { sending = false }
                        do { try await requests.request(card, quality: quality, api: api) }
                        catch { requestError = error.localizedDescription }
                    }
                }
            }
        } message: { _ in Text("The library uses its default quality. Choose a phone copy for home Wi-Fi. Approval may be required.") }
        .alert("Couldn’t request this movie", isPresented: Binding(get: { requestError != nil }, set: { _ in requestError = nil })) {
            Button("OK") {}
        } message: { Text(requestError ?? "") }
    }

    @ViewBuilder private func controls(_ card: Card) -> some View {
        let matches = rtx.films.filter { $0.year != nil && $0.year == card.year && RTXServer.key($0.title) == RTXServer.key(card.name) }
        if matches.count == 1, let f = matches.first {
            if store.has(f.id) { Text("On this iPhone").foregroundStyle(Theme.ready) }
            else if store.queue.contains(where: { $0.id == f.id }) { Text("In downloads") }
            else { DownloadMenu(film: f, title: f.title, subtitle: f.year.map(String.init)) }
        } else if requests.pending.contains(where: { $0.user == api.me?.id && $0.id == card.tmdb }) {
            Text("Requested")
        } else if api.me?.canAsk == true || card.titleId != nil {
            Button(card.titleId == nil ? "Request & download" : "Save when ready") { selected = card }.disabled(sending)
        }
    }

    private func load() async {
        guard !busy, more else { return }
        busy = true
        problem = nil
        defer { busy = false }
        do {
            let params = ["type": "movies", "page": String(page), "tz": TimeZone.current.identifier]
            var response = try await api.get("explore/new", params)
            for _ in 0..<3 where response["building"].bool {
                try await Task.sleep(nanoseconds: 2_000_000_000)
                response = try await api.get("explore/new", params)
            }
            try Task.checkCancellation()
            let days = response["rail"].array.sorted { ($0["day"].string ?? "") > ($1["day"].string ?? "") }
            let now = days.flatMap { $0["items"].array }.filter { !$0["upcoming"].bool }
            let rows = response["rows"].array.filter { !($0["id"].string ?? "").contains("upcoming") }
            let items = now + response["hero"].array + rows.flatMap { $0["items"].array }
            var next = page == 0 ? [Card]() : cards
            var seen = Set(next.compactMap(\.tmdb))
            for value in items {
                let card = Card(provider: value, row: "new")
                if !value["upcoming"].bool, card.kind == .movie, let id = card.tmdb, seen.insert(id).inserted { next.append(card) }
            }
            cards = next
            if response["building"].bool && !response["more"].bool {
                problem = "The release list is still being prepared."
            } else {
                page += 1
                more = response["more"].bool && page <= 20  // HolyArrs accepts pages 0 through 20.
            }
        } catch { if !Task.isCancelled { problem = "Couldn’t load movies. Check the connection to your PC." } }
    }
}
#endif
