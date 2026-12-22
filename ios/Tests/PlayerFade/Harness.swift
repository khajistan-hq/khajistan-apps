import AVFoundation
import Foundation
import MediaPlayer

// Drives the app's own PlayerController through the Lost Lollywood Soundtracks fade
// (HandoverFade) on the 180 s tone that ../PlayerStall serves. One PASS or FAIL line per case,
// non-zero exit on any FAIL. Figures are written here, not read from HandoverFade.
//   ios/Tests/PlayerFade/run.sh ios|tvos [SIMULATOR_UDID] [REPO_ROOT]

@MainActor func wait(_ seconds: Double, _ condition: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(50))
    }
    return condition()
}

@main
struct FadeHarness {
    @MainActor static func main() async {
        let tone = URL(string: CommandLine.arguments[1] + "/tone.mp3")!
        var failures = 0
        func report(_ ok: Bool, _ what: String) {
            print((ok ? "PASS " : "FAIL ") + what)
            if !ok { failures += 1 }
        }
        func started(_ player: PlayerController, _ name: String) async {
            guard await wait(20, { player.state == .playing }) else {
                print("ERROR \(name) never played (state: \(player.state))")
                exit(2)
            }
        }
        /// The player's volume once its clock reaches `second`. A clock that never gets there
        /// is an error, not a silent reading.
        func volume(_ player: PlayerController, at second: Double) async -> Float {
            guard await wait(15, { player.player.currentTime().seconds >= second }) else {
                print("ERROR the clock never reached \(second) s (at \(player.player.currentTime().seconds) s, state: \(player.state))")
                exit(2)
            }
            return player.player.volume
        }

        // The last 5 s of the file are dead air, so the music ends at 175 s and an unmarked
        // soundtrack goes down over 171 to 175 s.
        let out = PlayerController()
        out.attach(url: tone, seekTo: 168, title: "out", subtitle: nil, isLive: false, fadeOut: (5, 4))
        await started(out, "fade-out")
        let before = await volume(out, at: 170.5)
        let mid = await volume(out, at: 173)
        let ended = await volume(out, at: 175.4)
        let dead = await volume(out, at: 178)
        report(before > 0.95, "full before the fade-out (volume \(before) at 170.5 s)")
        report(mid > 0.3 && mid < 0.7, "halfway down, in a straight line, 2 s before the music ends (volume \(mid) at 173 s)")
        report(ended < 0.01, "silent once the music ends (volume \(ended) at 175.4 s)")
        report(dead < 0.01, "the dead air after it stays silent (volume \(dead) at 178 s)")
        out.stop()

        // A Pause and Play inside the fade-out: the Play's fade-in must not bring the sound back
        // up for the file's last seconds.
        let held = PlayerController()
        held.attach(url: tone, seekTo: 168, title: "held", subtitle: nil, isLive: false, fadeOut: (5, 4))
        await started(held, "pause in the fade")
        _ = await volume(held, at: 173)
        held.pause()
        try? await Task.sleep(for: .milliseconds(500))
        held.resume()
        await started(held, "resume in the fade")
        try? await Task.sleep(for: .milliseconds(1200))
        report(held.player.volume < 0.01, "a Play inside the fade-out leaves the sound down (volume \(held.player.volume))")
        held.stop()

        // A handover onto a soundtrack comes up over 4 s; a tune-in keeps the player's own
        // ramp (0.9 s on the iPhone, 0.5 s on the Apple TV), from wherever the file starts.
        let next = PlayerController()
        next.attach(url: tone, seekTo: 30, title: "next", subtitle: nil, isLive: false, fadeInOver: 4)
        await started(next, "handover")
        try? await Task.sleep(for: .milliseconds(1000))
        let quarter = next.player.volume
        try? await Task.sleep(for: .milliseconds(1000))
        let rising = next.player.volume
        // Full by 5 s: the ramp's own 1/60 s steps overrun on a loaded simulator (0.97 at 4.4 s).
        try? await Task.sleep(for: .milliseconds(3000))
        let risen = next.player.volume
        report(quarter > 0.19 && quarter < 0.33 && rising > 0.4 && rising < 0.6,
               "a handover fades in over 4 s in a straight line (volume \(quarter) at 1 s, \(rising) at 2 s)")
        report(risen > 0.99, "and is full by 5 s (volume \(risen))")
        next.stop()

        #if os(tvOS)
        // The Apple TV's own handover: the next programme cued behind, silent, then the cut.
        let cued = PlayerController()
        cued.holdsSound = true
        cued.attach(url: tone, seekTo: 30, title: "cued", subtitle: nil, isLive: false, cue: true, fadeInOver: 4)
        guard await wait(20, { cued.cueReady }) else {
            print("ERROR the cue never loaded (state: \(cued.state))")
            exit(2)
        }
        cued.go()
        await started(cued, "cut")
        try? await Task.sleep(for: .milliseconds(2000))
        let cut = cued.player.volume
        report(cut > 0.3 && cut < 0.7, "a cut to a cued soundtrack fades in over 4 s (volume \(cut) at 2 s)")
        cued.stop()

        // The picture-in-picture window's own Pause and Play inside the fade-out: the Pause stops
        // the ramp part-way, and the music must still reach silence by its end.
        let window = PlayerController()
        window.attach(url: tone, seekTo: 168, title: "window", subtitle: nil, isLive: false, fadeOut: (5, 4))
        await started(window, "window")
        _ = await volume(window, at: 173.2)
        window.followsWindow = true
        window.player.pause()
        window.follow(playing: false)
        let stopped = window.player.volume
        try? await Task.sleep(for: .milliseconds(500))
        window.player.play()
        window.follow(playing: true)
        let windowEnd = await volume(window, at: 175.4)
        report(stopped > 0.05 && windowEnd < 0.01,
               "a window Pause in the fade-out still ends silent (volume \(stopped) at the Pause, \(windowEnd) at 175.4 s)")
        window.stop()

        // The strip's end handing over a file still in its music (TransmissionStore.watchSlotEnd):
        // down to nothing over 3 s, only ever down, and the next programme on the same player
        // still comes up.
        let strip = PlayerController()
        strip.attach(url: tone, seekTo: 168, title: "strip", subtitle: nil, isLive: false, fadeOut: (5, 4))
        await started(strip, "strip end")
        let full = await volume(strip, at: 169.5)
        report(full > 0.95, "full before a strip's end (volume \(full) at 169.5 s)")
        strip.fadeToHandover(over: 3)
        var rose = false, last = strip.player.volume
        _ = await wait(3.2, {
            let now = strip.player.volume
            if now > last + 0.001 { rose = true }
            last = now
            return false
        })
        let afterStrip = strip.player.volume
        report(!rose && afterStrip < 0.01, "a strip's end fades its file out in 3 s, never rising (volume \(afterStrip) at 3.2 s)")
        strip.attach(url: tone, seekTo: 30, title: "after strip", subtitle: nil, isLive: false, fadeInOver: 4)
        await started(strip, "after strip")
        try? await Task.sleep(for: .milliseconds(4400))
        report(strip.player.volume > 0.99, "and the next programme on that player comes up (volume \(strip.player.volume) at 4.4 s)")
        strip.stop()

        // A strip's end inside the file's own fade-out: that fade carries on and still reaches
        // silence when the music ends, not a fresh 3 s ramp that leaves it at a quarter volume.
        let inside = PlayerController()
        inside.attach(url: tone, seekTo: 168, title: "inside", subtitle: nil, isLive: false, fadeOut: (5, 4))
        await started(inside, "strip end inside the fade")
        _ = await volume(inside, at: 173.3)
        inside.fadeToHandover(over: 3)
        let insideEnd = await volume(inside, at: 175.6)
        report(insideEnd < 0.01, "a strip's end inside a file's own fade keeps it (volume \(insideEnd) at 175.6 s)")
        inside.stop()

        // The handover lands before the strip fade's ramp has started: the next programme must
        // still come up, not be faded out by a ramp meant for the file before it.
        let quick = PlayerController()
        quick.attach(url: tone, seekTo: 168, title: "quick", subtitle: nil, isLive: false, fadeOut: (5, 4))
        await started(quick, "quick handover")
        quick.fadeToHandover(over: 3)
        quick.attach(url: tone, seekTo: 30, title: "after quick", subtitle: nil, isLive: false, fadeInOver: 4)
        await started(quick, "after quick")
        try? await Task.sleep(for: .milliseconds(4400))
        report(quick.player.volume > 0.99, "a handover right after a strip fade is asked for still comes up (volume \(quick.player.volume) at 4.4 s)")
        quick.stop()
        #endif

        // The handover at clean_end (ProgrammeEnd): a file whose last 5 s are dead air ends at
        // 175 s, faded out by then, and its own end at 180 s is not a second handover.
        let early = PlayerController()
        var ends: [Double] = []
        early.onEnded = { ends.append(early.player.currentTime().seconds) }
        early.attach(url: tone, seekTo: 168, title: "early", subtitle: nil, isLive: false, fadeOut: (5, 4), endTail: 5)
        await started(early, "clean end")
        _ = await wait(10, { !ends.isEmpty })
        let quietAtEnd = early.player.volume
        _ = await volume(early, at: 179.5)
        try? await Task.sleep(for: .milliseconds(1500))   // past the file's own end
        let at = ends.first ?? -1
        report(at >= 174.9 && at < 175.6, "a file hands over at its clean_end (at \(at) s of 180)")
        report(quietAtEnd < 0.01, "silent by then (volume \(quietAtEnd))")
        report(ends.count == 1, "and its own end is not a second handover (\(ends.count) handovers)")
        early.stop()

        // The crossfade (the schedule's mark, 4 s): music ends at 175 s, so the handover is at
        // 171 s, and the file plays on, falling in a straight line to silence at 175 s, then stops.
        let crossing = PlayerController()
        var crossedAt: Double?
        crossing.onEnded = {
            crossedAt = crossing.player.currentTime().seconds
            crossing.playsOutWhile = { true }
        }
        crossing.attach(url: tone, seekTo: 166, title: "crossing", subtitle: nil, isLive: false, endTail: 5, cross: 4)
        await started(crossing, "crossing")
        _ = await wait(10, { crossedAt != nil })
        let lettingGo = crossing.releasing
        let halfway = await volume(crossing, at: 173)
        let stoppedAfter = await wait(3, { crossing.state == .idle })
        let crossAt = crossedAt ?? -1
        report(crossAt >= 170.95 && crossAt < 171.4, "a marked file hands over at its crossing point (at \(crossAt) s, music ends at 175)")
        report(lettingGo && halfway > 0.3 && halfway < 0.7, "and plays on under the next, halfway down at 173 s (volume \(halfway))")
        report(stoppedAfter, "and stops once silent (state: \(crossing.state))")
        crossing.stop()

        // A Pause on the programme in front stops the one playing out its fade.
        let paused = PlayerController()
        var front = true
        paused.onEnded = { paused.playsOutWhile = { front } }
        paused.attach(url: tone, seekTo: 166, title: "crossing paused", subtitle: nil, isLive: false, endTail: 5, cross: 4)
        await started(paused, "crossing paused")
        _ = await volume(paused, at: 172)
        front = false
        let stoppedOnPause = await wait(0.5, { paused.state == .idle })
        report(paused.releasing == false && stoppedOnPause, "a Pause in front stops the outgoing file at once (state: \(paused.state))")
        paused.stop()

        // At a spent roster with this programme still on the clock, the store says no: the file
        // fades out alone over the same seconds and hands over at its clean_end, once.
        let alone = PlayerController()
        var aloneEnds: [Double] = []
        alone.mayCross = { false }
        alone.onEnded = { aloneEnds.append(alone.player.currentTime().seconds) }
        alone.attach(url: tone, seekTo: 166, title: "alone", subtitle: nil, isLive: false, endTail: 5, cross: 4)
        await started(alone, "alone")
        let aloneHalf = await volume(alone, at: 173)
        let crossedAlone = !aloneEnds.isEmpty || alone.releasing
        _ = await wait(4, { !aloneEnds.isEmpty })
        let aloneAt = aloneEnds.first ?? -1
        report(!crossedAlone && aloneHalf > 0.3 && aloneHalf < 0.7,
               "a crossing the store refuses fades out alone (volume \(aloneHalf) at 173 s, no handover yet)")
        report(aloneAt >= 174.9 && aloneAt < 175.6 && aloneEnds.count == 1, "and hands over at its clean_end (at \(aloneAt) s, \(aloneEnds.count) handovers)")
        alone.stop()

        // After a crossing, the outgoing file stopping leaves the Now Playing card to the programme
        // that started under it.
        let outgoing = PlayerController()
        let incoming = PlayerController()
        var crossedOver = false
        outgoing.onEnded = {
            crossedOver = true
            outgoing.playsOutWhile = { true }
            incoming.attach(url: tone, seekTo: 30, title: "the next one", subtitle: nil, isLive: false, fadeInOver: 4)
        }
        outgoing.attach(url: tone, seekTo: 166, title: "the old one", subtitle: nil, isLive: false, endTail: 5, cross: 4)
        await started(outgoing, "now playing crossing")
        _ = await wait(10, { crossedOver })
        _ = await wait(6, { outgoing.state == .idle })
        try? await Task.sleep(for: .milliseconds(300))
        let card = MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyTitle] as? String
        report(outgoing.state == .idle && card == "the next one", "the outgoing file's stop leaves the next one's Now Playing card (card: \(card ?? "none"))")
        incoming.stop()

        #if os(tvOS)
        // A player that held its sound for a cue and was stopped is heard on its next signal (the
        // crossing's fall-back attaches the next programme on the player behind).
        let heldCue = PlayerController()
        heldCue.holdsSound = true
        heldCue.attach(url: tone, seekTo: 30, title: "cue", subtitle: nil, isLive: false, cue: true)
        _ = await wait(20, { heldCue.cueReady })
        heldCue.stop()
        heldCue.attach(url: tone, seekTo: 30, title: "after the cue", subtitle: nil, isLive: false, fadeInOver: 4)
        await started(heldCue, "after the cue")
        try? await Task.sleep(for: .milliseconds(4400))
        report(heldCue.player.volume > 0.99, "a player stopped while holding its sound is heard on its next signal (volume \(heldCue.player.volume))")
        heldCue.stop()
        #endif

        #if os(tvOS)
        // A crossing refused while the strip's-end fade is already running keeps that fade: it
        // does not start again from where it has got to and reach the handover still sounding.
        let refused = PlayerController()
        refused.mayCross = { false }
        refused.onEnded = {}
        refused.attach(url: tone, seekTo: 166, title: "refused under the strip fade", subtitle: nil, isLive: false, endTail: 5, cross: 4)
        await started(refused, "refused under the strip fade")
        _ = await volume(refused, at: 169.5)
        refused.fadeToHandover(over: 3)
        let afterStripFade = await volume(refused, at: 172.8)
        report(afterStripFade < 0.01, "a refused crossing leaves the strip's fade running (volume \(afterStripFade) at 172.8 s)")
        refused.stop()

        // A crossing point reached under the strip's-end fade (the watch read the clock a second
        // early) does not cross: that fade and the handover stand.
        let underFade = PlayerController()
        var crossedUnderFade = false
        underFade.mayCross = { true }
        underFade.onEnded = { crossedUnderFade = true }
        underFade.attach(url: tone, seekTo: 166, title: "under the strip fade", subtitle: nil, isLive: false, endTail: 5, cross: 4)
        await started(underFade, "under the strip fade")
        _ = await volume(underFade, at: 169.5)
        underFade.fadeToHandover(over: 3)
        let underEnd = await volume(underFade, at: 172.8)
        report(!crossedUnderFade && !underFade.releasing && underEnd < 0.01,
               "a crossing under the strip's fade is not taken (crossed: \(crossedUnderFade), volume \(underEnd) at 172.8 s)")
        underFade.stop()
        #endif

        // A file that reaches its handover with nobody listening yet (tuned behind, before the
        // cut gives it onEnded) hands over as soon as someone is.
        let behind = PlayerController()
        behind.attach(url: tone, seekTo: 172, title: "behind", subtitle: nil, isLive: false, endTail: 5)
        await started(behind, "behind")
        _ = await volume(behind, at: 175.5)
        var late = 0
        behind.onEnded = { late += 1 }
        _ = await wait(1, { late > 0 })
        report(late == 1, "a handover with no listener yet is not lost (\(late) once one is set)")
        behind.stop()

        let tuned = PlayerController()
        tuned.attach(url: tone, seekTo: 30, title: "tune-in", subtitle: nil, isLive: false)
        await started(tuned, "tune-in")
        try? await Task.sleep(for: .milliseconds(1200))
        report(tuned.player.volume > 0.99, "a tune-in is full within its own ramp (volume \(tuned.player.volume) at 1.2 s)")
        tuned.stop()
        exit(failures == 0 ? 0 : 1)
    }
}
