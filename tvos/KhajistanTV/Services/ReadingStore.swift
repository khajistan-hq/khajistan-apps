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
    /// A warnings read in flight, shared: a second caller waits for the answer, never for "none".
    @ObservationIgnored private var warning: [String: Task<[String: [String]]?, Never>] = [:]
    @ObservationIgnored private let pages = NSCache<NSString, UIImage>()
    /// The server's answer per page and viewer, until it is asked again.
    @ObservationIgnored private var answers: [String: (answer: RRPageAnswer, until: Date)] = [:]
    /// When the reader must ask again about a page it allowed, kept apart from `answers` because a
    /// short grant (ten seconds or less) is not reused but is still on screen and still has to be rechecked.
    @ObservationIgnored private var renewals: [String: Date] = [:]
    /// The load that last set a page's deadline. A download that fails clears the answer and the deadline
    /// only while it is still that load: a prefetch and the reader's own load can share one address.
    @ObservationIgnored private var renewalOwner: [String: UUID] = [:]
    /// A page on its way, so a turn that lands on a page being prefetched waits for it instead of fetching it twice.
    @ObservationIgnored private var inflight: [String: Task<RRPageResult, Never>] = [:]
    /// The catalogue load, owned here rather than by the screen that asked: a screen rebuilt or
    /// closed while the room loads must not cancel the load every other screen is waiting on.
    @ObservationIgnored private var loading: Task<Void, Never>?

    private var loadContext = RRShelfLoadContext()
    /// The site refused the module index for this credential (a wrong or old password): asking
    /// again cannot help, so no late fetch follows.
    @ObservationIgnored private var modulesRefused = false
    /// How long a first paint waits on the gated module index, which is never kept on the device.
    private static let modulesPaintWait: TimeInterval = 2
    /// Task identity changes on every explicit preview invalidation, including nil-to-nil Clear.
    var loadRevision: Int { loadContext.generation }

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
        // Initialize before views observe the revision: first start must not restart its own task.
        _ = loadContext.update(authorization)
        _ = auth.observeAccess { [weak self] in self?.dropViewerPages() }
        Task.detached(priority: .background) { RRPageDisk.trim() }
    }

    /// Sign-in, sign-out or another account: nothing the server allowed the last viewer is kept.
    /// Work already on its way is refused when it lands, by the `accessGeneration` checks below.
    private func dropViewerPages() {
        inflight.values.forEach { $0.cancel() }
        inflight.removeAll()
        answers.removeAll()
        renewals.removeAll()
        renewalOwner.removeAll()
        thumbAnswers.removeAll()
        pages.removeAllObjects()
        thumbs.removeAllObjects()
        // ponytail: the folder (400 MB at most) is deleted on the main actor, so a download that
        // lands next is refused by its epoch. Move the delete off it if a sign-in ever stalls.
        RRPageDisk.purge()
    }

    /// The preview gate's header when a password is held and the origin is the site.
    private var authorization: String? {
        guard origin == KJConfig.site, let password = auth.previewPassword else { return nil }
        return Transmission.basicAuthorization(user: KJConfig.previewUser, password: password)
    }

    // MARK: - The shelf

    /// Loads the shelf. Safe to call on every appearance: a shelf already open is left alone.
    func start() async {
        let credential = authorization
        let hadContext = loadContext.isInitialized
        if loadContext.update(credential) {
            if hadContext { clearModuleCache() }
            loading?.cancel()
            loading = nil
            modulesRefused = false
            phase = .idle
        }
        switch phase {
        case .ready: return
        case .loading: await loading?.value; return
        case .idle, .failed: break
        }
        phase = .loading
        let ticket = loadContext.generation
        let task = Task { await load(ticket: ticket, credential: credential) }
        loading = task
        await task.value
        if loadContext.accepts(ticket, credential: authorization) { loading = nil }
    }

    /// Preview changes clear only the protected module index, not the public bulk catalogue.
    /// Invalidate before deleting so a suspended old request cannot restore the cleared file.
    func previewCredentialDidChange() {
        loadContext.invalidate(authorization)
        loading?.cancel()
        loading = nil
        tabs = []
        phase = .idle
        modulesRefused = false
        clearModuleCache()
    }

    private func moduleKey(gated: Bool) -> String {
        let request = URLRequest(url: RRSite.modulesURL(origin: origin))
        return RRShelfDisk.key(request) + " @" + origin.absoluteString + (gated ? " gated" : " open")
    }

    private func clearModuleCache() {
        RRShelfDisk.remove(moduleKey(gated: true))
        // Remove the previous host-only key as well, without touching the catalogue cache.
        let request = URLRequest(url: RRSite.modulesURL(origin: origin))
        RRShelfDisk.remove(RRShelfDisk.key(request) + " @" + (origin.host ?? "") + " gated")
    }

    /// `-kjclock YES` prints how long each step of opening the room took, from the first call.
    @ObservationIgnored private let clockStart = ContinuousClock.now
    @ObservationIgnored private var firstCoverTimed = false
    private func clock(_ step: String) {
        guard UserDefaults.standard.bool(forKey: "kjclock") else { return }
        // stderr: unbuffered, so each line reaches `devicectl --console` as it happens.
        FileHandle.standardError.write(Data("RRCLOCK \(step) \(ContinuousClock.now - clockStart)\n".utf8))
    }

    private func load(ticket: Int, credential: String?) async {
        clock("start")
        // The shelf as this device last read it, at once; a fresh copy is read behind it for the
        // next open when the kept one is old (RRShelfDisk). Access stays the page server's answer.
        if await build(fromDevice: true, ticket: ticket, credential: credential) {
            clock("ready from the device")
            if RRShelfDisk.isStale {
                Task { await keepAFreshCopy(ticket: ticket, credential: credential) }
            }
            return
        }
        // Which way the database answers: direct, the site's proxy, or neither (said at once).
        guard loadContext.accepts(ticket, credential: authorization), !Task.isCancelled else { return }
        let route = await SupabaseRoute.ready()
        guard loadContext.accepts(ticket, credential: authorization), !Task.isCancelled else { return }
        guard route != .unreachable else {
            clock("route unreachable")
            phase = .failed(SupabaseRoute.unreachableText)
            return
        }
        clock("route \(SupabaseRoute.path.rawValue)")
        if !(await build(fromDevice: false, ticket: ticket, credential: credential)),
           loadContext.accepts(ticket, credential: authorization), !Task.isCancelled {
            phase = .failed(SupabaseRoute.path == .unreachable ? SupabaseRoute.unreachableText : "The Reading Room did not answer.")
        }
    }

    /// Builds the shelf from the network, or from the copy kept on the device. False when the
    /// feed (or, kept, any of the shelf's inputs) is not there.
    private func build(fromDevice: Bool, ticket: Int, credential: String?) async -> Bool {
        async let feed = loadFeed(fromDevice: fromDevice)
        async let rightsHeld = loadRights(fromDevice: fromDevice)
        async let index = loadModules(fromDevice: fromDevice, ticket: ticket, credential: credential)
        async let ranks = loadProvenance(fromDevice: fromDevice)
        let fetched = await feed
        clock(fromDevice ? "feed from the device" : "feed")
        // Kept rights are required: a shelf must never show a held title as readable.
        var asked = await rightsHeld
        // A failed rights read keeps the last verified set; an empty set stands only when the server said so.
        if asked == nil, !fromDevice { asked = await loadRights(fromDevice: true) }
        guard let collections = fetched, !collections.isEmpty, let held = asked else { return false }
        // Rights first and awaited, as the site does: the room's figures must not count what the reader cannot open.
        clock("rights")
        // Ranked before the first paint, so a shelf never reorders under the viewer.
        let ranked = await ranks
        clock("provenance")
        var modules = await index
        guard loadContext.accepts(ticket, credential: authorization), !Task.isCancelled else { return false }
        // A fresh bulk catalogue does not mean this origin/credential's module index was read.
        // Fetch only the missing small index, preserving the cached catalogue and rights.
        // The first paint waits a couple of seconds at most. A gated index is never kept on the
        // device, so one that missed is fetched once more behind the painted shelf (lateModules);
        // an open one is kept by keepAFreshCopy and read from the device next time.
        if fromDevice, modules == nil {
            modules = await loadModules(fromDevice: false, ticket: ticket, credential: credential,
                                        timeout: Self.modulesPaintWait)
        }
        guard loadContext.accepts(ticket, credential: authorization), !Task.isCancelled else { return false }
        let fetchLate = fromDevice && modules == nil && credential != nil && !modulesRefused
        clock("modules")
        // Built off the main thread: a thousand-odd rows grouped, shelved and ranked would hold
        // the remote's focus still while the room opens.
        let (built, ordered) = await Task.detached(priority: .userInitiated) {
            let built = RRCatalogue.titles(from: collections)
            return (built, RRRank.ranked(RRShelves.tabs(titles: built, index: modules, rights: held), provenance: ranked))
        }.value
        clock("titles built and ranked")
        guard loadContext.accepts(ticket, credential: authorization), !Task.isCancelled else { return false }
        rights = held
        titles = built
        provenance = ranked
        let shelf = heldFirstForTests(ordered)
        tabs = shelf
        phase = .ready
        clock("ready")
        if fetchLate { Task { await lateModules(ticket: ticket, credential: credential) } }
        return true
    }

    /// UI tests only (`-kjrrheldfirst YES`): a rights-held title ranks at the far end of a long
    /// row, past where a remote walking down the shelf can see it, so the test brings it forward.
    private func heldFirstForTests(_ ordered: [RRTab]) -> [RRTab] {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "kjrrheldfirst") {
            return ordered.map { tab in
                RRTab(id: tab.id, name: tab.name, native: tab.native, depth: tab.depth, rows: tab.rows.map { row in
                    RRRow(id: row.id, name: row.name, titles: row.titles.filter { isRights($0) } + row.titles.filter { !isRights($0) })
                })
            }
        }
        #endif
        return ordered
    }

    /// The gated index that missed the first paint, asked for once with the full timeout; a second
    /// miss leaves the shelf as painted until the next load. The shelf stays ready while it is
    /// asked for. If it lands, the module tabs are added after the tabs already on screen, never in
    /// place of them, so the tab, row or card the viewer is on stays where it is.
    private func lateModules(ticket: Int, credential: String?) async {
        guard let index = await loadModules(fromDevice: false, ticket: ticket, credential: credential) else { return }
        let (built, held, ranked) = (titles, rights, provenance)
        let ordered = await Task.detached(priority: .userInitiated) {
            RRRank.ranked(RRShelves.tabs(titles: built, index: index, rights: held), provenance: ranked)
        }.value
        guard loadContext.accepts(ticket, credential: authorization), !Task.isCancelled, phase == .ready else { return }
        let shown = tabs
        tabs = shown + heldFirstForTests(ordered).filter { tab in !shown.contains { $0.id == tab.id } }
        clock("module index laid over the shelf")
    }

    /// Reads the shelf's inputs again and keeps them for the next open. Nothing on screen changes:
    /// a shelf never reorders under the viewer.
    private func keepAFreshCopy(ticket: Int, credential: String?) async {
        async let feed = loadFeed(fromDevice: false)
        async let rightsHeld = loadRights(fromDevice: false)
        async let index = loadModules(fromDevice: false, ticket: ticket, credential: credential)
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
    private func loadModules(fromDevice: Bool, ticket: Int, credential: String?,
                             timeout: TimeInterval? = nil) async -> RRModuleIndex? {
        var request = URLRequest(url: RRSite.modulesURL(origin: origin))
        if let timeout { request.timeoutInterval = timeout }
        // Kept per site and per gate state: the index is behind the site password, and a copy read
        // with the password must not stand in once it is gone (nor a test server's for the site's).
        let key = moduleKey(gated: credential != nil)
        if fromDevice {
            // Gated modules are kept only in this store's accepted in-memory generation.
            // A failed file deletion or a new process must never reuse an older password's index.
            guard credential == nil else { return nil }
            return await Task.detached(priority: .userInitiated) { RRShelfDisk.read(key).flatMap(RRModuleIndex.parse) }.value
        }
        if let credential { request.setValue(credential, forHTTPHeaderField: "Authorization") }
        request.setValue(KJConfig.userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await urlSession.data(for: request) else { return nil }
        let status = (response as? HTTPURLResponse)?.statusCode
        if credential != nil, loadContext.accepts(ticket, credential: authorization) {
            modulesRefused = status == 401 || status == 403
        }
        guard status == 200 else { return nil }
        let index = await Task.detached(priority: .userInitiated) { RRModuleIndex.parse(data) }.value
        guard let index, loadContext.accepts(ticket, credential: authorization), !Task.isCancelled else { return nil }
        // No suspension between the generation check and write: Clear cannot race this write.
        if credential == nil { RRShelfDisk.write(data, key) }
        return index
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
            // No answer is not a refusal: the card asks again the next time it is shown.
            for job in batch { job.state.failed = true; job.state.requested = false }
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
                let epoch = RRPageDisk.current
                let image = await Task.detached(priority: .utility) { () -> UIImage? in
                    guard let (data, response) = try? await SupabaseRoute.data(for: URLRequest(url: url), session: session),
                          (response as? HTTPURLResponse)?.statusCode == 200,
                          let image = PnvImages.downsample(data, maxPixel: 720) else { return nil }
                    RRPageDisk.write(data, kept, since: epoch)
                    return image
                }.value
                if let image { show(image, on: state, cover: job.cover) } else if state.image == nil { state.failed = true; state.requested = false }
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

    /// Pages that carry a content warning, endpoint to flags. Asked once per collection. A
    /// failure means no curtain this time (:7822) and is not kept, so the next issue opened asks again,
    /// as the site's rrCurtainedMap does.
    func warnings(for slug: String) async -> [String: [String]] {
        if let held = warned[slug] { return held }
        if let running = warning[slug] { return await running.value ?? [:] }
        let task = Task { await self.fetch(RRAPI.sensitiveRequest(collection: slug), decode: { RRSensitive.flags(from: $0) }) }
        warning[slug] = task
        let found = await task.value
        warning[slug] = nil
        if let found { warned[slug] = found }
        return found ?? [:]
    }

    func endpoint(_ issue: RRIssue, page: Int) -> String {
        RRPath.endpoint(issue, page: page, extra: pad4)
    }

    /// One page at reading size. The page server decides what this viewer may read; its answer
    /// is held for eight minutes (the website's own reuse window), and only a page it allowed is
    /// shown. The image bytes come from the device's cache where they are already held.
    func page(_ issue: RRIssue, stored: Int, priority: TaskPriority = .userInitiated) async -> RRPageResult {
        let access = auth.accessGeneration
        let token = try? await auth.validAccessToken()
        guard access == auth.accessGeneration else { return .outcome(.unavailable) }
        let path = endpoint(issue, page: stored)
        let key = Self.pageKey(path, token: token)
        let task = inflight[key] ?? Task { await self.load(path: path, key: key, token: token, access: access, priority: priority) }
        inflight[key] = task
        let result = await task.value
        // Only the entry this caller waited on: a newer request for the same page may hold the slot by now.
        if inflight[key] == task { inflight[key] = nil }
        // A session whose token could not be refreshed was asked for as a stranger. A page open to all
        // is shown; a refusal says nothing about this viewer, who may hold the pass (see `renew`).
        if token == nil, auth.session != nil, case .outcome(let refusal) = result, refusal == .signIn || refusal == .members {
            return .outcome(.unavailable)
        }
        return result
    }

    /// When the server's answer for a page on screen runs out; the reader asks again then.
    func pageDeadline(_ issue: RRIssue, stored: Int) -> Date? {
        let key = Self.pageKey(endpoint(issue, page: stored), token: auth.session?.accessToken)
        return answers[key]?.until ?? renewals[key]
    }

    /// Asks the server again about a page on screen, whatever the device's clock says of the
    /// answer held. True: still allowed. False: refused, and the page comes down. Nil: no answer
    /// (the network, a fault, another account by now), so the page stays and the reader asks later.
    func renew(_ issue: RRIssue, stored: Int) async -> Bool? {
        let access = auth.accessGeneration
        var token: String?
        do { token = try await auth.validAccessToken() } catch {
            // A token that could not be refreshed is no answer: asked without it, the server
            // would refuse a page this viewer may read. Only a viewer with no session asks so.
            if auth.session != nil { return nil }
        }
        let path = endpoint(issue, page: stored)
        guard let answer = await sign(path, token: token), access == auth.accessGeneration else { return nil }
        let outcome = RRPageOutcome.decide(answer)
        if outcome == .unavailable { return nil }
        answers[Self.pageKey(path, token: token)] = answer.reuseFor.map { (answer, Date().addingTimeInterval($0)) }
        if case .page = outcome {
            let renewedKey = Self.pageKey(path, token: token)
            renewals[renewedKey] = Date().addingTimeInterval(answer.renewAfter)
            renewalOwner[renewedKey] = nil   // a renewal is newer than any load still downloading
        }
        if case .page = outcome { return true }
        return false
    }

    /// The page at once, when it was allowed to this viewer within the answer's lifetime and its
    /// picture is in memory. Nothing is fetched.
    func heldPage(_ issue: RRIssue, stored: Int) -> UIImage? {
        let key = Self.pageKey(endpoint(issue, page: stored), token: auth.session?.accessToken)
        guard let held = answers[key], held.until > Date(), case .page = RRPageOutcome.decide(held.answer) else { return nil }
        return pages.object(forKey: key as NSString)
    }

    /// Asks the server about a stretch of pages in one call, so the turns that follow need no
    /// round trip for their answer. Pages already answered are skipped.
    func signAhead(_ issue: RRIssue, stored: [Int]) async {
        let access = auth.accessGeneration
        let token = try? await auth.validAccessToken()
        let now = Date()
        let wanted = stored.map { endpoint(issue, page: $0) }
            .filter { answers[Self.pageKey($0, token: token)].map { $0.until <= now } ?? true }
        guard !wanted.isEmpty else { return }
        guard let (data, response) = try? await SupabaseRoute.data(for: RRAPI.batchRequest(paths: wanted, size: "full", accessToken: token), session: urlSession),
              (response as? HTTPURLResponse)?.statusCode == 200, access == auth.accessGeneration else { return }
        let answered = Date()
        for (path, answer) in RRPageAnswer.parseBatch(data) {
            guard let life = answer.reuseFor else { continue }
            answers[Self.pageKey(path, token: token)] = (answer, answered.addingTimeInterval(life))
        }
    }

    // MARK: - Thumbnails (the reader's page rail on a wide screen)

    @ObservationIgnored private var thumbAnswers: [String: (answer: RRPageAnswer, until: Date)] = [:]
    @ObservationIgnored private let thumbs = NSCache<NSString, UIImage>()

    /// Asks the page server about a run of pages at the small size, in one call. Only what it
    /// answers is used; nothing is fetched for a page it refuses.
    func signThumbnails(_ issue: RRIssue, stored: [Int]) async {
        let access = auth.accessGeneration
        let token = try? await auth.validAccessToken()
        let now = Date()
        let wanted = stored.map { endpoint(issue, page: $0) }
            .filter { thumbAnswers[Self.pageKey($0, token: token)].map { $0.until <= now } ?? true }
        for chunk in stride(from: 0, to: wanted.count, by: RRAPI.batchLimit).map({ Array(wanted[$0..<min($0 + RRAPI.batchLimit, wanted.count)]) }) {
            guard let (data, response) = try? await SupabaseRoute.data(for: RRAPI.batchRequest(paths: chunk, size: "sm", accessToken: token), session: urlSession),
                  (response as? HTTPURLResponse)?.statusCode == 200, access == auth.accessGeneration else { return }
            let answered = Date()
            for (path, answer) in RRPageAnswer.parseBatch(data) {
                guard let life = answer.reuseFor else { continue }
                thumbAnswers[Self.pageKey(path, token: token)] = (answer, answered.addingTimeInterval(life))
            }
        }
    }

    /// A page at the small size, if the server allowed it to this viewer; nil otherwise. A missing
    /// or expired answer is asked for once, for this page alone.
    func thumbnail(_ issue: RRIssue, stored: Int) async -> UIImage? {
        let access = auth.accessGeneration
        let token = try? await auth.validAccessToken()
        let key = Self.pageKey(endpoint(issue, page: stored), token: token)
        let held = thumbs.object(forKey: key as NSString)
        if thumbAnswers[key].map({ $0.until <= Date() }) ?? true {
            await signThumbnails(issue, stored: [stored])
        }
        guard access == auth.accessGeneration,
              let answer = thumbAnswers[key], answer.until > Date(), case .page(let url) = RRPageOutcome.decide(answer.answer) else { return nil }
        // The picture held is shown only under a grant that is current: it saves the download, not the question.
        if let held { return held }
        let session = urlSession
        // Taken here, on the main actor: an account change after this line refuses the write.
        let epoch = RRPageDisk.current
        let image: UIImage? = await Task.detached(priority: .utility) {
            let path = url.path
            if let held = RRPageDisk.read(path), let image = PnvImages.downsample(held, maxPixel: 320) { return image }
            guard let (data, response) = try? await SupabaseRoute.data(for: URLRequest(url: url), session: session),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let image = PnvImages.downsample(data, maxPixel: 320) else { return nil }
            RRPageDisk.write(data, path, since: epoch)
            return image
        }.value
        guard access == auth.accessGeneration else { return nil }
        if let image { thumbs.setObject(image, forKey: key as NSString) }
        return image
    }

    /// Warms a page at a lower priority, so pages ahead never decode before the one being read.
    func prefetch(_ issue: RRIssue, stored: Int) async {
        _ = await page(issue, stored: stored, priority: .utility)
    }


    private static func pageKey(_ path: String, token: String?) -> String {
        // The token's tail tells two viewers apart without keeping the whole token as a key.
        path + "|" + (token.map { String($0.suffix(24)) } ?? "anon")
    }

    private func load(path: String, key: String, token: String?, access: Int, priority: TaskPriority) async -> RRPageResult {
        // A four-digit retry changes the address the page is known by from here on, so everything kept
        // below (the answer, the renewal deadline, the picture) is filed under the address that answered.
        var path = path, key = key
        var answer: RRPageAnswer?
        if let held = answers[key], held.until > Date() { answer = held.answer }
        if answer == nil {
            answer = await sign(path, token: token)
            if answer?.status == 404, let twin = RRPath.fourDigitTwin(of: path), let retry = await sign(twin.path, token: token), retry.status == 200 {
                pad4.insert(twin.slug)
                answer = retry
                path = twin.path
                key = Self.pageKey(twin.path, token: token)
            }
            guard access == auth.accessGeneration else { return .outcome(.unavailable) }
            if let answer, let life = answer.reuseFor {
                answers[key] = (answer, Date().addingTimeInterval(life))
            }
        }
        guard let answer else { return .outcome(.unavailable) }
        switch RRPageOutcome.decide(answer) {
        case .page(let url):
            let owner = UUID()
            renewals[key] = Date().addingTimeInterval(answer.renewAfter)
            renewalOwner[key] = owner
            if let held = pages.object(forKey: key as NSString) { return .image(held) }
            guard let image = await picture(url: url, priority: priority) else {
                // A URL that would not download is not offered again: the next turn asks afresh.
                // A failure that lands after an account change says nothing about the next account's answer.
                if access == auth.accessGeneration, renewalOwner[key] == owner {
                    answers[key] = nil
                    renewals[key] = nil
                    renewalOwner[key] = nil
                }
                return .outcome(.unavailable)
            }
            guard access == auth.accessGeneration else { return .outcome(.unavailable) }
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
        // Taken here, on the main actor: an account change after this line refuses the write.
        let epoch = RRPageDisk.current
        return await Task.detached(priority: priority) {
            if let held = RRPageDisk.read(path), let image = PnvImages.downsample(held, maxPixel: 4096) { return image }
            guard let (data, response) = try? await SupabaseRoute.data(for: URLRequest(url: url), session: session),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let image = PnvImages.downsample(data, maxPixel: 4096) else { return nil }
            RRPageDisk.write(data, path, since: epoch)
            return image
        }.value
    }
}

/// Page images on the device, keyed by the page's storage path. Only bytes: whether a viewer may
/// see a page is the server's answer every time, never the presence of a file here. Kept three
/// days, so a re-cut page is fetched again, and trimmed to 400 MB, oldest first.
/// Each file is sealed (AES-GCM) with a key that stays in this device's keychain, and bound to
/// its page, so no scan is a readable JPEG on disk. No key, no cache: nothing is written plain.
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

    static func remove(_ key: String) { try? FileManager.default.removeItem(at: file(key)) }

    static func write(_ data: Data, _ key: String) { try? data.write(to: file(key), options: .atomic) }

    private static let feedMarker = "feed kept whole"

    /// Keeps the feed's pages: the marker goes first and comes back last, so a keeping cut short
    /// leaves no marker and the kept feed is not used.
    static func keepFeed(_ pages: [(key: String, data: Data)]) {
        try? FileManager.default.removeItem(at: file(feedMarker))
        // A page that did not write leaves no marker: new first pages beside old later ones are not a feed.
        for page in pages where (try? page.data.write(to: file(page.key), options: .atomic)) == nil { return }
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

enum RRPageDisk {
    static let folder: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return RRPrivateFiles.prepare(base.appendingPathComponent("ReadingRoomPages", isDirectory: true))
    }()
    static let life: TimeInterval = 3 * 24 * 3600
    static let budget = 400 * 1024 * 1024

    static func file(_ path: String) -> URL {
        let digest = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(digest + ".sealed")
    }

    private static let key: SymmetricKey? = loadKey()

    /// The kept key, or a new one only when the keychain says none is kept (or the kept item is
    /// not a key). A keychain that would not answer means no cache for this run: a new key made
    /// then would leave every kept page unreadable.
    static func loadKey() -> SymmetricKey? {
        let account = "reading-room-page-key"
        let held = Keychain.read(account)
        if let held, held.count == 32 { return SymmetricKey(data: held) }
        guard held != nil || Keychain.isMissing(account) else { return nil }
        let made = SymmetricKey(size: .bits256)
        guard (try? Keychain.write(made.withUnsafeBytes { Data($0) }, account: account)) != nil else { return nil }
        return made
    }

    static func remove(_ path: String) { try? FileManager.default.removeItem(at: file(path)) }

    /// Moves on every purge. A download takes it before it asks the network and hands it to
    /// `write`, so a page fetched under a session that has since ended is not written back after
    /// the purge. The lock orders a write and a purge.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var epoch = 0
    /// Writes since the folder was last trimmed (under `lock`): the budget holds through a long
    /// session, not only at launch.
    nonisolated(unsafe) private static var writesSinceTrim = 0
    private static let trimEvery = 100
    static var current: Int { lock.withLock { epoch } }

    /// Sign-out: no page a signed-in reader opened stays on the device.
    static func purge() {
        lock.withLock {
            epoch += 1
            try? FileManager.default.removeItem(at: folder)
            RRPrivateFiles.prepare(folder)
        }
    }

    static func read(_ path: String) -> Data? {
        let url = file(path)
        guard let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
              Date().timeIntervalSince(date) < life, let key,
              let sealed = try? Data(contentsOf: url),
              let box = try? AES.GCM.SealedBox(combined: sealed) else { return nil }
        return try? AES.GCM.open(box, using: key, authenticating: Data(path.utf8))
    }

    static func write(_ data: Data, _ path: String, since started: Int) {
        guard let key, let sealed = try? AES.GCM.seal(data, using: key, authenticating: Data(path.utf8)).combined else { return }
        lock.withLock {
            guard started == epoch else { return }
            RRPrivateFiles.write(sealed, to: file(path))
            writesSinceTrim += 1
            if writesSinceTrim >= trimEvery { writesSinceTrim = 0; trim() }
        }
    }

    /// Drops what is past its days, then the oldest until the folder fits the budget. A file that
    /// is not sealed (the plain JPEGs of earlier builds) goes first.
    static func trim() {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? [])
            .compactMap { url -> (URL, Date, Int)? in
                guard let v = try? url.resourceValues(forKeys: Set(keys)), let d = v.contentModificationDate else { return nil }
                return (url, d, v.fileSize ?? 0)
            }
            .sorted { $0.1 > $1.1 }
        var total = 0
        for (url, date, size) in files {
            if url.pathExtension != "sealed" { try? FileManager.default.removeItem(at: url); continue }
            total += size
            if Date().timeIntervalSince(date) >= life || total > budget { try? FileManager.default.removeItem(at: url) }
        }
    }
}
