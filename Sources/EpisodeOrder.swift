import Foundation

/// The rules for what plays and what leaves (Foundation only, so ci/logic checks them on the Mac).
enum EpisodeOrder {
    /// `b` comes straight after `a`: the next episode of the season, or episode 1 of the next season.
    static func follows(_ a: (season: Int, episode: Int), _ b: (season: Int, episode: Int)) -> Bool {
        (b.season == a.season && b.episode == a.episode + 1) || (b.season == a.season + 1 && b.episode == 1)
    }

    /// The index of the item after `id` in `list` (the PC's order), if it follows straight on: never skips an
    /// episode that isn't there.
    static func next(after id: String, in list: [(id: String, season: Int, episode: Int)]) -> Int? {
        guard let i = list.firstIndex(where: { $0.id == id }), i + 1 < list.count else { return nil }
        return follows((list[i].season, list[i].episode), (list[i + 1].season, list[i + 1].episode)) ? i + 1 : nil
    }

    /// A downloaded episode finished on the iPhone leaves it a day later, unless kept (Luke, 2026-11-29).
    static let keepFor: TimeInterval = 24 * 3600

    static func expired(finishedAt: Date?, keep: Bool?, now: Date) -> Bool {
        guard keep != true, let f = finishedAt else { return false }
        return now.timeIntervalSince(f) >= keepFor
    }
}
