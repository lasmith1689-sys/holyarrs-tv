import SwiftUI

/// The show an episode belongs to: HolyArrs' title id when the screen knows it (a show's page), else its name
/// (Continue Watching, from the PC's /continue), which UpNext looks up in HolyArrs.
struct ShowRef: Hashable {
    var titleId: Int?
    let name: String
}

/// The next episode to play when one ends (2026-11-29, Luke: "autoplay next episode when I have multiple
/// episodes"). Only the very next one (the following episode of the season, or the first of the next season) and
/// only when the PC has it: never skips an episode the PC doesn't have yet.
enum UpNext {
    static func follows(_ a: (season: Int, episode: Int), _ b: (season: Int, episode: Int)) -> Bool {
        EpisodeOrder.follows(a, b)
    }

    /// The episode after `film` in `episodes` (the PC's order), if it follows straight on (EpisodeOrder.next).
    static func after(_ filmId: String, in episodes: [RTXEpisode]) -> RTXEpisode? {
        EpisodeOrder.next(after: filmId, in: episodes.map { ($0.id, $0.season, $0.episode) }).map { episodes[$0] }
    }

    /// What plays next after `request`, or nil (not an episode, the last one the PC has, or a gap).
    @MainActor static func request(after request: PlayRequest, rtx: RTXServer, api: HolyArrs) async -> PlayRequest? {
        guard let film = request.film, let show = request.show, request.trailer == nil, request.localFile == nil
        else { return nil }
        var titleId = show.titleId
        if titleId == nil, let s = try? await api.get("search/suggest", ["q": show.name]) {
            let key = RTXServer.key(show.name)
            titleId = s["items"].array.first { j in
                Card.kind(j["kind"].string) == .show && RTXServer.key(j["name"].string ?? "") == key && j["title_id"].int != nil
            }?["title_id"].int
        }
        guard let titleId else { return nil }
        guard let next = after(film.id, in: await rtx.show(titleId: titleId)) else { return nil }
        return PlayRequest(label: "\(show.name) \u{00B7} \(next.code)", film: next.film,
                           seconds: Resume.position(next.id) ?? 0, backdrop: request.backdrop,
                           show: ShowRef(titleId: titleId, name: show.name), episodeName: next.name)
    }

    static let countdown = 10
}

/// Shown once an episode has ended (never over a playing one): the next episode starts after a short countdown,
/// or now, or not at all.
struct UpNextCard: View {
    let next: PlayRequest
    let backdrop: String?
    let play: () -> Void
    let back: () -> Void
    /// The episode that ended is a download on this iPhone: keep it (else it is removed in a day).
    var keep: (() -> Void)? = nil
    @State private var left = UpNext.countdown
    @State private var kept = false
    @FocusState private var playFocused: Bool

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            Color.clear.overlay { Artwork(raw: backdrop, width: 780).blur(radius: S(70)).opacity(0.35) }.clipped().ignoresSafeArea()
            VStack(spacing: S(30)) {
                Text("UP NEXT").font(.system(size: F(26), weight: .heavy)).foregroundStyle(Theme.accent)
                Text(next.label).font(.system(size: F(56), weight: .bold)).multilineTextAlignment(.center)
                if let name = next.episodeName {
                    Text(name).font(.title3).foregroundStyle(Color.white.opacity(0.8)).multilineTextAlignment(.center)
                }
                Text(left > 0 ? "Starting in \(left)" : "Starting...")
                    .font(.system(size: F(30))).foregroundStyle(Color.white.opacity(0.7)).monospacedDigit()
                    .accessibilityIdentifier("upnext-countdown")
                HStack(spacing: S(30)) {
                    Button("Play now", action: play).prominentButton().focused($playFocused).accessibilityIdentifier("upnext-play")
                    Button("Back", action: back).glassButton().accessibilityIdentifier("upnext-back")
                }
                if let keep {
                    Button(kept ? "Kept on this iPhone" : "Keep the last episode on this iPhone") { keep(); kept = true }
                        .disabled(kept).font(.footnote).accessibilityIdentifier("upnext-keep")
                }
            }
            .padding(S(100))
        }
        .onAppear { playFocused = true }
        .task {
            while left > 0 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
                left -= 1
            }
            play()
        }
    }
}
