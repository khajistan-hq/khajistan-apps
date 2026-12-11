import Foundation

/// What the Receiver guide does with a region's read when it lands after a turn (Left or Right).
/// The turn shows the list the store holds, if any, at once; the read that follows decides
/// whether the rows change. Kept out of the view so each case has a host test.
enum GuideTurn {
    /// How the read ended.
    enum Read: Equatable {
        /// The region's channel ids, in order.
        case channels([String])
        /// The network or the server failed.
        case failed
        /// The store refused to hand the list out: the dial changed during the read.
        case refused
    }

    enum Outcome: Equatable {
        /// The rows on screen stand.
        case leave
        /// These ids replace the rows.
        case show([String])
        /// Show Loading and read the region again: the list on screen was the old dial's.
        case readAgain
    }

    /// `held` is what the turn showed (nil: it showed Loading). `retried` is true on the second
    /// read, which never asks for a third.
    static func outcome(held: [String]?, read: Read, retried: Bool = false) -> Outcome {
        switch read {
        case .channels(let ids): return ids == held ? .leave : .show(ids)
        // A failed read never blanks a list on screen; with none on screen, the region is empty.
        case .failed: return held == nil ? .show([]) : .leave
        case .refused: return retried ? .show([]) : .readAgain
        }
    }

    /// The row to light in `ids`: the one lit before (`lit`) while it is still listed, else the
    /// channel playing, else the first.
    static func litIndex(in ids: [String], lit: String?, playing: String) -> Int {
        lit.flatMap { ids.firstIndex(of: $0) } ?? ids.firstIndex(of: playing) ?? 0
    }
}
