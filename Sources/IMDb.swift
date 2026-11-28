import SwiftUI

/// IMDb rating and link on films, shows, episodes and On Demand titles (Luke, 2026-11-28). The PC keeps the ratings
/// from IMDb's own daily datasets (GET /imdb, GET /imdb/episodes on the RTX server; never IMDb's website or internal
/// API). On iPhone the rating opens the title's IMDb page (the IMDb app if it is installed); the Apple TV has no web
/// browser, so it shows the rating only. Information courtesy of IMDb (https://www.imdb.com). Used with permission.
struct IMDbInfo: Equatable {
    let imdb: String
    let rating: Double?
    let votes: Int?
    let url: URL?

    init?(_ j: JSON) {
        guard let id = j["imdb"].string, id.hasPrefix("tt") else { return nil }
        imdb = id
        rating = j["rating"].double
        votes = j["votes"].int
        url = j["url"].string.flatMap(URL.init(string:))
    }

    /// "8.7" (no rating yet: nil).
    var ratingText: String? { rating.map { String(format: "%.1f", $0) } }
}

enum IMDb {
    /// The rating for a title from whatever the page knows: its IMDb or TMDB id, a PC film, an On Demand title
    /// ("movie:<id>" / "series:<id>"), or its name and year.
    static func lookup(_ base: URL?, imdb: String? = nil, tmdb: String? = nil, kind: String, title: String? = nil,
                       year: Int? = nil, film: String? = nil, od: String? = nil) async -> IMDbInfo? {
        guard let base else { return nil }
        var q = [URLQueryItem(name: "kind", value: kind)]
        if let imdb { q.append(URLQueryItem(name: "imdb", value: imdb)) }
        if let tmdb { q.append(URLQueryItem(name: "tmdb", value: tmdb)) }
        if let title { q.append(URLQueryItem(name: "title", value: title)) }
        if let year { q.append(URLQueryItem(name: "year", value: String(year))) }
        if let film { q.append(URLQueryItem(name: "film", value: film)) }
        if let od { q.append(URLQueryItem(name: "od", value: od)) }
        guard let j = try? await RTXAPI(base: base, quick: true).get("imdb", q) else { return nil }
        return IMDbInfo(j)
    }

    /// A season's episode ratings by episode number.
    static func episodes(_ base: URL?, imdb: String?, tmdb: String?, season: Int) async -> [Int: IMDbInfo] {
        guard let base, imdb != nil || tmdb != nil else { return [:] }
        var q = [URLQueryItem(name: "season", value: String(season))]
        if let imdb { q.append(URLQueryItem(name: "imdb", value: imdb)) }
        if let tmdb { q.append(URLQueryItem(name: "tmdb", value: tmdb)) }
        guard let j = try? await RTXAPI(base: base, quick: true).get("imdb/episodes", q) else { return [:] }
        var out: [Int: IMDbInfo] = [:]
        if case .object(let eps) = j["episodes"] {
            for (key, value) in eps {
                let parts = key.split(separator: "|")
                if parts.count == 2, Int(parts[0]) == season, let n = Int(parts[1]), let info = IMDbInfo(value) { out[n] = info }
            }
        }
        return out
    }
}

/// "IMDb 8.7" in the app's own badge style; on iPhone it opens the IMDb page.
struct IMDbBadge: View {
    let info: IMDbInfo

    var body: some View {
        #if os(iOS)
        if let url = info.url {
            Link(destination: url) { label }
                .accessibilityLabel("IMDb rating \(info.ratingText ?? "not rated"), opens IMDb")
        } else {
            label
        }
        #else
        label.accessibilityLabel("IMDb rating \(info.ratingText ?? "not rated")")
        #endif
    }

    private var label: some View {
        Badge(text: "IMDb " + (info.ratingText ?? "-"))
    }
}
