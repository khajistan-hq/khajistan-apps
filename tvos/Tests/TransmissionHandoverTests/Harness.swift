import Foundation

// What a programme's end does to a Pause and to a channel change tuning behind it. The functions
// under test are lifted from TransmissionStore.swift by tvos/scripts/test-transmission-handover.sh.

@MainActor final class PlayerController {
    enum State { case idle, tuning, playing, paused }
    var state = State.idle
    var holdsSound = false, cued = false, cueReady = false, releasing = false
    var mayCross: (() -> Bool)?
    var onEnded: (() -> Void)?
    var url: URL?
    func attach(url: URL, seekTo: Double?, title: String, subtitle: String?, listen: Bool, fadeOut: Double?, fadeInOver: Double?, endTail: Double?, cross: Double?) {
        self.url = url
        state = .playing
    }
    func releaseSound() { holdsSound = false }
    func stop() { state = .idle; holdsSound = false; cued = false; url = nil }
}
struct Programme { let play_url: String }
struct Show { let name: String }
struct OnAir { let programme: Programme?; let show: Show?; let channelId: String; let seekTo: Double? }
@MainActor func onAir(_ url: String) -> OnAir { OnAir(programme: Programme(play_url: url), show: nil, channelId: "one", seekTo: 0) }
enum Transmission { static func route(for value: String) -> URL? { URL(string: value) } }
enum HandoverFade {
    static func fadeOut(_ air: OnAir) -> Double? { nil }
    static func fadeIn(_ air: OnAir, handover: Bool) -> Double? { nil }
    static func crossfade(_ air: OnAir) -> Double? { nil }
}
enum ProgrammeEnd { static func tail(_ air: OnAir) -> Double? { nil } }
enum ProgrammeCue {
    static func takes(cued: OnAir, cuedGeneration: Int, next: OnAir, generation: Int, ready: Bool) -> Bool { ready }
}
@MainActor enum StationClock {
    static var wait: Double?
    static var waitAsked = false
    static func stationMonth(_ now: Date) -> String { "month" }
    static func monthHandoverWait(after air: OnAir, at now: Date) -> Double? { waitAsked = true; return wait }
    static func following(_ air: OnAir, in p: Int, at now: Date) -> OnAir? { onAir("https://example.invalid/next") }
}
@MainActor final class TransmissionStore {
    enum Phase { case idle, onAir(OnAir), failed(String) }
    struct PendingSwitch { let channel: Int; let air: OnAir; let generation: Int }
    static func now() -> Date { Date() }
    static func dancerMayListen(_ air: OnAir, channel: Int) -> Bool { false }
    var phase = Phase.onAir(onAir("https://example.invalid/first"))
    let programming: Int? = 1
    let month: String? = "month"
    let playerA = PlayerController(), playerB = PlayerController()
    var aIsFront = true
    var player: PlayerController { aIsFront ? playerA : playerB }
    var incoming: PlayerController { aIsFront ? playerB : playerA }
    var generation = 0, channelNumber = 1, tuned = 0
    var cuesNext = true
    var cue: (air: OnAir, generation: Int)?
    var offAirWatch: Task<Void, Never>?, slotWatch: Task<Void, Never>?, cueWatch: Task<Void, Never>?, refusalWatch: Task<Void, Never>?
    /// While set, the address is held back, so a Pause can come first.
    var holdsAddress = false
    var addressAsked = false
    func carrier(for route: URL, generation gen: Int) async -> URL? {
        addressAsked = true
        while holdsAddress { await Task.yield() }
        return route
    }
    func tune(channel: Int) async { tuned += 1 }
    func cut(to next: OnAir, generation gen: Int) {}
    func swapLettingGo() {}
    func goOffAir(_ p: Int, channelId: String?, at date: Date, generation gen: Int) {}
    func crossesNow() -> Bool { false }
    func nowPlayingTitle(_ air: OnAir) -> String { "" }
    func watchSlotEnd(_ air: OnAir, generation gen: Int) {}
    func watchForCue(_ air: OnAir, generation gen: Int) {}
    func warmNeighbours() {}
    // PRODUCTION_HANDOVER
    // PRODUCTION_PLAY
    // PRODUCTION_COMMIT
    // PRODUCTION_BEGIN_TUNE
}

@MainActor func wait(_ ready: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(10)
    while !ready() {
        if ContinuousClock.now >= deadline { return false }
        await Task.yield()
    }
    return true
}

await Task { @MainActor in
    var failures = 0
    func report(_ ok: Bool, _ what: String) {
        print("\(ok ? "PASS" : "FAIL") \(what)")
        if !ok { failures += 1 }
    }

    let plain = TransmissionStore()
    plain.player.state = .playing
    await plain.handover()
    report(plain.player.state == .playing && plain.player.url?.lastPathComponent == "next", "a programme's end starts the next one")

    let paused = TransmissionStore()
    paused.player.state = .paused
    await paused.handover()
    report(paused.player.state == .paused && paused.player.url == nil, "a paused channel stays paused at the strip's end")

    // Pause pressed at the handover, while the next programme's address is asked for.
    let signing = TransmissionStore()
    signing.player.state = .playing
    signing.holdsAddress = true
    let handing = Task { await signing.handover() }
    let asked = await wait { signing.addressAsked }
    signing.player.state = .paused
    signing.holdsAddress = false
    await handing.value
    report(asked && signing.player.state == .paused && signing.player.url == nil, "a Pause while the next programme is fetched is kept")

    // Pause pressed in the seconds the month's last file waits for the turn.
    let month = TransmissionStore()
    month.player.state = .playing
    StationClock.wait = 0.2
    StationClock.waitAsked = false
    let turning = Task { await month.handover() }
    let waiting = await wait { StationClock.waitAsked }
    month.player.state = .paused
    await turning.value
    report(waiting && month.tuned == 0 && month.player.state == .paused, "a Pause before the month turns is kept")
    month.player.state = .playing
    await month.handover()
    report(month.tuned == 1, "and a playing channel tunes at the turn")
    StationClock.wait = nil

    // A programme ends while a channel change tunes behind it: the change still cuts in.
    let change = TransmissionStore()
    change.player.state = .playing
    let next = change.incoming
    next.holdsSound = true
    next.state = .tuning
    let pending = TransmissionStore.PendingSwitch(channel: 7, air: onAir("https://example.invalid/seven"), generation: change.generation)
    await change.handover()
    next.state = .playing
    change.commitSwitch(pending)
    report(change.channelNumber == 7 && change.player === next && !next.holdsSound && change.incoming.state == .idle,
           "a programme's end does not drop a channel change tuning behind it")

    // The programme cued behind is not a channel change: its handover goes on.
    let cued = TransmissionStore()
    cued.player.state = .playing
    cued.incoming.state = .tuning
    cued.incoming.holdsSound = true
    cued.incoming.cued = true
    cued.cue = (onAir("https://example.invalid/next"), 0)
    await cued.handover()
    report(cued.player.url?.lastPathComponent == "next" && cued.incoming.state == .idle, "a cue that is not ready does not hold up the handover")
    exit(failures == 0 ? 0 : 1)
}.value
