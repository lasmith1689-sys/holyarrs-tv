import Foundation
import UIKit

/// Stuck automatic film upgrades, stopped by Afterglow itself (space keeper, 2026-12-02: "an automated approach ...
/// that won't require you to do the work"). An upgrade HolyArrs picked by itself that it then couldn't import sits at
/// "needs a decision" with its download on G: (Spider-Man's other edition: 70 GB, three times over). The PC finds the
/// ones stuck for a day (GET /space/stuck: films that already have a copy, never one Luke chose, at most 3, each handed
/// to one screen with a one-time token); this screen, with its own HolyArrs sign-in, answers HolyArrs' decision "stop"
/// (upgrades for that film stop; the copy in the library stays), removes the download with its files, and tells the
/// PC how it went (GET /space/done). Same pattern as AutoDelete.
enum SpaceKeeper {
    @MainActor private static var running = false

    @MainActor
    static func run(rtx: RTXServer, api: HolyArrs) async {
        guard !running, api.me?.canManage == true, let base = rtx.base else { return }
        running = true
        defer { running = false }
        let pc = RTXAPI(base: base, quick: true)
        guard let stuck = try? await pc.get("space/stuck") else { return }
        for item in stuck["items"].array {
            guard let slot = item["slot_id"].int, let token = item["token"].string else { continue }
            var ok = false
            var detail = ""
            do {
                _ = try await api.post("needs-decision/\(slot)/decide", ["action": "stop"])
                ok = true
                detail = "stopped upgrades for \(item["title"].string ?? "the film"); its copy stays"
                if let download = item["download_id"].int {
                    do {
                        _ = try await api.post("downloads/\(download)/remove",
                                               ["delete_files": true, "turn_down": true, "search_again": false])
                        detail += "; removed the download (\(item["gb"].double ?? 0) GB)"
                    } catch {
                        detail += "; the download stays (the PC's sweep clears it later): \(error.localizedDescription)"
                    }
                }
            } catch {
                detail = error.localizedDescription
            }
            _ = try? await pc.get("space/done", [
                URLQueryItem(name: "slot", value: String(slot)), URLQueryItem(name: "token", value: token),
                URLQueryItem(name: "ok", value: ok ? "1" : "0"),
                URLQueryItem(name: "detail", value: String(detail.prefix(300))),
                URLQueryItem(name: "who", value: UIDevice.current.name)])
        }
    }
}
