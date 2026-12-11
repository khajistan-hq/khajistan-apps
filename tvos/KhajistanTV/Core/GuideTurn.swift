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

    /// The stepping list after a read that lands once the viewer has picked from the rows: the
    /// read's ids, whatever their number, when the list still is the one the rows showed
    /// (`held`); nil leaves the list. Zero or one channel is a real answer: the controls
    /// withdrew the rest, and Left and Right must not step to them.
    static func steppingList(_ list: [String], held: [String]?, read: Read) -> [String]? {
        guard case .channels(let ids) = read, list == held else { return nil }
        return ids
    }

    /// The index Left (-1) or Right (+1) tunes in `ids` from the channel playing. A channel the
    /// list no longer holds (a late read dropped it) steps to the list's first or last, so the
    /// remote never goes dead; nil only when there is nowhere else to go.
    static func stepIndex(in ids: [String], from: String, delta: Int) -> Int? {
        if let position = ids.firstIndex(of: from) {
            guard ids.count > 1 else { return nil }
            return (position + delta % ids.count + ids.count) % ids.count
        }
        guard !ids.isEmpty else { return nil }
        return delta > 0 ? 0 : ids.count - 1
    }

    /// The row to light in `ids`: the one lit before (`lit`) while it is still listed, else the
    /// channel playing, else the first.
    static func litIndex(in ids: [String], lit: String?, playing: String) -> Int {
        lit.flatMap { ids.firstIndex(of: $0) } ?? ids.firstIndex(of: playing) ?? 0
    }
}
