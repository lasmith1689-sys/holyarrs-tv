import SwiftUI

/// A game recorded on the PC (GET /tv/sports "recordings", 2026-11-25): set to record, recording now (it plays from
/// the start while it records) or done. Ad breaks are found on the PC and skipped as they come.
struct Recording: Identifiable, Hashable {
    let id: String
    let title: String
    let league: String
    let state: String
    let start: Date
    let madeS: Double
    let resumeS: Double
    let game: String?
    let why: String?
    let teams: [LiveTeam]

    init?(_ j: JSON) {
        guard let id = j["id"].string, let title = j["title"].string, let state = j["state"].string else { return nil }
        self.id = id
        self.title = title
        self.state = state
        league = j["league"].string ?? ""
        start = Date(timeIntervalSince1970: j["start"].double ?? 0)
        madeS = j["made_s"].double ?? 0
        resumeS = j["t"].double ?? 0
        game = j["game"].string
        why = j["why"].string
        let t = j["teams"].array.compactMap(LiveTeam.init)
        teams = t.count == 2 ? t : []
    }

    var recording: Bool { state == "recording" }
    var playable: Bool { (state == "recording" || state == "done") && madeS > 30 }

    /// "Today 1:00 PM"
    var kickoff: String {
        let f = DateFormatter()
        f.dateFormat = Calendar.current.isDateInToday(start) ? "'Today' h:mm a" : Calendar.current.isDateInTomorrow(start) ? "'Tomorrow' h:mm a" : "EEE h:mm a"
        return f.string(from: start)
    }

    /// "Recording now · 1:12 so far", "Thu 1:00 PM · will record", "2:58 · watched to 1:05".
    var line: String {
        func hm(_ s: Double) -> String {
            let m = Int(s / 60)
            return m >= 60 ? String(format: "%d:%02d", m / 60, m % 60) : "\(m) min"
        }
        switch state {
        case "recording": return "Recording now · \(hm(madeS)) so far" + (resumeS > 60 ? " · watched to \(hm(resumeS))" : "")
        case "scheduled": return "\(kickoff) · will record"
        default: return hm(madeS) + (resumeS > 60 ? " · watched to \(hm(resumeS))" : "")
        }
    }
}

/// Two or more of Luke's games recording at once (Luke, 2026-12-07: "The app should ask me which recording should be
/// made"): the plan records one, so Sports asks (GET /rec/pick). Unanswered, the PC records the first to start.
struct RecordingClash: Identifiable, Hashable {
    let id: String
    let games: [Recording]
    let picked: String?
    let start: Date

    init?(_ j: JSON) {
        let g = j["games"].array.compactMap(Recording.init)
        guard g.count > 1 else { return nil }
        games = g
        id = j["ids"].array.compactMap(\.string).joined(separator: "-")
        picked = j["picked"].string
        start = Date(timeIntervalSince1970: j["start"].double ?? 0)
    }
}

struct ClashCard: View {
    let clash: RecordingClash
    let pick: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: S(18)) {
            Text(clash.picked == nil ? "Pick which game records" : "Recording your pick")
                .font(.system(size: F(34), weight: .bold))
            Text(line).font(.system(size: F(24))).foregroundStyle(Theme.dim)
            // iPhone: one under the other, so both names are whole ("Chargers at Bu..." side by side, 2026-12-25).
            AdaptiveStack(spacing: S(30)) {
                ForEach(clash.games) { g in
                    Button { pick(g.id) } label: {
                        HStack(spacing: S(16)) {
                            Image(systemName: clash.picked == g.id ? "checkmark.circle.fill" : "circle")
                            VStack(alignment: .leading, spacing: S(4)) {
                                Text(g.title).font(.system(size: F(26), weight: .semibold))
                                    .lineLimit(Device.isTV ? 1 : 2).multilineTextAlignment(.leading)
                                Text(g.kickoff).font(.system(size: F(22))).foregroundStyle(.secondary)
                            }
                        }
                        .font(.system(size: F(26), weight: .semibold))
                        .frame(maxWidth: Device.isTV ? nil : .infinity, alignment: .leading)
                    }
                    .softButton()
                }
            }
            .tvFocusSection()
        }
        .padding(.horizontal, Theme.sidePadding)
    }

    private var line: String {
        let t = clash.start.formatted(date: Calendar.current.isDateInToday(clash.start) ? .omitted : .abbreviated, time: .shortened)
        return clash.picked == nil
            ? "These overlap from \(t) and your plan records one game at a time. Without a pick, the first to start records."
            : "The other game records only after your pick ends. Pick again to change."
    }
}

/// Overlapping games that still need Luke's pick (the PC's GET /rec/conflicts), for Home: he had to open Sports to find
/// the question. Read on opening the app and every 5 minutes, with the upgrades waiting for his OK.
@MainActor
final class ClashAsks: ObservableObject {
    static let shared = ClashAsks()
    @Published private(set) var items: [RecordingClash] = []
    @Published private(set) var note: String?

    func refresh(base: URL?) async {
        guard let base, let j = try? await RTXAPI(base: base, quick: true).get("rec/conflicts") else { return }
        items = j["conflicts"].array.compactMap(RecordingClash.init).filter { $0.picked == nil }
    }

    func pick(_ id: String, in c: RecordingClash, base: URL?) async {
        guard let base else { return }
        if (try? await RTXAPI(base: base).get("rec/pick", [URLQueryItem(name: "id", value: id)])) != nil {
            note = "\(c.games.first { $0.id == id }?.title ?? "That game") will record. Change it in Sports."
        } else {
            note = "Couldn't reach the PC. Try again."
        }
        await refresh(base: base)
    }
}

struct ClashAskCard: View {
    @ObservedObject private var asks = ClashAsks.shared
    @EnvironmentObject private var rtx: RTXServer

    var body: some View {
        if !asks.items.isEmpty || asks.note != nil {
            VStack(alignment: .leading, spacing: S(30)) {
                ForEach(asks.items) { c in
                    ClashCard(clash: c) { id in Task { await asks.pick(id, in: c, base: rtx.base) } }
                }
                if let note = asks.note {
                    Text(note).font(.system(size: F(22))).foregroundStyle(Theme.accent).padding(.horizontal, Theme.sidePadding)
                }
            }
        }
    }
}

/// The Recordings row at the top of Sports: play from the start or where it was left; the long-press menu stops,
/// cancels or deletes one.
struct RecordingsRow: View {
    let recordings: [Recording]
    let play: (LiveRequest) -> Void
    /// "cancel" (stop or don't record) or "delete" (the recording and its files).
    let act: (Recording, String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: S(18)) {
            Text("Recordings").font(.system(size: F(34), weight: .bold)).padding(.horizontal, Theme.sidePadding)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: S(40)) {
                    ForEach(recordings) { r in
                        Button {
                            if r.playable { play(LiveRequest(stream: r.id, title: r.title, rec: r.id)) }
                        } label: { RecordingCell(recording: r) }
                        .buttonStyle(QuietButtonStyle())
                        .contextMenu {
                            if r.state == "scheduled" {
                                Button { act(r, "cancel") } label: { Label("Cancel recording", systemImage: "xmark.circle") }
                            }
                            if r.recording {
                                Button { act(r, "cancel") } label: { Label("Stop recording", systemImage: "stop.circle") }
                            }
                            if r.state != "scheduled" {
                                Button(role: .destructive) { act(r, "delete") } label: { Label("Delete recording", systemImage: "trash") }
                            }
                        }
                    }
                }
                .padding(.vertical, S(30))
                .padding(.horizontal, Theme.sidePadding)
            }
            .tvFocusSection()
        }
    }
}

struct RecordingCell: View {
    let recording: Recording
    @Environment(\.isFocused) private var focused

    var body: some View {
        VStack(alignment: .leading, spacing: S(10)) {
            ZStack(alignment: .bottomLeading) {
                if recording.teams.count == 2 {
                    MatchupArt(first: recording.teams[0], second: recording.teams[1],
                               at: recording.title.range(of: #"\sat\s|@"#, options: [.regularExpression, .caseInsensitive]) != nil)
                } else {
                    LinearGradient(colors: LiveTV.colors(recording.league), startPoint: .topLeading, endPoint: .bottomTrailing)
                    Text(recording.title).font(.system(size: F(30), weight: .heavy)).lineLimit(2).minimumScaleFactor(0.75)
                        .foregroundStyle(Color.white).padding(S(20))
                }
                if recording.madeS > 0, recording.resumeS > 60 {
                    GeometryReader { g in
                        Rectangle().fill(Theme.accent).frame(width: g.size.width * min(1, recording.resumeS / recording.madeS), height: S(6))
                            .frame(maxHeight: .infinity, alignment: .bottom)
                    }
                }
            }
            .frame(width: W(480), height: S(270))
            .overlay(alignment: .topTrailing) {
                if recording.state != "done" { RecPill(recording: recording.recording).padding(S(14)) }
            }
            .modifier(LiveCardChrome(focused: focused))
            VStack(alignment: .leading, spacing: S(4)) {
                Text(recording.title).font(.system(size: F(22), weight: .semibold)).lineLimit(1)
                Text(recording.line).font(.system(size: F(21))).foregroundStyle(Theme.dim).lineLimit(1)
            }
            .frame(width: W(480), alignment: .leading)
            .offset(y: focused ? S(12) : 0)
        }
        .animation(.easeOut(duration: 0.18), value: focused)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(recording.title), \(recording.line)")
    }
}

/// Settings: Luke's teams' games recorded on their own (the PC's GET /rec/auto, 2026-11-28). An automatic recording
/// never takes the plan's one stream from someone watching another channel: it waits, or pauses and carries on.
struct AutoRecordSection: View {
    @EnvironmentObject private var rtx: RTXServer
    @State private var on: Bool?

    var body: some View {
        Section {
            SettingToggle("Record my teams' games", isOn: Binding(get: { on ?? true }, set: { v in
                on = v
                Task { await set(v) }
            }))
            .disabled(on == nil)
        } footer: {
            Text("Bears, Bills, Buccaneers, Patriots and Manchester United games on the Sports list are recorded on their own, with ad breaks marked. Never at the cost of someone watching another channel: the recording waits, or pauses and carries on. Delete one and that game stays deleted.")
        }
        .task(id: rtx.address) { await load() }
    }

    private func load() async {
        guard let base = rtx.base, let j = try? await RTXAPI(base: base, quick: true).get("rec/auto") else { return }
        on = j["on"].bool
    }

    private func set(_ v: Bool) async {
        guard let base = rtx.base else { return }
        _ = try? await RTXAPI(base: base, quick: true).get("rec/auto", [URLQueryItem(name: "on", value: v ? "1" : "0")])
        await load()
    }
}
