import Foundation
import Observation

private enum DefaultsKey {
    static let extendedAtlas = "kj.extendedAtlas"
    static let startTab = "kjtab"
    static let skinChoice = "kj.skin"
    /// A launch argument, "-kjskin grove", that sets the choice as if it were made in Account.
    static let launchSkin = "kjskin"
}

@MainActor @Observable
final class AppModel {
    /// The skin on screen. It follows `skinChoice`, and the sun (Sky.theme) when the choice is Automatic.
    private(set) var skin: Skin
    /// The root screen on show. The launch argument `-kjtab <name>` picks the one a UI test starts on.
    var section: Section
    /// The chat room a Home card chose; Chat opens on it and clears it (2026-12-11).
    var chatRoomSlug: String?
    let auth: AuthStore
    let receiver: ReceiverStore
    var surfHistory = SurfHistory()
    /// The region page's picture cards: stills this device takes from the live streams, in memory only.
    let stills: LiveStills
    let transmission: TransmissionStore
    let pnv: PicsVidsStore
    /// Likes and saves, on the account (`passport_saves`), shared with the website and the dashboard.
    let saves: SavesStore
    /// Chat: the website's rooms, and this account's handle and age acknowledgement.
    let chat: ChatStore
    /// The Reading Room: the shelf feed, the page server and the reader's pages.
    let reading: ReadingStore
    /// The Receiver's open region, if any. Held here rather than in the view so Back from the
    /// top bar, which sits outside the Receiver's stack, pops the region instead of leaving the app.
    var receiverPath: [ReceiverIndex.Region] = []
    /// A region opened from the front's Cameras shelf: its page leads with its cameras.
    var camerasFirst: String?
    /// Where a Top Shelf link asked to go. The screen it names reads it and clears it.
    var link: DeepLink?
    /// A title the Rooms door asked the Reading Room to open (its page, or the reader at this
    /// device's place). The Reading Room opens it once its shelf is in hand, and clears it.
    var readingLink: ReadingLink?
    /// A radio channel left playing when its player closed: Sonos's small player, under every
    /// screen, until it is turned off or another signal starts.
    var radioAway: RadioAway?
    /// The small player shows under the sections (in picture-in-picture it has its own window).
    /// Pages shrink their tallest parts while it does, so Down can still reach its Off.
    var radioBarUp: Bool { radioAway.map { $0.pip == nil } ?? false }
    /// Moves when a page asks the small radio bar to take focus: Down from a shelf whose cards are
    /// taller than the room left above the bar finds nothing below them on its own.
    var radioBarFocusRequests = 0
    /// Surf has taken the first focus once this launch. Kept here, not on the Receiver page,
    /// which is rebuilt on every return: as page state it moved focus to Surf on each arrival.
    var surfFocusedOnce = false
    /// The welcome is asked for (Welcome.due at launch); false once it is closed.
    var welcoming = Welcome.due
    /// The welcome is still on screen: true until its cover has finished going (onDismiss), which
    /// is later than `welcoming` turning false. Whatever presents a cover of its own (a channel's
    /// player from a Top Shelf link) or takes the first focus waits for this, or it is presented
    /// under the closing welcome and dropped (round-3 review; testAChannelLinkOverTheWelcome…).
    /// A link that closes the welcome before it ever appeared also clears it 1.5 s on, as no
    /// dismissal may come for a cover never shown.
    var welcomeOnScreen = Welcome.due
    /// The welcome's page has appeared (WelcomeView.onAppear): from then on only its dismissal
    /// clears `welcomeOnScreen`.
    var welcomeAppeared = false
    /// A channel the picture-in-picture window asked to see full screen again. RootView opens it.
    var restoring: RadioAway?
    /// A Transmission channel playing in the picture-in-picture window. The store keeps the
    /// channel running (handovers included) while the player screen is closed.
    var transmissionPiP: PictureInPicture? {
        // The window carries one player: no cut to the other one while it is open (ProgrammeCue).
        didSet { transmission.cuesNext = transmissionPiP == nil }
    }
    /// A Screening Room film playing in the picture-in-picture window, its player screen closed.
    var filmPiP: FilmAway?
    /// Bumped to send focus to the top bar's current tab (TopBar). Up from the first shelf of the
    /// store build's Screening Room asks for it: a poster taller than the page left by the PiP bar is scrolled up under the top bar,
    /// and tvOS then finds nothing wholly above it to move to (owner, 2026-11-18: "no way to go to
    /// the nav").
    var topBarCall = 0
    /// The corner window that is up, whichever player put it there, for the PiP bar.
    var activePiP: PictureInPicture? {
        [radioAway?.pip, transmissionPiP, filmPiP?.pip].compactMap { $0 }.first { $0.isActive }
    }
    /// A Transmission channel the picture-in-picture window asked to see full screen again.
    /// RootView opens it over whatever is on top; the player takes the playing channel over.
    var restoringTransmission: Int?
    /// A film the picture-in-picture window asked to see full screen again. RootView opens it.
    var restoringFilm: Film?
    /// The Screening Room's films, read from vod.json with the preview password.
    let films: FilmStore
    /// ROOMS: the Bazaar's shelf, the Madrassa's sources and the research databases, read from
    /// the site's own files (SiteFeed) as the phone reads them.
    let bazaar: SiteFeed<[BazaarItem]>
    let bazaarSwap: SiteFeed<[String: String]>
    let madrassaEntries: SiteFeed<[MadrassaEntry]>
    let madrassaPosts: SiteFeed<[MadrassaPost]>
    let lughat: SiteFeed<[LughatEntry]>
    /// The Bazaar's bag on this device, the phone's own store. Checkout is the shop's page, opened
    /// on the phone from a code: nothing is paid on the remote.
    let bag = BagStore()
    @ObservationIgnored private var databaseFeeds: [ArchiveDatabase: SiteFeed<[DBRecord]>] = [:]

    /// The preview password's header for a picture on the site's own host, nil anywhere else.
    func siteAuthorization(for url: URL) -> String? { bazaar.authorization(for: url) }

    /// A research database's records, read the first time it is opened.
    func database(_ db: ArchiveDatabase) -> SiteFeed<[DBRecord]> {
        if let feed = databaseFeeds[db] { return feed }
        let origin = SiteOrigin.current
        let feed = SiteFeed<[DBRecord]>(auth: auth, paths: db.paths, origin: origin) { files in try db.records(files, origin: origin) }
        databaseFeeds[db] = feed
        return feed
    }
    /// The wing wipes and the sign-on ident. One player for the life of the app.
    let clips = StationClips()
    /// The pigeon over the live picture at a Receiver channel change.
    let pigeon = PigeonOverlay()
    /// Live captions on the receiver's player. One at a time, as there is one player at a time.
    let captions: LiveCaptionSession

    /// "Beyond the atlas", persisted on the device and off by default. The value lives in
    /// UserDefaults, so the registrar is told by hand when it is read and when it changes.
    var extendedAtlas: Bool {
        get {
            access(keyPath: \.extendedAtlas)
            return UserDefaults.standard.bool(forKey: DefaultsKey.extendedAtlas)
        }
        set {
            withMutation(keyPath: \.extendedAtlas) {
                UserDefaults.standard.set(newValue, forKey: DefaultsKey.extendedAtlas)
            }
        }
    }

    /// Automatic or one of the three skins, chosen in Account and kept on the device. Changing it
    /// changes the skin at once.
    var skinChoice: SkinChoice {
        get {
            access(keyPath: \.skinChoice)
            return SkinChoice(stored: UserDefaults.standard.string(forKey: DefaultsKey.skinChoice))
        }
        set {
            withMutation(keyPath: \.skinChoice) {
                UserDefaults.standard.set(newValue.rawValue, forKey: DefaultsKey.skinChoice)
            }
            skin = newValue.skin(at: Date(), calendar: .current)
        }
    }

    init() {
        let auth = AuthStore()
        self.auth = auth
        self.receiver = ReceiverStore { [weak auth] in auth?.previewPassword }
        self.stills = LiveStills(receiver: receiver)
        self.transmission = TransmissionStore(auth: auth)
        // The station clock's server reading starts now, alongside everything else launch fetches.
        Task { await ServerClock.sync(clockFile: TransmissionStore.clockFile) }
        self.pnv = PicsVidsStore(auth: auth)
        self.saves = SavesStore(auth: auth)
        bazaar = SiteFeed(auth: auth, path: Bazaar.cataloguePath) { data in
            Bazaar.offered(try JSONDecoder().decode(BazaarCatalogue.self, from: data).products)
        }
        bazaarSwap = SiteFeed(auth: auth, path: Bazaar.swapPath) { data in try Bazaar.swapMap(data) }
        madrassaEntries = SiteFeed(auth: auth, path: MadrassaEntries.pagePath) { data in
            guard let entries = MadrassaEntries.entries(fromPage: String(decoding: data, as: UTF8.self)) else { throw DBError.unreadable }
            return entries
        }
        madrassaPosts = SiteFeed(auth: auth, path: MadrassaWritings.feedPath) { data in
            MadrassaWritings.knowledge(try JSONDecoder().decode([MadrassaPost].self, from: data))
        }
        lughat = SiteFeed(auth: auth, path: Lughat.path) { data in try JSONDecoder().decode(LughatFile.self, from: data).entries }
        self.chat = ChatStore(auth: auth)
        let films = FilmStore(auth: auth)
        self.films = films
        // The shelf's module index sits behind the site password like vod.json, so it is read from the same origin.
        self.reading = ReadingStore(auth: auth, origin: films.origin)
        self.captions = LiveCaptionSession(auth: auth)
        #if DEBUG
        // `-kjforgetplaces YES`: a UI test starts with no Continue, whatever an earlier run read.
        if UserDefaults.standard.bool(forKey: "kjforgetplaces") { UserDefaults.standard.removeObject(forKey: "kj.readingPlaces") }
        // `-kjemptybag YES`: a UI test starts with an empty bag, whatever an earlier run put in it.
        if UserDefaults.standard.bool(forKey: "kjemptybag") { bag.empty() }
        #endif
        if let launched = UserDefaults.standard.string(forKey: DefaultsKey.launchSkin) {
            UserDefaults.standard.set(SkinChoice(stored: launched).rawValue, forKey: DefaultsKey.skinChoice)
        }
        self.skin = SkinChoice(stored: UserDefaults.standard.string(forKey: DefaultsKey.skinChoice))
            .skin(at: Date(), calendar: .current)
        // Read once. Xcode turns the launch arguments "-kjtab transmission" into this default.
        switch UserDefaults.standard.string(forKey: DefaultsKey.startTab) {
        case "transmission": self.section = .transmission
        case "reading" where StoreBuild.includes(.reading): self.section = .reading
        case "picsvids" where StoreBuild.includes(.picsvids): self.section = .picsvids
        case "chat" where StoreBuild.includes(.chat): self.section = .chat
        case "rooms": self.section = .rooms
        case "account": self.section = .account
        default: self.section = .receiver
        }
        _ = auth.observeAccess { [weak self] in self?.stopFilmAway() }
        auth.onPreviewPasswordChange = { [weak self] in
            self?.reading.previewCredentialDidChange()
            // The dial changes with the password: a region page open on the old one goes too.
            self?.receiverPath = []
            // A radio left playing from the whole dial may be one the public dial does not
            // carry, so it is turned off, as on the iPhone.
            if self?.receiver.credentialDidChange() == true, let away = self?.radioAway {
                self?.radioAway = nil
                away.pip?.stop()
                away.controller.stop()
            }
            self?.invalidateTransmissionAccess()
        }
        observeTransmissionAccess()
        watchTheSky()
        #if DEBUG
        // `-kjopenurlearly YES` with `-kjopenurl`: the link is in before the first frame, as a cold
        // Top Shelf launch can be, so the welcome never appears and has nothing to dismiss.
        if UserDefaults.standard.bool(forKey: "kjopenurlearly"),
           let text = UserDefaults.standard.string(forKey: "kjopenurl"), let url = URL(string: text) { open(url) }
        #endif
        // Which way the database answers, decided while the first screen draws.
        Task.detached(priority: .userInitiated) { await SupabaseRoute.settle() }
    }

    /// Stops the radio left playing under the screens: one signal at a time, so every player
    /// calls this as it starts its own.
    func silenceRadio() {
        let away = radioAway
        radioAway = nil
        away?.pip?.stop()
        away?.controller.stop()
        if let pip = transmissionPiP {
            transmissionPiP = nil
            pip.stop()
            transmission.stop()
        }
        stopFilmAway()
    }

    /// Also on sign-out or another account: a film granted to one account does not play on.
    private func stopFilmAway() {
        guard let film = filmPiP else { return }
        filmPiP = nil
        // Kept first, so the film opened again from the window resumes where it had got to.
        film.recordPlace()
        film.pip.stop()
        film.controller.stop()
    }

    /// Access changes revoke Transmission without interrupting public Receiver playback.
    private func observeTransmissionAccess() {
        _ = auth.observeAccess { [weak self] in self?.invalidateTransmissionAccess() }
    }

    private func invalidateTransmissionAccess() {
        let pip = transmissionPiP
        transmissionPiP = nil
        pip?.stop()
        transmission.accessDidChange()
    }

    /// A `khajistan://` link from the Top Shelf. Anything that does not parse is ignored.
    func open(_ url: URL) {
        guard let link = DeepLink(url: url) else { return }
        switch link {
        case .receiver, .region: section = .receiver
        case .transmission, .channel: section = .transmission
        }
        self.link = link
    }

    /// Looks at the clock once a minute and, on Automatic, changes the skin when the sun
    /// crosses a band.
    private func watchTheSky() {
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard let self else { return }
                let next = self.skinChoice.skin(at: Date(), calendar: .current)
                if next != self.skin { self.skin = next }
            }
        }
    }
}
