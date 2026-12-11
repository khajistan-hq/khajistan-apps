import Foundation

/// How the apps reach the database: straight to the project's host, or through the site's `/sb/`
/// proxy where that host cannot be reached. Owner, 2026-10-27: on the owner's home network the Apple
/// TV resolved the host correctly but every connection to its two Cloudflare addresses was dropped,
/// while the site answered in 0.2 s; Reading Room and Pics/Vids spun for 45 s and failed.
///
/// The route is decided by asking both at once and kept for the next launch, so a later launch
/// starts on the way that last worked and checks again behind it. An address the server hands back
/// (a signed page, a stored file) is moved onto the route with `routed(_:)`.
enum SupabaseRoute {
    enum Path: String, Sendable {
        case direct, proxy
        /// Neither answered: the screens say so at once rather than wait out their timeouts.
        case unreachable
    }

    static let host = "qojysegeddztsxdmhjfb.supabase.co"
    #if DEBUG
    /// `-kjsbdirect <url>` and `-kjsbproxy <url>` stand in for the two ways in a debug build, so a
    /// blocked host and a working proxy can be tried on any network.
    static let directBase = URL(string: UserDefaults.standard.string(forKey: "kjsbdirect") ?? "") ?? URL(string: "https://\(host)")!
    static let proxyBase = URL(string: UserDefaults.standard.string(forKey: "kjsbproxy") ?? "") ?? KJConfig.site.appendingPathComponent("sb")
    #else
    static let directBase = URL(string: "https://\(host)")!
    static let proxyBase = KJConfig.site.appendingPathComponent("sb")
    #endif
    /// What a screen says when neither way answers.
    static let unreachableText = "Khajistan can't reach its archive from this network right now. Check the connection, then try again."

    private static let key = "kj.supabaseRoute"
    /// How long either way gets to answer before it counts as unreachable.
    static let probeLimit: TimeInterval = 2.5
    private static let lock = NSLock()
    nonisolated(unsafe) private static var chosen = Path(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .direct
    nonisolated(unsafe) private static var settling: Task<Path, Never>?
    nonisolated(unsafe) private static var decidedAt = Date.distantPast
    nonisolated(unsafe) private static var settlingStarted = Date.distantPast
    /// While neither way answers, how often a request may ask again before it fails at once.
    private static let recheckEvery: TimeInterval = 10

    static var path: Path { lock.withLock { chosen } }
    /// Where requests go now. Unreachable keeps the direct address: a request still fails fast.
    static var base: URL { base(for: path) }

    static func base(for path: Path) -> URL { path == .proxy ? proxyBase : directBase }

    static func routed(_ url: URL) -> URL { routed(url, via: path) }

    /// An address on the route from a path and query that start with "/". Joined as text: resolving
    /// "/rest/…" against the proxy's base would start again from the site's root and lose "/sb".
    static func url(_ pathAndQuery: String) -> URL? { url(pathAndQuery, via: path) }

    static func url(_ pathAndQuery: String, via path: Path) -> URL? {
        URL(string: base(for: path).absoluteString + pathAndQuery)
    }

    /// The same project address on the given route: on the proxy, the site's host with `/sb` before
    /// the path; direct, the project's host. The query is untouched; anything else is left alone.
    static func routed(_ url: URL, via path: Path) -> URL {
        let project = unrouted(url)
        guard path == .proxy, project.host == host,
              var parts = URLComponents(url: project, resolvingAgainstBaseURL: false) else { return project }
        parts.scheme = proxyBase.scheme
        parts.host = proxyBase.host
        parts.port = proxyBase.port
        parts.percentEncodedPath = proxyBase.path + parts.percentEncodedPath
        return parts.url ?? url
    }

    /// A project address as the project names it: one on the proxy (or a debug stand-in) goes back
    /// to the project's own host. Anything else is returned as it is.
    static func unrouted(_ url: URL) -> URL {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        let onProxy = url.host == proxyBase.host && url.port == proxyBase.port
            && parts.percentEncodedPath.hasPrefix(proxyBase.path + "/")
        let onStandIn = url.host == directBase.host && url.host != host
        guard onProxy || onStandIn else { return url }
        if onProxy { parts.percentEncodedPath = String(parts.percentEncodedPath.dropFirst(proxyBase.path.count)) }
        parts.scheme = "https"
        parts.host = host
        parts.port = nil
        return parts.url ?? url
    }

    /// The route to start on: the one kept from the last launch, checked again behind it; on a
    /// first launch, the probe's answer (at most `probeLimit`).
    static func ready() async -> Path {
        // Nothing answered last time: ask again now, as the screen opens (at most `probeLimit`).
        if path == .unreachable {
            askAgain()
            return await settle()
        }
        if UserDefaults.standard.string(forKey: key) != nil {
            Task.detached(priority: .utility) { _ = await settle() }
            return path
        }
        return await settle()
    }

    /// What an asking runs. The two probes, except in the test that counts how many askings a
    /// burst of failures starts.
    nonisolated(unsafe) static var decider: @Sendable () async -> Path = { await decide() }

    /// Which asking a decide() runs for. Only the newest may write the route: an older one that
    /// finishes late (a probe held past the share window) would put back the answer it replaced.
    @TaskLocal static var asking = 0
    nonisolated(unsafe) private static var newestAsking = 0

    /// Forgets the asking outright, for a test to start from a known state.
    static func forgetAsking() { lock.withLock { settling = nil; settlingStarted = .distantPast } }

    /// Asks both ways once per launch; a second caller waits for the same answer.
    @discardableResult
    static func settle() async -> Path {
        let task: Task<Path, Never> = lock.withLock {
            if let settling { return settling }
            newestAsking += 1
            let token = newestAsking
            let made = Task.detached(priority: .userInitiated) { await $asking.withValue(token) { await decider() } }
            settling = made
            settlingStarted = Date()
            return made
        }
        return await task.value
    }

    /// Forgets the last answer so the next `settle()` asks both ways again, unless that asking began
    /// within the last `shareWindow` seconds. Thirty cover loads failing in one Wi-Fi blink each
    /// called this and each began its own pair of probes, the last to finish choosing the route;
    /// now they share the one already under way.
    static func askAgain() {
        lock.withLock {
            if asksAgain(now: Date(), started: settlingStarted, decided: decidedAt, chosen: chosen) { settling = nil }
        }
    }

    /// Whether a failure or a screen opening starts a new asking, or shares the last one.
    /// - An asking that began within `shareWindow` is still under way or just answered: share it.
    ///   The window is longer than the longest a probe can run (`probeLimit` + 0.5 s resource
    ///   timeout), so a failure can never start a second asking while the first is in flight.
    /// - Except an asking that has FINISHED with no way open (`decided` at or after `started`):
    ///   the network may be back, and a screen opening or a Try again must ask. While that
    ///   asking is still in flight (`decided` is the earlier answer's time) it is shared.
    static func asksAgain(now: Date, started: Date, decided: Date, chosen: Path) -> Bool {
        if chosen == .unreachable && decided >= started { return true }
        // A clock set backwards makes the age negative: ask, or the last answer would be shared
        // for as long as the clock takes to catch up.
        let age = now.timeIntervalSince(started)
        return age < 0 || age > shareWindow
    }
    static let shareWindow: TimeInterval = probeLimit + 1

    /// A request on the project could not connect: ask both ways again, and say whether there is now
    /// a working route other than the one that failed, so the caller can try once more on it.
    /// `from` is the route the failed request was built on, when the caller knows it: another request may
    /// have moved the route since (2026-12-11).
    static func reconsider(after error: Error, from route: Path? = nil) async -> Bool {
        guard isUnreachable(error) else { return false }
        let before = route ?? path
        askAgain()
        let after = await settle()
        return after != before && after != .unreachable
    }

    /// Sends a request on the route: a project address is moved onto it; one that cannot connect
    /// asks both ways again and is sent once more if another way now answers. With no way open,
    /// a project request fails at once instead of waiting out its timeout. Any request that can
    /// safely be sent twice (GET, HEAD) and lost its connection part-way is sent once more after
    /// `droppedRetryDelay`: a phone moving between Wi-Fi and cellular, or a TV's Wi-Fi blinking,
    /// failed the schedule, the Receiver index and the stream token at once with no second try.
    static func data(for request: URLRequest, session: URLSession, delegate: URLSessionTaskDelegate? = nil) async throws -> (Data, URLResponse) {
        var routedRequest = request
        var usedPath = path
        routedRequest.url = request.url.map { routed($0, via: usedPath) }
        let onProject = request.url.map(isProject) ?? false
        if onProject, path == .unreachable {
            // Ask again now and then, so the apps come back by themselves when the network does.
            let stale = lock.withLock { Date().timeIntervalSince(decidedAt) > recheckEvery }
            if stale {
                askAgain()
                _ = await settle()
            }
            if path == .unreachable { throw URLError(.cannotConnectToHost) }
            usedPath = path
            routedRequest.url = request.url.map { routed($0, via: usedPath) }
        }
        do {
            return try await session.data(for: routedRequest, delegate: delegate)
        } catch {
            if onProject, await reconsider(after: error, from: usedPath) {
                routedRequest.url = request.url.map { routed($0) }
                return try await session.data(for: routedRequest, delegate: delegate)
            }
            guard retriesDropped(error, request: request, onProject: onProject, path: path) else { throw error }
            try await Task.sleep(for: droppedRetryDelay)
            return try await session.data(for: routedRequest, delegate: delegate)
        }
    }

    static let droppedRetryDelay: Duration = .seconds(1)

    /// A connection that was open and went away (-1005), or a TLS handshake cut off (-1200), as
    /// against a host that is not there or a request that ran out of time.
    static func isDropped(_ error: Error) -> Bool {
        guard let code = (error as? URLError)?.code else { return false }
        return code == .networkConnectionLost || code == .secureConnectionFailed
    }

    /// Whether a failed request is sent once more: a dropped connection, on a request that can be
    /// sent twice, and not a project request when no way to the project is open (that one still
    /// fails at once).
    static func retriesDropped(_ error: Error, request: URLRequest, onProject: Bool, path: Path) -> Bool {
        isDropped(error) && isRepeatable(request) && !(onProject && path == .unreachable)
    }

    /// Only a request with no effect of its own is sent twice.
    static func isRepeatable(_ request: URLRequest) -> Bool {
        ["GET", "HEAD"].contains((request.httpMethod ?? "GET").uppercased())
    }

    /// The project's own host, or the proxy's path on the site.
    static func isProject(_ url: URL) -> Bool {
        url.host == host || url.host == directBase.host || (url.host == proxyBase.host && url.path.hasPrefix(proxyBase.path + "/"))
    }

    /// The network failures a player is retuned once for: a request that ran out of time (-1001),
    /// a host not reached (-1004), a connection that went away (-1005), no network (-1009), a TLS
    /// handshake cut off (-1200). Never an answer that came back.
    static let retunableCodes: Set<Int> = [NSURLErrorTimedOut, NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost,
                                           NSURLErrorNotConnectedToInternet, NSURLErrorSecureConnectionFailed]
    /// A refusal in a player's error log: HTTP 401/403, and CoreMedia's names for them (-12937
    /// authentication, -12660 forbidden). An account gate stays shut; it is never retuned.
    static let refusalCodes: Set<Int> = [401, 403, -12937, -12660]
    /// URL loading's own names for a sign-in that was asked for and not given: refusals too.
    static let urlRefusalCodes: Set<Int> = [NSURLErrorUserAuthenticationRequired, NSURLErrorUserCancelledAuthentication]

    /// How old the newest error-log entry may be and still say the failure now was the network.
    static let logRecency: TimeInterval = 60

    /// Whether a player that failed or stalled gets its one retune. `error` is the failure's own
    /// (its underlying errors are read too); `logged` is the item's error log, newest last, and
    /// `lastAge` the newest entry's age in seconds (nil when undated). A stall with nothing
    /// logged is a carrier that stopped sending, which is the network too.
    static func retunesPlayback(error: Error?, logged: [(domain: String, code: Int)], lastAge: TimeInterval? = nil,
                                stalled: Bool) -> Bool {
        if logged.contains(where: { refusalCodes.contains($0.code) }) { return false }
        var chain: [NSError] = []
        var next = error.map { $0 as NSError }
        while let cause = next {
            chain.append(cause)
            next = cause.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        // The whole chain is read for a refusal first: a network error wrapping one (-1005 over
        // CoreMedia's -12660) is still an account gate, never retuned.
        if chain.contains(where: { refusalCodes.contains($0.code) || ($0.domain == NSURLErrorDomain && urlRefusalCodes.contains($0.code)) }) {
            return false
        }
        if chain.contains(where: { $0.domain == NSURLErrorDomain && retunableCodes.contains($0.code) }) { return true }
        if let last = logged.last {
            // A newest entry that is not the network says so, however old. One that is counts
            // only while recent: a blip recovered from long ago earns a later failure nothing.
            guard last.domain == NSURLErrorDomain, retunableCodes.contains(last.code) else { return false }
            if (lastAge ?? 0) <= logRecency { return true }
        }
        return stalled
    }

    /// Errors that mean the address could not be reached, as against an answer that came back.
    static func isUnreachable(_ error: Error) -> Bool {
        guard let code = (error as? URLError)?.code else { return false }
        return [.cannotConnectToHost, .timedOut, .cannotFindHost, .dnsLookupFailed, .networkConnectionLost,
                .secureConnectionFailed].contains(code)
    }

    /// Any answer from the project means it is there; the proxy counts only when it is the proxy that
    /// answered (until the site carries it, `/sb/` is the site's own 404) and it reached the project.
    static func answers(status: Int, routeHeader: String?, viaProxy: Bool) -> Bool {
        guard viaProxy else { return status > 0 }
        return routeHeader == "sb-proxy" && status < 500
    }

    private static func decide() async -> Path {
        #if DEBUG
        // `-kjfixturesonly YES`: the route is not asked of the network. A runner whose network
        // blinked left Pics/Vids on "can't reach its archive", with no adult notice (CI 2026-11-28,
        // run 46121055992), and every recorded chat answer refused with it. Pics/Vids still reads
        // its roster live, with one retry of its own.
        let result: Path = KJFixtureProtocol.only ? .direct : await probeBoth()
        #else
        let result = await probeBoth()
        #endif
        let newest = lock.withLock { () -> Bool in
            guard asking == newestAsking else { return false }
            chosen = result
            decidedAt = Date()
            return true
        }
        guard newest else { return result }
        // Written on the main thread: a change to the defaults is announced on the thread that made
        // it, and the screens that watch them (and @AppStorage) must hear it there.
        if result != .unreachable { await MainActor.run { UserDefaults.standard.set(result.rawValue, forKey: key) } }
        return result
    }

    /// Both ways at once. Direct wins whenever it answers: the proxy is the way round a blocked
    /// host, not a preference.
    private static func probeBoth() async -> Path {
        async let direct = probe(viaProxy: false)
        async let proxy = probe(viaProxy: true)
        if await direct { return .direct }
        return await proxy ? .proxy : .unreachable
    }

    #if DEBUG
    /// The probe's session settings. The network harness (ios/Tests/PnvRetry) stubs them, so it
    /// runs without reaching the project. Debug only: a release build has no seam to swap.
    nonisolated(unsafe) static var probeConfiguration: () -> URLSessionConfiguration = { .ephemeral }
    #else
    private static func probeConfiguration() -> URLSessionConfiguration { .ephemeral }
    #endif

    private static func probe(viaProxy: Bool) async -> Bool {
        var request = URLRequest(url: base(for: viaProxy ? .proxy : .direct).appendingPathComponent("rest/v1/"))
        request.timeoutInterval = probeLimit
        // Only the status matters: no body crosses either way.
        request.httpMethod = "HEAD"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue(KJConfig.anonKey, forHTTPHeaderField: "apikey")
        let config = probeConfiguration()
        config.timeoutIntervalForRequest = probeLimit
        config.timeoutIntervalForResource = probeLimit + 0.5
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        guard let (_, response) = try? await session.data(for: request), let http = response as? HTTPURLResponse else { return false }
        return answers(status: http.statusCode, routeHeader: http.value(forHTTPHeaderField: "x-kj-route"), viaProxy: viaProxy)
    }
}

#if DEBUG
/// `-kjfixtures <dir>`: a debug build asks the network first and, when that fails or answers
/// anything but 200, answers a GET from `<dir>/<path>`. CI, 2026-11-14: one TLS error on
/// receiver-index.json failed a pull request that never touched the Receiver. Live first because a
/// recording goes stale: by 11-15 the nightly probe had taken four Indus news channels the 11-14
/// recording still listed off the dial, and a test that played them found them dead.
/// `-kjfixturesonly YES` skips the network, so a test can prove the recording is what it reads.
final class KJFixtureProtocol: URLProtocol, @unchecked Sendable {
    /// Read on each request, not once: package tests in one process point it at different directories.
    static var directory: URL? { UserDefaults.standard.string(forKey: "kjfixtures").map { URL(fileURLWithPath: $0) } }
    static var only: Bool { UserDefaults.standard.bool(forKey: "kjfixturesonly") }
    /// The network, without this protocol, and short enough that a dead connection still leaves
    /// the caller's own timeout time to read the recording.
    private static let live: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()
    private var liveTask: URLSessionDataTask?

    /// Explicit UI-test media: real AVPlayer decoding without an upstream carrier dependency.
    /// Release builds have neither this switch nor the local-file route.
    static func mediaURL(for medium: String) throws -> URL? {
        guard UserDefaults.standard.bool(forKey: "kjfixturemedia") else { return nil }
        guard let directory else { throw URLError(.fileDoesNotExist) }
        let file = directory.appendingPathComponent("media/" + (medium == "radio" ? "sound.m4a" : "picture.mp4"))
        guard FileManager.default.fileExists(atPath: file.path) else { throw URLError(.fileDoesNotExist) }
        return file
    }

    /// The recorded answer for a URL: its path (off the `/sb/` proxy) under the fixture directory.
    static func file(for request: URLRequest) -> URL? {
        guard let directory, let url = request.url, (request.httpMethod ?? "GET") == "GET" else { return nil }
        let path = SupabaseRoute.unrouted(url).path
        guard path.count > 1, !path.contains("..") else { return nil }
        let file = directory.appendingPathComponent(String(path.dropFirst()))
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    override class func canInit(with request: URLRequest) -> Bool { file(for: request) != nil }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { liveTask?.cancel() }

    // ponytail: the live answer reaches the client from the session's queue, not the loading
    // thread; fine for tests, not for a shipping protocol.
    override func startLoading() {
        if Self.only { return answerFromFile() }
        liveTask = Self.live.dataTask(with: request) { [weak self] data, response, error in
            guard let self else { return }
            if (error as? URLError)?.code == .cancelled { return }
            if let data, let http = response as? HTTPURLResponse, http.statusCode == 200 {
                self.answer(data, headers: ["Content-Type": http.value(forHTTPHeaderField: "Content-Type") ?? "application/json"])
            } else {
                self.answerFromFile()
            }
        }
        liveTask?.resume()
    }

    private func answerFromFile() {
        guard let file = Self.file(for: request), let body = try? Data(contentsOf: file) else {
            client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist))
            return
        }
        answer(body, headers: ["Content-Type": "application/json"])
    }

    private func answer(_ body: Data, headers: [String: String]) {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}
#endif

extension URLSessionConfiguration {
    /// Recorded answers behind the network in a debug build launched with `-kjfixtures`; unchanged otherwise.
    func answeringFromFixtures() -> URLSessionConfiguration {
        #if DEBUG
        if KJFixtureProtocol.directory != nil { protocolClasses = [KJFixtureProtocol.self] + (protocolClasses ?? []) }
        #endif
        return self
    }
}
