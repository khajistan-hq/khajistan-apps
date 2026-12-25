// Exercises the production ReadingStore; only platform images, auth and HTTP boundaries are replaced.
import Foundation
import CoreGraphics
import Observation

private func wasSignalled(_ semaphore: DispatchSemaphore) -> Bool {
    semaphore.wait(timeout: .now()) == .success
}

final class UIImage: NSObject, @unchecked Sendable {
    var cgImage: CGImage? { nil }
    var size: CGSize { .zero }
    var scale: CGFloat { 1 }
}
enum PnvImages { static func downsample(_ data: Data, maxPixel: Int) -> UIImage? { data.isEmpty ? nil : UIImage() } }
@MainActor final class AuthStore {
    struct Session { let accessToken: String }
    var previewPassword: String?
    var session: Session?
    var accessGeneration = 0
    private var observers: [UUID: @MainActor () -> Void] = [:]
    func observeAccess(_ observer: @escaping @MainActor () -> Void) -> UUID {
        let id = UUID(); observers[id] = observer; return id
    }
    func changeAccount() { accessGeneration += 1; Array(observers.values).forEach { $0() } }
    /// Holds each token request until released, so an account can change while one is asked for.
    var holdTokens = false
    /// The token could not be refreshed (a timeout, a server fault); the session is still held.
    var tokenFails = false
    var waiting: [CheckedContinuation<Void, Never>] = []
    func validAccessToken() async throws -> String? {
        if holdTokens { await withCheckedContinuation { waiting.append($0) } }
        if tokenFails { throw URLError(.timedOut) }
        return session?.accessToken
    }
    func releaseTokens() { waiting.forEach { $0.resume() }; waiting = [] }
}
enum Keychain {
    nonisolated(unsafe) static var items: [String: Data] = [:]
    /// The keychain will not answer: a read finds nothing, and that is not "nothing is stored".
    nonisolated(unsafe) static var failing = false
    static func read(_ account: String) -> Data? { failing ? nil : items[account] }
    static func isMissing(_ account: String) -> Bool { !failing && items[account] == nil }
    static func write(_ data: Data, account: String) throws { items[account] = data }
}
enum Transmission {
    static func basicAuthorization(user: String, password: String) -> String {
        "Basic " + Data("\(user):\(password)".utf8).base64EncodedString()
    }
}
enum SupabaseRoute {
    enum Path: String { case direct, unreachable }
    static let host = "reading-test.invalid"
    static let base = URL(string: "https://reading-test.invalid")!
    static let path = Path.direct
    static let unreachableText = "unreachable"
    static func ready() async -> Path { .direct }
    static func url(_ path: String) -> URL? { URL(string: base.absoluteString + path) }
    static func unrouted(_ url: URL) -> URL { url }
    static func data(for request: URLRequest, session: URLSession) async throws -> (Data, URLResponse) {
        try await session.data(for: request)
    }
}
@MainActor final class URLSession: @unchecked Sendable {
    static var pending: [(URLRequest, CheckedContinuation<(Data, URLResponse), Error>)] = []
    static var requests: [URLRequest] = []
    static var suspend = false
    /// Page pictures are held like the other requests, on their own switch.
    static var holdStorage = false
    static var cancelled = 0
    /// Requests sent so far: "sign" one page, "batch" several, "storage" a picture.
    static func sent(_ kind: String) -> Int {
        requests.filter { request in
            if request.url?.path.hasPrefix("/storage/") == true { return kind == "storage" }
            guard request.url?.path == pageServer else { return false }
            let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any]
            return kind == (body?["paths"] == nil ? "sign" : "batch")
        }.count
    }
    static var status = 200
    /// Page addresses the server answers 404 to, and the life (seconds) of the address it signs.
    static var missing: Set<String> = []
    static var ttl = 600
    /// The content-warning rows, or nil while the database does not answer.
    static var warnings: Data?
    init(configuration: URLSessionConfiguration) {}
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        Self.requests.append(request)
        let storage = request.url?.path.hasPrefix("/storage/") == true
        if let warnings = Self.warnings, request.url?.path == "/rest/v1/digital_archive" {
            return (warnings, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        guard storage || request.url?.path.hasSuffix("rr-modules.json") == true || request.url?.path == Self.pageServer else {
            throw URLError(.unsupportedURL) // A warm catalogue must not be downloaded again.
        }
        if storage ? Self.holdStorage : Self.suspend {
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { Self.pending.append((request, $0)) }
            } onCancel: { Task { @MainActor in Self.cancelled += 1 } }
        }
        return Self.reply(request, status: storage ? 200 : Self.status)
    }
    static let pageServer = "/functions/v1/reading-room-page"
    static func reply(_ request: URLRequest, status: Int = 200) -> (Data, URLResponse) {
        var body = status == 200 ? Harness.modules : Data()
        if request.url?.path.hasPrefix("/storage/") == true { body = Harness.scan }
        if request.url?.path == pageServer {
            // The page server allows the page: a signed address on the project's own host.
            // 401 is the pass gate; any other status but 200 is a fault with nothing to read.
            let asked = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any] ?? [:]
            func allowed(_ path: String) -> [String: Any] {
                ["status": 200, "url": "https://\(SupabaseRoute.host)/storage/v1/object/sign/\(path)", "ttl": ttl]
            }
            if let one = asked["path"] as? String, missing.contains(one) {
                return (Data(), HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!)
            }
            var answer: [String: Any] = status == 200 ? allowed(asked["path"] as? String ?? "") : (status == 401 ? ["gated": true] : [:])
            if let paths = asked["paths"] as? [String] {
                answer = ["results": Dictionary(uniqueKeysWithValues: paths.map { ($0, allowed($0)) })]
            }
            body = try! JSONSerialization.data(withJSONObject: answer)
        }
        return (body, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
    static func timeOutFirst() {
        pending.removeFirst().1.resume(throwing: URLError(.timedOut))
    }
    static func resumeFirst(status: Int = 200) {
        let (request, continuation) = pending.removeFirst()
        continuation.resume(returning: reply(request, status: status))
    }
}

@main struct Harness {
    static let feed = Data(#"[{"collection_slug":"fixture-title","collection_title":"Fixture title","collection_region":"indus","issues":[{"id":"one","label":"One","pages":10}]}]"#.utf8)
    static let scan = Data("private scan bytes that must never be a readable file".utf8)
    static let modules = Data(#"{"modules":[{"key":"arabic","name":"Arabic"}],"shelves":[{"key":"books","name":"Books"}],"assign":{"fixture-title":{"module":"arabic","shelf":"books"}}}"#.utf8)
    @MainActor static func check(_ yes: Bool, _ message: String) {
        guard yes else { print("FAIL \(message)"); exit(1) }
        print("PASS \(message)")
    }
    @MainActor static func seed() {
        RRShelfDisk.keepFeed([(RRShelfDisk.key(RRAPI.catalogueRequest(offset: 0)), feed)])
        RRShelfDisk.write(Data("[]".utf8), RRShelfDisk.key(RRAPI.rightsRequest()))
        RRShelfDisk.write(Data("[]".utf8), RRShelfDisk.key(RRAPI.provenanceRequest(offset: 0)))
    }
    @MainActor static func awaitPending() async {
        for _ in 0..<500 where URLSession.pending.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        check(!URLSession.pending.isEmpty, "module fetch reaches suspended HTTP boundary")
    }
    /// Lets work already resumed run to its end.
    @MainActor static func settle() async {
        for _ in 0..<5 { try? await Task.sleep(for: .milliseconds(10)) }
    }
    @MainActor static func isImage(_ result: RRPageResult) -> Bool {
        if case .image = result { return true }
        return false
    }
    @MainActor static func main() async {
        seed()
        let auth = AuthStore()
        let store = ReadingStore(auth: auth, origin: KJConfig.site)
        #if !KJ_READING_BASELINE
        let initialRevision = store.loadRevision
        #endif
        await store.start()
        #if !KJ_READING_BASELINE
        check(store.loadRevision == initialRevision, "initial start keeps its observed task identity stable")
        #endif
        check(store.tabs.contains { $0.id == "arabic" }, "warm catalogue fetches missing module index")
        check(URLSession.requests.count == 1, "missing modules do not redownload public bulk catalogue")
        await store.start()
        check(URLSession.requests.count == 1, "ready shelf does not refetch on appearance")
        #if !KJ_READING_BASELINE
        check(store.loadRevision == initialRevision, "ready reuse does not change task identity")
        let changed = DispatchSemaphore(value: 0)
        withObservationTracking { _ = store.loadRevision } onChange: { changed.signal() }
        store.previewCredentialDidChange() // Empty Save reaches Clear when the password is already nil.
        check(wasSignalled(changed) && store.loadRevision != initialRevision,
              "nil-to-nil Clear observably changes the mounted shelf task identity")
        let clearedRevision = store.loadRevision
        await store.start()
        check(store.phase == .ready && store.loadRevision == clearedRevision && URLSession.requests.count == 1,
              "revision-triggered reload reuses the cached public shelf without another restart or download")
        // A gated index must never be accepted from disk, even if deletion failed or another process left one.
        let request = URLRequest(url: RRSite.modulesURL(origin: KJConfig.site))
        let gatedKey = RRShelfDisk.key(request) + " @" + KJConfig.site.absoluteString + " gated"
        auth.previewPassword = "test-only-first"
        store.previewCredentialDidChange()
        RRShelfDisk.write(modules, gatedKey)
        URLSession.status = 403
        await store.start()
        check(!store.tabs.contains { $0.id == "arabic" }, "old gated disk index cannot override a refused new credential")
        check(URLSession.requests.count == 2, "credential transition retries only module request")
        URLSession.status = 200
        URLSession.suspend = true
        auth.previewPassword = "test-only-second"
        store.previewCredentialDidChange()
        let old = Task { await store.start() }
        await awaitPending()
        auth.previewPassword = nil
        store.previewCredentialDidChange()
        check(store.tabs.isEmpty && store.phase == .idle, "Clear immediately removes protected module presentation")
        URLSession.resumeFirst()
        await old.value
        check(store.tabs.isEmpty && store.phase == .idle, "late gated response cannot publish after Clear")
        check(RRShelfDisk.read(gatedKey) == nil, "late gated response cannot recreate cleared disk index")
        // Switch again while an older password is in flight; its result must not finish the newer load.
        auth.previewPassword = "test-only-third"
        store.previewCredentialDidChange()
        let first = Task { await store.start() }
        await awaitPending()
        auth.previewPassword = "test-only-fourth"
        store.previewCredentialDidChange()
        let second = Task { await store.start() }
        for _ in 0..<500 where URLSession.pending.count < 2 { try? await Task.sleep(for: .milliseconds(10)) }
        check(URLSession.pending.count == 2, "replacement credential starts its own request")
        URLSession.resumeFirst()
        await first.value
        check(store.phase == .loading && store.tabs.isEmpty, "old completion cannot finish or publish newer load")
        URLSession.resumeFirst()
        await second.value
        check(store.phase == .ready && store.tabs.contains { $0.id == "arabic" }, "current credential alone publishes module tabs")
        check(RRShelfDisk.read(gatedKey) == nil, "accepted gated modules stay in memory only")
        // A gated index that misses at first paint does not hold the shelf. It is asked for once
        // more behind the shelf, which stays ready, and lands without a loader.
        URLSession.suspend = false
        auth.previewPassword = "test-only-fifth"
        store.previewCredentialDidChange()
        URLSession.suspend = true
        let painting = Task { await store.start() }
        await awaitPending()
        URLSession.resumeFirst(status: 503)
        await painting.value
        check(store.phase == .ready && !store.tabs.contains { $0.id == "arabic" },
              "a missed gated index paints the shelf without it")
        let painted = store.tabs.map(\.id)
        await awaitPending()
        check(store.phase == .ready, "the shelf stays ready while the missed index is asked for again")
        URLSession.resumeFirst()
        for _ in 0..<500 where !store.tabs.contains(where: { $0.id == "arabic" }) { try? await Task.sleep(for: .milliseconds(10)) }
        check(store.phase == .ready && store.tabs.contains { $0.id == "arabic" }, "the late index lands on the ready shelf")
        check(Array(store.tabs.map(\.id).prefix(painted.count)) == painted, "the late tabs are added after the painted ones, not in their place")
        let afterLate = URLSession.requests.count
        URLSession.suspend = false
        await store.start()
        check(URLSession.requests.count == afterLate, "an index in hand is not asked for again")
        // A refused password is final: no late fetch, and opening again asks nothing.
        auth.previewPassword = "test-only-wrong"
        store.previewCredentialDidChange()
        URLSession.status = 401
        let beforeRefusal = URLSession.requests.count
        await store.start()
        try? await Task.sleep(for: .milliseconds(200))
        check(store.phase == .ready && URLSession.requests.count == beforeRefusal + 1, "a refused index is not asked for again")
        await store.start()
        check(URLSession.requests.count == beforeRefusal + 1, "opening the room again after a refusal asks nothing")
        // The right password after a refusal: its missed first fetch still gets the late one.
        URLSession.status = 200
        auth.previewPassword = "test-only-right"
        store.previewCredentialDidChange()
        URLSession.suspend = true
        let again = Task { await store.start() }
        await awaitPending()
        URLSession.timeOutFirst() // No answer at all, so nothing rewrites the old refusal.
        await again.value
        await awaitPending()
        URLSession.resumeFirst()
        for _ in 0..<500 where !store.tabs.contains(where: { $0.id == "arabic" }) { try? await Task.sleep(for: .milliseconds(10)) }
        check(store.tabs.contains { $0.id == "arabic" }, "a new password after a refusal gets its late index")
        URLSession.suspend = false
        // Kept pages are sealed on disk, bound to their page, and the plain files of earlier builds go.
        let kept = "/storage/v1/object/sign/kept-p001.jpg"
        RRPageDisk.write(scan, kept, since: RRPageDisk.current)
        let onDisk = try? Data(contentsOf: RRPageDisk.file(kept))
        check(onDisk != nil && onDisk?.range(of: scan) == nil, "a kept page is not readable bytes on disk")
        check(RRPageDisk.read(kept) == scan, "a kept page reads back whole")
        try? FileManager.default.copyItem(at: RRPageDisk.file(kept), to: RRPageDisk.file("/another-page"))
        check(RRPageDisk.read("/another-page") == nil, "a kept page cannot stand in for another page")
        let plain = RRPageDisk.folder.appendingPathComponent(String(repeating: "a", count: 64) + ".jpg")
        try? scan.write(to: plain)
        RRPageDisk.trim()
        check(!FileManager.default.fileExists(atPath: plain.path) && RRPageDisk.read(kept) == scan,
              "trim removes an earlier build's plain page and keeps the sealed ones")
        let before = RRPageDisk.current
        RRPageDisk.purge()
        RRPageDisk.write(scan, kept, since: before)
        check(RRPageDisk.read(kept) == nil, "a download begun before a purge is not written after it")
        // Pages belong to the account they were allowed to. The token is left as it was all the
        // way down, so only the account change itself can be what drops or refuses anything.
        let issue = RRIssue(slug: "fixture-title", id: "one", label: "One", pages: 40, index: 0)
        func onDevice(_ page: Int) -> Data? {
            RRPageDisk.read(URL(string: "https://x.invalid/storage/v1/object/sign/\(store.endpoint(issue, page: page))")!.path)
        }
        auth.session = .init(accessToken: "token-a")
        let firstPage = await store.page(issue, stored: 1)
        check(isImage(firstPage) && store.heldPage(issue, stored: 1) != nil && store.pageDeadline(issue, stored: 1) != nil && onDevice(1) != nil,
              "an allowed page loads, is held until the server's answer runs out, and is kept sealed")
        auth.changeAccount()
        check(store.pageDeadline(issue, stored: 1) == nil, "an account change drops the server's answers")
        check(store.heldPage(issue, stored: 1) == nil, "a page loaded for one account is not held for the next")
        check(onDevice(1) == nil, "an account change removes the pages kept on the device")
        var pictures = URLSession.sent("storage")
        _ = await store.page(issue, stored: 1)
        check(URLSession.sent("storage") == pictures + 1, "an account change drops the pages held in memory")

        let thumb = await store.thumbnail(issue, stored: 5)
        check(thumb != nil, "an allowed thumbnail loads")
        var batches = URLSession.sent("batch")
        pictures = URLSession.sent("storage")
        auth.changeAccount()
        _ = await store.thumbnail(issue, stored: 5)
        check(URLSession.sent("batch") == batches + 1, "an account change drops the thumbnail answers")
        check(URLSession.sent("storage") == pictures + 1, "an account change drops the thumbnails held in memory")

        // The account changes while the page server is being asked.
        URLSession.suspend = true
        let cancelled = URLSession.cancelled
        let late = Task { await store.page(issue, stored: 7) }
        await awaitPending()
        auth.changeAccount()
        await settle()
        check(URLSession.cancelled == cancelled + 1, "an account change cancels a page on its way")
        let next = Task { await store.page(issue, stored: 7) }
        for _ in 0..<50 where URLSession.pending.count < 2 { try? await Task.sleep(for: .milliseconds(10)) }
        check(URLSession.pending.count == 2, "the next account's page is asked for afresh, not joined to the last one's")
        URLSession.resumeFirst()
        let lateResult = await late.value
        check(!isImage(lateResult), "a page asked for by one account is not handed to the next")
        check(store.pageDeadline(issue, stored: 7) == nil, "an answer that lands after an account change is not kept")
        URLSession.resumeFirst()
        let nextResult = await next.value
        check(isImage(nextResult), "the next account's own request is answered")
        URLSession.suspend = false

        // ... while the token is being read: nothing is asked of the server at all.
        auth.holdTokens = true
        let asked = URLSession.requests.count
        let early = Task { await store.page(issue, stored: 8) }
        for _ in 0..<50 where auth.waiting.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        check(!auth.waiting.isEmpty, "the page request reaches the suspended token read")
        auth.changeAccount()
        auth.holdTokens = false
        auth.releaseTokens()
        let earlyResult = await early.value
        await settle()
        check(!isImage(earlyResult) && URLSession.requests.count == asked,
              "a page whose account changed before it was asked for sends no request")

        // ... while the picture is downloading.
        URLSession.holdStorage = true
        let drawing = Task { await store.page(issue, stored: 9) }
        await awaitPending()
        auth.changeAccount()
        URLSession.resumeFirst()
        let drawn = await drawing.value
        check(!isImage(drawn), "a picture that lands after an account change is not handed over")
        let small = Task { await store.thumbnail(issue, stored: 22) }
        await awaitPending()
        auth.changeAccount()
        URLSession.resumeFirst()
        let smallResult = await small.value
        check(smallResult == nil, "a thumbnail that lands after an account change is not handed over")
        URLSession.holdStorage = false

        // ... while a run of pages is being asked about.
        await store.signAhead(issue, stored: [20])
        check(store.pageDeadline(issue, stored: 20) != nil, "pages asked about ahead keep their answers")
        URLSession.suspend = true
        let ahead = Task { await store.signAhead(issue, stored: [21]) }
        await awaitPending()
        auth.changeAccount()
        URLSession.resumeFirst()
        await ahead.value
        check(store.pageDeadline(issue, stored: 21) == nil, "answers asked ahead that land after an account change are not kept")
        let rail = Task { await store.signThumbnails(issue, stored: [23]) }
        await awaitPending()
        auth.changeAccount()
        URLSession.resumeFirst()
        await rail.value
        URLSession.suspend = false
        batches = URLSession.sent("batch")
        _ = await store.thumbnail(issue, stored: 23)
        check(URLSession.sent("batch") == batches + 1, "thumbnail answers that land after an account change are not kept")

        // A page on screen whose answer ran out is asked about again; only a refusal takes it down.
        _ = await store.page(issue, stored: 30)
        let until = store.pageDeadline(issue, stored: 30)
        let signs = URLSession.sent("sign")
        let renewed = await store.renew(issue, stored: 30)
        check(renewed == true && URLSession.sent("sign") == signs + 1 && store.heldPage(issue, stored: 30) != nil
              && until.map { (store.pageDeadline(issue, stored: 30) ?? .distantPast) >= $0 } == true,
              "asking again asks the server whatever the clock says, and an allowed page stays held")
        URLSession.suspend = true
        let offline = Task { await store.renew(issue, stored: 30) }
        await awaitPending()
        URLSession.timeOutFirst()
        let offlineResult = await offline.value
        check(offlineResult == nil && store.heldPage(issue, stored: 30) != nil, "no answer from the network keeps the page")
        let faulty = Task { await store.renew(issue, stored: 30) }
        await awaitPending()
        URLSession.resumeFirst(status: 500)
        let faultyResult = await faulty.value
        check(faultyResult == nil && store.heldPage(issue, stored: 30) != nil, "a fault on the page server keeps the page")
        URLSession.suspend = false
        auth.tokenFails = true
        let unsigned = URLSession.sent("sign")
        let stale = await store.renew(issue, stored: 30)
        auth.tokenFails = false
        check(stale == nil && URLSession.sent("sign") == unsigned && store.heldPage(issue, stored: 30) != nil,
              "a token that could not be refreshed keeps the page and asks nothing as a stranger")
        URLSession.suspend = true
        let other = Task { await store.renew(issue, stored: 31) }
        await awaitPending()
        auth.changeAccount()
        URLSession.resumeFirst()
        let otherResult = await other.value
        check(otherResult == nil && store.pageDeadline(issue, stored: 31) == nil,
              "a renewed answer that lands after an account change is not kept")
        _ = await { URLSession.suspend = false; return await store.page(issue, stored: 30) }()
        URLSession.suspend = true
        let refused = Task { await store.renew(issue, stored: 30) }
        await awaitPending()
        URLSession.resumeFirst(status: 401)
        let refusedResult = await refused.value
        check(refusedResult == false && store.heldPage(issue, stored: 30) == nil, "a refusal takes the page down")
        URLSession.suspend = false

        // The page key is made only when the keychain says there is none.
        let held = Keychain.items
        Keychain.items = [:]
        Keychain.failing = true
        check(RRPageDisk.loadKey() == nil && Keychain.items.isEmpty, "a keychain that will not answer gets no new key and no cache")
        Keychain.failing = false
        let made = RRPageDisk.loadKey()
        check(made != nil && made == RRPageDisk.loadKey(), "an empty keychain gets one key, and it is kept")
        Keychain.items = held

        // A page that answers only under its four-digit name is known by that name from then on: its
        // renewal deadline, its held picture and its answer are found again by the reader.
        auth.session = .init(accessToken: "token-d")
        let wide = RRIssue(slug: "fixture-title", id: "one", label: "One", pages: 40, index: 0)
        URLSession.missing = [store.endpoint(wide, page: 3)]
        let signsBefore = URLSession.sent("sign")
        let widePage = await store.page(wide, stored: 3)
        check(isImage(widePage) && URLSession.sent("sign") == signsBefore + 2,
              "a three-digit page that is not found is asked for under its four-digit name")
        check(store.pageDeadline(wide, stored: 3) != nil,
              "a page found under its four-digit name is rechecked: its deadline is found by the reader")
        check(store.heldPage(wide, stored: 3) != nil, "a page found under its four-digit name is held under that name")
        URLSession.missing = []

        // A grant of ten seconds or less is not reused, and the page on screen is still rechecked.
        URLSession.ttl = 5
        let brief = await store.page(wide, stored: 5)
        let briefDeadline = store.pageDeadline(wide, stored: 5)
        check(isImage(brief) && briefDeadline.map { $0.timeIntervalSinceNow > 0 && $0.timeIntervalSinceNow <= 5 } == true,
              "a five-second grant is rechecked within its life")
        URLSession.ttl = 600

        // A prefetch that retried a page under its four-digit name, then fails its download, must not
        // delete the deadline the reader's own load of that page set meanwhile.
        let spare = RRIssue(slug: "other-title", id: "one", label: "One", pages: 40, index: 0)
        URLSession.missing = [store.endpoint(spare, page: 3)]
        URLSession.holdStorage = true
        let prefetch = Task { await store.page(spare, stored: 3) }
        await awaitPending()
        let foreground = Task { await store.page(spare, stored: 3) }
        for _ in 0..<500 where URLSession.pending.count < 2 { try? await Task.sleep(for: .milliseconds(10)) }
        check(URLSession.pending.count == 2, "the reader's own load of the page is held beside the prefetch")
        URLSession.resumeFirst(status: 500)
        let prefetched = await prefetch.value
        URLSession.resumeFirst()
        let foregrounded = await foreground.value
        check(!isImage(prefetched) && isImage(foregrounded), "the prefetch failed and the reader's load succeeded")
        check(store.pageDeadline(spare, stored: 3) != nil,
              "an older download's failure does not delete the deadline of the load that owns it")
        URLSession.holdStorage = false
        URLSession.missing = []

        // A pass holder whose token could not be refreshed is not told to buy a pass.
        auth.tokenFails = true
        URLSession.status = 401
        let unproved = await store.page(wide, stored: 7)
        if case .outcome(.unavailable) = unproved { check(true, "a refusal given to a stranger is not this viewer's") }
        else { check(false, "a refusal given to a stranger is not this viewer's") }
        URLSession.status = 200
        let openToAll = await store.page(wide, stored: 8)
        check(isImage(openToAll), "a page open to all is still read without the token")
        auth.tokenFails = false
        URLSession.status = 401
        let gated = await store.page(wide, stored: 9)
        if case .outcome(.members) = gated { check(true, "a refusal with the viewer's own token stands") }
        else { check(false, "a refusal with the viewer's own token stands") }

        // A cover asked for while the page server is down is asked for again when next shown.
        let covered = RRTitle(slug: "cover-title", name: "C", native: "", region: "indus", memberSlugs: ["cover-title"],
                              issues: [RRIssue(slug: "cover-title", id: "one", label: "One", pages: 10, index: 0)])
        let card = store.card(for: covered)
        URLSession.status = 500
        store.want(covered)
        for _ in 0..<500 where !card.failed { try? await Task.sleep(for: .milliseconds(10)) }
        check(card.failed && card.image == nil, "a cover the server could not sign fails")
        URLSession.status = 200
        store.want(covered)
        for _ in 0..<500 where card.image == nil { try? await Task.sleep(for: .milliseconds(10)) }
        check(card.image != nil, "the cover is asked for again the next time its card is shown")
        let coverBatches = URLSession.sent("batch")
        store.want(covered)
        try? await Task.sleep(for: .milliseconds(200))
        check(URLSession.sent("batch") == coverBatches, "a cover on its card is not asked for again")

        // A warnings read that failed is not remembered as "no warnings".
        let unread = await store.warnings(for: "warned-title")
        URLSession.warnings = Data(#"[{"resource_endpoint":"warned-title/p1","sensitive_flags":["dead_body"]}]"#.utf8)
        let read = await store.warnings(for: "warned-title")
        check(unread.isEmpty && read == ["warned-title/p1": ["dead_body"]], "a failed warnings read is asked again")
        URLSession.warnings = nil
        let keptWarnings = await store.warnings(for: "warned-title")
        check(keptWarnings == read, "warnings once read are kept")
        #endif
    }
}
