import CryptoKit
import Foundation
import Observation
import UIKit

/// What a card on the shelf, or an issue's cover, has so far: its picture and, for a title, the access
/// line the page server gave an anonymous visitor.
@MainActor @Observable
final class RRCardState {
    fileprivate(set) var image: UIImage?
    fileprivate(set) var access: RRAccess?
    /// The cover could not be had. A card says nothing about it; the plate stays.
    fileprivate(set) var failed = false
    @ObservationIgnored fileprivate var requested = false
    /// How many covers drawing this card are on screen. A card on screen keeps its picture.
    @ObservationIgnored fileprivate var onScreen = 0
    /// The cover the picture was kept under, and whether the picture was let go to bound memory:
    /// a card let go reads it back from the device when it is shown again.
    @ObservationIgnored fileprivate var cover: String?
    @ObservationIgnored fileprivate var letGo = false

    func shown(_ visible: Bool) { onScreen += visible ? 1 : -1 }
}

/// What one page of the reader turned out to be.
enum RRPageResult {
    case image(UIImage)
    case outcome(RRPageOutcome)
}

/// The Reading Room's data: the shelf the website draws, grouped as the website groups it, and the
/// page server's answers. Read-only throughout: every request is a GET, or a POST that only asks a
/// question (the catalogue RPC, rr_issue_pages, and the page server's signing of an address).
@MainActor @Observable
final class ReadingStore {
    enum Phase: Equatable {
        case idle, loading, ready
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    private(set) var titles: [RRTitle] = []
    private(set) var tabs: [RRTab] = []
    private(set) var rights: Set<String> = []
    private(set) var provenance: [String: RRProvenanceRow] = [:]

    @ObservationIgnored private var cards: [String: RRCardState] = [:]
    /// Cards holding a picture, oldest first. A cover is about 1.5 MB decoded and the shelf holds
    /// over a thousand titles, so past the budget the oldest picture off screen is let go.
    @ObservationIgnored private var holding: [RRCardState] = []
    private static let coverBudget = 60 * 1024 * 1024
    @ObservationIgnored private var queue: [Job] = []
    @ObservationIgnored private var flushing = false
    /// Slugs a four-digit retry has proved (signedUrl() :130).
    @ObservationIgnored private var pad4: Set<String> = []
    @ObservationIgnored private var warned: [String: [String: [String]]] = [:]
    @ObservationIgnored private let pages = NSCache<NSString, UIImage>()
    /// The server's answer per page and viewer, until it is asked again.
    @ObservationIgnored private var answers: [String: (answer: RRPageAnswer, permission: RRPagePermission)] = [:]
    /// A page on its way, so a turn that lands on a page being prefetched waits for it instead of fetching it twice.
    @ObservationIgnored private var inflight: [String: Task<RRPageResult, Never>] = [:]
    /// The catalogue load, owned here rather than by the screen that asked: a screen rebuilt or
    /// closed while the room loads must not cancel the load every other screen is waiting on.
    @ObservationIgnored private var loading: Task<Void, Never>?

    @ObservationIgnored private var accessGeneration: UUID?

    /// Invalidates only viewer-specific state. Public covers and the shelf remain usable.
    private func synchronizeAccess() -> UUID {
        let current = auth.accessGeneration
        if accessGeneration != current {
            accessGeneration = current
            inflight.values.forEach { $0.cancel() }
            inflight.removeAll()
            answers.removeAll(); thumbAnswers.removeAll()
            pages.removeAllObjects(); thumbs.removeAllObjects()
        }
        return current
    }

    private func isCurrent(_ generation: UUID) -> Bool {
        generation == auth.accessGeneration && !Task.isCancelled
    }

    private unowned let auth: AuthStore
    private let urlSession: URLSession
    private let origin: URL

    private struct Job {
        let key: String
        let cover: String
        let probe: String?
        let state: RRCardState
        /// The title the probe was drawn for, so a later page can be asked for when this one is not on the shelf.
        let title: RRTitle?
    }

    init(auth: AuthStore, origin: URL) {
        self.auth = auth
        self.origin = origin
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        urlSession = URLSession(configuration: config)
        // Decoded pages, by their size in memory: about eight 2,000-pixel pages.
        pages.totalCostLimit = 200 * 1024 * 1024
        thumbs.totalCostLimit = 16 * 1024 * 1024
        Task.detached(priority: .background) { RRPageDisk.trim() }
    }

    /// The preview gate's header when a password is held and the origin is the site.
    private var authorization: String? {
        guard origin == KJConfig.site, let password = auth.previewPassword else { return nil }
        return Transmission.basicAuthorization(user: KJConfig.previewUser, password: password)
    }

    // MARK: - The shelf

    /// Loads the shelf. Safe to call on every appearance: a shelf already open is left alone.
    func start() async {
        switch phase {
        case .ready: return
        case .loading: await loading?.value; return
        case .idle, .failed: break
        }
        phase = .loading
        let task = Task { await load() }
        loading = task
        await task.value
        loading = nil
    }

    /// `-kjclock YES` prints how long each step of opening the room took, from the first call.
    @ObservationIgnored private let clockStart = ContinuousClock.now
    @ObservationIgnored private var firstCoverTimed = false
    private func clock(_ step: String) {
        guard UserDefaults.standard.bool(forKey: "kjclock") else { return }
        // stderr: unbuffered, so each line reaches `devicectl --console` as it happens.
        FileHandle.standardError.write(Data("RRCLOCK \(step) \(ContinuousClock.now - clockStart)\n".utf8))
    }

    private func load() async {
        clock("start")
        // The shelf as this device last read it, at once; a fresh copy is read behind it for the
        // next open when the kept one is old (RRShelfDisk). Access stays the page server's answer.
        if await build(fromDevice: true) {
            clock("ready from the device")
            if RRShelfDisk.isStale {
                Task { await keepAFreshCopy() }
            }
            return
        }
        // Which way the database answers: direct, the site's proxy, or neither (said at once).
        guard await SupabaseRoute.ready() != .unreachable else {
            clock("route unreachable")
            phase = .failed(SupabaseRoute.unreachableText)
            return
        }
        clock("route \(SupabaseRoute.path.rawValue)")
        if !(await build(fromDevice: false)) {
            phase = .failed(SupabaseRoute.path == .unreachable ? SupabaseRoute.unreachableText : "The Reading Room did not answer.")
        }
    }

    /// Builds the shelf from the network, or from the copy kept on the device. False when the
    /// feed (or, kept, any of the shelf's inputs) is not there.
    private func build(fromDevice: Bool) async -> Bool {
        async let feed = loadFeed(fromDevice: fromDevice)
        async let rightsHeld = loadRights(fromDevice: fromDevice)
        async let index = loadModules(fromDevice: fromDevice)
        async let ranks = loadProvenance(fromDevice: fromDevice)
        let fetched = await feed
        clock(fromDevice ? "feed from the device" : "feed")
        // Kept rights are required: a shelf must never show a held title as readable.
        let held = await rightsHeld
        guard let collections = fetched, !collections.isEmpty, let held = held ?? (fromDevice ? nil : []) else { return false }
        // Rights first and awaited, as the site does: the room's figures must not count what the reader cannot open.
        rights = held
        clock("rights")
        // Ranked before the first paint, so a shelf never reorders under the viewer.
        let ranked = await ranks
        clock("provenance")
        let modules = await index
        clock("modules")
        // Built off the main thread: a thousand-odd rows grouped, shelved and ranked would hold
        // the remote's focus still while the room opens.
        let (built, ordered) = await Task.detached(priority: .userInitiated) {
            let built = RRCatalogue.titles(from: collections)
            return (built, RRRank.ranked(RRShelves.tabs(titles: built, index: modules, rights: held), provenance: ranked))
        }.value
        clock("titles built and ranked")
        titles = built
        provenance = ranked
        var shelf = ordered
        #if DEBUG
        // UI tests only (`-kjrrheldfirst YES`): a rights-held title ranks at the far end of a long
        // row, past where a remote walking down the shelf can see it, so the test brings it forward.
        if UserDefaults.standard.bool(forKey: "kjrrheldfirst") {
            shelf = shelf.map { tab in
                RRTab(id: tab.id, name: tab.name, native: tab.native, depth: tab.depth, rows: tab.rows.map { row in
                    RRRow(id: row.id, name: row.name, titles: row.titles.filter { isRights($0) } + row.titles.filter { !isRights($0) })
                })
            }
        }
        #endif
        tabs = shelf
        phase = .ready
        clock("ready")
        return true
    }

    /// Reads the shelf's inputs again and keeps them for the next open. Nothing on screen changes:
    /// a shelf never reorders under the viewer.
    private func keepAFreshCopy() async {
        async let feed = loadFeed(fromDevice: false)
        async let rightsHeld = loadRights(fromDevice: false)
        async let index = loadModules(fromDevice: false)
        async let ranks = loadProvenance(fromDevice: false)
        _ = await (feed, rightsHeld, index, ranks)
        clock("fresh copy kept")
    }

    func retry() async {
        if case .failed = phase { await start() }
    }

    /// The feed, a thousand rows a page and retried: a bare call returned 1,000 of 1,036 rows once and called it success.
    /// Read from the device, the pages kept last time, all or none. From the network, the pages are
    /// kept only once every one has arrived, so a kept feed is never half of two readings.
    private func loadFeed(fromDevice: Bool) async -> [RRCollection]? {
        // Kept pages count only when the last keeping finished (its marker is written last).
        if fromDevice, !RRShelfDisk.feedIsWhole { return nil }
        for attempt in 0..<(fromDevice ? 1 : 3) {
            // No way to the database: another attempt would only wait out the same refusal.
            if !fromDevice, SupabaseRoute.path == .unreachable { return nil }
            if attempt > 0 { try? await Task.sleep(for: .milliseconds(600 * Int(pow(3.0, Double(attempt - 1))))) }
            var all: [RRCollection] = []
            var pages: [(key: String, data: Data)] = []
            var failed = false
            for pageNo in 0..<64 {
                let request = RRAPI.catalogueRequest(offset: pageNo * RRAPI.feedPage)
                let key = RRShelfDisk.key(request)
                guard let (rows, data) = await fetch(request, fromDevice: fromDevice, decode: { data in
                    RRAPI.titles(fromFeed: data).map { ($0, data) }
                }) else {
                    failed = true
                    break
                }
                pages.append((key, data))
                all.append(contentsOf: rows)
                // A short page is the only honest end of the data.
                if rows.count < RRAPI.feedPage { break }
            }
            if !failed {
                if !fromDevice { await Task.detached(priority: .utility) { [pages] in RRShelfDisk.keepFeed(pages) }.value }
                return all
            }
        }
        return nil
    }

    private func loadRights(fromDevice: Bool) async -> Set<String>? {
        await fetch(RRAPI.rightsRequest(), fromDevice: fromDevice, keep: true, decode: { RRAPI.slugs(fromRights: $0) })
    }

    /// data/rr-modules.json. Without the preview password the site answers 401 and the room is one tab of every title.
    private func loadModules(fromDevice: Bool) async -> RRModuleIndex? {
        var request = URLRequest(url: RRSite.modulesURL(origin: origin))
        // Kept per site and per gate state: the index is behind the site password, and a copy read
        // with the password must not stand in once it is gone (nor a test server's for the site's).
        let key = RRShelfDisk.key(request) + " @" + (origin.host ?? "") + (authorization == nil ? " open" : " gated")
        if fromDevice { return await Task.detached(priority: .userInitiated) { RRShelfDisk.read(key).flatMap(RRModuleIndex.parse) }.value }
        if let authorization { request.setValue(authorization, forHTTPHeaderField: "Authorization") }
        request.setValue(KJConfig.userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await urlSession.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return await Task.detached(priority: .userInitiated) {
            guard let index = RRModuleIndex.parse(data) else { return nil }
            RRShelfDisk.write(data, key)
            return index
        }.value
    }

    private func loadProvenance(fromDevice: Bool) async -> [String: RRProvenanceRow] {
        var all: [String: RRProvenanceRow] = [:]
        for pageNo in 0..<16 {
            guard let rows = await fetch(RRAPI.provenanceRequest(offset: pageNo * RRAPI.feedPage), fromDevice: fromDevice, keep: true,
                                         decode: { RRProvenance.rows(from: $0) }) else { break }
            for row in rows { all[row.collection_slug] = row }
            if rows.count < RRAPI.feedPage { break }
        }
        return all
    }

    /// `fromDevice` reads the copy kept for this request (nil when there is none); `keep` keeps a
    /// network answer that decoded, for the shelf's next open. Reading, decoding and keeping run off
    /// the main thread: the catalogue alone is about 3 MB of JSON.
    private func fetch<T: Sendable>(_ request: URLRequest, fromDevice: Bool = false, keep: Bool = false,
                                    decode: @escaping @Sendable (Data) -> T?) async -> T? {
        let key = RRShelfDisk.key(request)
        if fromDevice { return await Task.detached(priority: .userInitiated) { RRShelfDisk.read(key).flatMap(decode) }.value }
        let asked = ContinuousClock.now
        let name = request.url?.path.split(separator: "/").last.map(String.init) ?? "?"
        let data: Data, response: URLResponse
        do {
            (data, response) = try await SupabaseRoute.data(for: request, session: urlSession)
        } catch {
            clock("fetch \(name) failed after \(ContinuousClock.now - asked): \(error.localizedDescription)")
            return nil
        }
        guard let code = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(code) else {
            clock("fetch \(name) status \((response as? HTTPURLResponse)?.statusCode ?? 0) after \(ContinuousClock.now - asked)")
            return nil
        }
        clock("fetch \(name) \(data.count) bytes in \(ContinuousClock.now - asked)")
        let decoded = await Task.detached(priority: .userInitiated) { () -> T? in
            let decoded = decode(data)
            if keep, decoded != nil { RRShelfDisk.write(data, key) }
            return decoded
        }.value
        clock("decoded \(name) \(decoded == nil ? "FAILED" : "ok")")
        return decoded
    }

    // MARK: - A title's custodian

    /// The distinct custodian lines of every member collection, in member order (:6632-6645).
    func provenanceLines(for title: RRTitle) -> [String] {
        var seen = Set<String>()
        return title.memberSlugs.compactMap { provenance[$0]?.provenance_source }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    func isKhajistanScanned(_ title: RRTitle) -> Bool {
        title.memberSlugs.contains { slug in provenance[slug].map(RRProvenance.isKhajistanScan) ?? false }
    }

    func isRights(_ title: RRTitle) -> Bool { rights.contains(title.slug) }

    // MARK: - Covers and access lines

    /// The state a title's card reads. The card asks for its cover with `want`.
    func card(for title: RRTitle) -> RRCardState { state("t|" + title.slug) }

    func issueCard(_ title: RRTitle, _ issue: RRIssue) -> RRCardState { state("i|" + title.slug + "|" + issue.key) }

    private func state(_ key: String) -> RRCardState {
        if let held = cards[key] { return held }
        let made = RRCardState()
        cards[key] = made
        return made
    }

    /// A title's cover and its access line, asked for once.
    func want(_ title: RRTitle) {
        let state = card(for: title)
        if state.requested { return readBack(state) }
        guard let cover = RRPath.coverEndpoint(title, extra: pad4) else { return }
        state.requested = true
        showKeptCover(cover, on: state)
        queue.append(Job(key: title.slug, cover: cover, probe: RRPath.probeEndpoint(title, extra: pad4), state: state, title: title))
        scheduleFlush()
    }

    /// An issue's cover in the title view.
    func want(_ title: RRTitle, issue: RRIssue) {
        let state = issueCard(title, issue)
        if state.requested { return readBack(state) }
        state.requested = true
        showKeptCover(RRPath.issueCoverEndpoint(title, issue, extra: pad4), on: state)
        queue.append(Job(key: issue.key, cover: RRPath.issueCoverEndpoint(title, issue, extra: pad4), probe: nil, state: state, title: nil))
        scheduleFlush()
    }

    /// Wanted covers go out together: one call answers up to 32 titles (a cover and a probe each).
    private func scheduleFlush() {
        guard !flushing else { return }
        flushing = true
        Task {
            try? await Task.sleep(for: .milliseconds(80))
            flushing = false
            while !queue.isEmpty {
                let batch = Array(queue.prefix(RRAPI.batchLimit / 2))
                queue.removeFirst(batch.count)
                await run(batch)
            }
        }
    }

    private func run(_ batch: [Job]) async {
        // Public answers: a cover is free to everyone, and the access line is what an anonymous visitor is told.
        var paths: [String] = []
        for job in batch {
            paths.append(job.cover)
            if let probe = job.probe { paths.append(probe) }
        }
        guard let answers = await signBatch(paths, token: nil) else {
            for job in batch { job.state.failed = true }
            return
        }
        // A three-digit page that is not found may be a four-digit object: one retry, then the slug is remembered.
        var twins: [String] = []
        for job in batch where answers[job.cover]?.status == 404 {
            if let twin = RRPath.fourDigitTwin(of: job.cover) { twins.append(twin.path) }
        }
        var twinAnswers: [String: RRPageAnswer] = [:]
        if !twins.isEmpty { twinAnswers = await signBatch(twins, token: nil) ?? [:] }
        var unresolved: [(state: RRCardState, title: RRTitle)] = []
        for job in batch {
            var cover = answers[job.cover]
            if let twin = RRPath.fourDigitTwin(of: job.cover), let answer = twinAnswers[twin.path], answer.status == 200 {
                pad4.insert(twin.slug)
                cover = answer
            }
            // A job with no probe (an issue's cover, or a cover read back after the memory budget
            // let it go) leaves the card's access line as it was.
            if let probe = job.probe { job.state.access = RRAccess.classify(answers[probe]) }
            if job.state.access == nil, job.probe != nil, let title = job.title, answers[job.probe!]?.status == 404 {
                unresolved.append((job.state, title))
            }
            guard let cover, case .page(let url) = RRPageOutcome.decide(cover) else {
                job.state.failed = true
                continue
            }
            let state = job.state
            let kept = Self.coverKey(job.cover)
            // A kept cover already on the card is not downloaded again.
            if state.image != nil { continue }
            let session = urlSession
            Task {
                let image = await Task.detached(priority: .utility) { () -> UIImage? in
                    guard let (data, response) = try? await SupabaseRoute.data(for: URLRequest(url: url), session: session),
                          (response as? HTTPURLResponse)?.statusCode == 200,
                          let image = PnvImages.downsample(data, maxPixel: 720) else { return nil }
                    RRPageDisk.write(data, kept)
                    return image
                }.value
                if let image { show(image, on: state, cover: job.cover) } else if state.image == nil { state.failed = true }
                if !firstCoverTimed, state.image != nil { firstCoverTimed = true; clock("first cover") }
            }
        }
        if !unresolved.isEmpty { await probeLater(unresolved) }
    }

    /// A probe page the shelf does not hold (404 comes before any gate) says nothing about access: the next
    /// pages are asked for, a few rounds, each only for the titles still unanswered.
    private func probeLater(_ pending: [(state: RRCardState, title: RRTitle)]) async {
        var pending = pending
        for skipping in 1...3 {
            let asks = pending.compactMap { item in RRPath.probeEndpoint(item.title, skipping: skipping, extra: pad4).map { (item, $0) } }
            guard !asks.isEmpty, let answers = await signBatch(asks.map(\.1), token: nil) else { return }
            pending = []
            for (item, path) in asks {
                if let access = RRAccess.classify(answers[path]) {
                    item.state.access = access
                } else if answers[path]?.status == 404 {
                    pending.append(item)
                }
            }
            if pending.isEmpty { return }
        }
    }

    /// A cover as this device kept it, by the page it shows (not the signed address, which expires).
    private static func coverKey(_ endpoint: String) -> String { "cover|" + endpoint }

    /// Puts the kept cover on the card at once, read and decoded off the main thread. `missing`
    /// runs when the device holds no copy.
    private func showKeptCover(_ endpoint: String, on state: RRCardState, missing: (() -> Void)? = nil) {
        let key = Self.coverKey(endpoint)
        Task {
            let image = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                guard let data = RRPageDisk.read(key) else { return nil }
                guard let image = PnvImages.downsample(data, maxPixel: 720) else {
                    // A kept copy that will not decode is dropped; the signed download replaces it.
                    RRPageDisk.remove(key)
                    return nil
                }
                return image
            }.value
            if let image, state.image == nil {
                show(image, on: state, cover: endpoint)
                if !firstCoverTimed { firstCoverTimed = true; clock("first cover (kept)") }
            } else if image == nil {
                missing?()
            }
        }
    }

    /// Puts a picture on a card and lets go of the oldest pictures off screen past the budget.
    private func show(_ image: UIImage, on state: RRCardState, cover: String) {
        state.image = image
        state.cover = cover
        state.letGo = false
        holding.removeAll { $0 === state }
        holding.append(state)
        let held = holding.map { (bytes: $0.image?.cgImage.map { $0.bytesPerRow * $0.height } ?? 0, onScreen: $0.onScreen > 0 || $0 === state) }
        let drop = Set(RRCoverBudget.letGo(held, budget: Self.coverBudget))
        guard !drop.isEmpty else { return }
        for index in drop {
            holding[index].image = nil
            holding[index].letGo = true
        }
        holding = holding.enumerated().filter { !drop.contains($0.offset) }.map(\.element)
    }

    /// A card whose picture was let go reads it back from the device; a copy the device no longer
    /// holds is downloaded again.
    private func readBack(_ state: RRCardState) {
        guard state.letGo, let cover = state.cover else { return }
        state.letGo = false
        showKeptCover(cover, on: state) { [self] in
            queue.append(Job(key: cover, cover: cover, probe: nil, state: state, title: nil))
            scheduleFlush()
        }
    }

    private func signBatch(_ paths: [String], token: String?) async -> [String: RRPageAnswer]? {
        clock("sign batch \(paths.count) asked")
        defer { clock("sign batch \(paths.count) answered") }
        guard let (data, response) = try? await SupabaseRoute.data(for: RRAPI.batchRequest(paths: paths, size: "sm", accessToken: token), session: urlSession),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return RRPageAnswer.parseBatch(data)
    }

    /// What the shelf says about a title's access: rights first (a legal refusal, not a tier), then the server's answer.
    func access(for title: RRTitle) -> RRAccess? {
        if isRights(title) { return .rightsPending }
        return card(for: title).access
    }

    // MARK: - The reader

    /// The live page numbers of an issue, and the page count they leave (rrLoadPageMap).
    func pageMap(_ issue: RRIssue) async -> (pages: Int, map: [Int]?) {
        let prefix = RRPath.issuePrefix(issue, extra: pad4)
        let numbers = await fetch(RRAPI.pageNumbersRequest(prefix: prefix), decode: { RRAPI.pageNumbers(from: $0) })
        return RRPageMap.resolve(numbers, declared: issue.pages)
    }

    /// Pages that carry a content warning, endpoint to flags. Asked once per collection; a failure means no curtain (:7822).
    func warnings(for slug: String) async -> [String: [String]] {
        if let held = warned[slug] { return held }
        warned[slug] = [:]
        let found = await fetch(RRAPI.sensitiveRequest(collection: slug), decode: { RRSensitive.flags(from: $0) }) ?? [:]
        warned[slug] = found
        return found
    }

    func endpoint(_ issue: RRIssue, page: Int) -> String {
        RRPath.endpoint(issue, page: page, extra: pad4)
    }

    /// One page at reading size. The page server decides what this viewer may read; its answer
    /// is held for eight minutes (the website's own reuse window), and only a page it allowed is
    /// shown. The image bytes come from the device's cache where they are already held.
    func page(_ issue: RRIssue, stored: Int, priority: TaskPriority = .userInitiated) async -> RRPageResult {
        let generation = synchronizeAccess()
        let token = try? await auth.validAccessToken()
        guard isCurrent(generation) else { return .outcome(.unavailable) }
        let path = endpoint(issue, page: stored)
        let key = Self.pageKey(path, generation: generation)
        if let running = inflight[key] {
            let result = await running.value
            return isCurrent(generation) ? result : .outcome(.unavailable)
        }
        let task = Task { await self.load(path: path, key: key, token: token, generation: generation, priority: priority) }
        inflight[key] = task
        let result = await task.value
        inflight[key] = nil
        guard isCurrent(generation) else { return .outcome(.unavailable) }
        return result
    }

    /// The page at once, when it was allowed to this viewer within the answer's lifetime and its
    /// picture is in memory. Nothing is fetched.
    func heldPage(_ issue: RRIssue, stored: Int) -> UIImage? {
        let key = Self.pageKey(endpoint(issue, page: stored), generation: synchronizeAccess())
        guard let held = answers[key], held.permission.permits(generation: auth.accessGeneration), case .page = RRPageOutcome.decide(held.answer) else { return nil }
        return pages.object(forKey: key as NSString)
    }

    /// Asks the server about a stretch of pages in one call, so the turns that follow need no
    /// round trip for their answer. Pages already answered are skipped.
    func signAhead(_ issue: RRIssue, stored: [Int]) async {
        let generation = synchronizeAccess()
        let token = try? await auth.validAccessToken()
        guard isCurrent(generation) else { return }
        let now = Date()
        let wanted = stored.map { endpoint(issue, page: $0) }
            .filter { answers[Self.pageKey($0, generation: generation)].map { !$0.permission.permits(generation: generation, now: now) } ?? true }
        guard !wanted.isEmpty else { return }
        guard let (data, response) = try? await SupabaseRoute.data(for: RRAPI.batchRequest(paths: wanted, size: "full", accessToken: token), session: urlSession),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return }
        guard isCurrent(generation) else { return }
        let answered = Date()
        for (path, answer) in RRPageAnswer.parseBatch(data) {
            guard let life = answer.reuseFor else { continue }
            answers[Self.pageKey(path, generation: generation)] = (answer, RRPagePermission(generation: generation, until: answered.addingTimeInterval(life)))
        }
    }

    // MARK: - Thumbnails (the reader's page rail on a wide screen)

    @ObservationIgnored private var thumbAnswers: [String: (answer: RRPageAnswer, permission: RRPagePermission)] = [:]
    @ObservationIgnored private let thumbs = NSCache<NSString, UIImage>()

    /// Asks the page server about a run of pages at the small size, in one call. Only what it
    /// answers is used; nothing is fetched for a page it refuses.
    func signThumbnails(_ issue: RRIssue, stored: [Int]) async {
        let generation = synchronizeAccess()
        let token = try? await auth.validAccessToken()
        guard isCurrent(generation) else { return }
        let now = Date()
        let wanted = stored.map { endpoint(issue, page: $0) }
            .filter { thumbAnswers[Self.pageKey($0, generation: generation)].map { !$0.permission.permits(generation: generation, now: now) } ?? true }
        for chunk in stride(from: 0, to: wanted.count, by: RRAPI.batchLimit).map({ Array(wanted[$0..<min($0 + RRAPI.batchLimit, wanted.count)]) }) {
            guard let (data, response) = try? await SupabaseRoute.data(for: RRAPI.batchRequest(paths: chunk, size: "sm", accessToken: token), session: urlSession),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { return }
            guard isCurrent(generation) else { return }
            let answered = Date()
            for (path, answer) in RRPageAnswer.parseBatch(data) {
                guard let life = answer.reuseFor else { continue }
                thumbAnswers[Self.pageKey(path, generation: generation)] = (answer, RRPagePermission(generation: generation, until: answered.addingTimeInterval(life)))
            }
        }
    }

    /// A page at the small size, if the server allowed it to this viewer; nil otherwise. A missing
    /// or expired answer is asked for once, for this page alone.
    func thumbnail(_ issue: RRIssue, stored: Int) async -> UIImage? {
        let generation = synchronizeAccess()
        _ = try? await auth.validAccessToken()
        guard isCurrent(generation) else { return nil }
        let key = Self.pageKey(endpoint(issue, page: stored), generation: generation)
        if thumbAnswers[key].map({ !$0.permission.permits(generation: generation) }) ?? true {
            await signThumbnails(issue, stored: [stored])
        }
        guard isCurrent(generation), let answer = thumbAnswers[key], answer.permission.permits(generation: generation),
              case .page(let url) = RRPageOutcome.decide(answer.answer) else { return nil }
        if let held = thumbs.object(forKey: key as NSString) { return held }
        let session = urlSession
        let image: UIImage? = await Task.detached(priority: .utility) {
            let path = url.path
            if let held = RRPageDisk.read(path), let image = PnvImages.downsample(held, maxPixel: 320) { return image }
            guard let (data, response) = try? await SupabaseRoute.data(for: URLRequest(url: url), session: session),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let image = PnvImages.downsample(data, maxPixel: 320) else { return nil }
            RRPageDisk.write(data, path)
            return image
        }.value
        guard isCurrent(generation), answer.permission.permits(generation: generation) else { return nil }
        if let image {
            thumbs.setObject(image, forKey: key as NSString, cost: Int(image.size.width * image.size.height * image.scale * image.scale * 4))
        }
        return image
    }

    /// Warms a page at a lower priority, so pages ahead never decode before the one being read.
    func prefetch(_ issue: RRIssue, stored: Int) async {
        _ = await page(issue, stored: stored, priority: .utility)
    }


    private static func pageKey(_ path: String, generation: UUID) -> String {
        path + "|" + generation.uuidString
    }

    func pagePermission(_ issue: RRIssue, stored: Int, thumbnail: Bool = false) -> RRPagePermission? {
        let generation = synchronizeAccess()
        let key = Self.pageKey(endpoint(issue, page: stored), generation: generation)
        guard let held = (thumbnail ? thumbAnswers : answers)[key],
              held.permission.permits(generation: generation), case .page = RRPageOutcome.decide(held.answer) else { return nil }
        return held.permission
    }

    private func load(path: String, key requested: String, token: String?, generation: UUID, priority: TaskPriority) async -> RRPageResult {
        var key = requested
        var answer: RRPageAnswer?
        if let held = answers[key], held.permission.permits(generation: auth.accessGeneration) { answer = held.answer }
        if answer == nil {
            answer = await sign(path, token: token)
            if answer?.status == 404, let twin = RRPath.fourDigitTwin(of: path), let retry = await sign(twin.path, token: token), retry.status == 200 {
                pad4.insert(twin.slug)
                answer = retry
                // endpoint() now names the twin, so the reader looks the permission up under it.
                key = Self.pageKey(twin.path, generation: generation)
            }
            guard isCurrent(generation) else { return .outcome(.unavailable) }
            if let answer, let life = answer.reuseFor {
                answers[key] = (answer, RRPagePermission(generation: generation, until: Date().addingTimeInterval(life)))
            }
        }
        guard isCurrent(generation), let answer else { return .outcome(.unavailable) }
        switch RRPageOutcome.decide(answer) {
        case .page(let url):
            guard let permission = answers[key]?.permission, permission.permits(generation: generation) else { return .outcome(.unavailable) }
            if let held = pages.object(forKey: key as NSString) { return .image(held) }
            guard let image = await picture(url: url, priority: priority) else {
                // A URL that would not download is not offered again: the next turn asks afresh.
                answers[key] = nil
                return .outcome(.unavailable)
            }
            guard isCurrent(generation), permission.permits(generation: generation) else { return .outcome(.unavailable) }
            pages.setObject(image, forKey: key as NSString, cost: Int(image.size.width * image.size.height * image.scale * image.scale * 4))
            return .image(image)
        case let other:
            return .outcome(other)
        }
    }

    private func sign(_ path: String, token: String?) async -> RRPageAnswer? {
        guard let (data, response) = try? await SupabaseRoute.data(for: RRAPI.pageRequest(path: path, size: "full", accessToken: token), session: urlSession),
              let code = (response as? HTTPURLResponse)?.statusCode else { return nil }
        return RRPageAnswer.parse(status: code, body: data)
    }

    /// The page's picture at its stored size (up to 4096 on its long side, which no page reaches),
    /// read and decoded off the main thread. Bytes come from the device's cache, else the network,
    /// and a download is kept for next time.
    private func picture(url: URL, priority: TaskPriority) async -> UIImage? {
        let session = urlSession
        // Keyed by the file the server pointed to (bucket and name, not the signature), so the
        // full tier and the view-only tier of one page are never served in each other's place.
        let path = url.path
        return await Task.detached(priority: priority) {
            if let held = RRPageDisk.read(path), let image = PnvImages.downsample(held, maxPixel: 4096) { return image }
            guard let (data, response) = try? await SupabaseRoute.data(for: URLRequest(url: url), session: session),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let image = PnvImages.downsample(data, maxPixel: 4096) else { return nil }
            RRPageDisk.write(data, path)
            return image
        }.value
    }
}

/// Page images on the device, keyed by the page's storage path. Only bytes: whether a viewer may
/// see a page is the server's answer every time, never the presence of a file here. Kept three
/// days, so a re-cut page is fetched again, and trimmed to 400 MB, oldest first.
/// The shelf's own inputs as this device last read them (the catalogue pages, the rights held, the
/// custodians, the module index), so the room opens at once without waiting on the network. A fresh
/// copy is read behind the shelf when the kept one is older than `freshFor`: the catalogue is a
/// billed download of about 3 MB. Access is the page server's answer on every page, so a shelf
/// hours old cannot open a page that has since been held back. Owner, 2026-10-27: the Reading Room
/// to load "in no more than 2 secs"; on the Apple TV HD the network path alone took 3.4 s.
enum RRShelfDisk {
    static let folder: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let folder = base.appendingPathComponent("ReadingRoomShelf", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()
    static let freshFor: TimeInterval = 6 * 3600

    /// The request as the project names it (whichever way it was sent) and its body.
    static func key(_ request: URLRequest) -> String {
        let url = request.url.map(SupabaseRoute.unrouted)
        return (request.httpMethod ?? "GET") + " " + (url?.path ?? "") + "?" + (url?.query ?? "") + " "
            + String(decoding: request.httpBody ?? Data(), as: UTF8.self)
    }

    static func file(_ key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(digest + ".json")
    }

    static func read(_ key: String) -> Data? { try? Data(contentsOf: file(key)) }

    static func write(_ data: Data, _ key: String) { try? data.write(to: file(key), options: .atomic) }

    private static let feedMarker = "feed kept whole"

    /// Keeps the feed's pages: the marker goes first and comes back last, so a keeping cut short
    /// leaves no marker and the kept feed is not used.
    static func keepFeed(_ pages: [(key: String, data: Data)]) {
        try? FileManager.default.removeItem(at: file(feedMarker))
        for page in pages { write(page.data, page.key) }
        write(Data("\(pages.count)".utf8), feedMarker)
    }

    static var feedIsWhole: Bool { FileManager.default.fileExists(atPath: file(feedMarker).path) }

    /// The kept feed is missing or older than `freshFor`.
    static var isStale: Bool {
        let first = file(key(RRAPI.catalogueRequest(offset: 0)))
        guard let date = (try? first.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { return true }
        return Date().timeIntervalSince(date) > freshFor
    }
}

/// Encrypted bytes shared between authorized requests to avoid paying to fetch them again.
/// This does not grant access offline. ReadingStore checks the current viewer before decoding.
enum RRPageDisk {
    private static let lock = NSLock()
    private static var held: RRProtectedPageCache?

    private static func cache() -> RRProtectedPageCache? {
        lock.lock(); defer { lock.unlock() }
        if let held { return held }
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        // Only discard the old app-owned, hashed JPEG performance cache. Never original scans.
        // First, so the unencrypted pages go even when the key below cannot be set up.
        let old = base.appendingPathComponent("ReadingRoomPages", isDirectory: true)
        if let files = try? FileManager.default.contentsOfDirectory(at: old, includingPropertiesForKeys: nil) {
            for file in files where file.lastPathComponent.range(of: "^[0-9a-f]{64}\\.jpg$", options: .regularExpression) != nil {
                try? FileManager.default.removeItem(at: file)
            }
        }
        let account = "reading-room-page-cache-v2"
        let bytes: Data
        if let existing = Keychain.read(account) {
            guard existing.count == 32 else { return nil }
            bytes = existing
        } else {
            let key = SymmetricKey(size: .bits256)
            bytes = key.withUnsafeBytes { Data($0) }
            do { try Keychain.write(bytes, account: account) } catch { return nil }
        }
        let made = RRProtectedPageCache(folder: base.appendingPathComponent("ReadingRoomPages-v2", isDirectory: true),
                                        key: SymmetricKey(data: bytes))
        held = made
        return made
    }

    static func read(_ path: String) -> Data? { cache()?.read(path) }
    static func write(_ data: Data, _ path: String) { _ = cache()?.write(data, path) }
    static func remove(_ path: String) { cache()?.remove(path) }
    static func trim() { cache()?.trim() }
}
