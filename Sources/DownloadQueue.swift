import Foundation

/// Which downloads are waiting their turn (no UI, so the logic check on the Mac tests it). SABnzbd fetches one job
/// at a time, but HolyArrs reports every job in its queue as "downloading". Of those, one is the active job: the
/// one furthest in; when none has started (the active one just began, or finished or paused between two looks),
/// the soonest done, and failing that the first listed. Every other job with nothing in yet is queued.
/// Before the audit of 2026-11-28 the rule needed a job part way through, so the queue flipped to
/// "Downloading 0%" each time the active job finished or paused.
enum DownloadQueue {
    struct Job: Equatable {
        var downloading: Bool
        var progress: Double
        var eta: Int?
    }

    /// The indices of the queued jobs.
    static func queued(_ jobs: [Job]) -> Set<Int> {
        let dl = jobs.indices.filter { jobs[$0].downloading }
        guard dl.count > 1 else { return [] }
        let active = dl.max { a, b in
            let (ja, jb) = (jobs[a], jobs[b])
            if ja.progress != jb.progress { return ja.progress < jb.progress }
            let (ea, eb) = (ja.eta ?? .max, jb.eta ?? .max)
            if ea != eb { return ea > eb }
            return a > b  // the first listed wins a tie
        }
        return Set(dl.filter { $0 != active && jobs[$0].progress <= 0 })
    }
}
