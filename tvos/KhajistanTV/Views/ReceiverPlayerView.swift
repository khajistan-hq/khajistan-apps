import SwiftUI
import UIKit

/// A receiver channel, full screen. Up or down, a click or a swipe, tunes the neighbouring channel
/// in the list the viewer came from, behind the pigeon (StationClips); left or right opens the guide
/// (owner, 2026-11-04: "bring back the down and top as channel changing, right and left shows
/// guide"); play/pause pauses, and pressing it again tunes the channel afresh, because a live
/// signal paused for a minute is not the live signal any more.
///
/// The strip's controls (Captions, Like, Guide, PiP): Select on the picture, with the strip showing,
/// lights the first, and so does right (owner, 2026-11-08); left and right then walk them, Select
/// works one, and Back lets go. Right opens the guide only on the bare picture; left always does.
struct ReceiverPlayerView: View {
    /// The channels up and down step through: the shelf the viewer came from, or the region last
    /// chosen from in the guide.
    @State private var list: [Channel]
    let surfChoice: SurfChoice?
    /// The region `list` is from: the region page the viewer came from, or the region last chosen
    /// from in the guide. Nil for a list that spans regions (a theme, Liked) and for Surf.
    @State private var listRegion: String?
    /// The name of a shelf that spans regions, which titles the guide's first page.
    @State private var listTitle: String?
    /// The guide's neighbour-region fetches, cancelled when the guide or the player closes.
    @State private var prefetches: [Task<Void, Never>] = []

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Two signals: the one on screen, and the next one tuning out of sight and out of hearing
    /// until the cut. Each keeps its own layer, so the cut is a change of which layer shows.
    @State private var playerA = PlayerController()
    @State private var playerB = PlayerController()
    @State private var aIsFront = true
    @State private var current: Channel
    /// The channel the last up or down press asked for, until the wipe has tuned it. A second
    /// press steps on from here, not from the channel still on screen.
    @State private var destination: Channel?
    @State private var controls = ReceiverControlsVisibility()
    @State private var hideTask: Task<Void, Never>?
    @State private var tuneTask: Task<Void, Never>?
    @State private var tuneIntent = ReceiverTuneIntent()
    @State private var changeTask: Task<Void, Never>?
    /// The Captions control takes focus only when the viewer moves right to it, so the focus engine
    /// never lands on it from an up or down press, which change channel.
    /// The strip control the remote has lit: Right lights Captions (when offered) then Like, Left
    /// lets go, Select works it. Focus never leaves the surface (see below).
    @State private var armed: Chip?
    /// Clicks on the bare picture, told single from double.
    @State private var clicks = ClickTally()
    /// The finger's upward travel on the touch surface, for the Up tvOS does not send (see pan).
    @State private var upSwipe = UpSwipe()
    @State private var likeNote: String?
    /// A dead signal moves on by itself: the channels that failed on this screen (never tried
    /// twice by the move), the pending move, and what the strip says about it.
    @State private var deadHere: Set<String> = []
    @State private var moveOnTask: Task<Void, Never>?
    @State private var moveOnNote: String?
    /// The last failure was an account refusal: the screen waits for the viewer, never moves past it.
    @State private var failedAtGate = false
    /// The resolver could not reach our own host (no network, or our side down): every channel would fail the same way,
    /// so the screen waits rather than walking the list (Fable round 1, PR 64).
    @State private var failedOffline = false
    /// The dead channel a move is already pending for: a second call for it says nothing new.
    @State private var movingOnFrom: String?
    /// The song on the channel on screen (NowPlaying), or "".
    @State private var song = ""
    /// The guide, risen over the bottom of the picture: the row the remote has lit, as an index in
    /// `list`. Up and down walk it, Select tunes, Left or Menu closes it. Like the strip's
    /// controls, it is lit by the remote and never takes focus.
    @State private var guideRow: Int?
    /// The region the guide shows (nil: the shelf the viewer came from, such as Surf's), and its
    /// channels of the medium playing. Left and right step through the regions.
    @State private var guideRegion: String?
    @State private var guideList: [Channel] = []
    @State private var guideLoading = false
    /// The region's channels could not be fetched: the guide says so and Select asks again.
    @State private var guideFailed = false
    @State private var guideLoad: Task<Void, Never>?
    /// Set as the screen closes: the remote's recognisers stay on the window until the cover's
    /// animation ends, and a click then must not tune a player already stopped.
    @State private var leaving = false
    /// Picture in picture for the two layers (PictureInPicture.swift).
    @State private var pip = PictureInPicture()
    private enum Chip { case captions, like, visualizer, guide, pip }
    /// The viewer's visualizer choice, shared with SoundStage (Core/Visualizer.swift).
    @AppStorage(VisualizerMode.key) private var visualizerStored = VisualizerMode.khajistan.rawValue
    @AppStorage(VisualizerMode.natureKey) private var visualizerNatureStored = VisualizerMode.nature.rawValue
    private var captionArmed: Bool { armed == .captions }
    @State private var stripHeight: CGFloat = 0
    @FocusState private var focus: PlayerFocus?

    /// The signal on screen, which everything on the screen reads.
    private var controller: PlayerController { aIsFront ? playerA : playerB }
    /// The signal a channel change tunes, behind the one on screen.
    private var incoming: PlayerController { aIsFront ? playerB : playerA }

    /// Closes the screen when UIKit presented it (TopScreen, a restore from the PiP window);
    /// SwiftUI's dismiss otherwise.
    private let close: (() -> Void)?

    /// The channel playing in the picture-in-picture window, when this screen opens as its Full
    /// screen: the screen takes that player over as it plays, as Apple TV hands a channel back.
    private let resuming: PlayerController?

    init(channel: Channel, list: [Channel], surfChoice: SurfChoice? = nil, regionId: String? = nil, listTitle: String? = nil,
         close: (() -> Void)? = nil, resuming: PlayerController? = nil) {
        self.close = close
        self.resuming = resuming
        _playerA = State(initialValue: resuming ?? PlayerController())
        _list = State(initialValue: list)
        self.surfChoice = surfChoice
        _listRegion = State(initialValue: regionId)
        _listTitle = State(initialValue: listTitle)
        _current = State(initialValue: channel)
    }

    var body: some View {
        // Taken from the skin and handed down, so the clip layer and the kickers read it even in
        // the full-screen cover, which is a hosting controller of its own.
        let palette = Palette(model.skin)
        ZStack {
            // An opaque ground under everything, as Transmission's player has: while the guide fades
            // in over the shrinking picture, the region page under this cover showed through it.
            palette.ground.ignoresSafeArea().zIndex(-2)
            // The guide lies under the picture and fills the screen; the picture shrinks to the
            // guide's window and uncovers it, as on Transmission (owner, 2026-11-28).
            if let guideRow {
                ReceiverGuide(list: guideList, current: current, lit: guideRow,
                              medium: (destination ?? current).mediaType, title: guideTitle,
                              turns: guideRegions.count > 1, loading: guideLoading, failed: guideFailed)
                    .transition(.opacity)
                    // Held above the ground and under everything else: a view leaving a ZStack loses
                    // its place without an explicit zIndex, so the closing guide dropped under the
                    // ground at once instead of fading while the picture grew back over it.
                    .zIndex(-1)
            }
            // What the channel shows (its black, both players, the radio's stage) is one layer laid
            // out at the screen's size; with the guide open only its transform changes, onto the
            // guide's window. The same players and the same decode: nothing restarts.
            ZStack {
                // A picture that does not fill the screen sits on black, whatever the skin (owner,
                // 2026-10-05). Radio, which has no picture, keeps the skin's ground.
                (showsPicture ? Color.black : palette.ground).ignoresSafeArea()
                PlayerLayerView(player: playerA.player, onLayer: pip.bind)
                    .ignoresSafeArea()
                    .opacity(aIsFront ? 1 : 0)
                PlayerLayerView(player: playerB.player, onLayer: pip.bind)
                    .ignoresSafeArea()
                    .opacity(aIsFront ? 0 : 1)
                // Radio: the dancer, when the carrier can be read and the stream carries a beat, in
                // front of the channel's name, or the visualizer the viewer chose (SoundStage). The
                // band says live radio; the centre carries the name.
                SoundStage(controller: controller, eligible: current.mediaType == "radio", reverent: current.isReverent) {
                    if current.mediaType == "radio" && controller.state == .playing {
                        RadioNowPlaying(channel: current, song: song)
                    }
                }
            }
            .frame(width: UIScreen.main.bounds.width, height: UIScreen.main.bounds.height)
            // Nothing of the layer is drawn outside the screen's own rectangle, so in the window
            // the picture is the window's size and no larger.
            .clipped()
            // Transformed where it is drawn, as Transmission's picture is: the layout stays the
            // screen's, so the players are not laid out again at the window's size.
            .visualEffect { [window = guideRow == nil ? nil : pictureWindow] layer, _ in
                layer.scaleEffect(window?.scale ?? 1, anchor: .topLeading).offset(window?.offset ?? .zero)
            }
            .ignoresSafeArea()
            .accessibilityHidden(guideRow != nil)
            // The focus target. It draws nothing; its job is to hold focus so the remote's
            // presses reach the handlers below. A click works the Captions control when the viewer
            // has moved to it, and otherwise wakes the overlay. Focus never leaves it: moving
            // focus onto a control as it appears did not take on a real Apple TV, so Select fell
            // through to here and captions could not be turned on (owner, 2026-10-06).
            Button(action: selectOnSurface) {
                Color.clear
            }
            .buttonStyle(SurfaceButtonStyle())
            .focused($focus, equals: .surface)
            .defaultFocus($focus, .surface)
            // The surface is the only thing VoiceOver lands on, so it says what is on and offers
            // what the arrows and the strip do.
            .accessibilityLabel(surfaceLabel)
            // No swipe in the hint: under VoiceOver a swipe moves VoiceOver; the Guide action is below.
            .accessibilityHint(surfaceHint)
            .accessibilityAction(named: "Next channel") { step(by: 1) }
            .accessibilityAction(named: previousActionName) { step(by: -1) }
            .accessibilityAction(named: captionsActionName) { model.captions.toggle(); wake() }
            .accessibilityAction(named: "Like") { like() }
            .accessibilityAction(named: "Guide") { openGuide() }
            .accessibilityAction(named: "Picture in picture") { startPictureInPicture() }
            RemoteSwipeReader(onPan: pan).frame(width: 0, height: 0).accessibilityHidden(true)
            // Under the full-screen guide the strip would sit over its rows: the guide says it all.
            overlay(palette)
                .opacity(guideRow == nil ? 1 : 0)
            CaptionLayer(text: model.captions.text, skin: model.skin, status: model.captions.sentenceStatus,
                         overPicture: showsPicture, lift: stripShown ? stripHeight : 0)
                // Not over the guide: the picture is in the guide's small window.
                .opacity(guideRow == nil ? 1 : 0)
            StationClipLayer(clips: model.clips)
        }
        .environment(\.palette, palette)
        .foregroundStyle(palette.ink)
        // A click and a swipe alike: up and down change channel, left and right open the guide.
        // Inside the guide up and down walk the rows and left and right turn the region.
        .onMoveCommand { direction in
            // The screen is closing: a press now must not act on a signal already handed on.
            guard !leaving else { return }
            wake()
            if direction == .up {
                // The finger's travel has done this touch's Up already (pan).
                if upSwipe.touching, upSwipe.rows < 0 { return }
                upSwipe.byCommand = true
            }
            if let row = guideRow {
                let count = guideList.count
                switch direction {
                // The rows slide; what they say and the lit plate change at once (GuideRowsWindow).
                case .up: if count > 0 { moveGuideRow(to: (row - 1 + count) % count, from: row) }
                case .down: if count > 0 { moveGuideRow(to: (row + 1) % count, from: row) }
                case .left: turnGuide(by: -1)
                case .right: turnGuide(by: 1)
                default: break
                }
                return
            }
            let input: RemoteMap.Input
            switch direction {
            case .up: input = .up
            case .down: input = .down
            case .left: input = .left
            case .right: input = .right
            @unknown default: return
            }
            perform(RemoteMap.action(input, in: armed == nil ? .picture : .controls))
        }
        .onPlayPauseCommand {
            // A radio handed to the small player, or a picture sent to PiP, keeps playing.
            guard !leaving else { return }
            switch controller.state {
            case .playing, .tuning:
                pauseReceiver()
            case .idle, .paused, .failed:
                // A retune of the same channel replaces any move pending for it.
                if destination != nil { pauseReceiver() } else { stopMovingOn(); tune(current) }
            }
            wake()
        }
        .onExitCommand {
            // Back closes the guide, then lets go of an armed control, as it leaves any control.
            if guideRow != nil {
                closeGuide()
                return
            }
            let hidesStrip = stripShown && showsPicture && controller.state == .playing && destination == nil && OverlayTiming.hidesItself
            if armed != nil {
                armed = nil
                // Over a playing picture the strip goes with it, so two Backs leave, as on Apple's app.
                if hidesStrip { hideTask?.cancel(); controls.hide() } else { wake() }
                return
            }
            // Then hides the strip over a playing picture, as Apple's info panel goes; the next
            // Back leaves. Radio has no picture to uncover, so its first Back leaves.
            if hidesStrip {
                hideTask?.cancel()
                controls.hide()
                return
            }
            // Radio plays on under the screens, in the small player, as Sonos keeps playing
            // while you browse; a picture stops with its screen.
            if current.mediaType == "radio", destination == nil, controller.state == .playing {
                model.radioAway = RadioAway(channel: current, list: list, controller: controller, surfChoice: surfChoice,
                                           listRegion: listRegion, listTitle: listTitle)
            }
            stopEverything()
            if let close { close() } else { dismiss() }
        }
        .onChange(of: controller.state) { _, state in
            wake()
            if state.isFailed { moveOnFromDeadSignal() }
        }
        .onChange(of: focus) { wake() }
        // A control cannot stay lit on a strip nobody can see: Select would work it blind.
        .onChange(of: stripShown) { _, shown in if !shown { armed = nil } }
        .onChange(of: pipOffered) { _, offered in if !offered, armed == .pip { armed = nil } }
        .onChange(of: visualizerOffered) { _, offered in if !offered, armed == .visualizer { armed = nil } }
        .onReceive(NotificationCenter.default.publisher(for: UIAccessibility.voiceOverStatusDidChangeNotification)) { _ in wake() }
        .onReceive(NotificationCenter.default.publisher(for: UIAccessibility.switchControlStatusDidChangeNotification)) { _ in wake() }
        .task {
            await open()
            #if DEBUG
            // `-kjautochange 6` steps to the next channel that many times, ten seconds apart, so
            // the flights can be measured on a device with no one at the remote.
            let n = UserDefaults.standard.integer(forKey: "kjautochange")
            for _ in 0..<n {
                try? await Task.sleep(for: .seconds(10))
                print("KJCLOCK \(current.id) \(controller.clockReport)")
                if Task.isCancelled { return }
                step(by: 1)
            }
            #endif
        }
        .task { await model.saves.load() }
        // A new channel starts with no song; the watch asks every 20 s while it stays on screen.
        .task(id: current.id) {
            song = ""
            guard current.mediaType == "radio" || current.mediaType == "tv" else { return }
            await NowPlaying.watch(current.id, active: { controller.state == .playing }) { song = $0 }
        }
        // The Receiver is not redrawn under an open player (ReceiverStore.playerDidOpen).
        .onAppear { model.receiver.playerDidOpen() }
        .onDisappear {
            stopEverything()
            model.receiver.playerDidClose()
        }
    }

    // MARK: - Overlay

    /// The status band across the top and the panel on the ground below. Both go together.
    private func overlay(_ palette: Palette) -> some View {
        // During a change the strip names where the viewer is going, not the channel being left.
        let shown = destination ?? current
        return VStack(spacing: 0) {
            Spacer(minLength: 0)
            // Remove the hidden strip so its controls also leave accessibility traversal.
            // Hiding the container alone leaves its custom accessibility actions exposed on tvOS.
            if stripShown {
                // The place's own time is read on the minute, so a strip left up keeps it current.
                TimelineView(.everyMinute) { context in
                PlayerStrip(
                    // Radio carries its name in display type on the ground; the strip leaves it out.
                    name: destination == nil && current.mediaType == "radio" && controller.state == .playing ? nil : shown.name,
                    detail: stripDetail(at: context.date),
                    // No "broadcast by" line on the television: it stays on the website (owner,
                    // 2026-11-16: "i dont want info like 'regional broadcast by...' the apple tv").
                    attribution: nil,
                    trailing: stripTrailing,
                    accessory: AnyView(stripControls)
                )
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { stripHeight = $0 }
                .transition(.opacity.combined(with: .offset(y: 40)))
            }
        }
        .animation(reduceMotion ? .linear(duration: 0.15) : .smooth(duration: 0.35), value: stripShown)
        #if DEBUG
        .overlay(alignment: .topLeading) { KeepAwakeReadout() }
        // The state and the channel id, for the UI tests. Debug builds only: VoiceOver read the
        // raw id aloud, and the surface's label carries the name.
        .overlay(alignment: .bottomLeading) {
            Text(stateText)
                .font(.system(size: 1))
                .opacity(0.01)
                .accessibilityIdentifier("playerState")
                .overlay {
                    Text(current.id)
                        .font(.system(size: 1))
                        .opacity(0.01)
                        .accessibilityIdentifier("currentChannel")
                }
        }
        #endif
    }

    /// A click on the touch surface. In the guide it tunes the lit row and on a lit control it works
    /// the control, both at once. On the picture one click is the next channel and two a random
    /// channel, so a lone click waits `ClickTally.window` for a second one.
    private func selectOnSurface() {
        guard !leaving else { return }
        if let guideRow {
            if guideList.indices.contains(guideRow) { pick(guideList[guideRow]) } else if guideFailed { turnGuide(by: 0) }
            return
        }
        if armed != nil {
            perform(RemoteMap.action(.click, in: .controls))
            return
        }
        let at = ProcessInfo.processInfo.systemUptime
        switch clicks.click(at: at) {
        case .double: perform(RemoteMap.action(.doubleClick, in: .picture))
        case .wait:
            Task {
                try? await Task.sleep(for: .milliseconds(Int(ClickTally.window * 1000)))
                if clicks.settle(at), !leaving { perform(RemoteMap.action(.click, in: .picture)) }
            }
        }
    }

    /// tvOS gives this screen no move for a swipe up on the first Siri Remote (measured on the owner's
    /// Apple TV HD, 2026-11-28: 28 remote events, down, left, right and clicks, and not one up). So
    /// Up is read from the finger's travel: on the picture once a touch, in the guide a row per
    /// `RemoteGesture.rowTravel`. An Up move that does arrive (an arrow press) takes the touch instead.
    private func pan(_ state: UIGestureRecognizer.State, _ travel: CGPoint) {
        if state == .began {
            upSwipe.rows = 0
            upSwipe.byCommand = false
        }
        upSwipe.touching = state == .began || state == .changed
        guard !leaving, !upSwipe.byCommand, abs(travel.y) > abs(travel.x) else { return }
        let rows = RemoteGesture.rows(travel: Double(travel.y))
        guard rows < upSwipe.rows else { return }
        let steps = upSwipe.rows - rows
        let first = upSwipe.rows == 0
        upSwipe.rows = rows
        wake()
        if let row = guideRow {
            let count = guideList.count
            if count > 0 { moveGuideRow(to: ((row - steps) % count + count) % count, from: row) }
        } else if first {
            perform(RemoteMap.action(.up, in: armed == nil ? .picture : .controls))
        }
    }

    /// What RemoteMap asked for, done on this screen (owner, 2026-11-28: down opens the guide, up
    /// lights the controls, left and right change channel).
    private func perform(_ action: RemoteMap.Action) {
        switch action {
        case .openGuide: openGuide()
        case .lightControls: if stripShown, !isFailed { armed = .captions }
        case .letGo:
            armed = nil
            wake()
        case .previousChannel: click(by: -1)
        case .nextChannel: click(by: 1)
        case .randomChannel: randomChannel()
        case .walk(let by): if by > 0 { moveRight() } else { moveLeft() }
        case .work: workArmed()
        case .none: break
        }
    }

    /// Works the lit control.
    private func workArmed() {
        switch armed {
        case .captions:
            model.captions.toggle()
            wake()
        case .like:
            like()
            wake()
        case .visualizer:
            cycleVisualizer()
            wake()
        case .guide: openGuide()
        case .pip: startPictureInPicture()
        case nil: break
        }
    }

    /// A double click: any channel of the shelf but this one. Surf's next channel is already a
    /// random one the viewer has not visited, so there it is the same as a click.
    private func randomChannel() {
        guard guideRow == nil, !leaving else { return }
        wake()
        armed = nil
        guard surfChoice == nil else { return step(by: 1) }
        stopMovingOn()
        let from = destination ?? current
        guard let target = RemoteMap.random(from: list, not: from, roll: Double.random(in: 0..<1)) else { return }
        destination = target
        changeTask?.cancel()
        changeTask = Task { await change(to: target) }
    }

    // Taken out of the body, which grew past what the type checker reads in time.
    private var surfaceLabel: String {
        [(destination ?? current).name, (destination ?? current).place].filter { !$0.isEmpty }.joined(separator: ", ")
    }
    private var surfaceHint: String {
        surfChoice == nil ? "Left or right changes channel, down opens the guide, up reaches the controls."
            : "Left or right surfs the whole selected atlas without repeats. Down opens the guide, up reaches the controls."
    }
    private var previousActionName: String { surfChoice == nil ? "Previous channel" : "Another unvisited channel" }
    private var captionsActionName: String { model.captions.isEnabled ? "Captions off" : "Captions on" }

    /// While a signal tunes the ground already says so; the strip waits for the picture.
    private var stripShown: Bool {
        guard controls.isVisible else { return false }
        switch controller.state {
        case .playing, .paused, .failed: return true
        case .idle, .tuning: return false
        }
    }

    /// What follows the name: a failure's reason, Paused, the captions' note, or the place.
    private func stripDetail(at date: Date) -> String? {
        if let destination { return destination.place.isEmpty ? nil : destination.place }
        // The place leads in every state (owner, 2026-11-28: "showing the main metadata like country
        // always"); what the moment has to say follows it.
        let place = current.placeAndTime(at: date)
        func afterPlace(_ note: String) -> String { place.isEmpty ? note : place + " \u{00B7} " + note }
        switch controller.state {
        case .failed(let message): return afterPlace(moveOnNote ?? likeNote ?? message)
        case .paused: return afterPlace("Paused")
        default:
            if let likeNote { return afterPlace(likeNote) }
            // Radio prints its song on the ground; television carries it after the place.
            let tvSong = current.mediaType == "tv" ? NowPlaying.caption(song: song, mediaType: "tv") : nil
            // A captions note hides the song only while captions are on. With them off, tuning
            // writes the channel's parked reason ("No captions: …") on almost every music
            // channel, and the song never showed on television.
            // The place stays first; the captions note follows it (owner, 2026-11-27: "the country
            // name should stay right now the captions message takes place for it").
            let note = !model.captions.note.isEmpty && (tvSong == nil || model.captions.isEnabled) ? model.captions.note : nil
            let line = [place.isEmpty ? nil : place, note ?? tvSong].compactMap { $0 }.joined(separator: " \u{00B7} ")
            return line.isEmpty ? nil : line
        }
    }

    /// The site's Captions button: its label says what is on and what is left. Right lights it,
    /// Select works it, left lets it go; no up or down press can land on it.
    private var captionsControl: some View {
        StripChipStyle.face(Text(captionsFace), isOn: model.captions.isEnabled, selected: captionArmed)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(model.captions.label)
            .accessibilityIdentifier("captionsControl")
            .accessibilityAction { model.captions.toggle(); wake() }
            // Lit by the remote rather than focused: tests and VoiceOver read it as selected.
            .accessibilityAddTraits(captionArmed ? .isSelected : [])
            .accessibilityValue(model.captions.isEnabled ? "On" : "Off")
    }

    /// "CC Off" or "CC On · English", with what is left on the account: the chip says plainly
    /// that Select turns captions off as well as on (owner, 2026-11-04).
    private var captionsFace: String {
        let rest = model.captions.label.replacingOccurrences(of: "Captions", with: "")
        return "CC " + (model.captions.isEnabled ? "On" : "Off") + rest
    }

    private var stripControls: some View {
        HStack(spacing: 14) {
            captionsControl
            likeControl
            if visualizerShown { visualizerControl.opacity(visualizerOffered ? 1 : 0.4) }
            guideControl.opacity(guideOffered ? 1 : 0.4)
            // The button keeps its place for the whole channel and is dim until it can act: drawn only
            // while playing, it made the row re-flow at every tune (owner, 2026-11-28: "shows buttons
            // then moves them its so glitchy").
            if pipShown { pipControl.opacity(pipOffered ? 1 : 0.4) }
        }
    }

    /// Picture in picture: a picture playing on AVPlayer, with no change under way. Radio has no
    /// picture, and keeps playing in the small player when its screen closes.
    private var pipOffered: Bool { pipShown && destination == nil && controller.state == .playing }

    /// Whether the channel has a PiP button at all: a fact of the channel, not of the moment.
    private var pipShown: Bool { PictureInPicture.isSupported && current.mediaType != "radio" }

    private var pipControl: some View {
        StripChipStyle.face(Text("PiP"), isOn: false, selected: armed == .pip)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("Picture in picture")
            .accessibilityIdentifier("pipControl")
            .accessibilityAction { startPictureInPicture() }
            .accessibilityAddTraits(armed == .pip ? .isSelected : [])
    }

    /// The picture goes to a corner and the screen closes behind it; the channel stays in
    /// `model.radioAway`, which keeps it playing as it keeps a radio (one signal at a time: the
    /// next player to start closes the window). Full screen from the window opens the channel
    /// again; closing the window stops it.
    private func startPictureInPicture() {
        guard pipOffered else { return }
        armed = nil
        let player = controller
        let away = RadioAway(channel: current, list: list, controller: player, surfChoice: surfChoice,
                             listRegion: listRegion, listTitle: listTitle, pip: pip)
        pip.title = current.name
        // Live captions are a transcription, not a track: tvOS's window cannot carry them, and
        // they are paid by the hour, so they stop with the screen (stopEverything).
        // The bar's and the remote's Play/Pause work the player as the screen's does.
        pip.onSetPlaying = { playing in playing ? player.resume() : player.pause() }
        pip.controller = player
        pip.onStart = { [pip] in
            // A channel step between Select and the window opening stopped this player.
            // Nor one while a newer channel is being tuned behind the pigeon (`destination` is set until the cut):
            // that change would be cancelled by the window closing the screen (2026-12-11).
            guard destination == nil, player.state == .playing || player.state == .tuning else { pip.stop(); return }
            model.radioAway = away
            stopEverything()
            if let close { close() } else { dismiss() }
        }
        pip.onFail = { say($0) }
        pip.onRestore = { [model] in model.restoring = away }
        pip.onEnd = { [model] in
            if model.radioAway?.controller === player { model.silenceRadio() } else { player.stop() }
        }
        if !pip.start(player.player) {
            pip.letGo()
            say("Picture in picture is not ready yet. Try again in a moment.")
        }
        wake()
    }

    /// The guide, as a live TV app offers one: every channel of the shelf the viewer came from,
    /// LIVE on the one playing, one press to another.
    private var guideControl: some View {
        StripChipStyle.face(Text("Guide"), isOn: guideRow != nil, selected: armed == .guide)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("Guide")
            .accessibilityIdentifier("guideControl")
            .accessibilityAction { openGuide() }
            .accessibilityAddTraits(armed == .guide ? .isSelected : [])
    }

    /// Where the picture sits while the guide is open: the scale and offset that carry the full
    /// screen onto ReceiverGuide.pictureRect, scaled about the screen's top left corner.
    private var pictureWindow: (scale: CGFloat, offset: CGSize) {
        let screen = UIScreen.main.bounds.size
        let rect = ReceiverGuide.pictureRect(in: screen)
        return (rect.width / max(1, screen.width), CGSize(width: rect.minX, height: rect.minY))
    }

    private func openGuide() {
        guard guideOffered else { return }
        stopMovingOn()
        hideTask?.cancel()
        guideLoad?.cancel()
        guideLoading = false
        guideFailed = false
        // The medium playing only, as on every page the guide turns to.
        let medium = (destination ?? current).mediaType
        guideList = list.filter { $0.mediaType == medium }
        // A region page's list is titled by its region; a cross-region shelf and Surf by name.
        guideRegion = surfChoice == nil && listTitle == nil ? homeRegion : nil
        withAnimation(CardMotion.panel(reduceMotion: reduceMotion)) {
            guideRow = guideList.firstIndex { $0.id == (destination ?? current).id } ?? 0
        }
        prefetchGuide(around: guideRegion ?? homeRegion)
    }

    /// Every region with a list, in the atlas the receiver shows (the switch on its front).
    private var guideRegions: [ReceiverIndex.Region] {
        guard let index = model.receiver.index else { return [] }
        let scope: ShuffleScope = model.extendedAtlas ? .everywhere : .main
        return index.listedRegions.filter { scope.includes(tier: $0.tier) }
    }

    private var guideOffered: Bool { list.count > 1 || guideRegions.count > 1 }

    /// The region the shelf came from, or the first of the channel's own.
    private var homeRegion: String? {
        let ids = guideRegions.map(\.id)
        if let listRegion, ids.contains(listRegion) { return listRegion }
        return (destination ?? current).regionIds?.first { ids.contains($0) }
    }

    private var guideTitle: String {
        guard let guideRegion else { return listTitle ?? "Surf" }
        return guideRegions.first { $0.id == guideRegion }?.label ?? guideRegion
    }

    /// Up, Down or a swipe in the guide: the rows slide, or cut round the end of the list; what
    /// they say and the lit plate change at once (GuideRowsWindow).
    private func moveGuideRow(to row: Int, from: Int) {
        withAnimation(GuideRowsWindow<EmptyView>.motion(from: from, to: row, reduceMotion: reduceMotion)) { guideRow = row }
    }

    /// Left or right in the guide: the neighbouring region's channels of the medium playing. The
    /// name changes at once; the rows follow when the region's list has loaded (cached after once).
    private func turnGuide(by delta: Int) {
        let regions = guideRegions
        guard regions.count > 1 else { return }
        let from = regions.firstIndex { $0.id == (guideRegion ?? homeRegion) } ?? (delta > 0 ? -1 : 0)
        let target = regions[((from + delta) % regions.count + regions.count) % regions.count]
        let medium = (destination ?? current).mediaType
        guideRegion = target.id
        guideFailed = false
        // A region already read turns in the same frame: no Loading between two full lists.
        let held = model.receiver.heldChannels(regionId: target.id, cameras: medium == "camera")?.filter { $0.mediaType == medium }
        if let held {
            showGuideList(held)
        } else {
            guideList = []
            guideRow = 0
            guideLoading = true
        }
        readGuideRegion(target.id, medium: medium, held: held?.map(\.id))
        prefetchGuide(around: target.id)
    }

    /// Reads a region the guide has turned to, and settles the rows by GuideTurn: the held list
    /// was filtered by controls that may be stale, so the read replaces it where it differs,
    /// keeping the lit channel lit; a failed read leaves it; a read the store refused (the dial
    /// changed meanwhile) reads once more behind Loading.
    private func readGuideRegion(_ id: String, medium: String, held: [String]?, retried: Bool = false) {
        guideLoad?.cancel()
        guideLoad = Task {
            var channels: [Channel] = []
            let read: GuideTurn.Read
            do {
                channels = try await model.receiver.channels(regionId: id, cameras: medium == "camera").filter { $0.mediaType == medium }
                read = .channels(channels.map(\.id))
            } catch is CancellationError {
                read = .refused
            } catch {
                read = .failed
            }
            guard !Task.isCancelled, guideRegion == id else { return }
            guard guideRow != nil else {
                // Picked from these rows while the read was out: the stepping list it copied takes
                // the read's answer too.
                if surfChoice == nil, GuideTurn.steppingList(list.map(\.id), held: held, read: read) != nil { list = channels }
                return
            }
            // A failed read with no list on screen is not an empty region (2026-12-11): the guide
            // says the channels did not load, and Select asks again.
            if case .failed = read, held == nil { guideFailed = true } else { guideFailed = false }
            switch GuideTurn.outcome(held: held, read: read, retried: retried) {
            case .leave: break
            case .show: showGuideList(channels, lit: guideRow.flatMap { guideList.indices.contains($0) ? guideList[$0].id : nil })
            case .readAgain:
                guideList = []
                guideRow = 0
                guideLoading = true
                readGuideRegion(id, medium: medium, held: nil, retried: true)
            }
        }
    }

    /// A region's rows on screen, lit on `lit` while it is still listed, else on the channel
    /// playing when the region carries it.
    private func showGuideList(_ channels: [Channel], lit: String? = nil) {
        guideList = channels
        guideRow = GuideTurn.litIndex(in: channels.map(\.id), lit: lit, playing: (destination ?? current).id)
        guideLoading = false
    }

    private func cancelPrefetches() {
        prefetches.forEach { $0.cancel() }
        prefetches = []
    }

    /// Fetches the regions either side of this one into the store's cache, so the next left or
    /// right shows its channels at once instead of "Loading".
    private func prefetchGuide(around regionId: String?) {
        let regions = guideRegions
        guard regions.count > 1, let at = regions.firstIndex(where: { $0.id == regionId }) else { return }
        let cameras = (destination ?? current).mediaType == "camera"
        cancelPrefetches()
        for delta in [1, -1] {
            let id = regions[((at + delta) % regions.count + regions.count) % regions.count].id
            prefetches.append(Task { _ = try? await model.receiver.channels(regionId: id, cameras: cameras) })
        }
    }

    /// Closing lets go of the Guide control too: the viewer has left it, and an armed control
    /// keeps the strip up and takes the next Menu.
    private func closeGuide() {
        guideLoad?.cancel()
        cancelPrefetches()
        withAnimation(CardMotion.panel(reduceMotion: reduceMotion)) { guideRow = nil }
        armed = nil
        wake()
        if isFailed { moveOnFromDeadSignal() }
    }

    /// A channel chosen in the guide: the same change as a press up or down, behind the pigeon.
    /// The row already on screen is the exception: it closes the guide, as Back does.
    private func pick(_ target: Channel) {
        // The channel already on screen: exactly Back (the list stays the one it was tuned from,
        // and a dead signal moves on).
        guard target.id != (destination ?? current).id else { return closeGuide() }
        stopMovingOn()
        withAnimation(CardMotion.panel(reduceMotion: reduceMotion)) { guideRow = nil }
        armed = nil
        // Up and down then step through the region chosen from. Surf keeps its own walk.
        // A list of one still becomes the shelf, so the guide reopens on this region and Up and Down
        // (which step only where there is another channel) stay quiet (2026-12-11).
        if surfChoice == nil, !guideList.isEmpty {
            list = guideList
            if guideRegion != nil { listRegion = guideRegion; listTitle = nil }
        }
        if let surfChoice { model.surfHistory.visit(target, for: surfChoice) }
        destination = target
        changeTask?.cancel()
        changeTask = Task { await change(to: target) }
    }

    /// Like: saved on the account, so it is on the dashboard and every device signed in to it.
    private var likeControl: some View {
        let liked = model.saves.isSaved(current)
        return StripChipStyle.face(Text(liked ? "Liked" : "Like"), isOn: liked, selected: armed == .like)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(liked ? "Liked" : "Like")
            .accessibilityIdentifier("likeControl")
            .accessibilityAction { like() }
            .accessibilityAddTraits(armed == .like ? .isSelected : [])
            .accessibilityValue(liked ? "On" : "Off")
    }

    /// Radio, where the dancer or a visualizer takes the picture's place; not for a viewer who has
    /// asked for less motion, who gets neither.
    private var visualizerOffered: Bool { visualizerShown && destination == nil }

    /// Whether the channel has a visualizer control at all: a fact of the channel, not of the moment.
    private var visualizerShown: Bool { current.mediaType == "radio" && !reduceMotion }

    private var visualizerMode: VisualizerMode {
        VisualizerMode.current(reverent: current.isReverent, stored: visualizerStored, storedNature: visualizerNatureStored)
    }

    /// "Visualizer · Dancer", "· Khajistan", "· Off"; "· Nature" or "· Off" on a reverent channel.
    /// Right lights it, Select cycles it, as Captions.
    private var visualizerControl: some View {
        StripChipStyle.face(Text(visualizerMode.label), isOn: visualizerMode != .off, selected: armed == .visualizer)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(visualizerMode.label)
            .accessibilityIdentifier("visualizerControl")
            .accessibilityAction { cycleVisualizer(); wake() }
            .accessibilityAddTraits(armed == .visualizer ? .isSelected : [])
    }

    private func cycleVisualizer() {
        let reverent = current.isReverent
        let next = visualizerMode.next(reverent: reverent).rawValue
        if reverent { visualizerNatureStored = next } else { visualizerStored = next }
    }

    /// Left or right on the picture, or a click: the neighbouring channel.
    private func click(by delta: Int) {
        guard guideRow == nil, !leaving else { return }
        wake()
        armed = nil
        step(by: delta)
    }

    private func moveRight() {
        switch armed {
        case .captions: armed = .like
        case .like:
            if visualizerOffered { armed = .visualizer } else if guideOffered { armed = .guide } else if pipOffered { armed = .pip }
        case .visualizer: if guideOffered { armed = .guide } else if pipOffered { armed = .pip }
        case .guide: if pipOffered { armed = .pip }
        case .pip, nil: break
        }
    }

    private var isFailed: Bool { if case .failed = controller.state { return true } else { return false } }

    private func moveLeft() {
        switch armed {
        case .pip: armed = guideOffered ? .guide : visualizerOffered ? .visualizer : .like
        case .guide: armed = visualizerOffered ? .visualizer : .like
        case .visualizer: armed = .like
        case .like: armed = .captions
        // Left on the first control stops there (owner, 2026-11-07).
        case .captions, nil: break
        }
    }

    private func like() {
        guard model.saves.canSave else {
            say("Sign in under Account to like channels.")
            return
        }
        let channel = current
        Task {
            await model.saves.load()
            if !(await model.saves.toggle(channel)) { say("That did not save. Try again.") }
        }
    }

    private func say(_ line: String) {
        likeNote = line
        Task {
            try? await Task.sleep(for: .seconds(4))
            if likeNote == line { likeNote = nil }
        }
    }

    /// The medium only: the place is already beside the name, and one thing is said once.
    private var stripTrailing: [String] {
        controller.state.isFailed ? ["Off the air"] : ["\u{25CF} \(liveLabel)"]
    }

    private var liveLabel: String {
        switch current.mediaType.lowercased() {
        case "tv": return "Live television"
        case "radio": return "Live radio"
        case "camera": return "Camera"
        default: return "Live"
        }
    }

    private var stateText: String {
        switch controller.state {
        case .idle: return ""
        case .tuning: return "Connecting\u{2026}"
        case .playing: return "Playing"   // the band already names the medium
        case .paused: return "Paused"
        case .failed(let message): return message
        }
    }

    /// The signal on screen has a picture: television or a camera, playing or paused.
    private var showsPicture: Bool {
        current.mediaType != "radio" && (controller.state == .playing || controller.state == .paused)
    }

    // MARK: - Tuning

    /// Resolves the channel's carrier and plays it on the signal on screen, or, for a channel
    /// change, on the one behind it, silent until the cut. A tuning the viewer has already moved
    /// on from is cancelled and says nothing.
    private func tune(_ target: Channel, behind: Bool = false) {
        tuneTask?.cancel()
        let ticket = tuneIntent.begin()
        let player = behind ? incoming : controller
        player.stop()
        player.holdsSound = behind
        player.state = .tuning
        failedAtGate = false
        failedOffline = false
        if !behind { current = target }
        wake()
        tuneTask = Task {
            do {
                let url = try await model.receiver.resolve(target)
                try Task.checkCancellation()
                guard tuneIntent.admits(ticket) else { return }
                player.attach(
                    url: url,
                    seekTo: nil,
                    title: target.name,
                    subtitle: target.place.isEmpty ? nil : target.place,
                    // Radio only: television and cameras carry a picture (owner, 2026-07-21).
                    listen: dancerMayListen(target),
                    // A live mount the app plays itself, so its samples can be read; HLS stays
                    // on AVPlayer and has no dancer.
                    live: target.activeStream?.format != "hls" && !url.path.lowercased().hasSuffix(".m3u8")
                )
                if !behind { model.captions.attach(target, player: player) }
            } catch {
                if Task.isCancelled || !tuneIntent.admits(ticket) { return }
                PlayerController.log.error("resolve \(target.id, privacy: .public): \(String(describing: error), privacy: .public)")
                if case ReceiverStoreError.http(let code) = error, ReceiverRules.isAccountGate(httpStatus: code) {
                    failedAtGate = true
                }
                // The resolver only ever asks our own host, so a URLError or a server error says
                // nothing about this channel: the network or our side is down, and walking the list
                // would mark every channel dead (Fable round 2, PR 64).
                if let urlError = error as? URLError, urlError.code != .cancelled {
                    failedOffline = true
                } else if case ReceiverStoreError.http(let code) = error, code >= 500 {
                    failedOffline = true
                }
                player.state = .failed(PlayerController.unreachable)
            }
        }
    }

    /// The dancer: radio, not reverent, and not for a viewer who has asked for less motion (who
    /// then gets AVPlayer, as before).
    private func dancerMayListen(_ channel: Channel) -> Bool {
        channel.mediaType == "radio" && !channel.isReverent && !reduceMotion
    }

    /// The neighbour of the channel last asked for, wrapping at either end, reached behind the
    /// pigeon. A press while a flight is on screen ends that flight and takes over from it.
    private func step(by delta: Int) {
        stopMovingOn()
        if let surfChoice {
            guard let target = model.surfHistory.next(for: surfChoice) else {
                say("You have visited the available channels. Go back to Surf to load the rest of the atlas.")
                return
            }
            destination = target
            changeTask?.cancel()
            changeTask = Task { await change(to: target) }
            return
        }
        let from = destination ?? current
        guard let index = GuideTurn.stepIndex(in: list.map(\.id), from: from.id, delta: delta) else { return }
        let target = list[index]
        destination = target
        changeTask?.cancel()
        changeTask = Task { await change(to: target) }
    }

    /// The screen opens on the ground with the channel's name, which fades off the picture as it
    /// arrives.
    private func open() async {
        if let resuming, model.radioAway?.controller === resuming, resuming.state == .playing || resuming.state == .tuning {
            // Taken over before anything else is silenced, so silenceRadio leaves it playing; its
            // live captions, stopped while it was in the window, start again on the screen.
            model.radioAway = nil
            model.silenceRadio()
            model.captions.attach(current, player: resuming)
            wake()
            return
        }
        model.silenceRadio()
        model.clips.cover(caption: current.name, animated: false)
        tune(current)
        await controller.settled()
        guard !Task.isCancelled else { return }
        model.clips.uncover()
    }

    /// The pigeon flies over the picture while the next channel tunes behind it, out of sight and
    /// silent; the channel hard-cuts the moment the new one plays, with the bird flying on over
    /// it, and only the sound fades (owner, 2026-10-06; cut on readiness 2026-10-07).
    /// A channel known to take 8 s or more gets a long flight; one that outlasts its flight gets
    /// another. A press during a change retunes behind the bird already flying.
    private func change(to target: Channel) async {
        // Cancelled before it began (Pause, leaving, a newer press): no fade and no tune (2026-12-11).
        guard !Task.isCancelled else { return }
        let outgoing = controller, next = incoming, pigeon = model.pigeon
        // The tune starts first and the bird is armed while it runs: arming took up to 2 s on the
        // Apple TV HD, and the signal used to wait for it (roast, 2026-10-07).
        async let quiet: Void = outgoing.fadeOut()
        let started = ContinuousClock.now
        tune(target, behind: true)
        if !pigeon.isFlying, !reduceMotion,
           let pick = pigeon.pick(expected: TuneTimes.expected(target.id, fallback: target.mediaType == "radio" ? 1.5 : 2.5)) {
            await pigeon.arm(pick)
            guard !Task.isCancelled else { await quiet; return }
            pigeon.start()
        }
        // The channel's own tune time, from now to its first frame; never the wait for the bird.
        // Read live (State storage), so a press on to another channel stops the timing.
        TuneTimes.recordWhenPlaying(target.id, player: next, since: started) {
            destination?.id == target.id || current.id == target.id
        }
        // `destination` stays set until the cut: the channel on screen changes only then, and a
        // press before it must step on from the channel asked for, not the one still showing.
        while !Task.isCancelled {
            switch next.state {
            case .playing, .failed:
                // Ready: cut now, with the bird flying on over the new picture (owner,
                // 2026-10-07). Waiting for the wing to cover the cut cost ~4 s a press.
                cut(to: target, from: outgoing, into: next, tookSince: started)
                await quiet
                return
            default:
                // Still tuning and the bird has gone: cut now. One press is one flight, never a
                // loop (owner, 2026-10-06: "the pigeons keep playing/looping"); the new channel
                // shows its own tuning state and the remote is free again.
                if !pigeon.isFlying {
                    cut(to: target, from: outgoing, into: next, tookSince: started)
                    await quiet
                    return
                }
            }
            try? await Task.sleep(for: .milliseconds(30))
        }
    }

    /// The hard cut: the new signal's layer shows in the same frame the old one goes, the old
    /// stops, and the new one's sound comes up.
    private func cut(to target: Channel, from outgoing: PlayerController, into next: PlayerController, tookSince started: ContinuousClock.Instant) {
        #if DEBUG
        NSLog("KJCUT %@", "\(target.id) state=\(next.state) after=\(ContinuousClock.now - started) bird=\(model.pigeon.current?.name ?? "-") at=\(String(format: "%.2f", model.pigeon.elapsed))")
        #endif
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) {
            aIsFront.toggle()
            current = target
        }
        if destination?.id == target.id { destination = nil }
        outgoing.stop()
        next.releaseSound()
        model.captions.attach(target, player: next)
        wake()
        UIAccessibility.post(notification: .announcement, argument: target.name)
        // A dead channel cut in after a dead one: the state did not change, so say it here.
        if next.state.isFailed { moveOnFromDeadSignal() }
    }

    // MARK: - Moving on from a dead signal

    /// Long enough to read the strip's line before the pigeon flies.
    private static let deadSignalPause: Duration = .seconds(3)

    /// The signal on screen failed (the resolver refused it, or it stopped after the player's one
    /// retune): name the next live channel on the strip, then tune it, as a press down would.
    /// Each channel is tried once per screen, so a list of dead channels ends, not loops. An
    /// account refusal is never moved past. Any press, the guide or Pause cancels the move.
    private func moveOnFromDeadSignal() {
        // The cut and the state change can both report the same dead channel: one move, one line.
        if moveOnTask != nil, movingOnFrom == current.id { return }
        stopMovingOn()
        // An open guide is the viewer choosing: closing it without a pick starts the move.
        guard isFailed, destination == nil, guideRow == nil, !leaving, !failedAtGate, !failedOffline else { return }
        #if DEBUG
        // `-kjnomoveon YES` leaves a dead signal on screen, so a test that counts presses reads
        // only its own presses, whichever carriers are off air that day.
        if UserDefaults.standard.bool(forKey: "kjnomoveon") { return }
        #endif
        movingOnFrom = current.id
        deadHere.insert(current.id)
        let dead = current
        let stopLine = "No other channel here is reaching us right now."
        if let surfChoice {
            // Planned on a copy of Surf's walk, passing over channels that already failed here:
            // a cancelled move spends nothing, and the planned walk, with any new cycle it
            // started, is taken only when the move happens.
            guard let (target, cycle) = model.surfHistory.plan(for: surfChoice, skipping: deadHere) else {
                return announce(stopLine)
            }
            announce("\(dead.name) is off the air. Moving to \(target.name)\u{2026}")
            moveOnTask = Task {
                // Done, moved or not: a later failure of the same channel may move again.
                defer { if !Task.isCancelled { moveOnTask = nil; movingOnFrom = nil } }
                guard await pausedOnDeadSignal(dead) else { return }
                model.surfHistory.take(cycle, for: surfChoice)
                moveOnNote = nil
                destination = target
                changeTask?.cancel()
                changeTask = Task { await change(to: target) }
            }
            return
        }
        guard let target = ReceiverRules.nextLive(after: dead.id, in: list, dead: deadHere) else {
            announce(list.count < 2 ? nil : stopLine)
            return
        }
        announce("\(dead.name) is off the air. Moving to \(target.name)\u{2026}")
        moveOnTask = Task {
            defer { if !Task.isCancelled { moveOnTask = nil; movingOnFrom = nil } }
            guard await pausedOnDeadSignal(dead) else { return }
            moveOnNote = nil
            destination = target
            changeTask?.cancel()
            changeTask = Task { await change(to: target) }
        }
    }

    /// The pause before a move, true when nothing has changed since: the same dead signal on
    /// screen, no flight under way, no guide open.
    private func pausedOnDeadSignal(_ dead: Channel) async -> Bool {
        try? await Task.sleep(for: Self.deadSignalPause)
        return !Task.isCancelled && !leaving && current.id == dead.id && isFailed && destination == nil && guideRow == nil
    }

    /// The strip's line for the move, said to VoiceOver as well.
    private func announce(_ line: String?) {
        moveOnNote = line
        wake()
        if let line { UIAccessibility.post(notification: .announcement, argument: line) }
    }

    private func stopMovingOn() {
        moveOnTask?.cancel()
        moveOnTask = nil
        movingOnFrom = nil
        moveOnNote = nil
    }

    /// Pause cancels a pending resolver/change immediately; no late attach can resume it.
    /// Captions release their lease. Resuming playback restores the saved CC preference.
    private func pauseReceiver() {
        stopMovingOn()
        tuneIntent.cancel()
        tuneTask?.cancel()
        changeTask?.cancel()
        destination = nil
        incoming.stop()
        if controller.state == .tuning {
            controller.cancelPendingPlayback()
        } else {
            controller.pause()
        }
        model.captions.detach()
        model.clips.clear()
        model.pigeon.clear()
    }

    /// Everything this screen started: the tuning, the wipe, the timer, the signal and the clip.
    private func stopEverything() {
        leaving = true
        stopMovingOn()
        guideRow = nil
        guideLoad?.cancel()
        cancelPrefetches()
        tuneIntent.cancel()
        tuneTask?.cancel()
        changeTask?.cancel()
        hideTask?.cancel()
        model.captions.detach()
        // The radio handed to the small player keeps playing.
        if model.radioAway?.controller !== playerA { playerA.stop() }
        if model.radioAway?.controller !== playerB { playerB.stop() }
        model.clips.clear()
        model.pigeon.clear()
    }

    private var controlsCanHide: Bool {
        controller.state == .playing && guideRow == nil && focus == .surface && OverlayTiming.hidesItself
    }

    /// Every remote interaction starts a fresh five seconds. An open guide, a system focus
    /// change, VoiceOver or Switch Control keeps the controls available. CaptionLayer is separate.
    private func wake() {
        hideTask?.cancel()
        controls.wake(at: ProcessInfo.processInfo.systemUptime, canHide: controlsCanHide)
        guard controlsCanHide else { return }
        hideTask = Task {
            try? await Task.sleep(for: .seconds(ReceiverControlsVisibility.idleSeconds))
            guard !Task.isCancelled else { return }
            if controls.expire(at: ProcessInfo.processInfo.systemUptime, canHide: controlsCanHide) {
                armed = nil
            }
        }
    }
}

/// What holds focus on a player: the picture, or the caption control in its strip.
enum PlayerFocus: Hashable {
    case surface, captions
}

/// A radio channel left playing when its player closed: the small player under every section
/// reads it, and opens the channel full screen again from it.
struct RadioAway: Identifiable {
    let channel: Channel
    let list: [Channel]
    let controller: PlayerController
    let surfChoice: SurfChoice?
    /// What the guide titles its first page by when the station is opened again.
    let listRegion: String?
    let listTitle: String?
    /// Set when the channel is a picture playing in the corner window, not a radio in the bar.
    var pip: PictureInPicture? = nil
    var id: String { channel.id }
}

/// Sonos's small player while you browse, on the remote: a band plate along the foot of the
/// screen with the channel's mark, its name and state, and Play/Pause and Off. Select on the name
/// opens the channel full screen again. Its own focus section, so Down from a page reaches it.
struct RadioBar: View {
    let away: RadioAway
    let open: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.palette) private var palette
    /// The song while the radio plays on under the screens (NowPlaying).
    @State private var song = ""
    @FocusState private var nameFocused: Bool

    var body: some View {
        let state = away.controller.state
        let playing = state == .playing || state == .tuning
        // A picture (TV or camera) lands here when full screen from the corner cannot open over a page.
        let medium = away.channel.mediaType.lowercased()
        let word = medium == "radio" ? "Radio" : medium == "camera" ? "Camera" : "TV"
        HStack(spacing: 20) {
            Image(systemName: medium == "radio" ? "radio" : medium == "camera" ? "video" : "tv")
                .font(.system(size: 34, weight: .semibold))
                .frame(width: 72, height: 72)
                .background(palette.onBand.opacity(0.16))
                .accessibilityHidden(true)
            Button(action: open) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(away.channel.name).kjName(30).lineLimit(1)
                    // Where it is from, and the song while one is named (owner, 2026-11-05).
                    let country = away.channel.country?.trimmingCharacters(in: .whitespaces) ?? ""
                    let tail = state == .playing && !song.isEmpty ? song : Self.word(state)
                    Text(([word, country, tail].filter { !$0.isEmpty }).joined(separator: " \u{00B7} ")).kjSmall().lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(OnBandStyle())
            .accessibilityHint("Opens the channel full screen")
            .accessibilityIdentifier("radioBarName")
            .focused($nameFocused)
            // Play tunes the station afresh, full screen, as the player's own Play does: a live
            // signal paused or stopped is not the live signal any more.
            Button {
                if playing { away.controller.pause() } else { open() }
            } label: {
                Image(systemName: playing ? "pause.fill" : "play.fill").font(.system(size: 30, weight: .bold)).frame(width: 60)
            }
            .buttonStyle(OnBandStyle())
            .accessibilityLabel(playing ? "Pause" : "Play")
            .accessibilityIdentifier("radioBarToggle")
            Button { model.silenceRadio() } label: {
                // Not a kicker: a kicker is the accent, which in Day is the band itself.
                Label("Off", systemImage: "xmark")
                    .font(.system(size: KJType.kicker, weight: .black))
                    .textCase(.uppercase)
            }
            .buttonStyle(OnBandStyle())
            .accessibilityLabel("Turn the radio off")
            .accessibilityIdentifier("radioBarOff")
        }
        .foregroundStyle(palette.onBand)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(palette.band)
        .padding(.horizontal, KJLayout.inset)
        .padding(.bottom, 24)
        .focusSection()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("radioBar")
        .onChange(of: model.radioBarFocusRequests) { nameFocused = true }
        .task(id: away.channel.id) {
            song = ""
            await NowPlaying.watch(away.channel.id, active: { away.controller.state == .playing }) { song = $0 }
        }
    }

    private static func word(_ state: PlayerController.State) -> String {
        switch state {
        case .playing: return "On air"
        case .tuning: return "Tuning\u{2026}"
        case .paused: return "Paused"
        case .failed: return "The signal stopped"
        case .idle: return "Standing by"
        }
    }
}

/// A control on the band: onBand at rest; under focus the colours swap, the onBand plate with the
/// band's colour as its text, at 1.03. No outline.
struct OnBandStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        OnBandFace(label: configuration.label, isPressed: configuration.isPressed)
    }
}

private struct OnBandFace<Face: View>: View {
    let label: Face
    let isPressed: Bool
    @Environment(\.isFocused) private var isFocused
    @Environment(\.palette) private var palette

    var body: some View {
        label
            .padding(.vertical, 12)
            .padding(.horizontal, 20)
            .foregroundStyle(isFocused ? palette.band : palette.onBand)
            .background(isFocused ? palette.onBand : Color.clear)
            .scaleEffect(isFocused && !isPressed ? 1.03 : 1)
            .kjFocusMotion(value: isFocused)
    }
}

/// The upward travel of the touch under way. A class held in state: it changes on every pan report
/// and must not redraw the screen.
private final class UpSwipe {
    /// Rows the touch has earned upwards so far (zero or negative, RemoteGesture.rows).
    var rows = 0
    /// An Up move command arrived for this touch: the travel does nothing more.
    var byCommand = false
    var touching = false
}
