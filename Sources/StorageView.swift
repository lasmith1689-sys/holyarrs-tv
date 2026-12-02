import SwiftUI

/// Storage (space keeper, 2026-12-02): the PC's drives, what it cleared on its own (download folders nobody knew
/// about, held a few days first), recordings, automatic upgrades waiting for room, and the biggest films on G: with
/// Move to D: (HolyArrs' own move, with this screen's sign-in). Films are never moved or removed on their own: only
/// from here, after a confirmation. GET /space on the PC.
struct StorageView: View {
    @EnvironmentObject private var rtx: RTXServer
    @EnvironmentObject private var api: HolyArrs
    @State private var space: JSON?
    @State private var loading = true
    @State private var error: String?
    @State private var note: String?
    @State private var moving: JSON?
    @State private var moved: Set<Int> = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: S(24)) {
                Text("Storage").font(.system(size: F(64), weight: .bold))
                if let note { Text(note).foregroundStyle(Theme.accent).accessibilityIdentifier("storageNote") }
                if let s = space {
                    ForEach(s["drives"].array.indices, id: \.self) { i in DriveRow(d: s["drives"].array[i]) }
                    Text(cleared(s)).font(.title3).foregroundStyle(Theme.dim).accessibilityIdentifier("storageCleared")
                    let stopped = s["stopped_week"].array.compactMap { $0["title"].string }
                    if !stopped.isEmpty {
                        Text("Stopped \(stopped.count) stuck upgrade\(stopped.count == 1 ? "" : "s") this week (the copy in the library stays): "
                             + stopped.joined(separator: ", "))
                            .foregroundStyle(Theme.dim)
                    }
                    if !s["upgrades_waiting_for_room"].array.isEmpty {
                        Text("\(s["upgrades_waiting_for_room"].array.count) automatic upgrade(s) paused until G: has \(s["min_free_gb"].int ?? 150) GB to spare.")
                            .foregroundStyle(Theme.dim)
                    }
                    Text("Biggest films on G:").font(.system(size: F(36), weight: .semibold)).padding(.top, S(20))
                    ForEach(s["biggest_films"].array.indices, id: \.self) { i in
                        let f = s["biggest_films"].array[i]
                        FilmSpaceRow(f: f, moved: moved.contains(f["title_id"].int ?? -1),
                                     canMove: api.me?.canManage == true && s["move_to"]["library_folder_id"].int != nil) {
                            moving = f
                        }
                    }
                } else {
                    LoadState(loading: loading, error: error)
                }
            }
            .padding(.horizontal, Theme.sidePadding)
            .padding(.vertical, S(40))
        }
        .confirmationDialog("Move \(moving?["title"].string ?? "this film") to D:?",
                            isPresented: Binding(get: { moving != nil }, set: { if !$0 { moving = nil } }),
                            titleVisibility: .visible) {
            Button("Move to D:") { if let f = moving { Task { await move(f) } } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("HolyArrs moves the file to the hard drive (\(String(format: "%.0f", moving?["gb"].double ?? 0)) GB). It still plays from there.")
        }
        .task(id: rtx.address) { await load() }
        .refreshable { await load() }
    }

    private func cleared(_ s: JSON) -> String {
        var bits: [String] = []
        let week = s["swept_week_gb"].double ?? 0
        bits.append(week > 0 ? "Cleared \(String(format: "%.0f", week)) GB of forgotten downloads this week"
                             : "No forgotten downloads this week")
        if let held = s["held_gb"].double, held >= 1 {
            bits.append("\(String(format: "%.0f", held)) GB held \(s["hold_days"].int ?? 3) days before it goes")
        }
        if let rec = s["recordings_gb"].double { bits.append("recordings \(String(format: "%.0f", rec)) GB") }
        return bits.joined(separator: " · ")
    }

    private func load() async {
        defer { loading = false }
        guard let base = rtx.base else { error = "The PC isn't answering."; return }
        do {
            space = try await RTXAPI(base: base, quick: true).get("space")
            error = nil
        } catch {
            if space == nil { self.error = error.localizedDescription }
        }
    }

    private func move(_ f: JSON) async {
        guard let title = f["title_id"].int, let folder = space?["move_to"]["library_folder_id"].int else { return }
        do {
            _ = try await api.post("titles/\(title)/move", ["library_folder_id": folder, "apply": true])
            moved.insert(title)
            note = "Moving \(f["title"].string ?? "it") to D:. It keeps playing while HolyArrs copies it."
        } catch APIError.server(let code, let body) {
            let why = (try? JSON.parse(Data(body.utf8)))?["error"].string ?? body
            note = code == 403 ? "Only someone who manages the Library can move films." : "Couldn't move it: \(why)"
        } catch {
            note = "Couldn't move it: \(error.localizedDescription)"
        }
    }
}

struct DriveRow: View {
    let d: JSON

    var body: some View {
        let free = d["free_gb"].int ?? 0
        let low = free < (d["warn_gb"].int ?? 0)
        AdaptiveStack(spacing: S(30)) {
            VStack(alignment: .leading, spacing: S(6)) {
                Text(d["drive"].string ?? "?").font(.system(size: F(30), weight: .semibold))
                Text(d["what"].string ?? "").font(.callout).foregroundStyle(Theme.dim).lineLimit(1)
            }
            Spacer()
            Text("\(free) GB free of \(d["total_gb"].int ?? 0) GB")
                .font(.system(size: F(26), weight: low ? .bold : .regular))
                .foregroundStyle(low ? Theme.accent : Color.white)
        }
        .padding(.vertical, S(8))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("driveRow")
    }
}

struct FilmSpaceRow: View {
    let f: JSON
    let moved: Bool
    let canMove: Bool
    let move: () -> Void

    var body: some View {
        AdaptiveStack(spacing: S(30)) {
            VStack(alignment: .leading, spacing: S(6)) {
                Text([f["title"].string, f["year"].int.map { "(\($0))" }].compactMap { $0 }.joined(separator: " "))
                    .font(.system(size: F(28), weight: .semibold)).lineLimit(1)
                Text([f["resolution"].int.map { $0 >= 2160 ? "4K" : "\($0)p" }, f["rules"].string].compactMap { $0 }
                        .joined(separator: " · "))
                    .font(.callout).foregroundStyle(Theme.dim).lineLimit(1)
            }
            Spacer()
            HStack(spacing: S(30)) {
                Badge(text: moved ? "MOVING" : String(format: "%.0f GB", f["gb"].double ?? 0))
                if canMove && !moved {
                    Button(action: move) { Label("Move to D:", systemImage: "externaldrive") }
                        .accessibilityIdentifier("moveToD-\(f["title_id"].int ?? 0)")
                }
            }
        }
        .padding(.vertical, S(10))
        .tvFocusSection()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("filmSpaceRow")
    }
}
