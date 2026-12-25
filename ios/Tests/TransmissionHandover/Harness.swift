import Foundation

// A Pause pressed on the lock screen while one programme hands over to the next. The functions
// under test are lifted from ios TransmissionStore.swift by ios/scripts/test-transmission-handover.sh.

@MainActor final class PlayerController {
    enum State { case idle, tuning, playing, paused }
    var state = State.playing
    var pausedByViewer = false, releasing = false
    var playInstead: (() -> Void)?
    var isJoining: (() -> Bool)?
    func settled(within limit: Duration) async {}
    var playsOutWhile: (() -> Bool)?
    var mayCross: (() -> Bool)?
    var onEnded: (() -> Void)?
    var url: URL?
    func pause() { pausedByViewer = true; state = .paused }
    func resume() {
        pausedByViewer = false
        if state != .playing { playInstead?() }
    }
    func stop() { state = .idle; pausedByViewer = false }
    func attach(url: URL, seekTo: Double?, title: String, subtitle: String?, fadeOut: Double?, fadeInOver: Double?, endTail: Double?, cross: Double?) {
        self.url = url
        state = .playing
    }
}
struct Programme: Equatable { let play_url: String }
struct Show: Equatable { let name: String }
struct OnAir: Equatable { let programme: Programme?; let show: Show?; let channelId: String; let seekTo: Double? }
@MainActor func onAir(_ url: String) -> OnAir { OnAir(programme: Programme(play_url: url), show: nil, channelId: "one", seekTo: 0) }
enum Transmission { static func route(for value: String) -> URL? { URL(string: value) } }
enum HandoverFade {
    static func fadeOut(_ air: OnAir) -> Double? { nil }
    static func fadeIn(_ air: OnAir, handover: Bool) -> Double? { nil }
    static func crossfade(_ air: OnAir) -> Double? { nil }
}
enum ProgrammeEnd { static func tail(_ air: OnAir) -> Double? { nil } }
enum ServerClock { static func now() -> Date { Date() } }
@MainActor enum StationClock {
    static var wait: Double?
    static var waitAsked = false
    static func stationMonth(_ now: Date) -> String { "month" }
    static func monthHandoverWait(after air: OnAir, at now: Date) -> Double? { waitAsked = true; return wait }
    static func following(_ air: OnAir, in p: Int, at now: Date) -> OnAir? { onAir("https://example.invalid/next") }
}
@MainActor final class AwakeHold { func end() {} }
@MainActor final class TransmissionStore {
    enum Phase: Equatable { case idle, tuning, onAir(OnAir), failed(String) }
    var phase = Phase.onAir(onAir("https://example.invalid/first"))
    let programming: Int? = 1
    let month: String? = "month"
    let playerA = PlayerController(), playerB = PlayerController()
    var aIsFront = true
    var player: PlayerController { aIsFront ? playerA : playerB }
    var behind: PlayerController { aIsFront ? playerB : playerA }
    var generation = 0, channelNumber = 1, tuned = 0
    var holdsAddress = false, addressAsked = false
    func beginTune() -> Int { generation += 1; return generation }
    func carrier(for route: URL, generation gen: Int) async -> URL? {
        addressAsked = true
        while holdsAddress { await Task.yield() }
        return route
    }
    func tune(channel: Int, keepingCard: Bool = false) async { tuned += 1 }
    func goOffAir(_ p: Int, channelId: String?, at date: Date, generation gen: Int) {}
    func crossesNow() -> Bool { false }
    func nowPlayingTitle(_ air: OnAir) -> String { "" }
    init() {
        // PRODUCTION_REMOTE_HOOK
    }
    // PRODUCTION_PAUSE
    // PRODUCTION_PLAY
    // PRODUCTION_HANDOVER
}

@MainActor func until(_ ready: () -> Bool) async -> Bool {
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

    // A file's end reads as paused on iPhone, and that must not hold the next programme up.
    let plain = TransmissionStore()
    plain.player.state = .paused
    await plain.handover()
    report(plain.player.state == .playing && plain.player.url?.lastPathComponent == "next", "a programme's end starts the next one")

    for crossing in [false, true] {
        let store = TransmissionStore()
        let lockScreen = store.player   // the player that last started: the lock screen's buttons reach it
        lockScreen.releasing = crossing
        store.holdsAddress = true
        let handing = Task { await store.handover() }
        let asked = await until { store.addressAsked }
        lockScreen.pause()
        store.holdsAddress = false
        await handing.value
        report(asked && store.player.state == .paused && store.playerA.url == nil && store.playerB.url == nil,
               "a lock-screen Pause while the next programme is fetched is kept" + (crossing ? ", in a crossfade" : ""))
        lockScreen.resume()
        let joined = await until { store.tuned == 1 }
        report(joined, "and Play joins the channel live" + (crossing ? ", in a crossfade" : ""))
    }

    // Pause on the screen between programmes, then Play on the lock screen.
    let onScreen = TransmissionStore()
    onScreen.holdsAddress = true
    let coming = Task { await onScreen.handover() }
    let askedAgain = await until { onScreen.addressAsked }
    onScreen.pause()
    onScreen.holdsAddress = false
    await coming.value
    onScreen.player.resume()
    let rejoined = await until { onScreen.tuned == 1 }
    report(askedAgain && onScreen.player.url == nil && rejoined, "a Pause on screen between programmes: the lock screen's Play joins live")
    // Inside a programme too: a transmission is joined where the clock has got to, not gone on with.
    let midFile = TransmissionStore()
    midFile.pause()
    midFile.player.resume()
    let midJoined = await until { midFile.tuned == 1 }
    report(midJoined, "and a Pause inside a programme: the lock screen's Play joins live")

    let month = TransmissionStore()
    StationClock.wait = 0.2
    StationClock.waitAsked = false
    let turning = Task { await month.handover() }
    let waiting = await until { StationClock.waitAsked }
    month.player.pause()
    await turning.value
    report(waiting && month.tuned == 0 && month.player.state == .paused, "a lock-screen Pause before the month turns is kept")
    let playing = TransmissionStore()
    await playing.handover()
    report(playing.tuned == 1, "and a playing channel tunes at the turn")
    exit(failures == 0 ? 0 : 1)
}.value
