import SwiftUI

/// What Luke watched to the end, kept for good (the PC's GET /watched/list, 2026-11-30: "keep a record of what I've
/// watched so I can redownload later"). Newest first; a title the PC no longer has (an episode deleted the day
/// after it was watched) can be asked for again, with this screen's HolyArrs sign-in: the episode is kept up to date
/// again (PUT /episodes/{id}) and searched for now (POST /titles/{id}/search {item_id}); a film's title is searched.
struct WatchedItem: Identifiable, Hashable {
    let id: String  // the PC's identity for it ("e:tmdb1396:s05e03", "m:heat|1995"): what it is, not which file
    let kind: String
    let title: String
    let show: String?
    let season: Int?
    let episode: Int?
    let name: String?
    let year: Int?
    let last: Date?
    let plays: Int
    let place: String
    let kept: Bool
    let onPC: Bool
    let canGetAgain: Bool
    let titleId: Int?  // HolyArrs' title and, for an episode, its item (the ids HolyArrs' API takes)
    let itemId: Int?

    init?(_ j: JSON) {
        guard let key = j["key"].string else { return nil }
        id = key
        titleId = j["title_id"].int
        itemId = j["item_id"].int
        kind = j["kind"].string ?? "movie"
        show = j["show"].string
        season = j["season"].int
        episode = j["episode"].int
        name = j["name"].string
        year = j["year"].int
        title = j["title"].string ?? show ?? "?"
        last = j["last"].double.map { Date(timeIntervalSince1970: $0) }
        plays = j["plays"].int ?? 1
        place = WatchedItem.screen(j["where"].string ?? "")
        kept = j["kept"].bool
        onPC = j["on_pc"].bool
        canGetAgain = j["can_get_again"].bool && titleId != nil && (kind != "episode" || itemId != nil)
    }

    var isEpisode: Bool { kind == "episode" }

    /// "DIG", "Heat (1995)".
    var heading: String {
        if isEpisode, let show { return show }
        return year.map { "\(title) (\($0))" } ?? title
    }

    /// "S1 E3 · Dirt Crush" for an episode.
    var episodeLine: String? {
        guard isEpisode, let season, let episode else { return nil }
        return ["S\(season) E\(episode)", name].compactMap { $0 }.joined(separator: " · ")
    }

    /// "Watched yesterday on Apple TV · 2 times".
    var watchedLine: String {
        var bits = ["Watched " + WatchedItem.when(last)]
        if !place.isEmpty { bits[0] += " on \(place)" }
        if plays > 1 { bits.append("\(plays) times") }
        return bits.joined(separator: " · ")
    }

    var status: String { onPC ? (kept ? "KEPT" : "ON THE PC") : "DELETED" }

    static func screen(_ w: String) -> String {
        switch w.lowercased() {
        case "": return ""
        case "iphone", "phone": return "iPhone"
        case "apple-tv", "appletv", "tv": return "Apple TV"
        default: return w.prefix(1).uppercased() + w.dropFirst()
        }
    }

    static func when(_ d: Date?) -> String {
        guard let d else { return "" }
        let cal = Calendar.current
        let f = DateFormatter()
        if cal.isDateInToday(d) { f.dateFormat = "'today at' h:mm a" }
        else if cal.isDateInYesterday(d) { f.dateFormat = "'yesterday at' h:mm a" }
        else if cal.isDate(d, equalTo: Date(), toGranularity: .year) { f.dateFormat = "MMM d" }
        else { f.dateFormat = "MMM d, yyyy" }
        return f.string(from: d)
    }
}

struct WatchedView: View {
    @EnvironmentObject private var rtx: RTXServer
    @EnvironmentObject private var api: HolyArrs
    @State private var items: [WatchedItem] = []
    @State private var loading = true
    @State private var error: String?
    @State private var note: String?
    @State private var asked: Set<String> = []
    @State private var show = "all"

    private var shown: [WatchedItem] {
        switch show {
        case "tv": return items.filter(\.isEpisode)
        case "films": return items.filter { !$0.isEpisode }
        case "gone": return items.filter { !$0.onPC }
        default: return items
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: S(24)) {
                AdaptiveStack(spacing: S(30)) {
                    Text("Watched").font(.system(size: F(64), weight: .bold))
                    Text(summary).font(.title3).foregroundStyle(Theme.dim)
                    Spacer()
                    Picker("Show", selection: $show) {
                        Text("All").tag("all")
                        Text("TV").tag("tv")
                        Text("Films").tag("films")
                        Text("Deleted").tag("gone")
                    }
                    .pickerStyle(.segmented)
                    .frame(width: W(640))
                    .accessibilityIdentifier("watchedFilter")
                }
                .tvFocusSection()
                if let note { Text(note).foregroundStyle(Theme.accent).accessibilityIdentifier("watchedNote") }
                ForEach(shown) { item in
                    WatchedRow(item: item, asked: asked.contains(item.id)) { Task { await getAgain(item) } }
                }
                if shown.isEmpty {
                    LoadState(loading: loading, error: error,
                              empty: items.isEmpty
                                ? "Nothing watched to the end yet. What you finish on any screen is listed here for good, so it can be downloaded again after it's deleted."
                                : "Nothing here.")
                }
            }
            .padding(.horizontal, Theme.sidePadding)
            .padding(.vertical, S(40))
        }
        .task(id: rtx.address) { await load() }
        .refreshable { await load() }
    }

    private var summary: String {
        let gone = items.filter { !$0.onPC }.count
        var bits = ["\(items.count) watched"]
        if gone > 0 { bits.append("\(gone) deleted from the PC") }
        return bits.joined(separator: " · ")
    }

    private func load() async {
        defer { loading = false }
        guard let base = rtx.base else { error = "The PC isn't answering."; return }
        do {
            items = try await RTXAPI(base: base, quick: true).get("watched/list")["items"].array.compactMap(WatchedItem.init)
            error = nil
        } catch {
            if items.isEmpty { self.error = error.localizedDescription }
        }
    }

    private func getAgain(_ item: WatchedItem) async {
        guard let title = item.titleId else { note = "HolyArrs doesn't know this one."; return }
        do {
            if item.isEpisode, let episode = item.itemId {
                // The day-after delete stopped keeping it up to date: keep it again, then search for it now.
                _ = try await api.put("episodes/\(episode)", ["keep_up_to_date": true])
                _ = try await api.post("titles/\(title)/search", ["item_id": episode])
            } else {
                _ = try await api.post("titles/\(title)/search", [:])
            }
            // The PC never gives the new copy to the day-after delete until it is watched to the end again.
            if let base = rtx.base {
                _ = try? await RTXAPI(base: base, quick: true).get("watched/fetched", [URLQueryItem(name: "key", value: item.id)])
            }
            asked.insert(item.id)
            let what = [item.heading, item.isEpisode ? item.season.map { "S\($0) E\(item.episode ?? 0)" } : nil]
                .compactMap { $0 }.joined(separator: " ")
            note = "Searching for \(what). It shows in Downloads when HolyArrs finds a copy."
        } catch APIError.server(let code, let body) {
            let why = (try? JSON.parse(Data(body.utf8)))?["error"].string ?? body
            note = code == 403 ? "Only someone who manages the Library can ask for it again." : "Couldn't ask for it: \(why)"
        } catch {
            note = "Couldn't ask for it: \(error.localizedDescription)"
        }
    }
}

struct WatchedRow: View {
    let item: WatchedItem
    let asked: Bool
    let getAgain: () -> Void

    var body: some View {
        AdaptiveStack(spacing: S(30)) {
            VStack(alignment: .leading, spacing: S(8)) {
                Text(item.heading).font(.system(size: F(30), weight: .semibold)).lineLimit(1)
                if let e = item.episodeLine { Text(e).font(.system(size: F(24))).lineLimit(1) }
                Text(item.watchedLine).font(.callout).foregroundStyle(Theme.dim).lineLimit(1)
            }
            Spacer()
            HStack(spacing: S(30)) {
                Badge(text: asked ? "SEARCHING" : item.status)
                if item.canGetAgain && !asked {
                    Button(action: getAgain) { Label("Download again", systemImage: "arrow.down.circle") }
                        .accessibilityIdentifier("downloadAgain-\(item.id)")
                }
            }
        }
        .padding(.vertical, S(12))
        .tvFocusSection()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("watchedRow")
    }
}
