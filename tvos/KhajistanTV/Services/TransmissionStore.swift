import Foundation
import Observation

/// Khajistan Transmission: one station, the channels its schedule names. A channel is tuned and the clock says what is
/// on it; a programme is never chosen. The store holds the month's schedule for the station page
/// and, for the full-screen player, the tuning and the handover from one file to the next.
@MainActor @Observable
final class TransmissionStore {
    /// Where the month's schedule has got to. The station page reads this.
    enum ScheduleState: Equatable {
        case idle
        case loading
        case needsPreviewPassword(String?)
        case noSchedule
        case failed(String)
        case ready
    }

    /// What the player has got to.
    enum Phase: Equatable {
        case idle
        case tuning
        case needsSignIn
        case offAir(channelName: String, returns: String?)
        case onAir(OnAir)
        case failed(String)
    }

    private(set) var schedule: ScheduleState = .idle
    private(set) var phase: Phase = .idle
    private(set) var channelNumber = 1
    private(set) var programming: Programming?
    /// Moves each time a schedule is taken in, so the guide reads its rows again when a refresh
    /// changes programmes inside the same month (guideMonthsKey moves only with the months).
    private(set) var scheduleRevision = 0
    /// The month after the one held, fetched only for the guide when its hours reach past the
    /// month's end (loadNextMonth); nil otherwise, or when that month is not published yet.
    private(set) var nextProgramming: Programming?
    @ObservationIgnored private var nextMonthLoad: (month: String, task: Task<Bool, Never>)?
    /// When the month after was fetched: it becomes the month held at the turn, and keeps its age.
    @ObservationIgnored private var nextFetchedAt: TimeInterval?
    /// Moves when the schedule is dropped: a next-month read begun before the drop does not keep
    /// its answer, so a month the server refused is not taken at the turn without asking again.
    @ObservationIgnored private var nextEpoch = 0
    /// The moment the schedule is read at. In DEBUG, `-kjnow <ISO 8601>` pins the station clock to
    /// that moment at launch and lets it run on from there, so the UI tests can carry one month's
    /// schedule as a fixture (UITests/Fixtures) instead of reading the archive's live month file,
    /// which is not in this repository.
    static func now(_ real: Date = Date()) -> Date {
        #if DEBUG
        if let pinned = pinnedStart { return pinned.addingTimeInterval(real.timeIntervalSince(launched)) }
        #endif
        return ServerClock.now(real)
    }

    #if DEBUG
    private static let launched = Date()
    private static let pinnedStart: Date? = UserDefaults.standard.string(forKey: "kjnow").flatMap { ISO8601DateFormatter().date(from: $0) }
    #endif

    /// Two signals, as in the Receiver: the programme on screen, and the next channel tuning out
    /// of sight and silent behind it during a change, until the cut (`switchBehind`,
    /// `commitSwitch`). Each keeps its own layer in the player screen.
    let playerA = PlayerController()
    let playerB = PlayerController()
    private(set) var aIsFront = true
    /// The signal on screen, which everything reads.
    var player: PlayerController { aIsFront ? playerA : playerB }
    /// The signal a channel change tunes, behind the one on screen.
    var incoming: PlayerController { aIsFront ? playerB : playerA }

    /// A channel tuning behind the one on screen, until `commitSwitch` puts it there.
    struct PendingSwitch {
        let channel: Int
        let air: OnAir
        fileprivate let generation: Int
    }

    /// The station month `programming` was fetched for.
    @ObservationIgnored private var month: String?
    /// When `programming` landed, in system uptime, and whether a fetch is refreshing a held one.
    @ObservationIgnored private var fetchedAt: TimeInterval?
    @ObservationIgnored private var refreshing = false
    /// The preview password that opened the month held; nil for a month anyone can read.
    @ObservationIgnored private var gatedBy: String?
    /// The same for the month after: it goes with that month when the clock turns.
    @ObservationIgnored private var nextGatedBy: String?
    /// How long a month's schedule is trusted before it is fetched again.
    static let scheduleMaxAge: TimeInterval = 30 * 60
    /// Bumped by every schedule fetch. An answer that arrives under an older number belongs to a
    /// fetch a newer one has replaced, and is dropped.
    @ObservationIgnored private var scheduleGeneration = 0
    /// The fetch in flight, so that a second caller waits for it and does not start another.
    @ObservationIgnored private var scheduleLoad: (month: String, task: Task<Void, Never>)?
    /// Bumped by every tune, handover and stop. An answer that arrives under an older number
    /// belongs to a tuning the viewer has already left, and is dropped.
    @ObservationIgnored private var generation = 0
    /// Signed addresses already asked for, by route and viewer, so a switch back within ten
    /// minutes skips the signing round trip (1.4-1.8 s for a Dropbox-held programme, measured).
    @ObservationIgnored private var signed: [String: (url: URL, until: Date)] = [:]
    private static let signedLife: TimeInterval = 10 * 60
    @ObservationIgnored private var offAirWatch: Task<Void, Never>?
    /// Waits for the slot on air to end, then hands over to the next strip, as the website's
    /// once-a-minute tuneToNow does. Without it a file that runs past its slot kept the old
    /// show on screen, and the old "now" in the overlay, until the file ended.
    @ObservationIgnored private var slotWatch: Task<Void, Never>?
    /// The next programme of the slot, cued on the player behind (ProgrammeCue), and the tuning
    /// it was cued under; the watch that cues it once the file on screen is near its end.
    @ObservationIgnored private var cue: (air: OnAir, generation: Int)?
    @ObservationIgnored private var cueWatch: Task<Void, Never>?
    /// False while the picture-in-picture window carries the player on screen: a handover then
    /// stays on that player, as before, and nothing is cued.
    @ObservationIgnored var cuesNext = true {
        didSet {
            if !cuesNext { dropCue() }
            else if case .onAir(let air) = phase, cueWatch == nil { watchForCue(air, generation: generation) }
        }
    }
    /// A refused signing asked again (Refusal, 2026-11-09): how many times in a row on this
    /// channel, the timer, and when the month was last read again because of one.
    @ObservationIgnored private var refusals = 0
    @ObservationIgnored private var refusedChannel: Int?
    @ObservationIgnored private var refusalWatch: Task<Void, Never>?
    @ObservationIgnored private var rereadAt = Date.distantPast
    private unowned let auth: AuthStore
    private let urlSession: URLSession

    private struct Reply {
        let data: Data
        let status: Int
        /// The ETag of a body that came from the network, to keep it on the device by.
        var etag: String? = nil
        /// The body is the copy kept on the device, answered by a 304.
        var fromCache = false
        /// The preview password it was asked for with, nil for an answer anyone gets: a body one
        /// opened is kept only while that is held.
        var password: String? = nil
    }

    init(auth: AuthStore) {
        self.auth = auth
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 25
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpAdditionalHeaders = ["User-Agent": KJConfig.userAgent]
        urlSession = URLSession(configuration: config)
    }

    // MARK: - What the schedule says

    /// The channels to list, from the schedule; none before a schedule is held.
    var channelNumbers: [Int] {
        programming.map(StationClock.channelNumbers) ?? []
    }

    /// The channel Channel Up (`step` 1) or Channel Down (-1) goes to from the one tuned.
    func channel(step: Int) -> Int {
        programming.map { StationClock.channel($0, from: channelNumber, step: step) } ?? channelNumber
    }

    func channelName(_ number: Int) -> String {
        programming?._meta.channels.first(where: { $0.number == number })?.name ?? "Channel \(number)"
    }

    /// The channel's own line from the schedule.
    func channelLine(_ number: Int) -> String? {
        programming?._meta.channels.first(where: { $0.number == number })?.line
    }

    /// True only in a DEBUG build handed a schedule file by a UI test: the player opens without
    /// an account and draws its overlay over no picture.
    var isScheduleFile: Bool {
        #if DEBUG
        return UserDefaults.standard.string(forKey: "kjschedulefile") != nil
        #else
        return false
        #endif
    }

    /// The guide's kicker: "Khajistan Transmission · 1,240 programmes · 610 hours". The station's
    /// counts moved here from the page the tab no longer shows (owner, 2026-11-28; Fable's advice:
    /// no channel count, the guide's rows show the channels).
    var stationLine: String {
        var parts = ["Khajistan Transmission"]
        if let count = programmeCount { parts.append("\(count.formatted()) \(count == 1 ? "programme" : "programmes")") }
        if let hours = programmeHours { parts.append("\(hours.formatted()) \(hours == 1 ? "hour" : "hours")") }
        return parts.joined(separator: " \u{00B7} ")
    }

    var programmeCount: Int? {
        programming?.programme_order.count
    }

    /// Whole hours of footage in the month's programmes, from each one's own length (owner,
    /// 2026-11-27: "why is it not showing hours of footage on the transmission").
    var programmeHours: Int? {
        programming.flatMap { p in
            Int(exactly: (p.programmes.values.reduce(0) { $0 + ($1.seconds ?? ($1.nominal_minutes ?? 0) * 60) } / 3600).rounded(.down))
        }
    }

    /// What the clock puts on a channel at a moment. Nil when nothing is on it, or no schedule is held.
    func nowOn(channel: Int, at date: Date) -> OnAir? {
        guard let p = programming else { return nil }
        return StationClock.onAir(p, channel: channel, at: date)
    }

    /// The strips after `date` on a channel, soonest first: what is up next, and after it.
    func upcoming(channel: Int, at date: Date, count: Int = 3) -> [ScheduleStrip] {
        guard let p = programming, let id = StationClock.channelId(p, number: channel) else { return [] }
        return StationClock.upcoming(p, channelId: id, at: date, count: count)
    }

    /// What a channel airs from `from` to `to`, programme by programme, for the guide's time grid,
    /// across the month held and the next one when it is held too. Empty when no schedule is held.
    func timeline(channel: Int, from: Date, to: Date) -> [GuideSlot] {
        StationClock.timeline(guideMonths, channel: channel, from: from, to: to)
    }

    /// Which months the guide reads, by their ends: it changes when a month is brought in or the
    /// month turns, and the guide reads its rows again.
    var guideMonthsKey: [Date] { guideMonths.compactMap(StationClock.monthEnd) }

    /// The schedule files the guide reads, in order: the month held, and the next when it is held
    /// too. Value types, so the guide can read them off the main thread.
    var guideMonths: [Programming] {
        guard let p = programming else { return [] }
        let next = nextProgramming.flatMap { n in StationClock.monthEnd(n) != StationClock.monthEnd(p) ? n : nil }
        return [p] + (next.map { [$0] } ?? [])
    }

    /// Fetches the month after the one held when the guide reads to `until` past its end, so the
    /// hours after midnight on the 1st read what airs; also the month the clock has turned into
    /// while the month before is still held. One fetch at a time: a second call waits for it. A
    /// month not published yet, or any failure, leaves nothing, and the guide asks again on its
    /// next half-minute tick. Returns true when it brought one in.
    func loadNextMonth(until: Date) async -> Bool {
        guard let key = StationClock.monthToFetch(held: programming, next: nextProgramming, until: until) else { return false }
        if let held = nextMonthLoad, held.month == key { return await held.task.value }
        let task = Task { [self] in await fetchNextMonth(key) }
        nextMonthLoad = (key, task)
        let brought = await task.value
        if nextMonthLoad?.month == key { nextMonthLoad = nil }
        return brought
    }

    private func fetchNextMonth(_ key: String) async -> Bool {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "kjschedulefile") != nil { return false }
        #endif
        let epoch = nextEpoch
        let url = Transmission.scheduleURL(month: key)
        guard var reply = try? await send(URLRequest(url: url)) else { return false }
        var used: String?
        if reply.status == 401, let password = auth.previewPassword {
            used = password
            var request = URLRequest(url: url)
            request.setValue(Transmission.basicAuthorization(user: KJConfig.previewUser, password: password),
                             forHTTPHeaderField: "Authorization")
            guard let again = try? await send(request) else { return false }
            reply = again
        }
        guard reply.status == 200 else { return false }
        let body = reply.data
        guard let decoded = try? await Task.detached(priority: .userInitiated, operation: {
            try JSONDecoder().decode(Programming.self, from: body)
        }).value, StationClock.stationMonth(StationClock.monthEnd(decoded)?.addingTimeInterval(-1) ?? .distantPast) == key,
              epoch == nextEpoch, used == nil || used == auth.previewPassword else { return false }
        nextProgramming = decoded
        nextGatedBy = used
        nextFetchedAt = ProcessInfo.processInfo.systemUptime
        return true
    }

    /// When the channel is next on air, for the moment nothing is: "13:03 PKT", with the day once
    /// it is a day or more away (StationClock.returnLabel).
    func returnLabel(channel: Int, at date: Date) -> String? {
        guard let p = programming, let id = StationClock.channelId(p, number: channel) else { return nil }
        return StationClock.returnLabel(p, channelId: id, at: date)
    }

    /// The strip a dark channel comes back with, for its show's name beside returnLabel.
    func returnStrip(channel: Int, at date: Date) -> ScheduleStrip? {
        guard let p = programming, let id = StationClock.channelId(p, number: channel) else { return nil }
        return StationClock.returnStrip(p, channelId: id, at: date)
    }

    // MARK: - Loading the month

    /// Brings in the schedule for the current station month. One already held for this month is
    /// not downloaded again, so coming back to the page, signing in or trying again costs nothing.
    /// A second call while a fetch is in flight waits for that fetch.
    func loadSchedule() async {
        // The month is picked by the station clock, so wait for the server's time first. AppModel
        // starts that reading at launch, so this usually returns at once; at most 1.5 s.
        await ServerClock.sync(clockFile: Self.clockFile)
        let monthKey = StationClock.stationMonth(Self.now())
        // A schedule held for this month is fetched again once it is `scheduleMaxAge` old, so a
        // channel added on the site reaches a set that was never closed (owner, 2026-11-09: "i dont
        // see new channels on my apple tv"). The held one stays on screen while it is fetched.
        var heldReady = schedule == .ready && month == monthKey
        if heldReady, let at = fetchedAt, ProcessInfo.processInfo.systemUptime - at < Self.scheduleMaxAge { return }
        if let held = scheduleLoad, held.month == monthKey {
            await held.task.value
            return
        }
        // The month the clock has turned into was fetched for the guide already: it is taken as the
        // month held rather than downloaded again.
        if !heldReady, let next = nextProgramming,
           StationClock.monthEnd(next).map({ StationClock.stationMonth($0.addingTimeInterval(-1)) }) == monthKey {
            scheduleGeneration += 1
            programming = next
            gatedBy = nextGatedBy
            nextProgramming = nil
            month = monthKey
            schedule = .ready
            // Its own age: fetched up to a day before, it is refreshed as any held month is,
            // before this load returns, so the first tune after midnight reads today's lineup.
            // It stays on screen meanwhile, and stays if the refresh fails.
            fetchedAt = nextFetchedAt ?? 0
            refreshing = false
            if ProcessInfo.processInfo.systemUptime - (fetchedAt ?? 0) < Self.scheduleMaxAge { return }
            heldReady = true
        }
        scheduleGeneration += 1
        let gen = scheduleGeneration
        // A schedule held for the month that has just ended stays in place until the new one
        // lands: a programme that finishes in the meantime still has a roster to walk.
        refreshing = heldReady
        if !heldReady { schedule = .loading }
        let task = Task { [self] in
            await fetchSchedule(month: monthKey, generation: gen)
            if scheduleGeneration == gen { scheduleLoad = nil }
        }
        scheduleLoad = (monthKey, task)
        await task.value
    }

    private func fetchSchedule(month monthKey: String, generation gen: Int, useKept: Bool = true) async {
        let url = Transmission.scheduleURL(month: monthKey)
        var reply: Reply
        #if DEBUG
        // UI tests hand the app a schedule file on disk, so the station page and the player's
        // now and next can be photographed without the preview password or an account.
        if let path = UserDefaults.standard.string(forKey: "kjschedulefile"),
           let data = FileManager.default.contents(atPath: path) {
            await apply(Reply(data: data, status: 200), month: monthKey, generation: gen)
            return
        }
        #endif
        let cache = ScheduleCache.shared
        let held = useKept ? await Task.detached(priority: .userInitiated) { cache.etag(month: monthKey) }.value : nil
        func request(authorization: String?, ifNoneMatch: String?) -> URLRequest {
            var request = URLRequest(url: url)
            if let ifNoneMatch { request.setValue(ifNoneMatch, forHTTPHeaderField: "If-None-Match") }
            if let authorization { request.setValue(authorization, forHTTPHeaderField: "Authorization") }
            return request
        }
        do {
            // Without the preview password first: after the launch switch the schedule is
            // public, and a stored password that no longer matches must not stand in the way.
            var authorization: String?, used: String?
            reply = try await send(request(authorization: nil, ifNoneMatch: held))
            if reply.status == 401, let password = auth.previewPassword {
                guard gen == scheduleGeneration else { return }
                used = password
                authorization = Transmission.basicAuthorization(user: KJConfig.previewUser, password: password)
                reply = try await send(request(authorization: authorization, ifNoneMatch: held))
                reply.password = used
            }
            if reply.status == 304 {
                guard gen == scheduleGeneration else { return }
                // Unchanged, and this month's schedule is already on screen: it stays, with no
                // 8.8 MB read and decode every half hour.
                if programming != nil, month == monthKey, schedule == .ready {
                    fetchedAt = ProcessInfo.processInfo.systemUptime
                    refreshing = false
                    gatedBy = used
                    return
                }
                // Unchanged: the copy on the device is the schedule. Purged since? Fetch it whole.
                if let data = await Task.detached(priority: .userInitiated, operation: { cache.data(month: monthKey) }).value {
                    reply = Reply(data: data, status: 200, fromCache: true, password: used)
                } else {
                    guard gen == scheduleGeneration else { return }
                    reply = try await send(request(authorization: authorization, ifNoneMatch: nil))
                    reply.password = used
                }
            }
        } catch {
            guard gen == scheduleGeneration else { return }
            dropSchedule(.failed(error.localizedDescription))
            return
        }
        guard gen == scheduleGeneration else { return }
        await apply(reply, month: monthKey, generation: gen)
    }

    private func apply(_ reply: Reply, month monthKey: String, generation gen: Int) async {
        // Asked for with a password changed since: asked again with the one held now.
        if let used = reply.password, used != auth.previewPassword {
            await fetchSchedule(month: monthKey, generation: gen)
            return
        }
        switch reply.status {
        case 200:
            break
        case 401:
            dropSchedule(.needsPreviewPassword(auth.previewPassword == nil ? nil : "That password did not open the schedule."), refused: true)
            return
        case 404:
            dropSchedule(.noSchedule, refused: true)
            return
        default:
            dropSchedule(.failed("The schedule returned HTTP \(reply.status)."))
            return
        }
        let body = reply.data
        let decoded: Programming
        do {
            decoded = try await Task.detached(priority: .userInitiated) {
                try JSONDecoder().decode(Programming.self, from: body)
            }.value
        } catch {
            guard gen == scheduleGeneration else { return }
            if reply.fromCache {
                // The kept copy will not decode (an older app's file, say): drop it, or every
                // later load is answered 304 and reads it again. Fetched whole once more, with no
                // If-None-Match whatever is still on disk, so it cannot come back here.
                await Task.detached(priority: .userInitiated) { ScheduleCache.shared.clear() }.value
                guard gen == scheduleGeneration else { return }
                await fetchSchedule(month: monthKey, generation: gen, useKept: false)
                return
            }
            dropSchedule(.failed("The schedule could not be read."))
            return
        }
        guard gen == scheduleGeneration else { return }
        if let used = reply.password, used != auth.previewPassword {   // changed while it decoded
            await fetchSchedule(month: monthKey, generation: gen)
            return
        }
        // Kept only once it has decoded, so a broken file is never the one sent back as current.
        // A password cleared while this fetch was in flight: its body is not put back on disk.
        if let etag = reply.etag, reply.password == nil || auth.previewPassword != nil {
            let revision = accessRevision
            Task { [weak self] in
                await Task.detached(priority: .utility) { ScheduleCache.shared.store(body, etag: etag, month: monthKey) }.value
                // The password was cleared while the write ran, and its clear may have gone first.
                guard let self, self.accessRevision != revision, self.auth.previewPassword == nil else { return }
                await Task.detached(priority: .utility) { ScheduleCache.shared.clear() }.value
            }
        }
        programming = decoded
        gatedBy = reply.password
        scheduleRevision += 1
        // The month after, fetched for the guide, is this month now: one copy is held, not two.
        if let next = nextProgramming, let nextEnd = StationClock.monthEnd(next),
           let end = StationClock.monthEnd(decoded), nextEnd <= end { nextProgramming = nil }
        month = monthKey
        schedule = .ready
        fetchedAt = ProcessInfo.processInfo.systemUptime
        refreshing = false
    }

    /// A fetch that ended without a schedule: nothing is held, and the page says why.
    private func dropSchedule(_ state: ScheduleState, refused: Bool = false) {
        // A failed refresh keeps the schedule already on screen; it is tried again next time.
        // An answer that withdraws it (401, 404) does not: the month held is not served on.
        if refreshing, programming != nil, !refused { refreshing = false; return }
        refreshing = false
        programming = nil
        // The month after goes too: a set the server refused must not take it as the month held at
        // the turn without asking.
        nextProgramming = nil
        nextEpoch += 1
        month = nil
        schedule = state
    }

    /// The preview password was changed or cleared: a month it opened goes with it, and the month
    /// after, and is asked for again at once. A month anyone can read stays.
    private func dropGatedSchedule() {
        if nextProgramming != nil, let nextGatedBy, nextGatedBy != auth.previewPassword { nextProgramming = nil }
        guard programming != nil, let gatedBy, gatedBy != auth.previewPassword else { return }
        dropSchedule(.idle, refused: true)
        Task { await loadSchedule() }
    }

    // MARK: - Tuning

    /// Joins a channel where the clock says it has got to. The schedule is fetched first when it
    /// is not held for the current station month, so a month that has turned is picked up here.
    /// Needing a sign-in and failing are phases the player shows, not errors.
    func tune(channel: Int) async {
        refusals = 0
        await tune(channel: channel, keepingRefusals: true)
    }

    /// `tune(channel:)` without starting the refusal count over: the retry after a refusal.
    private func tune(channel: Int, keepingRefusals: Bool) async {
        channelNumber = channel
        let gen = beginTune()
        player.stop()
        incoming.stop()
        phase = .tuning
        await loadSchedule()
        guard gen == generation else { return }
        guard schedule == .ready else {
            phase = .failed("The schedule has not loaded.")
            return
        }
        await tune(generation: gen)
    }

    /// Channel Up (`step` 1) or Channel Down (-1), round the dial.
    func switchChannel(step: Int) async {
        await loadSchedule()
        await tune(channel: channel(step: step))
    }

    /// Starts the channel `step` places on (Channel Up 1, Channel Down -1) on the player behind
    /// the one on screen, silent, leaving the programme on screen, the phase and the channel
    /// number as they are. Nil when that channel is off air, has no playable source, or needs a sign-in: the caller tunes it the
    /// ordinary way and the phase says why.
    func switchBehind(step: Int) async -> PendingSwitch? {
        await loadSchedule()
        return await switchBehind(to: channel(step: step))
    }

    /// `switchBehind(step:)` for a channel chosen by number, as the guide chooses one.
    func switchBehind(to target: Int) async -> PendingSwitch? {
        await loadSchedule()
        guard schedule == .ready, let p = programming,
              let air = StationClock.onAir(p, channel: target, at: Self.now()),
              let playURL = air.programme?.play_url, let route = Transmission.route(for: playURL) else { return nil }
        let gen = generation
        // Quiet: a refusal here is for a channel not on screen. The phase and the retry belong to the
        // channel in front; the caller tunes this one the ordinary way, and that says why.
        guard let url = await carrier(for: route, generation: gen, quiet: true), gen == generation else { return nil }
        let next = incoming
        cue = nil
        cueWatch?.cancel()
        cueWatch = nil
        next.stop()
        next.holdsSound = true
        next.attach(url: url, seekTo: air.seekTo, title: nowPlayingTitle(air), subtitle: air.show?.name,
                    listen: Self.dancerMayListen(air, channel: target), fadeOut: HandoverFade.fadeOut(air),
                    endTail: ProgrammeEnd.tail(air), cross: HandoverFade.crossfade(air))
        return PendingSwitch(channel: target, air: air, generation: gen)
    }

    /// The cut: the channel tuned behind comes on screen, the old one stops, and the new one's
    /// sound comes up. A tune or a stop since `switchBehind` has made the pending switch stale.
    func commitSwitch(_ pending: PendingSwitch) {
        guard pending.generation == generation else { return }
        let gen = beginTune()
        let old = player
        aIsFront.toggle()
        channelNumber = pending.channel
        old.onEnded = nil
        old.stop()
        player.mayCross = { [weak self] in self?.crossesNow() ?? false }
        player.onEnded = { [weak self] in
            Task { @MainActor in
                await self?.handover()
            }
        }
        player.releaseSound()
        phase = .onAir(pending.air)
        watchSlotEnd(pending.air, generation: gen)
        watchForCue(pending.air, generation: gen)
        warmNeighbours()
    }

    /// Resuming a paused transmission is joining it again, not continuing from where it paused.
    /// The site's clock file, whose `Date` header is the station's time (ServerClock).
    static let clockFile = KJConfig.site.appending(path: "scripts/kj-station-clock.js")

    /// Back on the screen: read the server again, and rejoin only if the clock moved by more than
    /// a set that kept playing would notice (20 s, as on the website).
    func resyncClock() async {
        let before = ServerClock.currentSkew
        let started = generation
        let after = await ServerClock.sync(clockFile: Self.clockFile, force: true)
        // A paused programme stays paused (as accessDidChange): only Play starts it again.
        guard abs(after - before) > 20, started == generation, player.state != .paused, case .onAir = phase else { return }
        await rejoinLive()
    }

    func rejoinLive() async {
        // A retry asks for a fresh address: the held one may be the one that failed.
        signed.removeAll()
        refusals = 0
        await tune(channel: channelNumber)
    }

    /// Changes only when account or preview access is invalidated, not at programme handovers.
    private(set) var accessRevision = 0

    func accessDidChange() {
        let watching = phase != .idle
        accessRevision += 1
        signed.removeAll()
        stop()
        // A schedule a cleared preview password opened is not kept on the device without it.
        if auth.previewPassword == nil {
            Task.detached(priority: .utility) { ScheduleCache.shared.clear() }
        }
        dropGatedSchedule()
        // A refused refresh clears the session from inside `carrier`, whose answer the
        // generation bump above then drops: say so here, or the screen waits on a loader.
        if watching, auth.session == nil { phase = .needsSignIn }
    }

    func stop() {
        _ = beginTune()
        // An idle controller has already released its item; stopping it again would clear
        // the shared Now Playing metadata owned by a public Receiver playing elsewhere.
        if playerA.state != .idle { playerA.stop() }
        if playerB.state != .idle { playerB.stop() }
        phase = .idle
    }

    private func tune(generation gen: Int) async {
        guard let p = programming else {
            phase = .failed("The schedule has not loaded.")
            return
        }
        let now = Self.now()
        guard let air = StationClock.onAir(p, channel: channelNumber, at: now) else {
            goOffAir(p, channelId: StationClock.channelId(p, number: channelNumber), at: now, generation: gen)
            return
        }
        await play(air, generation: gen)
    }

    /// `handover` is true only when the programme before it on this channel has just ended: the
    /// sound then comes up as HandoverFade says, and a tune-in keeps the player's own ramp.
    private func play(_ air: OnAir, generation gen: Int, handover: Bool = false) async {
        #if DEBUG
        // With a schedule file there is no account: the overlay is drawn over no picture.
        // `-kjtransmissionpicture YES` plays the UI tests' own video file (Fixtures/recorded/media)
        // as the programme, so a test can photograph a moving picture, in the guide's window too.
        if isScheduleFile {
            if UserDefaults.standard.bool(forKey: "kjtransmissionpicture"),
               let file = try? KJFixtureProtocol.mediaURL(for: "tv") {
                player.attach(url: file, seekTo: 0, title: nowPlayingTitle(air), subtitle: air.show?.name)
            }
            phase = .onAir(air)
            watchSlotEnd(air, generation: gen)
            return
        }
        #endif
        guard let playURL = air.programme?.play_url, let route = Transmission.route(for: playURL) else {
            phase = .failed("This programme has no playable source.")
            return
        }
        guard let url = await carrier(for: route, generation: gen) else { return }
        // Not over a Pause pressed at a handover while the address was asked for.
        guard gen == generation, player.state != .paused else { return }
        player.mayCross = { [weak self] in self?.crossesNow() ?? false }
        player.onEnded = { [weak self] in
            Task { @MainActor in
                await self?.handover()
            }
        }
        player.attach(url: url, seekTo: air.seekTo, title: nowPlayingTitle(air), subtitle: air.show?.name,
                      listen: Self.dancerMayListen(air, channel: channelNumber),
                      fadeOut: HandoverFade.fadeOut(air), fadeInOver: HandoverFade.fadeIn(air, handover: handover),
                      endTail: ProgrammeEnd.tail(air), cross: HandoverFade.crossfade(air))
        phase = .onAir(air)
        watchSlotEnd(air, generation: gen)
        watchForCue(air, generation: gen)
        warmNeighbours()
    }

    /// Signs the programmes on the channels either side of this one in the background, so
    /// Channel Up or Down starts with its address in hand. One after the other, so two warms
    /// never refresh the same expired token at once.
    func warmNeighbours() {
        let targets = [channel(step: 1), channel(step: -1)].reduce(into: [Int]()) { list, n in
            if n != channelNumber, !list.contains(n) { list.append(n) }
        }
        Task {
            for target in targets { await warm(channel: target) }
        }
    }

    /// Signs one channel's programme. Quiet: a failure here changes nothing on screen.
    private func warm(channel target: Int) async {
        let access = accessRevision
        guard schedule == .ready, let p = programming,
              let air = StationClock.onAir(p, channel: target, at: Self.now()),
              let playURL = air.programme?.play_url, let route = Transmission.route(for: playURL) else { return }
        if case .direct = route { return }
        _ = await signQuietly(route)
    }

    /// The address for a route, signed or held, or nil. Quiet: a failure here changes nothing on
    /// screen, and the tuning that needs the address later asks the ordinary way.
    private func signQuietly(_ route: PlayRoute) async -> URL? {
        if case .direct(let url) = route { return url }
        let access = accessRevision
        guard let token = try? await auth.validAccessToken(), access == accessRevision,
              let viewer = auth.session?.userId else { return nil }
        let key = "\(route)|\(viewer)"
        if let held = signed[key], held.until > Date() { return held.url }
        guard let request = Transmission.request(for: route, accessToken: token),
              let reply = try? await send(request, refusingRedirects: true), reply.status == 200,
              let url = try? Transmission.carrier(from: reply.data, route: route),
              access == accessRevision, auth.session?.userId == viewer else { return nil }
        signed[key] = (url, Date().addingTimeInterval(Self.signedLife))
        return url
    }

    /// The file ended: the next programme of the same channel starts at its own beginning,
    /// as it does on air. With nothing following, the channel is off air until it returns.
    func handover() async {
        // A paused programme stays paused past its end (as resyncClock): Play joins the channel live.
        guard player.state != .paused, case .onAir(let current) = phase else { return }
        // A channel change tuning behind wins: its cut comes when it plays or its bird has gone, and
        // a handover here would drop the change and leave that player streaming, silent.
        guard !incoming.holdsSound || incoming.cued else { return }
        // The month was withdrawn under the programme (dropSchedule): tuning asks again and says why.
        guard let p = programming else {
            await tune(channel: channelNumber)
            return
        }
        let now = Self.now()
        if let month, month != StationClock.stationMonth(now) {
            await tune(channel: channelNumber)
            return
        }
        // The last file of the month ending on time: what follows is in next month's schedule.
        // Wait for the turn (under handoverLead), then tune, which loads it. Asking this month's
        // file played the strip's own opener out on iPhone.
        if let wait = StationClock.monthHandoverWait(after: current, at: now) {
            let gen = generation
            try? await Task.sleep(for: .seconds(wait + 0.05))   // a hair past the turn
            guard gen == generation, player.state != .paused, case .onAir = phase else { return }
            await tune(channel: channelNumber)
            return
        }
        let held = cue
        cue = nil
        let before = generation
        let gen = beginTune()
        if let next = StationClock.following(current, in: p, at: now) {
            if let held, cuesNext, ProgrammeCue.takes(cued: held.air, cuedGeneration: held.generation, next: next,
                                                      generation: before, ready: incoming.cued && incoming.cueReady) {
                cut(to: next, generation: gen)
                return
            }
            if held != nil, incoming.state != .idle { incoming.stop() }
            // A crossfade: the file on screen plays on under the next, which starts on the other
            // player. Whatever that one holds (a channel change tuning behind, still silent) goes.
            if player.releasing {
                if incoming.state != .idle { incoming.stop() }
                swapLettingGo()
            }
            player.state = .tuning
            await play(next, generation: gen, handover: true)
        } else {
            if held != nil, incoming.state != .idle { incoming.stop() }
            goOffAir(p, channelId: current.channelId, at: now, generation: gen)
        }
    }

    /// Once the file on screen has `ProgrammeCue.lead` seconds left, cues the slot's next
    /// programme on the player behind. A tune, a handover or a stop ends the watch.
    private func watchForCue(_ air: OnAir, generation gen: Int) {
        cueWatch?.cancel()
        guard cuesNext, ProgrammeCue.cues(air), let p = programming else { return }
        cueWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled, gen == self.generation else { return }
                guard self.player.state == .playing, let item = self.player.player.currentItem,
                      ProgrammeCue.due(duration: ProgrammeEnd.length(duration: item.duration.seconds, tail: ProgrammeEnd.tail(air)),
                                       at: item.currentTime().seconds) else { continue }
                await self.cueNext(after: air, in: p, generation: gen)
                return
            }
        }
    }

    private func cueNext(after air: OnAir, in p: Programming, generation gen: Int) async {
        guard let next = StationClock.following(air, in: p, at: Self.now()), next.slot == air.slot,
              let playURL = next.programme?.play_url, let route = Transmission.route(for: playURL),
              let url = await signQuietly(route), gen == generation, cuesNext else { return }
        let behind = incoming
        // A channel change may be tuning behind (switchBehind, during the signing above): it wins.
        guard behind.state == .idle || behind.cued else { return }
        if behind.state != .idle { behind.stop() }
        behind.holdsSound = true
        // A cue is only ever the programme after this one: it comes on at a handover.
        behind.attach(url: url, seekTo: next.seekTo, title: nowPlayingTitle(next), subtitle: next.show?.name,
                      listen: Self.dancerMayListen(next, channel: channelNumber), cue: true,
                      fadeOut: HandoverFade.fadeOut(next), fadeInOver: HandoverFade.fadeIn(next, handover: true),
                      endTail: ProgrammeEnd.tail(next), cross: HandoverFade.crossfade(next))
        cue = (next, gen)
    }

    /// Ends a cue and the watch for one. The player behind stops only if it holds the cue: a
    /// channel change may be tuning there.
    private func dropCue() {
        cueWatch?.cancel()
        cueWatch = nil
        if cue != nil, incoming.cued { incoming.stop() }
        cue = nil
    }

    /// The cut to the programme cued behind: it comes on screen and plays, the old one stops.
    private func cut(to next: OnAir, generation gen: Int) {
        if player.releasing {
            swapLettingGo()
        } else {
            let old = player
            aIsFront.toggle()
            old.onEnded = nil
            old.stop()
        }
        player.mayCross = { [weak self] in self?.crossesNow() ?? false }
        player.onEnded = { [weak self] in
            Task { @MainActor in
                await self?.handover()
            }
        }
        player.go()
        phase = .onAir(next)
        watchSlotEnd(next, generation: gen)
        watchForCue(next, generation: gen)
    }

    /// The crossfade's swap: the player on screen, playing out its fade (`releasing`), goes behind
    /// and keeps sounding while the programme in front is heard; the next plays on the other one.
    private func swapLettingGo() {
        let old = player
        aIsFront.toggle()
        old.onEnded = nil
        old.playsOutWhile = { [weak self] in
            guard let self else { return false }
            return self.player.state == .playing || self.player.state == .tuning
        }
    }

    /// Whether the file on screen reaches its crossing point within `seconds` (or is past it).
    private func crossesBefore(_ air: OnAir, within seconds: Double) -> Bool {
        guard let cross = HandoverFade.crossfade(air), let item = player.player.currentItem else { return false }
        return HandoverFade.crossesBefore(at: item.currentTime().seconds, duration: item.duration.seconds,
                                          tail: ProgrammeEnd.tail(air) ?? 0, cross: cross, within: seconds)
    }

    /// Whether the file on screen's crossing will be taken, asked of the clock at the moment the
    /// player will reach it: a strip's last programme is still on the clock seconds before.
    private func crossingWillBeTaken(_ air: OnAir) -> Bool {
        guard let p = programming, let cross = HandoverFade.crossfade(air), let item = player.player.currentItem else { return false }
        let left = item.duration.seconds - (ProgrammeEnd.tail(air) ?? 0) - cross - item.currentTime().seconds
        return StationClock.crossingTaken(p, from: air, at: Self.now().addingTimeInterval(left.isFinite ? max(0, left) : 0))
    }

    /// A channel change ends a file still playing out its crossfade at once, before the fade-out
    /// of the programme in front.
    func stopOutgoing() {
        if incoming.releasing { incoming.stop() }
    }

    /// Sleeps until the slot `air` belongs to has ended, then hands over. A handover, a tune or
    /// a stop in the meantime replaces this watch.
    private func watchSlotEnd(_ air: OnAir, generation gen: Int) {
        slotWatch?.cancel()
        guard let left = StationClock.secondsLeft(in: air, at: Self.now()) else { return }
        // A soundtrack still in its music at the strip's end (a player that fell behind the clock)
        // fades out over the last seconds before it: the handover is at the same second either way.
        // A second past the end, so the clock has the next strip by the time it is asked. Both
        // waits run to fixed instants, so a watch that wakes late (the app was suspended) still
        // hands over at once, as it did with one wait.
        let due = Double(left + 1)
        let lead = min(HandoverFade.defaultSeconds, due)
        let handoverAt = ContinuousClock.now + .seconds(due)
        slotWatch = Task { [weak self] in
            try? await Task.sleep(until: handoverAt - .seconds(lead))
            guard let self, !Task.isCancelled, gen == self.generation,
                  case .onAir(let fading) = self.phase, fading.slot == air.slot, fading.date == air.date else { return }
            // Not a soundtrack whose own crossing point comes first and will be taken: the crossing
            // fades it. One the roster end will refuse (crossesNow) fades here like any other.
            let remaining = (handoverAt - ContinuousClock.now) / .seconds(1)
            if HandoverFade.fades(fading), self.player.state == .playing,
               !(self.crossesBefore(fading, within: remaining) && self.crossingWillBeTaken(fading)) {
                // A watch that woke late fades over what is left, not the whole lead.
                self.player.fadeToHandover(over: max(0.05, min(lead, remaining)))
            }
            try? await Task.sleep(until: handoverAt)
            guard !Task.isCancelled, gen == self.generation,
                  case .onAir(let current) = self.phase, current.slot == air.slot, current.date == air.date else { return }
            // A task of its own: the handover replaces this watch, and a cancelled task cannot
            // finish the network calls tuning makes.
            Task { await self.handover() }
        }
    }

    /// Whether the programme on air may start the next one under it at its crossing point. Not
    /// where the roster is spent and the clock still has this programme on air (or nothing):
    /// handing over there would start the strip's first programme again, so it fades out alone
    /// and hands over at its end, as the site's crossfadeHandover does.
    private func crossesNow() -> Bool {
        guard case .onAir(let air) = phase, let p = programming else { return false }
        return StationClock.crossingTaken(p, from: air, at: Self.now())
    }

    // MARK: - Off air

    private func goOffAir(_ p: Programming, channelId: String?, at date: Date, generation gen: Int) {
        player.stop()
        let returns = channelId.flatMap { StationClock.returnLabel(p, channelId: $0, at: date) }
        phase = .offAir(channelName: channelName(channelNumber), returns: returns)
        watchForReturn(generation: gen)
    }

    /// Off air is a state the channel leaves by itself: the clock is looked at every fifteen
    /// seconds and the channel is tuned again the moment something is on it, or the month has
    /// turned and a new schedule is due, or no schedule is held any more.
    private func watchForReturn(generation gen: Int) {
        offAirWatch?.cancel()
        offAirWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard let self, !Task.isCancelled, gen == self.generation, case .offAir = self.phase else { return }
                let now = Self.now()
                let due: Bool
                if let p = self.programming, StationClock.stationMonth(now) == self.month {
                    due = StationClock.onAir(p, channel: self.channelNumber, at: now) != nil
                } else {
                    due = true
                }
                if due {
                    // A task of its own: tuning cancels this watcher, and a cancelled task
                    // cannot finish the network calls tuning makes.
                    Task { await self.tune(channel: self.channelNumber) }
                    return
                }
            }
        }
    }

    // MARK: - Helpers

    private func beginTune() -> Int {
        generation += 1
        offAirWatch?.cancel()
        offAirWatch = nil
        slotWatch?.cancel()
        slotWatch = nil
        cueWatch?.cancel()
        cueWatch = nil
        cue = nil
        refusalWatch?.cancel()
        refusalWatch = nil
        return generation
    }

    private func send(_ request: URLRequest, refusingRedirects: Bool = false) async throws -> Reply {
        let (data, response) = try await SupabaseRoute.data(for: request, session: urlSession, delegate: refusingRedirects ? RefuseRedirects() : nil)
        let http = response as? HTTPURLResponse
        return Reply(data: data, status: http?.statusCode ?? 0,
                     etag: http?.statusCode == 200 ? http?.value(forHTTPHeaderField: "ETag") : nil)
    }

    /// The URL to play for a route, or nil once the phase has been set to say why not. As in the
    /// website's resolve(), every route needs a signed-in session, a plain file included, and an
    /// answer is used only if the same viewer is still signed in when it arrives.
    private func carrier(for route: PlayRoute, generation gen: Int, quiet: Bool = false) async -> URL? {
        let token: String
        do {
            token = try await auth.validAccessToken()
        } catch {
            guard gen == generation, !quiet else { return nil }
            // No session, or one the server refused, is a sign-in; a network failure is not.
            phase = error is AuthError ? .needsSignIn : .failed(error.localizedDescription)
            return nil
        }
        guard gen == generation else { return nil }
        let viewer = auth.session?.userId
        if case .direct(let url) = route { return url }
        if let viewer, let held = signed["\(route)|\(viewer)"], held.until > Date() {
            #if DEBUG
            print("KJTUNE carrier held")
            #endif
            return held.url
        }
        guard let request = Transmission.request(for: route, accessToken: token) else {
            if !quiet { phase = .failed("This programme has no playable source.") }
            return nil
        }
        let reply: Reply
        #if DEBUG
        let signStart = ContinuousClock.now
        defer { print("KJTUNE sign took=\(ContinuousClock.now - signStart)") }
        #endif
        do {
            // A signer that redirects is refused, as the website's fetch does with redirect: 'error'.
            reply = try await send(request, refusingRedirects: true)
        } catch {
            if gen == generation, !Task.isCancelled, !quiet { refused(status: 0, reason: nil, generation: gen) }
            return nil
        }
        guard gen == generation else { return nil }
        if reply.status == 401 {
            if !quiet { phase = .needsSignIn }
            return nil
        }
        if reply.status != 200 {
            if !quiet { refused(status: reply.status, reason: Refusal.reason(from: reply.data), generation: gen) }
            return nil
        }
        let url: URL
        do {
            url = try Transmission.carrier(from: reply.data, route: route)
        } catch {
            if !quiet { phase = .failed("This transmission is unavailable right now.") }
            return nil
        }
        guard viewer != nil, auth.session?.userId == viewer else {
            if !quiet { phase = .needsSignIn }
            return nil
        }
        #if DEBUG
        print("KJTUNE carrier host=\(url.host ?? "-") ext=\(url.pathExtension)")
        #endif
        if let viewer { signed["\(route)|\(viewer)"] = (url, Date().addingTimeInterval(Self.signedLife)) }
        refusals = 0
        return url
    }

    /// The signer said no. Asked again on Refusal's delays while the viewer stays on this
    /// channel; a 403 "not on air now" means this schedule and the signer's disagree, most often
    /// a month rebuilt while the app was open, so the month is read again first (at most once a
    /// minute) and the channel tuned on it. A tune, a stop or a channel change cancels the wait.
    private func refused(status: Int, reason: String?, generation gen: Int) {
        if refusedChannel != channelNumber { refusals = 0; refusedChannel = channelNumber }
        guard let wait = Refusal.retryIn(status: status, reason: reason, attempt: refusals) else {
            phase = .failed("This transmission is unavailable right now.")
            return
        }
        refusals += 1
        let reread = reason == Refusal.notOnAir && Date().timeIntervalSince(rereadAt) >= 60
        phase = .failed(reread ? "This transmission is unavailable right now. Checking the schedule again."
                               : "This transmission is unavailable right now. Trying again in \(wait) s.")
        refusalWatch?.cancel()
        refusalWatch = Task { [weak self] in
            guard let self else { return }
            var read = false
            if reread {
                self.rereadAt = Date()
                // A failed read must not cost the month already held: loadSchedule drops it on a
                // failure, so it is put back, and the retry waits instead of tuning at once.
                let held = (programming: self.programming, month: self.month)
                self.month = nil
                await self.loadSchedule()
                read = self.schedule == .ready
                // Only a failed fetch is undone. A 401 or 404 is an answer the station page must
                // show, and a tune that started meanwhile owns the schedule from here.
                if !read, !Task.isCancelled, gen == self.generation, case .failed = self.schedule,
                   let programming = held.programming {
                    self.programming = programming
                    self.month = held.month
                    self.schedule = .ready
                }
            }
            if !read { try? await Task.sleep(for: .seconds(wait)) }
            guard !Task.isCancelled, gen == self.generation, case .failed = self.phase else { return }
            // A task of its own: tuning cancels this watch, and a cancelled task cannot finish
            // the network calls tuning makes.
            Task { await self.tune(channel: self.channelNumber, keepingRefusals: true) }
        }
    }

    /// The dancer listens to a programme that is sound with no picture (most of Channel 3, the
    /// music channel) unless it is reverent. The site's house channel is
    /// named by its show (open-frequencies.js houseChannel()), so the show name is what the
    /// reverent rule reads. Whether the samples can be read is the carrier's to say: a Supabase
    /// storage file or a Dropbox link can be tapped, a Cloudflare Stream manifest cannot.
    static func dancerMayListen(_ air: OnAir, channel: Int) -> Bool {
        air.programme?.audio_only == true && !isReverent(air, channel: channel)
    }

    /// The reverent rule for a house channel, read from the show's name (the dancer's and the
    /// visualizer's: a reverent programme plays nature pieces only and never the dancer).
    static func isReverent(_ air: OnAir, channel: Int) -> Bool {
        let name = air.show?.name ?? "Khajistan Transmission \u{00B7} Channel \(channel)"
        return Reverence.isReverent(name: name, nativeName: nil, broadcaster: nil)
    }

    /// Five vinyl transfers carry no title; the show name stands in for it.
    private func nowPlayingTitle(_ air: OnAir) -> String {
        // The standardised name, with its year (owner, 2026-11-20), where the build wrote one.
        let title = air.programme?.display_title ?? air.programme?.title ?? ""
        if !title.isEmpty { return title }
        return air.show?.name ?? "Khajistan Transmission"
    }
}

/// Turns down every redirect, so the 3xx itself comes back as the answer and is not used.
final class RefuseRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
