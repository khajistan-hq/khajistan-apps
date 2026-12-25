import AVFoundation
import Foundation
import QuartzCore

// The Apple TV app's own PictureInPicture against an AVKit that opens its window late or not at
// all. Built by tvos/scripts/test-pip-window.sh; only AVKit and the neighbours are stand-ins.

@MainActor final class AVPictureInPictureController: NSObject {
    static func isPictureInPictureSupported() -> Bool { true }
    let playerLayer: AVPlayerLayer
    let isPictureInPicturePossible = true
    var isPictureInPictureActive = false
    weak var delegate: AVPictureInPictureControllerDelegate?
    var starts = 0, stops = 0
    static var last: AVPictureInPictureController?
    init?(playerLayer: AVPlayerLayer) { self.playerLayer = playerLayer; super.init(); Self.last = self }
    func startPictureInPicture() { starts += 1 }
    func stopPictureInPicture() { stops += 1 }
    func open() { isPictureInPictureActive = true; delegate?.pictureInPictureControllerDidStartPictureInPicture(self) }
}
protocol AVPictureInPictureControllerDelegate: AnyObject {
    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController)
}
final class AVAudioSession {
    enum Category { case playback }
    enum Mode { case moviePlayback }
    static func sharedInstance() -> AVAudioSession { AVAudioSession() }
    let category = Category.playback
    func setCategory(_ category: Category, mode: Mode) throws {}
}
final class HouseCaptionCompositor: NSObject, AVVideoCompositing {
    struct Caption { let text: String; let skin: Skin }
    static func show(_ caption: Caption?) {}
    var sourcePixelBufferAttributes: [String: any Sendable]? { nil }
    var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] { [:] }
    func renderContextChanged(_ context: AVVideoCompositionRenderContext) {}
    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {}
}
enum RecordedSubtitles { static func styleRules(_ skin: Skin, style: CaptionStyle) -> [AVTextStyleRule] { [] } }
@MainActor final class PlayerController {
    var followsWindow = false
    func follow(playing: Bool) {}
}

@main @MainActor struct PiPWindowHarness {
    static func main() async {
        var failures = 0
        func report(_ ok: Bool, _ what: String) { print("\(ok ? "PASS" : "FAIL") \(what)"); if !ok { failures += 1 } }
        let screen = CALayer(), player = AVPlayer(), layer = AVPlayerLayer(player: player)
        screen.addSublayer(layer)
        func window() -> (PictureInPicture, AVPictureInPictureController) {
            let pip = PictureInPicture()
            pip.bind(layer)
            return (pip, AVPictureInPictureController.last!)
        }

        let (prompt, first) = window()
        var opened = 0
        prompt.onStart = { opened += 1 }
        let asked = prompt.start(player)
        first.open()
        report(asked && prompt.isActive && opened == 1 && first.stops == 0, "a window that opens in time is up")
        prompt.stop()

        let (late, second) = window()
        var said: String?
        late.onFail = { said = $0 }
        _ = late.start(player)
        let deadline = ContinuousClock.now + PictureInPicture.startWait + .seconds(30)
        while said == nil, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(50)) }
        let stops = second.stops
        second.open()
        report(said != nil && !late.isActive && second.stops == stops + 1, "a window that opens after the app gave up is closed at once")

        second.isPictureInPictureActive = false
        opened = 0
        late.onStart = { opened += 1 }
        _ = late.start(player)
        second.open()
        report(late.isActive && opened == 1, "and the next one asked for opens")
        exit(failures == 0 ? 0 : 1)
    }
}
