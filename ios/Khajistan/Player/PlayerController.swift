import AVFoundation
import Foundation
import MediaPlayer
import Observation

/// One AVPlayer and what the viewer needs to know about it. Every tuning gets a generation
/// number; a callback that carries an older one belongs to a signal already left behind.
@MainActor @Observable
final class PlayerController {
    enum State: Equatable {
        case idle, tuning, playing, paused, failed(String)
    }

    let player = AVPlayer()
    var state: State = .idle {
        didSet {
            // System remote controls and other players can pause us without visiting a view/tuner.
            switch state {
            case .idle, .paused, .failed: onPlaybackUnavailable?()
            case .playing, .tuning: break
            }
        }
    }
    @ObservationIgnored var onPlaybackUnavailable: (() -> Void)?
    @ObservationIgnored var onEnded: (() -> Void)?

    @ObservationIgnored private var wantsPlayback = false
    /// The viewer pressed Pause, on screen or on the lock screen, and has not pressed Play since.
    /// `state` cannot say this: the end of a file reads as paused too.
    @ObservationIgnored private(set) var pausedByViewer = false
    /// What Play does in place of going on with the file (TransmissionStore: join the channel live),
    /// whatever paused it: the viewer, a call, headphones pulled out. Nil goes on with the file.
    @ObservationIgnored var playInstead: (() -> Void)?
    /// Whether what `playInstead` started is still on its way: the one-button toggle then pauses it.
    @ObservationIgnored var isJoining: (() -> Bool)?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var timeControlObservation: NSKeyValueObservation?
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var failObserver: NSObjectProtocol?
    @ObservationIgnored private var timeoutTask: Task<Void, Never>?
    @ObservationIgnored private var fadeTask: Task<Void, Never>?
    /// A new signal starts silent and its sound comes up once it is actually playing.
    @ObservationIgnored private var fadeInPending = false
    /// How long that fade-in takes: 0.9 s, or HandoverFade's at a handover onto a show that fades.
    @ObservationIgnored private var fadeInSeconds = PlayerController.rampIn
    private static let rampIn = 0.9
    /// Set once that fade-out has begun: no fade-in brings the sound back up after it.
    @ObservationIgnored private var fadingOut = false
    /// Where in the file (seconds) that fade-out reaches silence: a Pause cuts the ramp short,
    /// and Play takes the rest of the way down by here.
    @ObservationIgnored private var fadeOutEnd = 0.0
    /// Set once the file reached its handover before its end (ProgrammeEnd): its own end, still
    /// to come, is not a second handover.
    @ObservationIgnored private var endedEarly = false
    /// Set while this player plays out a crossfade (HandoverFade): the next programme has started
    /// on the other player, and this one falls to silence under it, then stops itself.
    @ObservationIgnored private(set) var releasing = false
    /// While releasing, whether the programme in front is still heard: a Pause there stops this
    /// one too, as the site's orphan follows the station's Pause. Set by the store at the swap.
    @ObservationIgnored var playsOutWhile: (() -> Bool)?
    /// Asked at the crossing point: whether the next programme may start under this one. The
    /// store says no where the roster is spent and the clock still has this programme on air,
    /// as the site's crossfadeHandover does; the file then fades out alone and hands over at its
    /// end. Nil crosses.
    @ObservationIgnored var mayCross: (() -> Bool)?
    /// Set once the crossing point has been decided, either way.
    @ObservationIgnored private var crossDecided = false
    /// Whether the fade-in is a straight line (a handover's, as the site's), not the eased ramp.
    @ObservationIgnored private var fadeInLinear = false
    @ObservationIgnored private var tailObserver: Any?
    /// What `attach` was last asked to play, and when: a network failure retunes it once.
    @ObservationIgnored private var tuned: Tuned?
    /// When the last retune was: a failure within `retuneSpacing` of it is shown, not retuned.
    @ObservationIgnored private(set) var retunedAt: ContinuousClock.Instant?
    /// Set during a retune's grace, so the item it replaces cannot fail the signal meanwhile.
    @ObservationIgnored private var retunePending = false
    @ObservationIgnored private var retuneToken = 0
    /// Two failures this close together are "in a row": a carrier that keeps dying is not
    /// retuned for ever.
    private static let retuneSpacing: Duration = .seconds(60)

    private struct Tuned {
        let url: URL, seekTo: Double?, title: String, subtitle: String?, isLive: Bool, fadeIn: Bool, fadeOut: FadeOut?, endTail: Double?, cross: Double?
        let at = ContinuousClock.now
    }

    /// The controller that last started a signal: the one the lock screen's buttons reach.
    private static weak var active: PlayerController?
    private static let audioQueue = DispatchQueue(label: "com.khajistan.audio-session", qos: .userInitiated)

    /// The lock screen and headphone buttons, wired once for the life of the app.
    private static let remoteCommands: Void = {
        let commands = MPRemoteCommandCenter.shared()
        commands.playCommand.addTarget { _ in
            Task { @MainActor in PlayerController.active?.resume() }
            return .success
        }
        commands.pauseCommand.addTarget { _ in
            Task { @MainActor in PlayerController.active?.pause() }
            return .success
        }
        commands.togglePlayPauseCommand.addTarget { _ in
            Task { @MainActor in PlayerController.active?.toggle() }
            return .success
        }
    }()

    init() {
        _ = Self.remoteCommands
        timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in
                self?.syncWithPlayer()
            }
        }
    }

    /// What the lock screen names under the channel when no song is: the place, or "Khajistan".
    @ObservationIgnored private var nowPlayingSubtitle: String?

    /// Starts a signal. `seekTo` is where in the file to begin (seconds), for a transmission
    /// joined part-way through; a live stream passes nil. `isLive` is what the system's now-playing
    /// card says; a recording (a mix, a clip) passes false.
    /// `fadeIn` false starts at full volume: the 0.9 s ramp is the Receiver's channel change, and
    /// on a six-second reel it is a third of the clip spoken too quietly.
    /// `fadeOut` fades the sound out over `seconds` before the file's last `tail` seconds, and
    /// `fadeInOver` brings it up in a straight line over that long (HandoverFade); nil is 0.9 s.
    /// `endTail` ends the file that many seconds before its end (ProgrammeEnd): `onEnded` then.
    /// `cross` lets the file play on there, falling to silence over that many seconds (`letGo`).
    func attach(url: URL, seekTo: Double?, title: String, subtitle: String?, isLive: Bool = true, fadeIn: Bool = true,
                fadeOut: FadeOut? = nil, fadeInOver: Double? = nil, endTail: Double? = nil, cross: Double? = nil) {
        nowPlayingSubtitle = subtitle
        tuned = Tuned(url: url, seekTo: seekTo, title: title, subtitle: subtitle, isLive: isLive, fadeIn: fadeIn, fadeOut: fadeOut, endTail: endTail, cross: cross)
        fadeInSeconds = fadeInOver ?? Self.rampIn
        fadingOut = false
        endedEarly = false
        releasing = false
        crossDecided = false
        playsOutWhile = nil
        fadeInLinear = fadeInOver != nil
        retunedAt = nil
        retunePending = false
        // A stored programme or clip on the database's storage plays by the route that answers.
        let url = SupabaseRoute.routed(url)
        generation += 1
        let gen = generation
        wantsPlayback = true
        pausedByViewer = false
        state = .tuning
        timeoutTask?.cancel()
        removeItemObservers()

        let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": ["User-Agent": KJConfig.userAgent]])
        let item = AVPlayerItem(asset: asset)
        // A transmission joined part-way through starts where the clock has got to. The seek
        // waits for the item to be ready: one asked for earlier is not reliably honoured on HLS.
        let start: Double? = (seekTo ?? 0) > 0 ? seekTo : nil

        statusObservation = item.observe(\.status, options: [.new]) { [weak self] observed, _ in
            let status = observed.status
            let error = observed.error
            let message = error?.localizedDescription ?? "This signal could not be played."
            Task { @MainActor in
                guard let self, gen == self.generation else { return }
                switch status {
                case .failed: self.fail(message, error: error)
                case .readyToPlay: self.begin(at: start, generation: gen)
                default: break
                }
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, gen == self.generation, !self.endedEarly else { return }
                // Only a file watched for its handover hands over once. A clip that loops by a
                // seek, with no new attach, ends every time round.
                self.endedEarly = self.tailObserver != nil
                self.onEnded?()
            }
        }
        failObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main
        ) { [weak self] notification in
            let cause = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            let message = cause?.localizedDescription ?? "The signal stopped."
            Task { @MainActor in
                guard let self, gen == self.generation else { return }
                self.fail(message, error: cause)
            }
        }

        // Sound carries on with the screen locked, as radio should (UIBackgroundModes audio). The
        // session calls can block, so they run off the main thread.
        Self.audioQueue.async {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback, mode: .moviePlayback)
            try? session.setActive(true)
        }
        // One signal at a time: the Receiver, still docked on its tab, pauses when a Pics/Vids
        // video starts, rather than both sounding at once.
        if let previous = Self.active, previous !== self, !previous.releasing, previous.state == .playing || previous.state == .tuning {
            previous.pause()
        }
        Self.active = self

        fadeTask?.cancel()
        player.volume = fadeIn ? 0 : 1
        fadeInPending = fadeIn
        player.replaceCurrentItem(with: item)
        if fadeOut != nil || endTail != nil || cross != nil { watchTail(fade: fadeOut, end: endTail, cross: cross, generation: gen) }
        if start == nil { player.play() }

        timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard let self, !Task.isCancelled, gen == self.generation, self.state == .tuning else { return }
            self.state = .failed("The signal did not start.")
        }

        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: subtitle ?? "Khajistan",
            MPNowPlayingInfoPropertyIsLiveStream: isLive
        ]
    }

    /// What fades out before a handover: over `seconds`, up to `tail` seconds before the file's end.
    typealias FadeOut = (tail: Double, seconds: Double)

    /// Four times a second, from the item's own clock. `cross` seconds before the end of the music
    /// (`end` seconds before the file's end), the crossing point: `onEnded`, and the file plays on
    /// under the next programme (`letGo`), or fades out alone where `mayCross` says no. At `end`,
    /// `onEnded` (ProgrammeEnd), and the tail is silenced. Before it, a `fade` takes the sound
    /// down in a straight line by the end of the music. Ramped, so the tick is not heard as steps.
    private func watchTail(fade: FadeOut?, end: Double?, cross: Double?, generation gen: Int) {
        tailObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { [weak self] time in
            Task { @MainActor in
                guard let self, gen == self.generation, let item = self.player.currentItem else { return }
                let duration = item.duration.seconds
                let music = duration - (end ?? 0)
                // Latched only once someone is told: a player tuned behind, with no `onEnded`
                // yet, hands over on the first tick after it has one.
                if let cross, music > cross, !self.crossDecided, !self.endedEarly, self.onEnded != nil, self.state == .playing,
                   ProgrammeEnd.reached(at: time.seconds, duration: duration, tail: (end ?? 0) + cross) {
                    self.crossDecided = true
                    // Down to nothing where the music ends.
                    let left = max(0.05, music - time.seconds)
                    // Not under a fade to the handover already running (the strip's-end watch
                    // decided it would not cross): that fade and the handover stand.
                    if !self.fadingOut, self.mayCross?() ?? true {
                        self.endedEarly = true
                        self.letGo(over: left)
                        self.onEnded?()
                    } else if !self.fadingOut {
                        // Refused: fades out alone, unless a fade to the handover is already
                        // running (the strip's-end watch), which ends sooner.
                        self.fadingOut = true
                        self.fadeOutEnd = music
                        self.fadeInPending = false
                        await self.ramp(to: 0, over: left, linear: true)
                    }
                    return
                }
                // Not while paused: a tick already queued when Pause was pressed would hand over under
                // it. The first tick after Play does.
                if let end, !self.endedEarly, self.onEnded != nil, self.state != .paused, ProgrammeEnd.reached(at: time.seconds, duration: duration, tail: end) {
                    self.endedEarly = true
                    // The tail is not played: an uploader's closing slide is not heard while the
                    // next programme loads.
                    self.fadeTask?.cancel()
                    self.player.volume = 0
                    self.onEnded?()
                    return
                }
                guard let fade, let left = HandoverFade.outRamp(at: time.seconds, duration: duration, tail: fade.tail, seconds: fade.seconds) else { return }
                // Once begun, it is started again only if a Pause cut it short (the PiP window's
                // own Pause cancels the ramp and its Play cannot lift the sound): the rest of the
                // way down from where it stopped.
                if self.fadingOut, self.state != .playing || self.player.volume == 0 || self.fadeTask?.isCancelled == false { return }
                self.fadingOut = true
                self.fadeOutEnd = time.seconds + left
                self.fadeInPending = false
                await self.ramp(to: 0, over: left, linear: true)
            }
        }
    }

    /// The crossfade's outgoing half: this player has handed over, and plays on, falling in a
    /// straight line to silence over `seconds`, then stops. Nothing brings its sound back up. A
    /// stop or a new signal on this player ends it at once, and so does a Pause in front.
    private func letGo(over seconds: Double) {
        releasing = true
        fadingOut = true
        fadeOutEnd = player.currentTime().seconds + seconds
        fadeInPending = false
        let gen = generation
        let done = ContinuousClock.now + .seconds(seconds) + .milliseconds(100)
        Task { await ramp(to: 0, over: seconds, linear: true) }
        Task {
            // Paused by the viewer here (the lock screen reaches this player until the next one
            // starts), it waits for Play: stopping would lose the Pause.
            while gen == generation, releasing, pausedByViewer || ContinuousClock.now < done {
                if !pausedByViewer, let heard = playsOutWhile, !heard() { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard gen == generation, releasing else { return }
            stop()
        }
    }

    /// The rest of a fade-out that a Pause cut short, from the volume it was left at. One still
    /// running, or done, is left alone.
    private func finishFadeOut() async {
        let left = fadeOutEnd - player.currentTime().seconds
        guard state == .playing, fadeTask?.isCancelled != false, left.isFinite else { return }
        await ramp(to: 0, over: max(0.05, left), linear: true)
    }

    func pause() {
        wantsPlayback = false
        pausedByViewer = true
        fadeTask?.cancel()
        player.pause()
        state = .paused
        updateNowPlayingRate(0)
    }

    func resume() {
        pausedByViewer = false
        // A Play sent while it already plays (a car's or a headset's button) changes nothing.
        guard state != .playing else { return }
        if let playInstead {
            playInstead()
            return
        }
        guard player.currentItem != nil else { return }
        wantsPlayback = true
        state = .tuning
        // Inside a fade-out the sound stays where the Pause left it, and falls from there.
        if !fadingOut { player.volume = 0 }
        fadeInPending = true
        player.play()
        // The wait that follows is ended by playing or by this: syncWithPlayer finds .tuning
        // already set and would not start the watch, so a stream that died while paused sat on
        // "Connecting…" for good (PlayerStall harness).
        watchForStall()
    }

    /// Brings the sound down to nothing over `seconds`, for a channel change: the old channel
    /// fades out as the ground comes up, and the new one fades in once it plays.
    func fadeOut(over seconds: Double = 0.45) async {
        fadeInPending = false
        await ramp(to: 0, over: seconds)
    }

    /// Returns once the signal plays or fails, or after `limit`, whichever is first. The ground
    /// lifts on the first of those: a picture, a reason on screen, or no more waiting.
    func settled(within limit: Duration = .seconds(8)) async {
        let deadline = ContinuousClock.now + limit
        while ContinuousClock.now < deadline, !Task.isCancelled {
            switch state {
            case .playing, .failed, .idle, .paused: return
            case .tuning: try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    /// Moves the volume to `target` in steps of a sixtieth of a second. A newer ramp, or a new
    /// signal, cancels this one where it stands.
    private func ramp(to target: Float, over seconds: Double, linear: Bool = false) async {
        fadeTask?.cancel()
        let from = player.volume
        let steps = max(1, Int(seconds * 60))
        let task = Task { @MainActor [weak self] in
            for step in 1...steps {
                try? await Task.sleep(for: .seconds(seconds / Double(steps)))
                guard let self, !Task.isCancelled else { return }
                let t = Float(step) / Float(steps)
                // Ease in-out, so neither end of the fade clicks; a handover's fade is a straight
                // line, as the site's, so the two halves of a crossfade sum to one.
                let eased = linear ? t : t * t * (3 - 2 * t)
                self.player.volume = from + (target - from) * eased
            }
        }
        fadeTask = task
        await task.value
    }

    func toggle() {
        // A signal that failed is over: the one press tries it again, as Play does.
        var failed = false
        if case .failed = state { failed = true }
        if isJoining?() == true || (wantsPlayback && !failed) { pause() } else { resume() }
    }

    /// `keepingCard` leaves the Now Playing card for the signal about to replace this one.
    func stop(keepingCard: Bool = false) {
        releasing = false
        wantsPlayback = false
        pausedByViewer = false
        fadeTask?.cancel()
        fadeInPending = false
        generation += 1
        timeoutTask?.cancel()
        timeoutTask = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        removeItemObservers()
        if !keepingCard, Self.active === self { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil }
        state = .idle
    }

    /// Seeks a ready item to where the transmission has got to, then plays. An item with no
    /// start offset was already told to play in `attach`.
    private func begin(at start: Double?, generation gen: Int) {
        guard let start else { return }
        player.seek(to: CMTime(seconds: start, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self, gen == self.generation, self.wantsPlayback else { return }
                self.player.play()
            }
        }
    }

    /// Reads the player's live status rather than the value the callback carried, so a callback
    /// that arrives late cannot put back a state the viewer has already left.
    private func syncWithPlayer() {
        switch player.timeControlStatus {
        case .playing:
            guard wantsPlayback else { player.pause(); return }
            timeoutTask?.cancel()
            // The grace that cancelled task held is over: a failure from here is seen, not dropped.
            retunePending = false
            state = .playing
            updateNowPlayingRate(1)
            // Not once the file is fading out to its handover: the sound stays down.
            if fadeInPending {
                fadeInPending = false
                // Read when the ramp starts: a fade-out that began in between wins.
                Task {
                    guard !fadingOut else { await finishFadeOut(); return }
                    await ramp(to: 1, over: fadeInSeconds, linear: fadeInLinear)
                }
            }
        case .waitingToPlayAtSpecifiedRate:
            switch state {
            // A resume from .paused waits too, and on a stream that died while paused nothing
            // else would ever end that wait: the start-up timeout belongs to `attach`.
            case .playing, .paused:
                state = .tuning
                watchForStall()
            case .tuning: break
            case .idle, .failed: break
            }
        case .paused:
            // The system paused it (a call, Siri, headphones unplugged): follow the player, so the
            // toggle resumes on the first tap. pause() sets .paused itself before this runs.
            if state == .playing, wantsPlayback {
                wantsPlayback = false
                // As pause() does: a fade-out must not run on to silence while nothing plays.
                fadeTask?.cancel()
                state = .paused
                updateNowPlayingRate(0)
            }
        @unknown default:
            break
        }
    }

    /// How long a signal that stops mid-play gets to come back before the screen says it stopped.
    private static let stallLimit: Duration = .seconds(20)

    /// The start-up timeout is cancelled once a signal plays, so a stall later on had no limit and
    /// sat on "Connecting…" for good. A stall gets its own timer; playing again cancels it.
    private func watchForStall() {
        let gen = generation
        timeoutTask?.cancel()
        timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: Self.stallLimit)
            guard let self, !Task.isCancelled, gen == self.generation, self.state == .tuning else { return }
            self.fail("The signal stopped.", error: nil, stalled: true)
        }
    }

    /// Every failure after the start-up timeout ends here (that timeout fails at once). One the
    /// network caused (SupabaseRoute.retunesPlayback)
    /// is retuned once with a fresh item, at the same live position; a refusal, or a second
    /// failure within a minute of the retune, is shown.
    private func fail(_ message: String, error: Error?, stalled: Bool = false) {
        // A file playing out a crossfade has handed over: it is not retuned, it just ends.
        if releasing { stop(); return }
        // A late error from the item a retune is about to replace must not call the retune off.
        guard !retunePending else { return }
        // A signal already failed (the 30 s start-up timeout) is finished: a late error from its
        // still-loading item must not bring "Connecting…" back over the failure.
        if case .failed = state { return }
        let events = player.currentItem?.errorLog()?.events ?? []
        let logged = events.map { (domain: $0.errorDomain, code: $0.errorStatusCode) }
        let lastAge = events.last?.date.map { -$0.timeIntervalSinceNow }
        let recent = retunedAt.map { ContinuousClock.now - $0 < Self.retuneSpacing } ?? false
        // A signal the viewer paused is never brought back by a retune: it fails as it is.
        guard !recent, wantsPlayback, let tuned, SupabaseRoute.retunesPlayback(error: error, logged: logged, lastAge: lastAge, stalled: stalled) else {
            player.pause()
            state = .failed(message)
            return
        }
        retune(tuned)
    }

    /// A live signal rejoins where its clock has got to (a live stream at the live edge, a
    /// transmission at its start plus the time since); a recording carries on where it was.
    private func retune(_ tuned: Tuned) {
        let position = player.currentTime().seconds
        let gen = generation
        state = .tuning
        timeoutTask?.cancel()
        retuneToken += 1
        let token = retuneToken
        retunePending = true
        // Stamped when the retune is decided, not when it attaches: a carrier that plays again
        // during the grace (which calls the attach off) still counts as retuned once.
        retunedAt = .now
        // A second's grace, as SupabaseRoute gives a dropped request, so a connection coming
        // back has a moment. ponytail: fixed wait, not a network path monitor.
        timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: SupabaseRoute.droppedRetryDelay)
            guard let self else { return }
            // However the grace ends (a retune, the item playing again, a pause, a new tuning),
            // the item's own observers are still on it and fail as before.
            if token == self.retuneToken { self.retunePending = false }
            guard !Task.isCancelled, gen == self.generation, self.state == .tuning else { return }
            let elapsed = (ContinuousClock.now - tuned.at) / .seconds(1)
            let seekTo = tuned.isLive ? tuned.seekTo.map { $0 + elapsed } : (position.isFinite && position > 0 ? position : tuned.seekTo)
            // attach() resets the lock-screen line to the place; a retune is the same channel, so
            // the song that was showing goes back (a live channel re-sends it only when it changes).
            let line = Self.active === self ? MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyArtist] as? String : nil
            self.attach(url: tuned.url, seekTo: seekTo, title: tuned.title, subtitle: tuned.subtitle,
                        isLive: tuned.isLive, fadeIn: tuned.fadeIn, fadeOut: tuned.fadeOut, endTail: tuned.endTail, cross: tuned.cross)
            if let line { self.showSong(line) }
            self.retunedAt = .now
            // The clock keeps the first tuning's start, so a later retune lands live too.
            self.tuned = tuned
        }
    }

    struct CaptionClock {
        let now: Double
        let behindLive: Double
        let programDate: Date?
        let window: ClosedRange<Double>?
    }

    var captionClock: CaptionClock? {
        guard let item = player.currentItem else { return nil }
        let now = player.currentTime().seconds
        guard now.isFinite else { return nil }
        var window: ClosedRange<Double>?
        if let range = item.seekableTimeRanges.last?.timeRangeValue, range.duration.seconds > 0,
           range.start.seconds.isFinite, range.end.seconds.isFinite {
            window = range.start.seconds...range.end.seconds
        }
        // How far behind the live edge the picture is. The seekable window's end says so on most
        // streams, but on some it sits at or even ahead of the picture (measured on the owner's
        // Apple TV, 2026-10-06: 2 s, 0.2 s, -11.8 s), while AVPlayer is in fact holding 18-45 s
        // back from live (configuredTimeOffsetFromLive) — captions then landed 15-20 s before
        // the speech. The larger of the two is the one that can be trusted.
        let windowLag = window.map { max(0, $0.upperBound - now) } ?? 0
        let offset = item.configuredTimeOffsetFromLive.seconds
        let behind = max(windowLag, offset.isFinite ? offset : 0)
        return CaptionClock(now: now, behindLive: behind, programDate: item.currentDate(), window: window)
    }

    func cancelCaptionSeek() { player.currentItem?.cancelPendingSeeks() }

    func seekBack(by seconds: Double, completion: @escaping @MainActor () -> Void) {
        let target = player.currentTime().seconds - seconds
        guard target.isFinite, seconds > 0 else { completion(); return }
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero,
                    toleranceAfter: CMTime(seconds: 1, preferredTimescale: 600)) { _ in
            Task { @MainActor in completion() }
        }
    }


    /// The song on air, under the channel name on the lock screen and in Control Centre;
    /// "" puts the place back (owner, 2026-11-06: the song name everywhere a channel is named).
    /// Safe to call every tick: it writes only when the line differs, which also puts the song
    /// back after an `attach()` (a programme handover) reset the line to the place.
    func showSong(_ song: String) {
        guard Self.active === self, var info = MPNowPlayingInfoCenter.default().nowPlayingInfo else { return }
        let line = song.isEmpty ? (nowPlayingSubtitle ?? "Khajistan") : song
        guard info[MPMediaItemPropertyArtist] as? String != line else { return }
        info[MPMediaItemPropertyArtist] = line
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func updateNowPlayingRate(_ rate: Double) {
        guard Self.active === self, var info = MPNowPlayingInfoCenter.default().nowPlayingInfo else { return }
        info[MPNowPlayingInfoPropertyPlaybackRate] = rate
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func removeItemObservers() {
        statusObservation?.invalidate()
        statusObservation = nil
        if let token = endObserver { NotificationCenter.default.removeObserver(token) }
        endObserver = nil
        if let token = failObserver { NotificationCenter.default.removeObserver(token) }
        failObserver = nil
        if let token = tailObserver { player.removeTimeObserver(token) }
        tailObserver = nil
    }
}
