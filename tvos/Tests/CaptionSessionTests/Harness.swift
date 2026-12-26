// Compiles the actual service and shared caption core against in-memory platform boundaries.
// No DNS, HTTP, websocket, account, or paid caption worker is contacted.
import Foundation

enum SupabaseRoute { static let base = URL(string: "https://caption-test.invalid")! }

@MainActor final class AuthStore {
    var isSignedIn = true
    var accessGeneration = 0
    var observers: [UUID: @MainActor () -> Void] = [:]
    var stallTokens = false
    var tokenWaiters: [CheckedContinuation<Void, Never>] = []
    func observeAccess(_ observer: @escaping @MainActor () -> Void) -> UUID {
        let id = UUID(); observers[id] = observer; return id
    }
    func removeAccessObserver(_ id: UUID) { observers.removeValue(forKey: id) }
    func changeAccount() { accessGeneration += 1; Array(observers.values).forEach { $0() } }
    func releaseTokens() { let held = tokenWaiters; tokenWaiters = []; held.forEach { $0.resume() } }
    func validAccessToken() async throws -> String {
        if stallTokens { await withCheckedContinuation { tokenWaiters.append($0) } }
        // One token per account, so a test can tell whose token a request carried.
        return "synthetic-token-account-\(accessGeneration)"
    }
}

@MainActor final class PlayerController {
    enum State: Equatable { case idle, tuning, playing, paused, failed(String) }
    var onPlaybackUnavailable: (() -> Void)?
    var onPlaybackResumed: (() -> Void)?
    var state = State.playing {
        didSet {
            switch state {
            case .idle, .paused, .failed: onPlaybackUnavailable?()
            case .playing: onPlaybackResumed?()
            case .tuning: break
            }
        }
    }
    struct CaptionClock {
        let now: Double
        let behindLive: Double
        let programDate: Date?
        let window: ClosedRange<Double>?
    }
    var now = 100.0
    var behind = 24.0
    var window: ClosedRange<Double>? = nil
    var program = true
    var programmeBase = 900.0
    var seeks: [Double] = []
    var pendingSeek: (@MainActor () -> Void)?
    var lateSeekCompletion: (@MainActor () -> Void)?
    var cancelledSeeks = 0
    var captionClock: CaptionClock? {
        CaptionClock(now: now, behindLive: behind, programDate: program ? Date(timeIntervalSince1970: programmeBase + now) : nil, window: window)
    }
    func seekBack(by seconds: Double, completion: @escaping @MainActor () -> Void) {
        seeks.append(seconds)
        lateSeekCompletion = completion
        pendingSeek = { [self] in now -= seconds; behind += seconds; completion() }
    }
    func cancelCaptionSeek() { cancelledSeeks += 1; pendingSeek = nil }
    func completeSeek() { let held = pendingSeek; pendingSeek = nil; held?() }
}

@MainActor final class URLSessionWebSocketTask {
    enum Message { case string(String), data(Data) }
    enum CloseCode { case goingAway }
    private var frames: [Message] = []
    private var waiter: CheckedContinuation<Message, Error>?
    private(set) var cancelled = false
    private(set) var sent: [String] = []
    func resume() {}
    func send(_ message: Message) async throws {
        guard !cancelled else { throw URLError(.cancelled) }
        if case .string(let text) = message { sent.append(text) }
    }
    func receive() async throws -> Message {
        guard !cancelled else { throw URLError(.cancelled) }
        if !frames.isEmpty { return frames.removeFirst() }
        return try await withCheckedThrowingContinuation { waiter = $0 }
    }
    func push(_ text: String) {
        guard !cancelled else { return }
        if let held = waiter { waiter = nil; held.resume(returning: .string(text)) }
        else { frames.append(.string(text)) }
    }
    func cancel(with: CloseCode, reason: Data?) {
        cancelled = true
        let held = waiter; waiter = nil
        held?.resume(throwing: URLError(.cancelled))
    }
}

@MainActor final class Network {
    static var current = Network()
    var sockets: [URLSessionWebSocketTask] = []
    var requests: [String] = []
    var demandActions: [String] = []
    /// The Authorization header each demand carried, beside its action.
    var demandTokens: [(action: String, auth: String)] = []
    var billingMode: String? = "enforced"
    var demandAllowed: Bool? = true
    var leaseSeconds: Double = 120
    /// nil answers "unlimited"; a figure answers that many seconds left.
    var remainingSeconds: Double?
    var wireFailure: (Int, String, String)?
    var wireColumns: [String] = []
    var stallOmitted = false
    var stallRecovery = false
    var recoveryWaiters: [CheckedContinuation<Void, Never>] = []
    var translationWaiters: [CheckedContinuation<Void, Never>] = []
    var translations = 0
    var translationReturnsNil = false
    var recoveryRequests = 0
    var recoveryRows: [[String: Any]] = []
    func releaseRecovery() { let held = recoveryWaiters; recoveryWaiters = []; held.forEach { $0.resume() } }
    func releaseTranslations() { let held = translationWaiters; translationWaiters = []; held.forEach { $0.resume() } }
    func data(_ request: URLRequest) async -> (Data, URLResponse) {
        let url = request.url!
        requests.append(url.path)
        var body: Any = []
        var status = 200
        if url.path.contains("request-captions") {
            let sent = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any] ?? [:]
            if let action = sent["action"] as? String {
                demandActions.append(action)
                demandTokens.append((action, request.value(forHTTPHeaderField: "Authorization") ?? ""))
            }
            body = ["allowed": demandAllowed as Any? ?? NSNull(), "billing_mode": billingMode as Any? ?? NSNull(), "unlimited": remainingSeconds == nil,
                    "remaining_seconds": remainingSeconds as Any? ?? NSNull(),
                    "session_id": sent["session_id"] ?? NSNull(),
                    "lease_expires_at": ISO8601DateFormatter().string(from: Date().addingTimeInterval(leaseSeconds)),
                    "heartbeat_seconds": 60]
        } else if url.path.contains("translate-caption") {
            translations += 1
            if translationReturnsNil {
                body = ["english": NSNull()]
            } else {
                // Deliberately ignores cancellation, like an uncooperative response/auth boundary.
                await withCheckedContinuation { translationWaiters.append($0) }
                body = ["english": "EXPIRED TRANSLATION MUST NEVER APPEAR"]
            }
        } else if url.path.contains("live_caption_wire") {
            recoveryRequests += 1
            let columns = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "select" }?.value ?? ""
            wireColumns.append(columns)
            if stallRecovery || (stallOmitted && !columns.contains("sentence")) { await withCheckedContinuation { recoveryWaiters.append($0) } }
            body = recoveryRows.map { row in
                var projected = row
                if !columns.contains("sentence") { projected.removeValue(forKey: "sentence") }
                return projected
            }
            if let failure = wireFailure, columns.contains("sentence") {
                status = failure.0; body = ["code": failure.1, "message": failure.2]
            }
        } else if url.path.contains("caption-accuracy") {
            body = ["extended_regions": [], "languages": [:], "by_channel": [:]] as [String: Any]
        }
        return (try! JSONSerialization.data(withJSONObject: body), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

@MainActor final class URLSession {
    private let network: Network
    init(configuration: URLSessionConfiguration) { network = Network.current }
    func webSocketTask(with url: URL) -> URLSessionWebSocketTask {
        let socket = URLSessionWebSocketTask(); network.sockets.append(socket); return socket
    }
    func data(for request: URLRequest) async throws -> (Data, URLResponse) { await network.data(request) }
    func data(from url: URL) async throws -> (Data, URLResponse) { await network.data(URLRequest(url: url)) }
}

struct TestFailure: Error, CustomStringConvertible { let description: String }
@MainActor func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw TestFailure(description: message) }
}
@MainActor func eventually(_ message: String, timeout: Double = 2, _ condition: @escaping @MainActor () -> Bool) async throws {
    let until = ContinuousClock.now.advanced(by: .seconds(timeout))
    while !condition() && ContinuousClock.now < until { try await Task.sleep(for: .milliseconds(20)) }
    try check(condition(), message)
}

@MainActor func channel(_ id: String = "caption-test") throws -> Channel {
    let object: [String: Any] = ["id": id, "name": "Fixture", "mediaType": "tv", "primaryLanguage": "Urdu",
                               "languageCode": "ur", "country": "Pakistan", "regionIds": ["indus"],
                               "streams": [["id": "fixture-stream"]], "activeStreamId": "fixture-stream"]
    return try JSONDecoder().decode(Channel.self, from: JSONSerialization.data(withJSONObject: object))
}
func subscribed(_ id: String = "caption-test") -> String {
    "{\"topic\":\"realtime:captions:\(id)\",\"event\":\"phx_reply\",\"payload\":{\"status\":\"ok\"}}"
}
func row(_ id: Int, text: String, at: Double = 100, english: Bool = true, channel: String = "caption-test", event: String = "INSERT", native: String = "خبر", uncertain: Bool = false, programmeStamp: Bool = true, atEpoch: Double? = nil, createdAge: Double? = nil) -> String {
    var record: [String: Any] = ["id": id, "channel_id": channel, "text": native, "english": english ? text : "", "uncertain": uncertain,
                               "lang": "ur", "final": true, "program_epoch": 900 + at,
                               "at_epoch": atEpoch ?? Date().timeIntervalSince1970, "spoken_seconds": 2]
    if !programmeStamp { record.removeValue(forKey: "program_epoch") }
    if let createdAge { record["created_at"] = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-createdAge)) }
    let object: [String: Any] = ["topic": "realtime:captions:\(channel)", "event": "postgres_changes",
                               "payload": ["data": ["type": event, "record": record]]]
    return String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
}

/// UPDATE is a changed copy of the original wire frame, retaining its exact source timestamps.
func update(_ original: String, text: String, native: String? = nil, uncertain: Bool? = nil, at: Double? = nil) -> String {
    var object = try! JSONSerialization.jsonObject(with: Data(original.utf8)) as! [String: Any]
    var payload = object["payload"] as! [String: Any]
    var data = payload["data"] as! [String: Any]
    var record = data["record"] as! [String: Any]
    record["english"] = text
    if let native { record["text"] = native }
    if let uncertain { record["uncertain"] = uncertain }
    if let at { record["program_epoch"] = 900 + at }
    data["record"] = record
    data["type"] = "UPDATE"
    payload["data"] = data
    object["payload"] = payload
    return String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
}

func changeRecord(_ frame: String, _ change: (inout [String: Any]) -> Void) -> String {
    var object = try! JSONSerialization.jsonObject(with: Data(frame.utf8)) as! [String: Any]
    var payload = object["payload"] as! [String: Any], data = payload["data"] as! [String: Any]
    var record = data["record"] as! [String: Any]
    change(&record); data["record"] = record; payload["data"] = data; object["payload"] = payload
    return String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
}
func sentenceFrame(_ rowID: Int = 801, state: String = "final", revision: Int = 1, native: String = "خبر مکمل۔", english: String = "Complete report.", id: String = "11111111-1111-4111-8111-111111111111") -> String {
    changeRecord(row(rowID, text: english, atEpoch: 1000)) { record in
        record["text"] = state == "provisional" ? "" : native
        record["english"] = state == "provisional" ? "" : english
        record["sentence"] = ["version": 1, "id": id, "revision": revision, "state": state,
            "reason": state == "final" ? "punctuation" : state == "provisional" ? "continuing" : "delivery_limit",
            "native_text": native, "word_count": native.split(whereSeparator: { $0.isWhitespace }).count] as [String: Any]
    }
}
func decodeSentence(_ frame: String) -> CaptionWireRow? {
    if case .row(let row) = CaptionRealtime.event(frame, channelId: "caption-test") { return row }
    return nil
}

@MainActor struct Fixture {
    let network: Network
    let player: PlayerController
    let service: LiveCaptionSession
    let suite = "khajistan.caption-session.test." + UUID().uuidString
    let auth: AuthStore
    init(remaining: Double? = nil) throws {
        network = Network(); Network.current = network
        network.remainingSeconds = remaining
        player = PlayerController()
        auth = AuthStore()
        service = LiveCaptionSession(auth: auth, defaults: UserDefaults(suiteName: suite)!)
        service.attach(try channel(), player: player)
    }
    func start() async throws {
        if !service.isOn { service.toggle() }
        try await eventually("service should start socket") { !network.sockets.isEmpty }
        network.sockets.last!.push(subscribed())
    }
    func finish() {
        service.detach()
        UserDefaults.standard.removePersistentDomain(forName: suite)
        network.releaseRecovery()
        network.releaseTranslations()
        auth.releaseTokens()
    }
}

@main struct CaptionSessionHarness {
    @MainActor static func main() async {
        var failed = 0
        var allTests: [(String, @MainActor () async throws -> Void)] = [
            ("Sentence previews and terminal UPDATE never pay for backfill", sentenceUpdates),
            ("Sentence malformed metadata and source mutations are rejected", sentenceMalformed),
            ("Sentence translation deadline cannot revive expired speech", sentenceDeadline),
            ("Sentence billing mode must authorize delivery", sentenceBilling),
            ("Sentence account change clears plates and fences suspended auth", sentenceAccount),
            ("balance is read while captions are off", balanceWhileOff),
            ("Sentence recovery fallback recognizes only missing column", sentenceRecovery),
            ("Sentence ledger bounds and timeline labels", sentenceLedgerRules),
            ("Sentence lease expiry clears plate and late UPDATE", sentenceLease),
            ("Sentence compatibility projection is frozen across Realtime", sentenceProjectionRace),
            ("Sentence malformed recovery row cannot suppress another caption", sentenceRecoveryBatch),
            ("Sentence provisional notice expires and respects later warnings", sentenceNoticeExpiry),
            ("unstamped nonseekable signal uses arrival without configured hold", unstampedArrival),
            ("programme long phrase bounds missing-stamp delay", longProgramme),
            ("programme calibration expires and stale unstamped rows stay excluded", expiredProgramme),
            ("mixed programme stamps preserve established lead without rewinding", mixedProgramme),
            ("missing programme stamp without calibration remains bounded", uncalibratedProgramme),
            ("programme clock avoids blind startup hold", programmeStartup),
            ("missing or invalid programme clock retains startup hold", fallbackStartup),
            ("websocket reconnects while REST stalls", reconnect),
            ("due translated speech bypasses a stalled head within one second", readySpeechLatency),
            ("future translated speech preserves the pending head", futureReadySpeech),
            ("out-of-order older speech cannot retire a newer pending source", olderReadySpeech),
            ("a line is not dropped behind a later one that stays", interveningPending),
            ("several stalled lines all give way to due speech", severalStalled),
            ("a later stamped line frees a translated line with no stamp", unstampedBetween),
            ("translated out-of-order lines free the stalled head", outOfOrderReady),
            ("unstamped due translated speech bypasses a stalled head", unstampedReadySpeech),
            ("translation absolute deadline and late result", translationDeadline),
            ("unstamped future line cannot retire earlier speech", unstampedFutureSpeech),
            ("stale recovery cannot retire pending speech", staleSuccessor),
            ("pending speech without a successor can still be translated", unblockedDeadline),
            ("fixed offset and actual seek movement", fixedOffsetAfterSeek),
            ("fixed offset and refused seek", refusedOffsetSeek),
            ("fixed offset and no repeat for a future row", noRepeatForMargin),
            ("seek completion preserves source anchor", seekPlacement),
            ("stop fences delayed response and seek", stopFences),
            ("retune fences old captions and reconnect", retuneFences),
            ("seek watchdog and late completion", seekWatchdog),
            ("non-seekable programme-clock captions remain available", nonSeekable),
            ("fresh REST fallback adapts hold", freshRecovery),
            ("stale REST fallback cannot rewind", staleRecovery),
            ("REST delivers while socket is offline", offlineRecovery),
            ("English UPDATE unblocks ordered captions once", updateUnblocks),
            ("English UPDATE fallback nil yields to due translated speech", nilFallbackDeadline),
            ("English UPDATE rejects changed or uncertain source", unsafeUpdates),
            ("English UPDATE cannot cross a retune", updateRetune),
            ("short HLS window keeps fresh speech readable", shortWindow),
            ("fresh REST receipt survives translation wait", receiptFreshness)
        ]
        #if CAPTION_TVOS
        allTests.append(("playback interruption releases demand and restores saved preference", playbackInterruption))
        #endif
        let filter = ProcessInfo.processInfo.environment["KJ_CAPTION_TEST_FILTER"]
        let tests = allTests.filter { entry in filter.map { entry.0.contains($0) } ?? true }
        guard !tests.isEmpty else { print("FAIL no tests matched filter"); exit(1) }
        for (name, test) in tests {
            do { try await test(); print("PASS \(name)") }
            catch { failed += 1; print("FAIL \(name): \(error)") }
        }
        print("Caption session: \(tests.count - failed)/\(tests.count) passed; no external network")
        exit(failed == 0 ? 0 : 1)
    }

    @MainActor static func sentenceUpdates() async throws {
        let f = try Fixture(); defer { f.finish() }; try await f.start()
        let preview = sentenceFrame(800, state: "provisional", native: "خبر", english: "")
        f.network.sockets[0].push(preview)
        try await eventually("text-free listening") { f.service.note.contains("Listening") }
        try check(f.service.text == nil && f.network.translations == 0, "preview has no text or paid request")
        let terminal = sentenceFrame(801, revision: 2, english: "")
        f.network.sockets[0].push(terminal)
        try await Task.sleep(for: .milliseconds(150))
        try check(f.network.translations == 0, "terminal waits for its worker UPDATE without paid fallback")
        f.network.sockets[0].push(update(terminal, text: "Complete report."))
        try await eventually("terminal English displayed") { f.service.text?.contains("Complete report") == true }
        try check(f.service.sentenceStatus == "Complete sentence", "status belongs to displayed sentence")
        try check(!f.service.note.contains("Listening"), "successful terminal clears only its own preview notice")
        f.network.sockets[0].push(update(terminal, text: "REPAINT MUST NOT APPEAR"))
        try await Task.sleep(for: .milliseconds(150))
        try check(f.service.text?.contains("REPAINT") != true && f.network.translations == 0, "duplicate update cannot repaint")
    }
    @MainActor static func sentenceMalformed() async throws {
        let good = sentenceFrame(802, english: "")
        let bad = changeRecord(good) { row in
            var m = row["sentence"] as! [String: Any]; m["extra"] = true; row["sentence"] = m
        }
        try check(decodeSentence(bad) == nil, "extra metadata fields fail decoding")
        let huge = sentenceFrame(native: String(repeating: "𐐀", count: 4097))
        try check(decodeSentence(huge) == nil, "codepoint bound fails before legacy admission")
        let f = try Fixture(); defer { f.finish() }; try await f.start()
        f.network.sockets[0].push(bad);f.network.sockets[0].push(good)
        let changed = changeRecord(update(good, text: "WRONG SOURCE")) { $0["script"] = "Latn" }
        f.network.sockets[0].push(changed)
        try await Task.sleep(for: .milliseconds(150))
        try check(f.service.text == nil && f.network.translations == 0, "malformed and changed source have no fallback")
        f.network.sockets[0].push(update(good, text: "Right source."))
        try await eventually("unchanged source completes") { f.service.text?.contains("Right source") == true }
    }
    @MainActor static func sentenceDeadline() async throws {
        let f = try Fixture(); defer { f.finish() }; try await f.start()
        let pending = sentenceFrame(803, english: "")
        f.network.sockets[0].push(pending)
        try await Task.sleep(for: .seconds(CaptionRules.translationWait + 0.3))
        f.network.sockets[0].push(update(pending, text: "EXPIRED SENTENCE"))
        try await Task.sleep(for: .milliseconds(200))
        try check(f.service.text == nil && f.network.translations == 0, "expired terminal cannot repaint or pay")
    }
    @MainActor static func sentenceBilling() async throws {
        for mode: String? in ["atomic_v1", "future_mode", nil] {
            let f = try Fixture(); defer { f.finish() }; f.network.billingMode = mode
            f.service.toggle(); try await Task.sleep(for: .milliseconds(180))
            try check(f.network.sockets.isEmpty && f.network.recoveryRequests == 0 && !f.service.isOn, "unsupported mode fails closed before wire")
        }
        let f = try Fixture(); defer { f.finish() }; f.network.demandAllowed = nil
        f.service.toggle(); try await Task.sleep(for: .milliseconds(180))
        try check(f.network.sockets.isEmpty && f.network.recoveryRequests == 0, "missing positive authorization cannot read wire")
    }
    @MainActor static func balanceWhileOff() async throws {
        // attach() stops any old session before asking the balance, so the read must not need one.
        let f = try Fixture(remaining: 5400); defer { f.finish() }
        try await eventually("off-state label shows the balance") { f.service.label == CaptionRules.label(on: false, balance: 5400) }
        try check(f.network.demandActions.contains("balance") && !f.service.isOn, "a balance read leaves captions off")
        try check(!f.network.demandActions.contains("stop"), "a balance read registers no demand to release")
    }
    @MainActor static func sentenceAccount() async throws {
        let f = try Fixture(); defer { f.finish() }; try await f.start()
        f.network.sockets[0].push(sentenceFrame())
        try await eventually("visible before account change") { f.service.text != nil }
        let stopCount = f.network.demandActions.filter { $0 == "stop" }.count
        f.auth.changeAccount()
        try check(!f.service.isOn && f.service.text == nil && f.service.sentenceStatus == nil, "account change synchronously clears captions")
        try await Task.sleep(for: .milliseconds(150))
        // The old account's demand is released with the token that registered it (owner 2026-12-11),
        // and no request ever carries the new account's token for it.
        let stops = f.network.demandTokens.filter { $0.action == "stop" }
        try check(stops.count == stopCount + 1, "account change releases the old demand once")
        try check(stops.last?.auth.contains("account-0") == true, "the release carries the old account's token")
        try check(!f.network.demandTokens.contains { $0.auth.contains("account-1") }, "old stop never borrows new account token")
        let g = try Fixture(); defer { g.finish() }; g.auth.stallTokens = true; g.service.toggle()
        try await eventually("token wait started") { !g.auth.tokenWaiters.isEmpty }
        g.auth.changeAccount();g.auth.releaseTokens()
        try await Task.sleep(for: .milliseconds(150))
        try check(g.network.sockets.isEmpty && !g.network.demandActions.contains("start"), "suspended authentication cannot start after replacement")
    }
    @MainActor static func sentenceRecovery() async throws {
        for failure in [(400,"42703","column sentence does not exist"),(401,"42703","sentence permission"),(400,"OTHER","sentence unrelated")] {
            let f = try Fixture(); defer { f.finish() }; f.network.wireFailure = failure; try await f.start()
            try await eventually("REST attempted") { f.network.recoveryRequests > 0 }
            try await Task.sleep(for: .milliseconds(120))
            let expected = failure.0 == 400 && failure.1 == "42703" ? 2 : 1
            try check(f.network.wireColumns.count == expected, "fallback occurs only once for explicit missing column")
            if expected == 2 { try check(!f.network.wireColumns[1].contains("sentence"), "fallback removes only additive column") }
        }
    }
    @MainActor static func sentenceLedgerRules() async throws {
        var ledger = CaptionSentenceLedger()
        let first = decodeSentence(sentenceFrame(800,state:"provisional",native:"خبر",english:""))!
        try check(ledger.receive(first,now:0) == .listening,"preview accepted without text")
        let rewritten = decodeSentence(sentenceFrame(801,revision:2,native:"different"))!
        try check(ledger.receive(rewritten,now:1) == .ignore,"prefix rewrite refused")
        let complete = decodeSentence(sentenceFrame(801,revision:2))!
        try check(ledger.receive(complete,now:31) == .ignore,"expired group tombstoned")
        var timeline = CaptionTimeline()
        let done = decodeSentence(sentenceFrame())!.sentence!
        try check(done.status(english:"The speaker was Dr.") == "Translation may be incomplete", "abbreviation is not a safe ending")
        try check(done.status(english:"We are going to.") == "Translation may be incomplete", "punctuated connector remains incomplete")
        let unfinished = decodeSentence(sentenceFrame(804,state:"unfinished",id:"22222222-2222-4222-8222-222222222222"))!.sentence!
        timeline.append("First.",at:100,spoken:2,now:99,sentence:done)
        timeline.append("Second",at:101,spoken:2,now:99,sentence:unfinished)
        try check(timeline.cues.count == 2 && timeline.cues[0].sentenceStatus == "Complete sentence" && timeline.cues[1].sentenceStatus == "Unfinished speech","compaction preserves distinct sentence labels")
        var bounded = CaptionSentenceLedger()
        for i in 0..<64 {
            let id = String(format:"11111111-1111-4111-8111-%012d",i)
            let r = decodeSentence(sentenceFrame(900+i,state:"provisional",native:"خبر",id:id))!
            try check(bounded.receive(r,now:0) == .listening,"capacity accepts first 64")
        }
        try check(bounded.receive(first,now:1) == .ignore,"capacity rejects new group")
        try check(bounded.receive(first,now:31) == .listening,"capacity recovers without replaying tombstones")
    }
    @MainActor static func sentenceLease() async throws {
        let f = try Fixture(); defer { f.finish() }; f.network.leaseSeconds = 3; try await f.start()
        let frame = sentenceFrame(state:"unfinished")
        f.network.sockets[0].push(frame)
        try await eventually("unfinished visible") { f.service.text != nil }
        try check(f.service.sentenceStatus == "Unfinished speech","honest unfinished label")
        try await eventually("lease expires",timeout:4) { !f.service.isOn }
        f.network.sockets[0].push(update(frame,text:"EXPIRED"))
        try check(f.service.text == nil && f.service.sentenceStatus == nil,"lease clears words and label")
    }

    static func record(_ frame: String) -> [String: Any] {
        let object = try! JSONSerialization.jsonObject(with: Data(frame.utf8)) as! [String: Any]
        let payload = object["payload"] as! [String: Any], data = payload["data"] as! [String: Any]
        return data["record"] as! [String: Any]
    }
    @MainActor static func sentenceProjectionRace() async throws {
        let f = try Fixture(); defer { f.finish() }
        f.network.wireFailure = (400,"42703","column sentence does not exist")
        f.network.stallOmitted = true
        f.network.recoveryRows = [record(sentenceFrame(801,revision:2,english:""))]
        try await f.start()
        try await eventually("omitted metadata request pending") { !f.network.recoveryWaiters.isEmpty }
        f.network.sockets[0].push(sentenceFrame(800,state:"provisional",native:"خبر",english:""))
        try await eventually("protocol frame observed while compatibility response suspended") { f.service.note.contains("Listening") }
        f.network.stallOmitted = false; f.network.releaseRecovery()
        try await Task.sleep(for:.milliseconds(180))
        try check(f.network.translations == 0,"response without projected metadata cannot become eligible for paid backfill")
        f.network.sockets[0].push(update(sentenceFrame(801,revision:2,english:""),text:"Complete report."))
        try await eventually("full same-source UPDATE restores metadata within original deadline") { f.service.sentenceStatus == "Complete sentence" }
        try check(f.network.translations == 0,"metadata completion stays unpaid")
        f.service.toggle(); f.network.wireFailure = nil
        let before = f.network.wireColumns.count
        try await f.start()
        try await eventually("new session probes metadata again") { f.network.wireColumns.count > before }
        try check(f.network.wireColumns[before].contains("sentence") && f.network.translations == 0,"new session restores full projection without translation")
    }
    @MainActor static func sentenceRecoveryBatch() async throws {
        let f = try Fixture(); defer { f.finish() }
        var malformed = record(sentenceFrame(810))
        var meta = malformed["sentence"] as! [String: Any];meta["revision"] = 0;malformed["sentence"] = meta
        f.network.recoveryRows = [malformed,record(sentenceFrame(811))]
        try await f.start()
        try await eventually("valid row survives malformed peer") { f.service.text?.contains("Complete report") == true }
        try check(f.network.translations == 0,"malformed peer has no paid fallback")
    }
    @MainActor static func sentenceNoticeExpiry() async throws {
        let f = try Fixture(); defer { f.finish() };try await f.start()
        f.network.sockets[0].push(sentenceFrame(820,state:"provisional",native:"خبر",english:""))
        try await eventually("listening notice") { f.service.note.contains("Listening") }
        try await eventually("stalled preview becomes explicitly unfinished",timeout:10) { f.service.note.contains("unfinished") }
        try check(f.service.text == nil && f.network.translations == 0,"stalled preview remains text free and unbilled")
    }

    #if CAPTION_TVOS
    @MainActor static func playbackInterruption() async throws {
        let f = try Fixture(); defer { f.finish() }
        try await f.start()
        f.player.state = .tuning
        try check(f.service.isOn, "transient buffering retains captions")
        f.player.state = .playing
        f.player.state = .failed("test stream lost")
        try check(!f.service.isOn && f.service.text == nil, "terminal failure releases captions")
        try await eventually("failure releases worker demand") { f.network.demandActions.contains("stop") }
        f.player.state = .playing
        try check(f.service.isOn, "playback recovery restores the saved On choice")
        f.player.state = .paused
        try check(!f.service.isOn && f.service.isEnabled, "pause suspends demand without forgetting On")
        f.service.toggle()
        try check(!f.service.isEnabled, "explicit Off works while runtime is suspended")
        f.player.state = .playing
        try check(!f.service.isOn, "playback recovery respects saved Off")
        try await f.start()
        let replacement = PlayerController()
        f.service.attach(try channel(), player: replacement)
        try await eventually("replacement preserves On") { f.service.isOn }
        f.player.state = .failed("old player")
        f.player.state = .playing
        try check(f.service.isOn, "old player cannot stop or restart replacement captions")
        replacement.state = .idle
        try check(!f.service.isOn, "idle releases demand")
    }
    #endif

    @MainActor static func unstampedArrival() async throws {
        let f = try Fixture(); defer { f.finish() }
        f.player.program = false
        f.player.window = nil
        f.player.behind = 42
        try await f.start()
        f.network.sockets[0].push(row(173, text: "Dunya arrives now.", programmeStamp: false, atEpoch: Date().timeIntervalSince1970 - 13.15))
        try await eventually("no trustworthy clock must not add observed twenty-nine-second configured hold") { f.service.text == "Dunya arrives now." }
        try check(f.player.seeks.isEmpty && f.service.note.contains("approximate"), "arrival fallback is explicit and cannot seek")
        f.player.now += 3
        try await eventually("first plate clears") { f.service.text == nil }
        f.network.sockets[0].push(row(174, text: "Ancient source must not replay.", programmeStamp: false, atEpoch: Date().timeIntervalSince1970 - 181))
        try await Task.sleep(for: .milliseconds(150))
        try check(f.service.text == nil, "arrival fallback retains old-source rejection")
        f.player.program = true
        f.network.sockets[0].push(row(175, text: "Trusted future still waits.", at: f.player.now + 5))
        try await Task.sleep(for: .milliseconds(150))
        try check(f.service.text == nil, "nonseekable does not discard trustworthy future programme timing")
        f.player.now += 5
        try await eventually("trusted future cue paints at its source") { f.service.text == "Trusted future still waits." }
    }

    @MainActor static func longProgramme() async throws {
        let f = try Fixture(); defer { f.finish() }
        try await f.start()
        let longText = String(repeating: "A lengthy trusted sentence retains its words. ", count: 8)
        f.network.sockets[0].push(row(170, text: longText, at: 104))
        try await Task.sleep(for: .milliseconds(150))
        f.network.sockets[0].push(row(171, text: "Uncertain timing must not add a long wait.", programmeStamp: false))
        try await eventually("long queued phrase bounds uncertain placement") { f.service.note.contains("timing is uncertain") }
        try check(f.player.seeks.isEmpty, "bounded approximation cannot rewind a long phrase")
        f.player.now = 140
        f.network.sockets[0].push(row(172, text: "Trusted speech resumes.", at: 140))
        try await eventually("next trusted cue remains available") { f.service.text == "Trusted speech resumes." }
    }

    @MainActor static func expiredProgramme() async throws {
        let f = try Fixture(); defer { f.finish() }
        try await f.start()
        f.network.sockets[0].push(row(165, text: "Old calibrated source.", at: 110))
        try await Task.sleep(for: .milliseconds(150))
        f.player.now = 120 // source plates have elapsed; calibration alone remains.
        try await Task.sleep(for: .seconds(15.1))
        f.network.sockets[0].push(row(166, text: "Expired calibration uses arrival.", programmeStamp: false))
        try await eventually("old programme lead cannot add delay") { f.service.text == "Expired calibration uses arrival." }
        f.player.now = 125
        try await eventually("current cue clears") { f.service.text == nil }
        f.network.sockets[0].push(row(167, text: "Stale realtime must not replay.", programmeStamp: false, createdAge: 40))
        try await Task.sleep(for: .milliseconds(200))
        try check(f.service.text == nil, "known old realtime source cannot become fresh approximate speech")
        var old = recoveryRecord(168, text: "Stale recovery must not replay.", createdAge: 40)
        old.removeValue(forKey: "program_epoch")
        f.network.recoveryRows = [old]
        try await Task.sleep(for: .seconds(2.2))
        try check(f.service.text == nil, "stale unstamped recovery stays excluded")
    }

    @MainActor static func mixedProgramme() async throws {
        let f = try Fixture(); defer { f.finish() }
        // MBC row115960 → unstamped115961: actual programme lag46.84s,
        // configured/window lag12.47s, established source lead11.52s.
        f.player.now = 107.351
        f.player.behind = 12.467
        f.player.window = 72.96...122.4
        f.player.programmeBase = Date().timeIntervalSince1970 - 46.84 - 109.932
        let firstEpoch = f.player.programmeBase + f.player.now + 11.516
        try await f.start()
        f.network.sockets[0].push(row(160, text: "First trusted phrase.", at: firstEpoch - 900))
        try await Task.sleep(for: .milliseconds(150))
        f.player.now = 109.932
        f.network.sockets[0].push(row(161, text: "Approximate middle phrase.", programmeStamp: false, atEpoch: Date().timeIntervalSince1970 - 33.83))
        try await Task.sleep(for: .milliseconds(150))
        try check(f.player.seeks.isEmpty, "missing programme row must not cause observed twenty-five-second rewind")
        try check(f.service.text == nil, "unstamped phrase must not jump ahead of established source lead")
        try check(f.service.note.contains("approximate"), "missing source stamp must disclose approximate timing")
        f.player.now = 118.9
        try await eventually("first trusted phrase keeps source order") { f.service.text == "First trusted phrase." }
        f.player.now = 121.5
        try await eventually("unstamped phrase follows trusted source at preserved lead") { f.service.text == "Approximate middle phrase." }
        let nextEpoch = f.player.programmeBase + 125
        f.network.sockets[0].push(row(162, text: "Next trusted phrase.", at: nextEpoch - 900))
        f.player.now = 125
        try await eventually("next stamped source resumes exact clock") { f.service.text == "Next trusted phrase." }
        try check(f.player.seeks.isEmpty && !f.service.note.contains("caught up"), "mixed source stamps do not rewind or shed trusted speech")
    }

    @MainActor static func uncalibratedProgramme() async throws {
        let f = try Fixture(); defer { f.finish() }
        f.player.behind = 12
        f.player.window = 0...200
        try await f.start()
        f.network.sockets[0].push(row(163, text: "Unstamped first phrase.", programmeStamp: false, atEpoch: Date().timeIntervalSince1970 - 35))
        try await eventually("no calibration uses bounded arrival fallback") { f.service.text == "Unstamped first phrase." }
        try check(f.player.seeks.isEmpty && f.service.note.contains("approximate"), "unknown source stamp never claims exact timing or rewinds")
        f.network.sockets.last!.push(row(169, text: "Calibration before retune.", at: 140))
        try await Task.sleep(for: .milliseconds(150))
        let oldSocketCount = f.network.sockets.count
        f.service.detach()
        f.service.attach(try channel(), player: f.player)
        try await f.start()
        try await eventually("retuned socket connects") { f.network.sockets.count > oldSocketCount }
        f.network.sockets.last!.push(row(164, text: "New session phrase.", programmeStamp: false, atEpoch: Date().timeIntervalSince1970 - 35))
        try await eventually("retune cannot inherit source lead") { f.service.text == "New session phrase." }
    }

    @MainActor static func programmeStartup() async throws {
        let f = try Fixture(); defer { f.finish() }
        f.player.behind = 12
        f.player.window = 0...200
        f.player.programmeBase = Date().timeIntervalSince1970 - 35 - f.player.now
        try await f.start()
        try check(f.player.seeks.isEmpty, "35-second source-clock lag must not add a blind hold because configured lag says twelve")
        let sourceEpoch = f.player.programmeBase + f.player.now
        f.network.sockets[0].push(row(150, text: "Already aligned speech.", at: sourceEpoch - 900))
        try await eventually("aligned first cue displays without extra startup hold") { f.service.text == "Already aligned speech." }
        f.network.sockets[0].push(row(151, text: "Measured late speech.", at: sourceEpoch - 906))
        try await eventually("late programme cue may adapt immediately") { f.player.pendingSeek != nil }
        try check(f.player.seeks == [10], "first measured correction must not be suppressed by a blind startup seek cooldown")
    }

    @MainActor static func fallbackStartup() async throws {
        for malformed in [false, true] {
            let f = try Fixture(); defer { f.finish() }
            f.player.behind = 12
            f.player.window = 0...200
            f.player.program = malformed
            if malformed { f.player.programmeBase = .nan }
            try await f.start()
            try check(f.player.seeks == [12], "absent or non-finite programme date keeps fallback buffering")
        }
    }

    @MainActor static func updateUnblocks() async throws {
        let f = try Fixture(); defer { f.finish() }
        try await f.start()
        let socket = f.network.sockets[0]
        let original = row(80, text: "", english: false)
        socket.push(original)
        try await eventually("missing English starts translation") { f.network.translations == 1 }
        socket.push(row(81, text: "Second sentence.", at: 104))
        try await Task.sleep(for: .milliseconds(150))
        try check(f.service.text == nil, "later ready sentence waits for the first")
        socket.push(update(original, text: "First updated sentence."))
        try await eventually("same-id English UPDATE must unblock its pending source") { f.service.text == "First updated sentence." }
        socket.push(update(original, text: "DUPLICATE MUST NOT REPLAY"))
        f.network.releaseTranslations()
        try await Task.sleep(for: .milliseconds(150))
        f.player.now = 102.5
        try await eventually("rendered update must not replay after its readable interval") { f.service.text == nil }
        f.player.now = 104
        try await eventually("second sentence retains source order and time") { f.service.text == "Second sentence." }
        try check(f.network.translations == 1, "an English update does not start another translation")
    }

    @MainActor static func nilFallbackDeadline() async throws {
        let f = try Fixture(); defer { f.finish() }
        f.network.translationReturnsNil = true
        try await f.start()
        let socket = f.network.sockets[0]
        let original = row(82, text: "", english: false)
        socket.push(original)
        try await eventually("fallback request answered nil") { f.network.translations == 1 }
        socket.push(row(83, text: "After deadline sentence.", at: 104))
        f.player.now = 104
        try await Task.sleep(for: .milliseconds(250))
        try check(f.service.text == nil, "nil fallback allows a short grace period for the wire update")
        try await eventually("nil fallback yields to due translated speech without waiting eight seconds", timeout: 1.2) {
            f.service.text == "After deadline sentence."
        }
        socket.push(update(original, text: "EXPIRED UPDATE MUST NOT REPLAY"))
        try await Task.sleep(for: .milliseconds(150))
        f.player.now = 107
        try await eventually("expired English update cannot replay after newer speech") { f.service.text == nil }
    }

    @MainActor static func unsafeUpdates() async throws {
        let f = try Fixture(); defer { f.finish() }
        try await f.start()
        let socket = f.network.sockets[0]
        let original = row(84, text: "", english: false)
        socket.push(original)
        try await eventually("pending source exists") { f.network.translations == 1 }
        for unsafe in [update(original, text: "UNCERTAIN UPDATE", uncertain: true),
                       update(original, text: "CHANGED SOURCE", native: "دوسری خبر"),
                       update(original, text: "CHANGED TIME", at: 101)] {
            socket.push(unsafe)
            try await Task.sleep(for: .milliseconds(150))
            try check(f.service.text == nil, "uncertain or source-changing update cannot supply pending English")
        }
        socket.push(update(original, text: "Verified source identity."))
        try await eventually("rejected changes must leave the original pending source recoverable") {
            f.service.text == "Verified source identity."
        }
    }

    @MainActor static func updateRetune() async throws {
        let f = try Fixture(); defer { f.finish() }
        try await f.start()
        let old = f.network.sockets[0]
        let original = row(85, text: "", english: false)
        old.push(original)
        try await eventually("old pending translation exists") { f.network.translations == 1 }
        f.service.attach(try channel("update-new-channel"), player: f.player)
        if !f.service.isOn { f.service.toggle() }
        try await eventually("retune opens replacement") { f.network.sockets.count == 2 }
        let current = f.network.sockets[1]
        current.push(subscribed("update-new-channel"))
        // Feed old-topic data through the current transport as well as the canceled transport.
        current.push(update(original, text: "OLD UPDATE"))
        old.push(update(original, text: "OLD UPDATE"))
        f.network.releaseTranslations()
        current.push(row(86, text: "Current channel only.", channel: "update-new-channel"))
        try await eventually("only current source renders") { f.service.text == "Current channel only." }
        f.player.now = 103
        try await eventually("old update has not queued behind current caption") { f.service.text == nil }
    }

    @MainActor static func receiptFreshness() async throws {
        let f = try Fixture(); defer { f.finish() }
        f.player.window = 88...108
        f.player.behind = 8
        f.network.stallRecovery = true
        try await f.start()
        try await eventually("fresh source awaits REST delivery") { !f.network.recoveryWaiters.isEmpty }
        var record = recoveryRecord(89, text: "", createdAge: 0)
        record["program_epoch"] = 992.0
        f.network.recoveryRows = [record]
        f.network.releaseRecovery()
        try await eventually("fresh recovered source waits for English") { f.network.translations == 1 }
        let object: [String: Any] = ["topic": "realtime:captions:caption-test", "event": "postgres_changes",
                                   "payload": ["data": ["type": "INSERT", "record": record]]]
        let original = String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        try await Task.sleep(for: .seconds(6))
        try check(f.service.text == nil, "untranslated source does not paint before the update")
        f.network.sockets[0].push(update(original, text: "English after six seconds."))
        try await eventually("receipt freshness must survive six-second translation wait before eight-second deadline", timeout: 1) {
            f.service.text == "English after six seconds."
        }
        try check(f.service.note.localizedCaseInsensitiveContains("approximate"), "short-window timing remains honestly approximate")
        try check(f.player.seeks.isEmpty, "translation wait cannot force an unsafe short-window seek")
    }

    @MainActor static func shortWindow() async throws {
        let f = try Fixture(); defer { f.finish() }
        f.player.window = 88...108
        f.player.behind = 8
        f.network.stallRecovery = true
        try await f.start()
        f.network.sockets[0].push(row(87, text: "Fresh short-window speech.", at: 92))
        try await eventually("8s-late fresh source must remain readable in a 20s HLS window") {
            f.service.text == "Fresh short-window speech."
        }
        try check(f.player.seeks.isEmpty, "cannot rewind beyond the stream's safe window")
        try check(f.service.note.localizedCaseInsensitiveContains("approximate"), "must disclose approximate timing")
        f.player.now = 103
        try await eventually("fresh line clears after its reading interval") { f.service.text == nil }
        try await eventually("backfill request is suspended") { !f.network.recoveryWaiters.isEmpty }
        var old = recoveryRecord(88, text: "OLD SHORT-WINDOW BACKFILL", createdAge: 20)
        old["program_epoch"] = 992.0
        f.network.recoveryRows = [old]
        f.network.releaseRecovery()
        try await Task.sleep(for: .milliseconds(200))
        try check(f.service.text == nil && f.player.seeks.isEmpty, "stale short-window recovery must still drop")
    }

    @MainActor static func reconnect() async throws {
        let f = try Fixture(); defer { f.finish() }
        f.network.stallRecovery = true
        try await f.start()
        try await eventually("REST recovery should be suspended") { !f.network.recoveryWaiters.isEmpty }
        f.network.sockets[0].push(row(1, text: "First socket speech."))
        try await eventually("live websocket must paint without waiting for REST") { f.service.text == "First socket speech." }
        f.network.sockets[0].cancel(with: .goingAway, reason: nil)
        try await eventually("closed feed must reconnect within two seconds", timeout: 2.5) { f.network.sockets.count == 2 }
        try check(f.network.sockets[0].cancelled, "only replacement socket remains open")
        f.network.sockets[1].push(subscribed())
        f.player.now = 103
        f.network.sockets[1].push(row(2, text: "Replacement socket speech.", at: 103))
        try await eventually("replacement feed should paint immediately") { f.service.text == "Replacement socket speech." }
        f.service.detach()
        let connections = f.network.sockets.count
        try await Task.sleep(for: .milliseconds(1300))
        try check(f.network.sockets.count == connections, "stop must not reconnect")
        try check(f.network.sockets.allSatisfy(\.cancelled), "stop closes every socket")
        try check(f.service.text == nil, "stop clears caption")
    }

    @MainActor static func readySpeechLatency() async throws {
        let f = try Fixture(); defer { f.finish() }
        try await f.start()
        let socket = f.network.sockets[0]
        let original = row(180, text: "", english: false)
        socket.push(original)
        try await eventually("pending source starts translation") { f.network.translations == 1 }
        let receivedAt = ContinuousClock.now
        socket.push(row(181, text: "Ready current speech.", at: 104))
        f.player.now = 104
        try await eventually("due translated speech displays within one second plus scheduling margin", timeout: 1.4) {
            f.service.text == "Ready current speech."
        }
        print("MEASURE due ready caption wait=\(ContinuousClock.now - receivedAt)")
        try check(f.service.note == CaptionRules.skippedTranslationLine, "omitted translation is disclosed")
        socket.push(update(original, text: "OBSOLETE UPDATE MUST NOT REPLAY"))
        f.network.releaseTranslations()
        try await Task.sleep(for: .milliseconds(150))
        try check(f.service.text == "Ready current speech.", "late request and wire update cannot overwrite current speech")
        f.player.now = 107
        try await eventually("no retired text remains queued") { f.service.text == nil }
    }

    @MainActor static func futureReadySpeech() async throws {
        let f = try Fixture(); defer { f.finish() }
        try await f.start()
        let socket = f.network.sockets[0]
        let original = row(182, text: "", english: false)
        socket.push(original)
        try await eventually("pending source starts translation") { f.network.translations == 1 }
        socket.push(row(183, text: "Future speech stays future.", at: 104))
        try await Task.sleep(for: .milliseconds(1250))
        try check(f.service.text == nil, "future ready line must not shorten an earlier translation's opportunity")
        socket.push(update(original, text: "Earlier translation still arrives."))
        try await eventually("earlier line remains eligible after the blocking grace") { f.service.text == "Earlier translation still arrives." }
        f.player.now = 104
        try await eventually("future ready speech waits for its source clock") { f.service.text == "Future speech stays future." }
    }

    @MainActor static func olderReadySpeech() async throws {
        let f = try Fixture(); defer { f.finish() }
        try await f.start()
        let socket = f.network.sockets[0]
        let original = row(184, text: "", at: 104, english: false)
        socket.push(original)
        try await eventually("future source starts translation") { f.network.translations == 1 }
        socket.push(row(185, text: "Older recovery speech.", at: 100))
        try await Task.sleep(for: .milliseconds(1250))
        try check(f.service.text == nil, "an older source arriving later cannot retire the future pending source")
        socket.push(update(original, text: "Newer translated speech survives."))
        f.player.now = 104
        try await eventually("newer source remains eligible") { f.service.text == "Newer translated speech survives." }
    }

    /// 100 and 108 wait for English, then 104 arrives ready: 108 cannot give way to it, so 100 is kept.
    @MainActor static func interveningPending() async throws {
        let f = try Fixture(); defer { f.finish() }
        try await f.start()
        let socket = f.network.sockets[0]
        let first = row(193, text: "", at: 100, english: false)
        socket.push(first)
        socket.push(row(194, text: "", at: 108, english: false))
        try await eventually("both sources start translation") { f.network.translations == 2 }
        socket.push(row(195, text: "Ready between them.", at: 104))
        f.player.now = 104
        try await Task.sleep(for: .milliseconds(1250))
        try check(f.service.text == nil && f.service.note != CaptionRules.skippedTranslationLine, "the first line is not dropped while nothing can be shown")
        socket.push(update(first, text: "First line kept."))
        try await eventually("its late English is still shown") { f.service.text == "First line kept." }
    }

    /// 100 never gets English. The unstamped line after it does, and 104 is ready and due: neither waits eight seconds.
    @MainActor static func unstampedBetween() async throws {
        let f = try Fixture(); defer { f.finish() }
        try await f.start()
        let socket = f.network.sockets[0]
        socket.push(row(210, text: "", at: 100, english: false))
        let middle = row(211, text: "", english: false, programmeStamp: false)
        socket.push(middle)
        try await eventually("both sources start translation") { f.network.translations == 2 }
        socket.push(row(212, text: "Stamped and due.", at: 104))
        f.player.now = 104
        try await Task.sleep(for: .milliseconds(900))
        socket.push(update(middle, text: "No stamp, translated."))
        try await eventually("the unstamped line shows once translated", timeout: 1) { f.service.text == "No stamp, translated." }
        f.player.now = 107
        try await eventually("and the stamped line follows it", timeout: 1) { f.service.text == "Stamped and due." }
    }

    /// 100 never gets English; 108 does, ahead of 104 in the queue. 104 is due and shows at once.
    @MainActor static func outOfOrderReady() async throws {
        let f = try Fixture(); defer { f.finish() }
        try await f.start()
        let socket = f.network.sockets[0]
        socket.push(row(213, text: "", at: 100, english: false))
        let later = row(214, text: "", at: 108, english: false)
        socket.push(later)
        try await eventually("both sources start translation") { f.network.translations == 2 }
        socket.push(row(215, text: "Due now.", at: 104))
        f.player.now = 104
        try await Task.sleep(for: .milliseconds(900))
        socket.push(update(later, text: "Later line."))
        try await eventually("the due line shows without the head's deadline", timeout: 1) { f.service.text == "Due now." }
        f.player.now = 108
        try await eventually("the later line keeps its own time", timeout: 1) { f.service.text == "Later line." }
    }

    @MainActor static func severalStalled() async throws {
        let f = try Fixture(); defer { f.finish() }
        try await f.start()
        let socket = f.network.sockets[0]
        socket.push(row(196, text: "", at: 100, english: false))
        socket.push(row(197, text: "", at: 102, english: false))
        try await eventually("both sources start translation") { f.network.translations == 2 }
        socket.push(row(198, text: "Due after both.", at: 104))
        f.player.now = 104
        try await eventually("due speech passes both within one second plus scheduling margin", timeout: 1.4) { f.service.text == "Due after both." }
    }

    @MainActor static func unstampedReadySpeech() async throws {
        for seekable in [false, true] {
            let f = try Fixture(); defer { f.finish() }
            f.player.program = false
            f.player.window = seekable ? 90...120 : nil
            try await f.start()
            let socket = f.network.sockets[0]
            let wall = Date().timeIntervalSince1970
            socket.push(row(186, text: "", english: false, programmeStamp: false, atEpoch: wall - 25))
            try await eventually("unstamped source starts translation") { f.network.translations == 1 }
            socket.push(row(187, text: "Unstamped current speech.", programmeStamp: false, atEpoch: wall - 24))
            try await eventually("due unstamped speech does not wait eight seconds", timeout: 1.4) {
                f.service.text == "Unstamped current speech."
            }
            try check(f.player.seeks.isEmpty, "latency policy itself must not force a seek")
        }
    }

    @MainActor static func unstampedFutureSpeech() async throws {
        let f = try Fixture(); defer { f.finish() }
        f.player.program = false
        // A narrow seek window keeps the normal adaptive rewind out of this placement test.
        f.player.window = 90...120
        try await f.start()
        let socket = f.network.sockets[0]
        let wall = Date().timeIntervalSince1970
        let first = row(188, text: "", english: false, programmeStamp: false, atEpoch: wall - 24)
        socket.push(first)
        try await eventually("first source translation starts") { f.network.translations == 1 }
        socket.push(row(189, text: "Later line.", programmeStamp: false, atEpoch: wall - 18))
        try await Task.sleep(for: .milliseconds(1100))
        socket.push(update(first, text: "First line."))
        try await eventually("a future line preserves the current translation") { f.service.text == "First line." }
    }

    @MainActor static func staleSuccessor() async throws {
        let f = try Fixture(); defer { f.finish() }
        try await f.start()
        let socket = f.network.sockets[0]
        let first = row(190, text: "", english: false)
        socket.push(first)
        try await eventually("first source translation starts") { f.network.translations == 1 }
        socket.push(row(191, text: "Expired backfill.", at: 20))
        try await Task.sleep(for: .milliseconds(1200))
        socket.push(update(first, text: "Still eligible."))
        try await eventually("old backfill cannot displace this line") { f.service.text == "Still eligible." }
    }

    @MainActor static func unblockedDeadline() async throws {
        let f = try Fixture(); defer { f.finish() }
        try await f.start()
        let socket = f.network.sockets[0]
        let first = row(192, text: "", english: false)
        socket.push(first)
        try await eventually("request starts") { f.network.translations == 1 }
        try await eventually("a lone unresolved request expires", timeout: 8.6) {
            f.service.note == CaptionRules.untranslatedLine
        }
        socket.push(update(first, text: "Too late."))
        try await Task.sleep(for: .milliseconds(200))
        try check(f.service.text == nil, "late wire translation cannot replay")
    }

    @MainActor static func translationDeadline() async throws {
        let f = try Fixture(); defer { f.finish() }
        try await f.start()
        let socket = f.network.sockets[0]
        socket.push(row(10, text: "", english: false))
        try await eventually("translation should be awaiting its response") { f.network.translations == 1 }
        socket.push(row(11, text: "Ready subsequent speech.", at: 104))
        f.player.now = 104
        try await Task.sleep(for: .milliseconds(300))
        try check(f.service.text == nil, "ready speech keeps the brief grace period for the earlier sentence")
        try await eventually("due ready speech must not wait for the full translation deadline", timeout: 1.2) { f.service.text == "Ready subsequent speech." }
        f.network.releaseTranslations()
        try await Task.sleep(for: .milliseconds(200))
        try check(f.service.text == "Ready subsequent speech.", "expired response must not replay or overwrite")
    }

    @MainActor static func fixedOffsetAfterSeek() async throws {
        let f = try Fixture(); defer { f.finish() }
        f.player.program = false
        f.player.behind = 15
        f.player.window = 70...115
        try await f.start()
        try await eventually("a seek is requested") { f.player.pendingSeek != nil }
        try check(f.player.seeks == [9], "target was 24s")
        // Measured AVPlayer behavior: it landed 8s back, but configuredOffset
        // did not change and the reported seekable end is behind the live edge.
        f.player.pendingSeek = nil
        f.player.now = 92
        f.player.lateSeekCompletion?()
        let socket = f.network.sockets[0]
        socket.push(row(200, text: "Speech after a rewind.", programmeStamp: false, atEpoch: Date().timeIntervalSince1970 - 20))
        try await Task.sleep(for: .milliseconds(300))
        try check(f.service.text == nil, "configured offset alone would paint this future line immediately")
        f.player.now = 95.2
        try await eventually("measured seek maps to the same source position") { f.service.text == "Speech after a rewind." }
        f.player.now = 98
        try await eventually("line clears") { f.service.text == nil }
        f.player.window = nil
        socket.push(row(201, text: "Live radio.", programmeStamp: false, atEpoch: Date().timeIntervalSince1970 - 7))
        try await eventually("unseekable playback does not inherit a hold") { f.service.text == "Live radio." }
    }

    @MainActor static func noRepeatForMargin() async throws {
        let f = try Fixture(); defer { f.finish() }
        f.player.program = false
        f.player.behind = 15
        f.player.window = 90...110
        try await f.start()
        let socket = f.network.sockets[0]
        socket.push(row(203, text: "On screen now.", programmeStamp: false, atEpoch: Date().timeIntervalSince1970 - 15))
        try await eventually("a line is on screen") { f.service.text == "On screen now." }
        f.player.window = 70...115
        socket.push(row(204, text: "More soon.", programmeStamp: false, atEpoch: Date().timeIntervalSince1970 - 12))
        try await Task.sleep(for: .milliseconds(250))
        try check(f.player.seeks.isEmpty && f.service.text == "On screen now.", "a margin-only rewind must not replay the first line")
        f.player.now = 103.2
        try await eventually("the next line stays at its source time") { f.service.text == "More soon." }
    }

    @MainActor static func refusedOffsetSeek() async throws {
        let f = try Fixture(); defer { f.finish() }
        f.player.program = false
        f.player.behind = 15
        f.player.window = 70...115
        try await f.start()
        try await eventually("a seek is requested") { f.player.pendingSeek != nil }
        f.player.pendingSeek = nil
        f.player.lateSeekCompletion?()
        f.network.sockets[0].push(row(202, text: "Still live.", programmeStamp: false, atEpoch: Date().timeIntervalSince1970 - 15))
        try await eventually("no invented hold for a seek that did not move") { f.service.text == "Still live." }
    }

    @MainActor static func seekPlacement() async throws {
        let f = try Fixture(); defer { f.finish() }
        f.player.window = 0...200
        try await f.start()
        f.network.sockets[0].push(row(20, text: "Source at ninety four.", at: 94))
        try await eventually("late source should request a ten-second hold") { f.player.pendingSeek != nil }
        try check(f.player.seeks == [10], "seek must reserve source lateness plus margin")
        try check(f.service.text == nil, "cannot paint from the pre-seek clock")
        f.player.completeSeek()
        try check(f.player.now == 90, "fixture seek completed at ninety")
        try await Task.sleep(for: .milliseconds(150))
        try check(f.service.text == nil, "source is still four seconds ahead")
        f.player.now = 94
        try await eventually("source cue paints at ninety four, not old playhead one hundred") { f.service.text == "Source at ninety four." }
    }

    @MainActor static func seekWatchdog() async throws {
        let f = try Fixture(); defer { f.finish() }
        f.player.window = 0...200
        try await f.start()
        f.network.sockets[0].push(row(50, text: "Seek timeout speech.", at: 96))
        try await eventually("seek pending") { f.player.pendingSeek != nil }
        let late = f.player.lateSeekCompletion
        try await eventually("stalled seek must release caption processing after eight seconds", timeout: 8.5) {
            f.player.cancelledSeeks == 1 && f.service.text == "Seek timeout speech."
        }
        f.player.now = 103
        f.network.sockets[0].push(row(51, text: "After timeout speech.", at: 103))
        try await eventually("current speech should flow after seek timeout") { f.service.text == "After timeout speech." }
        late?()
        try await Task.sleep(for: .milliseconds(200))
        try check(f.service.text == "After timeout speech.", "late seek callback cannot restart or alter placement")
        try check(f.player.seeks.count == 1, "watchdog must not enter a repeated rewind loop")
    }

    @MainActor static func nonSeekable() async throws {
        let f = try Fixture(); defer { f.finish() }
        try await f.start()
        f.network.sockets[0].push(row(60, text: "Nonseekable current speech.", at: 80))
        try await eventually("late caption with PDT but no seek window remains readable") { f.service.text == "Nonseekable current speech." }
        try check(f.player.seeks.isEmpty, "cannot rewind a nonseekable carrier")
    }

    @MainActor static func recoveryRecord(_ id: Int, text: String, createdAge: Double?) -> [String: Any] {
        var result: [String: Any] = ["id": id, "channel_id": "caption-test", "text": "خبر", "english": text,
                                     "lang": "ur", "final": true, "at_epoch": Date().timeIntervalSince1970 - 32,
                                     "spoken_seconds": 2]
        if let createdAge {
            result["created_at"] = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-createdAge))
        }
        return result
    }

    @MainActor static func freshRecovery() async throws {
        let f = try Fixture(); defer { f.finish() }
        f.player.program = false
        f.player.window = 0...200
        f.network.stallRecovery = true
        try await f.start()
        try await eventually("REST request is awaiting its response") { !f.network.recoveryWaiters.isEmpty }
        f.network.recoveryRows = [recoveryRecord(70, text: "Fresh REST source speech.", createdAge: 0)]
        f.network.releaseRecovery()
        try await eventually("fresh fallback lag32/hold24 must adapt instead of dropping forever") { f.player.pendingSeek != nil }
        try check(f.player.seeks.count == 1 && f.player.seeks[0] >= 12 && f.player.seeks[0] <= 14,
                  "fresh REST must reserve measured lag plus four-second margin")
        f.player.completeSeek()
        // The fixed source clock maps to approximately92; use the middle of its readable interval.
        f.player.now = 92.5
        try await eventually("fresh recovered speech must display after adaptive seek") { f.service.text == "Fresh REST source speech." }
    }

    @MainActor static func staleRecovery() async throws {
        for age in [Optional(20.0), nil] {
            let f = try Fixture(); defer { f.finish() }
            f.player.program = false
            f.player.window = 0...200
            f.network.stallRecovery = true
            try await f.start()
            try await eventually("backfill request suspended") { !f.network.recoveryWaiters.isEmpty }
            f.network.recoveryRows = [recoveryRecord(71, text: "Obsolete recovered speech.", createdAge: age)]
            f.network.releaseRecovery()
            try await Task.sleep(for: .milliseconds(200))
            try check(f.player.seeks.isEmpty, "stale or undated REST rows cannot rewind playback")
            try check(f.service.text == nil, "obsolete fallback cannot displace current speech")
        }
    }

    @MainActor static func offlineRecovery() async throws {
        let f = try Fixture(); defer { f.finish() }
        f.network.stallRecovery = true
        try await f.start()
        try await eventually("offline fixture has recovery request") { !f.network.recoveryWaiters.isEmpty }
        f.network.sockets[0].cancel(with: .goingAway, reason: nil)
        var record = recoveryRecord(72, text: "REST while offline.", createdAge: 0)
        record["program_epoch"] = 1000.0
        f.network.recoveryRows = [record]
        f.network.releaseRecovery()
        try await eventually("REST must deliver without an active socket", timeout: 0.8) { f.service.text == "REST while offline." }
        try check(f.network.sockets.count == 1 && f.network.sockets[0].cancelled,
                  "caption came from REST before reconnect opened another socket")
    }

    @MainActor static func retuneFences() async throws {
        let f = try Fixture(); defer { f.finish() }
        try await f.start()
        let old = f.network.sockets[0]
        old.push(row(40, text: "", english: false))
        try await eventually("old channel translation started") { f.network.translations == 1 }
        f.service.attach(try channel("new-channel"), player: f.player)
        if !f.service.isOn { f.service.toggle() }
        try await eventually("retune creates one new connection") { f.network.sockets.count == 2 }
        let current = f.network.sockets[1]
        current.push(subscribed("new-channel"))
        current.push(row(41, text: "New channel speech.", channel: "new-channel"))
        f.network.releaseTranslations()
        old.push(row(42, text: "OLD CHANNEL MUST NOT APPEAR"))
        try await eventually("only new station captions display") { f.service.text == "New channel speech." }
        try check(old.cancelled, "retune cancels the old socket")
        try await Task.sleep(for: .milliseconds(1200))
        try check(f.network.sockets.count == 2, "old reconnect loop must not open a third socket")
        try check(f.service.text == "New channel speech.", "old translator cannot overwrite new channel")
    }

    @MainActor static func stopFences() async throws {
        let f = try Fixture(); defer { f.finish() }
        try await f.start()
        f.network.sockets[0].push(row(30, text: "", english: false))
        try await eventually("translation started") { f.network.translations == 1 }
        f.service.detach()
        f.network.releaseTranslations()
        try await Task.sleep(for: .milliseconds(200))
        try check(f.service.text == nil && !f.service.isOn, "late translation cannot restart stopped session")
        let second = try Fixture(); defer { second.finish() }
        second.player.window = 0...200
        try await second.start()
        second.network.sockets[0].push(row(31, text: "Old seek.", at: 94))
        try await eventually("seek started") { second.player.pendingSeek != nil }
        let positionBeforeStop = second.player.now
        second.service.detach()
        try check(second.player.cancelledSeeks == 1, "stop must cancel the actual pending player seek")
        second.player.completeSeek()
        try check(second.player.now == positionBeforeStop, "cancelled seek cannot move playback after stop")
        try await Task.sleep(for: .milliseconds(200))
        try check(second.service.text == nil && !second.service.isOn, "seek callback cannot revive stopped session")
    }
}
