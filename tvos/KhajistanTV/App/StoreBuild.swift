/// Whether this binary is the App Store build. Pics/Vids stays out of it (owner, 2026-10-06):
/// a third of its feed is the social-media corpus, which carries no adult marker and has never
/// been screened. Builds for our own devices keep it. Set only when archiving for the store:
/// `xcodebuild archive ... SWIFT_ACTIVE_COMPILATION_CONDITIONS='$(inherited) KJ_APP_STORE'`,
/// the same condition the phone reads (ios/Khajistan/App/StoreBuild.swift).
enum StoreBuild {
    #if KJ_APP_STORE
    static let isOn = true
    #else
    static let isOn = false
    #endif

    /// The TestFlight build for the Friends and Owner Preview groups carries Pics/Vids (owner,
    /// 2026-11-08, asked with the 10-06 reason in front of them: "Include it for Friends"). Set
    /// only on that archive, beside KJ_APP_STORE; an App Store submission leaves it off, and the
    /// 10-06 exclusion holds there unchanged.
    #if KJ_FRIENDS
    static let carriesPicsVids = true
    #else
    static let carriesPicsVids = false
    #endif

    /// What kind Pics/Vids is held to, or nil for every kind and the Everything / Pictures / Videos
    /// tabs. A store build that carries Pics/Vids (the owner's TV, the Friends build) shows videos
    /// only (owner, 2026-11-20: "only videos from the pics n vids on the appletv").
    static var picsVidsKind: PnvKind? { isOn ? .video : nil }

    static func includes(_ section: Section) -> Bool {
        // Chat too, until a server-side word filter and a room block exist (owner, 2026-10-06:
        // App Review 1.2). And the Reading Room (owner, 2026-10-29: the Apple TV store build is
        // "reciever transmission screening room account").
        !(isOn && ((section == .picsvids && !carriesPicsVids) || section == .chat || section == .reading))
    }

    /// The Rooms door holds the Screening Room alone in the App Store build: no Bazaar, Madrassa
    /// or databases (owner, 2026-10-29). The door is then the Screening Room itself.
    static var roomsAreScreeningOnly: Bool { isOn }

    /// Adults-only Screening Room tapes stay out of the App Store submission (Guideline 1.1.4):
    /// the Spasial Program, and any film whose advisory is adults-only or explicit. The Friends
    /// archive (`KJ_FRIENDS`) and builds for our own devices keep the full catalogue.
    static var hidesAdultScreening: Bool { Films.hidesAdults(appStore: isOn, friends: carriesPicsVids) }
}

extension Section {
    /// The sections this build offers, in top-bar order.
    static var available: [Section] { allCases.filter(StoreBuild.includes) }
}
