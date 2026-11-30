import Foundation
import UIKit

/// The day-after delete of watched TV episodes, done by Afterglow itself (2026-11-30): HolyArrs makes API keys only
/// after a password check and Luke signs in with Plex, so the PC can't sign in to HolyArrs on its own. The PC still
/// decides what is due (GET /autodelete/due: watched to the end a day ago on any screen, not kept, not played again,
/// not streaming now, never films, at most 3 at a time, each handed to one screen); this screen deletes each with
/// its own HolyArrs sign-in, the same call as HolyArrs' own "Delete episode" (POST /titles/{id}/delete with
/// episode_ids: the file goes to HolyArrs' holding folder for 7 days and the episode stops being kept up to date, so
/// it isn't fetched again), and tells the PC how it went (GET /autodelete/done). The PC answers nothing unless Luke
/// has turned the delete on (G:\UpscaleSpike\autodelete.json).
enum AutoDelete {
    @MainActor private static var running = false

    /// One look. Only for someone who may manage the Library (HolyArrs refuses a delete otherwise).
    @MainActor
    static func run(rtx: RTXServer, api: HolyArrs) async {
        guard !running, api.me?.canManage == true, let base = rtx.base else { return }
        running = true
        defer { running = false }
        let pc = RTXAPI(base: base, quick: true)
        guard let due = try? await pc.get("autodelete/due") else { return }
        for item in due["items"].array {
            guard let key = item["key"].string, let token = item["token"].string,
                  let title = item["title_id"].int, let episode = item["item_id"].int else { continue }
            var ok = false
            var detail = ""
            do {
                let r = try await api.post("titles/\(title)/delete",
                                           ["episode_ids": [episode], "delete_files": true, "apply": true])
                let held = r["held"].array.compactMap { $0["path"].string }
                // Nothing held means the file stays (HolyArrs didn't import it): a failure, so the PC backs off and
                // stops after five tries instead of handing it out every hour (audit 2026-11-30b).
                ok = !held.isEmpty
                detail = ok ? "held 7 days: " + held.joined(separator: "; ")
                    : "HolyArrs held nothing (a file it didn't import is never touched)"
            } catch {
                detail = error.localizedDescription
            }
            _ = try? await pc.get("autodelete/done", [
                URLQueryItem(name: "key", value: key), URLQueryItem(name: "token", value: token),
                URLQueryItem(name: "ok", value: ok ? "1" : "0"),
                URLQueryItem(name: "detail", value: String(detail.prefix(300))),
                URLQueryItem(name: "who", value: UIDevice.current.name)])
        }
    }
}
