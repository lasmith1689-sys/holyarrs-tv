import SwiftUI

/// Automatic upgrades ask first (Luke, 2026-12-21: "I'm running out of space. App should ask before it updates any more
/// videos with higher res"). The PC holds every upgrade of a film already in the library that Luke didn't choose
/// (rtx-upscale-stream src/upgradewindow.py, GET /upgrades/waiting). Home lists each one with the copy it would replace
/// and what it does to free space, with Allow (it downloads now) and No (its download is removed).
struct UpgradeAsk: Identifiable, Hashable {
    let id: String  // the download's id on the PC
    let title: String
    let year: Int?
    let oldQuality: String
    let oldGB: Double?
    let newQuality: String
    let newGB: Double?
    let changeGB: Double?

    init?(_ j: JSON) {
        guard let id = j["nzo"].string else { return nil }
        self.id = id
        title = j["title"].string ?? "A film"
        year = j["year"].int
        oldQuality = (j["old_quality"].string ?? "").components(separatedBy: ",").first ?? ""
        oldGB = j["old_gb"].double
        newQuality = j["new_quality"].string ?? ""
        newGB = j["new_gb"].double
        changeGB = j["change_gb"].double
    }

    static func gb(_ v: Double?) -> String {
        guard let v else { return "? GB" }
        return v < 10 ? String(format: "%.1f GB", v) : String(format: "%.0f GB", v)
    }

    var name: String { year.map { "\(title) (\($0))" } ?? title }

    /// "720p (0.8 GB) to 1080p (10 GB) · Uses 9.6 GB more"
    var line: String {
        let from = "\(oldQuality.isEmpty ? "Now" : oldQuality) (\(UpgradeAsk.gb(oldGB)))"
        let to = "\(newQuality.isEmpty ? "new copy" : newQuality) (\(UpgradeAsk.gb(newGB)))"
        guard let c = changeGB else { return "\(from) to \(to)" }
        return "\(from) to \(to) · " + (c < 0 ? "Frees \(UpgradeAsk.gb(-c))" : "Uses \(UpgradeAsk.gb(c)) more")
    }
}

@MainActor
final class UpgradeAsks: ObservableObject {
    static let shared = UpgradeAsks()
    @Published private(set) var items: [UpgradeAsk] = []
    @Published private(set) var freeGB: Double?
    @Published private(set) var busy: Set<String> = []
    @Published private(set) var note: String?

    /// Read the PC's list (with the watchdog's report: on opening the app and every 5 minutes while it is open).
    func refresh(base: URL?) async {
        guard let base, let j = try? await RTXAPI(base: base, quick: true).get("upgrades/waiting") else { return }
        apply(j)
    }

    private func apply(_ j: JSON) {
        items = j["waiting"].array.compactMap(UpgradeAsk.init)
        if let f = j["free_gb"].double { freeGB = f }
    }

    func answer(_ item: UpgradeAsk, allow: Bool, base: URL?) async {
        guard let base, !busy.contains(item.id) else { return }
        busy.insert(item.id)
        defer { busy.remove(item.id) }
        do {
            let j = try await RTXAPI(base: base).get(allow ? "upgrades/allow" : "upgrades/decline",
                                                     [URLQueryItem(name: "nzo", value: item.id)])
            items = j["waiting"].array.compactMap(UpgradeAsk.init)
            note = allow ? "\(item.title) is downloading." : "\(item.title) stays as it is. Its download was removed."
        } catch {
            note = "Couldn't reach the PC. Try again."
            await refresh(base: base)
        }
    }
}

/// "146 GB free on the movie drive", wherever a download is chosen or approved (2026-12-25); gold when it is getting full.
struct FreeSpaceLine: View {
    static let lowGB = 100.0
    @ObservedObject private var asks = UpgradeAsks.shared

    var body: some View {
        if let gb = asks.freeGB {
            Label(FreeSpaceLine.text(gb), systemImage: "externaldrive")
                .font(.system(size: F(24), weight: .semibold))
                .foregroundStyle(gb < FreeSpaceLine.lowGB ? Theme.accent : Theme.dim)
        }
    }

    static func text(_ gb: Double) -> String { (gb < lowGB ? "Only " : "") + "\(Int(gb)) GB free on the movie drive" }
}

/// Home: the upgrades waiting for Luke's answer. Never over playback.
struct UpgradeAskCard: View {
    @ObservedObject private var asks = UpgradeAsks.shared
    @EnvironmentObject private var rtx: RTXServer

    var body: some View {
        if !asks.items.isEmpty || asks.note != nil {
            VStack(alignment: .leading, spacing: S(20)) {
                if !asks.items.isEmpty {
                    Text(asks.items.count == 1 ? "An upgrade is waiting for your OK" : "\(asks.items.count) upgrades are waiting for your OK")
                        .font(.system(size: F(34), weight: .bold))
                    Text("Nothing downloads until you allow it." + (asks.freeGB.map { " The movie drive has \(Int($0)) GB free." } ?? ""))
                        .font(.system(size: F(22))).foregroundStyle(Theme.dim)
                }
                ForEach(asks.items) { item in
                    VStack(alignment: .leading, spacing: S(10)) {
                        Text(item.name).font(.system(size: F(28), weight: .semibold)).lineLimit(1)
                        Text(item.line).font(.system(size: F(22))).foregroundStyle(Theme.dim)
                        HStack(spacing: S(24)) {
                            Button("Allow") { Task { await asks.answer(item, allow: true, base: rtx.base) } }
                                .prominentButton()
                            Button("No thanks", role: .destructive) { Task { await asks.answer(item, allow: false, base: rtx.base) } }
                                .softButton()
                        }
                        .font(.system(size: F(24), weight: .semibold))
                        .disabled(asks.busy.contains(item.id))
                        .tvFocusSection()
                    }
                }
                if let note = asks.note {
                    Text(note).font(.system(size: F(22))).foregroundStyle(Theme.accent)
                }
            }
            .padding(.horizontal, Theme.sidePadding)
        }
    }
}
