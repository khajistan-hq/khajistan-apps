import Foundation
import Observation
import UIKit

/// Khajistan Transmission: one station, as many channels as the schedule names (seven since
/// 2026-11-04). A channel is tuned and the clock says what is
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
    /// Two players, as on the Apple TV: at a crossfade the next programme starts on the one behind
    /// while the one in front plays out its fade (HandoverFade). Everything else uses `player`.
    let playerA = PlayerController()
    let playerB = PlayerController()
    private(set) var aIsFront = true
    var player: PlayerController { aIsFront ? playerA : playerB }
    private var behind: PlayerController { aIsFront ? playerB : playerA }

    /// The station month `programming` was fetched for.
    @ObservationIgnored private var month: String?
    /// When `programming` landed, in system uptime, and whether a fetch is refreshing a held one.
    @ObservationIgnored private var fetchedAt: TimeInterval?
    @ObservationIgnored private var refreshing = false
    /// The month held was opened by the preview password.
    @ObservationIgnored private var gated = false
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
    @ObservationIgnored private var offAirWatch: Task<Void, Never>?
    private unowned let auth: AuthStore
    /// The preview password, for the gated files a player reads beside the schedule (songs.json).
    var previewPassword: String? { auth.previewPassword }
    private let urlSession: URLSession

    private struct Reply {
        let data: Data
        let status: Int
        /// The preview password it was asked for with, nil for an answer anyone gets.
        var password: String? = nil
    }

    init(auth: AuthStore) {
        self.auth = auth
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 25
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpAdditionalHeaders = ["User-Agent": KJConfig.userAgent]
        urlSession = URLSession(configuration: config)
        // The lock screen's and the headphones' Play join the channel live, as the button on screen does.
        // Their one button pauses a channel that is still joining, rather than join it again.
        for held in [playerA, playerB] {
            held.playInstead = { [weak self] in self?.playFromRemote() }
            held.isJoining = { [weak self] in self?.isJoining ?? false }
        }
        _ = auth.observeAccess { [weak self] in self?.accessDidChange() }
    }

    /// Sign-out ends the programme at once and asks for a sign-in, as on Apple TV; before this the
    /// programme played on to its next handover. A change of account while a programme is up tunes
    /// the same channel again under the new account. A sign-in while the screen is asking for one
    /// changes nothing here: that screen's own sheet tunes when it closes, and a sign-in made from
    /// another screen must not start a programme nobody asked for. Off air, a failure and idle
    /// are left alone for the same reason.
    func accessDidChange() {
        guard phase != .idle else { return }
        guard auth.session != nil else {
            stop()
            phase = .needsSignIn
            return
        }
        // Only a programme that is up, or on its way up, is tuned again. An Off air or a failed
        // screen left open must not start sound because the viewer signed in on another screen.
        switch phase {
        case .onAir, .tuning: break
        default: return
        }
        // A paused programme stays paused: only Play starts it again, never a sign-in.
        if player.state == .paused { return }
        let channel = channelNumber
        stop()
        // A Stop, a Pause or another channel between now and the task's turn calls the retune off.
        let stopped = generation
        Task { [weak self] in
            guard let self, self.generation == stopped else { return }
            await self.tune(channel: channel)
        }
    }

    // MARK: - What the schedule says

    /// The channel numbers the schedule names, lowest first. Empty until a schedule is held.
    var channelNumbers: [Int] {
        programming.map(StationClock.channelNumbers) ?? []
    }

    /// The channel `step` places on from `number`, round the dial: next from the last is the first.
    /// With no schedule held there is no dial to go round, and `number` stays.
    func channel(from number: Int, step: Int) -> Int {
        guard let p = programming else { return number }
        return StationClock.channel(p, from: number, step: step)
    }

    func channelName(_ number: Int) -> String {
        programming?._meta.channels.first(where: { $0.number == number })?.name ?? "Channel \(number)"
    }

    /// The channel's own line from the schedule.
    func channelLine(_ number: Int) -> String? {
        programming?._meta.channels.first(where: { $0.number == number })?.line
    }

    var programmeCount: Int? {
        programming?.programme_order.count
    }

    /// Whole hours of programming the station clock plays on its own, from every programme's
    /// measured length (owner, 2026-11-19: "total automatic hours of programming"). The website's
    /// landing page reads the same sum out of transmission-summary.json.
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

    /// When the channel is next on air, for the moment nothing is: "13:03 PKT", with the day once
    /// it is a day or more away (StationClock.returnLabel).
    func returnLabel(channel: Int, at date: Date) -> String? {
        guard let p = programming, let id = StationClock.channelId(p, number: channel) else { return nil }
        return StationClock.returnLabel(p, channelId: id, at: date)
    }

    // MARK: - Loading the month

    /// Brings in the schedule for the current station month. One already held for this month is
    /// not downloaded again, so coming back to the page, signing in or trying again costs nothing.
    /// A second call while a fetch is in flight waits for that fetch.
    func loadSchedule() async {
        // The month is picked by the station clock, so wait for the server's time first. AppModel
        // starts that reading at launch, so this usually returns at once; at most 1.5 s.
        await ServerClock.sync(clockFile: Self.clockFile)
        let monthKey = StationClock.stationMonth(ServerClock.now())
        // A schedule held for this month is fetched again once it is `scheduleMaxAge` old, so a
        // channel added on the site reaches a set that was never closed (owner, 2026-11-09: "i dont
        // see new channels on my apple tv"). The held one stays on screen while it is fetched.
        let heldReady = schedule == .ready && month == monthKey
        if heldReady, let at = fetchedAt, ProcessInfo.processInfo.systemUptime - at < Self.scheduleMaxAge { return }
        if let held = scheduleLoad, held.month == monthKey {
            await held.task.value
            return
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

    private func fetchSchedule(month monthKey: String, generation gen: Int) async {
        let url = Transmission.scheduleURL(month: monthKey)
        var reply: Reply
        #if DEBUG
        // A DEBUG build can be handed a schedule file on disk (`-kjschedulefile <path>`), as the
        // Apple TV app can, so the station page can be photographed without the preview password.
        let file = UserDefaults.standard.string(forKey: "kjschedulefile").flatMap(FileManager.default.contents(atPath:))
        #else
        let file: Data? = nil
        #endif
        do {
            // Without the preview password first: after the launch switch the schedule is
            // public, and a stored password that no longer matches must not stand in the way.
            if let file {
                reply = Reply(data: file, status: 200)
            } else {
                reply = try await send(URLRequest(url: url))
            }
            if reply.status == 401, let password = auth.previewPassword {
                guard gen == scheduleGeneration else { return }
                var request = URLRequest(url: url)
                request.setValue(
                    Transmission.basicAuthorization(user: KJConfig.previewUser, password: password),
                    forHTTPHeaderField: "Authorization"
                )
                reply = try await send(request)
                reply.password = password
            }
        } catch {
            guard gen == scheduleGeneration else { return }
            dropSchedule(.failed(error.localizedDescription))
            return
        }
        guard gen == scheduleGeneration else { return }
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
            dropSchedule(.failed("The schedule could not be read."))
            return
        }
        guard gen == scheduleGeneration else { return }
        if let used = reply.password, used != auth.previewPassword {   // changed while it decoded
            await fetchSchedule(month: monthKey, generation: gen)
            return
        }
        programming = decoded
        gated = reply.password != nil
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
        month = nil
        schedule = state
    }

    /// The preview password was changed or cleared: a month it opened goes with it and is asked for
    /// again at once, and what was up from it tunes again. A month anyone can read stays, and what
    /// plays from it plays on.
    func previewPasswordDidChange() {
        guard gated, programming != nil else { return }
        dropSchedule(.idle, refused: true)
        Task { await loadSchedule() }
        accessDidChange()
    }

    // MARK: - Tuning

    /// Joins a channel where the clock says it has got to. The schedule is fetched first when it
    /// is not held for the current station month, so a month that has turned is picked up here.
    /// Needing a sign-in and failing are phases the player shows, not errors.
    /// `keepingCard` leaves the lock screen's card up until the new programme takes it over.
    func tune(channel: Int, keepingCard: Bool = false) async {
        channelNumber = channel
        let gen = beginTune()
        player.stop(keepingCard: keepingCard)
        behind.stop(keepingCard: keepingCard)
        phase = .tuning
        await loadSchedule()
        guard gen == generation else { return }
        guard schedule == .ready else {
            phase = .failed("The schedule has not loaded.")
            return
        }
        await tune(generation: gen)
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
        await tune(channel: channelNumber)
    }

    /// Cancel pending carriers as well as AV playback. A late URL must not undo Pause.
    func pause() {
        _ = beginTune()
        // The lock screen and the headphones reach a file playing out its crossfade until the next
        // one starts: paused with the channel, it keeps its card there and their Play is heard.
        if behind.releasing { behind.pause() }
        player.pause()
    }

    /// A channel change ends a file still playing out its crossfade at once, before the fade-out
    /// of the programme in front.
    func stopOutgoing() {
        if behind.releasing { behind.stop() }
    }

    func stop() {
        _ = beginTune()
        player.stop()
        behind.stop()
        phase = .idle
    }

    private func tune(generation gen: Int) async {
        guard let p = programming else {
            phase = .failed("The schedule has not loaded.")
            return
        }
        let now = ServerClock.now()
        guard let air = StationClock.onAir(p, channel: channelNumber, at: now) else {
            goOffAir(p, channelId: StationClock.channelId(p, number: channelNumber), at: now, generation: gen)
            return
        }
        await play(air, generation: gen)
    }

    /// `handover` is true only when the programme before it on this channel has just ended: the
    /// sound then comes up as HandoverFade says, and a tune-in keeps the player's own ramp.
    private func play(_ air: OnAir, generation gen: Int, handover: Bool = false) async {
        guard let playURL = air.programme?.play_url, let route = Transmission.route(for: playURL) else {
            phase = .failed("This programme has no playable source.")
            return
        }
        guard let url = await carrier(for: route, generation: gen) else { return }
        guard gen == generation, !holdForPause() else { return }
        player.mayCross = { [weak self] in self?.crossesNow() ?? false }
        player.onEnded = { [weak self] in
            Task { @MainActor in
                await self?.handover()
            }
        }
        player.attach(url: url, seekTo: air.seekTo, title: nowPlayingTitle(air), subtitle: air.show?.name,
                      fadeOut: HandoverFade.fadeOut(air), fadeInOver: HandoverFade.fadeIn(air, handover: handover),
                      endTail: ProgrammeEnd.tail(air), cross: HandoverFade.crossfade(air))
        phase = .onAir(air)
    }

    /// Play from outside the app, whatever paused the channel. Not once it was stopped or is asking
    /// for a sign-in: then only the screen starts it.
    private func playFromRemote() {
        switch phase {
        case .onAir, .tuning: break
        default: return
        }
        // Held from here, before the old file is stopped: a paused app may have been suspended, and
        // would be again before the schedule, the address and the first sound are in.
        let awake = AwakeHold()
        // A Pause, a Stop or another channel between now and the task's turn calls the join off.
        // A Pause on the lock screen moves no generation, only the flag of the player it reached.
        let asked = generation, paused = [playerA.pausedByViewer, playerB.pausedByViewer]
        Task {
            guard generation == asked, paused == [playerA.pausedByViewer, playerB.pausedByViewer] else {
                awake.end()
                return
            }
            await tune(channel: channelNumber, keepingCard: true)
            switch phase {
            case .onAir, .tuning: break
            // Nothing came on (off air, a failure, a sign-in): the card goes with the programme.
            default: player.stop(); behind.stop()
            }
            await player.settled(within: .seconds(30))
            awake.end()
        }
    }

    /// A programme is on its way and nobody has paused it.
    private var isJoining: Bool {
        (phase == .tuning || player.state == .tuning) && playerA.state != .paused && playerB.state != .paused
    }

    /// Whether Pause was pressed while the next programme was on its way; if so the channel is held.
    /// The lock screen's Pause goes to the player that last started, not to `pause()`, so the
    /// generation does not move. The file under it has ended, so Play joins the channel live.
    private func holdForPause() -> Bool {
        guard playerA.pausedByViewer || playerB.pausedByViewer else { return false }
        player.state = .paused
        return true
    }

    /// The file ended: the next programme of the same channel starts at its own beginning,
    /// as it does on air. With nothing following, the channel is off air until it returns.
    func handover() async {
        guard case .onAir(let current) = phase, !holdForPause() else { return }
        // The month was withdrawn under the programme (dropSchedule): tuning asks again and says why.
        guard let p = programming else {
            await tune(channel: channelNumber)
            return
        }
        let now = ServerClock.now()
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
            guard gen == generation, case .onAir = phase, !holdForPause() else { return }
            await tune(channel: channelNumber)
            return
        }
        let gen = beginTune()
        if let next = StationClock.following(current, in: p, at: now) {
            // A crossfade: the file in front plays on under the next, which starts on the other player.
            if player.releasing {
                let old = player
                behind.stop()
                aIsFront.toggle()
                old.onEnded = nil
                old.playsOutWhile = { [weak self] in
                    guard let self else { return false }
                    return self.player.state == .playing || self.player.state == .tuning
                }
            }
            player.state = .tuning
            await play(next, generation: gen, handover: true)
        } else {
            goOffAir(p, channelId: current.channelId, at: now, generation: gen)
        }
    }

    /// Whether the programme on air may start the next one under it at its crossing point. Not
    /// where the roster is spent and the clock still has this programme on air (or nothing):
    /// handing over there would start the strip's first programme again, so it fades out alone
    /// and hands over at its end, as the site's crossfadeHandover does.
    private func crossesNow() -> Bool {
        guard case .onAir(let air) = phase, let p = programming else { return false }
        return StationClock.crossingTaken(p, from: air, at: ServerClock.now())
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
                let now = ServerClock.now()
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
        return generation
    }

    private func send(_ request: URLRequest, refusingRedirects: Bool = false) async throws -> Reply {
        let (data, response) = try await SupabaseRoute.data(for: request, session: urlSession, delegate: refusingRedirects ? RefuseRedirects() : nil)
        return Reply(data: data, status: (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    /// The URL to play for a route, or nil once the phase has been set to say why not. As in the
    /// website's resolve(), every route needs a signed-in session, a plain file included, and an
    /// answer is used only if the same viewer is still signed in when it arrives.
    private func carrier(for route: PlayRoute, generation gen: Int) async -> URL? {
        let token: String
        do {
            token = try await auth.validAccessToken()
        } catch {
            guard gen == generation else { return nil }
            // No session, or one the server refused, is a sign-in; a network failure is not.
            phase = error is AuthError ? .needsSignIn : .failed(error.localizedDescription)
            return nil
        }
        guard gen == generation else { return nil }
        let viewer = auth.session?.userId
        if case .direct(let url) = route { return url }
        guard let request = Transmission.request(for: route, accessToken: token) else {
            phase = .failed("This programme has no playable source.")
            return nil
        }
        let reply: Reply
        do {
            // A signer that redirects is refused, as the website's fetch does with redirect: 'error'.
            reply = try await send(request, refusingRedirects: true)
        } catch {
            if gen == generation, !Task.isCancelled { phase = .failed(error.localizedDescription) }
            return nil
        }
        guard gen == generation else { return nil }
        if reply.status == 401 {
            phase = .needsSignIn
            return nil
        }
        let url: URL
        do {
            url = try Transmission.carrier(from: reply.data, route: route)
        } catch {
            phase = .failed("This transmission is unavailable right now.")
            return nil
        }
        guard viewer != nil, auth.session?.userId == viewer else {
            phase = .needsSignIn
            return nil
        }
        return url
    }

    /// The reverent rule for a house channel, read from the show's name, as the Apple TV app reads
    /// it: a reverent programme plays nature visualizers only.
    static func isReverent(_ air: OnAir, channel: Int) -> Bool {
        let name = air.show?.name ?? "Khajistan Transmission \u{00B7} Channel \(channel)"
        return Reverence.isReverent(name: name, nativeName: nil, broadcaster: nil)
    }

    /// Five vinyl transfers carry no title; the show name stands in for it.
    private func nowPlayingTitle(_ air: OnAir) -> String {
        let title = air.programme?.title ?? ""
        if !title.isEmpty { return title }
        return air.show?.name ?? "Khajistan Transmission"
    }
}

/// Keeps the app awake in the background until `end()`, or until iOS says the time is up.
@MainActor final class AwakeHold {
    private var id = UIBackgroundTaskIdentifier.invalid

    init() { id = UIApplication.shared.beginBackgroundTask(withName: "Join Transmission") { self.end() } }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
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
