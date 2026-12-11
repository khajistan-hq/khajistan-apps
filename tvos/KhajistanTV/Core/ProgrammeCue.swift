import Foundation

/// The next programme of a Transmission slot loads early on the player behind, paused and
/// silent, so the cut at the end of a file shows it at once (the website's preload, video.html
/// TV_PRELOAD). Without it the picture held for the signing round trip and the load, about
/// 1.4 s on the website.
enum ProgrammeCue {
    /// How long before a file ends the next one starts loading (the website's TV_PRELOAD_LEAD_S).
    static let lead = 30.0

    /// Only the roster's next entry inside the same slot is cued. After the roster's last entry,
    /// what follows depends on the clock at the cut (the next strip, or the roster run round), so
    /// it loads at the cut, as before.
    static func cues(_ air: OnAir) -> Bool {
        air.rosterIndex < air.slot.programmes.count - 1
    }

    /// True once the file on screen has `lead` seconds or less to run.
    static func due(duration: Double, at time: Double) -> Bool {
        let left = duration - time
        return left.isFinite && left > 0 && left <= lead
    }

    /// The cut takes the cued programme only if it is the one `following()` hands over, cued
    /// under the tuning still on screen, and loaded. Anything else loads the old way.
    static func takes(cued: OnAir, cuedGeneration: Int, next: OnAir, generation: Int, ready: Bool) -> Bool {
        ready && cuedGeneration == generation
            && cued.date == next.date && cued.slot == next.slot && cued.rosterIndex == next.rosterIndex
            && cued.programmeId == next.programmeId && cued.seekTo == next.seekTo
    }
}
