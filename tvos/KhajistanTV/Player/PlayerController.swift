import AVFoundation
import os
import Foundation
import MediaPlayer
import Observation
import UIKit

/// One AVPlayer and what the viewer needs to know about it. Every tuning gets a generation
/// number; a callback that carries an older one belongs to a signal already left behind.
@MainActor @Observable
final class PlayerController {
    enum State: Equatable {
        case idle, tuning, playing, paused, failed(String)

        var isFailed: Bool { if case .failed = self { return true } else { return false } }
    }

    let player = AVPlayer()
    var state: State = .idle {
        didSet {
            guard state != oldValue else { return }
            KeepAwake.update(self)
            switch state {
            case .idle, .paused, .failed: onPlaybackUnavailable?()
            case .playing: onPlaybackResumed?()
            case .tuning: break
            }
        }
    }
    @ObservationIgnored var onPlaybackUnavailable: (() -> Void)?
    @ObservationIgnored var onPlaybackResumed: (() -> Void)?
    /// The samples of the signal now playing, when it was asked to listen and its carrier can be
    /// read (a progressive file or stream; never HLS). The dancer reads this; nil means no dancer.
    private(set) var signal: SignalTap?
    /// A live radio mount the app is playing itself (LiveRadio.swift), in place of AVPlayer.
    @ObservationIgnored private var liveRadio: LiveRadio?
    @ObservationIgnored var onEnded: (() -> Void)?

    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var timeControlObservation: NSKeyValueObservation?
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var failObserver: NSObjectProtocol?
    @ObservationIgnored private var timeoutTask: Task<Void, Never>?
    @ObservationIgnored private var fadeTask: Task<Void, Never>?
    /// A new signal starts silent and its sound comes up once it is actually playing.
    @ObservationIgnored private var fadeInPending = false
    /// How long that fade-in takes: 0.5 s, or HandoverFade's at a handover onto a show that fades.
    @ObservationIgnored private var fadeInSeconds = PlayerController.rampIn
    private static let rampIn = 0.5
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
    /// Where a part-way join's seek landed, until the picture has moved on from it.
    @ObservationIgnored private var landedAt: Double?
    /// The part-way join's start, kept until its seek is made: a Pause before the item is ready
    /// must not let Play start the item from its head (2026-12-11).
    @ObservationIgnored private var pendingStart: Double?
    /// Set while this signal tunes out of sight behind the one on screen: its sound waits for
    /// `releaseSound()`, at the cut, instead of coming up as soon as it plays.
    @ObservationIgnored var holdsSound = false
    /// Set while this signal is cued: loaded behind the one on screen, paused at its start, with
    /// no start-up timeout and no Now Playing card until `go()` (ProgrammeCue).
    @ObservationIgnored private(set) var cued = false
    /// A cued signal that is loaded and seeked to its start, ready for the cut.
    @ObservationIgnored private(set) var cueReady = false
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
        let url: URL, seekTo: Double?, title: String, subtitle: String?, isLive: Bool, listen: Bool, live: Bool, fadeOut: FadeOut?, endTail: Double?, cross: Double?
        let at = ContinuousClock.now
    }
    /// The address of the last signal started, as its item's asset holds it: tells this
    /// programme's item from the previous one still playing during a handover.
    @ObservationIgnored private(set) var attachedURL: URL?
    #if DEBUG
    @ObservationIgnored private var attachedAt = ContinuousClock.now
    #endif

    init() {
        timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in
                self?.syncWithPlayer()
            }
        }
    }

    /// Starts a signal. `seekTo` is where in the file to begin (seconds), for a transmission
    /// joined part-way through; a live stream passes nil. `isLive` is what the system's now-playing
    /// card says; a recording (a mix, a clip) passes false. `listen` taps the audio for the
    /// dancer; the caller passes it only for sound with no picture on a channel that is not
    /// reverent (DancerView.swift). `live` plays a live MP3 or AAC radio mount through
    /// LiveRadio, the only way its samples can be read; anything it cannot play comes back here
    /// and plays on AVPlayer, with no dancer.
    /// `cue` loads the signal paused at `seekTo` and waits for `go()`; it is never a live radio.
    /// `fadeOut` fades the sound out over `seconds` before the file's last `tail` seconds, and
    /// `fadeInOver` brings it up in a straight line over that long (HandoverFade); nil is 0.5 s.
    /// `endTail` ends the file that many seconds before its end (ProgrammeEnd): `onEnded` then.
    /// `cross` lets the file play on there, falling to silence over that many seconds (`letGo`).
    func attach(url: URL, seekTo: Double?, title: String, subtitle: String?, isLive: Bool = true, listen: Bool = false, live: Bool = false, cue: Bool = false,
                fadeOut: FadeOut? = nil, fadeInOver: Double? = nil, endTail: Double? = nil, cross: Double? = nil) {
        cued = cue
        cueReady = false
        tuned = Tuned(url: url, seekTo: seekTo, title: title, subtitle: subtitle, isLive: isLive, listen: listen, live: live, fadeOut: fadeOut, endTail: endTail, cross: cross)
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
        attachedURL = url
        // Muted by the PiP window while paused for a rejoin: a new item (the rejoin, or a handover
        // that came first) is heard.
        player.isMuted = false
        generation += 1
        let gen = generation
        #if DEBUG
        attachedAt = .now
        #endif
        state = .tuning
        signal = nil
        landedAt = nil
        pendingStart = nil
        timeoutTask?.cancel()
        removeItemObservers()
        stopLive()
        if !cue {
            announce(title: title, subtitle: subtitle, isLive: isLive)
            startTimeout(gen)
        }

        // Local recordings use AVPlayer's audio tap; LiveRadio accepts HTTP radio mounts only.
        if live && listen && !url.isFileURL && !cue {
            player.replaceCurrentItem(with: nil)
            fadeTask?.cancel()
            fadeInPending = true
            let radio = LiveRadio(userAgent: KJConfig.userAgent) { [weak self] event in
                Task { @MainActor in
                    self?.liveEvent(event, generation: gen, url: url, title: title, subtitle: subtitle)
                }
            }
            radio.volume = 0
            liveRadio = radio
            signal = radio.signal
            radio.start(url: url)
            return
        }

        let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": ["User-Agent": KJConfig.userAgent]])
        let item = AVPlayerItem(asset: asset)
        // A transmission joined part-way through starts where the clock has got to. The seek
        // waits for the item to be ready: one asked for earlier is not reliably honoured on HLS.
        let start: Double? = (seekTo ?? 0) > 0 ? seekTo : nil
        pendingStart = start

        statusObservation = item.observe(\.status, options: [.new]) { [weak self] observed, _ in
            let status = observed.status
            let error = observed.error
            Task { @MainActor in
                guard let self, gen == self.generation else { return }
                switch status {
                case .failed:
                    Self.log.error("item failed: \(error?.localizedDescription ?? "no error", privacy: .public)")
                    self.fail(error: error)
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
            let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            Task { @MainActor in
                guard let self, gen == self.generation else { return }
                Self.log.error("stopped mid-play: \(error?.localizedDescription ?? "no error", privacy: .public)")
                self.fail(error: error)
            }
        }

        if listen { installTap(on: item, asset: asset, generation: gen) }

        fadeTask?.cancel()
        player.volume = 0
        fadeInPending = true
        player.replaceCurrentItem(with: item)
        if fadeOut != nil || endTail != nil || cross != nil { watchTail(fade: fadeOut, end: endTail, cross: cross, generation: gen) }
        if start == nil && !cue { player.play() }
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
    /// Pause, a stop or a new signal on this player ends it at once.
    private func letGo(over seconds: Double) {
        releasing = true
        fadingOut = true
        fadeOutEnd = player.currentTime().seconds + seconds
        fadeInPending = false
        let gen = generation
        let done = ContinuousClock.now + .seconds(seconds) + .milliseconds(100)
        Task { await ramp(to: 0, over: seconds, linear: true) }
        Task {
            while gen == generation, releasing, ContinuousClock.now < done {
                if let heard = playsOutWhile, !heard() { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard gen == generation, releasing else { return }
            stop()
        }
    }

    /// The fade-out for a handover the file's own end does not make (the strip's end, on the
    /// Apple TV's slot watch): down to nothing over `seconds`, and no fade-in lifts it after.
    /// The flags are set now; the ramp is dropped if a new signal is attached before it starts.
    /// A file already in its own fade-out keeps that one: it began earlier, so it ends earlier
    /// (and one a Pause cut short is carried on by `watchTail`, which this relies on).
    func fadeToHandover(over seconds: Double) {
        guard !fadingOut else { return }
        fadingOut = true
        // ponytail: file time, so after a Pause it ends late by the length of the Pause; the
        // handover at the strip's end then cuts it.
        fadeOutEnd = player.currentTime().seconds + seconds
        fadeInPending = false
        let gen = generation
        Task {
            guard gen == generation else { return }
            await ramp(to: 0, over: seconds)
        }
    }

    /// The sound comes up, unless the file is already fading out to its handover.
    private func rampUp() {
        // Read when the ramp starts, not when it is asked for: a fade-out that began in between wins.
        Task {
            guard !fadingOut else { await finishFadeOut(); return }
            await ramp(to: 1, over: fadeInSeconds, linear: fadeInLinear)
        }
    }

    /// The rest of a fade-out that a Pause cut short, from the volume it was left at. One still
    /// running, or done, is left alone.
    private func finishFadeOut() async {
        let left = fadeOutEnd - player.currentTime().seconds
        guard state == .playing, fadeTask?.isCancelled != false, left.isFinite else { return }
        await ramp(to: 0, over: max(0.05, left), linear: true)
    }

    private func announce(title: String, subtitle: String?, isLive: Bool) {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: subtitle ?? "Khajistan",
            MPNowPlayingInfoPropertyIsLiveStream: isLive
        ]
    }

    /// The cut for a cued signal: it plays from where it waits, its sound comes up once it plays,
    /// and the start-up timeout and the Now Playing card are its own from here.
    func go() {
        guard cued else { return }
        cued = false
        cueReady = false
        holdsSound = false
        // Its frame at the start is already drawn in its layer: no wait for the clock to move.
        landedAt = nil
        if let t = tuned {
            announce(title: t.title, subtitle: t.subtitle, isLive: t.isLive)
            // Stamped again here: a retune counts the time since the programme came on, not since
            // it was cued, or it would land up to `ProgrammeCue.lead` seconds ahead.
            tuned = Tuned(url: t.url, seekTo: t.seekTo, title: t.title, subtitle: t.subtitle,
                          isLive: t.isLive, listen: t.listen, live: t.live, fadeOut: t.fadeOut, endTail: t.endTail, cross: t.cross)
        }
        startTimeout(generation)
        player.play()
    }

    /// The one thing a viewer is told when a signal fails. The system's own error ("A TLS error
    /// caused the secure connection to fail") names a cause the viewer can do nothing about.
    static let unreachable = "This signal is not reaching us right now."
    /// The real cause of a failure, kept for whoever has to trace it; the viewer gets the sentence.
    static let log = Logger(subsystem: "com.khajistan.tv", category: "player")

    private func startTimeout(_ gen: Int) {
        timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard let self, !Task.isCancelled, gen == self.generation, self.state == .tuning else { return }
            Self.log.error("did not start within 30 s")
            // The attempt ends here: its item must not become ready later and play over the
            // failure (2026-12-11). A retry attaches a new signal.
            self.generation += 1
            self.removeItemObservers()
            self.stopLive()
            self.player.pause()
            self.player.replaceCurrentItem(with: nil)
            self.pendingStart = nil
            self.state = .failed(Self.unreachable)
        }
    }

    private func liveEvent(_ event: LiveRadio.Event, generation gen: Int, url: URL, title: String, subtitle: String?) {
        guard gen == generation else { return }
        guard state != .paused else { liveRadio?.pause(); return }
        switch event {
        case .started:
            timeoutTask?.cancel()
            retunePending = false
            state = .playing
            if fadeInPending, !holdsSound {
                fadeInPending = false
                Task { await ramp(to: 1, over: 0.5) }
            }
        case .failed(let message):
            state = .failed(message)
            stopLive()
            signal = nil
        case .fallback:
            // Played plainly, as the site hands the element back to src playback.
            attach(url: url, seekTo: nil, title: title, subtitle: subtitle, listen: false, live: false)
        }
    }

    private func stopLive() {
        liveRadio?.stop()
        liveRadio = nil
    }

    /// The level the listener hears, on whichever player is carrying the signal.
    private var volume: Float {
        get { liveRadio?.volume ?? player.volume }
        set {
            if let liveRadio { liveRadio.volume = newValue } else { player.volume = newValue }
        }
    }

    /// A Receiver pause while connecting tears down readiness callbacks and shows Paused now.
    func cancelPendingPlayback() {
        stop()
        state = .paused
    }

    func pause() {
        fadeTask?.cancel()
        fadeInPending = false
        if let liveRadio { liveRadio.pause() } else { player.pause() }
        state = .paused
    }

    /// Set while the picture-in-picture window carries this player (PictureInPicture).
    var followsWindow = false

    /// The window's own Play or Pause worked AVPlayer directly: the state follows it, and nothing
    /// is played, paused or faded again (`resume()` would fade the sound in from 0 and wait for a
    /// change that never comes, as AVPlayer is already playing).
    func follow(playing: Bool) {
        // A failed or stopped signal stays as it is: an end of file or a stall is not a Pause.
        if case .failed = state { return }
        guard state != .idle else { return }
        if !playing {
            fadeTask?.cancel()
            fadeInPending = false
            state = .paused
            return
        }
        guard state == .paused else { return }
        // The player's own reading decides: playing, or waiting with the stall watch running.
        syncWithPlayer()
    }

    func resume() {
        // Inside a fade-out the sound stays where the Pause left it, and falls from there.
        if !fadingOut { volume = 0 }
        fadeInPending = true
        if let liveRadio {
            liveRadio.resume()
            state = .playing
            fadeInPending = false
            Task { await ramp(to: 1, over: 0.5) }
        } else {
            state = .tuning
            if let start = pendingStart {
                // The join's seek was never made (paused before the item was ready): make it now,
                // or when the item is ready, and play from there.
                if player.currentItem?.status == .readyToPlay { begin(at: start, generation: generation) }
            } else {
                player.play()
            }
            // syncWithPlayer finds .tuning already set and would not start the watch, so a stream
            // that died while paused sat on "Connecting…" for good (PlayerStall harness).
            watchForStall()
        }
    }

    /// Brings the sound down to nothing over `seconds`, for a channel change: the old channel
    /// fades out as the ground comes up, and the new one fades in once it plays.
    func fadeOut(over seconds: Double = 0.45) async {
        fadeInPending = false
        await ramp(to: 0, over: seconds)
    }

    /// The cut: a signal that tuned out of sight comes on screen, and its sound comes up now.
    func releaseSound() {
        holdsSound = false
        guard fadeInPending, state == .playing else { return }
        fadeInPending = false
        rampUp()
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
        let from = volume
        let steps = max(1, Int(seconds * 60))
        let task = Task { @MainActor [weak self] in
            for step in 1...steps {
                try? await Task.sleep(for: .seconds(seconds / Double(steps)))
                guard let self, !Task.isCancelled else { return }
                let t = Float(step) / Float(steps)
                // Ease in-out, so neither end of the fade clicks; a handover's fade is a straight
                // line, as the site's, so the two halves of a crossfade sum to one.
                let eased = linear ? t : t * t * (3 - 2 * t)
                self.volume = from + (target - from) * eased
            }
        }
        fadeTask = task
        await task.value
    }

    /// Play/Pause. A signal still buffering is paused too, as Apple's player does; a press during
    /// a stall used to resume instead and was lost.
    func toggle() {
        if state == .playing || state == .tuning { pause() } else { resume() }
    }

    func stop() {
        // A player that played out a crossfade leaves the Now Playing card to the programme in front.
        let wasReleasing = releasing
        releasing = false
        // A cue's or a switch's silence ends with it: the next signal on this player is heard
        // (cueNext and switchBehind set it again after their stop()).
        holdsSound = false
        // Muted by the PiP window for a broadcast's rejoin: the next signal is heard.
        player.isMuted = false
        fadeTask?.cancel()
        fadeInPending = false
        // A cued signal never set the Now Playing card: the card is the programme on screen's.
        let wasCued = cued
        cued = false
        cueReady = false
        generation += 1
        timeoutTask?.cancel()
        timeoutTask = nil
        pendingStart = nil
        stopLive()
        player.pause()
        player.replaceCurrentItem(with: nil)
        removeItemObservers()
        if !wasCued && !wasReleasing { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil }
        state = .idle
        signal = nil
    }

    /// Where the audio has got to, in ms of item time, for reading the tap in step with it.
    var playTimeMS: Double? {
        if let liveRadio { return liveRadio.playTimeMS }
        let time = player.currentTime()
        return time.isNumeric ? time.seconds * 1000 : nil
    }

    /// The clock live captions are placed on (kj-captions-live.js reads the same from the media
    /// element): where the picture is, how far behind the live edge, the programme date the HLS
    /// playlist stamps on it, and the seekable window. A radio mount the app plays itself has no
    /// window and no hold, so it runs on the wall clock.
    struct CaptionClock {
        let now: Double
        let behindLive: Double
        let programDate: Date?
        let window: ClosedRange<Double>?
    }

    var captionClock: CaptionClock? {
        if liveRadio != nil {
            return CaptionClock(now: Date().timeIntervalSince1970, behindLive: 0, programDate: nil, window: nil)
        }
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

    #if DEBUG
    /// For measuring how far behind real time the picture plays: the seekable window's end, the
    /// playlist's programme date, and AVPlayer's own offset from the live edge.
    var clockReport: String {
        guard let item = player.currentItem else { return "no item" }
        let now = player.currentTime().seconds
        let end = item.seekableTimeRanges.last?.timeRangeValue.end.seconds ?? .nan
        let pd = item.currentDate().map { Date().timeIntervalSince($0) } ?? .nan
        return String(format: "behindSeekableEnd=%.1f programDateLag=%.1f configuredOffset=%.1f recommendedOffset=%.1f",
                      end - now, pd, item.configuredTimeOffsetFromLive.seconds, item.recommendedTimeOffsetFromLive.seconds)
    }
    #endif

    /// Holds the picture further back, so a caption lands with the speech (the site's resync).
    func cancelCaptionSeek() { player.currentItem?.cancelPendingSeeks() }

    func seekBack(by seconds: Double, completion: @escaping @MainActor () -> Void) {
        let target = player.currentTime().seconds - seconds
        guard target.isFinite, seconds > 0 else { completion(); return }
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero,
                    toleranceAfter: CMTime(seconds: 1, preferredTimescale: 600)) { _ in
            Task { @MainActor in completion() }
        }
    }

    /// Whether anything can be heard: the site's `!paused && !muted && volume > 0`.
    var audible: Bool {
        if let liveRadio { return liveRadio.isPlaying && liveRadio.volume > 0 }
        return player.timeControlStatus == .playing && !player.isMuted && player.volume > 0
    }

    /// Taps the item's audio once its tracks are known. An HLS asset has no audio track to tap,
    /// and then nothing is installed: no signal, no dancer.
    private func installTap(on item: AVPlayerItem, asset: AVURLAsset, generation gen: Int) {
        Task { [weak self] in
            guard let tracks = try? await asset.loadTracks(withMediaType: .audio), let track = tracks.first else { return }
            // An mp3 tapped after effects played silent on the Apple TV (owner, 2026-11-27, Channel 1).
            let early = SignalTap.tapsBeforeEffects(formatIDs: await SignalTap.formatIDs(of: track),
                                                    pathExtension: asset.url.pathExtension)
            // Checked after the last wait: the item may have been replaced while the track was read.
            guard let self, gen == self.generation else { return }
            let tap = SignalTap()
            guard let mix = tap.audioMix(for: track, preEffects: early) else { return }
            item.audioMix = mix
            self.signal = tap
        }
    }

    /// Seeks a ready item to where the transmission has got to, then plays. An item with no
    /// start offset was already told to play in `attach`.
    private func begin(at start: Double?, generation gen: Int) {
        guard gen == generation, state != .paused else { return }
        #if DEBUG
        print("KJTUNE ready after=\(ContinuousClock.now - attachedAt) seekTo=\(start.map { String(format: "%.0f", $0) } ?? "-")")
        #endif
        guard let start else {
            if cued { cueReady = true }
            return
        }
        pendingStart = nil
        // Up to two seconds early is allowed, so the seek lands on a keyframe instead of decoding
        // forward to the exact frame: joining a transmission does not need frame accuracy, and
        // the subtitles read the player's own clock, so they stay in step.
        player.seek(to: CMTime(seconds: start, preferredTimescale: 600), toleranceBefore: CMTime(seconds: 2, preferredTimescale: 600), toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self, gen == self.generation, self.state != .paused else { return }
                #if DEBUG
                print("KJTUNE seeked after=\(ContinuousClock.now - self.attachedAt)")
                #endif
                // A time the player cannot read holds nothing: NaN would never compare as moved.
                let landed = self.player.currentTime().seconds
                self.landedAt = landed.isFinite ? landed : nil
                if self.cued { self.cueReady = true; return }
                self.player.play()
            }
        }
    }

    /// Reads the player's live status rather than the value the callback carried, so a callback
    /// that arrives late cannot put back a state the viewer has already left.
    private func syncWithPlayer() {
        guard liveRadio == nil else { return }
        // The picture-in-picture window's own Play, read here first (the observer runs before the
        // window's 100 ms reading): a sound left low by a fade that a Pause cut short comes back up
        // once it plays.
        // Not while muted: a broadcast paused from the window is muted until its rejoin replaces it.
        if PiPSound.fadesBack(paused: state == .paused, followsWindow: followsWindow, muted: player.isMuted,
                              nowPlaying: player.timeControlStatus != .paused, volume: volume, holdsSound: holdsSound) {
            fadeInPending = true
        }
        switch player.timeControlStatus {
        case .playing:
            // A queued ready/seek callback cannot override a newer explicit Pause. In the
            // picture-in-picture window a Play read here is the window's own control, not a late
            // callback: followed, not undone.
            guard state != .paused || followsWindow else { player.pause(); return }
            // A join part-way through reports Playing as the seek lands, before a frame from the
            // new place is drawn; the screen then showed the frame it held, often a film's black
            // head, for a second (owner, 2026-11-19, Channel 1). Playing waits until the clock has
            // moved on from where the seek landed, so frames from there are coming through. A
            // signal that never moves stays tuning, and the start-up timeout ends it. Moved either
            // way: a scrub back during the hold (a film resumed, then rewound) also ends it.
            if let landed = landedAt {
                guard abs(player.currentTime().seconds - landed) >= 0.3 else {
                    let gen = generation
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .milliseconds(100))
                        guard let self, gen == self.generation else { return }
                        self.syncWithPlayer()
                    }
                    return
                }
                landedAt = nil
            }
            timeoutTask?.cancel()
            // The grace that cancelled task held is over: a failure from here is seen, not dropped.
            retunePending = false
            #if DEBUG
            if state != .playing { print("KJTUNE playing after=\(ContinuousClock.now - attachedAt)") }
            #endif
            state = .playing
            if fadeInPending, !holdsSound {
                fadeInPending = false
                rampUp()
            }
        case .waitingToPlayAtSpecifiedRate:
            switch state {
            // A stall mid-play, or a resume from .paused, waits with no start-up timeout left
            // to end it (`startTimeout` is cancelled once a signal plays). It gets its own.
            case .playing, .paused:
                state = .tuning
                watchForStall()
            case .tuning: break
            case .idle, .failed: break
            }
        case .paused:
            break
        @unknown default:
            break
        }
    }

    /// How long a signal that stops mid-play gets to come back before the screen says it stopped.
    private static let stallLimit: Duration = .seconds(20)

    /// The iPhone's rule (ios/Khajistan/Player/PlayerController.swift): a stall sat on the
    /// ground for good. Playing again cancels the timer; a new tuning moves the generation on.
    private func watchForStall() {
        let gen = generation
        timeoutTask?.cancel()
        timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: Self.stallLimit)
            guard let self, !Task.isCancelled, gen == self.generation, self.state == .tuning else { return }
            Self.log.error("stalled for 20 s")
            self.fail(error: nil, stalled: true)
        }
    }

    /// Every AVPlayer failure after the start-up timeout ends here (that timeout fails at once).
    /// One the network caused
    /// (SupabaseRoute.retunesPlayback) is retuned once with a fresh item, at the same live
    /// position; a refusal, or a second failure within a minute of the retune, is shown.
    private func fail(error: Error?, stalled: Bool = false) {
        // A file playing out a crossfade has handed over: it is not retuned, it just ends.
        if releasing { stop(); return }
        // A cued signal that fails is not retuned out of sight: the cut loads the programme anew.
        if cued {
            cueReady = false
            player.pause()
            state = .failed(Self.unreachable)
            return
        }
        // A late error from the item a retune is about to replace must not call the retune off.
        guard !retunePending else { return }
        // A signal already failed (the 30 s start-up timeout) is finished: a late error from its
        // still-loading item must not bring "Connecting…" back over the failure.
        guard !state.isFailed else { return }
        let events = player.currentItem?.errorLog()?.events ?? []
        let logged = events.map { (domain: $0.errorDomain, code: $0.errorStatusCode) }
        let lastAge = events.last?.date.map { -$0.timeIntervalSinceNow }
        let recent = retunedAt.map { ContinuousClock.now - $0 < Self.retuneSpacing } ?? false
        // A signal the viewer paused is never brought back by a retune: it fails as it is.
        guard !recent, state != .paused, let tuned, SupabaseRoute.retunesPlayback(error: error, logged: logged, lastAge: lastAge, stalled: stalled) else {
            player.pause()
            state = .failed(Self.unreachable)
            return
        }
        Self.log.error("retuning once")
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
            self.attach(url: tuned.url, seekTo: seekTo, title: tuned.title, subtitle: tuned.subtitle,
                        isLive: tuned.isLive, listen: tuned.listen, live: tuned.live, fadeOut: tuned.fadeOut, endTail: tuned.endTail, cross: tuned.cross)
            self.retunedAt = .now
            // The clock keeps the first tuning's start, so a later retune lands live too.
            self.tuned = tuned
        }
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

/// Keeps the Apple TV awake while something plays (owner, 2026-10-29: "the apple tv turns off if
/// i play radio or tv ... nothing is playing"). A radio station plays through LiveRadio's audio
/// engine, which tells tvOS nothing, so the box counted as idle: screensaver, then sleep, and sleep
/// stops the sound. While any player is playing or tuning, the idle timer is off; when the last one
/// stops, pauses or fails, tvOS's own screensaver and sleep come back. Players are held weakly, and
/// a sweep every 30 s lets go of the timer if a player went away while it was still playing.
@MainActor
enum KeepAwake {
    private static let players = NSHashTable<PlayerController>.weakObjects()
    private static var sweep: Task<Void, Never>?

    static func update(_ player: PlayerController) {
        players.add(player)
        apply()
        if sweep == nil {
            sweep = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(30))
                    apply()
                }
            }
        }
    }

    /// True while some player is playing or tuning.
    static var isHolding: Bool {
        players.allObjects.contains { $0.state == .playing || $0.state == .tuning }
    }

    private static func apply() {
        let hold = isHolding
        if UIApplication.shared.isIdleTimerDisabled != hold { UIApplication.shared.isIdleTimerDisabled = hold }
    }
}
