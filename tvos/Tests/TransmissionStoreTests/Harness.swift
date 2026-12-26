import AVFoundation
import Foundation
import MediaPlayer
import ObjectiveC
import UIKit

// The apps' own TransmissionStore, PlayerController, AuthStore and Core, built for a Mac by
// tvos/scripts/test-transmission-store.sh. Only the network, the keychain, the audio session and
// the app model around them are stand-ins. No sound: what plays is a silent file.

/// macOS has no audio session.
final class AVAudioSession: @unchecked Sendable {
    enum Category { case playback }
    enum Mode { case moviePlayback }
    static func sharedInstance() -> AVAudioSession { AVAudioSession() }
    func setCategory(_ category: Category, mode: Mode? = nil) throws {}
    func setActive(_ active: Bool) throws {}
}
@MainActor enum Keychain {
    static var values: [String: Data] = [:]
    static func read(_ account: String) -> Data? { values[account] }
    static func write(_ data: Data, account: String, shared: Bool = false) throws { values[account] = data }
    static func delete(_ account: String) { values.removeValue(forKey: account) }
}

/// The site and the database: a month's schedule, behind a password or not, and the signer.
final class Site: URLProtocol, @unchecked Sendable {
    static let lock = NSLock()
    nonisolated(unsafe) static var password: String?
    /// Set to answer the schedule with this status; 0 fails the connection.
    nonisolated(unsafe) static var status: Int?
    nonisolated(unsafe) static var holdsSchedule = false
    nonisolated(unsafe) static var holdsSigner = false
    nonisolated(unsafe) static var signerFails = false
    nonisolated(unsafe) static var schedules = 0
    nonisolated(unsafe) static var signings = 0
    nonisolated(unsafe) static var month = Data()
    static func set(_ change: () -> Void) { lock.withLock(change) }
    static var asked: (schedules: Int, signings: Int) { lock.withLock { (schedules, signings) } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let path = request.url!.path
        let given = request.value(forHTTPHeaderField: "Authorization")
        if path.contains("/programming-") {
            var status = 200, held = false
            Self.set {
                let opens = Self.password.map { given == Transmission.basicAuthorization(user: KJConfig.previewUser, password: $0) } ?? true
                status = Self.status ?? (opens ? 200 : 401)
                // Held only once it carries a password: the answer under test.
                held = Self.holdsSchedule && given != nil
                Self.schedules += 1
            }
            let body = status == 200 ? Self.month : Data()
            if held { hold({ Self.holdsSchedule }) { self.answer(status, body) } } else { answer(status, body) }
        } else if path.hasSuffix("/tv-play") {
            Self.set { Self.signings += 1 }
            hold({ Self.holdsSigner }) { self.answer(Self.signerFails ? 500 : 200, Data((Self.signerFails ? "{}" : #"{"url":"https://media.invalid/file.m4a"}"#).utf8)) }
        } else {
            answer(200, Data("{}".utf8))
        }
    }
    private func hold(_ holds: @escaping () -> Bool, then go: @escaping () -> Void) {
        guard Self.lock.withLock(holds) else { return go() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.02) { self.hold(holds, then: go) }
    }
    private func answer(_ status: Int, _ body: Data) {
        guard status > 0 else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}
extension URLSessionConfiguration {
    @objc dynamic class func kjStubbed() -> URLSessionConfiguration {
        let config = kjStubbed()   // the original, once exchanged
        config.protocolClasses = [Site.self]
        return config
    }
}

/// The parts of the app model the password's closure touches; the closure is AppModel's own.
@MainActor final class Neighbour {
    var stops = 0
    func clearPreviewSession() {}
    func previewCredentialDidChange() {}
    func credentialDidChange() -> Bool { false }
    enum Source { case live(Int) }
    var source: Source?
    var pip: Neighbour?
    var controller: Neighbour { self }
    func stop() { stops += 1 }
}
@MainActor final class AppModel {
    let auth = AuthStore()
    let transmission: TransmissionStore
    let browser = Neighbour(), reading = Neighbour(), receiver = Neighbour(), tuner = Neighbour()
    var receiverPath: [Int] = []
    var radioAway: Neighbour?, transmissionPiP: Neighbour?
    init() {
        transmission = TransmissionStore(auth: auth)
        // PRODUCTION_PASSWORD_CLOSURE
    }
    // PRODUCTION_ACCESS
}

@MainActor func until(_ seconds: Double = 60, _ ready: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(seconds)
    while !ready() {
        if ContinuousClock.now >= deadline { return false }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return true
}
/// Long enough for a tune nobody should have started to have asked the signer.
@MainActor func quiet() async { try? await Task.sleep(for: .milliseconds(600)) }

/// Two minutes of one small picture and no sound track: a player keeps time on it with no audio
/// device, which a CI runner may not have.
func silentFile() async -> URL {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("kj-silent-\(UUID().uuidString).mov")
    let writer = try! AVAssetWriter(outputURL: file, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64])
    let frames = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
    writer.add(input)
    writer.startWriting()
    writer.startSession(atSourceTime: .zero)
    var picture: CVPixelBuffer?
    CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &picture)
    for second in 0...120 {
        while !input.isReadyForMoreMediaData { try? await Task.sleep(for: .milliseconds(2)) }
        frames.append(picture!, withPresentationTime: CMTime(value: CMTimeValue(second), timescale: 1))
    }
    input.markAsFinished()
    await writer.finishWriting()
    return file
}

@main @MainActor struct TransmissionStoreHarness {
    static var failures = 0
    static func report(_ ok: Bool, _ what: String) {
        print("\(ok ? "PASS" : "FAIL") \(what)")
        if !ok { failures += 1 }
    }
    static func model(password: String? = nil) -> AppModel {
        let session = Session(accessToken: "token", refreshToken: "refresh", expiresAt: .distantFuture, email: "a@example.invalid", userId: "a")
        Keychain.values = ["session": try! JSONEncoder().encode(session)]
        if let password { Keychain.values["preview"] = Data(password.utf8) }
        Site.set { Site.password = nil; Site.status = nil; Site.holdsSchedule = false; Site.holdsSigner = false }
        return AppModel()
    }

    static func main() async {
        // The schedule kept on the device must be this run's own, never the user's.
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].path
        guard let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
              caches.hasPrefix(URL(fileURLWithPath: home).standardizedFileURL.path) else {
            print("FAIL run this through test-transmission-store.sh"); exit(2)
        }
        method_exchangeImplementations(
            class_getClassMethod(URLSessionConfiguration.self, NSSelectorFromString("ephemeralSessionConfiguration"))!,
            class_getClassMethod(URLSessionConfiguration.self, #selector(URLSessionConfiguration.kjStubbed))!)
        URLProtocol.registerClass(Site.self)

        // One channel, two one-hour programmes round every day near this one.
        let days = (-2...2).map { offset -> String in
            let iso = StationClock.stationNow(Date().addingTimeInterval(Double(offset) * 86_400)).iso
            let roster = Array(repeating: "0,1", count: 12).joined(separator: ",")
            return #"{"date":"\#(iso)","channels":{"one":[{"start":"00:00","start_minute":0,"minutes":1440,"show":"s","programmes":[\#(roster)]}]}}"#
        }
        let programmes = ["p0", "p1"].map {
            #""\#($0)":{"id":"\#($0)","title":"\#($0)","seconds":3600,"show":"s","play_url":"https://\#(SupabaseRoute.host)/functions/v1/tv-play?id=\#($0)"}"#
        }
        Site.month = Data(#"{"_meta":{"channels":[{"id":"one","number":1,"name":"Channel 1"}]},"shows":{"s":{"slug":"s","name":"Show"}},"programme_order":["p0","p1"],"programmes":{\#(programmes.joined(separator: ","))},"days":[\#(days.joined(separator: ","))]}"#.utf8)

        await schedule()
        #if STORE_TVOS
        // Days up to today only, so this body is the current month on any date.
        let whole = Site.month
        Site.month = Data(#"{"_meta":{"channels":[{"id":"one","number":1,"name":"Channel 1"}]},"shows":{"s":{"slug":"s","name":"Show"}},"programme_order":["p0","p1"],"programmes":{\#(programmes.joined(separator: ","))},"days":[\#(days.prefix(3).joined(separator: ","))]}"#.utf8)
        await turn()
        Site.month = whole
        #endif
        let file = await silentFile()
        defer { try? FileManager.default.removeItem(at: file) }
        await fade(file)
        #if !STORE_TVOS
        await lockScreen(file)
        #endif
        exit(failures == 0 ? 0 : 1)
    }

    // MARK: The month held

    static func schedule() async {
        for (status, wanted) in [(401, "the password no longer opens it"), (404, "it is withdrawn")] {
            let app = model(password: "one")
            Site.set { Site.password = "one" }
            await app.transmission.loadSchedule()
            let held = app.transmission.schedule == .ready && app.transmission.programming != nil
            app.transmission.testAge()
            Site.set { Site.status = status }
            await app.transmission.loadSchedule()
            let state = app.transmission.schedule
            let said = status == 404 ? state == .noSchedule : { if case .needsPreviewPassword(.some) = state { return true } else { return false } }()
            report(held && said && app.transmission.programming == nil, "a refresh answered \(status) takes the month off the screen: \(wanted)")
        }
        for status in [0, 503] {
            let app = model(password: "one")
            Site.set { Site.password = "one" }
            await app.transmission.loadSchedule()
            app.transmission.testAge()
            Site.set { Site.status = status }
            let before = Site.asked.schedules
            await app.transmission.loadSchedule()
            report(Site.asked.schedules > before && app.transmission.schedule == .ready && app.transmission.programming != nil,
                   "a refresh that \(status == 0 ? "could not connect" : "met a server fault") keeps the month held")
        }
        // Withdrawn under a programme: its end asks again and says why, once.
        do {
            let app = model(password: "one"), store = app.transmission
            Site.set { Site.password = "one" }
            await store.tune(channel: 1)
            let up = { if case .onAir = store.phase { return true } else { return false } }
            let wasUp = up()
            store.testAge()
            Site.set { Site.status = 401 }
            await store.loadSchedule()
            store.player.state = .playing   // the file played on to its end
            let dropped = store.programming == nil && up(), before = Site.asked.schedules
            await store.handover()
            let asked = Site.asked.schedules
            await quiet()
            report(wasUp && dropped && asked > before && store.phase == .failed("The schedule has not loaded."),
                   "a programme whose month was withdrawn ends by asking again, and the screen says why")
            await store.handover()
            await quiet()
            report(Site.asked.schedules == asked, "and a schedule that stays refused is not asked for over and over")
            store.stop()
        }
        // Cleared, wrong, and another that opens it.
        for next in [nil, "wrong", "two"] as [String?] {
            let app = model(password: "one")
            Site.set { Site.password = "one" }
            await app.transmission.loadSchedule()
            let held = app.transmission.programming != nil
            Site.set { Site.password = "two" }
            if let next { app.auth.setPreviewPassword(next) } else { app.auth.clearPreviewPassword() }
            let gone = app.transmission.programming == nil && app.transmission.schedule != .ready
            let settled = await until {
                switch app.transmission.schedule {
                case .ready: return next == "two"
                case .needsPreviewPassword(let message): return next == nil ? message == nil : next == "wrong" && message != nil
                default: return false
                }
            }
            report(held && gone && settled, "a password \(next.map { "changed to \($0 == "two" ? "one that opens it" : "a wrong one")" } ?? "cleared") takes the gated month at once, and the page says what follows")
        }
        // Signing out clears the password too.
        do {
            let app = model(password: "one")
            Site.set { Site.password = "one" }
            await app.transmission.loadSchedule()
            await app.auth.signOut()
            let gone = app.transmission.programming == nil
            // The reload that signing out starts is answered before the next case counts requests.
            let settled = await until { app.transmission.schedule == .needsPreviewPassword(nil) }
            report(gone && settled, "signing out takes the gated month")
        }
        // A month anyone can read is not the password's.
        do {
            let app = model(password: "one")
            await app.transmission.loadSchedule()
            let before = Site.asked.schedules
            app.auth.setPreviewPassword("two")
            await quiet()
            report(app.transmission.schedule == .ready && app.transmission.programming != nil && Site.asked.schedules == before,
                   "a month anyone can read stays when the password changes")
        }
        // Cleared while the month it opens is on its way.
        do {
            let app = model(password: "one")
            Site.set { Site.password = "one"; Site.holdsSchedule = true }
            let before = Site.asked.schedules
            let loading = Task { await app.transmission.loadSchedule() }
            let asked = await until { Site.asked.schedules == before + 2 }
            app.auth.clearPreviewPassword()
            Site.set { Site.holdsSchedule = false }
            await loading.value
            report(asked && app.transmission.programming == nil && app.transmission.schedule == .needsPreviewPassword(nil),
                   "a month on its way when its password is cleared is not taken in")
        }
    }

    #if STORE_TVOS
    /// The month after is held with its own password mark, or none, and keeps it when the clock turns.
    static func turn() async {
        for open in [true, false] {
            let app = model(password: "one"), store = app.transmission
            Site.set { Site.password = "one" }
            await store.loadSchedule()
            if open { Site.set { Site.password = nil } }   // the schedule became public
            let brought = await store.testFetchNext()
            store.testTurn()
            let before = Site.asked.schedules
            await store.loadSchedule()
            let promoted = Site.asked.schedules == before && store.schedule == .ready
            app.auth.clearPreviewPassword()
            let held = store.programming != nil
            report(brought && promoted && held == open,
                   open ? "a public month taken in at the turn stays when the old password is cleared"
                        : "a month its password opened goes with the password, also after the turn")
            await quiet()   // what clearing the password asked for is in before the app goes
            withExtendedLifetime(app) {}
        }
        // This month is public and the one after is not: only that one goes.
        let app = model(password: "one"), store = app.transmission
        await store.loadSchedule()
        Site.set { Site.password = "one" }
        let brought = await store.testFetchNext()
        let held = store.nextProgramming != nil
        app.auth.clearPreviewPassword()
        report(brought && held && store.nextProgramming == nil && store.programming != nil,
               "a month after that the password opened goes with it, and the public month held stays")
        await quiet()
        withExtendedLifetime(app) {}
    }
    #endif

    // MARK: The crossfade's outgoing file

    static func fade(_ file: URL) async {
        let player = PlayerController()
        player.attach(url: file, seekTo: nil, title: "", subtitle: nil)
        let up = await until { player.state == .playing && player.player.volume > 0.99 }
        player.testLetGo(over: 60)
        let fell = await until(10) { player.player.volume < 0.995 }
        player.pause()
        let left = player.player.volume
        player.resume()
        let on = await until { player.state == .playing }
        var top = player.player.volume
        let fallsOn = await until(10) { top = max(top, player.player.volume); return player.player.volume < left - 0.01 }
        report(up && fell && on && fallsOn && top <= left + 0.001 && left > 0.5 && player.player.volume > 0.3,
               "an outgoing file paused and played again goes on falling from where it was (\(left) then \(player.player.volume))")
        player.stop()
    }

    #if !STORE_TVOS
    // MARK: Play from the lock screen, iPhone

    static var card: String? { MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyTitle] as? String }

    /// iOS suspends a paused app: the lock screen's Play holds it awake until the sound is on.
    static func awake(_ file: URL) async {
        let phone = UIApplication.shared
        for ending in ["plays", "fails", "runs out of time"] {
            let (app, store) = await onAir(file)
            PlayerController.testActive?.pause()
            let begun = phone.begun, player = store.player
            var stoppedFirst = true
            phone.onBegin = { stoppedFirst = player.player.currentItem == nil }
            Site.set { Site.holdsSigner = true }
            let before = Site.asked.signings
            PlayerController.testActive?.resume()
            let joining = await until { Site.asked.signings == before + 1 }
            let held = phone.begun == begun + 1 && phone.held.count == 1 && !stoppedFirst && card != nil
            if ending == "fails" { Site.set { Site.signerFails = true } }
            if ending == "runs out of time" {
                phone.expire?()
                report(joining && held && phone.held.isEmpty, "a rejoin that runs out of time lets go at once")
            }
            Site.set { Site.holdsSigner = false }
            if ending == "plays" {
                _ = await until { store.player.player.currentItem != nil }
                store.player.attach(url: file, seekTo: nil, title: "up", subtitle: nil)
            }
            let ended = await until(20) { phone.held.isEmpty }
            if ending == "plays" { report(joining && held && ended && store.player.state == .playing && card == "up", "the lock screen's Play holds the app awake from before the old file stops until the new one plays, its card up throughout") }
            if ending == "fails" { report(joining && held && ended && card == nil, "a rejoin that fails lets go, and takes its card down") }
            Site.set { Site.signerFails = false }
            phone.onBegin = nil
            store.stop()
            withExtendedLifetime(app) {}
        }
    }

    /// Tuned, then handed a real silent file so it is really playing.
    static func onAir(_ file: URL) async -> (AppModel, TransmissionStore) {
        let app = model()
        await app.transmission.tune(channel: 1)
        app.transmission.player.attach(url: file, seekTo: nil, title: "", subtitle: nil)
        _ = await until { app.transmission.player.state == .playing }
        return (app, app.transmission)
    }

    static func lockScreen(_ file: URL) async {
        for way in ["the lock screen's Pause", "the Pause on screen", "a phone call or headphones pulled out"] {
            let (app, store) = await onAir(file)
            let playing = store.player.state == .playing && PlayerController.testActive === store.player
            switch way {
            case "the lock screen's Pause": PlayerController.testActive?.pause()
            case "the Pause on screen": store.pause()
            default: store.player.player.pause()   // the system stops AVPlayer under the app
            }
            let paused = await until { store.player.state == .paused }
            let before = Site.asked.signings
            PlayerController.testActive?.resume()
            let joined = await until(10) { Site.asked.signings == before + 1 }
            report(playing && paused && joined, "after \(way), the lock screen's Play joins the channel live")
            store.stop()
            withExtendedLifetime(app) {}
        }
        // A Play while it plays, and one after the channel was turned off, tune nothing.
        do {
            let (app, store) = await onAir(file)
            _ = await until { store.player.player.volume > 0.99 }
            let before = Site.asked.signings
            PlayerController.testActive?.resume()
            let heard = store.player.player.volume
            await quiet()
            report(Site.asked.signings == before && store.player.state == .playing && heard > 0.99 && store.player.player.volume > 0.99,
                   "a Play sent while it plays changes nothing, the sound included (\(heard))")
            store.stop()
            PlayerController.testActive?.resume()
            await quiet()
            report(Site.asked.signings == before && store.phase == .idle, "a channel turned off is not started by the lock screen")
            withExtendedLifetime(app) {}
        }
        await awake(file)
        // The headphones' one button while the channel is joining pauses it, and again joins it.
        do {
            let (app, store) = await onAir(file)
            PlayerController.testActive?.pause()
            Site.set { Site.holdsSigner = true }
            let before = Site.asked.signings
            PlayerController.testActive?.toggle()
            let joining = await until { Site.asked.signings == before + 1 }
            PlayerController.testActive?.toggle()
            Site.set { Site.holdsSigner = false }
            await quiet()
            let held = Site.asked.signings == before + 1 && store.player.state == .paused && store.player.player.currentItem == nil
            PlayerController.testActive?.toggle()
            let joined = await until(10) { Site.asked.signings == before + 2 && store.player.player.currentItem != nil }
            report(joining && held && joined, "one button: Play joins, a press while it joins pauses, the next joins again")
            store.stop()
            withExtendedLifetime(app) {}
        }
        // A signal that failed to start is tried again by one press, not two.
        do {
            let (app, store) = await onAir(file)
            store.player.state = .failed("The signal did not start.")
            let before = Site.asked.signings
            PlayerController.testActive?.toggle()
            let joined = await until(10) { Site.asked.signings == before + 1 }
            report(joined, "one button: a press on a signal that failed tries it again")
            store.stop()
            withExtendedLifetime(app) {}
        }
        // Play then Pause before the join has begun: the Pause is the last word. Then Play joins.
        do {
            let (app, store) = await onAir(file)
            PlayerController.testActive?.pause()
            let before = Site.asked.signings
            PlayerController.testActive?.resume()
            PlayerController.testActive?.pause()
            await quiet()
            let held = Site.asked.signings == before && store.player.state == .paused && UIApplication.shared.held.isEmpty
            PlayerController.testActive?.resume()
            let joined = await until(10) { Site.asked.signings == before + 1 }
            report(held && joined, "a Pause straight after the lock screen's Play is kept, and the next Play joins")
            store.stop()
            withExtendedLifetime(app) {}
        }
        // The crossfade: the lock screen reaches the outgoing file until the next one starts.
        for swapped in [false, true] {
            let (app, store) = await onAir(file)
            let outgoing = store.player
            outgoing.testLetGo(over: 60)
            Site.set { Site.holdsSigner = true }
            var before = Site.asked.signings
            let handing = Task { if swapped { await store.handover() } }
            let ready = await until { !swapped || (Site.asked.signings == before + 1 && store.player !== outgoing) }
            store.pause()
            await quiet()   // the outgoing file's own watch has looked again
            let held = outgoing.state == .paused && outgoing.player.currentItem != nil && PlayerController.testActive === outgoing
            Site.set { Site.holdsSigner = false }
            await handing.value
            before = Site.asked.signings
            PlayerController.testActive?.resume()
            let joined = await until(10) { Site.asked.signings == before + 1 }
            report(ready && held && joined, "a Pause on screen in a crossfade, the outgoing file \(swapped ? "behind" : "in front"): the headphones' Play joins live")
            store.stop()
            withExtendedLifetime(app) {}
        }
        // Anything that is not the Transmission goes on from where it paused.
        do {
            let clip = PlayerController()
            clip.attach(url: file, seekTo: nil, title: "", subtitle: nil, isLive: false)
            _ = await until { clip.state == .playing && clip.player.currentTime().seconds > 0.2 }
            let item = clip.player.currentItem, before = Site.asked.signings
            clip.pause()
            let place = clip.player.currentTime().seconds
            PlayerController.testActive?.resume()
            let on = await until { clip.state == .playing }
            report(on && clip.player.currentItem === item && clip.player.currentTime().seconds >= place && Site.asked.signings == before,
                   "a mix, a clip or a film goes on from where it paused")
            clip.stop()
        }
    }
    #endif
}
