import Foundation

func exactOriginsAndDeepLinks() throws {
    for value in ["https://khajistan-archive.pages.dev/canvas", "https://archive.khajistan.com/read.html?id=12"] {
        try expect(ArchiveURL.isArchive(try require(URL(string: value))))
    }
    for value in ["http://khajistan-archive.pages.dev", "https://khajistan-archive.pages.dev.evil.org", "https://user:pass@khajistan-archive.pages.dev", "https://khajistan-archive.pages.dev:8080", "javascript:alert(1)", "file:///etc/passwd"] {
        try expect(!ArchiveURL.isArchive(try require(URL(string: value))))
    }
    let encoded = URL(string: "khajistan://open?url=https%3A%2F%2Fkhajistan-archive.pages.dev%2Fread.html%3Fid%3D42")!
    try expect(ArchiveURL.deepLink(encoded)?.query == "id=42")
    try expect(ArchiveURL.deepLink(URL(string: "khajistan://open?url=https://example.com")!) == nil)
}

func searchPreservesUrduAndDelimiters() throws {
    let input = "خجستان & cinema #1 + posters"
    let url = try require(ArchiveURL.search(input))
    let query = try require(URLComponents(url: url, resolvingAgainstBaseURL: false))
    try expect(query.queryItems == [URLQueryItem(name: "q", value: input)])
    try expect(query.fragment == nil)
    try expect(ArchiveURL.search(" \n ") == nil)
}

func privatePagesNeverEnterLibrary() throws {
    var state = LibraryState()
    for path in ["/dashboard.html", "/gate?next=/", "/read.html?access_token=abc", "/read.html#refresh_token=abc", "/auth/callback?code=abc", "/downloads.html", "/?api_key=example", "/?session=example", "/?auth=example", "/?jwt=example", "/?next=https://example.com/?token=secret", "/./dashboard.html", "/x/../dashboard.html"] {
        let url = URL(string: path, relativeTo: ArchiveURL.base)!.absoluteURL
        state.visit(url, title: "Private")
        state.toggleBookmark(url, title: "Private")
    }
    try expect(state.bookmarks.isEmpty)
    try expect(state.history.isEmpty)
}

func historyDeduplicatesAndHasBoundedSize() throws {
    var state = LibraryState()
    for n in 0..<120 { state.visit(ArchiveURL.base.appendingPathComponent("item/\(n)"), title: "Item \(n)") }
    try expect(state.history.count == 100)
    let url = ArchiveURL.base.appendingPathComponent("item/50")
    state.visit(url, title: "Updated")
    try expect(state.history.count == 100)
    try expect(state.history.first?.title == "Updated")
    try expect(state.history.filter { $0.url == url }.count == 1)
    state.toggleBookmark(url, title: "Keep me")
    try expect(state.bookmarks.count == 1)
    state.toggleBookmark(url, title: "Keep me")
    try expect(state.bookmarks.isEmpty)
}

func libraryRoundTripAndCorruptFile() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = LibraryFile(url: directory.appendingPathComponent("library.json"))
    try expect(try file.read() == LibraryState())
    var state = LibraryState()
    state.toggleBookmark(ArchiveURL.base, title: "خجستان")
    try file.write(state)
    try expect(try file.read() == state)
    try Data("bad json".utf8).write(to: file.url)
    var corruptRejected = false
    do { _ = try file.read() } catch { corruptRejected = true }
    try expect(corruptRejected)
    try expect(try String(contentsOf: file.url, encoding: .utf8) == "bad json")
}

func downloadNamesCannotTraverseDirectories() throws {
    try expect(DownloadName.safe("../../secret.pdf") == "secret.pdf")
    try expect(DownloadName.safe("C:\\private\\book.pdf") == "book.pdf")
    try expect(DownloadName.safe("..") == "download")
    try expect(DownloadName.safe(".env") == "download")
    try expect(DownloadName.safe("\n") == "download")
    try expect(DownloadName.safe("book\u{0000}.pdf") == "book.pdf")
    try expect(DownloadName.safe("رسالہ.pdf") == "رسالہ.pdf")
    let longName = DownloadName.safe(String(repeating: "😀", count: 180) + ".pdf")
    try expect(longName.utf8.count <= 220)
    try expect(longName.hasSuffix(".pdf"))
}

func downloadsComeOnlyFromTheArchivesHosts() throws {
    for value in ["https://khajistan-archive.pages.dev/books/a.pdf", "https://ARCHIVE.khajistan.com/x.zip",
                  "blob:https://khajistan-archive.pages.dev/5c1f-uuid"] {
        try expect(ArchiveURL.allowsDownload(URL(string: value)))
    }
    for value in ["https://evil.example/a.pdf", "http://khajistan-archive.pages.dev/a.pdf",
                  "https://khajistan-archive.pages.dev.evil.example/a.pdf", "https://khajistan-archive.pages.dev:8443/a.pdf",
                  "https://user@khajistan-archive.pages.dev/a.pdf", "blob:https://evil.example/5c1f-uuid",
                  "blob:null/5c1f-uuid", "data:application/pdf;base64,JVBERi0=", "file:///etc/hosts"] {
        try expect(!ArchiveURL.allowsDownload(URL(string: value)))
    }
    try expect(!ArchiveURL.allowsDownload(nil))
    // A film is a stream on the film host, asked of vod-token: neither is ever saved as a file.
    for value in ["https://customer-x.cloudflarestream.com/token/downloads/default.mp4",
                  "https://videodelivery.net/token/manifest/video.m3u8", "https://\(SupabaseRoute.host)/functions/v1/vod-token"] {
        try expect(!ArchiveURL.allowsDownload(URL(string: value)))
    }
    // A buyer's file is a signed URL into the archive's own Storage; nothing else on that host.
    let storage = "https://\(SupabaseRoute.host)/storage/v1/object"
    try expect(ArchiveURL.allowsDownload(URL(string: "\(storage)/sign/digital/a.pdf?token=t")))
    try expect(ArchiveURL.allowsDownload(URL(string: "\(storage)/public/covers/a.jpg")))
    for value in ["https://\(SupabaseRoute.host)/rest/v1/orders", "https://\(SupabaseRoute.host)/functions/v1/my-downloads",
                  "https://evil.supabase.co/storage/v1/object/sign/a.pdf", "http://\(SupabaseRoute.host)/storage/v1/object/sign/a.pdf",
                  "https://x@\(SupabaseRoute.host)/storage/v1/object/sign/a.pdf",
                  "https://\(SupabaseRoute.host)/storage/v1/object/public/../../functions/v1/x",
                  "https://\(SupabaseRoute.host)/storage/v1/object/public/%2E%2E/%2E%2E/functions/v1/x"] {
        try expect(!ArchiveURL.allowsDownload(URL(string: value)))
    }
    // The browser's response decision, as ArchiveBrowser calls it.
    let site = URL(string: "https://khajistan-archive.pages.dev/a.pdf"), evil = URL(string: "https://evil.example/a.pdf")
    try expect(ArchiveURL.decideResponse(url: evil, canShowMIMEType: true, contentDisposition: "") == .allow)
    try expect(ArchiveURL.decideResponse(url: evil, canShowMIMEType: true, contentDisposition: "Attachment; filename=a.pdf") == .refuse)
    try expect(ArchiveURL.decideResponse(url: evil, canShowMIMEType: false, contentDisposition: "") == .refuse)
    try expect(ArchiveURL.decideResponse(url: site, canShowMIMEType: false, contentDisposition: "") == .download)
    try expect(ArchiveURL.decideResponse(url: site, canShowMIMEType: true, contentDisposition: "attachment") == .download)
}

// MARK: - Sky (the website's KJSky, differential)

private struct SkyFixture: Decodable {
    struct Case: Decodable { let zone: String; let ms: Double; let theme: String; let elevation: Double? }
    let zones: Int
    let aliases: Int
    let cases: [Case]
}

private func skyFixture() throws -> SkyFixture {
    let path = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Tests/Fixtures/sky-fixture.json"
    return try JSONDecoder().decode(SkyFixture.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
}

/// Mismatches between the Swift sky and the site's answers, `shift` seconds off the fixture's instant.
private func skyMismatches(_ fixture: SkyFixture, shift: TimeInterval = 0) throws -> [String] {
    var found: [String] = []
    for c in fixture.cases {
        let zone = try require(TimeZone(identifier: c.zone))
        let date = Date(timeIntervalSince1970: c.ms / 1000 + shift)
        let theme = Sky.theme(at: date, timeZone: zone)
        if theme.rawValue != c.theme { found.append("\(c.zone) @\(c.ms): \(theme.rawValue) vs \(c.theme)") }
        if let expected = c.elevation {
            let place = try require(Sky.position(zone: c.zone))
            let e = Sky.elevation(at: date, lat: place.lat, lon: place.lon)
            if abs(e - expected) > 1e-9 { found.append("\(c.zone) @\(c.ms): elevation \(e) vs \(expected)") }
        } else if Sky.position(zone: c.zone) != nil {
            found.append("\(c.zone): placed here, unplaced on the site")
        }
    }
    return found
}

func skyMatchesTheSitesJS() throws {
    let fixture = try skyFixture()
    // Every zone and rename the site carries, at sixteen instants, plus three it does not carry.
    try expect(fixture.zones > 400 && fixture.aliases > 10 && fixture.cases.count == (fixture.zones + fixture.aliases + 3) * 16)
    try expect(Set(fixture.cases.map(\.theme)) == ["day", "grove", "smut"])
    let found = try skyMismatches(fixture)
    if !found.isEmpty { throw AssertionFailure(description: "\(found.count) mismatches, first: \(found.prefix(3))") }
}

func skyComparatorCanFail() throws {
    // Six hours off the site's instants must disagree often, or the comparison above proves nothing.
    try expect(try skyMismatches(try skyFixture(), shift: 6 * 3600).count > 1000)
}

func skyPickHoldsOnlyInItsBand() throws {
    let karachi = try require(TimeZone(identifier: "Asia/Karachi"))
    let noon = Date(timeIntervalSince1970: 1_791_190_800)  // 2026-10-05 14:00 PKT
    let midnight = noon.addingTimeInterval(12 * 3600)
    try expect(Sky.theme(at: noon, timeZone: karachi) == .day)
    try expect(Sky.theme(at: midnight, timeZone: karachi) == .grove)
    // A pick made under today's band holds; under another band it has lapsed.
    try expect(Sky.resolve(chosen: "smut", band: "day", at: noon, timeZone: karachi) == .smut)
    try expect(Sky.isHonoured(chosen: "smut", band: "day", at: noon, timeZone: karachi))
    try expect(Sky.resolve(chosen: "smut", band: "day", at: midnight, timeZone: karachi) == .grove)
    try expect(!Sky.isHonoured(chosen: "smut", band: "day", at: midnight, timeZone: karachi))
    // No band, an unknown name, the retired skins and a JS object key are never honoured.
    for (chosen, band) in [("smut", nil), ("night", "day"), ("dawn", "day"), ("toString", "day"), ("", "day")] as [(String?, String?)] {
        try expect(Sky.resolve(chosen: chosen, band: band, at: noon, timeZone: karachi) == .day)
        try expect(!Sky.isHonoured(chosen: chosen, band: band, at: noon, timeZone: karachi))
    }
    try expect(Sky.resolve(chosen: nil, band: nil, at: noon, timeZone: karachi) == .day)
    // A rename follows one hop to its zone; a zone with no area is not placed.
    try expect(Sky.position(zone: "Asia/Calcutta")! == Sky.position(zone: "Asia/Kolkata")!)
    try expect(Sky.position(zone: "UTC") == nil && Sky.position(zone: "Mars/Olympus") == nil)
}

func skyHourBandsWhereTheZoneIsNotPlaced() throws {
    let utc = try require(TimeZone(identifier: "UTC"))
    let day0 = Date(timeIntervalSince1970: 1_791_158_400)  // 2026-10-05 00:00 UTC
    let cases: [(Int, Int, Skin)] = [(4, 59, .grove), (5, 0, .smut), (7, 59, .smut), (8, 0, .day),
                                     (16, 59, .day), (17, 0, .smut), (19, 59, .smut), (20, 0, .grove)]
    for (h, m, skin) in cases {
        try expect(Sky.theme(at: day0.addingTimeInterval(Double(h * 3600 + m * 60)), timeZone: utc) == skin)
    }
}

func skyScriptForTheWebsite() throws {
    let karachi = try require(TimeZone(identifier: "Asia/Karachi"))
    let noon = Date(timeIntervalSince1970: 1_791_190_800)
    let set = Sky.webScript(chosen: "grove", band: "day", at: noon, timeZone: karachi)
    try expect(set.contains("setItem('kj:theme','grove')") && set.contains("setItem('kj:theme:band','day')"))
    // Automatic, a lapsed pick and anything that is not a skin name all clear the site's keys,
    // so nothing the app stores is ever written into the page as code.
    for (chosen, band) in [(nil, nil), ("grove", "smut"), ("x');alert(1)//", "day"), ("grove", "day');alert(1)//")] as [(String?, String?)] {
        let script = Sky.webScript(chosen: chosen, band: band, at: noon, timeZone: karachi)
        try expect(script.contains("removeItem('kj:theme')") && script.contains("removeItem('kj:theme:band')") && !script.contains("setItem"))
    }
}

// MARK: - Subscribe and the native rooms

func joinIsOfferedOnTheUSStorefrontOnly() throws {
    try expect(JoinOffer.isOffered(storefront: "USA"))
    try expect(JoinOffer.isOffered(storefront: "usa"))
    // Fail closed: unknown, empty, the two-letter form and every other storefront are all no.
    for code in [nil, "", "US", "GBR", "CAN", "PAK", "USAX", " USA"] as [String?] {
        try expect(!JoinOffer.isOffered(storefront: code))
    }
}

func offPageOffersCarryTheAppFlag() throws {
    let base = "https://khajistan-archive.pages.dev/reading-room.html"
    try expect(JoinOffer.tagged(URL(string: base)!).absoluteString == base + "?app=1")
    // Other queries and the fragment survive; the flag is never written twice or with another value.
    let busy = URL(string: base + "?q=tehran&app=0#shelf")!
    try expect(JoinOffer.tagged(busy).absoluteString == base + "?q=tehran&app=1#shelf")
    let once = JoinOffer.tagged(JoinOffer.tagged(URL(string: base)!))
    try expect(once.absoluteString.components(separatedBy: "app=").count == 2)
    try expect(ArchiveURL.isArchive(JoinOffer.tagged(URL(string: base)!)))
}

func nativeRoomsAndEveryOtherDoorIsTheWebsite() throws {
    let native = Dictionary(uniqueKeysWithValues: ArchiveDestination.all.compactMap { d in d.nativeRoom.map { (d.id, $0) } })
    try expect(native == ["receiver": .receiver, "picsnvids": .picsVids, "passport": .yours, "chat": .chat,
                          "reading": .reading, "cinema": .screening, "bazaar": .bazaar, "madrassa": .madrassa])
    // Every native room stands in for a door that exists, and no two rooms claim one door.
    try expect(Set(NativeRoom.allCases.map(\.destinationID)).count == NativeRoom.allCases.count)
    try expect(NativeRoom.allCases.allSatisfy { room in ArchiveDestination.all.contains { $0.id == room.destinationID } })
    for destination in ArchiveDestination.all {
        try expect(ArchiveURL.isArchive(destination.url))
    }
    try expect(ArchiveDestination.doors.map(\.door) == ["HOME", "PUBLICATIONS", "READING ROOM", "DATABASES", "RECEIVER", "PICS/VIDS", "CHAT", "WALL", "LIFE", "BAZAAR", "ABOUT", "MAP"])
}

func everyLiveWebsiteNavigationRouteHasADestination() throws {
    struct Snapshot: Decodable {
        struct Destination: Decodable { let door: String; let path: String }
        let destinations: [Destination]
    }
    let data = try Data(contentsOf: URL(fileURLWithPath: "Tests/Fixtures/website-navigation-20261101.json"))
    let snapshot = try JSONDecoder().decode(Snapshot.self, from: data)
    try expect(snapshot.destinations.count == 27)
    try expect(Set(ArchiveDestination.all.map(\.id)).count == ArchiveDestination.all.count)
    try expect(Set(ArchiveDestination.all.map(\.path)).count == ArchiveDestination.all.count)
    for route in snapshot.destinations {
        let destination = try require(ArchiveDestination.all.first { $0.path == route.path })
        try expect(destination.door == route.door)
        // The native film room and the searchable cinema index are distinct destinations.
        if route.path == "/cinema/" { try expect(destination.nativeRoom == nil) }
    }
}

func previewPasswordOnlyAnswersTheExactHTTPSArchiveGateOnce() throws {
    func space(_ host: String = "khajistan-archive.pages.dev", port: Int = 443,
               scheme: String = "https", method: String = NSURLAuthenticationMethodHTTPBasic) -> URLProtectionSpace {
        URLProtectionSpace(host: host, port: port, protocol: scheme, realm: "Khajistan Archive", authenticationMethod: method)
    }
    for host in ArchiveURL.hosts {
        try expect(ArchiveURL.canAnswerPreviewChallenge(space(host), previousFailures: 0))
        try expect(!ArchiveURL.canAnswerPreviewChallenge(space(host), previousFailures: 1))
    }
    for rejected in [space("example.com"), space("khajistan-archive.pages.dev.evil.org"),
                     space(port: 8443), space(scheme: "http"), space(method: NSURLAuthenticationMethodServerTrust),
                     space(method: NSURLAuthenticationMethodHTTPDigest)] {
        try expect(!ArchiveURL.canAnswerPreviewChallenge(rejected, previousFailures: 0))
    }
    let proxy = URLProtectionSpace(proxyHost: "khajistan-archive.pages.dev", port: 443,
                                   type: NSURLProtectionSpaceHTTPSProxy, realm: "Khajistan Archive",
                                   authenticationMethod: NSURLAuthenticationMethodHTTPBasic)
    try expect(!ArchiveURL.canAnswerPreviewChallenge(proxy, previousFailures: 0))
}

private struct AssertionFailure: Error, CustomStringConvertible {
    let description: String
}
func storeBuildLeavesOutTheSitesOwnRoutes() throws {
    let out = ["/chat", "/chat.html", "/Chat?room=food", "/wall/", "/wall/zine/7", "/zines.html", "/canvas",
               "/canvas?kind=video", "/board/00000000-0000-0000-0000-000000000002?k=x", "/pics-n-vids", "/browse-archive.html", "/browse", "/born-digital.html"]
    for path in out {
        try expect(ArchiveURL.isLeftOutOfStoreBuild(try require(URL(string: path, relativeTo: ArchiveURL.base)?.absoluteURL)))
    }
    // Near misses and every other room stay open, and no other host is judged.
    let open = ["/", "/chatter.html", "/wallpaper", "/boards.html", "/reading-room.html", "/open-frequencies", "/dashboard.html",
                "/scripts/kj-chat.js", "/search.html?q=chat"]
    for path in open {
        try expect(!ArchiveURL.isLeftOutOfStoreBuild(try require(URL(string: path, relativeTo: ArchiveURL.base)?.absoluteURL)))
    }
    try expect(!ArchiveURL.isLeftOutOfStoreBuild(URL(string: "https://example.com/chat")!))
    // Every door the store build hides from the app's menu is also closed in its browser.
    for destination in ArchiveDestination.all where ["chat", "wall", "picsnvids"].contains(destination.id) {
        try expect(ArchiveURL.isLeftOutOfStoreBuild(destination.url))
    }
}

/// These listed URLs keep their store-exclusion verdict through deep-link parsing and
/// storefront tagging. This checks the URL helpers, not AppModel or WKWebView execution.
/// Reading Room titles and the other listed allowed routes must remain accessible.
func storeExclusionSurvivesTheOpenChain() throws {
    func openLink(_ path: String) throws -> URL {
        let url = try require(URL(string: path, relativeTo: ArchiveURL.base)?.absoluteURL)
        var parts = URLComponents()
        parts.scheme = "khajistan"
        parts.host = "open"
        parts.queryItems = [URLQueryItem(name: "url", value: url.absoluteString)]
        return try require(parts.url)
    }
    for path in ["/chat", "/chat.html", "/wall/", "/wall/zine/7", "/zines.html", "/canvas?kind=video",
                 "/board/00000000-0000-0000-0000-000000000002?k=x", "/pics-n-vids", "/browse-archive.html"] {
        let opened = try require(ArchiveURL.deepLink(try openLink(path)))
        try expect(ArchiveURL.isLeftOutOfStoreBuild(opened))
        try expect(ArchiveURL.isLeftOutOfStoreBuild(JoinOffer.tagged(opened)))
    }
    for path in ["/reading-room.html", "/reading-room.html?m=filmart", "/screening-room.html", "/open-frequencies"] {
        let opened = try require(ArchiveURL.deepLink(try openLink(path)))
        try expect(!ArchiveURL.isLeftOutOfStoreBuild(opened) && !ArchiveURL.isLeftOutOfStoreBuild(JoinOffer.tagged(opened)))
    }
}

private func regionChannel(_ id: String, region: String, medium: String = "tv") throws -> Channel {
    let body: [String: Any] = ["id": id, "name": id, "mediaType": medium,
                               "regionIds": [region], "streams": [["id": "https://example.invalid/\(id).m3u8"]]]
    return try JSONDecoder().decode(Channel.self, from: JSONSerialization.data(withJSONObject: body))
}

func regionTapAfterGlobalSurfNeverEscapesItsRegion() throws {
    let westA = try regionChannel("west-a", region: "maghreb")
    let east = try regionChannel("east", region: "indus")
    let westB = try regionChannel("west-b", region: "maghreb")
    let globalSurf = [westA, east, westB]
    let regional = [westA, westB]
    let first = try require(ReceiverRegionChoice.choose(from: regional, currentID: globalSurf[0].id, medium: .all))
    try expect(first.channel.id == westB.id)
    try expect(first.list.map(\.id) == regional.map(\.id))
    let wrapped = try require(ReceiverRegionChoice.choose(from: regional, currentID: first.channel.id, medium: .all))
    try expect(wrapped.channel.id == westA.id)
    try expect(!wrapped.list.contains(where: { $0.regionIds == ["indus"] }))
}

func regionTapPreservesMediumAndEligibleCatalogue() throws {
    let tv = try regionChannel("tv", region: "maghreb")
    let radio = try regionChannel("radio", region: "maghreb", medium: "radio")
    let radioPick = try require(ReceiverRegionChoice.choose(from: [tv, radio], currentID: tv.id, medium: .radio))
    try expect(radioPick.channel.id == radio.id && radioPick.list == [radio])
    let tvPick = try require(ReceiverRegionChoice.choose(from: [tv, radio], currentID: radio.id, medium: .tv))
    try expect(tvPick.channel.id == tv.id && tvPick.list == [tv])
    // The region dial has always fallen back to its available medium when the preferred one is absent.
    let fallback = try require(ReceiverRegionChoice.choose(from: [tv], currentID: nil, medium: .radio))
    try expect(fallback.channel == tv)
    try expect(ReceiverRegionChoice.choose(from: [], currentID: tv.id, medium: .all) == nil)
    // A withdrawn current ID cannot re-enter the list supplied by ReceiverStore's eligibility filter.
    let changed = try require(ReceiverRegionChoice.choose(from: [radio], currentID: "withdrawn", medium: .all))
    try expect(changed.channel == radio && changed.list == [radio])
}

func surfPressVisitsEveryChannelBeforeRepeating() throws {
    let channels = try (0..<5).map { try regionChannel("ch-\($0)", region: ["indus", "parsistan"][$0 % 2]) }
    let ids = Set(channels.map(\.id))
    let main = SurfChoice(medium: .all, scope: .main)
    // Shuffling is random, so many fresh histories make a lucky pass of the old behaviour impossible.
    for _ in 0..<40 {
        var history = SurfHistory()
        var onAir: Channel? = channels[2] // chosen from a region before the first Surf
        var seen: [String] = []
        for _ in 0..<(channels.count - 1) {
            let pick = try require(history.press(SurfCatalogue(channels: channels.shuffled(), missingRegions: []),
                                                 for: main, onAir: onAir))
            try expect(pick.id != onAir?.id)
            seen.append(pick.id)
            onAir = pick
        }
        try expect(Set(seen) == ids.subtracting([channels[2].id]) && seen.count == channels.count - 1)
        // The cycle is done: the next one visits all five, never opening with the channel on air.
        var next: [String] = []
        for _ in channels {
            let pick = try require(history.press(SurfCatalogue(channels: channels, missingRegions: []), for: main, onAir: onAir))
            try expect(pick.id != onAir?.id)
            next.append(pick.id)
            onAir = pick
        }
        try expect(Set(next) == ids)
        // A new pool (Beyond the atlas on) starts its own cycle: every channel, the one on air not first.
        let everywhere = SurfChoice(medium: .all, scope: .everywhere)
        let first = try require(history.press(SurfCatalogue(channels: channels, missingRegions: []), for: everywhere, onAir: onAir))
        try expect(first.id != onAir?.id)
    }
}

func surfCountsStepsAndOutlivesAFailingList() throws {
    let channels = try (0..<5).map { try regionChannel("ch-\($0)", region: "indus") }
    let main = SurfChoice(medium: .all, scope: .main)
    for _ in 0..<40 {
        // Next/previous inside the pool are visits (ReceiverTuner.step): Surf never lands on them.
        var history = SurfHistory()
        let full = SurfCatalogue(channels: channels, missingRegions: [])
        let first = try require(history.press(full, for: main, onAir: nil))
        let stepped = channels.filter { $0.id != first.id }.prefix(3)
        for channel in stepped { history.visit(channel, for: main) }
        let surfed = try require(history.press(full, for: main, onAir: stepped.last))
        try expect(surfed.id != first.id && !stepped.contains { $0.id == surfed.id })
        // A region list that never loads: once the loaded channels are spent, Surf still plays one
        // (not the one on air) instead of going dead until relaunch.
        var failing = SurfHistory()
        let partial = SurfCatalogue(channels: Array(channels.prefix(2)), missingRegions: ["parsistan"])
        var onAir: Channel?
        for _ in 0..<6 {
            let pick = try require(failing.press(partial, for: main, onAir: onAir))
            try expect(pick.id != onAir?.id)
            onAir = pick
        }
        // Nothing loaded at all: nothing to play.
        var empty = SurfHistory()
        try expect(empty.press(SurfCatalogue(channels: [], missingRegions: ["indus"]), for: main, onAir: nil) == nil)
    }
}

private func expect(_ condition: @autoclosure () throws -> Bool, file: String = #fileID, line: Int = #line) throws {
    guard try condition() else { throw AssertionFailure(description: "\(file):\(line) assertion failed") }
}
private func require<T>(_ value: T?) throws -> T {
    guard let value else { throw AssertionFailure(description: "Required value was nil") }
    return value
}
func captionRequestRejectsIdentityChangesAcrossAuthAndReply() throws {
    let request = CaptionContinuation(generation: 7, channelID: "live-a", sessionID: "lease-a")
    func allowed(_ generation: Int = 7, _ channel: String? = "live-a", _ session: String? = "lease-a",
                 on: Bool = true, cancelled: Bool = false) -> Bool {
        request.admits(generation: generation, channelID: channel, sessionID: session, on: on, cancelled: cancelled)
    }
    try expect(allowed())
    // Each can happen while token refresh or translation HTTP is suspended. None may dispatch or paint.
    try expect(!allowed(8))
    try expect(!allowed(7, "live-b"))
    try expect(!allowed(7, "live-a", "lease-b"))
    try expect(!allowed(7, nil))
    try expect(!allowed(on: false))
    try expect(!allowed(cancelled: true))
    var dispatched = 0
    let switchedDuringAuth = allowed(8, "live-b", "lease-b")
    if switchedDuringAuth { dispatched += 1 }
    try expect(dispatched == 0)
}

@main struct CoreTestRunner {
    static func main() throws {
        let tests: [(String, () throws -> Void)] = [
            ("Caption requests reject stale auth and reply identities", captionRequestRejectsIdentityChangesAcrossAuthAndReply),
            ("Exact origins and deep links", exactOriginsAndDeepLinks),
            ("Urdu and delimiter search encoding", searchPreservesUrduAndDelimiters),
            ("Private pages excluded from persistence", privatePagesNeverEnterLibrary),
            ("Bounded history and bookmark toggle", historyDeduplicatesAndHasBoundedSize),
            ("Disk round trip and corruption preservation", libraryRoundTripAndCorruptFile),
            ("Download traversal and Unicode limits", downloadNamesCannotTraverseDirectories),
            ("Downloads come only from the archive's hosts", downloadsComeOnlyFromTheArchivesHosts),
            ("Sky matches the site's KJSky (differential)", skyMatchesTheSitesJS),
            ("The sky comparator can fail", skyComparatorCanFail),
            ("A skin pick holds only in its band", skyPickHoldsOnlyInItsBand),
            ("Hour bands where the zone is not placed", skyHourBandsWhereTheZoneIsNotPlaced),
            ("The skin script for the website", skyScriptForTheWebsite),
            ("Join is offered on the US storefront only, and fails closed", joinIsOfferedOnTheUSStorefrontOnly),
            ("A page opened off the US storefront carries app=1, once", offPageOffersCarryTheAppFlag),
            ("Native rooms; every other door is the website", nativeRoomsAndEveryOtherDoorIsTheWebsite),
            ("Every live website navigation route has a destination", everyLiveWebsiteNavigationRouteHasADestination),
            ("Preview password only answers the exact HTTPS archive gate once", previewPasswordOnlyAnswersTheExactHTTPSArchiveGateOnce),
            ("A region tap after global Surf steps and wraps only within that region", regionTapAfterGlobalSurfNeverEscapesItsRegion),
            ("Surf visits every channel in its pool before any repeats", surfPressVisitsEveryChannelBeforeRepeating),
            ("Surf counts next/previous as visits and outlives a list that keeps failing", surfCountsStepsAndOutlivesAFailingList),
            ("Region taps preserve media choices and the eligible catalogue", regionTapPreservesMediumAndEligibleCatalogue),
            ("A store build leaves out the site's own Pics/Vids, Chat and Wall routes", storeBuildLeavesOutTheSitesOwnRoutes),
            ("The open chain preserves the store exclusion at every step", storeExclusionSurvivesTheOpenChain)
        ]
        for (name, run) in tests { try run(); print("PASS \(name)") }
        print("\(tests.count) tests passed")
    }
}
