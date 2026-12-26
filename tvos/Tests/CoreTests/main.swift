import Foundation

// Core tests for Khajistan for Apple TV. Foundation only, no XCTest: this file and
// KhajistanTV/Core/*.swift compile together with swiftc (see scripts/test-core.sh) and the
// first argument is the path to Tests/Fixtures/station-clock-fixture.json.

// MARK: - Harness

struct Failure: Error, CustomStringConvertible {
    let description: String
}

/// A test that could not run here (a data file is absent). Printed as SKIP, never as PASS.
struct Skip: Error {
    let reason: String
}

func expect(_ condition: @autoclosure () throws -> Bool, _ note: @autoclosure () -> String = "", line: Int = #line) throws {
    guard try condition() else {
        let text = note()
        throw Failure(description: "line \(line): expectation failed" + (text.isEmpty ? "" : " (\(text))"))
    }
}

func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ note: @autoclosure () -> String = "", line: Int = #line) throws {
    guard actual == expected else {
        let text = note()
        throw Failure(description: "line \(line): got \(actual), expected \(expected)" + (text.isEmpty ? "" : " (\(text))"))
    }
}

@discardableResult
func expectNotNil<T>(_ value: T?, _ note: @autoclosure () -> String = "", line: Int = #line) throws -> T {
    guard let value else {
        let text = note()
        throw Failure(description: "line \(line): got nil" + (text.isEmpty ? "" : " (\(text))"))
    }
    return value
}

func expectClose(_ actual: Double, _ expected: Double, tolerance: Double = 1e-6, line: Int = #line) throws {
    guard abs(actual - expected) <= tolerance else {
        throw Failure(description: "line \(line): got \(actual), expected \(expected) within \(tolerance)")
    }
}

func require<T>(_ value: T?, _ note: String = "required value was nil", line: Int = #line) throws -> T {
    guard let value else { throw Failure(description: "line \(line): \(note)") }
    return value
}

func expectThrows<E: Error & Equatable>(_ expected: E, line: Int = #line, _ body: () throws -> Void) throws {
    do {
        try body()
    } catch let thrown as E {
        guard thrown == expected else { throw Failure(description: "line \(line): threw \(thrown), expected \(expected)") }
        return
    } catch {
        throw Failure(description: "line \(line): threw \(error), expected \(expected)")
    }
    throw Failure(description: "line \(line): nothing thrown, expected \(expected)")
}

func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try JSONDecoder().decode(type, from: Data(json.utf8))
}

func jsonObject(_ json: String) throws -> [String: Any] {
    try require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any], "not a JSON object")
}

// MARK: - Clocks and paths

guard let karachiZone = TimeZone(identifier: "Asia/Karachi") else {
    print("FATAL: this system has no Asia/Karachi time zone")
    exit(2)
}
var karachi = Calendar(identifier: .gregorian)
karachi.timeZone = karachiZone

/// An instant given as a Pakistan wall-clock reading, built by Calendar so it shares no
/// arithmetic with StationClock.
func pkt(_ y: Int, _ mo: Int, _ d: Int, _ h: Int = 0, _ mi: Int = 0, _ s: Int = 0) -> Date {
    karachi.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi, second: s)) ?? Date(timeIntervalSince1970: 0)
}

func isoString(_ year: Int, _ month: Int, _ day: Int) -> String {
    "\(year)-\(month < 10 ? "0" : "")\(month)-\(day < 10 ? "0" : "")\(day)"
}

guard CommandLine.arguments.count > 1 else {
    print("usage: core-tests <path to station-clock-fixture.json>")
    exit(2)
}
let fixtureURL = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
/// <root>/tvos/Tests/Fixtures/<file> -> <root>
/// The site checkout the parity tests read. The app repo no longer sits inside it, so the old
/// <root>/tvos/... walk found nothing and every parity test skipped; KJ_ARCHIVE names it.
let repoRoot = ProcessInfo.processInfo.environment["KJ_ARCHIVE"].map { URL(fileURLWithPath: $0) }
    ?? fixtureURL.deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()

func realFile(_ relative: String) throws -> Data {
    let url = repoRoot.appendingPathComponent(relative)
    guard FileManager.default.fileExists(atPath: url.path) else { throw Skip(reason: "\(relative) is not in this checkout") }
    return try Data(contentsOf: url)
}

// MARK: - Skin

/// The first instant after `from` (stepping `step` seconds up to `limit`) at which the sun's
/// elevation at the given place crosses `degrees` upward, found by bisection on the almanac
/// formula the site uses, so the test aims at the +6 boundary itself and not at a clock time.
func risingCrossing(of degrees: Double, lat: Double, lon: Double, from: Date) throws -> Date {
    var lo = from
    var hi = from
    while Sky.elevation(at: hi, lat: lat, lon: lon) <= degrees {
        lo = hi
        hi = hi.addingTimeInterval(600)
        if hi.timeIntervalSince(from) > 86_400 { throw Failure(description: "the sun never rose past \(degrees) degrees in a day") }
    }
    for _ in 0..<40 {
        let mid = Date(timeIntervalSince1970: (lo.timeIntervalSince1970 + hi.timeIntervalSince1970) / 2)
        if Sky.elevation(at: mid, lat: lat, lon: lon) > degrees { hi = mid } else { lo = mid }
    }
    return hi
}

func skinFollowsTheSun() throws {
    let karachiZone = try require(TimeZone(identifier: "Asia/Karachi"))
    let place = try require(Sky.position(zone: "Asia/Karachi"))
    // Noon is day and midnight is grove: no clock bands involved, the sun is far above or below.
    try expectEqual(Sky.theme(at: pkt(2026, 10, 10, 12, 0), timeZone: karachiZone), .day)
    try expectEqual(Sky.theme(at: pkt(2026, 10, 10, 0, 0), timeZone: karachiZone), .grove)
    try expectEqual(Skin.current(at: pkt(2026, 10, 10, 12, 0), calendar: karachi), .day)
    // The sun at about 0 degrees, sunrise: smut. Found on the almanac, then read back through the rule.
    let sunrise = try risingCrossing(of: 0, lat: place.lat, lon: place.lon, from: pkt(2026, 10, 10, 0, 0))
    try expect(abs(Sky.elevation(at: sunrise, lat: place.lat, lon: place.lon)) < 0.01, "sunrise elevation")
    try expectEqual(Sky.theme(at: sunrise, timeZone: karachiZone), .smut, "sun at 0 degrees")
    // Either side of +6: the sun a minute below it is smut and a minute above it is day, and the
    // elevations say so. Both are well inside the twilight band for the clock-hour rule too, so a
    // clock-band implementation fails one of them.
    let six = try risingCrossing(of: 6, lat: place.lat, lon: place.lon, from: pkt(2026, 10, 10, 0, 0))
    let below = six.addingTimeInterval(-60), above = six.addingTimeInterval(60)
    try expect(Sky.elevation(at: below, lat: place.lat, lon: place.lon) < 6, "below +6")
    try expect(Sky.elevation(at: above, lat: place.lat, lon: place.lon) > 6, "above +6")
    try expectEqual(Sky.theme(at: below, timeZone: karachiZone), .smut, "just under +6")
    try expectEqual(Sky.theme(at: above, timeZone: karachiZone), .day, "just over +6")
    // The night edge is -6, as on the site: smut just above it, grove just below.
    var minusSix = try risingCrossing(of: -6, lat: place.lat, lon: place.lon, from: pkt(2026, 10, 10, 0, 0))
    try expectEqual(Sky.theme(at: minusSix.addingTimeInterval(60), timeZone: karachiZone), .smut, "just over -6")
    minusSix = minusSix.addingTimeInterval(-60)
    try expectEqual(Sky.theme(at: minusSix, timeZone: karachiZone), .grove, "just under -6")
    // Whose sky it is follows the zone: the instant of 12:00 in Karachi is 00:00 the same day in Los Angeles.
    let la = try require(TimeZone(identifier: "America/Los_Angeles"))
    try expectEqual(Sky.theme(at: pkt(2026, 10, 10, 12, 0), timeZone: la), .grove)
    // A zone with no place in the table (UTC) falls back to the site's hour bands.
    let utc = try require(TimeZone(identifier: "UTC"))
    var cal = Calendar(identifier: .gregorian); cal.timeZone = utc
    func at(_ h: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: 10, day: 10, hour: h)) ?? .distantPast }
    try expectEqual([4, 5, 7, 8, 16, 17, 19, 20].map { Sky.theme(at: at($0), timeZone: utc) },
                    [.grove, .smut, .smut, .day, .day, .smut, .smut, .grove])
}

func skinColours() throws {
    try expectEqual([Skin.day.groundHex, Skin.day.inkHex, Skin.day.liftHex], [0xF3FB04, 0x000000, 0xFFFFA0])
    try expectEqual([Skin.grove.groundHex, Skin.grove.inkHex, Skin.grove.liftHex], [0x186409, 0xF3FB04, 0x004A00])
    try expectEqual([Skin.smut.groundHex, Skin.smut.inkHex, Skin.smut.liftHex], [0xC11B6B, 0xF3FB04, 0x8F1350])
    try expectEqual(Skin.allCases.map(\.accentHex), [0x186409, 0xF3FB04, 0xF3FB04])
    try expectEqual(Skin.allCases.map(\.bandHex), [0x186409, 0x002800, 0x6E003F])
    try expectEqual(Skin.allCases.map(\.mapDeepHex), [0x006F00, 0x7E9B45, 0x006F00])
    try expectEqual([Skin.mapTintHex, Skin.onBandHex], [0x7E9B45, 0xF3FB04])
    try expectEqual(Skin.allCases.map(\.rawValue), ["day", "grove", "smut"])
    let encoded = try JSONEncoder().encode([Skin.grove])
    try expectEqual(try JSONDecoder().decode([Skin].self, from: encoded), [.grove])
}

func skinChoiceResolvesAutomaticAndFixed() throws {
    try expectEqual(SkinChoice.allCases.map(\.label), ["Automatic", "Day", "Grove", "Smut"])
    // The skin button walks the website's order and comes back round.
    try expectEqual([Skin.day, .grove, .smut].map(\.next), [.grove, .smut, .day])
    // Stored values: absent, empty, the retired skins and a wrong case all read as Automatic.
    for stored in [nil, "", "night", "dawn", "Grove", "auto", "DAY"] as [String?] {
        try expectEqual(SkinChoice(stored: stored), .automatic, String(describing: stored))
    }
    for choice in SkinChoice.allCases { try expectEqual(SkinChoice(stored: choice.rawValue), choice) }
    // Automatic is the sun's skin: Karachi at noon, at midnight and at sunrise (sun near 0 degrees).
    let karachiZone = try require(TimeZone(identifier: "Asia/Karachi"))
    let place = try require(Sky.position(zone: "Asia/Karachi"))
    let sunrise = try risingCrossing(of: 0, lat: place.lat, lon: place.lon, from: pkt(2026, 10, 5, 0, 0))
    for (when, skin) in [(pkt(2026, 10, 5, 12, 30), Skin.day), (pkt(2026, 10, 5, 0, 30), .grove), (sunrise, .smut)] {
        try expectEqual(SkinChoice.automatic.skin(at: when, calendar: karachi), skin, "automatic at \(when)")
        try expectEqual(SkinChoice.automatic.skin(at: when, calendar: karachi), Sky.theme(at: when, timeZone: karachiZone))
    }
    // A fixed choice holds through every hour of the day, whatever the sky says.
    for choice in [SkinChoice.day, .grove, .smut] {
        let want = Skin(rawValue: choice.rawValue)
        for hour in 0..<24 {
            try expectEqual(choice.skin(at: pkt(2026, 10, 5, hour, 0), calendar: karachi), want, "\(choice) at \(hour)")
        }
    }
    // The negative case: a fixed choice is not Automatic in disguise. Grove at noon is not the noon skin.
    try expect(SkinChoice.grove.skin(at: pkt(2026, 10, 5, 12, 0), calendar: karachi) != SkinChoice.automatic.skin(at: pkt(2026, 10, 5, 12, 0), calendar: karachi))
}

// MARK: - Deep links

func deepLinksParse() throws {
    let cases: [(String, DeepLink)] = [
        ("khajistan://receiver", .receiver),
        ("khajistan://receiver/", .receiver),
        ("KHAJISTAN://Receiver", .receiver),
        ("khajistan://receiver/indus", .region("indus")),
        ("khajistan://receiver/egypt-nile", .region("egypt-nile")),
        ("khajistan://receiver/indus/", .region("indus")),
        ("khajistan://transmission", .transmission),
        ("khajistan://transmission/1", .channel(1)),
        ("khajistan://transmission/2", .channel(2)),
        ("khajistan://transmission/3", .channel(3)),
        ("khajistan://transmission/4", .channel(4)),
        ("khajistan://transmission/5", .channel(5)),
        ("khajistan://transmission/6", .channel(6)),
        ("khajistan://transmission/7", .channel(7)),
        ("khajistan://transmission/99", .channel(99)),   // a number's shape; the schedule says if it exists
    ]
    for (text, link) in cases {
        try expectEqual(DeepLink(url: try require(URL(string: text))), link, text)
    }
    // Every link the extension builds reads back as itself.
    for link in [DeepLink.receiver, .region("indus"), .region("central-asia"), .transmission] + (1...7).map(DeepLink.channel) {
        try expectEqual(DeepLink(url: link.url), link, link.url.absoluteString)
    }
    // A region id that is not one does not become a link to it.
    try expectEqual(DeepLink.region("../x").url, DeepLink.receiver.url)
}

func deepLinksRefuse() throws {
    let refused = [
        "https://receiver/indus",                 // another scheme
        "khajistan://",                           // no host
        "khajistan://library",                    // a screen the app does not have
        // The rooms an App Store build leaves out (App/StoreBuild.swift, owner 2026-10-06) are
        // Section names here, so a link must never be able to name one: the top bar and the
        // launch argument both refuse them, and so must the only outside entry, this parse.
        // The TV takes no open?url= links of the phone's kind either.
        "khajistan://picsvids",
        "khajistan://chat",
        "khajistan://wall",
        "khajistan://open?url=https://khajistan-archive.pages.dev/chat",
        "khajistan://receiver/indus/extra",       // too deep
        "khajistan://receiver//indus",
        "khajistan://receiver/Indus",             // ids are lower case
        "khajistan://receiver/-indus",
        "khajistan://receiver/in--dus",
        "khajistan://receiver/in%20dus",
        "khajistan://transmission/100",           // past any channel number
        "khajistan://transmission/07",
        "khajistan://transmission/-7",
        "khajistan://transmission/0",
        "khajistan://transmission/01",
        "khajistan://transmission/+1",
        "khajistan://transmission/one",
        "khajistan://receiver?region=indus",      // no query
        "khajistan://receiver#indus",             // no fragment
        "khajistan://user@receiver",              // no user
        "khajistan://receiver:80",                // no port
    ]
    for text in refused {
        try expectEqual(DeepLink(url: try require(URL(string: text), text)), nil, text)
    }
}

// MARK: - Receiver index

let indexJSON = #"""
{"schemaVersion":"2.0.0",
 "regions":[
  {"id":"indus","label":"Indus","kind":"state","tier":"heartbeat"},
  {"id":"kurdistan","label":"Kurdistan","kind":"people","tier":"core","states":["anatolia"]},
  {"id":"anatolia","label":"Anatolia","kind":"state","tier":"core"},
  {"id":"nusantara","label":"Nusantara","kind":"state","tier":"islamicate","within":["x"]},
  {"id":"khorasan","label":"Khorasan","kind":"state","tier":"heartbeat"}],
 "totals":{"channels":10,"live":9,"byMedium":{"radio":6,"tv":3,"camera":1},"onLoad":8},
 "regionFiles":{
  "indus":"/data/open-frequencies/regions/indus.json",
  "anatolia":"/data/open-frequencies/regions/anatolia.json",
  "nusantara":"/data/open-frequencies/regions/nusantara.json",
  "unfiled":"/data/open-frequencies/regions/unfiled.json",
  "khorasan":"//evil.example/x.json"},
 "cameraFiles":{"anatolia":"/data/open-frequencies/regions/anatolia-camera.json"},
 "regionCounts":{
  "indus":{"channels":3,"live":3,"byMedium":{"tv":1,"radio":2}},
  "anatolia":{"channels":150,"live":150,"byMedium":{"tv":65,"radio":61,"camera":24}},
  "nusantara":{"channels":2,"live":2,"byMedium":{"radio":1,"camera":1,"tv":0}},
  "tvonly":{"channels":1,"live":1,"byMedium":{"tv":1}},
  "cams":{"channels":2,"live":2,"byMedium":{"camera":2}},
  "unfiled":{"channels":0,"live":0,"byMedium":{}}},
 "opening":[{"id":"x"}]}
"""#

func receiverIndexRegionsAndLines() throws {
    let index = try decode(ReceiverIndex.self, indexJSON)
    try expectEqual(index.regions.count, 5)
    // Index order, and only regions that have a shard file: kurdistan has none.
    try expectEqual(index.listedRegions.map(\.id), ["indus", "anatolia", "nusantara", "khorasan"])
    try expectEqual(index.listedRegions.first, ReceiverIndex.Region(id: "indus", label: "Indus", kind: "state", tier: "heartbeat"))
    try expectEqual(index.totals.channels, 10)
    try expectEqual(index.totals.byMedium["tv"], 3)

    try expectEqual(index.shardURL(regionId: "indus")?.absoluteString, "https://khajistan-archive.pages.dev/data/open-frequencies/regions/indus.json")
    try expectEqual(index.shardURL(regionId: "kurdistan"), nil)
    try expectEqual(index.shardURL(regionId: "nowhere"), nil)
    // A protocol-relative path would leave the site; it is refused rather than followed.
    try expectEqual(index.shardURL(regionId: "khorasan"), nil)
    try expectEqual(index.cameraURL(regionId: "anatolia")?.absoluteString, "https://khajistan-archive.pages.dev/data/open-frequencies/regions/anatolia-camera.json")
    try expectEqual(index.cameraURL(regionId: "indus"), nil)

    try expectEqual(index.mediumLine(regionId: "anatolia"), "65 television · 61 radio · 24 cameras")
    try expectEqual(index.mediumLine(regionId: "indus"), "1 television · 2 radio")
    try expectEqual(index.mediumLine(regionId: "nusantara"), "1 radio · 1 camera")
    try expectEqual(index.mediumLine(regionId: "tvonly"), "1 television")
    try expectEqual(index.mediumLine(regionId: "cams"), "2 cameras")
    try expectEqual(index.mediumLine(regionId: "unfiled"), "")
    try expectEqual(index.mediumLine(regionId: "kurdistan"), "")
}

func receiverIndexWithoutCameraFiles() throws {
    let object = try jsonObject(indexJSON)
    var trimmed = object
    trimmed.removeValue(forKey: "cameraFiles")
    let index = try JSONDecoder().decode(ReceiverIndex.self, from: try JSONSerialization.data(withJSONObject: trimmed))
    try expectEqual(index.cameraFiles, nil)
    try expectEqual(index.cameraURL(regionId: "anatolia"), nil)
    try expectEqual(index.shardURL(regionId: "indus") != nil, true)
}

// MARK: - Channels

let channelJSON = #"""
{"id":"pk-radio-1","slug":"pk-radio-1","legacyIds":["a"],"name":"Radio One","nativeName":"ریڈیو","mediaType":"radio",
 "primaryLanguage":"Urdu","regionIds":["indus"],"country":"Pakistan","territory":"Punjab","broadcaster":"Radio Pakistan",
 "officialWebsite":null,"streams":[{"id":"pk-radio-1-primary","format":"hls","cors":null},{"id":"pk-radio-1-backup","format":"hls","cors":true}],
 "activeStreamId":"pk-radio-1-backup","attributionText":"Radio Pakistan","publicationStatus":"published","healthStatus":"online",
 "manualDisabled":false,"description":"d","genres":["news"]}
"""#

/// The channel above with some keys replaced (NSNull() makes a key null) and some removed.
func channelWith(_ overrides: [String: Any] = [:], removing keys: [String] = []) throws -> Channel {
    var object = try jsonObject(channelJSON)
    for (key, value) in overrides { object[key] = value }
    for key in keys { object.removeValue(forKey: key) }
    return try JSONDecoder().decode(Channel.self, from: try JSONSerialization.data(withJSONObject: object))
}

func channelDecodesAndFindsItsActiveStream() throws {
    let channel = try channelWith()
    try expectEqual(channel.id, "pk-radio-1")
    try expectEqual(channel.nativeName, "ریڈیو")
    try expectEqual(channel.activeStream?.id, "pk-radio-1-backup")
    try expectEqual(channel.activeStream?.format, "hls")
    try expectEqual(channel.genres ?? [], ["news"])
    try expectEqual(try channelWith(["activeStreamId": NSNull()]).activeStream, nil)
    try expectEqual(try channelWith(["activeStreamId": "nope"]).activeStream, nil)
    // Every optional field may be absent or null.
    let bare = try channelWith(removing: ["nativeName", "primaryLanguage", "regionIds", "country", "territory", "broadcaster",
                                          "activeStreamId", "attributionText", "publicationStatus", "healthStatus",
                                          "manualDisabled", "description", "genres"])
    try expectEqual(bare.activeStream, nil)
    try expectEqual(bare.place, "")
    try expectEqual(try channelWith(["genres": NSNull(), "nativeName": NSNull()]).genres, nil)
}

func channelPlaceDropsWhatIsNotKnown() throws {
    try expectEqual(try channelWith().place, "Pakistan · Urdu")
    try expectEqual(try channelWith(["primaryLanguage": "Not yet verified"]).place, "Pakistan")
    try expectEqual(try channelWith(["primaryLanguage": NSNull()]).place, "Pakistan")
    try expectEqual(try channelWith(["country": ""]).place, "Urdu")
    try expectEqual(try channelWith(["country": NSNull(), "primaryLanguage": NSNull()]).place, "")
    try expectEqual(try channelWith(["country": "Iran", "primaryLanguage": "  "]).place, "Iran")
    try expectEqual(try channelWith(["country": "", "primaryLanguage": "Not yet verified"]).place, "")
}


// MARK: - Eligibility

func eligibilityChannel(_ id: String, name: String? = nil, publication: String? = "published", disabled: Bool? = false,
                        health: String? = "online", streams: [String] = ["s1"], active: String? = "s1") throws -> Channel {
    var object: [String: Any] = [
        "id": id, "name": name ?? id, "mediaType": "radio",
        "streams": streams.map { ["id": $0, "format": "hls"] },
    ]
    if let publication { object["publicationStatus"] = publication }
    if let disabled { object["manualDisabled"] = disabled }
    if let health { object["healthStatus"] = health }
    if let active { object["activeStreamId"] = active }
    return try JSONDecoder().decode(Channel.self, from: try JSONSerialization.data(withJSONObject: object))
}

func healthOlderThanTwoHoursIsNotFresh() throws {
    let written = try require(ISO8601DateFormatter().date(from: "2026-11-01T13:23:05Z"))
    func health(_ at: String?) throws -> Health {
        let stamp = at.map { #","generatedAt":"\#($0)""# } ?? ""
        return try decode(Health.self, #"{"results":[]"# + stamp + "}")
    }
    // The live file's form: six fractional digits.
    let live = try health("2026-11-01T13:23:05.398418Z")
    try expect(live.isFresh(at: written))
    try expect(live.isFresh(at: written + Health.maximumAge - 1))
    try expect(!live.isFresh(at: written + Health.maximumAge + 1))
    // 13 days old, as the site served it on 2026-11-14.
    try expect(!live.isFresh(at: written + 13 * 86_400))
    try expect(try health("2026-11-01T13:23:05Z").isFresh(at: written + 60))
    try expect(!(try health(nil)).isFresh(at: written))
    try expect(!(try health("yesterday")).isFresh(at: written))
    try expectEqual(Health.maximumAge, 7200)
}

func nextLiveSkipsDeadChannelsAndWraps() throws {
    let list = try ["a", "b", "c", "d"].map { try eligibilityChannel($0) }
    try expectEqual(ReceiverRules.nextLive(after: "a", in: list, dead: [])?.id, "b")
    try expectEqual(ReceiverRules.nextLive(after: "a", in: list, dead: ["a", "b"])?.id, "c")
    try expectEqual(ReceiverRules.nextLive(after: "c", in: list, dead: ["c", "d"])?.id, "a")
    // Every other channel failed: nothing to move to, and never the dead one again.
    try expect(ReceiverRules.nextLive(after: "b", in: list, dead: ["a", "b", "c", "d"]) == nil)
    try expect(ReceiverRules.nextLive(after: "b", in: list, dead: ["a", "c", "d"]) == nil)
    try expect(ReceiverRules.nextLive(after: "a", in: [list[0]], dead: []) == nil)
    try expect(ReceiverRules.nextLive(after: "a", in: [], dead: []) == nil)
    // A channel the list does not hold starts at the top.
    try expectEqual(ReceiverRules.nextLive(after: "z", in: list, dead: ["a"])?.id, "b")
    try expect(ReceiverRules.isAccountGate(httpStatus: 401) && ReceiverRules.isAccountGate(httpStatus: 403))
    try expect(!ReceiverRules.isAccountGate(httpStatus: 404) && !ReceiverRules.isAccountGate(httpStatus: 500))
}

func surfPlanSkipsDeadChannelsWithoutSpendingTheWalk() throws {
    let channels = try ["a", "b", "c"].map { try eligibilityChannel($0) }
    let choice = SurfChoice(medium: .all, scope: .main)
    var history = SurfHistory()
    history.update(SurfCatalogue(channels: channels, missingRegions: []), for: choice)
    // `plan` is non-mutating, so the compiler holds that it spends nothing; this shows the walk it
    // leaves is still whole: all three channels, each once.
    let first = try require(history.plan(for: choice, skipping: []))
    var untouched = history
    try expectEqual(Set((0..<3).compactMap { _ in untouched.next(for: choice)?.id }), ["a", "b", "c"])
    // Every other channel dead: the plan passes them over and lands on the live one.
    let live = first.channel.id
    let dead = Set(["a", "b", "c"]).subtracting([live])
    var walked = history
    walked.take(first.cycle, for: choice)
    let again = try require(walked.plan(for: choice, skipping: dead.union([live]).subtracting([live])))
    try expectEqual(again.channel.id, live)   // a new cycle, past the dead two
    // All dead: no plan, even though the catalogue is complete and would cycle for ever.
    try expect(history.plan(for: choice, skipping: ["a", "b", "c"]) == nil)
    try expect(SurfHistory().plan(for: choice, skipping: []) == nil)
    // One channel, and it is on air: Surf has no other to pick. Off air, that one channel is the pick.
    var single = SurfHistory()
    let only = SurfCatalogue(channels: [channels[0]], missingRegions: [])
    try expect(single.press(only, for: choice, onAir: channels[0]) == nil, "the channel on air is never the pick")
    try expect(single.press(only, for: choice, onAir: nil)?.id == "a", "a single channel not on air is still picked")
}

func eligibilityKeepsTheGoodAndDropsEachWithdrawal() throws {
    let channels: [Channel] = [
        // kept
        try eligibilityChannel("good"),
        try eligibilityChannel("publication-absent", publication: nil),
        try eligibilityChannel("disabled-absent", disabled: nil),
        try eligibilityChannel("ratio-at-bar"),
        try eligibilityChannel("ratio-null"),
        try eligibilityChannel("health-feed-outranks-channel", health: "offline"),
        try eligibilityChannel("degraded", health: "degraded"),
        // dropped
        try eligibilityChannel("denied"),
        try eligibilityChannel("off-air"),
        try eligibilityChannel("offline-by-feed"),
        try eligibilityChannel("offline-by-channel", health: "offline"),
        try eligibilityChannel("blocked-by-feed"),
        try eligibilityChannel("blocked-by-channel", health: "blocked"),
        try eligibilityChannel("manually-disabled", disabled: true),
        try eligibilityChannel("draft", publication: "draft"),
        try eligibilityChannel("no-active-stream", active: nil),
        try eligibilityChannel("active-stream-matches-nothing", active: "zzz"),
        try eligibilityChannel("slow-0-2"),
        try eligibilityChannel("slow-0-49"),
    ]
    let denylist = try decode(Denylist.self, #"{"disabledChannelIds":["denied"],"reasonCodes":{}}"#)
    let offAir = try decode(OffAir.self, #"{"offAirChannelIds":["off-air"]}"#)
    let health = try decode(Health.self, #"""
    {"results":[
     {"channelId":"offline-by-feed","status":"offline","deliveryRatio":3.0},
     {"channelId":"blocked-by-feed","status":"blocked","deliveryRatio":null},
     {"channelId":"health-feed-outranks-channel","status":"online","deliveryRatio":1.0},
     {"channelId":"slow-0-2","status":"online","deliveryRatio":0.2},
     {"channelId":"slow-0-49","status":"online","deliveryRatio":0.49},
     {"channelId":"ratio-at-bar","status":"online","deliveryRatio":0.5},
     {"channelId":"ratio-null","status":"online","deliveryRatio":null}]}
    """#)
    let controls = Controls(denylist: denylist, offAir: offAir, health: health)
    try expectEqual(controls.denied, ["denied", "off-air"])
    try expectEqual(controls.health.count, 7)
    let kept = ReceiverRules.eligible(channels, controls: controls).map(\.id)
    try expectEqual(Set(kept), ["good", "publication-absent", "disabled-absent", "ratio-at-bar", "ratio-null",
                                "health-feed-outranks-channel", "degraded"])
    try expectEqual(kept.count, 7)
    // Without any feed nothing is withdrawn by a feed: only the channels' own fields count.
    let bare = ReceiverRules.eligible(channels, controls: .empty).map(\.id)
    try expectEqual(Set(bare), ["good", "publication-absent", "disabled-absent", "ratio-at-bar", "ratio-null", "degraded",
                                "denied", "off-air", "offline-by-feed", "blocked-by-feed", "slow-0-2", "slow-0-49"])
    try expectEqual(bare.count, 12)
}

func eligibilityKeepsADuplicateOnceAndSortsByName() throws {
    let channels: [Channel] = [
        try eligibilityChannel("dup", name: "Dup"),
        try eligibilityChannel("dup", name: "Dup"),
        // The first copy is ineligible, so the second is the one kept.
        try eligibilityChannel("dup2", name: "Dup Two", health: "offline"),
        try eligibilityChannel("dup2", name: "Dup Two", streams: ["s1", "s2"], active: "s2"),
        try eligibilityChannel("z", name: "zeta"),
        try eligibilityChannel("a", name: "Alpha"),
        try eligibilityChannel("b", name: "beta"),
        try eligibilityChannel("r10", name: "Radio 10"),
        try eligibilityChannel("r2", name: "Radio 2"),
    ]
    let result = ReceiverRules.eligible(channels, controls: .empty)
    try expectEqual(result.map(\.id).filter { $0.hasPrefix("dup") }.sorted(), ["dup", "dup2"])
    try expectEqual(result.count, 7)
    // The kept dup2 is the online copy (its active stream is s2), not the offline first one.
    try expectEqual(result.first { $0.id == "dup2" }?.activeStream?.id, "s2")
    try expectEqual(result.map(\.name), ["Alpha", "beta", "Dup", "Dup Two", "Radio 2", "Radio 10", "zeta"])
    try expectEqual(ReceiverRules.eligible([], controls: .empty).count, 0)
}

func controlsFoldTheFeedsAndLastHealthRecordWins() throws {
    let denylist = try decode(Denylist.self, #"{"disabledChannelIds":["a","b"]}"#)
    let offAir = try decode(OffAir.self, #"{"offAirChannelIds":["b","c"]}"#)
    try expectEqual(Controls(denylist: denylist, offAir: offAir, health: nil).denied, ["a", "b", "c"])
    try expectEqual(Controls(denylist: denylist, offAir: nil, health: nil).denied, ["a", "b"])
    try expectEqual(Controls(denylist: nil, offAir: offAir, health: nil).denied, ["b", "c"])
    try expectEqual(Controls.empty.denied.count + Controls.empty.health.count, 0)
    let health = try decode(Health.self, #"{"results":[{"channelId":"x","status":"offline"},{"channelId":"x","status":"online","deliveryRatio":2.5}]}"#)
    let controls = Controls(denylist: nil, offAir: nil, health: health)
    try expectEqual(controls.health["x"]?.status, "online")
    try expectEqual(controls.health["x"]?.deliveryRatio, 2.5)
}

func tiersAndMediumLabels() throws {
    try expectEqual(ReceiverRules.tiersOnByDefault, ["heartbeat", "core"])
    try expect(!ReceiverRules.tiersOnByDefault.contains("islamicate"))
    try expectEqual(ReceiverRules.mediumLabel("tv"), "Television")
    try expectEqual(ReceiverRules.mediumLabel("radio"), "Radio")
    try expectEqual(ReceiverRules.mediumLabel("camera"), "Cameras")
    try expectEqual(ReceiverRules.mediumLabel("film"), "Film")
    try expectEqual(ReceiverRules.mediumLabel("VOD"), "VOD")
    try expectEqual(ReceiverRules.mediumLabel(""), "")
}

// MARK: - Carrier

func carrierURLEncodesTheStreamID() throws {
    let plain = ReceiverRules.carrierURL(streamID: "anatolia-t-rkiye-4u-tv-720p-primary")
    try expectEqual(plain.absoluteString, "https://khajistan-archive.pages.dev/api/frequency?stream=anatolia-t-rkiye-4u-tv-720p-primary")
    // An opaque id is data: no character of it may become query or fragment syntax.
    for awkward in ["station+1&x=#fragment", "a b/c?d=e", "100%", "تهران", "a.b_c~d-e"] {
        let url = ReceiverRules.carrierURL(streamID: awkward)
        let parts = try require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        try expectEqual(parts.queryItems, [URLQueryItem(name: "stream", value: awkward)], awkward)
        try expectEqual(parts.fragment, nil, awkward)
        try expectEqual(parts.path, "/api/frequency", awkward)
    }
    try expect(ReceiverRules.carrierURL(streamID: "station+1&x=#fragment").absoluteString.hasSuffix("stream=station%2B1%26x%3D%23fragment"))
}

func gateOutcomes() throws {
    let next = "/data/open-frequencies/receiver-index.json"
    func outcome(_ status: Int, _ path: String?, _ cookie: Bool) -> ReceiverRules.GateOutcome {
        ReceiverRules.gateOutcome(status: status, landedOn: path, next: next, cookieSet: cookie)
    }
    try expectEqual(outcome(200, next, true), .signedIn)
    // Landed on the index without the cookie: not signed in, and not a refusal either.
    try expectEqual(outcome(200, next, false), .tryLater)
    try expectEqual(outcome(200, "/gate", false), .refused)
    try expectEqual(outcome(200, "/gate.html", false), .refused)
    // A throttle, an outage, a captive portal or a moved host never marks a password refused.
    try expectEqual(outcome(429, "/gate", false), .tryLater)
    try expectEqual(outcome(503, next, false), .tryLater)
    try expectEqual(outcome(200, "/", true), .tryLater)
    try expectEqual(outcome(200, "/login", false), .tryLater)
    try expectEqual(outcome(200, nil, false), .tryLater)
}

func carrierAnswerIsValidated() throws {
    let url = try ReceiverRules.carrier(from: Data(#"{"stream":"s","url":"https://example.com/live/index.m3u8"}"#.utf8))
    try expectEqual(url.absoluteString, "https://example.com/live/index.m3u8")
    for rejected in [#"{"url":"http://example.com/x"}"#, #"{"url":"https://user:pass@example.com/x"}"#,
                     #"{"url":"https://user@example.com/x"}"#, #"{"url":"ftp://example.com/x"}"#] {
        try expectThrows(CarrierError.rejected) { _ = try ReceiverRules.carrier(from: Data(rejected.utf8)) }
    }
    for malformed in [#"{"url":null}"#, "{}", "not json", #"{"url":""}"#, #"{"url":7}"#, ""] {
        try expectThrows(CarrierError.malformed) { _ = try ReceiverRules.carrier(from: Data(malformed.utf8)) }
    }
}

func validCarrierRules() throws {
    func valid(_ text: String) throws -> Bool { ReceiverRules.validCarrier(try require(URL(string: text), text)) }
    try expectEqual(try valid("https://example.com/a.m3u8"), true)
    try expectEqual(try valid("HTTPS://EXAMPLE.COM/a"), true)
    try expectEqual(try valid("https://example.com:8443/a?x=1"), true)
    for bad in ["http://example.com/a", "https://user:pass@example.com/a", "https://user@example.com/a",
                "ftp://example.com/a", "file:///etc/passwd", "https:/just-a-path", "mailto:a@example.com", "example.com/a"] {
        try expectEqual(try valid(bad), false, bad)
    }
}

// MARK: - Transmission

let supabasePlay = "https://qojysegeddztsxdmhjfb.supabase.co/functions/v1/tv-play?id=tvx-d35cdf39-aman-and-yane-greece-video"
let streamUID = "625a05145f897f6a3fd10d4f67643384"
let streamHostURL = "https://customer-0svgnorro16tedsf.cloudflarestream.com"

func refusalsAreAskedAgainOnlyWhenTheAnswerCanChange() throws {
    // Asked again: the on-air disagreement, every 5xx, a rate limit, no answer at all.
    for (status, reason) in [(403, Optional(Refusal.notOnAir)), (503, "schedule unavailable"), (502, nil), (429, nil), (0, nil)] {
        try expectEqual(Refusal.retryIn(status: status, reason: reason, attempt: 0), 15, "\(status) \(reason ?? "-")")
    }
    // Not asked again; the near miss is the other 403.
    for (status, reason) in [(401, Optional<String>.none), (400, nil), (404, nil), (403, "not on the schedule"), (403, nil)] {
        try expect(Refusal.retryIn(status: status, reason: reason, attempt: 0) == nil, "\(status) \(reason ?? "-")")
    }
    // Bounded: five tries, then Try again.
    try expectEqual((0...5).map { Refusal.retryIn(status: 503, reason: nil, attempt: $0) }, [15, 45, 120, 300, 600, nil])
    try expectEqual(Refusal.reason(from: Data(#"{"error":"not on air now"}"#.utf8)), Refusal.notOnAir)
    try expect(Refusal.reason(from: Data("<html>".utf8)) == nil)
}

func transmissionRoutesTheThreeShapes() throws {
    try expectEqual(Transmission.route(for: supabasePlay), .tvPlay(try require(URL(string: supabasePlay))))
    try expectEqual(Transmission.route(for: "https://qojysegeddztsxdmhjfb.supabase.co:443/functions/v1/tv-play?id=x"),
                    .tvPlay(try require(URL(string: "https://qojysegeddztsxdmhjfb.supabase.co:443/functions/v1/tv-play?id=x"))))
    try expectEqual(Transmission.route(for: "\(streamHostURL)/\(streamUID)/manifest/video.m3u8"),
                    .stream(uid: streamUID, suffix: "manifest/video.m3u8"))
    for direct in ["https://example.com/live/index.m3u8",
                   "https://qojysegeddztsxdmhjfb.supabase.co/storage/v1/object/public/audio/climate-change-ramzan-96.mp3"] {
        try expectEqual(Transmission.route(for: direct), .direct(try require(URL(string: direct))), direct)
    }
}

func transmissionNeverSendsTheTokenToAnotherHost() throws {
    // Only the exact Supabase origin and exact function path get a bearer token. Anything that
    // merely looks like it is a plain URL to play, never a route that carries credentials.
    for lookalike in ["https://qojysegeddztsxdmhjfb.supabase.co.evil.example/functions/v1/tv-play?id=x",
                      "https://evil.example/functions/v1/tv-play?id=x",
                      "https://qojysegeddztsxdmhjfb.supabase.co:8443/functions/v1/tv-play?id=x",
                      "https://qojysegeddztsxdmhjfb.supabase.co/functions/v1/tv-play/?id=x",
                      "https://qojysegeddztsxdmhjfb.supabase.co/functions/v1/tv-play-other?id=x",
                      "https://qojysegeddztsxdmhjfb.supabase.co/functions/v1/tv-stream-token?uid=\(streamUID)"] {
        try expectEqual(Transmission.route(for: lookalike), .direct(try require(URL(string: lookalike))), lookalike)
    }
    let lookalikeStream = "https://customer-0svgnorro16tedsf.cloudflarestream.com.evil.example/\(streamUID)/manifest/video.m3u8"
    try expectEqual(Transmission.route(for: lookalikeStream), .direct(try require(URL(string: lookalikeStream))))
}

func transmissionRejects() throws {
    let rejects = [
        "http://qojysegeddztsxdmhjfb.supabase.co/functions/v1/tv-play?id=x",
        "http://\(streamHostURL.dropFirst(8))/\(streamUID)/manifest/video.m3u8",
        "http://example.com/a.mp4",
        "https://user:pass@example.com/a.mp4",
        "https://user@example.com/a.mp4",
        "https://:pass@example.com/a.mp4",
        "https://user:pass@qojysegeddztsxdmhjfb.supabase.co/functions/v1/tv-play?id=x",
        // The stream host serves exactly /<32 lowercase hex>/manifest/video.m3u8.
        "\(streamHostURL)/\(streamUID)/manifest/audio.m3u8",
        "\(streamHostURL)/\(streamUID)/manifest/video.m3u8/extra",
        "\(streamHostURL)/\(streamUID)/manifest/video.m3u8/",
        "\(streamHostURL)/\(streamUID.uppercased())/manifest/video.m3u8",
        "\(streamHostURL)/\(streamUID)0/manifest/video.m3u8",
        "\(streamHostURL)/\(streamUID.dropLast())/manifest/video.m3u8",
        "\(streamHostURL)/\(streamUID.dropLast())g/manifest/video.m3u8",
        "\(streamHostURL)/\(streamUID)/video.m3u8",
        "\(streamHostURL)/a/\(streamUID)/manifest/video.m3u8",
        "\(streamHostURL)/",
        streamHostURL,
        "javascript:alert(1)", "file:///etc/passwd", "ftp://example.com/a", "not a url", "", "https://", "//example.com/a",
    ]
    for text in rejects { try expectEqual(Transmission.route(for: text), nil, text) }
}

func transmissionRequests() throws {
    let play = try require(Transmission.route(for: supabasePlay))
    let request = try require(Transmission.request(for: play, accessToken: "tok-1"))
    try expectEqual(request.url?.absoluteString, supabasePlay)
    try expectEqual(request.httpMethod, "GET")
    try expectEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer tok-1")
    try expectEqual(request.value(forHTTPHeaderField: "apikey"), KJConfig.anonKey)
    try expectEqual(request.value(forHTTPHeaderField: "User-Agent"), KJConfig.userAgent)
    try expectEqual(request.cachePolicy, .reloadIgnoringLocalAndRemoteCacheData)
    try expectEqual(request.httpBody, nil)

    let stream = try require(Transmission.request(for: .stream(uid: streamUID, suffix: "manifest/video.m3u8"), accessToken: "tok-2"))
    try expectEqual(stream.url?.absoluteString, "https://qojysegeddztsxdmhjfb.supabase.co/functions/v1/tv-stream-token?uid=\(streamUID)")
    try expectEqual(stream.httpMethod, "GET")
    try expectEqual(stream.value(forHTTPHeaderField: "Authorization"), "Bearer tok-2")
    try expectEqual(stream.value(forHTTPHeaderField: "apikey"), KJConfig.anonKey)
    try expectEqual(stream.cachePolicy, .reloadIgnoringLocalAndRemoteCacheData)
    // A uid that is not hex cannot reshape the query.
    let hostile = try require(Transmission.request(for: .stream(uid: "a&b=c#d", suffix: "manifest/video.m3u8"), accessToken: "t"))
    try expect(hostile.url?.absoluteString.hasSuffix("?uid=a%26b%3Dc%23d") == true)

    try expectEqual(Transmission.request(for: .direct(try require(URL(string: "https://example.com/a.mp4"))), accessToken: "tok"), nil)
}

func transmissionCarriers() throws {
    let stream = PlayRoute.stream(uid: streamUID, suffix: "manifest/video.m3u8")
    let good = try Transmission.carrier(from: Data(#"{"token":"eyJhbGciOi.payload-part_1.sig"}"#.utf8), route: stream)
    try expectEqual(good.absoluteString, "https://customer-0svgnorro16tedsf.cloudflarestream.com/eyJhbGciOi.payload-part_1.sig/manifest/video.m3u8")
    for bad in [#"{"token":""}"#, #"{"token":"a b"}"#, #"{"token":"a/b"}"#, #"{"token":"a?b"}"#, #"{"token":"a#b"}"#,
                #"{"token":"tok\n"}"#, #"{"token":"töken"}"#, #"{"token":123}"#, #"{"token":null}"#, "{}", "nope", ""] {
        try expectThrows(CarrierError.malformed) { _ = try Transmission.carrier(from: Data(bad.utf8), route: stream) }
    }

    let play = try require(Transmission.route(for: supabasePlay))
    let url = try Transmission.carrier(from: Data(#"{"url":"https://cdn.example.com/a/b.mp4"}"#.utf8), route: play)
    try expectEqual(url.absoluteString, "https://cdn.example.com/a/b.mp4")
    try expectThrows(CarrierError.rejected) { _ = try Transmission.carrier(from: Data(#"{"url":"http://cdn.example.com/a.mp4"}"#.utf8), route: play) }
    try expectThrows(CarrierError.rejected) { _ = try Transmission.carrier(from: Data(#"{"url":"https://u:p@cdn.example.com/a.mp4"}"#.utf8), route: play) }
    try expectThrows(CarrierError.malformed) { _ = try Transmission.carrier(from: Data("{}".utf8), route: play) }

    let direct = try require(URL(string: "https://example.com/a.mp4"))
    try expectEqual(try Transmission.carrier(from: Data(), route: .direct(direct)), direct)
}

func scheduleURLAndBasicAuthorization() throws {
    try expectEqual(Transmission.scheduleURL(month: "2026-10").absoluteString,
                    "https://khajistan-archive.pages.dev/data/khajistan-tv/programming-2026-10.json")
    try expectEqual(Transmission.basicAuthorization(user: "khajistan", password: "x"), "Basic a2hhamlzdGFuOng=")
    try expectEqual(Transmission.basicAuthorization(user: KJConfig.previewUser, password: "pä:ss"), "Basic " + Data("khajistan:pä:ss".utf8).base64EncodedString())
    try expectEqual(KJConfig.previewUser, "khajistan")
    try expectEqual(KJConfig.keychainService, "com.khajistan.tv")
    try expectEqual(KJConfig.site.absoluteString, "https://khajistan-archive.pages.dev")
    try expectEqual(KJConfig.supabase.absoluteString, "https://qojysegeddztsxdmhjfb.supabase.co")
    try expectEqual(KJConfig.streamHost, "customer-0svgnorro16tedsf.cloudflarestream.com")
}

func anonKeyIsTheSitesAnonRole() throws {
    let parts = KJConfig.anonKey.split(separator: ".")
    try expectEqual(parts.count, 3)
    var payload = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    while payload.count % 4 != 0 { payload += "=" }
    let object = try jsonObject(String(decoding: try require(Data(base64Encoded: payload)), as: UTF8.self))
    try expectEqual(object["role"] as? String, "anon")
    try expectEqual(object["ref"] as? String, "qojysegeddztsxdmhjfb")
}

// MARK: - Auth

let authNow = Date(timeIntervalSince1970: 1_800_000_000)
let authBody = #"{"access_token":"AT","token_type":"bearer","expires_in":3600,"refresh_token":"RT","user":{"id":"u-1","email":"a@b.example","role":"authenticated","is_anonymous":false}}"#

func authSessionFromBody() throws {
    let session = try AuthAPI.session(from: Data(authBody.utf8), now: authNow)
    try expectEqual(session, Session(accessToken: "AT", refreshToken: "RT", expiresAt: authNow.addingTimeInterval(3600), email: "a@b.example", userId: "u-1"))
    // expires_at (unix seconds) wins over expires_in when present.
    let withAt = authBody.replacingOccurrences(of: #""expires_in":3600"#, with: #""expires_in":3600,"expires_at":1800007200"#)
    try expectEqual(try AuthAPI.session(from: Data(withAt.utf8), now: authNow).expiresAt, Date(timeIntervalSince1970: 1_800_007_200))
    // No email and no role are fine; a fractional expires_at is read as a number.
    let sparse = #"{"access_token":"AT","refresh_token":"RT","expires_at":1800000100.5,"user":{"id":"u-2"}}"#
    let parsed = try AuthAPI.session(from: Data(sparse.utf8), now: authNow)
    try expectEqual(parsed.email, nil)
    try expectEqual(parsed.expiresAt, Date(timeIntervalSince1970: 1_800_000_100.5))
}

func authSessionRefusesAnonymousAndMalformed() throws {
    func session(_ json: String) throws { _ = try AuthAPI.session(from: Data(json.utf8), now: authNow) }
    try expectThrows(AuthError.anonymous) { try session(authBody.replacingOccurrences(of: #""is_anonymous":false"#, with: #""is_anonymous":true"#)) }
    try expectThrows(AuthError.anonymous) { try session(authBody.replacingOccurrences(of: #""role":"authenticated""#, with: #""role":"anon""#)) }
    // A minimal anonymous body is anonymous, not malformed.
    try expectThrows(AuthError.anonymous) { try session(#"{"access_token":"x","user":{"id":"1","is_anonymous":true}}"#) }
    try expectThrows(AuthError.anonymous) { try session(#"{"access_token":"x","user":{"role":"anon"}}"#) }
    for malformed in ["", "nope", "[]", "{}", #"{"access_token":"AT"}"#,
                      #"{"refresh_token":"RT","expires_in":60,"user":{"id":"u"}}"#,
                      #"{"access_token":"","refresh_token":"RT","expires_in":60,"user":{"id":"u"}}"#,
                      #"{"access_token":"AT","refresh_token":"","expires_in":60,"user":{"id":"u"}}"#,
                      #"{"access_token":"AT","refresh_token":"RT","expires_in":60}"#,
                      #"{"access_token":"AT","refresh_token":"RT","expires_in":60,"user":{"id":""}}"#,
                      #"{"access_token":"AT","refresh_token":"RT","user":{"id":"u"}}"#,
                      #"{"access_token":"AT","refresh_token":"RT","expires_in":-5,"user":{"id":"u"}}"#,
                      #"{"access_token":5,"refresh_token":"RT","expires_in":60,"user":{"id":"u"}}"#,
                      #"{"error":"invalid_grant","error_description":"Invalid login credentials"}"#] {
        try expectThrows(AuthError.malformed) { try session(malformed) }
    }
}

func authTwoStep() throws {
    func totp(_ json: String) -> String? { AuthAPI.verifiedTOTP(from: Data(json.utf8)) }
    try expectEqual(totp(#"{"factors":[{"id":"f1","factor_type":"totp","status":"verified"}]}"#), "f1")
    // Negative cases: an unverified factor, another kind of factor, no factors, not JSON.
    try expectEqual(totp(#"{"factors":[{"id":"f1","factor_type":"totp","status":"unverified"}]}"#), nil)
    try expectEqual(totp(#"{"factors":[{"id":"p1","factor_type":"phone","status":"verified"}]}"#), nil)
    try expectEqual(totp(#"{"factors":[{"id":"","factor_type":"totp","status":"verified"}]}"#), nil)
    try expectEqual(totp(#"{"id":"u","email":"a@b.c"}"#), nil)
    try expectEqual(totp("not json"), nil)
    try expectEqual(totp(#"{"factors":[{"id":"p1","factor_type":"phone","status":"verified"},{"id":"f2","factor_type":"totp","status":"verified"}]}"#), "f2")
    try expectEqual(AuthAPI.code("123456"), "123456")
    try expectEqual(AuthAPI.code(" 123 456 "), "123456")
    try expectEqual(AuthAPI.code("12345"), nil)
    try expectEqual(AuthAPI.code("1234567"), nil)
    try expectEqual(AuthAPI.code("١٢٣٤٥٦"), nil)
    try expectEqual(AuthAPI.challengeId(from: Data(#"{"id":"c9","type":"totp","expires_at":1}"#.utf8)), "c9")
    try expectEqual(AuthAPI.challengeId(from: Data(#"{"id":""}"#.utf8)), nil)
    let verify = AuthAPI.verifyRequest(factorId: "f1", challengeId: "c9", code: "123456", accessToken: "tok")
    try expectEqual(verify.url?.path, "/auth/v1/factors/f1/verify")
    try expectEqual(verify.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
    try expectEqual(String(data: verify.httpBody ?? Data(), encoding: .utf8), #"{"challenge_id":"c9","code":"123456"}"#)
    try expectEqual(AuthAPI.userRequest(accessToken: "tok").httpMethod, "GET")
    // The session's own sign-in level, read off its token: a relaunch re-asks on aal1 only.
    func aal(_ token: String) -> String? {
        Session(accessToken: token, refreshToken: "r", expiresAt: Date(), email: nil, userId: "u").assurance
    }
    try expectEqual(aal("eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJ1IiwiYWFsIjoiYWFsMSJ9.sig"), "aal1")
    try expectEqual(aal("eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJ1IiwiYWFsIjoiYWFsMiJ9.sig"), "aal2")
    try expectEqual(aal("eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJ1In0.sig"), nil)
    try expectEqual(aal("not-a-jwt"), nil)
    try expectEqual(aal("a.%%%.c"), nil)
}

func authErrorMessages() throws {
    func message(_ json: String) -> String? { AuthAPI.errorMessage(from: Data(json.utf8)) }
    try expectEqual(message(#"{"error":"invalid_grant","error_description":"Invalid login credentials"}"#), "Invalid login credentials")
    try expectEqual(message(#"{"code":400,"msg":"Email not confirmed"}"#), "Email not confirmed")
    try expectEqual(message(#"{"code":"validation_failed","message":"Unable to validate email address"}"#), "Unable to validate email address")
    try expectEqual(message(#"{"error_description":"D","message":"M","msg":"S"}"#), "D")
    try expectEqual(message(#"{"message":"M","msg":"S"}"#), "M")
    try expectEqual(message(#"{"message":{"nested":true},"msg":"S"}"#), "S")
    try expectEqual(message(#"{"error_description":"","msg":"S"}"#), "S")
    try expectEqual(message(#"{"error":"only_a_code"}"#), nil)
    try expectEqual(message("{}"), nil)
    try expectEqual(message("<html>502</html>"), nil)
    try expectEqual(message(""), nil)
    try expectEqual(message(#"["msg"]"#), nil)
}

func authRequests() throws {
    let password = "pa\"ss wörd/é\\"
    let request = AuthAPI.passwordRequest(email: "a@b.example", password: password)
    try expectEqual(request.httpMethod, "POST")
    try expectEqual(request.url?.absoluteString, "https://qojysegeddztsxdmhjfb.supabase.co/auth/v1/token?grant_type=password")
    try expectEqual(request.value(forHTTPHeaderField: "apikey"), KJConfig.anonKey)
    try expectEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
    try expectEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer " + KJConfig.anonKey)
    let body = try jsonObject(String(decoding: try require(request.httpBody), as: UTF8.self))
    try expectEqual(body["email"] as? String, "a@b.example")
    try expectEqual(body["password"] as? String, password)
    try expectEqual(body.count, 2)
    try expectEqual(String(decoding: try require(AuthAPI.passwordRequest(email: "a@b.example", password: "pw").httpBody), as: UTF8.self),
                    #"{"email":"a@b.example","password":"pw"}"#)

    let refresh = AuthAPI.refreshRequest(refreshToken: "RT/1+2=")
    try expectEqual(refresh.httpMethod, "POST")
    try expectEqual(refresh.url?.absoluteString, "https://qojysegeddztsxdmhjfb.supabase.co/auth/v1/token?grant_type=refresh_token")
    try expectEqual(refresh.value(forHTTPHeaderField: "Authorization"), "Bearer " + KJConfig.anonKey)
    try expectEqual(refresh.value(forHTTPHeaderField: "apikey"), KJConfig.anonKey)
    try expectEqual(String(decoding: try require(refresh.httpBody), as: UTF8.self), #"{"refresh_token":"RT/1+2="}"#)

    let logout = AuthAPI.logoutRequest(accessToken: "AT")
    try expectEqual(logout.httpMethod, "POST")
    try expectEqual(logout.url?.absoluteString, "https://qojysegeddztsxdmhjfb.supabase.co/auth/v1/logout?scope=local")
    try expectEqual(logout.value(forHTTPHeaderField: "Authorization"), "Bearer AT")
    try expectEqual(logout.value(forHTTPHeaderField: "apikey"), KJConfig.anonKey)
    try expectEqual(logout.value(forHTTPHeaderField: "Content-Type"), "application/json")
    try expectEqual(logout.httpBody, nil)
    for built in [request, refresh, logout] { try expectEqual(built.value(forHTTPHeaderField: "User-Agent"), KJConfig.userAgent) }
}

func sessionExpiryAndStorage() throws {
    let expiry = Date(timeIntervalSince1970: 1_800_000_000)
    let session = Session(accessToken: "AT", refreshToken: "RT", expiresAt: expiry, email: nil, userId: "u")
    try expectEqual(session.isExpired(at: expiry.addingTimeInterval(-3600)), false)
    try expectEqual(session.isExpired(at: expiry.addingTimeInterval(-61)), false)
    try expectEqual(session.isExpired(at: expiry.addingTimeInterval(-60)), true)
    try expectEqual(session.isExpired(at: expiry.addingTimeInterval(-59)), true)
    try expectEqual(session.isExpired(at: expiry), true)
    try expectEqual(session.isExpired(at: expiry.addingTimeInterval(1)), true)
    let stored = try JSONEncoder().encode(session)
    try expectEqual(try JSONDecoder().decode(Session.self, from: stored), session)
}

// MARK: - Station clock: arithmetic and units

/// Instants read both ways: StationClock's own integer arithmetic against Calendar's reading of
/// the same moment in a fixed UTC+5 zone. Negative epochs, leap days and year ends are in range.
func stationNowAgreesWithCalendar() throws {
    var reference = Calendar(identifier: .gregorian)
    reference.timeZone = try require(TimeZone(secondsFromGMT: 5 * 3600))
    var checked = 0
    // Foundation's Gregorian calendar is Julian before 1582-10-15, so the sweep starts in 1779.
    var epoch: Double = -6_000_000_000
    while epoch < 4_200_000_000 {       // 2103
        let date = Date(timeIntervalSince1970: epoch)
        let c = reference.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let now = StationClock.stationNow(date)
        let iso = isoString(c.year ?? 0, c.month ?? 0, c.day ?? 0)
        let minutes = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        let seconds = minutes * 60 + (c.second ?? 0)
        guard now.iso == iso, now.minutes == minutes, now.seconds == seconds else {
            throw Failure(description: "epoch \(epoch): clock \(now), calendar \(iso) \(minutes) \(seconds)")
        }
        checked += 1
        epoch += 86_413 * 3 + 29
    }
    try expect(checked > 15_000, "only \(checked) instants checked")
    // Leap day, century rules, year end, and the 19:00 UTC rollover into the next Pakistan day.
    // Epochs below were computed with Python's datetime, not with this clock or Calendar.
    let points: [(epoch: Double, iso: String, minutes: Int, seconds: Int)] = [
        (1_582_938_000, "2020-02-29", 360, 21_600),         // 2020-02-29 06:00:00, a leap day
        (951_850_799, "2000-02-29", 1439, 86_399),          // 2000 is a leap year (divisible by 400)
        (4_107_524_399, "2100-02-28", 1439, 86_399),        // 2100 is not: the next second is 1 March
        (4_107_524_400, "2100-03-01", 0, 0),
        (1_798_743_599, "2026-12-31", 1439, 86_399),        // year end
        (1_798_743_600, "2027-01-01", 0, 0),
        (1_793_473_199, "2026-10-31", 1439, 86_399),        // month end, 18:59:59 UTC
        (1_793_473_200, "2026-11-01", 0, 0),                // 19:00:00 UTC is already tomorrow in Pakistan
        (1_835_420_400, "2028-02-29", 720, 43_200),
        (1_835_463_600, "2028-03-01", 0, 0),
        (-1, "1970-01-01", 299, 17_999),                    // one second before the epoch is 04:59:59 PKT
        (-18_001, "1969-12-31", 1439, 86_399),              // negative epochs floor, never truncate
        (-2_203_909_200, "1900-03-01", 0, 0),               // 1900 is not a leap year
    ]
    for p in points {
        let now = StationClock.stationNow(Date(timeIntervalSince1970: p.epoch))
        try expectEqual(now.iso, p.iso, "\(p.epoch)")
        try expectEqual(now.minutes, p.minutes, "\(p.epoch)")
        try expectEqual(now.seconds, p.seconds, "\(p.epoch)")
    }
    // Fractions floor to the second the way the JS getters do, before and after the epoch.
    let boundary = pkt(2026, 10, 10, 12, 0, 0)
    let at = StationClock.stationNow(boundary)
    try expectEqual(StationClock.stationNow(boundary.addingTimeInterval(0.999)).seconds, at.seconds)
    try expectEqual(StationClock.stationNow(boundary.addingTimeInterval(-0.001)).seconds, at.seconds - 1)
    try expectEqual(StationClock.stationNow(boundary.addingTimeInterval(1)).seconds, at.seconds + 1)
}

func stationMonthFollowsPakistanTime() throws {
    // 2026-10-31 19:00:00 UTC (epoch 1793473200) is already 1 November in Pakistan.
    try expectEqual(StationClock.stationMonth(Date(timeIntervalSince1970: 1_793_473_200 - 1)), "2026-10")
    try expectEqual(StationClock.stationMonth(Date(timeIntervalSince1970: 1_793_473_200)), "2026-11")
    try expectEqual(StationClock.stationMonth(pkt(2026, 10, 31, 23, 59, 59)), "2026-10")
    try expectEqual(StationClock.stationMonth(pkt(2026, 11, 1, 0, 0, 0)), "2026-11")
    try expectEqual(StationClock.stationMonth(pkt(2026, 12, 31, 23, 59, 59)), "2026-12")
    try expectEqual(StationClock.stationMonth(pkt(2027, 1, 1, 0, 0, 0)), "2027-01")
    try expectEqual(StationClock.stationMonth(pkt(2026, 10, 10)), "2026-10")
    try expectEqual(Transmission.scheduleURL(month: StationClock.stationMonth(pkt(2026, 11, 1, 0, 0, 1))).lastPathComponent, "programming-2026-11.json")
    try expectEqual(StationClock.utcOffsetMinutes, 300)
    try expectEqual(StationClock.tzLabel, "PKT")
}

func clockLabels() throws {
    try expectEqual(StationClock.clockLabel(0), "00:00")
    try expectEqual(StationClock.clockLabel(359), "05:59")
    try expectEqual(StationClock.clockLabel(360), "06:00")
    try expectEqual(StationClock.clockLabel(1380), "23:00")
    try expectEqual(StationClock.clockLabel(1440), "00:00")
    try expectEqual(StationClock.clockLabel(1445), "00:05")
    try expectEqual(StationClock.clockLabel(2880 + 61), "01:01")
}

func makeProgramme(_ id: String, seconds: Double? = nil, nominal: Double? = nil, cleanStart: Double? = nil, cleanEnd: Double? = nil) -> Programming.Programme {
    Programming.Programme(id: id, title: id, seconds: seconds, nominal_minutes: nominal, clean_start: cleanStart, clean_end: cleanEnd,
                          show: nil, channel: 1, play_url: nil, audio_only: nil, custodian: nil, transfer: nil,
                          work_kind: nil, country: nil, description: nil, subtitle_url: nil)
}

/// What comes next (owner, 2026-11-08: "now playing and up next"), the same small schedule and
/// the same four answers as the site's tests/station_clock_next_test.mjs, so the Swift and the
/// JavaScript clocks are held to one rule. And `display_title` decodes.
func nextProgrammeRule() throws {
    let p = try decode(Programming.self, """
    {"_meta":{"channels":[{"id":"c","number":1,"name":"Channel 1 · Test"}]},
     "shows":{"s1":{"slug":"s1","name":"Show One"},"s2":{"slug":"s2","name":"Show Two"},"s3":{"slug":"s3","name":"Show Three"}},
     "programme_order":["A","B","C","D"],
     "programmes":{"A":{"id":"A","title":"a","display_title":"Title A","seconds":600},
                   "B":{"id":"B","title":"b","seconds":600},
                   "C":{"id":"C","title":"c","display_title":"Title C","seconds":3600},
                   "D":{"id":"D","title":"d","display_title":"Title D","seconds":600}},
     "days":[{"date":"2026-11-08","channels":{"c":[
       {"start":"12:00","start_minute":720,"minutes":30,"show":"s1","programmes":[0,1]},
       {"start":"12:30","start_minute":750,"minutes":30,"show":"s2","programmes":[2]},
       {"start":"13:00","start_minute":780,"minutes":660,"show":"s3","programmes":[3]}]}}]}
    """)
    try expectEqual(p.programmes["A"]?.display_title, "Title A")
    try expectEqual(p.programmes["B"]?.display_title, nil)
    // Inside the slot: the roster's next entry, when this one ends.
    var air = try require(StationClock.onAir(p, channel: 1, at: pkt(2026, 11, 8, 12, 3)))
    try expectEqual(air.programmeId, "A")
    try expectEqual(air.nextProgrammeId, "B")
    try expectEqual(air.nextProgrammeStart, "12:10")
    try expectEqual(air.nextInSlot, true)
    // A programme that overruns the slot hands over to the next slot's first.
    air = try require(StationClock.onAir(p, channel: 1, at: pkt(2026, 11, 8, 12, 25)))
    try expectEqual(air.programmeId, "A")
    try expectEqual(air.nextProgrammeId, "C")
    try expectEqual(air.nextProgrammeStart, "12:30")
    try expectEqual(air.nextInSlot, false)
    // A roster of one does not name itself; the next slot does.
    air = try require(StationClock.onAir(p, channel: 1, at: pkt(2026, 11, 8, 12, 31)))
    try expectEqual(air.programmeId, "C")
    try expectEqual(air.nextProgrammeId, "D")
    try expectEqual(air.nextProgrammeStart, "13:00")
    // Past the month's grid there is no next.
    air = try require(StationClock.onAir(p, channel: 1, at: pkt(2026, 11, 8, 23, 50)))
    try expectEqual(air.programmeId, "D")
    try expectEqual(air.nextProgrammeId, nil)
    // The roster walk at a file's end carries the rule too: B follows A, and B ends at 12:20,
    // before the slot does, so the roster runs round and A airs again. That is what plays.
    let following = try require(StationClock.following(
        try require(StationClock.onAir(p, channel: 1, at: pkt(2026, 11, 8, 12, 3))), in: p, at: pkt(2026, 11, 8, 12, 10)))
    try expectEqual(following.programmeId, "B")
    try expectEqual(following.nextProgrammeId, "A")
    try expectEqual(following.nextProgrammeStart, "12:20")
    // The names, the same four answers as the site's test.
    air = try require(StationClock.onAir(p, channel: 1, at: pkt(2026, 11, 8, 12, 31)))
    try expectEqual(air.nowName, "Title C"); try expectEqual(air.nextName, "Title D"); try expectEqual(air.nextAt, "13:00")
    air = try require(StationClock.onAir(p, channel: 1, at: pkt(2026, 11, 8, 12, 3)))
    // B has no title: walked past, never named by the plate's own show.
    try expectEqual(air.nowName, "Title A"); try expectEqual(air.nextName, "Title C"); try expectEqual(air.nextAt, "12:30")
    air = try require(StationClock.onAir(p, channel: 1, at: pkt(2026, 11, 8, 12, 13)))
    try expectEqual(air.nowName, "Show One"); try expectEqual(air.nextName, "Title A")
    let same = try decode(Programming.self, """
    {"_meta":{"channels":[{"id":"c","number":1,"name":"Channel 1 · Test"}]},
     "shows":{"s1":{"slug":"s1","name":"Show One"},"s2":{"slug":"s2","name":"Show Two"}},
     "programme_order":["A","B","C"],
     "programmes":{"A":{"id":"A","title":"a","display_title":"Title A","seconds":600},
                   "B":{"id":"B","title":"b","display_title":"Title A","seconds":600},
                   "C":{"id":"C","title":"c","display_title":"Title C","seconds":3600}},
     "days":[{"date":"2026-11-08","channels":{"c":[
       {"start":"12:00","start_minute":720,"minutes":30,"show":"s1","programmes":[0,1]},
       {"start":"12:30","start_minute":750,"minutes":690,"show":"s2","programmes":[2]}]}}]}
    """)
    air = try require(StationClock.onAir(same, channel: 1, at: pkt(2026, 11, 8, 12, 3)))
    try expectEqual(air.nowName, "Title A"); try expectEqual(air.nextName, "Title C"); try expectEqual(air.nextAt, "12:30")
    // A repeat inside the slot is walked past, keeping the real time (the site's test, same answer).
    let walk = try decode(Programming.self, """
    {"_meta":{"channels":[{"id":"c","number":1,"name":"Channel 1 · Test"}]},
     "shows":{"s1":{"slug":"s1","name":"Show One"},"s2":{"slug":"s2","name":"Show Two"}},
     "programme_order":["A","A2","D","C"],
     "programmes":{"A":{"id":"A","title":"a","display_title":"Title A","seconds":600},
                   "A2":{"id":"A2","title":"a2","display_title":"Title A","seconds":600},
                   "D":{"id":"D","title":"d","display_title":"Title D","seconds":600},
                   "C":{"id":"C","title":"c","display_title":"Title C","seconds":3600}},
     "days":[{"date":"2026-11-08","channels":{"c":[
       {"start":"12:00","start_minute":720,"minutes":30,"show":"s1","programmes":[0,1,2]},
       {"start":"12:30","start_minute":750,"minutes":690,"show":"s2","programmes":[3]}]}}]}
    """)
    air = try require(StationClock.onAir(walk, channel: 1, at: pkt(2026, 11, 8, 12, 3)))
    try expectEqual(air.nowName, "Title A"); try expectEqual(air.nextName, "Title D"); try expectEqual(air.nextAt, "12:20")
}

func runSecondsRules() throws {
    try expectEqual(StationClock.runSeconds(makeProgramme("a", seconds: 600, nominal: 10)), 600)
    try expectEqual(StationClock.runSeconds(makeProgramme("a", seconds: 600, cleanStart: 20, cleanEnd: 10)), 570)
    try expectEqual(StationClock.runSeconds(makeProgramme("a", seconds: 0, nominal: 7)), 420)
    try expectEqual(StationClock.runSeconds(makeProgramme("a", seconds: -3, nominal: 7)), 420)
    try expectEqual(StationClock.runSeconds(makeProgramme("a", seconds: nil, nominal: 5, cleanStart: 30)), 270)
    try expectEqual(StationClock.runSeconds(makeProgramme("a")), 480)
    try expectEqual(StationClock.runSeconds(makeProgramme("a", nominal: 0)), 480)
    try expectEqual(StationClock.runSeconds(nil), 480)
    try expectEqual(StationClock.runSeconds(makeProgramme("a", seconds: 5, cleanStart: 10)), 1)
    try expectEqual(StationClock.runSeconds(makeProgramme("a", seconds: 34.3)), 34.3)
}

/// A small schedule written by hand, so every number in the expectations below is arithmetic
/// anyone can redo: programmes run 600 s, 270 s (300 less a 20 s head and 10 s tail) and 300 s.
let syntheticJSON = #"""
{"_meta":{"channels":[{"id":"transfers","number":1,"name":"Channel 1","line":"x"},{"id":"audio","number":2,"name":"Channel 2"}]},
 "shows":{"a":{"slug":"a","name":"Show A","line":null,"channel":"transfers"},"b":{"slug":"b","name":"Show B"}},
 "programme_order":["p0","p1","p2","p3"],
 "programmes":{
  "p0":{"id":"p0","title":"Zero","seconds":600,"nominal_minutes":10,"channel":1},
  "p1":{"id":"p1","title":"One","seconds":300,"clean_start":20,"clean_end":10,"channel":1},
  "p2":{"id":"p2","nominal_minutes":5,"channel":1,"title":null},
  "p3":{"id":"p3","title":"Three","seconds":60}},
 "days":[
  {"date":"2026-10-10","weekday":"Saturday","channels":{"transfers":[
    {"start":"06:00","start_minute":360,"minutes":60,"show":"a","programmes":[0,1,2]},
    {"start":"07:00","start_minute":420,"minutes":60,"show":"b","programmes":[3]},
    {"start":"23:00","start_minute":1380,"minutes":60,"show":"a","programmes":[2]}],
   "audio":[{"start":"06:00","start_minute":360,"minutes":30,"show":"b","programmes":[3]}]}},
  {"date":"2026-10-11","channels":{"transfers":[{"start":"00:00","start_minute":0,"minutes":1440,"show":"unknown-show","programmes":[0]}]}},
  {"date":"2026-02-28","channels":{"transfers":[{"start":"00:00","start_minute":0,"minutes":1440,"show":"a","programmes":[3]}]}},
  {"date":"2026-03-01","channels":{"transfers":[{"start":"00:00","start_minute":0,"minutes":1440,"show":"b","programmes":[3]}]}},
  {"date":"2028-02-28","channels":{"transfers":[{"start":"00:00","start_minute":0,"minutes":1440,"show":"a","programmes":[3]}]}},
  {"date":"2028-02-29","channels":{"transfers":[{"start":"00:00","start_minute":0,"minutes":1440,"show":"b","programmes":[3]}]}},
  {"date":"2028-03-01","channels":{"transfers":[{"start":"00:00","start_minute":0,"minutes":1440,"show":"a","programmes":[3]}]}},
  {"date":"2026-04-30","channels":{"transfers":[{"start":"00:00","start_minute":0,"minutes":1440,"show":"a","programmes":[3]}]}},
  {"date":"2026-05-01","channels":{"transfers":[{"start":"00:00","start_minute":0,"minutes":1440,"show":"b","programmes":[3]}]}},
  {"date":"2026-12-31","channels":{"transfers":[{"start":"00:00","start_minute":0,"minutes":1440,"show":"a","programmes":[3]}]}},
  {"date":"2027-01-01","channels":{"transfers":[{"start":"00:00","start_minute":0,"minutes":1440,"show":"b","programmes":[3]}]}},
  {"date":"2026-02-30","channels":{"transfers":[{"start":"00:00","start_minute":0,"minutes":1440,"show":"a","programmes":[3]}]}},
  {"date":"2026-09-01","channels":{"transfers":[{"start":"00:00","start_minute":0,"minutes":60,"show":"a","programmes":[0]},{"start":"00:00","start_minute":0,"minutes":60,"show":"b","programmes":[1]}]}}]}
"""#

func syntheticSchedule() throws -> Programming { try decode(Programming.self, syntheticJSON) }

/// The seven channels of 2026-11-04. Since 2026-11-13 the dial follows the order of the list
/// (channelListFollowsTheScheduleOrder), so this one is listed in number order.
let sevenChannelJSON = #"""
{"_meta":{"channels":[
  {"id":"cinema","number":1,"name":"Channel 1 · Cinema","line":"Feature films"},
  {"id":"state-tv","number":2,"name":"Channel 2 · State Television"},
  {"id":"music","number":3,"name":"Channel 3 · Music"},
  {"id":"family","number":4,"name":"Channel 4 · Family Tapes"},
  {"id":"mehfil","number":5,"name":"Channel 5 · Mehfil"},
  {"id":"trailers","number":6,"name":"Channel 6 · Trailers"},
  {"id":"macabre","number":7,"name":"Channel 7 · Macabre"}]},
 "shows":{},"programme_order":[],"programmes":{},"days":[]}
"""#

func channelListFollowsTheScheduleOrder() throws {
    // Owner, 2026-11-13: Mujra, film and dance on top. The schedule lists them first; the app
    // must not re-sort by number.
    let raw = #"{"_meta":{"channels":[{"id":"mujra","number":18,"name":"Channel 18 · Mujra"},{"id":"cinema","number":1,"name":"Channel 1 · Bioscope"},{"id":"raqs","number":12,"name":"Channel 12 · Raqs"}]},"shows":{},"programme_order":[],"programmes":{},"days":[]}"#
    let p = try decode(Programming.self, raw)
    try expectEqual(StationClock.channelNumbers(p), [18, 1, 12])
    try expectEqual(StationClock.channel(p, from: 12, step: 1), 18)
}

func channelUpAndDownGoRoundTheDial() throws {
    let seven = try decode(Programming.self, sevenChannelJSON)
    try expectEqual(StationClock.channelNumbers(seven), [1, 2, 3, 4, 5, 6, 7])
    try expectEqual(StationClock.channelId(seven, number: 7), "macabre")
    // Channel Up seven times from Channel 1 visits every channel once and comes back to 1.
    var number = 1, visited: [Int] = []
    for _ in 0..<7 { number = StationClock.channel(seven, from: number, step: 1); visited.append(number) }
    try expectEqual(visited, [2, 3, 4, 5, 6, 7, 1])
    // Channel Down goes the other way round, and from 1 it is 7.
    visited = []
    for _ in 0..<7 { number = StationClock.channel(seven, from: number, step: -1); visited.append(number) }
    try expectEqual(visited, [7, 6, 5, 4, 3, 2, 1])
    try expectEqual(StationClock.channel(seven, from: 7, step: 1), 1)
    try expectEqual(StationClock.channel(seven, from: 4, step: -1), 3)
    // A number the schedule does not name goes to the first channel, either way.
    try expectEqual(StationClock.channel(seven, from: 9, step: 1), 1)
    try expectEqual(StationClock.channel(seven, from: 0, step: -1), 1)
    // Two channels toggle, as the app always did; one channel stays where it is.
    let two = try syntheticSchedule()
    try expectEqual(StationClock.channel(two, from: 1, step: 1), 2)
    try expectEqual(StationClock.channel(two, from: 1, step: -1), 2)
    try expectEqual(StationClock.channel(two, from: 2, step: 1), 1)
    let one = try decode(Programming.self, #"{"_meta":{"channels":[{"id":"a","number":1,"name":"A"}]},"shows":{},"programme_order":[],"programmes":{},"days":[]}"#)
    try expectEqual(StationClock.channel(one, from: 1, step: 1), 1)
    try expectEqual(StationClock.channel(one, from: 1, step: -1), 1)
}

func programmeWithoutATitleDecodes() throws {
    let p = try syntheticSchedule()
    try expectEqual(p.programmes["p2"]?.title, "")   // "title": null
    try expectEqual(p.programmes["p3"]?.title, "Three")
    try expectEqual(p.programmes["p3"]?.seconds, 60)
    try expectEqual(p.programmes["p3"]?.channel, nil)
    let absent = try decode(Programming.Programme.self, #"{"id":"x","play_url":"https://example.com/x"}"#)
    try expectEqual(absent.title, "")
    try expectEqual(absent.play_url, "https://example.com/x")
    // Everything else stays strict: a wrong type is a fault, not a default.
    do {
        _ = try decode(Programming.Programme.self, #"{"id":"x","seconds":"long"}"#)
        throw Failure(description: "a string in `seconds` decoded")
    } catch is DecodingError {}
    do {
        _ = try decode(Programming.Programme.self, #"{"title":"no id"}"#)
        throw Failure(description: "a programme without an id decoded")
    } catch is DecodingError {}
}

func positionInSlotWalksAndWrapsTheRoster() throws {
    let p = try syntheticSchedule()
    let slot = try require(StationClock.slotAt(p, channel: "transfers", iso: "2026-10-10", minute: 360))
    let start = 360 * 60
    // 600 + 270 + 300 = 1170 s round.
    let cases: [(second: Int, index: Int, into: Double)] = [
        // Before the slot's start reads as yesterday's strip still running past midnight, the
        // site's rule since 2026-11-08: 86 400 - 500 = 85 900 s in, 73 rounds and 490 s.
        (start - 500, 0, 490),
        (start, 0, 0), (start + 599, 0, 599), (start + 600, 1, 0), (start + 869, 1, 269),
        (start + 870, 2, 0), (start + 1169, 2, 299),
        (start + 1170, 0, 0),         // a short roster runs round again
        (start + 1170 + 650, 1, 50),
        (start + 3599, 0, 89),             // 3599 - 3 * 1170
    ]
    for c in cases {
        let position = StationClock.positionInSlot(p, slot: slot, second: c.second)
        try expectEqual(position.index, c.index, "second \(c.second)")
        try expectClose(position.into, c.into)
    }
    let empty = Programming.Slot(start: "06:00", start_minute: 360, minutes: 60, show: "a", programmes: [])
    try expectEqual(StationClock.positionInSlot(p, slot: empty, second: start + 100).index, 0)
    try expectEqual(StationClock.positionInSlot(p, slot: empty, second: start + 100).into, 0)
    // An index outside programme_order is an unknown programme: eight minutes, like the JS.
    let strange = Programming.Slot(start: "06:00", start_minute: 360, minutes: 60, show: "a", programmes: [99, 0])
    let position = StationClock.positionInSlot(p, slot: strange, second: start + 500)
    try expectEqual(position.index, 1)   // 500 s in: past the 480 s unknown programme, 20 s into p0
    try expectClose(position.into, 20)
}

func slotAtAndOnAirOnTheSyntheticSchedule() throws {
    let p = try syntheticSchedule()
    try expectEqual(StationClock.slotAt(p, channel: "transfers", iso: "2026-10-10", minute: 359)?.start, nil)
    try expectEqual(StationClock.slotAt(p, channel: "transfers", iso: "2026-10-10", minute: 360)?.start, "06:00")
    try expectEqual(StationClock.slotAt(p, channel: "transfers", iso: "2026-10-10", minute: 419)?.start, "06:00")
    try expectEqual(StationClock.slotAt(p, channel: "transfers", iso: "2026-10-10", minute: 420)?.start, "07:00")
    try expectEqual(StationClock.slotAt(p, channel: "transfers", iso: "2026-10-10", minute: 480)?.start, nil)
    try expectEqual(StationClock.slotAt(p, channel: "nope", iso: "2026-10-10", minute: 360)?.start, nil)
    try expectEqual(StationClock.slotAt(p, channel: "transfers", iso: "2026-10-09", minute: 360)?.start, nil)
    try expectEqual(StationClock.channelId(p, number: 1), "transfers")
    try expectEqual(StationClock.channelId(p, number: 2), "audio")
    try expectEqual(StationClock.channelId(p, number: 3), nil)
    try expectEqual(StationClock.day(p, iso: "2026-10-10")?.weekday, "Saturday")
    try expectEqual(StationClock.day(p, iso: "2026-10-10")?.channels["audio"]?.count, 1)

    // 06:12:30 is 750 s into the slot: past p0 (600) and 150 s into p1, which is read from 20 s in.
    let air = try require(StationClock.onAir(p, channel: 1, at: pkt(2026, 10, 10, 6, 12, 30)))
    try expectEqual(air.channelId, "transfers")
    try expectEqual(air.date, "2026-10-10")
    try expectEqual(air.rosterIndex, 1)
    try expectEqual(air.programmeId, "p1")
    try expectEqual(air.programme?.title, "One")
    try expectEqual(air.show?.name, "Show A")
    try expectClose(air.into, 150)
    try expectClose(air.seekTo, 170)
    try expectEqual([air.startLabel, air.endLabel, air.nextStart ?? "-"], ["06:00", "07:00", "07:00"])
    try expectEqual(air.nextShow?.slug, "b")
    try expectEqual(StationClock.returnTime(p, channelId: "transfers", at: pkt(2026, 10, 10, 6, 12, 30)), "07:00")
    try expectEqual(StationClock.onAir(p, channel: 1, at: pkt(2026, 10, 10, 6, 12, 30)), StationClock.onAir(p, channelId: "transfers", at: pkt(2026, 10, 10, 6, 12, 30)))

    // Off air is nil with a return time, on a number the schedule lacks and on a day it lacks.
    try expectEqual(StationClock.onAir(p, channel: 1, at: pkt(2026, 10, 10, 8, 0, 0)), nil)
    try expectEqual(StationClock.returnTime(p, channelId: "transfers", at: pkt(2026, 10, 10, 8, 0, 0)), "23:00")
    try expectEqual(StationClock.onAir(p, channel: 3, at: pkt(2026, 10, 10, 6, 30, 0)), nil)
    try expectEqual(StationClock.onAir(p, channel: 1, at: pkt(2026, 10, 9, 6, 30, 0)), nil)
    try expectEqual(StationClock.returnTime(p, channelId: "transfers", at: pkt(2026, 10, 9, 6, 30, 0)), nil)

    // The show may be missing from `shows`; the programme still airs.
    let unknownShow = try require(StationClock.onAir(p, channel: 1, at: pkt(2026, 10, 11, 12, 0, 0)))
    try expectEqual(unknownShow.show, nil)
    try expectEqual(unknownShow.programmeId, "p0")
    // Up next names only a strip under 24 hours away: the next strip after 2026-10-11 is on
    // 2026-12-31, so none (2026-11-16), though the off-air return reaches it.
    let late = try require(StationClock.onAir(p, channel: 1, at: pkt(2026, 10, 11, 23, 59, 59)))
    try expectEqual(late.nextStart, nil)
    try expectEqual(late.nextProgrammeId, nil)
    try expectEqual(late.endLabel, "00:00")
    // End of the grid: the last strip of the last day has no next strip.
    try expectEqual(try require(StationClock.onAir(p, channel: 1, at: pkt(2028, 3, 1, 23, 59, 59))).nextStart, nil)
    // On the last day of the grid the next strip is the first of the next calendar day.
    let rollover = try require(StationClock.onAir(p, channel: 1, at: pkt(2026, 10, 10, 23, 30, 0)))
    try expectEqual(rollover.nextStart, "00:00")
    try expectEqual(rollover.nextShow?.slug, nil)   // 2026-10-11's strip names a show `shows` lacks
}

func nextSlotRollsOverEveryKindOfDayEnd() throws {
    let p = try syntheticSchedule()
    // From the last minute of a day: the next calendar day, across month, leap-day and year ends.
    let rollovers: [(from: String, to: String)] = [
        ("2026-02-28", "2026-03-01"),   // 2026 is not a leap year
        ("2028-02-28", "2028-02-29"),   // 2028 is
        ("2028-02-29", "2028-03-01"),
        ("2026-04-30", "2026-05-01"),
        ("2026-12-31", "2027-01-01"),
    ]
    for r in rollovers {
        let next = try require(StationClock.nextSlot(p, channel: "transfers", iso: r.from, minute: 1439), r.from)
        try expectEqual(next.date, r.to, r.from)
    }
    // Past a gap of more than a day: the next day the schedule holds (2026-11-16, Fable).
    let overGap = try require(StationClock.nextSlot(p, channel: "transfers", iso: "2027-01-01", minute: 1439))
    try expectEqual(overGap.date, "2028-02-28")
    // Nothing after the last day, an unknown day, an unknown channel, and a date that is not a date.
    try expectEqual(StationClock.nextSlot(p, channel: "transfers", iso: "2028-03-01", minute: 1439) == nil, true)
    try expectEqual(StationClock.nextSlot(p, channel: "transfers", iso: "2031-01-01", minute: 0) == nil, true)
    try expectEqual(StationClock.nextSlot(p, channel: "nope", iso: "2026-10-10", minute: 0) == nil, true)
    try expectEqual(StationClock.nextSlot(p, channel: "transfers", iso: "2026-02-30", minute: 1439) == nil, true)
    // Within a day: the first strip that starts strictly after the minute.
    let within = try require(StationClock.nextSlot(p, channel: "transfers", iso: "2026-10-10", minute: 360))
    try expectEqual([within.slot.start, within.date], ["07:00", "2026-10-10"])
    let atStart = try require(StationClock.nextSlot(p, channel: "transfers", iso: "2026-10-10", minute: 420))
    try expectEqual(atStart.slot.start, "23:00")
    // Two strips starting at the same minute: the earlier one in the file, as a stable sort gives.
    let tie = try require(StationClock.nextSlot(p, channel: "transfers", iso: "2026-09-01", minute: -1))
    try expectEqual(tie.slot.programmes, [0])
}

/// A channel dark for days (Fable, 2026-11-16): antenna-indus opened on 12 November and had no
/// return time from the 1st to the 10th, because nextSlot looked one day ahead. The same cases as
/// archive tests/station_clock_next_test.mjs.
func gapScheduleJSON(extraDays: String = "") -> String {
    let empty = (1...13).filter { $0 != 12 }.map { #"{"date":"2026-11-\#(String(format: "%02d", $0))","channels":{"g":[]}}"# }
    let twelfth = #"{"date":"2026-11-12","channels":{"g":[{"start":"13:03","start_minute":783,"minutes":10,"start_second":47024.7,"seconds":600,"show":"open","programmes":[0]},{"start":"20:00","start_minute":1200,"minutes":10,"start_second":72000,"seconds":600,"show":"open","programmes":[1]}]}}"#
    var days = Array(empty.prefix(11)) + [twelfth] + Array(empty.suffix(1))
    if !extraDays.isEmpty { days.append(extraDays) }
    return #"{"_meta":{"channels":[{"id":"g","number":21,"name":"Channel 21 · Gap"}]},"shows":{"open":{"slug":"open","name":"Opening"}},"programme_order":["G1","G2","G3"],"programmes":{"G1":{"id":"G1","title":"g1","seconds":600},"G2":{"id":"G2","title":"g2","seconds":600},"G3":{"id":"G3","title":"g3","seconds":600}},"days":["# + days.joined(separator: ",") + "]}"
}

func returnTimeLooksPastTomorrow() throws {
    let p = try decode(Programming.self, gapScheduleJSON())
    try expectEqual(p.days.count, 13)
    // The 1st at noon: the 12th's first strip, with its day.
    let next = try require(StationClock.nextSlot(p, channel: "g", iso: "2026-11-01", minute: 720, second: 43_200))
    try expectEqual([next.slot.start, next.date], ["13:03", "2026-11-12"])
    try expectEqual(StationClock.returnLabel(p, channelId: "g", at: pkt(2026, 11, 1, 12, 0, 0)), "13:03 PKT on Thursday 12 November")
    try expectEqual(StationClock.onAir(p, channel: 21, at: pkt(2026, 11, 1, 12, 0, 0)), nil)
    // The list stops at 24 hours; the return strip does not.
    try expectEqual(StationClock.upcoming(p, channelId: "g", at: pkt(2026, 11, 1, 12, 0, 0), count: 3).count, 0)
    try expectEqual(StationClock.upcoming(p, channelId: "g", at: pkt(2026, 11, 11, 23, 0, 0), count: 3).map(\.startLabel), ["13:03", "20:00"])
    try expectEqual(StationClock.returnStrip(p, channelId: "g", at: pkt(2026, 11, 1, 12, 0, 0))?.startLabel, "13:03")
    // The day appears at a day or more away, the hour alone under it.
    try expectEqual(StationClock.returnLabel(p, channel: "g", iso: "2026-11-11", second: 47_024.7), "13:03 PKT on Thursday 12 November")
    try expectEqual(StationClock.returnLabel(p, channel: "g", iso: "2026-11-11", second: 47_025.7), "13:03 PKT")
    try expectEqual(StationClock.returnLabel(p, channelId: "g", at: pkt(2026, 11, 11, 23, 0, 0)), "13:03 PKT")
    // Negative: past the month's last strip, and on a day the file lacks, nothing.
    try expectEqual(StationClock.nextSlot(p, channel: "g", iso: "2026-11-12", minute: 1260, second: 75_600) == nil, true)
    try expectEqual(StationClock.returnLabel(p, channelId: "g", at: pkt(2026, 11, 12, 21, 0, 0)), nil)
    try expectEqual(StationClock.nextSlot(p, channel: "g", iso: "2026-11-20", minute: 0, second: 0) == nil, true)
    // A day string that is not a real date is never a later day (Date reads 2026-11-31 as 1 December).
    let bad = try decode(Programming.self, gapScheduleJSON(extraDays: #"{"date":"2026-11-31","channels":{"g":[{"start":"09:00","start_minute":540,"minutes":10,"start_second":32400,"seconds":600,"show":"open","programmes":[0]}]}}"#))
    try expectEqual(StationClock.nextSlot(bad, channel: "g", iso: "2026-11-12", minute: 1260, second: 75_600) == nil, true)
    // Nor is one with a sign in it: Int() takes "+5", the JS does not (Fable, 2026-11-16).
    let signed = try decode(Programming.self, gapScheduleJSON(extraDays: #"{"date":"2026-12-+5","channels":{"g":[{"start":"09:00","start_minute":540,"minutes":10,"start_second":32400,"seconds":600,"show":"open","programmes":[0]}]}}"#))
    try expectEqual(StationClock.returnLabel(signed, channelId: "g", at: pkt(2026, 11, 12, 21, 0, 0)), nil)
    // Control: the same strip on a valid future date is found, so the nil above is the sign's doing.
    let unsigned = try decode(Programming.self, gapScheduleJSON(extraDays: #"{"date":"2026-12-05","channels":{"g":[{"start":"09:00","start_minute":540,"minutes":10,"start_second":32400,"seconds":600,"show":"open","programmes":[0]}]}}"#))
    try expect(StationClock.returnLabel(unsigned, channelId: "g", at: pkt(2026, 11, 12, 21, 0, 0)) != nil, "a valid future day is the return")
    // A start the builder cannot write keeps the hour alone, and does not trap converting to Int.
    let huge = try decode(Programming.self, gapScheduleJSON().replacingOccurrences(of: "47024.7", with: "1e24").replacingOccurrences(of: #""start_second":72000"#, with: #""start_second":1e24"#))
    try expectEqual(StationClock.returnLabel(huge, channelId: "g", at: pkt(2026, 11, 1, 12, 0, 0)), "13:03 PKT")
    // The guide's open off-air stretch: the 12th's strip as its return, and no return at all for a
    // start the builder cannot write, never an invented time (Fable, round 7).
    let noon = pkt(2026, 11, 1, 12, 0, 0)
    try expectEqual(StationClock.timeline([p], channel: 21, from: noon, to: noon.addingTimeInterval(3600)).last?.returnAt, pkt(2026, 11, 12, 13, 3, 44).addingTimeInterval(0.7))
    for bad in [huge, try decode(Programming.self, gapScheduleJSON().replacingOccurrences(of: "47024.7", with: "700000").replacingOccurrences(of: #""start_second":72000"#, with: #""start_second":-5"#))] {
        let tail = StationClock.timeline([bad], channel: 21, from: noon, to: noon.addingTimeInterval(3600)).last
        try expectEqual(tail?.openEnd, true)
        try expectEqual(tail?.returnAt, nil)
        try expectEqual(tail?.back(now: noon), nil)
    }
}

func upNextNamesOnlyAStripUnderADayAway() throws {
    let strip = #"{"start":"09:00","start_minute":540,"minutes":10,"start_second":32400,"seconds":600,"show":"open","programmes":[2]}"#
    // On the 12th at 20:05, inside the 20:00 strip, with the next strip on the 14th at 09:00 (37 h off).
    let far = try decode(Programming.self, gapScheduleJSON(extraDays: #"{"date":"2026-11-14","channels":{"g":["# + strip + "]}}"))
    let farAir = try require(StationClock.onAir(far, channel: 21, at: pkt(2026, 11, 12, 20, 5, 0)))
    try expectEqual(farAir.programmeId, "G2")
    try expectEqual(farAir.nextStart, nil)
    try expectEqual(farAir.nextProgrammeId, nil)
    try expectEqual(farAir.nextName, nil)
    // Negative: the 13th at 09:00 instead (12 h 55 m off) is named.
    let near = try decode(Programming.self, gapScheduleJSON().replacingOccurrences(of: #"{"date":"2026-11-13","channels":{"g":[]}}"#, with: #"{"date":"2026-11-13","channels":{"g":["# + strip + "]}}"))
    let nearAir = try require(StationClock.onAir(near, channel: 21, at: pkt(2026, 11, 12, 20, 5, 0)))
    try expectEqual(nearAir.nextStart, "09:00")
    try expectEqual(nearAir.nextProgrammeId, "G3")
    // The boundary, as the label's and upcoming()'s: 24 h exactly is out, a second under is in.
    let edge = #"{"start":"20:05","start_minute":1205,"minutes":10,"start_second":72300,"seconds":600,"show":"open","programmes":[2]}"#
    let atEdge = try decode(Programming.self, gapScheduleJSON().replacingOccurrences(of: #"{"date":"2026-11-13","channels":{"g":[]}}"#, with: #"{"date":"2026-11-13","channels":{"g":["# + edge + "]}}"))
    try expectEqual(try require(StationClock.onAir(atEdge, channel: 21, at: pkt(2026, 11, 12, 20, 5, 0))).nextStart, nil)
    try expectEqual(try require(StationClock.onAir(atEdge, channel: 21, at: pkt(2026, 11, 12, 20, 5, 1))).nextStart, "20:05")
}

func upNextCrossesTheMonthEndFromNextDay() throws {
    // The 30th's last strip runs 20:00-23:00; the 1st's 00:30 is in next_day only (owner,
    // 2026-11-16: "Builder carries next_day"). The same case as station_clock_next_test.mjs.
    let head = #"{"_meta":{"channels":[{"id":"c","number":1,"name":"C"}]},"shows":{"s1":{"slug":"s1","name":"Show One"},"s3":{"slug":"s3","name":"Show Three"}},"programme_order":["A","D"],"programmes":{"A":{"id":"A","title":"a","seconds":10800},"D":{"id":"D","title":"d","display_title":"Title D","seconds":600}},"days":[{"date":"2026-11-30","channels":{"c":[{"start":"20:00","start_minute":1200,"minutes":180,"start_second":72000,"seconds":10800,"show":"s1","programmes":[0]}]}}]"#
    let next = #","next_day":{"date":"2026-12-01","channels":{"c":[{"start":"00:30","start_minute":30,"minutes":10,"start_second":1800,"seconds":600,"show":"s3","programmes":[1]}]}}"#
    let p = try decode(Programming.self, head + next + "}")
    let air = try require(StationClock.onAir(p, channel: 1, at: pkt(2026, 11, 30, 22, 0, 0)))
    try expectEqual(air.programmeId, "A")
    try expectEqual([air.nextStart, air.nextShow?.name, air.nextProgrammeId], ["00:30", "Show Three", "D"])
    try expectEqual(StationClock.returnLabel(p, channelId: "c", at: pkt(2026, 11, 30, 23, 30, 0)), "00:30 PKT")
    // Negative: without next_day, nothing, as before; and a next_day not ahead of today is never read.
    let bare = try decode(Programming.self, head + "}")
    try expectEqual(try require(StationClock.onAir(bare, channel: 1, at: pkt(2026, 11, 30, 22, 0, 0))).nextStart, nil)
    try expectEqual(StationClock.returnLabel(bare, channelId: "c", at: pkt(2026, 11, 30, 23, 30, 0)), nil)
    let stale = try decode(Programming.self, head + next.replacingOccurrences(of: "2026-12-01", with: "2026-11-30") + "}")
    try expectEqual(try require(StationClock.onAir(stale, channel: 1, at: pkt(2026, 11, 30, 22, 0, 0))).nextStart, nil)
}

func followingReadsUpNextFromTheClock() throws {
    // A 20:00–22:00 strip of two one-hour programmes; the next strip, 20:59 the day after, is 24 h
    // 54 min from 20:05 (no Up next) and 23 h 59 min from 21:00 (Up next). The programme that
    // starts at 21:00 must say so, as a fresh clock reading does (Fable, 2026-11-16).
    let raw = #"{"_meta":{"channels":[{"id":"g","number":21,"name":"G"}]},"shows":{"a":{"slug":"a","name":"Show A"},"b":{"slug":"b","name":"Show B"}},"programme_order":["P1","P2","P3"],"programmes":{"P1":{"id":"P1","title":"p1","seconds":3600},"P2":{"id":"P2","title":"p2","seconds":3600},"P3":{"id":"P3","title":"p3","display_title":"Three","seconds":600}},"days":[{"date":"2026-11-12","channels":{"g":[{"start":"20:00","start_minute":1200,"minutes":120,"start_second":72000,"seconds":7200,"show":"a","programmes":[0,1]}]}},{"date":"2026-11-13","channels":{"g":[{"start":"20:59","start_minute":1259,"minutes":10,"start_second":75540,"seconds":600,"show":"b","programmes":[2]}]}}]}"#
    let p = try decode(Programming.self, raw)
    let first = try require(StationClock.onAir(p, channel: 21, at: pkt(2026, 11, 12, 20, 5, 0)))
    try expectEqual(first.nextStart, nil)
    let at = pkt(2026, 11, 12, 21, 0, 0)
    let handed = try require(StationClock.following(first, in: p, at: at))
    let fresh = try require(StationClock.onAir(p, channel: 21, at: at))
    try expectEqual(handed.programmeId, "P2")
    try expectEqual([handed.nextStart, handed.nextShow?.name, handed.nextProgrammeStart, handed.nextAt],
                    ["20:59", "Show B", "20:59", "20:59"])
    try expectEqual([handed.nextStart, handed.nextShow?.name], [fresh.nextStart, fresh.nextShow?.name])
}

/// The 01:39 strip on channel `radio`, 1 November 2026, from programming-2026-11.json (Fable,
/// 2026-11-16): its six programmes add up to 2979.7999999999997 s, a hair under the strip's
/// 2979.8, and the last one named the strip's own opener as Up next. The same case as archive
/// tests/station_clock_next_test.mjs.
func radioStripJSON(length: String = "2979.8", nextStart: String = "8943.9") -> String {
    let titles = ["Khawree Mi Zargai Sha", "Tapey — Zeeshan", "Dhola Lamhy Na Wanj Way — Mansoor Ali Malangi",
                  "Dhola Way Dhola Chana Jia — Ashraf Litti", "Jenda Jahan He — Ashraf Litti", "Jenda Jahan He — Ashraf Litti", "الحب اللي كان"]
    let seconds = ["216.6", "304.1", "750.3", "604.1", "552.3", "552.4", "246.8"]
    let ids = ["P1", "P2", "P3", "P4", "P5", "P6", "B1"]
    let programmes = (0..<7).map { #""\#(ids[$0])":{"id":"\#(ids[$0])","title":"t","display_title":"\#(titles[$0])","seconds":\#(seconds[$0])}"# }
    return #"{"_meta":{"channels":[{"id":"radio","number":13,"name":"Channel 13 · Radio"}]},"shows":{"punjab":{"slug":"punjab","name":"Punjab Side"},"baghdad":{"slug":"baghdad","name":"Baghdad"}},"programme_order":["P1","P2","P3","P4","P5","P6","B1"],"programmes":{"# + programmes.joined(separator: ",") + #"},"days":[{"date":"2026-11-01","channels":{"radio":[{"start":"01:39","start_minute":99,"minutes":51,"start_second":5964.1,"seconds":\#(length),"show":"punjab","programmes":[0,1,2,3,4,5]},{"start":"02:29","start_minute":149,"minutes":90,"start_second":\#(nextStart),"seconds":5369.8,"show":"baghdad","programmes":[6]}]}}]}"#
}

func lastProgrammeHandsOverWhateverTheFloatSum() throws {
    let p = try decode(Programming.self, radioStripJSON())
    let air = try require(StationClock.onAir(p, channel: 13, at: pkt(2026, 11, 1, 2, 25, 0)))
    try expectEqual(air.programmeId, "P6")
    try expectEqual([air.nextProgrammeId, air.nextProgrammeStart, air.nextName, air.nextAt], ["B1", "02:29", "الحب اللي كان", "02:29"])
    try expectEqual(air.nextInSlot, false)
    // The same answer when the player hands P5 over to P6, the second P6 starts (02:19:51.5).
    let p5 = try require(StationClock.onAir(p, channel: 13, at: pkt(2026, 11, 1, 2, 19, 0)))
    try expectEqual(p5.programmeId, "P5")
    let handed = try require(StationClock.following(p5, in: p, at: pkt(2026, 11, 1, 2, 19, 52)))
    try expectEqual(handed.programmeId, "P6")
    try expectEqual([handed.nextProgrammeId, handed.nextName, handed.nextAt], ["B1", "الحب اللي كان", "02:29"])
    // Negative: a roster a second short of its strip still runs round to its opener.
    let short = try decode(Programming.self, radioStripJSON(length: "2980.8", nextStart: "8944.9"))
    let round = try require(StationClock.onAir(short, channel: 13, at: pkt(2026, 11, 1, 2, 25, 0)))
    try expectEqual([round.programmeId, round.nextProgrammeId, round.nextName], ["P6", "P1", "Khawree Mi Zargai Sha"])
    try expectEqual(round.nextInSlot, true)
    // The half-second edge, written here rather than read from handoverTolerance: 0.4 s short of
    // the strip hands over, 0.6 s short runs round.
    for (length, next) in [("2980.2", "B1"), ("2980.4", "P1")] {
        let start = String(5964.1 + Double(length)!)
        let edge = try decode(Programming.self, radioStripJSON(length: length, nextStart: start))
        try expectEqual(try require(StationClock.onAir(edge, channel: 13, at: pkt(2026, 11, 1, 2, 25, 0))).nextProgrammeId, next, "strip of \(length)")
    }
}

/// The radio 01:39 strip's last file ending on time (Fable, 2026-11-16): the strip ends at
/// 8943.9 and the clock reads whole seconds, so following(P6) at 8943.0–8943.95 still read the
/// strip as on and tuned its opener, "Khawree Mi Zargai Sha", until the slot watch moved it on.
/// The next strip is tuned from its head instead, and its own end watch is armed.
func lastFileEndingOnTimeTunesTheNextStrip() throws {
    let p = try decode(Programming.self, radioStripJSON())
    let p6 = try require(StationClock.onAir(p, channel: 13, at: pkt(2026, 11, 1, 2, 25, 0)))
    try expectEqual(p6.programmeId, "P6")
    let base = pkt(2026, 11, 1, 2, 29, 3)                   // second 8943, 0.9 s before the end
    for offset in [-1.0, 0.0, 0.5, 0.95] {
        let at = base.addingTimeInterval(offset)
        let handed = try require(StationClock.following(p6, in: p, at: at), "at +\(offset)")
        try expectEqual([handed.programmeId, handed.startLabel], ["B1", "02:29"], "at +\(offset)")
        try expectEqual(handed.rosterIndex, 0)
        // From its head: no further in than the strip has run at this moment, which is 0.05 s at +0.95.
        try expectClose(handed.into, max(0, 8943 + offset - 8943.9), tolerance: 1e-6)
        try expectClose(handed.seekTo, handed.into, tolerance: 1e-6)
        // The end watch: seconds to the next strip's end (14313.7), counted from now.
        try expectEqual(StationClock.secondsLeft(in: handed, at: at), Int((14313.7 - (8943 + offset).rounded(.down)).rounded(.up)))
    }
    // Negative: 2.9 s before the end is outside the lead, written here rather than read from
    // handoverLead, and the roster runs round as before.
    try expectEqual(try require(StationClock.following(p6, in: p, at: base.addingTimeInterval(-2))).programmeId, "P1")
    // A strip that does not start for another 2.9 s has no end watch yet.
    let b1 = try require(StationClock.following(p6, in: p, at: base))
    try expectEqual(StationClock.secondsLeft(in: b1, at: base.addingTimeInterval(-3)), nil)
    // A gap after the strip: off air, not the opener.
    let gap = try decode(Programming.self, radioStripJSON(nextStart: "8950.9"))
    let p6g = try require(StationClock.onAir(gap, channel: 13, at: pkt(2026, 11, 1, 2, 25, 0)))
    try expectEqual(StationClock.following(p6g, in: gap, at: base), nil)
}

/// A strip tuned early that is shorter than the lead (night-bazaar, 9 November 2026; Fable,
/// 2026-11-16): a film ends at 2208.3 and "clear cut", 2.4 s, follows. Tuned 1.9 s early, clear cut
/// ends at 2208.8, before the clock reaches 2208.3 by whole seconds, and the clock handed the film
/// back 4010 s in. It hands over to the strip after instead.
func shortStripTunedEarlyHandsOnward() throws {
    let raw = #"{"_meta":{"channels":[{"id":"g","number":21,"name":"G"}]},"shows":{"a":{"slug":"a","name":"Film"},"b":{"slug":"b","name":"Clear"},"c":{"slug":"c","name":"After"}},"programme_order":["F","C","N"],"programmes":{"F":{"id":"F","title":"f","display_title":"Film","seconds":4012.2},"C":{"id":"C","title":"c","display_title":"clear cut","seconds":2.4},"N":{"id":"N","title":"n","display_title":"Next","seconds":600}},"days":[{"date":"2026-11-09","channels":{"g":[{"start":"23:29","start_minute":1409,"minutes":67,"start_second":84596.1,"seconds":4012.2,"show":"a","programmes":[0]},{"start":"00:36","start_minute":2196,"minutes":1,"start_second":88608.3,"seconds":2.4,"show":"b","programmes":[1]},{"start":"00:36","start_minute":2196,"minutes":10,"start_second":88610.7,"seconds":600,"show":"c","programmes":[2]}]}}]}"#
    let p = try decode(Programming.self, raw)
    let film = try require(StationClock.onAir(p, channel: 21, at: pkt(2026, 11, 10, 0, 36, 0)))
    try expectEqual(film.programmeId, "F")
    let fileEnds = pkt(2026, 11, 10, 0, 36, 46).addingTimeInterval(0.4)   // 2206.4, 1.9 s early
    let clear = try require(StationClock.following(film, in: p, at: fileEnds))
    try expectEqual([clear.programmeId, clear.show?.name], ["C", "Clear"])
    try expectEqual(clear.into, 0)
    // Its 2.4 s run out at 2208.8: the strip after, never the film again.
    let after = try require(StationClock.following(clear, in: p, at: fileEnds.addingTimeInterval(2.4)))
    try expectEqual([after.programmeId, after.show?.name], ["N", "After"])
    try expectEqual(after.into, 0)
}

/// The month's last file ending on time: the stores wait for the turn, then tune into the next
/// month's file (written figures, not read from handoverLead).
func monthTurnsOnlyWithinTheLead() throws {
    try expectClose(try require(StationClock.monthTurns(after: pkt(2026, 11, 30, 23, 59, 58).addingTimeInterval(0.5), within: 2)), 1.5, tolerance: 1e-6)
    try expectClose(try require(StationClock.monthTurns(after: pkt(2026, 12, 31, 23, 59, 59), within: 2)), 1, tolerance: 1e-6)
    try expectEqual(StationClock.monthTurns(after: pkt(2026, 11, 30, 23, 59, 57), within: 2), nil)
    try expectEqual(StationClock.monthTurns(after: pkt(2026, 11, 29, 23, 59, 59), within: 2), nil)
    try expectEqual(StationClock.monthTurns(after: pkt(2026, 12, 1, 0, 0, 0), within: 2), nil)
    // The stores' decision: only after the roster's last entry. The midnight schedule moved to the
    // month's end: P1 then P2, ending at 24:00 on 30 November.
    let raw = #"{"_meta":{"channels":[{"id":"g","number":21,"name":"G"}]},"shows":{"a":{"slug":"a","name":"Show A"}},"programme_order":["P1","P2"],"programmes":{"P1":{"id":"P1","title":"p1","seconds":399},"P2":{"id":"P2","title":"p2","seconds":1}},"days":[{"date":"2026-11-30","channels":{"g":[{"start":"23:53","start_minute":1433,"minutes":7,"start_second":86000,"seconds":400,"show":"a","programmes":[0,1]}]}}]}"#
    let p = try decode(Programming.self, raw)
    let p1 = try require(StationClock.onAir(p, channel: 21, at: pkt(2026, 11, 30, 23, 59, 0)))
    let p2 = try require(StationClock.onAir(p, channel: 21, at: pkt(2026, 11, 30, 23, 59, 59)))
    try expectEqual([p1.programmeId, p2.programmeId], ["P1", "P2"])
    let late = pkt(2026, 11, 30, 23, 59, 58).addingTimeInterval(0.5)
    try expectClose(try require(StationClock.monthHandoverWait(after: p2, at: late)), 1.5, tolerance: 1e-6)
    try expectEqual(StationClock.monthHandoverWait(after: p1, at: late), nil)      // mid-roster: no pause
    try expectEqual(StationClock.monthHandoverWait(after: p2, at: pkt(2026, 11, 30, 23, 59, 57)), nil)
}

/// A strip ending at midnight hands over to the next day's first strip, whose end watch counts
/// from the day before.
func lastFileAtMidnightTunesTomorrowsStrip() throws {
    let raw = #"{"_meta":{"channels":[{"id":"g","number":21,"name":"G"}]},"shows":{"a":{"slug":"a","name":"Show A"},"b":{"slug":"b","name":"Show B"}},"programme_order":["P1","P2","P3"],"programmes":{"P1":{"id":"P1","title":"p1","seconds":200},"P2":{"id":"P2","title":"p2","seconds":200},"P3":{"id":"P3","title":"p3","seconds":600}},"days":[{"date":"2026-11-12","channels":{"g":[{"start":"23:53","start_minute":1433,"minutes":7,"start_second":86000,"seconds":400,"show":"a","programmes":[0,1]}]}},{"date":"2026-11-13","channels":{"g":[{"start":"00:00","start_minute":0,"minutes":10,"start_second":0,"seconds":600,"show":"b","programmes":[2]}]}}]}"#
    let p = try decode(Programming.self, raw)
    let last = try require(StationClock.onAir(p, channel: 21, at: pkt(2026, 11, 12, 23, 59, 0)))
    try expectEqual(last.programmeId, "P2")
    let at = pkt(2026, 11, 12, 23, 59, 59)
    let handed = try require(StationClock.following(last, in: p, at: at))
    try expectEqual([handed.programmeId, handed.date], ["P3", "2026-11-13"])
    try expectEqual(handed.into, 0)
    try expectEqual(StationClock.secondsLeft(in: handed, at: at), 601)
    // The last strip of the loaded month: the old walk, and the slot watch loads the next month.
    let month = try decode(Programming.self, raw.replacingOccurrences(of: "2026-11-13", with: "2026-12-01").replacingOccurrences(of: "2026-11-12", with: "2026-11-30"))
    let monthLast = try require(StationClock.onAir(month, channel: 21, at: pkt(2026, 11, 30, 23, 59, 0)))
    try expectEqual(try require(StationClock.following(monthLast, in: month, at: pkt(2026, 11, 30, 23, 59, 59))).programmeId, "P1")
}

/// The 03:05 strip on channel `mujra`, 1 November 2026 (Fable, 2026-11-16): its 23rd programme
/// starts at second 17780, and taking 6624.8 seconds down the roster leaves 313.0999999999988 of
/// the 22nd's 313.1, so the clock still read the 22nd as on. As in station_clock_next_test.mjs.
func handoverAHairBeforeItsSecondIsOnAtThatSecond() throws {
    let lengths = [266.7, 266.6, 319.4, 297.2, 368.8, 424.6, 335.5, 318.6, 284.3, 263.4, 267.5, 293, 267.9,
                   267.5, 309.1, 267.5, 333.5, 252.2, 273.2, 316.1, 319.1, 313.1, 349.1, 293.8]
    let programmes = lengths.enumerated().map { #""M\#($0.offset)":{"id":"M\#($0.offset)","title":"m","seconds":\#($0.element)}"# }
    let order = lengths.indices.map { "\"M\($0)\"" }.joined(separator: ",")
    let roster = lengths.indices.map(String.init).joined(separator: ",")
    let p = try decode(Programming.self, #"{"_meta":{"channels":[{"id":"mujra","number":1,"name":"Mujra"}]},"shows":{"m":{"slug":"m","name":"Mujra"}},"programme_order":["# + order + #"],"programmes":{"# + programmes.joined(separator: ",") + #"},"days":[{"date":"2026-11-01","channels":{"mujra":[{"start":"03:05","start_minute":185,"minutes":122,"start_second":11155.2,"seconds":7267.7,"show":"m","programmes":["# + roster + #"]}]}}]}"#)
    let slot = try require(p.days.first?.channels["mujra"]?.first)
    let at = StationClock.positionInSlot(p, slot: slot, second: 17_780)
    try expectEqual(at.index, 22)
    try expectEqual(at.into, 0)
    // Negative: the second before is still the 22nd, a second from its end.
    let before = StationClock.positionInSlot(p, slot: slot, second: 17_779)
    try expectEqual(before.index, 21)
    try expectClose(before.into, 312.1)
}

func returnTimeWeighsEachStripByItsOwnDay() throws {
    // Filed on the 5th at 25:00 (01:00 on the 6th), and the 6th's own 00:30: the 6th's is first.
    let late = #"{"date":"2026-11-05","channels":{"g":[{"start":"01:00","start_minute":1500,"minutes":10,"start_second":90000,"seconds":600,"show":"open","programmes":[2]}]}}"#
    let early = #"{"date":"2026-11-06","channels":{"g":[{"start":"00:30","start_minute":30,"minutes":10,"start_second":1800,"seconds":600,"show":"open","programmes":[1]}]}}"#
    let both = try decode(Programming.self, gapScheduleJSON().replacingOccurrences(of: #"{"date":"2026-11-05","channels":{"g":[]}}"#, with: late)
        .replacingOccurrences(of: #"{"date":"2026-11-06","channels":{"g":[]}}"#, with: early))
    let first = try require(StationClock.nextSlot(both, channel: "g", iso: "2026-11-02", minute: 720, second: 43_200))
    try expectEqual([first.slot.start, first.date], ["00:30", "2026-11-06"])
    // Without the 6th's strip, the 5th's late one, labelled with the day it airs on (the 6th).
    let lateOnly = try decode(Programming.self, gapScheduleJSON().replacingOccurrences(of: #"{"date":"2026-11-05","channels":{"g":[]}}"#, with: late))
    try expectEqual(try require(StationClock.nextSlot(lateOnly, channel: "g", iso: "2026-11-02", minute: 720, second: 43_200)).date, "2026-11-05")
    try expectEqual(StationClock.returnLabel(lateOnly, channel: "g", iso: "2026-11-02", second: 43_200), "01:00 PKT on Friday 6 November")
    // A tie on the first later day keeps the file's first, as the site's sort did.
    let tie = #"{"date":"2026-11-03","channels":{"g":[{"start":"09:00","start_minute":540,"minutes":10,"start_second":32400,"seconds":600,"show":"open","programmes":[2]},{"start":"09:00","start_minute":540,"minutes":10,"start_second":32400,"seconds":600,"show":"open","programmes":[1]}]}}"#
    let tied = try decode(Programming.self, gapScheduleJSON().replacingOccurrences(of: #"{"date":"2026-11-03","channels":{"g":[]}}"#, with: tie))
    try expectEqual(try require(StationClock.nextSlot(tied, channel: "g", iso: "2026-11-01", minute: 720, second: 43_200)).slot.programmes, [2])
}

func aLateFiledStripDoesNotHideAnEarlierStripOnTheNextDay() throws {
    // Filed on the 5th at 26:00 (02:00 on the 6th); at 23:00 on the 5th the 6th's own 00:30 comes first.
    let late = #"{"date":"2026-11-05","channels":{"g":[{"start":"02:00","start_minute":1560,"minutes":10,"start_second":93600,"seconds":600,"show":"open","programmes":[2]}]}}"#
    let early = #"{"date":"2026-11-06","channels":{"g":[{"start":"00:30","start_minute":30,"minutes":10,"start_second":1800,"seconds":600,"show":"open","programmes":[1]}]}}"#
    let both = try decode(Programming.self, gapScheduleJSON().replacingOccurrences(of: #"{"date":"2026-11-05","channels":{"g":[]}}"#, with: late)
        .replacingOccurrences(of: #"{"date":"2026-11-06","channels":{"g":[]}}"#, with: early))
    let next = try require(StationClock.nextSlot(both, channel: "g", iso: "2026-11-05", minute: 1380, second: 82_800))
    try expectEqual([next.slot.start, next.date], ["00:30", "2026-11-06"])
    try expectEqual(StationClock.returnLabel(both, channel: "g", iso: "2026-11-05", second: 82_800), "00:30 PKT")
    // Negative: without the 6th's strip, the late one is still the answer; a strip inside today still wins.
    let lateOnly = try decode(Programming.self, gapScheduleJSON().replacingOccurrences(of: #"{"date":"2026-11-05","channels":{"g":[]}}"#, with: late))
    try expectEqual(try require(StationClock.nextSlot(lateOnly, channel: "g", iso: "2026-11-05", minute: 1380, second: 82_800)).slot.start, "02:00")
}

func aCarriedStripGivesWayWhenTheDaysOwnStripStarts() throws {
    let json = #"{"_meta":{"channels":[{"id":"g","number":21,"name":"Channel 21 · Gap"}]},"shows":{"s":{"slug":"s","name":"Show"}},"programme_order":["A","B"],"programmes":{"A":{"id":"A","title":"carried","seconds":5400},"B":{"id":"B","title":"own","seconds":600}},"days":[{"date":"2026-11-05","channels":{"g":[{"start":"23:30","start_minute":1410,"minutes":90,"start_second":84600,"seconds":5400,"show":"s","programmes":[0]}]}},{"date":"2026-11-06","channels":{"g":[{"start":"00:30","start_minute":30,"minutes":10,"start_second":1800,"seconds":600,"show":"s","programmes":[1]}]}}]}"#
    let p = try decode(Programming.self, json)
    let slots = StationClock.timeline([p], channel: 21, from: pkt(2026, 11, 6, 0, 0, 0), to: pkt(2026, 11, 6, 1, 30, 0))
    try expectEqual(slots.first?.end, pkt(2026, 11, 6, 0, 30, 0), "the carried programme ends where the day's own strip starts")
    try expect(slots.contains { $0.start == pkt(2026, 11, 6, 0, 30, 0) && $0.end == pkt(2026, 11, 6, 0, 40, 0) }, "and the strip is drawn from its own start")
}

func followingWalksTheRosterAndHandsBackToTheClock() throws {
    let p = try syntheticSchedule()
    let inside = pkt(2026, 10, 10, 6, 12, 30)       // p1, 150 s in
    let current = try require(StationClock.onAir(p, channel: 1, at: inside))
    // Still inside the slot: the next roster entry, from its head, read from its clean_start.
    let next = try require(StationClock.following(current, in: p, at: inside))
    try expectEqual(next.rosterIndex, 2)
    try expectEqual(next.programmeId, "p2")
    try expectEqual(next.into, 0)
    try expectEqual(next.seekTo, 0)
    try expectEqual(next.slot, current.slot)
    try expectEqual([next.startLabel, next.endLabel, next.nextStart ?? "-"], ["06:00", "07:00", "07:00"])
    // The last entry wraps to the first, and a clean_start is the seek point.
    let wrapped = try require(StationClock.following(next, in: p, at: inside))
    try expectEqual(wrapped.rosterIndex, 0)
    try expectEqual(wrapped.programmeId, "p0")
    let intoP1 = try require(StationClock.following(wrapped, in: p, at: inside))
    try expectEqual(intoP1.programmeId, "p1")
    try expectEqual(intoP1.seekTo, 20)
    try expectEqual(intoP1.into, 0)
    // A one-programme roster replays itself.
    let single = try require(StationClock.onAir(p, channel: 1, at: pkt(2026, 10, 10, 7, 10, 0)))
    try expectEqual(try require(StationClock.following(single, in: p, at: pkt(2026, 10, 10, 7, 10, 0))).rosterIndex, 0)
    // Past the slot's end, or the same minutes on another day: the clock answers.
    let after = pkt(2026, 10, 10, 7, 0, 0)
    try expectEqual(StationClock.following(current, in: p, at: after), StationClock.onAir(p, channelId: "transfers", at: after))
    try expectEqual(StationClock.following(current, in: p, at: after)?.programmeId, "p3")
    let nextDay = pkt(2026, 10, 11, 6, 12, 30)
    try expectEqual(StationClock.following(current, in: p, at: nextDay), StationClock.onAir(p, channelId: "transfers", at: nextDay))
    try expectEqual(StationClock.following(current, in: p, at: nextDay)?.date, "2026-10-11")
    // Off air after the slot: nil.
    try expectEqual(StationClock.following(current, in: p, at: pkt(2026, 10, 10, 8, 30, 0)), nil)
}

/// `year` and `part` reach the strip only if the decoder reads them (Fable refute, 2026-11-16:
/// both were declared and never decoded, so every strip showed neither). Lenient like `title`.
func programmeDecodesYearAndPart() throws {
    let both = try decode(Programming.Programme.self, #"{"id":"x","year":1988,"part":"Part 4 of 5"}"#)
    try expectEqual(both.year, 1988)
    try expectEqual(both.part, "Part 4 of 5")
    let wrong = try decode(Programming.Programme.self, #"{"id":"x","year":"1988","part":4}"#)
    try expectEqual(wrong.year, nil)
    try expectEqual(wrong.part, nil)
}

/// Just after midnight on the 1st, Up next starts on last month's late strip (prev_day) and goes
/// on into the 1st (Fable refute, 2026-11-16: it stopped after one strip).
func upcomingWalksOnFromPrevDay() throws {
    let url = fixtureURL.deletingLastPathComponent().appendingPathComponent("station-clock-fixture-2026-12.json")
    let p = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url)).programming
    let got = StationClock.upcoming(p, channelId: "radio", at: pkt(2026, 12, 1, 0, 5, 0), count: 5)
    try expectEqual(got.map { "\($0.date) \($0.startLabel)" },
                    ["2026-11-30 00:12", "2026-12-01 01:11", "2026-12-01 02:50", "2026-12-01 02:59", "2026-12-01 03:52"])
}

func upcomingListsTheNextStripsInOrder() throws {
    let p = try syntheticSchedule()
    func labels(_ strips: [ScheduleStrip]) -> [String] { strips.map { "\($0.date) \($0.startLabel)-\($0.endLabel) \($0.show?.slug ?? "-")" } }
    // On air at 06:12:30: the rest of the day, then across midnight into the last day held.
    try expectEqual(labels(StationClock.upcoming(p, channelId: "transfers", at: pkt(2026, 10, 10, 6, 12, 30), count: 3)),
                    ["2026-10-10 07:00-08:00 b", "2026-10-10 23:00-00:00 a", "2026-10-11 00:00-00:00 -"])
    // The first strip up next is the one OnAir already names, everywhere on the hand-made day.
    var t = pkt(2026, 10, 10, 0, 0, 0)
    while t < pkt(2026, 10, 11, 0, 0, 0) {
        defer { t = t.addingTimeInterval(397) }
        let first = StationClock.upcoming(p, channelId: "transfers", at: t, count: 1).first
        if let air = StationClock.onAir(p, channelId: "transfers", at: t) {
            try expectEqual(first?.startLabel, air.nextStart)
            try expectEqual(first?.show?.slug, air.nextShow?.slug)
        } else {
            try expectEqual(first?.startLabel, StationClock.returnTime(p, channelId: "transfers", at: t))
        }
    }
    // Off air between strips: up next is the strip it returns with.
    try expectEqual(labels(StationClock.upcoming(p, channelId: "transfers", at: pkt(2026, 10, 10, 8, 0, 0), count: 1)),
                    ["2026-10-10 23:00-00:00 a"])
    // The last strip of the day hands over to the first of the next day, and the list stops at
    // 24 hours, though the schedule holds later days (it prints hours with no day)...
    try expectEqual(labels(StationClock.upcoming(p, channelId: "transfers", at: pkt(2026, 10, 10, 23, 30, 0), count: 5)),
                    ["2026-10-11 00:00-00:00 -"])
    // ...where the return still reaches the next of them, with its day.
    try expectEqual(StationClock.returnStrip(p, channelId: "transfers", at: pkt(2026, 10, 11, 12, 0, 0))?.date, "2026-12-31")
    try expectEqual(StationClock.returnLabel(p, channelId: "transfers", at: pkt(2026, 10, 11, 12, 0, 0)), "00:00 PKT on Thursday 31 December")
    // The last strip of the grid has nothing after it, however many are asked for.
    try expectEqual(StationClock.upcoming(p, channelId: "transfers", at: pkt(2028, 3, 1, 12, 0, 0), count: 5).count, 0)
    try expectEqual(StationClock.returnStrip(p, channelId: "transfers", at: pkt(2028, 3, 1, 12, 0, 0)), nil)
    // Month and year boundaries the grid holds are crossed; the day after them is not invented.
    try expectEqual(labels(StationClock.upcoming(p, channelId: "transfers", at: pkt(2026, 4, 30, 12, 0, 0), count: 3)),
                    ["2026-05-01 00:00-00:00 b"])
    try expectEqual(labels(StationClock.upcoming(p, channelId: "transfers", at: pkt(2026, 12, 31, 12, 0, 0), count: 3)),
                    ["2027-01-01 00:00-00:00 b"])
    try expectEqual(labels(StationClock.upcoming(p, channelId: "transfers", at: pkt(2028, 2, 28, 12, 0, 0), count: 2)),
                    ["2028-02-29 00:00-00:00 b"])
    // The boundary: 24 h exactly is out, a second under is in.
    try expectEqual(StationClock.upcoming(p, channelId: "transfers", at: pkt(2028, 2, 29, 0, 0, 0), count: 2).count, 0)
    try expectEqual(labels(StationClock.upcoming(p, channelId: "transfers", at: pkt(2028, 2, 29, 0, 0, 1), count: 2)),
                    ["2028-03-01 00:00-00:00 a"])
    // Nothing for a count of zero, an unknown channel, or a day the schedule does not hold.
    try expectEqual(StationClock.upcoming(p, channelId: "transfers", at: pkt(2026, 10, 10, 6, 0, 0), count: 0).count, 0)
    try expectEqual(StationClock.upcoming(p, channelId: "nope", at: pkt(2026, 10, 10, 6, 0, 0), count: 3).count, 0)
    try expectEqual(StationClock.upcoming(p, channelId: "transfers", at: pkt(2026, 10, 9, 6, 0, 0), count: 3).count, 0)
    // Channel 2 airs one strip and then nothing: off air with no return, and no list.
    try expectEqual(StationClock.upcoming(p, channelId: "audio", at: pkt(2026, 10, 10, 6, 10, 0), count: 3).count, 0)
}

func secondsLeftCountsDownToTheSlotEnd() throws {
    let p = try syntheticSchedule()
    let air = try require(StationClock.onAir(p, channel: 1, at: pkt(2026, 10, 10, 6, 12, 30)))
    try expectEqual(StationClock.secondsLeft(in: air, at: pkt(2026, 10, 10, 6, 12, 30)), 47 * 60 + 30)
    try expectEqual(StationClock.secondsLeft(in: air, at: pkt(2026, 10, 10, 6, 59, 59)), 1)
    // The moment the slot ends the clock has left it, and so more than three seconds before it
    // began (a strip following() tuned early is counted from then), and on another day.
    try expectEqual(StationClock.secondsLeft(in: air, at: pkt(2026, 10, 10, 7, 0, 0)), nil)
    try expectEqual(StationClock.secondsLeft(in: air, at: pkt(2026, 10, 10, 5, 59, 57)), 3603)
    try expectEqual(StationClock.secondsLeft(in: air, at: pkt(2026, 10, 10, 5, 59, 56)), nil)
    try expectEqual(StationClock.secondsLeft(in: air, at: pkt(2026, 10, 11, 6, 12, 30)), nil)
    // And at that moment the clock has the next strip on air: now is never the slot just gone.
    try expectEqual(StationClock.onAir(p, channel: 1, at: pkt(2026, 10, 10, 7, 0, 0))?.startLabel, "07:00")
    // The last strip of the day ends at midnight.
    let late = try require(StationClock.onAir(p, channel: 1, at: pkt(2026, 10, 10, 23, 59, 0)))
    try expectEqual(StationClock.secondsLeft(in: late, at: pkt(2026, 10, 10, 23, 59, 59)), 1)
    try expectEqual(StationClock.secondsLeft(in: late, at: pkt(2026, 10, 11, 0, 0, 0)), nil)
}

/// The earliest month file the site checkout holds, and its first and last day as instants. The
/// real-data clock tests were written on October's file, which has since rotated out, so they read
/// whichever month is there (Skip when none is).
func realEarliestMonth() throws -> (p: Programming, key: String, first: Date, last: Date) {
    let directory = repoRoot.appendingPathComponent("data/khajistan-tv")
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue else {
        throw Skip(reason: "data/khajistan-tv is not in this checkout")
    }
    let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
    guard let key = names.filter({ $0.hasPrefix("programming-20") && $0.hasSuffix(".json") })
        .map({ String($0.dropFirst("programming-".count).dropLast(".json".count)) }).sorted().first else {
        throw Skip(reason: "data/khajistan-tv/programming-*.json is not in this checkout")
    }
    let p = try realProgramming(key)
    func instant(_ iso: String, _ h: Int, _ m: Int, _ s: Int) throws -> Date {
        let parts = iso.split(separator: "-").compactMap { Int($0) }
        try expectEqual(parts.count, 3, iso)
        return pkt(parts[0], parts[1], parts[2], h, m, s)
    }
    let first = try require(p.days.map(\.date).min()), last = try require(p.days.map(\.date).max())
    return (p, key, try instant(first, 0, 0, 0), try instant(last, 23, 59, 59))
}

func realUpcomingAgreesWithOnAir() throws {
    let (p, key, first, last) = try realEarliestMonth()
    var checked = 0
    for number in StationClock.channelNumbers(p) {
        let id = try require(StationClock.channelId(p, number: number))
        var t = first
        while t <= last {
            defer { t = t.addingTimeInterval(3517) }
            let strips = StationClock.upcoming(p, channelId: id, at: t, count: 4)
            let now = StationClock.stationNow(t)
            // Off air, the list opens on the return strip when it is under 24 hours away, and is
            // empty when it is further (the dark channels of early November): the plate gives its day.
            let back = StationClock.returnStrip(p, channelId: id, at: t)
            try expectEqual(back?.startLabel, StationClock.returnTime(p, channelId: id, at: t))
            let soon = back.flatMap { StationClock.secondsAhead(($0.slot, $0.date), iso: now.iso, second: Double(now.seconds)) }.map { $0 < 86_400 } ?? false
            let air = StationClock.onAir(p, channelId: id, at: t)
            let expectedFirst = air != nil ? air?.nextStart : (soon ? back?.startLabel : nil)
            try expectEqual(strips.first?.startLabel, expectedFirst)
            // Soonest first, and every strip starts after now (read in seconds: a strip filed on a
            // day can start past its midnight).
            // Each strip's distance from now in absolute seconds (its filing day counted in), so a
            // strip filed yesterday that is already past is not read as upcoming.
            let ahead = try strips.map { try require(StationClock.secondsAhead(($0.slot, $0.date), iso: now.iso, second: Double(now.seconds)), "\(key) ch \(number): unreadable day \($0.date)") }
            try expect(zip(ahead, ahead.dropFirst()).allSatisfy { $0 < $1 }, "\(key) ch \(number): not soonest first")
            try expect(ahead.allSatisfy { $0 > 0 }, "\(key) ch \(number): a strip that is not after now")
            checked += 1
        }
    }
    print("      \(checked) instants across \(key)")
}

/// state-tv 09:59 on 16 November 2026, cut down: the strip closes on a 5 s ident and a 1 s ident.
/// The player hands X over to Y half a second after Y's start on the clock, at the whole second.
/// following() said Up next was the next strip's N, because Y started from its head then "ends"
/// at the strip's end; the clock, and the roster walk that plays next, say Z.
func followingAskedLateKeepsTheLastShortIdentInUpNext() throws {
    let json = #"{"_meta":{"channels":[{"id":"state-tv","number":5,"name":"Channel 5"}]},"shows":{"brk":{"slug":"brk","name":"The Break"},"ptv":{"slug":"ptv","name":"PTV"}},"programme_order":["X","Y","Z","N"],"programmes":{"X":{"id":"X","title":"t","display_title":"Ident X","seconds":7},"Y":{"id":"Y","title":"t","display_title":"Ident Y","seconds":5},"Z":{"id":"Z","title":"t","display_title":"Ident Z","seconds":1},"N":{"id":"N","title":"t","display_title":"Parosi","seconds":600}},"days":[{"date":"2026-11-01","channels":{"state-tv":[{"start":"00:01","start_minute":1,"minutes":1,"start_second":100.5,"seconds":13,"show":"brk","programmes":[0,1,2]},{"start":"00:01","start_minute":1,"minutes":10,"start_second":113.5,"seconds":600,"show":"ptv","programmes":[3]}]}}]}"#
    let p = try decode(Programming.self, json)
    let x = try require(StationClock.onAir(p, channel: 5, at: pkt(2026, 11, 1, 0, 1, 42)))
    try expectEqual(x.programmeId, "X")
    let at = pkt(2026, 11, 1, 0, 1, 48)                     // second 108; Y starts at 107.5
    let handed = try require(StationClock.following(x, in: p, at: at))
    let fresh = try require(StationClock.onAir(p, channel: 5, at: at))
    try expectEqual([handed.programmeId, handed.nextProgrammeId], ["Y", "Z"])
    try expectEqual(handed.nextInSlot, true)
    try expectEqual([handed.nextProgrammeId, handed.nextName], [fresh.nextProgrammeId, fresh.nextName])
    try expectClose(handed.into, 0, tolerance: 1e-9)        // the file still plays from its head
    // Negative: handed Z, the strip's last, Up next is the next strip.
    let z = try require(StationClock.following(handed, in: p, at: pkt(2026, 11, 1, 0, 1, 53)))
    try expectEqual([z.programmeId, z.nextProgrammeId], ["Z", "N"])
}

/// A strip tuned up to 2 s early (CodeRabbit, 2026-12-11): A (1 s) is tuned at 3598 for a strip
/// that starts at 3600, and ends at 3599. Before the strip begins the clock wraps to yesterday and
/// lands on B 1127 s in, so reading Up next from the clock put B's end at 01:01. B plays from its
/// head at 3599, so it ends at 4799 and Up next is at 01:19.
func followingBeforeTheStripStartsKeepsTheAskedSecond() throws {
    let json = #"{"_meta":{"channels":[{"id":"state-tv","number":5,"name":"Channel 5"}]},"shows":{"a":{"slug":"a","name":"Before"},"b":{"slug":"b","name":"Strip"},"c":{"slug":"c","name":"After"}},"programme_order":["P","A","B","N"],"programmes":{"P":{"id":"P","title":"t","display_title":"Prev","seconds":600},"A":{"id":"A","title":"t","display_title":"Ident A","seconds":1},"B":{"id":"B","title":"t","display_title":"Film B","seconds":1200},"N":{"id":"N","title":"t","display_title":"Next","seconds":600}},"days":[{"date":"2026-11-01","channels":{"state-tv":[{"start":"00:50","start_minute":50,"minutes":10,"start_second":3000,"seconds":600,"show":"a","programmes":[0]},{"start":"01:00","start_minute":60,"minutes":20,"start_second":3600,"seconds":1201,"show":"b","programmes":[1,2]},{"start":"01:20","start_minute":80,"minutes":10,"start_second":4801,"seconds":600,"show":"c","programmes":[3]}]}}]}"#
    let p = try decode(Programming.self, json)
    let prev = try require(StationClock.onAir(p, channel: 5, at: pkt(2026, 11, 1, 0, 55, 0)))
    try expectEqual(prev.programmeId, "P")
    let a = try require(StationClock.following(prev, in: p, at: pkt(2026, 11, 1, 0, 59, 58)))
    try expectEqual(a.programmeId, "A")
    let b = try require(StationClock.following(a, in: p, at: pkt(2026, 11, 1, 0, 59, 59)))
    try expectEqual(b.programmeId, "B")
    try expectEqual(b.nextProgrammeStart, "01:19")
}

/// At every handover inside a strip of the real November file, the programme following() hands
/// over to says what a fresh onAir says at that second: the same programme, and the same Up next.
/// The last programme of a full roster named the strip's own opener from onAir and the next
/// strip's from following(), on about 2% of readings (Fable, 2026-11-16). The minute labels are
/// not compared: following() starts the file from its head at the whole second it is asked, so
/// its "ends at" can be up to a second later than the schedule's, and on 615 of these handovers
/// that second crosses a minute.
/// The next programme is cued only inside the slot, only once the file has 30 s left, and the cut
/// takes it only when it is the programme following() hands over, from the same tuning, loaded.
func programmeCueTakesOnlyTheProgrammeHandedOver() throws {
    let p = try decode(Programming.self, #"{"_meta":{"channels":[{"id":"c","number":1,"name":"C"}]},"shows":{"s":{"slug":"s","name":"S"}},"programme_order":["A","B","C"],"programmes":{"A":{"id":"A","title":"a","seconds":600},"B":{"id":"B","title":"b","seconds":300,"clean_start":4},"C":{"id":"C","title":"c","seconds":300}},"days":[{"date":"2026-11-01","channels":{"c":[{"start":"03:05","start_minute":185,"minutes":20,"start_second":11100,"seconds":1196,"show":"s","programmes":[0,1,2]}]}}]}"#)
    let a = try require(StationClock.onAir(p, channel: 1, at: pkt(2026, 11, 1, 3, 6, 0)))
    try expectEqual(a.programmeId, "A")
    try expect(ProgrammeCue.cues(a), "the roster's first is followed inside the slot")
    let b = try require(StationClock.following(a, in: p, at: pkt(2026, 11, 1, 3, 14, 59)))
    try expectEqual(b.programmeId, "B")
    try expectEqual(b.seekTo, 4)
    try expect(ProgrammeCue.takes(cued: b, cuedGeneration: 5, next: b, generation: 5, ready: true))
    // Negatives: not loaded, cued under another tuning, another programme, another start.
    try expect(!ProgrammeCue.takes(cued: b, cuedGeneration: 5, next: b, generation: 5, ready: false))
    try expect(!ProgrammeCue.takes(cued: b, cuedGeneration: 4, next: b, generation: 5, ready: true))
    let c = try require(StationClock.following(b, in: p, at: pkt(2026, 11, 1, 3, 19, 55)))
    try expectEqual(c.programmeId, "C")
    try expect(!ProgrammeCue.takes(cued: c, cuedGeneration: 5, next: b, generation: 5, ready: true))
    var moved = b
    moved.seekTo = 0
    try expect(!ProgrammeCue.takes(cued: moved, cuedGeneration: 5, next: b, generation: 5, ready: true))
    // The roster's last: what follows is decided by the clock at the cut, so nothing is cued.
    try expect(!ProgrammeCue.cues(c))
    // Due at 30 s left and not before; never on a file with no length or already over.
    try expect(!ProgrammeCue.due(duration: 100, at: 69.9))
    try expect(ProgrammeCue.due(duration: 100, at: 70))
    try expect(!ProgrammeCue.due(duration: 100, at: 100))
    try expect(!ProgrammeCue.due(duration: .nan, at: 10))
}

func realFollowingAgreesWithOnAirAtEveryHandover() throws {
    let p = try realProgramming("2026-11")
    var checked = 0, lastOfRoster = 0, short = 0, mismatches: [String] = []
    for day in p.days {
        let parts = day.date.split(separator: "-").compactMap { Int($0) }
        let midnight = pkt(parts[0], parts[1], parts[2])
        for (channel, strips) in day.channels {
            for slot in strips where slot.programmes.count > 1 {
                var h = slot.startSecond
                for i in 1..<slot.programmes.count {
                    h += StationClock.runSeconds(p.programmes[p.programme_order[slot.programmes[i - 1]]])
                    // The second before the handover, and the first whole second after it, from
                    // the handover as written (the builder works to the millisecond): the float
                    // sum here drifts both ways, 17779.999999999996 for 17780 and 53189.000000000015
                    // for 53189.
                    let mark = (h * 1000).rounded() / 1000
                    let before = midnight.addingTimeInterval((mark - 1).rounded(.down))
                    let after = midnight.addingTimeInterval(mark.rounded(.up))
                    // A programme under two seconds can hold no whole second of its own on
                    // either side; those are counted and passed over, never anything else.
                    let previousRun = StationClock.runSeconds(p.programmes[p.programme_order[slot.programmes[i - 1]]])
                    if previousRun < 2 { short += 1; continue }
                    let current = try require(StationClock.onAir(p, channelId: channel, at: before), "\(day.date) \(channel) \(slot.start) #\(i)")
                    let fresh = try require(StationClock.onAir(p, channelId: channel, at: after), "\(day.date) \(channel) \(slot.start) #\(i)")
                    let handed = try require(StationClock.following(current, in: p, at: after))
                    let indices = [current.rosterIndex, fresh.rosterIndex, handed.rosterIndex]
                    let a = [handed.programmeId, handed.nextProgrammeId, handed.nextName, handed.nextStart, handed.nextInSlot ? "in" : "out"]
                    let b = [fresh.programmeId, fresh.nextProgrammeId, fresh.nextName, fresh.nextStart, fresh.nextInSlot ? "in" : "out"]
                    if indices != [i - 1, i, i] || current.slot != slot || fresh.slot != slot || a != b {
                        if mismatches.count < 5 { mismatches.append("\(day.date) \(channel) \(slot.start) #\(i): roster \(indices), \(a) vs \(b)") }
                        mismatches.append("")
                    }
                    checked += 1
                    if i == slot.programmes.count - 1 { lastOfRoster += 1 }
                }
            }
        }
    }
    print("      \(checked) handovers (\(lastOfRoster) onto a roster's last), \(mismatches.filter(\.isEmpty).count) disagree, \(short) after a programme under 2 s passed over")
    try expect(mismatches.isEmpty, mismatches.filter { !$0.isEmpty }.joined(separator: "\n"))
    try expect(checked >= 10_000, "only \(checked) handovers checked")

    // The last programme's handover, at the strip's end: its file ending on time (0.05 s before)
    // or 1.5 s early, it hands over to what a fresh onAir says a second past the end, the next
    // strip or off air, never the strip's own opener; and the next strip's end watch is armed
    // (Fable measured 4,774 of 5,264 November last programmes tuning the opener, 2026-11-16).
    var ends = 0, dark = 0, roundAgain = 0, monthEnd = 0, chained = 0, chainedBack = 0, endMismatches: [String] = []
    for day in p.days {
        let parts = day.date.split(separator: "-").compactMap { Int($0) }
        let midnight = pkt(parts[0], parts[1], parts[2])
        for (channel, strips) in day.channels {
            for slot in strips where !slot.programmes.isEmpty {
                let label = "\(day.date) \(channel) \(slot.start)"
                let end = slot.endSecond
                guard let last = StationClock.onAir(p, channelId: channel, at: midnight.addingTimeInterval((end - 1).rounded(.down))),
                      last.slot == slot, last.date == day.date else { continue }
                // A roster shorter than its strip may be mid-round at the end; only the last entry hands over.
                guard last.rosterIndex == slot.programmes.count - 1 else { roundAgain += 1; continue }
                let then = midnight.addingTimeInterval(end.rounded(.up))
                if StationClock.stationMonth(then) != StationClock.stationMonth(midnight) { monthEnd += 1; continue }
                let fresh = StationClock.onAir(p, channelId: channel, at: then)
                if fresh == nil { dark += 1 }
                for early in [0.05, 1.5] {
                    let at = midnight.addingTimeInterval(end - early)
                    let handed = StationClock.following(last, in: p, at: at)
                    let a = [handed?.programmeId, handed?.nextProgrammeId, handed?.nextName, handed?.nextStart, handed?.date, handed?.startLabel]
                    let b = [fresh?.programmeId, fresh?.nextProgrammeId, fresh?.nextName, fresh?.nextStart, fresh?.date, fresh?.startLabel]
                    var bad = a != b || handed?.slot != fresh?.slot
                    if let handed {
                        bad = bad || handed.into < 0 || handed.into > fresh!.into || StationClock.secondsLeft(in: handed, at: at) == nil
                        // The handed programme's own file ending on time: never the strip it left.
                        let ends = at.addingTimeInterval(StationClock.runSeconds(handed.programme) - handed.into)
                        let onward = StationClock.following(handed, in: p, at: ends)
                        if onward?.slot == last.slot, onward?.date == last.date { bad = true; chainedBack += 1 }
                        chained += 1
                    }
                    if bad, endMismatches.count < 5 { endMismatches.append("\(label) -\(early) s: \(a) vs \(b)") }
                    if bad { endMismatches.append("") }
                }
                ends += 1
            }
        }
    }
    print("      \(ends) strip ends (\(dark) into a dark gap), \(endMismatches.filter(\.isEmpty).count) disagree, \(chainedBack) of \(chained) handed back to the strip they left; \(roundAgain) mid-round and \(monthEnd) at the month's end passed over")
    try expect(endMismatches.isEmpty, endMismatches.filter { !$0.isEmpty }.joined(separator: "\n"))
    try expect(ends >= 4_000, "only \(ends) strip ends checked")
}

// MARK: - Station clock: differential against the site's own JS

struct Fixture: Decodable {
    struct Case: Decodable {
        struct Expect: Decodable, Equatable {
            let channelId: String
            let date: String
            let programmeId: String
            let rosterIndex: Int
            let into: Double
            let seekTo: Double
            let startLabel: String
            let endLabel: String
            let nextStart: String?
            let slotStart: String
            let slotStartMinute: Int
            /// Only in the December fixture (station-clock-fixture-2026-12.json).
            var nextProgrammeId: String? = nil
            var nextProgrammeStart: String? = nil
            var nowName: String? = nil
            var nextName: String? = nil
            var nextAt: String? = nil
        }

        let nowMs: Double
        let channel: Int
        let expect: Expect?
    }

    let source: String
    let generatedFrom: String
    let programming: Programming
    let cases: [Case]
}

var loadedFixture: Fixture?
func fixture() throws -> Fixture {
    if let loadedFixture { return loadedFixture }
    let decoded = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: fixtureURL))
    loadedFixture = decoded
    return decoded
}

/// What differs between the Swift clock and the JS answer for one case. Empty means they agree.
func mismatches(_ p: Programming, _ c: Fixture.Case) -> [String] {
    let air = StationClock.onAir(p, channel: c.channel, at: Date(timeIntervalSince1970: c.nowMs / 1000))
    guard let want = c.expect else {
        if let air { return ["expected off air, swift has \(air.programmeId)"] }
        return []
    }
    guard let air else { return ["expected \(want.programmeId), swift is off air"] }
    var out: [String] = []
    func check<T: Equatable>(_ name: String, _ swift: T, _ js: T) {
        if swift != js { out.append("\(name): swift \(swift), js \(js)") }
    }
    check("channelId", air.channelId, want.channelId)
    check("date", air.date, want.date)
    check("programmeId", air.programmeId, want.programmeId)
    check("rosterIndex", air.rosterIndex, want.rosterIndex)
    check("startLabel", air.startLabel, want.startLabel)
    check("endLabel", air.endLabel, want.endLabel)
    check("nextStart", air.nextStart, want.nextStart)
    check("slotStart", air.slot.start, want.slotStart)
    check("slotStartMinute", air.slot.start_minute, want.slotStartMinute)
    if !(abs(air.into - want.into) <= 1e-6) { out.append("into: swift \(air.into), js \(want.into)") }
    if !(abs(air.seekTo - want.seekTo) <= 1e-6) { out.append("seekTo: swift \(air.seekTo), js \(want.seekTo)") }
    return out
}

func stationClockMatchesTheJS() throws {
    let f = try fixture()
    try expectEqual(f.source, "programming-2026-10.json")
    try expectEqual(f.generatedFrom, "kj-station-clock.js")
    let cases = f.cases
    try expect(cases.count >= 400, "only \(cases.count) cases; refusing to pass")
    var failures: [String] = []
    var onAir = 0, offAir = 0, trimmed = 0
    for (position, c) in cases.enumerated() {
        let diff = mismatches(f.programming, c)
        if !diff.isEmpty { failures.append("case \(position) nowMs \(Int(c.nowMs)) ch \(c.channel): " + diff.joined(separator: "; ")) }
        if let want = c.expect { onAir += 1; if want.seekTo != want.into { trimmed += 1 } } else { offAir += 1 }
    }
    print("      \(cases.count) cases against kj-station-clock.js: \(onAir) on air, \(offAir) off air, \(trimmed) joined past a clean_start")
    try expect(failures.isEmpty, "\(failures.count) of \(cases.count) differ; first: " + failures.prefix(3).joined(separator: " | "))
    // The comparison must be able to say yes to both kinds of case, or it proves nothing.
    try expect(onAir >= 300, "only \(onAir) on-air cases")
    try expect(offAir >= 6, "only \(offAir) off-air cases")
    try expect(trimmed >= 1, "no case exercises clean_start")
    try expect(Set(cases.map(\.channel)) == Set(StationClock.channelNumbers(f.programming)), "every channel must be present")
    // Every one of those programmes came out of the decoded trim, so the trim carried what it needed.
    for c in cases { if let want = c.expect { _ = try require(f.programming.programmes[want.programmeId], want.programmeId) } }
}

/// The site's schedule since 2026-11-08: strips in seconds, evening strips that run past
/// midnight, and the 1st's late strips in prev_day. Before this port the app read 00:00 to each
/// channel's first strip of the day as off air while the site was still playing yesterday's.
func stationClockMatchesTheJSPastMidnight() throws {
    let url = fixtureURL.deletingLastPathComponent().appendingPathComponent("station-clock-fixture-2026-12.json")
    let f = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
    try expectEqual(f.source, "programming-2026-12.json")
    let p = f.programming
    try expect(p.prev_day != nil, "the fixture must carry prev_day")
    var failures: [String] = [], late = 0, firstDayLate = 0, onAir = 0
    for (position, c) in f.cases.enumerated() {
        var diff = mismatches(p, c)
        let date = Date(timeIntervalSince1970: c.nowMs / 1000)
        if let want = c.expect, let air = StationClock.onAir(p, channel: c.channel, at: date) {
            onAir += 1
            func check(_ name: String, _ swift: String?, _ js: String?) {
                if swift != js { diff.append("\(name): swift \(swift ?? "nil"), js \(js ?? "nil")") }
            }
            check("nextProgrammeId", air.nextProgrammeId, want.nextProgrammeId)
            check("nextProgrammeStart", air.nextProgrammeStart, want.nextProgrammeStart)
            check("nowName", air.nowName, want.nowName)
            check("nextName", air.nextName, want.nextName)
            check("nextAt", air.nextAt, want.nextAt)
            if want.date != StationClock.stationNow(date).iso {
                late += 1
                if want.date == p.prev_day?.date { firstDayLate += 1 }
            }
        }
        if !diff.isEmpty { failures.append("case \(position) nowMs \(Int(c.nowMs)) ch \(c.channel): " + diff.joined(separator: "; ")) }
    }
    print("      \(f.cases.count) cases, \(onAir) on air, \(late) on a strip from yesterday (\(firstDayLate) from prev_day)")
    try expect(failures.isEmpty, "\(failures.count) of \(f.cases.count) differ; first: " + failures.prefix(3).joined(separator: " | "))
    try expect(late >= 50, "only \(late) cases after midnight on yesterday's strip")
    try expect(firstDayLate >= 5, "only \(firstDayLate) cases read prev_day")
    // following() and secondsLeft() keep counting on yesterday's strip past midnight.
    for c in f.cases {
        let date = Date(timeIntervalSince1970: c.nowMs / 1000)
        guard let want = c.expect, want.date != StationClock.stationNow(date).iso,
              let air = StationClock.onAir(p, channel: c.channel, at: date) else { continue }
        let left = try require(StationClock.secondsLeft(in: air, at: date), "secondsLeft on a late strip, case \(Int(c.nowMs))")
        try expect(left > 0 && Double(left) <= air.slot.lengthSeconds + 1)
        // Over exactly then, and not a second before.
        try expect(StationClock.secondsLeft(in: air, at: date.addingTimeInterval(Double(left))) == nil)
        if left > 1 { try expect(StationClock.secondsLeft(in: air, at: date.addingTimeInterval(Double(left - 1))) != nil) }
        let next = try require(StationClock.following(air, in: p, at: date))
        try expectEqual(next.date, air.date, "following stays in the late strip")
    }
}

/// A check that cannot fail is decoration: bend each field of a real expectation and the
/// comparator must object; leave it alone and it must not.
func differentialComparatorCanFail() throws {
    let f = try fixture()
    let c = try require(f.cases.first { $0.expect != nil && $0.expect!.seekTo != $0.expect!.into } ?? f.cases.first { $0.expect != nil })
    let want = try require(c.expect)
    try expectEqual(mismatches(f.programming, c), [])
    func bent(_ edit: (Fixture.Case.Expect) -> Fixture.Case.Expect) -> Fixture.Case {
        Fixture.Case(nowMs: c.nowMs, channel: c.channel, expect: edit(want))
    }
    func with(channelId: String? = nil, date: String? = nil, programmeId: String? = nil, rosterIndex: Int? = nil, into: Double? = nil,
              seekTo: Double? = nil, startLabel: String? = nil, endLabel: String? = nil, nextStart: String?? = nil,
              slotStart: String? = nil, slotStartMinute: Int? = nil) -> Fixture.Case {
        bent { e in
            Fixture.Case.Expect(channelId: channelId ?? e.channelId, date: date ?? e.date, programmeId: programmeId ?? e.programmeId,
                                rosterIndex: rosterIndex ?? e.rosterIndex, into: into ?? e.into, seekTo: seekTo ?? e.seekTo,
                                startLabel: startLabel ?? e.startLabel, endLabel: endLabel ?? e.endLabel,
                                nextStart: nextStart ?? e.nextStart, slotStart: slotStart ?? e.slotStart,
                                slotStartMinute: slotStartMinute ?? e.slotStartMinute)
        }
    }
    let bends: [(String, Fixture.Case)] = [
        ("channelId", with(channelId: "x")), ("date", with(date: "1999-01-01")), ("programmeId", with(programmeId: "x")),
        ("rosterIndex", with(rosterIndex: want.rosterIndex + 1)), ("into", with(into: want.into + 0.01)),
        ("seekTo", with(seekTo: want.seekTo + 0.01)), ("startLabel", with(startLabel: "99:99")), ("endLabel", with(endLabel: "99:99")),
        ("nextStart", with(nextStart: .some(nil))), ("nextStart value", with(nextStart: .some("99:99"))),
        ("off air expected", Fixture.Case(nowMs: c.nowMs, channel: c.channel, expect: nil)),
        ("slotStart", with(slotStart: "99:99")), ("slotStartMinute", with(slotStartMinute: want.slotStartMinute + 1)),
        ("into NaN", with(into: .nan)), ("seekTo NaN", with(seekTo: .nan)),
    ]
    for (name, bad) in bends {
        // `nextStart: nil` is only a bend when the real answer has a next strip.
        if name == "nextStart", want.nextStart == nil { continue }
        try expect(!mismatches(f.programming, bad).isEmpty, "a bent \(name) was not noticed")
    }
    let off = try require(f.cases.first { $0.expect == nil })
    try expectEqual(mismatches(f.programming, off), [])
    let onAirNow = Fixture.Case(nowMs: off.nowMs, channel: off.channel, expect: want)
    try expect(!mismatches(f.programming, onAirNow).isEmpty, "an on-air expectation at an off-air instant was not noticed")
}

func stationClockEdgesAndTheEndOfTheGrid() throws {
    let f = try fixture()
    let p = f.programming
    // 10-10 is the first kept day; before 06:00 it is the late strip filed from the same day.
    for number in StationClock.channelNumbers(p) {
        let id = try require(StationClock.channelId(p, number: number))
        try expectEqual(StationClock.onAir(p, channel: number, at: pkt(2026, 10, 10, 6, 0, 0))?.startLabel, "06:00")
        try expectEqual(StationClock.onAir(p, channel: number, at: pkt(2026, 10, 10, 6, 0, 0))?.into, 0)
        try expect(StationClock.onAir(p, channel: number, at: pkt(2026, 10, 10, 5, 59, 59))?.endLabel == "06:00")
        try expectEqual(StationClock.returnTime(p, channelId: id, at: pkt(2026, 10, 10, 5, 59, 59)), "06:00")
        // The end of the trimmed grid, checked against the JS by hand when this was written:
        // the last kept day's last strip airs and has nothing after it.
        let last = try require(StationClock.onAir(p, channel: number, at: pkt(2026, 10, 13, 23, 59, 30)))
        try expectEqual(last.nextStart, nil)
        try expectEqual(last.nextShow, nil)
        try expectEqual(last.endLabel, "00:00")
        try expectEqual(StationClock.returnTime(p, channelId: id, at: pkt(2026, 10, 13, 23, 59, 30)), nil)
        try expectEqual(StationClock.onAir(p, channel: number, at: pkt(2026, 10, 14, 0, 0, 0)), nil)
    }
    let one = try require(StationClock.onAir(p, channel: 1, at: pkt(2026, 10, 13, 23, 59, 30)))
    try expectEqual([one.startLabel, String(one.rosterIndex)], ["23:00", "24"])
    try expectClose(one.into, 100.9, tolerance: 1e-6)
    let two = try require(StationClock.onAir(p, channel: 2, at: pkt(2026, 10, 13, 23, 59, 30)))
    try expectEqual([two.startLabel, String(two.rosterIndex)], ["22:10", "1"])
    try expectClose(two.into, 2920.8, tolerance: 1e-6)
    // And the rollover: the last strip of a day names the next day's first strip.
    try expectEqual(StationClock.onAir(p, channel: 1, at: pkt(2026, 10, 12, 23, 59, 59))?.nextStart, "00:00")
}

func followingAgreesWithTheRosterAtEveryFixtureInstant() throws {
    let f = try fixture()
    let p = f.programming
    var checked = 0, wrapped = 0, afterEnd = 0, nearEnd = 0
    for c in f.cases {
        guard c.expect != nil else { continue }
        let date = Date(timeIntervalSince1970: c.nowMs / 1000)
        let air = try require(StationClock.onAir(p, channel: c.channel, at: date))
        let count = air.slot.programmes.count
        let index = (air.rosterIndex + 1) % count
        // The roster's last entry, under two seconds from the strip's end: the clock a second past
        // the end answers instead (lastFileEndingOnTimeTunesTheNextStrip has the detail).
        let whole = date.timeIntervalSince1970.rounded(.down)
        let at = try require(StationClock.slotSecond(air.date, now: StationClock.stationNow(date)))
        let then = Date(timeIntervalSince1970: whole + air.slot.endSecond.rounded(.up) - at)
        if air.rosterIndex == count - 1, air.slot.endSecond - (at + date.timeIntervalSince1970 - whole) <= 2,
           StationClock.stationMonth(then) == StationClock.stationMonth(date) {
            let handed = StationClock.following(air, in: p, at: date)
            let clock = StationClock.onAir(p, channelId: air.channelId, at: then)
            try expectEqual(handed?.programmeId, clock?.programmeId, "case \(Int(c.nowMs))")
            try expectEqual(handed?.slot, clock?.slot)
            try expect(handed?.slot != air.slot || handed?.date != air.date, "case \(Int(c.nowMs)): same strip")
            nearEnd += 1
            continue
        }
        let next = try require(StationClock.following(air, in: p, at: date), "case \(Int(c.nowMs))")
        if index == 0 { wrapped += 1 }
        let id = p.programme_order[air.slot.programmes[index]]
        try expectEqual(next.rosterIndex, index)
        try expectEqual(next.programmeId, id)
        try expectEqual(next.into, 0)
        try expectEqual(next.seekTo, p.programmes[id]?.clean_start ?? 0)
        try expectEqual(next.slot, air.slot)
        try expectEqual([next.date, next.startLabel, next.endLabel, next.channelId], [air.date, air.startLabel, air.endLabel, air.channelId])
        try expectEqual(next.nextStart, air.nextStart)
        try expectEqual(next.show, air.show)
        checked += 1
        // One second past the slot's last second the clock answers, never the roster.
        if checked % 5 == 0 {
            let parts = air.date.split(separator: "-").compactMap { Int($0) }
            let midnight = pkt(parts[0], parts[1], parts[2])
            let past = midnight.addingTimeInterval(Double((air.slot.start_minute + air.slot.minutes) * 60 + 1))
            try expectEqual(StationClock.following(air, in: p, at: past), StationClock.onAir(p, channelId: air.channelId, at: past))
            // The same wall-clock minutes a day later are another slot of another day.
            let tomorrow = date.addingTimeInterval(86_400)
            try expectEqual(StationClock.following(air, in: p, at: tomorrow), StationClock.onAir(p, channelId: air.channelId, at: tomorrow))
            afterEnd += 1
        }
    }
    print("      following(): \(checked) instants walked the roster (\(wrapped) wrapped to the head), \(afterEnd) handed back to the clock, \(nearEnd) at a strip's end")
    try expect(checked >= 400, "only \(checked) checked")
    try expect(wrapped >= 1, "no roster wrapped")
}

// MARK: - The guide's time grid

/// Checks a timeline against the clock, aligned on the moment and never on position: the blocks
/// run end to end with no gap or overlap, and at every sampled whole second the block holding it
/// says what `onAir` says (the programme's title, or for a run of short programmes the show's
/// name, or off air). At a block's own boundary second the clock may still read the block before
/// (the clock reads whole seconds, a programme ends inside one), so each boundary is sampled one
/// second either side, and the boundary second itself is not. Anything under a minute (an off-air
/// seam, a lone item) is drawn inside the block before it, so the last minute of a block may hold
/// it. Inside a grouped run the clock's programme must be a short one: a long programme is never
/// hidden in a run.
@discardableResult
func timelineAgreesWithTheClock(_ months: [Programming], channel: Int, from: Date, to: Date, every step: TimeInterval) throws -> [GuideSlot] {
    let slots = StationClock.timeline(months, channel: channel, from: from, to: to)
    try expect(!slots.isEmpty, "channel \(channel): no blocks")
    try expect((slots.first?.start ?? .distantFuture) <= from, "channel \(channel): the first block starts after \(from)")
    for slot in slots { try expect(slot.start < slot.end, "channel \(channel): an empty block at \(slot.start)") }
    for (a, b) in zip(slots, slots.dropFirst()) {
        try expect(a.end == b.start, "channel \(channel): a gap or an overlap at \(a.end) / \(b.start)")
        try expect(!(a.isOffAir && b.isOffAir), "channel \(channel): two off-air blocks side by side at \(a.end)")
    }
    var moments: [Date] = []
    var t = from
    while t < (slots.last?.end ?? from) { moments.append(t); t = t.addingTimeInterval(step) }
    for slot in slots where slot.start > from {
        moments.append(slot.start.addingTimeInterval(-1).rounded())
        moments.append(slot.start.addingTimeInterval(1).rounded())
    }
    let boundaries = Set(slots.map { $0.start.timeIntervalSince1970.rounded(.down) })
    var checked = 0
    for moment in moments where moment >= from && moment < (slots.last?.end ?? from) {
        guard !boundaries.contains(moment.timeIntervalSince1970.rounded(.down)) else { continue }
        // The month that holds the moment: the first whose end is after it.
        let month = months.first { p in StationClock.monthEnd(p).map { moment < $0 } ?? false } ?? months[0]
        let block = try require(slots.first { $0.contains(moment) })
        let air = StationClock.onAir(month, channel: channel, at: moment)
        let joined = block.end.timeIntervalSince(moment) <= StationClock.shortGap
        if let air {
            let expected = block.grouped ? (air.show?.name ?? air.nowName ?? "") : (air.nowName ?? air.show?.name ?? "")
            try expect(block.title == expected || joined, "channel \(channel) at \(moment): the grid says \(block.title ?? "off air"), the clock \(expected)")
            // Off air never covers something on, joined seam or not (StationClock.group).
            try expect(!block.isOffAir, "channel \(channel) at \(moment): the grid says off air, the clock \(expected)")
            if block.grouped, !joined {
                try expect(StationClock.runSeconds(air.programme) < StationClock.shortProgramme,
                           "channel \(channel) at \(moment): a \(Int(StationClock.runSeconds(air.programme))) s programme inside the run \(block.title ?? "")")
            }
        } else {
            try expect(block.isOffAir || joined, "channel \(channel) at \(moment) is off air, the grid says \(block.title ?? "")")
        }
        checked += 1
    }
    // As many moments as the row's length holds at this step: a check that read nothing fails.
    let span = (slots.last?.end ?? from).timeIntervalSince(from)
    try expect(checked >= max(2, Int(span / step) - 1), "only \(checked) moments checked over \(Int(span)) s")
    return slots
}

extension Date {
    /// To the whole second, for sampling the clock as it reads.
    func rounded() -> Date { Date(timeIntervalSince1970: timeIntervalSince1970.rounded(.down)) }
}

func guideTimelineSynthetic() throws {
    let p = try syntheticSchedule()
    // 06:00-07:00 runs Zero (600 s), One (270 s), the untitled 300 s one, round again; the strip's
    // end cuts the last. 07:00-08:00 is Three (60 s) sixty times; dark until 23:00.
    let slots = try timelineAgreesWithTheClock([p], channel: 1, from: pkt(2026, 10, 10, 6, 0), to: pkt(2026, 10, 10, 23, 30), every: 23)
    try expectEqual(slots.first?.start, pkt(2026, 10, 10, 6, 0))
    try expectEqual(slots.first?.end, pkt(2026, 10, 10, 6, 10))
    try expectEqual(slots.first?.title, "Show A")   // no display title: the show's name, as Now prints it
    // One (4.5 min) and the untitled one (5 min) are short, side by side in one strip: one block.
    try expectEqual(slots[1], GuideSlot(start: pkt(2026, 10, 10, 6, 10), end: pkt(2026, 10, 10, 6, 19, 30), title: "Show A", grouped: true, items: 2))
    // Sixty one-minute programmes of Show B: one block for the strip.
    let seven = try require(slots.firstIndex { $0.start == pkt(2026, 10, 10, 7, 0) })
    try expectEqual(slots[seven], GuideSlot(start: pkt(2026, 10, 10, 7, 0), end: pkt(2026, 10, 10, 8, 0), title: "Show B", grouped: true, items: 60))
    try expectEqual(slots[seven - 1].end, pkt(2026, 10, 10, 7, 0))
    // One dark stretch from 08:00 to 23:00, not one per reading.
    let dark = slots.filter(\.isOffAir)
    try expectEqual(dark.count, 1)
    try expectEqual(dark.first?.start, pkt(2026, 10, 10, 8, 0))
    try expectEqual(dark.first?.end, pkt(2026, 10, 10, 23, 0))
    try expectEqual(dark.first?.returnAt, nil)   // it ends inside what was asked for
    try expectEqual(dark.first?.openEnd, false)
    // A dark stretch that runs past what was asked for says when the channel is back, and its end
    // (the edge of what was read) is not a time anything happens.
    let open = StationClock.timeline([p], channel: 1, from: pkt(2026, 10, 10, 8, 30), to: pkt(2026, 10, 10, 9, 0))
    try expectEqual(open.count, 1)
    try expectEqual(open.first?.returnAt, pkt(2026, 10, 10, 23, 0))
    try expectEqual(open.first?.back(now: pkt(2026, 10, 10, 8, 30)), "23:00 PKT")
    try expectEqual(open.first?.openEnd, true)
    // Read to 07:30, the run of one-minute programmes is finished to its strip's end, 08:00: its end
    // is the run's own, not the edge of what was read.
    try expectEqual(StationClock.timeline([p], channel: 1, from: pkt(2026, 10, 10, 6, 50), to: pkt(2026, 10, 10, 7, 30)).last,
                    GuideSlot(start: pkt(2026, 10, 10, 7, 0), end: pkt(2026, 10, 10, 8, 0), title: "Show B", grouped: true, items: 60))
    // Opened inside the run of one-minute programmes, the run still starts at 07:00.
    try expectEqual(StationClock.timeline([p], channel: 1, from: pkt(2026, 10, 10, 7, 40), to: pkt(2026, 10, 10, 8, 30)).first,
                    GuideSlot(start: pkt(2026, 10, 10, 7, 0), end: pkt(2026, 10, 10, 8, 0), title: "Show B", grouped: true, items: 60))
    // Asked from inside a programme, the first block starts when the programme did.
    let mid = StationClock.timeline([p], channel: 1, from: pkt(2026, 10, 10, 6, 5), to: pkt(2026, 10, 10, 6, 20))
    try expectEqual(mid.first?.start, pkt(2026, 10, 10, 6, 0))
    // A channel with nothing that day is one dark stretch to the end asked for.
    let none = StationClock.timeline([p], channel: 2, from: pkt(2026, 10, 10, 9, 0), to: pkt(2026, 10, 10, 12, 0))
    try expectEqual(none.map(\.isOffAir), [true])
    try expectEqual(none.first?.start, pkt(2026, 10, 10, 9, 0)); try expectEqual(none.first?.end, pkt(2026, 10, 10, 12, 0))
    // A channel the file does not name is off air to the month's end, then nothing.
    try expectEqual(StationClock.timeline([p], channel: 9, from: pkt(2026, 10, 10, 9, 0), to: pkt(2026, 10, 10, 12, 0)).map(\.isOffAir), [true])
}

/// A strip that ends inside a second, with the next strip at the next whole second: the clock reads
/// off air for that one second. The grid draws it inside the programme before, so Right does not
/// stop on a block no one can see.
func guideTimelineSeamBetweenStrips() throws {
    let p = try decode(Programming.self, """
    {"_meta":{"channels":[{"id":"c","number":1,"name":"Channel 1 · Test"}]},
     "shows":{"s1":{"slug":"s1","name":"Show One"},"s2":{"slug":"s2","name":"Show Two"}},
     "programme_order":["A","B"],
     "programmes":{"A":{"id":"A","title":"a","display_title":"Title A","seconds":1798.5},
                   "B":{"id":"B","title":"b","display_title":"Title B","seconds":1800}},
     "days":[{"date":"2026-11-08","channels":{"c":[
       {"start":"12:00","start_minute":720,"minutes":30,"start_second":43200,"seconds":1798.5,"show":"s1","programmes":[0]},
       {"start":"12:30","start_minute":750,"minutes":30,"start_second":45000,"seconds":1800,"show":"s2","programmes":[1]}]}}]}
    """)
    try expect(StationClock.onAir(p, channel: 1, at: pkt(2026, 11, 8, 12, 29, 59)) == nil, "the clock reads the seam as off air")
    let slots = try timelineAgreesWithTheClock([p], channel: 1, from: pkt(2026, 11, 8, 12, 0), to: pkt(2026, 11, 8, 13, 0), every: 7)
    try expectEqual(slots.map(\.title), ["Title A", "Title B"])
    try expectEqual(slots.first?.end, pkt(2026, 11, 8, 12, 30))
}

/// A lone item under a minute between long programmes is drawn inside the block before it, and
/// two strips of short items of one show side by side stay two blocks, each with its strip's times.
func guideTimelineJoinsWhatCannotBeSeen() throws {
    let p = try decode(Programming.self, """
    {"_meta":{"channels":[{"id":"c","number":1,"name":"Channel 1 · Test"}]},
     "shows":{"s1":{"slug":"s1","name":"Show One"}},
     "programme_order":["L","S","M","N"],
     "programmes":{"L":{"id":"L","title":"l","display_title":"Long","seconds":1800},
                   "S":{"id":"S","title":"s","display_title":"Sting","seconds":30},
                   "M":{"id":"M","title":"m","display_title":"Long Two","seconds":1770},
                   "N":{"id":"N","title":"n","display_title":"Clip","seconds":300}},
     "days":[{"date":"2026-11-08","channels":{"c":[
       {"start":"12:00","start_minute":720,"minutes":60,"show":"s1","programmes":[0,1,2]},
       {"start":"13:00","start_minute":780,"minutes":30,"show":"s1","programmes":[3]},
       {"start":"13:30","start_minute":810,"minutes":30,"show":"s1","programmes":[3]}]}}]}
    """)
    let slots = try timelineAgreesWithTheClock([p], channel: 1, from: pkt(2026, 11, 8, 12, 0), to: pkt(2026, 11, 8, 14, 0), every: 11)
    try expectEqual(slots.map(\.title), ["Long", "Long Two", "Show One", "Show One"])
    try expectEqual(slots[0].end, pkt(2026, 11, 8, 12, 30, 30))   // the 30 s sting is inside "Long"
    try expectEqual(slots[2], GuideSlot(start: pkt(2026, 11, 8, 13, 0), end: pkt(2026, 11, 8, 13, 30), title: "Show One", grouped: true, items: 6))
    try expectEqual(slots[3], GuideSlot(start: pkt(2026, 11, 8, 13, 30), end: pkt(2026, 11, 8, 14, 0), title: "Show One", grouped: true, items: 6))
    // Read to 13:15, the run is finished to its strip's end, 13:30, and not on into the next strip.
    let short = StationClock.timeline([p], channel: 1, from: pkt(2026, 11, 8, 12, 50), to: pkt(2026, 11, 8, 13, 15))
    try expectEqual(short.last, GuideSlot(start: pkt(2026, 11, 8, 13, 0), end: pkt(2026, 11, 8, 13, 30), title: "Show One", grouped: true, items: 6))
}

/// Off air must never cover something on: a programme under a minute right after an off-air
/// stretch keeps its own block (an off-air seam after a programme still joins the programme).
func guideTimelineKeepsWhatFollowsOffAir() throws {
    let p = try decode(Programming.self, """
    {"_meta":{"channels":[{"id":"c","number":1,"name":"Channel 1 · Test"}]},
     "shows":{"s1":{"slug":"s1","name":"Show One"}},
     "programme_order":["S","L"],
     "programmes":{"S":{"id":"S","title":"s","display_title":"Sting","seconds":40},
                   "L":{"id":"L","title":"l","display_title":"Long","seconds":3560}},
     "days":[{"date":"2026-11-08","channels":{"c":[
       {"start":"12:00","start_minute":720,"minutes":60,"show":"s1","programmes":[0,1]}]}}]}
    """)
    let slots = try timelineAgreesWithTheClock([p], channel: 1, from: pkt(2026, 11, 8, 11, 0), to: pkt(2026, 11, 8, 13, 0), every: 7)
    try expectEqual(slots.map(\.title), [nil, "Sting", "Long"])
    try expectEqual(slots[0].end, pkt(2026, 11, 8, 12, 0))
}

/// The last month held ends with the channel off air: that stretch ends at the month's end, which
/// is the edge of what is held, not a time the channel comes back. It is an open end, and with no
/// later month held it has no return.
func guideTimelineOffAirAtTheEndOfTheMonthsHeld() throws {
    let p = try decode(Programming.self, """
    {"_meta":{"channels":[{"id":"c","number":1,"name":"Channel 1 · Test"}]},
     "shows":{"s1":{"slug":"s1","name":"Show One"}},
     "programme_order":["L"],
     "programmes":{"L":{"id":"L","title":"l","display_title":"Long","seconds":3600}},
     "days":[{"date":"2026-11-30","channels":{"c":[
       {"start":"22:00","start_minute":1320,"minutes":60,"show":"s1","programmes":[0]}]}}]}
    """)
    let slots = StationClock.timeline([p], channel: 1, from: pkt(2026, 11, 30, 22, 30), to: pkt(2026, 12, 1, 2, 0))
    try expectEqual(slots.map(\.title), ["Long", nil])
    try expectEqual(slots.last?.end, pkt(2026, 12, 1, 0, 0))
    try expectEqual(slots.last?.openEnd, true)
    try expectEqual(slots.last?.returnAt, nil)
}

/// A channel dark across midnight on the month's last day says when it is back, read before
/// midnight or after: the return is asked of the new month from its own first day.
func guideTimelineDarkAcrossTheMonthsEnd() throws {
    let nov = try decode(Programming.self, """
    {"_meta":{"channels":[{"id":"c","number":1,"name":"Channel 1 · Test"}]},
     "shows":{"s1":{"slug":"s1","name":"Show One"}},
     "programme_order":["L"],
     "programmes":{"L":{"id":"L","title":"l","display_title":"Long","seconds":3600}},
     "days":[{"date":"2026-11-30","channels":{"c":[
       {"start":"20:00","start_minute":1200,"minutes":60,"show":"s1","programmes":[0]}]}}]}
    """)
    let dec = try decode(Programming.self, """
    {"_meta":{"channels":[{"id":"c","number":1,"name":"Channel 1 · Test"}]},
     "shows":{"s1":{"slug":"s1","name":"Show One"}},
     "programme_order":["L"],
     "programmes":{"L":{"id":"L","title":"l","display_title":"Long","seconds":3600}},
     "days":[{"date":"2026-12-01","channels":{"c":[]}},{"date":"2026-12-02","channels":{"c":[
       {"start":"10:00","start_minute":600,"minutes":60,"show":"s1","programmes":[0]}]}}]}
    """)
    for from in [pkt(2026, 11, 30, 20, 30), pkt(2026, 11, 30, 23, 30), pkt(2026, 12, 1, 0, 0)] {
        let tail = StationClock.timeline([nov, dec], channel: 1, from: from, to: pkt(2026, 12, 1, 6, 0)).last
        try expect(tail?.isOffAir == true && tail?.openEnd == true, "read from \(from): the row ends off air, open")
        guard let back = tail?.returnAt else { throw Failure(description: "read from \(from): no return time") }
        try expectEqual(back, pkt(2026, 12, 2, 10, 0))
        // Read the evening before, it is a day and more away: the day is printed with the hour.
        try expectEqual(tail?.back(now: from), "10:00 PKT on Wednesday 2 December")
    }
    // A return the next day, less than 24 hours away, still carries its day (Fable, round 6: back
    // at 23:30 on 1 December, read at 22:00 on 30 November, printed "back at 23:30 PKT").
    let soon = try decode(Programming.self, """
    {"_meta":{"channels":[{"id":"c","number":1,"name":"Channel 1 · Test"}]},
     "shows":{"s1":{"slug":"s1","name":"Show One"}},
     "programme_order":["L"],
     "programmes":{"L":{"id":"L","title":"l","display_title":"Long","seconds":3600}},
     "days":[{"date":"2026-12-01","channels":{"c":[
       {"start":"23:30","start_minute":1410,"minutes":60,"show":"s1","programmes":[0]}]}}]}
    """)
    // Read at 23:45, the return is 23h45 away: under 24 hours, so a formatter that adds the day only
    // from 24 hours on would print the bare hour here.
    let tail = StationClock.timeline([nov, soon], channel: 1, from: pkt(2026, 11, 30, 23, 45), to: pkt(2026, 12, 1, 1, 0)).last
    try expectEqual(tail?.returnAt, pkt(2026, 12, 1, 23, 30))
    try expectEqual(tail?.back(now: pkt(2026, 11, 30, 23, 45)), "23:30 PKT on Tuesday 1 December")
    try expectEqual(tail?.back(now: pkt(2026, 12, 1, 9, 0)), "23:30 PKT")
    // Mid-month, one month held: dark from 22:00, back at 13:00 the next day, read at 09:30.
    let mid = try decode(Programming.self, """
    {"_meta":{"channels":[{"id":"c","number":1,"name":"Channel 1 · Test"}]},
     "shows":{"s1":{"slug":"s1","name":"Show One"}},
     "programme_order":["L"],
     "programmes":{"L":{"id":"L","title":"l","display_title":"Long","seconds":3600}},
     "days":[{"date":"2026-11-17","channels":{"c":[
       {"start":"21:00","start_minute":1260,"minutes":60,"show":"s1","programmes":[0]}]}},
             {"date":"2026-11-18","channels":{"c":[
       {"start":"13:00","start_minute":780,"minutes":60,"show":"s1","programmes":[0]}]}}]}
    """)
    let read = pkt(2026, 11, 17, 9, 30)
    let open = StationClock.timeline([mid], channel: 1, from: read, to: read.addingTimeInterval(GuideGrid.horizon + GuideGrid.span)).last
    try expectEqual(open?.openEnd, true)
    try expectEqual(open?.back(now: read), "13:00 PKT on Wednesday 18 November")
}

/// The guide's kind line reads the programme from the month that holds the cell (PR 133 review: "Kind
/// line misses next-month programmes"): past midnight on the 1st the month held alone says nothing.
func guideOnAirReadsTheMonthThatHoldsTheMoment() throws {
    func month(_ day: String, kind: String) throws -> Programming {
        try decode(Programming.self, """
        {"_meta":{"channels":[{"id":"c","number":1,"name":"Channel 1 · Test"}]},
         "shows":{"s1":{"slug":"s1","name":"Show One"}},
         "programme_order":["L"],
         "programmes":{"L":{"id":"L","title":"l","display_title":"Long","seconds":7200,"kind_line":"\(kind)"}},
         "days":[{"date":"\(day)","channels":{"c":[
           {"start":"00:00","start_minute":0,"minutes":120,"show":"s1","programmes":[0]}]}}]}
        """)
    }
    let nov = try month("2026-11-30", kind: "Film \u{00B7} November")
    let dec = try month("2026-12-01", kind: "Film \u{00B7} December")
    let past = pkt(2026, 12, 1, 0, 30), before = pkt(2026, 11, 30, 0, 30)
    try expectEqual(StationClock.onAir([nov, dec], channel: 1, at: past)?.programme?.kind_line, "Film \u{00B7} December")
    try expectEqual(StationClock.onAir([nov, dec], channel: 1, at: before)?.programme?.kind_line, "Film \u{00B7} November")
    // The month held alone, as the kind line read it before: nothing past its end.
    try expectEqual(StationClock.onAir(nov, channel: 1, at: past), nil)
    try expectEqual(StationClock.onAir([nov], channel: 1, at: past), nil, "November's film ended at 02:00 on the 30th: nothing of it is on")
    try expect(StationClock.onAir([nov, dec], channel: 9, at: past) == nil, "a channel the schedule lacks")
    try expect(StationClock.onAir([], channel: 1, at: past) == nil, "no month held")
}

/// A programme that starts on the month's last evening and runs past midnight keeps its kind line
/// when the next month is not held (PR 158 review, round 1): the grid draws the cell from November,
/// so the line reads November too. With December held, the same moment reads December.
func guideOnAirKeepsAProgrammeCarriedPastTheLastMonthHeld() throws {
    func month(_ day: String, start: Int, kind: String) throws -> Programming {
        try decode(Programming.self, """
        {"_meta":{"channels":[{"id":"c","number":1,"name":"Channel 1 · Test"}]},
         "shows":{"s1":{"slug":"s1","name":"Show One"}},
         "programme_order":["L"],
         "programmes":{"L":{"id":"L","title":"l","display_title":"Long","seconds":7200,"kind_line":"\(kind)"}},
         "days":[{"date":"\(day)","channels":{"c":[
           {"start":"\(start / 60):00","start_minute":\(start),"minutes":120,"show":"s1","programmes":[0]}]}}]}
        """)
    }
    // 23:00 on 30 November to 01:00 on 1 December; the guide is read at 00:30.
    let nov = try month("2026-11-30", start: 1380, kind: "Film \u{00B7} carried")
    let dec = try month("2026-12-01", start: 0, kind: "Film \u{00B7} December")
    let at = pkt(2026, 12, 1, 0, 30)
    try expectEqual(StationClock.onAir([nov], channel: 1, at: at)?.programme?.kind_line, "Film \u{00B7} carried")
    try expectEqual(StationClock.onAir([nov], channel: 1, at: at)?.into, 5400)
    try expectEqual(StationClock.onAir([nov, dec], channel: 1, at: at)?.programme?.kind_line, "Film \u{00B7} December")
    // The carried film is over at 01:00: nothing to read after it.
    try expectEqual(StationClock.onAir([nov], channel: 1, at: pkt(2026, 12, 1, 1, 30)), nil)
    // The Now name keeps its own rule: nil past the months held.
    try expectEqual(StationClock.nowName([nov], channel: 1, at: at), nil)
}

/// The programme on air by its Now name, from the month that holds the moment: after midnight on
/// the 1st that is the second file.
func guideNowNameAcrossTheMonth() throws {
    let nov = try realProgramming("2026-11")
    let dec = try realProgramming("2026-12")
    let at = pkt(2026, 12, 1, 3, 30)
    for channel in nov._meta.channels.map(\.number) {
        try expectEqual(StationClock.nowName([nov, dec], channel: channel, at: at), StationClock.onAir(dec, channel: channel, at: at)?.nowName)
        try expectEqual(StationClock.nowName([nov], channel: channel, at: at), nil)
    }
    let mid = pkt(2026, 11, 14, 21, 10)
    for channel in nov._meta.channels.map(\.number) {
        try expectEqual(StationClock.nowName([nov, dec], channel: channel, at: mid), StationClock.onAir(nov, channel: channel, at: mid)?.nowName)
    }
}

/// The month the guide fetches: none while it reads inside the month held, the next one past its
/// end, none once that one is held too, and the month the clock has turned into while the month
/// before is still held.
func guideMonthToFetch() throws {
    let nov = try decode(Programming.self, #"{"_meta":{"channels":[]},"shows":{},"programme_order":[],"programmes":{},"days":[{"date":"2026-11-01","channels":{}},{"date":"2026-11-30","channels":{}}]}"#)
    let dec = try decode(Programming.self, #"{"_meta":{"channels":[]},"shows":{},"programme_order":[],"programmes":{},"days":[{"date":"2026-12-01","channels":{}}]}"#)
    try expectEqual(StationClock.monthToFetch(held: nov, next: nil, until: pkt(2026, 11, 30, 23, 59)), nil)
    try expectEqual(StationClock.monthToFetch(held: nov, next: nil, until: pkt(2026, 12, 1, 0, 0)), "2026-12")
    try expectEqual(StationClock.monthToFetch(held: nov, next: dec, until: pkt(2026, 12, 1, 9, 0)), nil)
    try expectEqual(StationClock.monthToFetch(held: nov, next: nov, until: pkt(2026, 12, 1, 9, 0)), "2026-12")
    try expectEqual(StationClock.monthToFetch(held: nil, next: nil, until: pkt(2026, 12, 1, 9, 0)), nil)
    try expectEqual(StationClock.monthToFetch(held: dec, next: nil, until: pkt(2027, 1, 1, 0, 0)), "2027-01")
}

/// The guide opened an hour apart reads the same blocks where the two openings overlap: a run read
/// from its middle keeps its start and its name (Fable, round 2: 10:57 for a run begun at 10:07,
/// and a name that changed at the half hour). Every channel, every day of November.
func guideTimelineReadsTheSameWhenOpened() throws {
    let nov = try realProgramming("2026-11")
    var compared = 0
    for day in 1...29 {
        for channel in nov._meta.channels.map(\.number) {
            let early = pkt(2026, 11, day, 11, 10), late = pkt(2026, 11, day, 12, 10)
            let a = StationClock.timeline([nov], channel: channel, from: early, to: early.addingTimeInterval(6 * 3600))
            let b = StationClock.timeline([nov], channel: channel, from: late, to: late.addingTimeInterval(4 * 3600))
            // Blocks that end inside both openings: one at an opening's far edge depends on where
            // it was read to (whether a sub-minute item after it joins it).
            for block in b where !block.openEnd && block.end <= late.addingTimeInterval(4 * 3600) {
                // The same block to the second (one opening may read a start from whole seconds, the
                // other snap it to the fractional end before it).
                let same = a.contains { abs($0.start.timeIntervalSince(block.start)) < 1 && abs($0.end.timeIntervalSince(block.end)) < 1
                    && $0.title == block.title && $0.grouped == block.grouped }
                try expect(same, "channel \(channel), \(day) November: opened at 12:10 the guide reads \(block), opened at 11:10 it does not")
                compared += 1
            }
        }
    }
    try expect(compared > 3000, "only \(compared) blocks compared")
}

/// Every day of a real month, every channel, from 06:10, 18:10 and 23:10, for as long as a guide
/// reads (the horizon and a window): the grid agrees with the clock, no row stops short, and
/// none hits the walk's cap.
func guideTimelineRealMonth() throws {
    let nov = try realProgramming("2026-11")
    let end = try require(StationClock.monthEnd(nov))
    let reach = GuideGrid.horizon + GuideGrid.span
    var rows = 0
    for day in 1...30 {
        for hour in [6, 18, 23] {
            let from = pkt(2026, 11, day, hour, 10)
            for channel in nov._meta.channels.map(\.number) {
                let to = from.addingTimeInterval(reach)
                let slots = try timelineAgreesWithTheClock([nov], channel: channel, from: from, to: to, every: 613)
                // A row reaches what was asked, or the month's end; nothing past the month is read as off air.
                try expect((slots.last?.end ?? from) >= min(to, end), "channel \(channel) from \(from): the row stops at \(slots.last?.end ?? from)")
                try expect(!slots.contains { $0.isOffAir && $0.end > end }, "channel \(channel) from \(from): off air after the month's end")
                rows += 1
            }
        }
    }
    try expect(rows > 2000, "only \(rows) rows")
}

/// The last evening of November with December's file held: the rows run on past midnight, and what
/// they say after it is December's clock.
func guideTimelineAcrossTheMonth() throws {
    let nov = try realProgramming("2026-11")
    let dec = try realProgramming("2026-12")
    let end = try require(StationClock.monthEnd(nov))
    let from = pkt(2026, 11, 30, 23, 10)
    let to = from.addingTimeInterval(GuideGrid.horizon + GuideGrid.span)
    var past = 0
    for channel in nov._meta.channels.map(\.number) {
        let slots = try timelineAgreesWithTheClock([nov, dec], channel: channel, from: from, to: to, every: 211)
        try expect((slots.last?.end ?? from) >= to, "channel \(channel): the row stops at \(slots.last?.end ?? from)")
        past += slots.filter { $0.start >= end && !$0.isOffAir }.count
        // December alone, as the store holds it once the month has turned: from midnight and from
        // half past, the rows agree with December's clock (a run carried over from 30 November
        // starts where December's file does); read from 23:30 on the 30th, nothing December's
        // clock has on is drawn off air.
        for start in [end, end.addingTimeInterval(1800)] {
            try timelineAgreesWithTheClock([dec], channel: channel, from: start, to: start.addingTimeInterval(GuideGrid.horizon + GuideGrid.span), every: 173)
        }
        let early = StationClock.timeline([dec], channel: channel, from: end.addingTimeInterval(-1800), to: end.addingTimeInterval(6 * 3600))
        var probe = end
        while probe < end.addingTimeInterval(6 * 3600) {
            if StationClock.onAir(dec, channel: channel, at: probe) != nil {
                // A block must be there: a row with none at an on-air moment is a failure, not a pass.
                let block = try require(early.first { $0.contains(probe) }, "channel \(channel) at \(probe): no block while December's clock has a programme")
                try expect(!block.isOffAir, "channel \(channel) at \(probe): December alone, read from 23:30, says off air while on")
            }
            probe = probe.addingTimeInterval(97)
        }
        // November alone: the row ends at the month's end, with nothing read past it.
        let alone = StationClock.timeline([nov], channel: channel, from: from, to: to)
        try expect(!alone.contains { $0.start >= end }, "channel \(channel): a block after the month's end with no December held")
    }
    try expect(past > 50, "only \(past) December programmes on the rows")
}

/// CodeRabbit, PR 147/98: a November programme running past midnight hid a December programme
/// at 00:00 that the clock (which reads December from midnight) has on.
func guideTimelineHandsOverAtMidnight() throws {
    func month(_ day: String, _ slot: String) -> String {
        #"{"_meta":{"channels":[{"id":"c","number":1,"name":"C"}]},"shows":{"s":{"slug":"s","name":"S"}},"programme_order":["a","b"],"programmes":{"a":{"id":"a","title":"A","seconds":4800},"b":{"id":"b","title":"B","seconds":600}},"days":[{"date":"\#(day)","channels":{"c":[\#(slot)]}}]}"#
    }
    let nov = try decode(Programming.self, month("2026-11-30", #"{"start":"23:00","start_minute":1380,"minutes":80,"show":"s","programmes":[0]}"#))
    let dec = try decode(Programming.self, month("2026-12-01", #"{"start":"00:00","start_minute":0,"minutes":10,"show":"s","programmes":[1]}"#))
    try expect(StationClock.onAir(dec, channel: 1, at: pkt(2026, 12, 1, 0, 5)) != nil, "the fixture has B on at 00:05")
    let both = try timelineAgreesWithTheClock([nov, dec], channel: 1, from: pkt(2026, 11, 30, 23, 30), to: pkt(2026, 12, 1, 1, 0), every: 60)
    // December's programme is in the timeline itself, not only on the clock.
    let atFive = pkt(2026, 12, 1, 0, 5)
    try expectEqual(both.first { $0.start <= atFive && atFive < $0.end }?.title, "S", "00:05 is December's short programme (drawn as its show, S), not November's A")
    // November alone still draws its programme to its own end.
    let alone = StationClock.timeline([nov], channel: 1, from: pkt(2026, 11, 30, 23, 30), to: pkt(2026, 12, 1, 1, 0))
    try expect(alone.contains { !$0.isOffAir && $0.end > pkt(2026, 12, 1, 0, 0) }, "November alone cut its carryover at midnight")
}

func guideGridMoves() throws {
    let s: [GuideSlot] = [
        GuideSlot(start: pkt(2026, 11, 17, 11, 0), end: pkt(2026, 11, 17, 12, 20), title: "A"),
        GuideSlot(start: pkt(2026, 11, 17, 12, 20), end: pkt(2026, 11, 17, 13, 0), title: "B"),
        GuideSlot(start: pkt(2026, 11, 17, 13, 0), end: pkt(2026, 11, 17, 18, 0), title: nil),
        GuideSlot(start: pkt(2026, 11, 17, 18, 0), end: pkt(2026, 11, 18, 2, 0), title: "C"),
    ]
    let now = pkt(2026, 11, 17, 12, 10)
    var g = GuideGrid(row: 3, now: now)
    try expectEqual(g.windowStart, pkt(2026, 11, 17, 12, 0))
    try expectEqual(g.lit(in: s), 0)                      // A is on now
    try expectEqual(g.marks.count, 3)
    g.later(on: s); try expectEqual(g.lit(in: s), 1); try expectEqual(g.cursor, pkt(2026, 11, 17, 12, 20))
    try expectEqual(g.windowStart, pkt(2026, 11, 17, 12, 0))
    g.later(on: s); try expectEqual(g.lit(in: s), 2)      // the dark stretch is a block too
    g.later(on: s); try expectEqual(g.lit(in: s), 3)
    // 18:00 is past the window's last half hour: the window follows in half hours.
    try expectEqual(g.windowStart, pkt(2026, 11, 17, 17, 30))
    try expect(g.cursor < g.windowEnd.addingTimeInterval(-GuideGrid.step), "the lit start is not in view")
    g.later(on: s); try expectEqual(g.lit(in: s), 3)      // nothing after C: Right stays
    g.earlier(on: s); try expectEqual(g.lit(in: s), 2); try expectEqual(g.cursor, pkt(2026, 11, 17, 13, 0))
    try expectEqual(g.windowStart, pkt(2026, 11, 17, 13, 0))
    g.earlier(on: s); g.earlier(on: s); try expectEqual(g.lit(in: s), 0)
    // Never before now: A began at 11:00, the cursor and the window stay at now's half hour.
    try expectEqual(g.cursor, now); try expectEqual(g.windowStart, pkt(2026, 11, 17, 12, 0))
    // Left from the programme on now is the channel's own cell; Up and Down keep it, Right leaves
    // it for the programme on now, and Left on it stays.
    try expect(!g.onChannel, "two Lefts reach the programme on now, not the channel cell")
    g.earlier(on: s); try expectEqual(g.cursor, now); try expect(g.onChannel, "Left from the programme on now")
    g.earlier(on: s); try expect(g.onChannel, "Left on the channel cell stays")
    g.move(rows: 1, count: 4); g.move(rows: -1, count: 4); try expect(g.onChannel, "Up and Down keep the channel cell")
    g.later(on: s); try expect(!g.onChannel, "Right leaves the channel cell"); try expectEqual(g.lit(in: s), 0)
    // The clock moves on with the guide open: the lit moment and the window follow now.
    g.refresh(now: pkt(2026, 11, 17, 12, 40))
    try expectEqual(g.cursor, pkt(2026, 11, 17, 12, 40)); try expectEqual(g.lit(in: s), 1)
    try expectEqual(g.windowStart, pkt(2026, 11, 17, 12, 30))
    // A later lit moment stays where it is.
    g.later(on: s); try expectEqual(g.cursor, pkt(2026, 11, 17, 13, 0))
    // A row whose first programme is later than now: Left lights nothing new, so it is the
    // channel cell at once, with the moment back at now.
    var back = GuideGrid(row: 0, now: now)
    back.cursor = pkt(2026, 11, 17, 18, 30)
    back.earlier(on: [s[3]]); try expectEqual(back.cursor, now); try expect(back.onChannel, "no programme before: the channel cell")
    g.refresh(now: pkt(2026, 11, 17, 12, 45)); try expectEqual(g.cursor, pkt(2026, 11, 17, 13, 0))
    // Up and Down keep the moment and go round the list.
    g.move(rows: 1, count: 4); try expectEqual(g.row, 0)
    g.move(rows: -1, count: 4); try expectEqual(g.row, 3)
    g.move(rows: 1, count: 0); try expectEqual(g.row, 3)
    // Right stops at the horizon: a programme twelve hours or more away is not lit.
    let far = [GuideSlot(start: now.addingTimeInterval(-60), end: now.addingTimeInterval(13 * 3600), title: nil),
               GuideSlot(start: now.addingTimeInterval(13 * 3600), end: now.addingTimeInterval(14 * 3600), title: "Late")]
    var h = GuideGrid(row: 0, now: now)
    h.later(on: far); try expectEqual(h.lit(in: far), 0)
    // A row with nothing lights nothing, and Right and Left do not move.
    var e = GuideGrid(row: 0, now: now)
    try expectEqual(e.lit(in: []), nil)
    e.later(on: []); e.earlier(on: []); try expectEqual(e.cursor, now)
}

/// A swipe on the touch surface and a press of an arrow reach the screen as the same move command;
/// the finger's travel tells them apart (RemoteGesture). Both directions, and the near misses.
/// The players' remote map (owner, 2026-11-28): the whole table, so a change to one cell is seen.
func remoteMapIsTheOwnersTable() throws {
    typealias M = RemoteMap
    try expectEqual(M.action(.down, in: .picture), .openGuide, "down opens the guide")
    for input in [M.Input.up, .left, .right, .click, .doubleClick] {
        try expect(M.action(input, in: .picture) != .openGuide, "only down opens the guide, not \(input)")
    }
    try expectEqual(M.action(.up, in: .picture), .lightControls)
    try expectEqual(M.action(.left, in: .picture), .previousChannel)
    try expectEqual(M.action(.right, in: .picture), .nextChannel)
    try expectEqual(M.action(.click, in: .picture), .nextChannel, "a click is the next channel")
    try expectEqual(M.action(.doubleClick, in: .picture), .randomChannel, "a double click is a random channel")
    try expectEqual(M.action(.left, in: .controls), .walk(-1))
    try expectEqual(M.action(.right, in: .controls), .walk(1))
    try expectEqual(M.action(.down, in: .controls), .letGo)
    try expectEqual(M.action(.up, in: .controls), M.Action.none)
    try expectEqual(M.action(.click, in: .controls), .work, "a lit control is worked at once")
    try expectEqual(M.action(.doubleClick, in: .controls), .work)
    // With a control lit, no input changes channel or opens the guide.
    for input in [M.Input.up, .down, .left, .right, .click, .doubleClick] {
        let action = M.action(input, in: .controls)
        try expect(![.openGuide, .nextChannel, .previousChannel, .randomChannel].contains(action), "\(input) with a control lit")
    }
}

func remoteRandomChannelIsNeverTheOnePlaying() throws {
    let dial = [1, 2, 3, 4, 5]
    for step in 0..<100 {
        let pick = RemoteMap.random(from: dial, not: 3, roll: Double(step) / 100)
        try expect(pick != nil && pick != 3, "roll \(step) gave \(String(describing: pick))")
    }
    try expectEqual(RemoteMap.random(from: dial, not: 3, roll: 0), 1)
    try expectEqual(RemoteMap.random(from: dial, not: 3, roll: 0.999), 5)
    try expectEqual(RemoteMap.random(from: dial, not: 3, roll: 1), 5, "a roll of exactly 1 stays in the list")
    try expect(RemoteMap.random(from: [7], not: 7, roll: 0.5) == nil, "one channel: nowhere to go")
    try expect(RemoteMap.random(from: [Int](), not: 7, roll: 0.5) == nil)
}

func clickTallyTellsADoubleFromTwoSingles() throws {
    var tally = ClickTally()
    // One click, then the wait runs out: a single click, once.
    try expectEqual(tally.click(at: 10), .wait)
    try expect(tally.settle(10), "the lone click stands")
    try expect(!tally.settle(10), "and is spent")
    // Two inside the window: a double, and the first click's wait finds nothing.
    try expectEqual(tally.click(at: 20), .wait)
    try expectEqual(tally.click(at: 20 + ClickTally.window - 0.01), .double, "just inside the window is a double")
    try expect(!tally.settle(20), "the first click of a double is not also a single")
    // Two apart: two singles.
    try expectEqual(tally.click(at: 30), .wait)
    try expect(tally.settle(30))
    try expectEqual(tally.click(at: 30 + ClickTally.window + 0.01), .wait, "just past the window is a new click")
    try expect(tally.settle(30 + ClickTally.window + 0.01))
    // A second click before the first settled, but past the window: the first is replaced, not doubled.
    try expectEqual(tally.click(at: 40), .wait)
    try expectEqual(tally.click(at: 41), .wait)
    try expect(tally.settle(40), "the first click ran out its window alone: it is a single click, though its wait came back late")
    try expect(!tally.settle(40), "and is spent once")
    try expect(tally.settle(41))
    // The same at the real edge: the wait returns after a second click 0.31 s later.
    try expectEqual(tally.click(at: 45), .wait)
    try expectEqual(tally.click(at: 45.31), .wait)
    try expect(tally.settle(45), "a click 0.31 s later does not swallow the first")
    try expect(tally.settle(45.31))
    tally.cancel()
    try expectEqual(tally.click(at: 46), .wait)
    try expectEqual(tally.click(at: 46.31), .wait)
    tally.cancel()
    try expect(!tally.settle(46) && !tally.settle(46.31), "leaving settles nothing, lapsed or not")
    // A triple click: a double, then a fresh click.
    try expectEqual(tally.click(at: 50), .wait)
    try expectEqual(tally.click(at: 50.1), .double)
    try expectEqual(tally.click(at: 50.2), .wait)
    // The viewer leaves inside the wait (PR 133 review: "Deferred Up/Down can restart after leaving"):
    // the click settles nothing, and the next click starts a wait of its own.
    try expect(tally.settle(50.2))
    try expectEqual(tally.click(at: 60), .wait)
    tally.cancel()
    try expect(!tally.settle(60), "a click cancelled by leaving still changed channel")
    try expectEqual(tally.click(at: 60.1), .wait, "a cancelled click is not half of a double click")
    try expect(tally.settle(60.1))
}

func remoteGestureTellsASwipeFromAPress() throws {
    let t = 1000.0
    // The finger travelled and the move came straight after: a swipe, up or down.
    try expectEqual(RemoteGesture.classify(moveAt: t, lastPan: .init(travel: 400, at: t - 0.05)), .swipe)
    try expectEqual(RemoteGesture.classify(moveAt: t, lastPan: .init(travel: -400, at: t - 0.05)), .swipe)
    try expectEqual(RemoteGesture.classify(moveAt: t, lastPan: .init(travel: RemoteGesture.threshold, at: t - RemoteGesture.window)), .swipe)
    // A press: no finger seen at all, or the thumb settling a little as it clicks.
    try expectEqual(RemoteGesture.classify(moveAt: t, lastPan: nil), .press)
    try expectEqual(RemoteGesture.classify(moveAt: t, lastPan: .init(travel: 12, at: t - 0.02)), .press)
    try expectEqual(RemoteGesture.classify(moveAt: t, lastPan: .init(travel: -(RemoteGesture.threshold - 1), at: t)), .press)
    // A swipe long before the press does not make the press a swipe.
    try expectEqual(RemoteGesture.classify(moveAt: t, lastPan: .init(travel: 400, at: t - 3)), .press)
    try expectEqual(RemoteGesture.classify(moveAt: t, lastPan: .init(travel: 400, at: t - RemoteGesture.window - 0.01)), .press)
    // Rows by distance: none under the threshold, one at it, one more per rowTravel, signed.
    try expectEqual(RemoteGesture.rows(travel: RemoteGesture.threshold - 1), 0)
    try expectEqual(RemoteGesture.rows(travel: RemoteGesture.threshold), 1)
    try expectEqual(RemoteGesture.rows(travel: RemoteGesture.threshold + RemoteGesture.rowTravel - 1), 1)
    try expectEqual(RemoteGesture.rows(travel: RemoteGesture.threshold + RemoteGesture.rowTravel), 2)
    try expectEqual(RemoteGesture.rows(travel: -(RemoteGesture.threshold + 2 * RemoteGesture.rowTravel)), -3)
    try expectEqual(RemoteGesture.rows(travel: 0), 0)
    // Every travel classify calls a swipe has moved at least one row, so a swipe in the guide is
    // never swallowed with nothing moved.
    for travel in stride(from: -900.0, through: 900, by: 7) {
        let swipe = RemoteGesture.classify(moveAt: t, lastPan: .init(travel: travel, at: t)) == .swipe
        try expectEqual(swipe, RemoteGesture.rows(travel: travel) != 0, "travel \(travel)")
    }
}

/// A run of short programmes is one block that says how many it holds and which is on air: a row
/// of five-minute songs is not a row of slivers (owner, 2026-11-24).
func guideRunsCountTheirSongs() throws {
    func schedule(_ extra: String) throws -> Programming {
        try decode(Programming.self, """
        {"_meta":{"channels":[{"id":"c","number":1,"name":"Channel 1 · Test"}]},
         "shows":{"s1":{"slug":"s1","name":"Geet Mala"}},
         "programme_order":["A","B","C","L"],
         "programmes":{"A":{"id":"A","title":"a","display_title":"Jugni","seconds":300\(extra)},
                       "B":{"id":"B","title":"b","display_title":"Lathe Di Chadar","seconds":300\(extra)},
                       "C":{"id":"C","title":"c","display_title":"Chan Kithan","seconds":300\(extra)},
                       "L":{"id":"L","title":"l","display_title":"The Feature","seconds":1800}},
         "days":[{"date":"2026-11-08","channels":{"c":[
           {"start":"12:00","start_minute":720,"minutes":30,"show":"s1","programmes":[0,1,2]},
           {"start":"12:30","start_minute":750,"minutes":30,"show":"s1","programmes":[3]}]}}]}
        """)
    }
    let from = pkt(2026, 11, 8, 12, 0), to = pkt(2026, 11, 8, 13, 0)
    let songs = StationClock.timeline([try schedule(#","work_kind":"Folk song""#)], channel: 1, from: from, to: to)
    // Six five-minute songs (the roster of three goes round) are one block; the half-hour feature keeps its own.
    try expectEqual(songs.map(\.title), ["Geet Mala", "The Feature"])
    try expectEqual(songs[0].items, 6); try expect(songs[0].grouped && songs[0].songs, "a run of songs")
    try expectEqual(songs[0].runLabel(onNow: "Jugni"), "Geet Mala \u{00B7} 6 songs \u{00B7} now Jugni")
    try expectEqual(songs[0].runLabel(onNow: nil), "Geet Mala \u{00B7} 6 songs")           // not on air: no "now"
    try expectEqual(songs[0].runLabel(onNow: "Geet Mala"), "Geet Mala \u{00B7} 6 songs")   // never the show twice
    try expect(!songs[1].grouped && songs[1].items == 1, "a programme of ten minutes or more is its own block")
    // Opened inside the run, the count is still the whole run's.
    try expectEqual(StationClock.timeline([try schedule(#","audio_only":true"#)], channel: 1, from: pkt(2026, 11, 8, 12, 17), to: to).first?.itemsLabel, "6 songs")
    // Short items that are not songs are counted as programmes (the near miss).
    let items = StationClock.timeline([try schedule(#","work_kind":"Television programme""#)], channel: 1, from: from, to: to)
    try expectEqual(items[0].runLabel(onNow: "Jugni"), "Geet Mala \u{00B7} 6 programmes \u{00B7} now Jugni")
    try expect(StationClock.isSong(nil) == false, "no programme is no song")
}

/// The guide folds a programme too short to read into a neighbour, narrowest first and into the
/// narrower neighbour, and names the cell for what takes most of it (owner, 2026-11-18: "words are
/// cutoff and not readable in the guide").
func guideCellsFold() throws {
    let g = GuideGrid(row: 0, now: pkt(2026, 11, 17, 12, 10))      // window 12:00 to 13:30
    let s: [GuideSlot] = [
        GuideSlot(start: pkt(2026, 11, 17, 11, 0), end: pkt(2026, 11, 17, 12, 5), title: "A"),   // 5 min on screen
        GuideSlot(start: pkt(2026, 11, 17, 12, 5), end: pkt(2026, 11, 17, 13, 0), title: "B"),
        GuideSlot(start: pkt(2026, 11, 17, 13, 0), end: pkt(2026, 11, 17, 13, 5), title: "C"),
        GuideSlot(start: pkt(2026, 11, 17, 13, 5), end: pkt(2026, 11, 17, 13, 8), title: nil),   // 3 min dark
        GuideSlot(start: pkt(2026, 11, 17, 13, 8), end: pkt(2026, 11, 17, 14, 30), title: "E"),
        GuideSlot(start: pkt(2026, 11, 17, 14, 30), end: pkt(2026, 11, 17, 15, 0), title: "F"),  // off screen
    ]
    let cells = g.cells(s, minimum: 20 * 60)
    try expectEqual(cells.count, 2)
    // A clipped by the window's edge joins B; the dark seam joins C first, then the pair joins E.
    try expectEqual(cells[0].first, 0); try expectEqual(cells[0].last, 1); try expectEqual(cells[0].lead, 1)
    try expectEqual(cells[0].more(naming: 1, in: s), 1)
    try expectEqual(cells[1].first, 2); try expectEqual(cells[1].last, 4); try expectEqual(cells[1].lead, 4)
    try expectEqual(cells[1].programmes, 2)                         // the dark seam is not a programme
    try expectEqual(cells[1].more(naming: 4, in: s), 1)
    try expectEqual(cells[1].more(naming: 3, in: s), 2)             // lit on the seam, both programmes are more
    try expect(cells[1].holds(3) && !cells[1].holds(1), "holds")
    // No minimum: one cell per slot on screen, nothing folded.
    let all = g.cells(s, minimum: 0)
    try expectEqual(all.map(\.first), [0, 1, 2, 3, 4])
    try expect(all.allSatisfy { $0.first == $0.last && $0.lead == $0.first }, "a lone slot names its own cell")
    // A row of one-minute items folds to cells that are each wide enough, or to one cell.
    let tiny = (0..<120).map { GuideSlot(start: pkt(2026, 11, 17, 12, $0 % 60).addingTimeInterval(Double($0 / 60) * 3600),
                                          end: pkt(2026, 11, 17, 12, $0 % 60).addingTimeInterval(Double($0 / 60) * 3600 + 60), title: "t\($0)") }
    let folded = g.cells(tiny, minimum: 20 * 60)
    try expect(folded.allSatisfy { $0.end.timeIntervalSince($0.start) >= 20 * 60 }, "a folded cell narrower than the minimum")
    try expectEqual(folded.reduce(0) { $0 + $1.programmes }, 90)   // the ninety on screen
    try expectEqual(g.cells([], minimum: 20 * 60), [])
    // A short programme on air now names its cell, not the long one it is folded into.
    let soon = [GuideSlot(start: pkt(2026, 11, 17, 11, 30), end: pkt(2026, 11, 17, 12, 15), title: "On now"),
                GuideSlot(start: pkt(2026, 11, 17, 12, 15), end: pkt(2026, 11, 17, 13, 30), title: "Next")]
    let s1 = g.cells(soon, minimum: 20 * 60)
    try expectEqual(s1.count, 1); try expectEqual(s1[0].lead, 0); try expectEqual(s1[0].more(naming: 0, in: soon), 1)
    // A programme folded into a long dark stretch names the cell; off air names only a cell with no programme.
    let dark = [GuideSlot(start: pkt(2026, 11, 17, 11, 0), end: pkt(2026, 11, 17, 13, 20), title: nil),
                GuideSlot(start: pkt(2026, 11, 17, 13, 20), end: pkt(2026, 11, 17, 13, 40), title: "Late")]
    let s2 = g.cells(dark, minimum: 20 * 60)
    try expectEqual(s2.count, 1); try expectEqual(s2[0].lead, 1); try expectEqual(s2[0].more(naming: 1, in: dark), 0)
    // In a cell the next day's return carries the weekday alone; the headline keeps the date.
    let night = GuideSlot(start: pkt(2026, 11, 17, 12, 0), end: pkt(2026, 11, 18, 0, 3), title: nil)
    try expectEqual(night.back(now: pkt(2026, 11, 17, 12, 10), short: true), "00:03 on Wednesday")
    try expectEqual(night.back(now: pkt(2026, 11, 17, 12, 10)), "00:03 PKT on Wednesday 18 November")
    try expectEqual(night.back(now: pkt(2026, 11, 17, 23, 0), short: true), "00:03 on Wednesday")
}

/// Every row of every opening in November: no cell on screen is narrower than a readable cell, the
/// cells hold every slot on screen once and in order, and the lit programme is in one of them.
func guideCellsReadableRealMonth() throws {
    let nov = try realProgramming("2026-11")
    // ReceiverGuide's numbers on a 1920-point screen, 80 inset each side.
    let minimum = GuideGrid.cellPoints / (1920.0 - 160 - GuideGrid.channelPoints) * GuideGrid.span
    try expectEqual(GuideGrid.channelPoints, 440); try expectEqual(GuideGrid.cellPoints, 210)
    var namedLater = 0
    var rows = 0, cells = 0, folded = 0
    for day in 1...30 {
        for (hour, minute) in [(6, 10), (18, 34), (23, 50)] {
            let now = pkt(2026, 11, day, hour, minute)
            let grid = GuideGrid(row: 0, now: now)
            for channel in nov._meta.channels.map(\.number) {
                let slots = StationClock.timeline([nov], channel: channel, from: grid.windowStart, to: now.addingTimeInterval(GuideGrid.horizon + GuideGrid.span))
                let row = grid.cells(slots, minimum: minimum)
                let shown = slots.indices.filter { slots[$0].end > grid.windowStart && slots[$0].start < grid.windowEnd }
                try expectEqual(row.first?.first, shown.first)
                try expectEqual(row.last?.last, shown.last)
                for (a, b) in zip(row, row.dropFirst()) { try expectEqual(b.first, a.last + 1) }
                for cell in row {
                    let seen = min(cell.end, grid.windowEnd).timeIntervalSince(max(cell.start, grid.windowStart))
                    try expect(row.count == 1 || seen >= minimum, "channel \(channel) at \(now): a cell \(Int(seen)) s wide")
                    try expect(cell.holds(cell.lead), "the lead is in its cell")
                    // A cell holding a programme on air now is named for it.
                    if let on = (cell.first...cell.last).first(where: { !slots[$0].isOffAir && slots[$0].contains(now) }), cell.lead != on { namedLater += 1 }
                    // A cell holding a programme is never named off air.
                    if cell.programmes > 0, slots[cell.lead].isOffAir { namedLater += 1 }
                    if cell.last > cell.first { folded += 1 }
                }
                if let lit = grid.lit(in: slots), shown.contains(lit) {
                    try expect(row.contains { $0.holds(lit) }, "channel \(channel) at \(now): the lit programme is in no cell")
                }
                rows += 1; cells += row.count
            }
        }
    }
    print("      \(rows) rows, \(cells) cells, \(folded) folded")
    try expect(rows > 2000 && folded > 0, "rows \(rows), folded \(folded)")
    try expectEqual(namedLater, 0)
}

// MARK: - Real files

var realProgrammingCache: [String: Programming] = [:]
func realProgramming(_ month: String) throws -> Programming {
    if let cached = realProgrammingCache[month] { return cached }
    let decoded = try JSONDecoder().decode(Programming.self, from: try realFile("data/khajistan-tv/programming-\(month).json"))
    realProgrammingCache[month] = decoded
    return decoded
}

func realReceiverIndexDecodes() throws {
    let data = try realFile("data/open-frequencies/receiver-index.json")
    let index = try JSONDecoder().decode(ReceiverIndex.self, from: data)
    let raw = try require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    let rawRegions = try require(raw["regions"] as? [[String: Any]])
    let rawFiles = try require(raw["regionFiles"] as? [String: String])
    let listedIds = rawRegions.compactMap { $0["id"] as? String }.filter { rawFiles[$0] != nil }
    try expectEqual(index.regions.count, rawRegions.count)
    try expectEqual(index.listedRegions.map(\.id), listedIds)
    try expect(index.listedRegions.count > 20, "only \(index.listedRegions.count) listed regions")
    try expect(index.listedRegions.count < index.regions.count, "every region is listed; the unlisted ones are the people's regions")
    for region in index.listedRegions {
        let url = try require(index.shardURL(regionId: region.id), region.id)
        try expectEqual(url.host, "khajistan-archive.pages.dev")
        try expectEqual(url.path, rawFiles[region.id])
    }
    for region in index.regions where rawFiles[region.id] == nil {
        try expectEqual(index.shardURL(regionId: region.id), nil, region.id)
    }
    for (id, path) in (raw["cameraFiles"] as? [String: String]) ?? [:] {
        try expectEqual(index.cameraURL(regionId: id)?.path, path)
    }
    // The line is rebuilt here from the raw counts by a separate route.
    let rawCounts = try require(raw["regionCounts"] as? [String: [String: Any]])
    for (id, entry) in rawCounts {
        let medium = (entry["byMedium"] as? [String: Int]) ?? [:]
        var pieces: [String] = []
        if let n = medium["tv"], n > 0 { pieces.append(n == 1 ? "1 television" : "\(n) television") }
        if let n = medium["radio"], n > 0 { pieces.append("\(n) radio") }
        if let n = medium["camera"], n > 0 { pieces.append(n == 1 ? "1 camera" : "\(n) cameras") }
        try expectEqual(index.mediumLine(regionId: id), pieces.joined(separator: " · "), id)
    }
    try expect(index.totals.channels > 0 && index.totals.live > 0 && index.totals.byMedium["radio"] ?? 0 > 0)
    let tiers = Set(index.regions.map(\.tier))
    try expect(tiers.isSubset(of: ["heartbeat", "core", "islamicate"]), "unexpected tiers \(tiers)")
}

func realShardsAndWithdrawalFeedsDecode() throws {
    let indus = try JSONDecoder().decode(RegionShard.self, from: try realFile("data/open-frequencies/regions/indus.json"))
    try expectEqual(indus.region, "indus")
    let index = try JSONDecoder().decode(ReceiverIndex.self, from: try realFile("data/open-frequencies/receiver-index.json"))
    let expected = index.regionCounts["indus"]?.channels ?? 0
    try expect(expected > 0, "the current registry must count Indus channels")
    try expectEqual(indus.channels.count, expected, "Indus shard matches the current registry after withdrawals")
    try expect(indus.channels.allSatisfy { $0.mediaType == "tv" || $0.mediaType == "radio" })
    // Camera availability moves with the registry. Check every advertised region and its count.
    let cameraRegions = (index.cameraFiles ?? [:]).keys.sorted()
    try expect(!cameraRegions.isEmpty, "the registry must advertise a camera shard")
    let cameras = try cameraRegions.map { region -> RegionShard in
        let path = "data/open-frequencies/regions/\(region)-camera.json"
        try expectEqual(index.cameraFiles?[region], "/" + path, "declared camera path for \(region)")
        let shard = try JSONDecoder().decode(RegionShard.self, from: try realFile(path))
        try expectEqual(shard.region, region)
        try expectEqual(shard.channels.count, index.regionCounts[region]?.byMedium["camera"] ?? 0)
        try expect(!shard.channels.isEmpty && shard.channels.allSatisfy { $0.mediaType == "camera" })
        return shard
    }
    print("      \(cameras.count) camera shards, \(cameras.reduce(0) { $0 + $1.channels.count }) camera channels")

    let denylist = try JSONDecoder().decode(Denylist.self, from: try realFile("data/open-frequencies/denylist.json"))
    let offAir = try JSONDecoder().decode(OffAir.self, from: try realFile("data/open-frequencies/off-air-suspects.json"))
    let health = try JSONDecoder().decode(Health.self, from: try realFile("data/open-frequencies/health.json"))
    let controls = Controls(denylist: denylist, offAir: offAir, health: health)
    try expectEqual(controls.denied, Set(denylist.disabledChannelIds).union(offAir.offAirChannelIds))
    try expect(controls.health.count > 1000, "only \(controls.health.count) health results")

    for shard in [indus] + cameras {
        let eligible = ReceiverRules.eligible(shard.channels, controls: controls)
        try expect(!eligible.isEmpty, "\(shard.region): nothing eligible")
        try expect(eligible.count <= shard.channels.count)
        try expectEqual(Set(eligible.map(\.id)).count, eligible.count)
        try expect(eligible.allSatisfy { $0.activeStream != nil && !controls.denied.contains($0.id) })
        try expect(eligible.allSatisfy { controls.health[$0.id]?.status != "offline" && controls.health[$0.id]?.status != "blocked" })
        try expect(eligible.allSatisfy { ($0.manualDisabled ?? false) == false })
        // The withdrawn are exactly the channels a rule names: recount them by a separate route.
        let dropped = Set(shard.channels.map(\.id)).subtracting(eligible.map(\.id))
        for channel in shard.channels where dropped.contains(channel.id) {
            let check = controls.health[channel.id]
            let status = check?.status ?? channel.healthStatus
            let reason = controls.denied.contains(channel.id) || channel.manualDisabled == true
                || (channel.publicationStatus ?? "published") != "published"
                || status == "offline" || status == "blocked" || (check?.deliveryRatio ?? 1) < 0.5
                || channel.activeStream == nil
            try expect(reason, "\(channel.id) was dropped for no reason")
        }
    }
}

func everyRealShardDecodes() throws {
    let directory = repoRoot.appendingPathComponent("data/open-frequencies/regions")
    guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else {
        throw Skip(reason: "data/open-frequencies/regions is not in this checkout")
    }
    var channels = 0, shards = 0
    var ids = Set<String>()
    for name in names.sorted() where name.hasSuffix(".json") {
        let shard = try JSONDecoder().decode(RegionShard.self, from: try Data(contentsOf: directory.appendingPathComponent(name)))
        channels += shard.channels.count
        shards += 1
        ids.formUnion(shard.channels.map(\.id))
    }
    print("      \(shards) shards, \(channels) channels, \(ids.count) distinct ids")
    try expect(shards > 30 && channels > 1000)
}

func realProgrammingDecodesInEveryMonth() throws {
    let directory = repoRoot.appendingPathComponent("data/khajistan-tv")
    guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else {
        throw Skip(reason: "data/khajistan-tv is not in this checkout")
    }
    let months = names.filter { $0.hasPrefix("programming-20") && $0.hasSuffix(".json") }
        .map { String($0.dropFirst("programming-".count).dropLast(".json".count)) }.sorted()
    try expect(!months.isEmpty, "no programming-*.json files")
    var tallies: [String: Int] = [:]
    for month in months {
        let data = try realFile("data/khajistan-tv/programming-\(month).json")
        let p = try JSONDecoder().decode(Programming.self, from: data)
        realProgrammingCache[month] = p
        let raw = try require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rawProgrammes = try require(raw["programmes"] as? [String: [String: Any]])
        try expectEqual(p.programmes.count, rawProgrammes.count, month)
        try expectEqual(p.programme_order.count, p.programmes.count, month)
        // Each number names one channel and each id one number. A number may be missing: 27 was
        // folded into Channel 1 on 2026-11-27 and 33 is web only, so the apps' files go 26, 28 and
        // 32, 34. Channel Up and Down step through the list, not number + 1.
        let numbers = StationClock.channelNumbers(p)
        try expect(!numbers.isEmpty, "\(month): no channels")
        try expectEqual(Set(numbers).count, numbers.count, "\(month): a channel number is used twice")
        try expect(numbers.allSatisfy { $0 >= 1 }, "\(month): a channel numbered below 1")
        let ids = Set(p._meta.channels.map(\.id))
        try expectEqual(ids.count, numbers.count, "\(month): a channel id is used twice")
        print("      \(month): channels " + p._meta.channels.sorted { $0.number < $1.number }.map(\.id).joined(separator: ", "))
        for id in p.programme_order { _ = try require(p.programmes[id], "\(month): \(id) is in programme_order and not in programmes") }
        for (key, value) in p.programmes { try expectEqual(key, value.id, month) }
        // The titleless programmes are exactly the ones whose raw record has no usable title.
        let rawTitleless = rawProgrammes.filter { (($0.value["title"] as? String) ?? "").isEmpty }.count
        try expectEqual(p.programmes.values.filter { $0.title.isEmpty }.count, rawTitleless, month)
        var slots = 0
        for day in p.days {
            for (channel, strips) in day.channels {
                try expect(ids.contains(channel), "\(month): channel \(channel) is not in _meta.channels")
                for slot in strips {
                    slots += 1
                    try expect(!slot.programmes.isEmpty && slot.programmes.allSatisfy { $0 >= 0 && $0 < p.programme_order.count },
                               "\(month) \(day.date) \(slot.start): a roster index is out of range")
                    // A strip starts inside its own day and may run past midnight (2026-11-08), never
                    // into a third day.
                    try expect(slot.startSecond >= 0 && slot.lengthSeconds > 0
                               && slot.endSecond <= 2 * StationClock.daySeconds, "\(month) \(day.date) \(slot.start): a strip out of its day")
                    try expect(p.shows[slot.show] != nil, "\(month): slot names an unknown show \(slot.show)")
                    try expectEqual(StationClock.clockLabel(slot.start_minute), slot.start, "\(month) \(day.date)")
                }
            }
        }
        for programme in p.programmes.values {
            switch programme.play_url.flatMap(Transmission.route(for:)) {
            case .tvPlay?: tallies["tv-play", default: 0] += 1
            case .stream?: tallies["stream", default: 0] += 1
            case .direct?: tallies["direct", default: 0] += 1
            case nil: throw Failure(description: "\(month): \(programme.id) has a play_url that does not route: \(programme.play_url ?? "nil")")
            }
        }
        print("      \(month): \(p.days.count) days, \(slots) slots, \(p.programmes.count) programmes, \(rawTitleless) without a title")
    }
    print("      every play_url routed: \(tallies.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))")
    try expect((tallies["tv-play"] ?? 0) > 0)
}

func realProgrammingClockInvariants() throws {
    let (p, key, first, end) = try realEarliestMonth()
    let lastDay = try require(p.days.map(\.date).max())
    var checked = 0, offAir = 0, joinedPastLeader = 0, late = 0
    for number in StationClock.channelNumbers(p) {
        var t = first
        while t <= end {
            defer { t = t.addingTimeInterval(1747) }
            guard let air = StationClock.onAir(p, channel: number, at: t) else { offAir += 1; continue }
            checked += 1
            let now = StationClock.stationNow(t)
            let iso = now.iso
            let programme = try require(air.programme, air.programmeId)
            // On air today, or on yesterday's strip still running past midnight; either way the
            // clock is inside the strip in the strip's own day.
            let at = try require(StationClock.slotSecond(air.date, now: now), "\(air.date) is neither today nor yesterday")
            if air.date != iso { late += 1 }
            try expect(at >= air.slot.startSecond && at < air.slot.endSecond)
            let left = try require(StationClock.secondsLeft(in: air, at: t))
            try expect(StationClock.secondsLeft(in: air, at: t.addingTimeInterval(Double(left))) == nil, "the strip is over after secondsLeft")
            if left > 1 { try expect(StationClock.secondsLeft(in: air, at: t.addingTimeInterval(Double(left - 1))) != nil) }
            try expectEqual(p.programme_order[air.slot.programmes[air.rosterIndex]], air.programmeId)
            try expect(air.into >= 0 && air.into < StationClock.runSeconds(programme), "into \(air.into) of \(StationClock.runSeconds(programme))")
            try expectClose(air.seekTo, (programme.clean_start ?? 0) + air.into, tolerance: 1e-9)
            if let seconds = programme.seconds, seconds > 0, StationClock.runSeconds(programme) > 1 {
                try expect(air.seekTo < seconds - (programme.clean_end ?? 0) + 1e-9, "seeks past the end of \(air.programmeId)")
            }
            if (programme.clean_start ?? 0) > 0 { joinedPastLeader += 1 }
            try expectEqual(air.startLabel, air.slot.start)
            try expectEqual(air.channelId, StationClock.channelId(p, number: number))
            // A next strip exists everywhere except in the last day of the month's file.
            if iso != lastDay { try expect(air.nextStart != nil, "\(iso) \(air.startLabel) has no next strip") }
        }
    }
    print("      \(checked) instants across \(key) on \(StationClock.channelNumbers(p).count) channels, \(offAir) off air, \(late) on yesterday's strip, \(joinedPastLeader) on a programme with a clean_start")
    try expect(checked > 2500, "only \(checked) instants were on air")
}

// MARK: - Region map

func mp(_ x: Double, _ y: Double) -> MapPoint { MapPoint(x: x, y: y) }

func boxValues(_ box: ViewBox) -> [Double] { [box.minX, box.minY, box.width, box.height] }

func inside(_ point: MapPoint, _ box: ViewBox) -> Bool {
    point.x >= box.minX && point.x <= box.minX + box.width && point.y >= box.minY && point.y <= box.minY + box.height
}

func viewBoxParsesAndRefuses() throws {
    try expectEqual(boxValues(try require(ViewBox("0 0 1000 700"))), [0, 0, 1000, 700])
    try expectEqual(boxValues(try require(ViewBox("-12.0 -12.0 1444.0 949.8"))), [-12, -12, 1444, 949.8])
    try expectEqual(boxValues(try require(ViewBox("0,0,10,5"))), [0, 0, 10, 5])
    // Commas, spaces and line breaks in any mix.
    try expectEqual(boxValues(try require(ViewBox(" 1, 2 ,\n3 ,4 "))), [1, 2, 3, 4])
    // "0 0 x 10 20" has five parts, only four of them numbers; it must not pass for a box.
    let refused = ["", "0 0 0 10", "0 0 10 0", "0 0 -10 5", "a b c d", "1 2 3", "1 2 3 4 5",
                   "0 0 x 10 20", "0 0 nan 10", "0 0 inf 10", "0 0 1e999 10"]
    for text in refused {
        try expect(ViewBox(text) == nil, "\"\(text)\" was accepted")
    }
}

func svgPathAbsoluteSubpaths() throws {
    try expectEqual(SVGPath.polygons("M0,0 L10,0 L10,10 Z"), [[mp(0, 0), mp(10, 0), mp(10, 10)]])
    let two = SVGPath.polygons("M0,0 L10,0 L10,10 Z M20,20 L30,20 L30,30 L20,30 Z")
    try expectEqual(two.map(\.count), [3, 4])
    try expectEqual(two[1], [mp(20, 20), mp(30, 20), mp(30, 30), mp(20, 30)])
    // No Z: the next M closes a polygon, and so does the end of the data.
    try expectEqual(SVGPath.polygons("M0,0 L10,0 L10,10 M20,20 L30,20 L30,30").map(\.count), [3, 3])
    // Coordinates after M repeat as L.
    try expectEqual(SVGPath.polygons("M0,0 10,0 10,10 Z"), [[mp(0, 0), mp(10, 0), mp(10, 10)]])
    // Nothing to draw.
    try expectEqual(SVGPath.polygons(""), [])
    try expectEqual(SVGPath.polygons(" \n "), [])
    try expectEqual(SVGPath.polygons("Z"), [])
}

func svgPathRelativeCommands() throws {
    // m is read from the origin, h and v move along one axis, and z puts the pen back at the
    // start of the polygon so that the next m is read from there; the pair after l repeats as l.
    try expectEqual(SVGPath.polygons("m10,10 h10 v10 h-10 z m5,5 l10,0 0,10 z"), [
        [mp(10, 10), mp(20, 10), mp(20, 20), mp(10, 20)],
        [mp(15, 15), mp(25, 15), mp(25, 25)],
    ])
    // The same pairs after M are absolute and after m relative.
    try expectEqual(SVGPath.polygons("M0,0 10,0 0,10 z"), [[mp(0, 0), mp(10, 0), mp(0, 10)]])
    try expectEqual(SVGPath.polygons("m0,0 10,0 0,10 z"), [[mp(0, 0), mp(10, 0), mp(10, 10)]])
    // Absolute H and V, and H with its number repeated.
    try expectEqual(SVGPath.polygons("M5,5 H15 V15 H5 Z"), [[mp(5, 5), mp(15, 5), mp(15, 15), mp(5, 15)]])
    try expectEqual(SVGPath.polygons("M0,0 H10 20 V10 Z"), [[mp(0, 0), mp(10, 0), mp(20, 0), mp(20, 10)]])
    // A relative move after a subpath with no z is read from its last point.
    try expectEqual(SVGPath.polygons("M10,10 L20,10 L20,20 m5,5 l5,0 l0,5 z"), [
        [mp(10, 10), mp(20, 10), mp(20, 20)],
        [mp(25, 25), mp(30, 25), mp(30, 30)],
    ])
    // A line drawn after Z starts a new polygon where the last one began.
    try expectEqual(SVGPath.polygons("M0,0 L10,0 L10,10 Z L0,10 L5,5 Z"), [
        [mp(0, 0), mp(10, 0), mp(10, 10)],
        [mp(0, 0), mp(0, 10), mp(5, 5)],
    ])
}

func svgPathNumberSyntax() throws {
    // Scientific, signed, and a sign standing in for a separator.
    try expectEqual(SVGPath.polygons("M-1e1,0L0-5L5,5z"), [[mp(-10, 0), mp(0, -5), mp(5, 5)]])
    // A leading point, a second point that starts a new number, an explicit plus, a trailing
    // point, an exponent in either case.
    try expectEqual(SVGPath.polygons("M.5,.5 L1.5.5 L+2,3e-1 L5.,1E+1 Z"),
                    [[mp(0.5, 0.5), mp(1.5, 0.5), mp(2, 0.3), mp(5, 10)]])
    try expectEqual(SVGPath.polygons("M1e-3,0 L0,1e0 L1,1 Z"), [[mp(0.001, 0), mp(0, 1), mp(1, 1)]])
    // Separators in any mix, and none between a command letter and its number.
    try expectEqual(SVGPath.polygons("M 0 , 0\n\tL10,0\r\nL 10 10Z"), [[mp(0, 0), mp(10, 0), mp(10, 10)]])
}

func svgPathDropsShortSubpathsAndStopsOnTheUnreadable() throws {
    // A subpath of two points is not a polygon, and does not stop the read.
    try expectEqual(SVGPath.polygons("M0,0 L10,0 Z"), [])
    try expectEqual(SVGPath.polygons("M0,0 L10,0 Z M0,0 L10,0 L10,10 Z").map(\.count), [3])
    // An unsupported command stops the read: what came before stays, nothing after it is read.
    let curve = "C1,2 3,4 5,6"
    try expectEqual(SVGPath.polygons("M0,0 L10,0 L10,10 Z \(curve) M20,20 L30,20 L30,30 Z"),
                    [[mp(0, 0), mp(10, 0), mp(10, 10)]])
    // The polygon in progress stays when it has three points so far, and goes when it has fewer.
    try expectEqual(SVGPath.polygons("M0,0 L10,0 L10,10 Z M20,20 L30,20 L30,30 \(curve) Z").map(\.count), [3, 3])
    try expectEqual(SVGPath.polygons("M0,0 L10,0 L10,10 Z M20,20 L30,20 \(curve) Z").map(\.count), [3])
    for letter in ["A", "a", "C", "c", "Q", "q", "S", "s", "T", "t", "X", "e"] {
        try expectEqual(SVGPath.polygons("M0,0 L10,0 L10,10 Z \(letter)1 2 M5,5 L6,5 L6,6 Z").count, 1, letter)
    }
    // A malformed number stops the read the same way: a half pair is ignored, the rest unread.
    try expectEqual(SVGPath.polygons("M0,0 L10,0 L10,10 L5 Z M1,1 L2,1 L2,2 Z").map(\.count), [3])
    try expectEqual(SVGPath.polygons("M0,0 L10,0 L10,10 L- Z").map(\.count), [3])
    // A command letter with no numbers at all is malformed too, not skipped.
    try expectEqual(SVGPath.polygons("M0,0 L10,0 L10,10 L Z M1,1 L2,1 L2,2 Z").map(\.count), [3])
    // A number too large for a Double is not a point either.
    try expectEqual(SVGPath.polygons("M0,0 L10,0 L10,10 L1e999,5 Z").map(\.count), [3])
    // An "e" with no digits after it is not an exponent: the 5 stands, the e is a stray command.
    try expectEqual(SVGPath.polygons("M0,0 L10,0 L10,10 L5,5e Z"), [[mp(0, 0), mp(10, 0), mp(10, 10), mp(5, 5)]])
    // Numbers with no command, and lines before any moveto, are errors, not a start at the origin.
    try expectEqual(SVGPath.polygons("10,10 20,20 30,10 Z"), [])
    try expectEqual(SVGPath.polygons("L10,0 L10,10 L0,10 Z"), [])
    try expectEqual(SVGPath.polygons("M0,0 L10,0 L10,10 Z 5,5 M1,1 L2,1 L2,2 Z").map(\.count), [3])
}

func mapFillFollowsLuminance() throws {
    try expectEqual(RegionMapRules.fill(forData: "#050505"), .tint)
    try expectEqual(RegionMapRules.fill(forData: "#006f00"), .deep)
    try expectEqual(RegionMapRules.fill(forData: "#7E9B45"), .deep)
    try expectEqual(RegionMapRules.fill(forData: nil), .deep)
    try expectEqual(RegionMapRules.fill(forData: "nonsense"), .deep)
    // Read the way the site reads a colour: three digits, no hash, spaces round it.
    try expectEqual(RegionMapRules.fill(forData: "#000"), .tint)
    try expectEqual(RegionMapRules.fill(forData: "#fff"), .deep)
    try expectEqual(RegionMapRules.fill(forData: "050505"), .tint)
    try expectEqual(RegionMapRules.fill(forData: " #050505\n"), .tint)
    // The bar is a relative luminance of 0.06, which falls between the greys 0x45 (0.0595) and
    // 0x46 (0.0612), both worked out by hand rather than by this code.
    try expectEqual(RegionMapRules.fill(forData: "#454545"), .tint)
    try expectEqual(RegionMapRules.fill(forData: "#464646"), .deep)
    // Letter digits, in both cases. #006f00 cannot show a misread letter, since an unreadable
    // colour and a bright one are both deep, so these are dark colours that need the letters
    // read right: a/f in near-black greys, and the bar crossed inside the blue channel, between
    // 0xEB (0.05998) and 0xEC (0.06056).
    for text in ["#0a0a0a", "#0A0A0A", "#0f0f0f", "#0F0F0F", "#0000eb", "#0000EB"] {
        try expectEqual(RegionMapRules.fill(forData: text), .tint, text)
    }
    for text in ["#0000ec", "#0000EC"] {
        try expectEqual(RegionMapRules.fill(forData: text), .deep, text)
    }
    // Not three or six hex digits: unparseable, so left alone, even where the digits are dark.
    // The last five put the character just outside each digit range (g, G, :, @, `) into a dark
    // colour, since read as a digit each would come out near-black and tint.
    for text in ["", "#", "#05", "#05050", "#0505050", "#05050505", "##050505", "#gg0000", "rgb(0,0,0)", "black",
                 "#0g0g0g", "#0G0G0G", "#0:0:0:", "#0@0@0@", "#0`0`0`"] {
        try expectEqual(RegionMapRules.fill(forData: text), .deep, "\"\(text)\"")
    }
}

/// A hand-made map that reaches the rules the real files never test: an umbrella, a bad centroid,
/// a shape with no polygon, a native name that only repeats the label, an extended id that is
/// already a core id or repeats itself. Region ids are the ones the shared `indexJSON` knows.
let miniCoreJSON = #"""
{"viewBox":"0 0 100 80","projection":{"kind":"ignored"},"regions":[
 {"id":"indus","label":"Indus","path":"M0,0 L10,0 L10,10 Z","ref_path":"M0,0 L20,0 L20,20 L0,20 Z","fillRule":"evenodd","fillColor":"#050505","centroid":[5,5],"native":"  INDUS ","composition":["ignored"]},
 {"id":"kurdistan","label":"Kurdistan","path":"M30,30 L40,30 L40,40 Z","fillColor":"#006f00","centroid":[35,33],"native":"کردستان"},
 {"id":"anatolia","label":"Anatolia","path":"M50,50 L60,50 L60,60 Z","fillColor":"mauve","centroid":[55,53],"native":"   "},
 {"id":"mashriq","label":"Mashriq","path":"M1,1 L2,1 L2,2 Z","fillColor":"#006f00","centroid":[1,1],"role":"umbrella"},
 {"id":"no-centroid","label":"No centroid","path":"M1,1 L2,1 L2,2 Z","centroid":[1]},
 {"id":"three-numbers","label":"Three numbers","path":"M1,1 L2,1 L2,2 Z","centroid":[1,2,3]},
 {"id":"no-polygon","label":"No polygon","path":"M1,1 L2,1 Z","centroid":[1,1]}]}
"""#

let miniExtendedJSON = #"""
{"viewBox":"-10 -10 200 160","coreViewBox":"0 0 100 80","regions":[
 {"id":"anatolia","label":"Anatolia again","path":"M70,70 L80,70 L80,80 Z","centroid":[75,73],"tier":"islamicate"},
 {"id":"nusantara","label":"Nusantara","path":"M120,120 L130,120 L130,130 Z","centroid":[125,123],"tier":"islamicate","native":"NUSANTARA"},
 {"id":"nusantara","label":"Nusantara twice","path":"M140,120 L150,120 L150,130 Z","centroid":[145,123],"tier":"islamicate"},
 {"id":"khorasan","label":"Khorasan","path":"M1,1 L2,1 L2,2 Z","centroid":[1,1],"role":"umbrella"}]}
"""#

func composeAppliesEachRuleOnAHandMadeMap() throws {
    let core = try decode(RegionShapes.self, miniCoreJSON)
    let extended = try decode(RegionShapes.self, miniExtendedJSON)
    let index = try decode(ReceiverIndex.self, indexJSON)
    // Unknown keys are ignored, optional ones may be absent, ref_path is read as refPath.
    try expectEqual(core.regions.count, 7)
    try expectEqual(core.regions[0].refPath, "M0,0 L20,0 L20,20 L0,20 Z")
    try expectEqual(core.regions[1].refPath, nil)
    try expectEqual(extended.coreViewBox, "0 0 100 80")

    // Extensions off: umbrella, bad centroids and the polygon-less shape are left out.
    let plain = try require(RegionMapRules.compose(core: core, extended: extended, index: index, showExtensions: false))
    try expectEqual(plain.regions.map(\.id), ["indus", "kurdistan", "anatolia"])
    try expectEqual(boxValues(plain.viewBox), [0, 0, 100, 80])
    let indus = plain.regions[0], kurdistan = plain.regions[1], anatolia = plain.regions[2]
    try expectEqual(indus.polygons, [[mp(0, 0), mp(10, 0), mp(10, 10)]])
    try expectEqual(indus.outline, [[mp(0, 0), mp(20, 0), mp(20, 20), mp(0, 20)]])
    try expectEqual(indus.centroid, mp(5, 5))
    try expectEqual(indus.native, nil, "a native name that only repeats the label, in other case and with spaces")
    try expectEqual(indus.fill, .tint)
    try expectEqual(indus.isPeople, false)
    try expectEqual(indus.isExtension, false)
    try expectEqual(indus.opensChannels, true)
    try expectEqual(indus.live, 3)
    try expectEqual(kurdistan.native, "کردستان")
    try expectEqual(kurdistan.outline, kurdistan.polygons, "no ref_path, so the outline is the polygons")
    try expectEqual(kurdistan.fill, .deep)
    try expectEqual(kurdistan.isPeople, true)
    try expectEqual(kurdistan.opensChannels, false, "a people's region has no shard file")
    try expectEqual(kurdistan.live, nil)
    try expectEqual(anatolia.fill, .deep, "an unparseable colour is left alone")
    try expectEqual(anatolia.native, nil, "a blank native name")
    try expectEqual(anatolia.live, 150)

    // Extensions on: the extended viewBox, then the new ids in file order. The extended anatolia
    // is a core id, the second nusantara repeats the first, the umbrella is an umbrella.
    let wide = try require(RegionMapRules.compose(core: core, extended: extended, index: index, showExtensions: true))
    try expectEqual(wide.regions.map(\.id), ["indus", "kurdistan", "anatolia", "nusantara"])
    try expectEqual(boxValues(wide.viewBox), [-10, -10, 200, 160])
    try expectEqual(wide.regions.map(\.isExtension), [false, false, false, true])
    let nusantara = wide.regions[3]
    try expectEqual(nusantara.polygons, [[mp(120, 120), mp(130, 120), mp(130, 130)]])
    try expectEqual(nusantara.centroid, mp(125, 123))
    try expectEqual(nusantara.fill, .tint)
    try expectEqual(nusantara.native, nil, "NUSANTARA repeats Nusantara")
    try expectEqual(nusantara.opensChannels, true)
    try expectEqual(nusantara.live, 2)
    try expectEqual(wide.regions[2].polygons, anatolia.polygons, "the core anatolia stays")

    // Extensions asked for with no extended file: the core map, in the core viewBox.
    let missing = try require(RegionMapRules.compose(core: core, extended: nil, index: index, showExtensions: true))
    try expectEqual(missing.regions.map(\.id), ["indus", "kurdistan", "anatolia"])
    try expectEqual(boxValues(missing.viewBox), [0, 0, 100, 80])

    // A viewBox that does not parse makes the map nil when it is the one needed, and only then:
    // the core file's frame with extensions off, the extended file's with them on.
    let badCore = try decode(RegionShapes.self, miniCoreJSON.replacingOccurrences(of: "\"viewBox\":\"0 0 100 80\"", with: "\"viewBox\":\"0 0 0 80\""))
    let badExtended = try decode(RegionShapes.self, miniExtendedJSON.replacingOccurrences(of: "\"viewBox\":\"-10 -10 200 160\"", with: "\"viewBox\":\"wide\""))
    try expect(RegionMapRules.compose(core: badCore, extended: extended, index: index, showExtensions: false) == nil)
    try expect(RegionMapRules.compose(core: badCore, extended: extended, index: index, showExtensions: true) != nil)
    try expect(RegionMapRules.compose(core: core, extended: badExtended, index: index, showExtensions: false) != nil)
    try expect(RegionMapRules.compose(core: core, extended: badExtended, index: index, showExtensions: true) == nil)
}

/// A core shape the receiver index tiers islamicate is an extension on the receiver. Ids are the
/// ones the shared `indexJSON` knows: indus (heartbeat), anatolia (core) and nusantara
/// (islamicate); "unlisted" is on no line of that index. Nusantara's data colour is the first
/// green, so a tint on it can only come from the rule, and the ordinary shapes' fills differ from
/// it, so a forced tint on them would show. The extended file has a nusantara of its own.
let miniDoorsCoreJSON = #"""
{"viewBox":"0 0 100 80","regions":[
 {"id":"indus","label":"Indus","path":"M0,0 L10,0 L10,10 Z","fillColor":"#006f00","centroid":[5,5]},
 {"id":"nusantara","label":"Nusantara","path":"M20,20 L30,20 L30,30 Z","fillColor":"#006f00","centroid":[25,23]},
 {"id":"unlisted","label":"Unlisted","path":"M40,40 L50,40 L50,50 Z","fillColor":"#006f00","centroid":[45,43]},
 {"id":"anatolia","label":"Anatolia","path":"M60,60 L70,60 L70,70 Z","fillColor":"#050505","centroid":[65,63]}]}
"""#

let miniDoorsExtendedJSON = #"""
{"viewBox":"-10 -10 200 160","coreViewBox":"0 0 100 80","regions":[
 {"id":"nusantara","label":"Nusantara from the extended file","path":"M140,100 L150,100 L150,110 Z","centroid":[145,103]},
 {"id":"far","label":"Far","path":"M120,120 L130,120 L130,130 Z","centroid":[125,123]}]}
"""#

func composeHoldsACoreShapeTheIndexTiersIslamicateBehindTheSwitch() throws {
    let core = try decode(RegionShapes.self, miniDoorsCoreJSON)
    let extended = try decode(RegionShapes.self, miniDoorsExtendedJSON)
    let index = try decode(ReceiverIndex.self, indexJSON)

    // Switch off: nusantara is not on the map. The ordinary shapes are, the one the index does
    // not list among them, each with the fill its data gives it.
    let off = try require(RegionMapRules.compose(core: core, extended: extended, index: index, showExtensions: false))
    try expectEqual(off.regions.map(\.id), ["indus", "unlisted", "anatolia"])
    try expectEqual(off.regions.map(\.isExtension), [false, false, false])
    try expectEqual(off.regions.map(\.fill), [.deep, .deep, .tint])
    try expectEqual(boxValues(off.viewBox), [0, 0, 100, 80])

    // Switch on: it comes back where the core file has it, as an extension in the second green
    // though its data colour is the first. The extended file's shapes follow, and that file's own
    // nusantara, a core id, is skipped for the core file's.
    let on = try require(RegionMapRules.compose(core: core, extended: extended, index: index, showExtensions: true))
    try expectEqual(on.regions.map(\.id), ["indus", "nusantara", "unlisted", "anatolia", "far"])
    try expectEqual(on.regions.map(\.isExtension), [false, true, false, false, true])
    try expectEqual(on.regions.map(\.fill), [.deep, .tint, .deep, .tint, .tint])
    try expectEqual(boxValues(on.viewBox), [-10, -10, 200, 160])
    let nusantara = on.regions[1]
    try expectEqual(nusantara.polygons, [[mp(20, 20), mp(30, 20), mp(30, 30)]], "the core file's shape, not its namesake in the extended file")
    try expectEqual(nusantara.centroid, mp(25, 23))
    try expectEqual(nusantara.label, "Nusantara")
    try expectEqual(nusantara.opensChannels, true)
    try expectEqual(nusantara.live, 2)

    // Switch on with no extended file: the core file's extension is still drawn, in the core frame.
    let alone = try require(RegionMapRules.compose(core: core, extended: nil, index: index, showExtensions: true))
    try expectEqual(alone.regions.map(\.id), ["indus", "nusantara", "unlisted", "anatolia"])
    try expectEqual(alone.regions.map(\.isExtension), [false, true, false, false])
    try expectEqual(boxValues(alone.viewBox), [0, 0, 100, 80])

    // The tier is the index's. The same shapes against an index that tiers nusantara core are all
    // ordinary: shown with the switch off, not extensions, in the fill their data gives.
    let retiered = try decode(ReceiverIndex.self, indexJSON.replacingOccurrences(of: "\"tier\":\"islamicate\"", with: "\"tier\":\"core\""))
    try expectEqual(retiered.regions.first(where: { $0.id == "nusantara" })?.tier, "core", "the replacement did not apply")
    let ordinary = try require(RegionMapRules.compose(core: core, extended: extended, index: retiered, showExtensions: false))
    try expectEqual(ordinary.regions.map(\.id), ["indus", "nusantara", "unlisted", "anatolia"])
    try expectEqual(ordinary.regions.map(\.isExtension), [false, false, false, false])
    try expectEqual(ordinary.regions.map(\.fill), [.deep, .deep, .deep, .tint])
}

struct RealMapInputs {
    let core: RegionShapes
    let extended: RegionShapes
    let index: ReceiverIndex
    let rawCore: [String: Any]
    let rawExtended: [String: Any]
    let rawIndex: [String: Any]
}

/// The three real files, decoded for the app and again as raw JSON, so that expectations can be
/// worked out from the raw side by a route that shares no code with the app's decoding.
func realMapInputs() throws -> RealMapInputs {
    let coreData = try realFile("data/region-shapes.json")
    let extendedData = try realFile("data/region-shapes-extended.json")
    let indexData = try realFile("data/open-frequencies/receiver-index.json")
    func object(_ data: Data) throws -> [String: Any] {
        try require(try JSONSerialization.jsonObject(with: data) as? [String: Any], "not a JSON object")
    }
    let decoder = JSONDecoder()
    return RealMapInputs(core: try decoder.decode(RegionShapes.self, from: coreData),
                         extended: try decoder.decode(RegionShapes.self, from: extendedData),
                         index: try decoder.decode(ReceiverIndex.self, from: indexData),
                         rawCore: try object(coreData), rawExtended: try object(extendedData), rawIndex: try object(indexData))
}

/// The real files write every path as space-separated "M x,y", "L x,y" and "Z" and nothing else,
/// so they can be read by splitting, a route that shares no code with SVGPath.
func polygonsBySplitting(_ d: String) throws -> [[MapPoint]] {
    var polygons: [[MapPoint]] = []
    var open: [MapPoint] = []
    for token in d.split(separator: " ") {
        if token == "Z" {
            polygons.append(open)
            open = []
            continue
        }
        let pair = token.dropFirst().split(separator: ",").compactMap { Double($0) }
        guard token.first == "M" || token.first == "L", pair.count == 2 else {
            throw Failure(description: "the real path data holds a token this test does not read: \(token)")
        }
        if token.first == "M", !open.isEmpty { throw Failure(description: "an M inside an open polygon") }
        open.append(mp(pair[0], pair[1]))
    }
    guard open.isEmpty else { throw Failure(description: "the path does not end in Z") }
    return polygons.filter { $0.count >= 3 }
}

/// The kind and the tier of every region line in the raw receiver index, read without the app's
/// decoder so that expectations can be worked out by a route that shares no code with it.
func rawKindsAndTiers(_ rawIndex: [String: Any]) throws -> (kinds: [String: String], tiers: [String: String]) {
    var kinds: [String: String] = [:], tiers: [String: String] = [:]
    for line in try require(rawIndex["regions"] as? [[String: Any]], "no regions in the index") {
        guard let id = line["id"] as? String else { continue }
        if let kind = line["kind"] as? String { kinds[id] = kind }
        if let tier = line["tier"] as? String { tiers[id] = tier }
    }
    return (kinds, tiers)
}

/// What the receiver index says about each region, recounted from the raw index: a people's
/// region (kind), whether it opens channels (a regionFiles line) and its live count.
func expectIndexSideMatches(_ regions: [MapRegion], rawIndex: [String: Any]) throws {
    let (kinds, _) = try rawKindsAndTiers(rawIndex)
    let rawFiles = try require(rawIndex["regionFiles"] as? [String: String])
    let rawCounts = try require(rawIndex["regionCounts"] as? [String: [String: Any]])
    for region in regions {
        try expectEqual(region.isPeople, kinds[region.id] == "people", region.id)
        try expectEqual(region.opensChannels, rawFiles[region.id] != nil, region.id)
        try expectEqual(region.live, rawCounts[region.id]?["live"] as? Int, region.id)
    }
}

func realRegionMapCoreOnly() throws {
    let real = try realMapInputs()
    let map = try require(RegionMapRules.compose(core: real.core, extended: real.extended, index: real.index, showExtensions: false))
    let (_, tiers) = try rawKindsAndTiers(real.rawIndex)

    // Which regions to expect: the raw file's ids in file order, less the umbrella and less the
    // core shapes the raw index tiers islamicate, which are extensions and not on this map.
    let rawShapes = try require(real.rawCore["regions"] as? [[String: Any]])
    let expectedIds = rawShapes.compactMap { shape -> String? in
        guard let id = shape["id"] as? String, (shape["role"] as? String) != "umbrella", tiers[id] != "islamicate" else { return nil }
        return id
    }
    try expectEqual(map.regions.map(\.id), expectedIds)
    try expectEqual(map.regions.count, 16, "measured 2026-10-05: 19 shapes less the mashriq umbrella and the two islamicate-tier doors")
    try expect(!map.regions.contains { $0.id == "mashriq" }, "the umbrella is drawn by its members")
    // The two Indian doors are core shapes the index tiers islamicate, so they are extensions and
    // stay off the map until the switch is on. Their tier is checked first, so that a re-tiering
    // in the data reads as that and not as a missing region.
    for id in ["hindustan", "dakhan"] {
        try expectEqual(tiers[id], "islamicate", "\(id) is no longer tiered islamicate in the index")
        try expect(!map.regions.contains { $0.id == id }, "\(id) is on the core-only map")
    }
    try expectEqual(boxValues(map.viewBox), [0, 0, 1000, 700])
    try expect(map.regions.allSatisfy { !$0.isExtension }, "an extension in the core-only map")

    try expectIndexSideMatches(map.regions, rawIndex: real.rawIndex)
    for id in ["kurdistan", "pashtunistan", "balochistan", "kashmir"] {
        let region = try require(map.regions.first { $0.id == id }, id)
        try expect(region.isPeople, "\(id) is not a people's region in the index")
    }
    let indus = try require(map.regions.first { $0.id == "indus" })
    try expect(indus.opensChannels, "indus has no shard file")
    try expect((indus.live ?? 0) > 0, "indus has no live channel")
    try expect(!indus.isPeople)

    // Geometry: every region has something to draw and a place inside the frame, and every point
    // is the one the file wrote, checked against a parse that shares no code with SVGPath.
    let shapes = Dictionary(uniqueKeysWithValues: real.core.regions.map { ($0.id, $0) })
    var points = 0, tinted = 0, deep = 0
    for region in map.regions {
        let shape = try require(shapes[region.id], region.id)
        try expect(!region.polygons.isEmpty && region.polygons.allSatisfy { $0.count >= 3 }, "\(region.id): polygons")
        try expect(!region.outline.isEmpty && region.outline.allSatisfy { $0.count >= 3 }, "\(region.id): outline")
        try expect(inside(region.centroid, map.viewBox), "\(region.id): centroid \(region.centroid) is outside the viewBox")
        try expect(region.polygons == (try polygonsBySplitting(shape.path)), "\(region.id): path points differ from the file")
        let refPath = try require(shape.refPath, "\(region.id) has no ref_path")
        try expect(region.outline == (try polygonsBySplitting(refPath)), "\(region.id): ref_path points differ from the file")
        points += region.polygons.reduce(0) { $0 + $1.count } + region.outline.reduce(0) { $0 + $1.count }
        // The two colours the data uses, as DESIGN.md names them.
        if shape.fillColor == "#050505" {
            try expectEqual(region.fill, .tint, region.id)
            tinted += 1
        } else if shape.fillColor == "#006f00" {
            try expectEqual(region.fill, .deep, region.id)
            deep += 1
        }
    }
    try expect(tinted > 0 && deep > 0, "expected both fills in the data: \(tinted) tint, \(deep) deep")
    try expect(map.regions.contains { $0.outline != $0.polygons }, "no region draws a ref_path outline of its own")
    print("      \(map.regions.count) core regions, \(points) points checked against the file, \(tinted) tint and \(deep) deep")
}

func realRegionMapWithExtensions() throws {
    let real = try realMapInputs()
    let coreOnly = try require(RegionMapRules.compose(core: real.core, extended: real.extended, index: real.index, showExtensions: false))
    let map = try require(RegionMapRules.compose(core: real.core, extended: real.extended, index: real.index, showExtensions: true))
    let (_, tiers) = try rawKindsAndTiers(real.rawIndex)

    // From the raw files: the core file's ids in file order less the umbrella, which includes the
    // two doors where the file has them, and then the extended file's ids that are not core ids.
    func ids(_ raw: [String: Any]) throws -> [String] {
        try require(raw["regions"] as? [[String: Any]], "no regions").compactMap { $0["id"] as? String }
    }
    let rawCoreShapes = try require(real.rawCore["regions"] as? [[String: Any]])
    let coreFileIds = rawCoreShapes.filter { ($0["role"] as? String) != "umbrella" }.compactMap { $0["id"] as? String }
    let coreIds = Set(try ids(real.rawCore))
    let extensionIds = try ids(real.rawExtended).filter { !coreIds.contains($0) }
    try expectEqual(map.regions.count, coreFileIds.count + extensionIds.count)
    try expectEqual(map.regions.count, 55, "measured 2026-10-05: 18 core-file shapes, two of them doors, and 37 extended, no id in both")
    // Core file order with the doors where they stand, then the extended file.
    try expectEqual(map.regions.prefix(coreFileIds.count).map(\.id), coreFileIds)
    try expectEqual(map.regions.dropFirst(coreFileIds.count).map(\.id), extensionIds)
    try expectEqual(boxValues(map.viewBox), [-12, -12, 1444, 949.8])

    // In the core file's part, a shape is an extension exactly when the raw index tiers it
    // islamicate, and then it is drawn in the second green.
    for region in map.regions.prefix(coreFileIds.count) {
        let door = tiers[region.id] == "islamicate"
        try expectEqual(region.isExtension, door, "\(region.id): isExtension should follow the index tier")
        if door { try expectEqual(region.fill, .tint, region.id) }
    }
    // The two doors by name: present, extensions, the second green, before the extended file's
    // shapes, at the place the core file gives them, with the core file's own geometry.
    let coreShapes = Dictionary(uniqueKeysWithValues: real.core.regions.map { ($0.id, $0) })
    for id in ["hindustan", "dakhan"] {
        let at = try require(map.regions.firstIndex(where: { $0.id == id }), "\(id) is missing with the extensions on")
        let region = map.regions[at]
        try expect(region.isExtension, "\(id) is not an extension")
        try expectEqual(region.fill, .tint, id)
        try expectEqual(at, try require(coreFileIds.firstIndex(of: id)), "\(id) is not at its core-file position")
        try expect(at < coreFileIds.count, "\(id) comes after the extended file's shapes")
        let shape = try require(coreShapes[id], id)
        try expect(region.polygons == (try polygonsBySplitting(shape.path)), "\(id): path points differ from the file")
        try expect(region.outline == (try polygonsBySplitting(try require(shape.refPath, id))), "\(id): ref_path points differ from the file")
    }
    // The index side for all 55, the extended file's shapes included: some of those are people's
    // regions (crimea, lipka, champa, hausaland), and the recount can only fail on that if one is
    // really there.
    try expectIndexSideMatches(map.regions, rawIndex: real.rawIndex)
    try expect(map.regions.dropFirst(coreFileIds.count).contains { $0.isPeople }, "no extended region is a people's region in the index")
    // Turning the switch off takes exactly the extensions away and changes nothing else.
    let kept = map.regions.filter { !$0.isExtension }
    try expectEqual(coreOnly.regions.map(\.id), kept.map(\.id))
    try expect(coreOnly.regions.map(\.polygons) == kept.map(\.polygons), "the core-only map's shapes differ from the same shapes in the wide map")

    let shapes = Dictionary(uniqueKeysWithValues: real.extended.regions.map { ($0.id, $0) })
    for region in map.regions.dropFirst(coreFileIds.count) {
        let shape = try require(shapes[region.id], region.id)
        try expect(region.isExtension, "\(region.id) is an extension")
        try expectEqual(region.fill, .tint, region.id)
        try expect(!region.polygons.isEmpty && region.polygons.allSatisfy { $0.count >= 3 }, "\(region.id): polygons")
        try expect(region.outline == region.polygons, "\(region.id): no ref_path, so the outline is the polygons")
        try expect(inside(region.centroid, map.viewBox), "\(region.id): centroid \(region.centroid) is outside the viewBox")
        try expect(region.polygons == (try polygonsBySplitting(shape.path)), "\(region.id): path points differ from the file")
    }

    // The switch alone shows the core file's extensions, as it does on the site when the
    // extended file fails to load: with no extended file the doors are drawn in the core frame.
    let missing = try require(RegionMapRules.compose(core: real.core, extended: nil, index: real.index, showExtensions: true))
    try expectEqual(missing.regions.map(\.id), coreFileIds)
    try expectEqual(missing.regions.map(\.isExtension), coreFileIds.map { tiers[$0] == "islamicate" })
    try expectEqual(boxValues(missing.viewBox), [0, 0, 1000, 700])
    // And with the switch off, a missing extended file changes nothing.
    let offAndMissing = try require(RegionMapRules.compose(core: real.core, extended: nil, index: real.index, showExtensions: false))
    try expectEqual(offAndMissing.regions.map(\.id), coreOnly.regions.map(\.id))
    let doors = map.regions.prefix(coreFileIds.count).filter(\.isExtension).count
    print("      \(map.regions.count) regions: \(coreOnly.regions.count) core, \(doors) core-file doors, \(extensionIds.count) extended; every extension tint, all inside the 1444-wide frame")
}

/// The map shows the receiver's own region names, the ones the website's receiver map shows.
func realMapUsesReceiverNames() throws {
    let real = try realMapInputs()
    let map = try require(RegionMapRules.compose(core: real.core, extended: real.extended, index: real.index, showExtensions: true))
    let rawRegions = try require(real.rawIndex["regions"] as? [[String: Any]])
    var names: [String: String] = [:]
    for line in rawRegions { if let id = line["id"] as? String, let label = line["label"] as? String { names[id] = label } }
    var checked = 0
    for region in map.regions {
        if let name = names[region.id], !name.isEmpty { try expectEqual(region.label, name, region.id); checked += 1 }
    }
    try expect(checked >= 40, "only \(checked) regions carried a receiver name")
    let byId = Dictionary(map.regions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    try expectEqual(byId["levant"]?.label, "Al-Sham")
    try expectEqual(byId["arabia"]?.label, "Jazirat al-Arab")
    try expectEqual(byId["horn"]?.label, "Horn")
    print("      \(checked) regions named by the receiver index")
}

func realMapWithoutRegionFilesOpensNothing() throws {
    let real = try realMapInputs()
    // The control: with the real index some regions open channels.
    let opening = try require(RegionMapRules.compose(core: real.core, extended: real.extended, index: real.index, showExtensions: true))
    try expect(opening.regions.contains { $0.opensChannels }, "no region opens channels with the real index")

    // The same index with its shard list emptied.
    var raw = real.rawIndex
    raw["regionFiles"] = [String: String]()
    let bare = try JSONDecoder().decode(ReceiverIndex.self, from: try JSONSerialization.data(withJSONObject: raw))
    try expectEqual(bare.regionFiles.count, 0)
    let map = try require(RegionMapRules.compose(core: real.core, extended: real.extended, index: bare, showExtensions: true))
    try expectEqual(map.regions.count, opening.regions.count)
    try expect(map.regions.allSatisfy { !$0.opensChannels }, "a region opens channels with no regionFiles")
    // opensChannels follows the shard list and nothing else: the live counts are untouched.
    let indus = try require(map.regions.first { $0.id == "indus" })
    try expect((indus.live ?? 0) > 0, "indus lost its live count with the shard list")
}

// MARK: - Pics/Vids

struct PnvFixtureCase: Decodable {
    let row: PnvRow
    let thumb: String?
    let medium: String?
    let poster: String?
    let full: String?
    let tile: String?
    let candidates: [String]
}

struct PnvFixture: Decodable {
    let cases: [PnvFixtureCase]
}

func pnvFixture() throws -> PnvFixture {
    let url = fixtureURL.deletingLastPathComponent().appendingPathComponent("pnv-media-fixture.json")
    return try JSONDecoder().decode(PnvFixture.self, from: try Data(contentsOf: url))
}

func pnvRow(_ json: String) throws -> PnvRow { try decode(PnvRow.self, json) }

func pnvMismatches(_ c: PnvFixtureCase) -> [String] {
    var wrong: [String] = []
    func check(_ name: String, _ got: URL?, _ want: String?) {
        if got?.absoluteString != want { wrong.append("\(c.row.media_key) \(name): got \(got?.absoluteString ?? "nil"), want \(want ?? "nil")") }
    }
    check("thumb", PnvMedia.thumb(c.row), c.thumb)
    check("medium", PnvMedia.medium(c.row), c.medium)
    check("poster", PnvMedia.poster(c.row), c.poster)
    check("full", PnvMedia.full(c.row), c.full)
    check("tile", PnvMedia.tile(c.row), c.tile)
    let candidates = PnvMedia.pictureCandidates(c.row).map(\.absoluteString)
    // The site lists [full, medium, thumb] with blanks dropped; the app also drops repeats.
    var seen = Set<String>()
    let expected = c.candidates.filter { seen.insert($0).inserted }
    if candidates != expected { wrong.append("\(c.row.media_key) candidates: got \(candidates), want \(expected)") }
    return wrong
}

func pnvMediaMatchesTheSitesJS() throws {
    let fx = try pnvFixture()
    var wrong: [String] = []
    for c in fx.cases { wrong += pnvMismatches(c) }
    try expect(wrong.isEmpty, wrong.prefix(5).joined(separator: "; "))
    // The sample has to cover what the site serves: every host, both kinds, rows with no size.
    let combos = Set(fx.cases.map { "\($0.row.media_host ?? "none")/\($0.row.kind)" })
    for want in ["r2/image", "r2/video", "supabase/image", "supabase/video", "ktv/video"] {
        try expect(combos.contains(want), "no \(want) row in the fixture")
    }
    try expect(fx.cases.contains { $0.row.width == nil }, "no row without a size")
    try expect(fx.cases.count >= 40, "only \(fx.cases.count) cases")
    // Rows with no endpoint produce no URL at all, in every form.
    for key in ["edge-empty", "edge-null"] {
        let c = try require(fx.cases.first { $0.row.media_key == key }, key)
        try expect([PnvMedia.thumb(c.row), PnvMedia.medium(c.row), PnvMedia.poster(c.row), PnvMedia.full(c.row), PnvMedia.tile(c.row)].allSatisfy { $0 == nil }, key)
        try expect(PnvMedia.pictureCandidates(c.row).isEmpty, key)
    }
}

func pnvComparatorCanFail() throws {
    let fx = try pnvFixture()
    // The same row filed on another host must disagree with the site's answer for it.
    let r2 = try require(fx.cases.first { $0.row.media_host == "r2" && $0.row.kind == "image" })
    let moved = PnvFixtureCase(
        row: try pnvRow(#"{"media_key":"m","kind":"image","resource_type":"image","media_host":"supabase","resource_endpoint":"\#(r2.row.resource_endpoint ?? "")"}"#),
        thumb: r2.thumb, medium: r2.medium, poster: r2.poster, full: r2.full, tile: r2.tile, candidates: r2.candidates)
    try expect(!pnvMismatches(moved).isEmpty, "a row on the wrong host still matched")
}

func pnvKtvVideosGoThroughTvPlay() throws {
    let ktv = try pnvRow(#"{"media_key":"ktv-a","kind":"video","resource_type":"video","media_host":"ktv","resource_endpoint":"tv-afghanmusic-2022-mp4"}"#)
    let full = try require(PnvMedia.full(ktv))
    try expectEqual(full.absoluteString, "https://qojysegeddztsxdmhjfb.supabase.co/functions/v1/tv-play?id=tv-afghanmusic-2022-mp4")
    // The same route the Transmission player resolves, with the id kept.
    let route = try require(Transmission.route(for: full.absoluteString))
    try expectEqual(route, PlayRoute.tvPlay(full))
    let request = try require(Transmission.request(for: route, accessToken: "T"))
    try expectEqual(request.url, full)
    try expectEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer T")
    try expectEqual(try Transmission.carrier(from: Data(#"{"url":"https://cdn.example/x.m3u8"}"#.utf8), route: route).absoluteString, "https://cdn.example/x.m3u8")
    // Negative: a row that is not ktv is a plain file and needs no session.
    let r2 = try pnvRow(#"{"media_key":"r","kind":"video","resource_type":"video","media_host":"r2","resource_endpoint":"a/media/b/b"}"#)
    let plain = try require(Transmission.route(for: try require(PnvMedia.full(r2)).absoluteString))
    guard case .direct = plain else { throw Failure(description: "an r2 video must be a direct file, got \(plain)") }
    try expectEqual(Transmission.request(for: plain, accessToken: "T"), nil)
}

func pnvRowsDecode() throws {
    let url = fixtureURL.deletingLastPathComponent().appendingPathComponent("pnv-rows-sample.json")
    let rows = try JSONDecoder().decode([PnvRow].self, from: try Data(contentsOf: url))
    try expect(rows.count >= 30, "\(rows.count) rows")
    try expect(rows.contains { $0.aspect == nil } && rows.contains { $0.aspect != nil })
    try expectClose(try require(try pnvRow(#"{"media_key":"a","kind":"image","width":1170,"height":2080}"#).aspect), 1170.0 / 2080.0)
    // A zero or missing size is no shape at all, not a division by zero.
    try expectEqual(try pnvRow(#"{"media_key":"a","kind":"image","width":0,"height":5}"#).aspect, nil)
    try expectEqual(try pnvRow(#"{"media_key":"a","kind":"image","width":null,"height":null}"#).aspect, nil)
    try expectThrowsAny { _ = try pnvRow(#"{"kind":"image"}"#) }
}

func expectThrowsAny(line: Int = #line, _ body: () throws -> Void) throws {
    do { try body() } catch { return }
    throw Failure(description: "line \(line): nothing thrown")
}

func pnvRequests() throws {
    let page = PnvAPI.pageRequest(keys: ["a", "b-c", "d_e"], kind: .video, offset: 120, wantCount: true)
    try expectEqual(page.url?.absoluteString,
        "https://qojysegeddztsxdmhjfb.supabase.co/rest/v1/pnv_media?select=\(PnvAPI.columns)&account_key=in.(a,b-c,d_e)&kind=eq.video&order=feed_rank.asc,corpus.asc&limit=60&offset=120")
    try expectEqual(page.value(forHTTPHeaderField: "Prefer"), "count=exact")
    try expectEqual(page.value(forHTTPHeaderField: "apikey"), KJConfig.anonKey)
    try expectEqual(page.value(forHTTPHeaderField: "Authorization"), "Bearer \(KJConfig.anonKey)")
    // The same columns the site selects.
    try expectEqual(PnvAPI.columns, "media_key,account,account_key,shortcode,child_index,kind,resource_type,media_host,resource_endpoint,width,height,tags,taken_at,corpus,feed_rank,da_id")
    // Negative: no kind, no count asked for, a key that is not plain gets quoted.
    let later = PnvAPI.pageRequest(keys: ["a b", "q\"z"], kind: nil, offset: 60, wantCount: false)
    let text = later.url?.absoluteString ?? ""
    try expect(!text.contains("kind="), text)
    try expectEqual(later.value(forHTTPHeaderField: "Prefer"), nil)
    try expect(text.contains("account_key=in.(%22a%20b%22,%22q%5C%22z%22)"), text)
    let accounts = PnvAPI.accountsRequest()
    try expectEqual(accounts.url?.absoluteString,
        "https://qojysegeddztsxdmhjfb.supabase.co/rest/v1/pnv_accounts?select=slug,handle,url,platform,region,region_token,country,corpus,account_key")
    try expectEqual(accounts.httpMethod ?? "GET", "GET")
    let facets = PnvAPI.facetsRequest()
    try expectEqual(facets.url?.absoluteString, "https://qojysegeddztsxdmhjfb.supabase.co/rest/v1/rpc/pnv_facets")
    try expectEqual(facets.httpMethod, "POST")
    try expectEqual(String(data: facets.httpBody ?? Data(), encoding: .utf8), "{}")
}

func pnvContentRange() throws {
    try expectEqual(PnvAPI.total(fromContentRange: "0-59/99474"), 99474)
    try expectEqual(PnvAPI.total(fromContentRange: "*/0"), 0)
    try expectEqual(PnvAPI.total(fromContentRange: "0-59/*"), nil)
    try expectEqual(PnvAPI.total(fromContentRange: nil), nil)
    try expectEqual(PnvAPI.total(fromContentRange: "garbage"), nil)
}

func pnvAccount(_ key: String, _ token: String?) throws -> PnvAccount {
    let t = token.map { "\"\($0)\"" } ?? "null"
    return try decode(PnvAccount.self, #"{"slug":"\#(key)","account_key":"\#(key)","region_token":\#(t)}"#)
}

func pnvReelSkipsInTheDirectionOfThePress() throws {
    try expectEqual(PnvAPI.reelSkipDelta(lastDelta: 1), 1)
    try expectEqual(PnvAPI.reelSkipDelta(lastDelta: -1), -1)
    try expectEqual(PnvAPI.reelSkipDelta(lastDelta: 0), 1)
}

func pnvAccountKeysFollowTheRosterAndTheFold() throws {
    let roster = [try pnvAccount("a1", "arabia"), try pnvAccount("a2", "egypt-nile"), try pnvAccount("m1", "egypt"),
                  try pnvAccount("i1", "indus"), try pnvAccount("n1", nil)]
    try expectEqual(PnvAPI.accountKeys(roster: roster, region: nil), ["a1", "a2", "m1", "i1", "n1"])
    // Egypt-the-country folds into Mashriq; the token `egypt` is the Maghreb and does not.
    try expectEqual(PnvAPI.accountKeys(roster: roster, region: "arabia"), ["a1", "a2"])
    try expectEqual(PnvAPI.accountKeys(roster: roster, region: "egypt"), ["m1"])
    // Nothing on the roster, or a region nobody is filed under: nothing to ask for.
    try expectEqual(PnvAPI.accountKeys(roster: [], region: nil), nil)
    try expectEqual(PnvAPI.accountKeys(roster: roster, region: "persia"), nil)
    try expectEqual(PnvRegions.accountKeysByRegion(roster).keys.sorted(), ["arabia", "egypt", "indus"])
    try expectEqual(PnvRegions.ordered(["indus", "arabia", "egypt", "zz", "persia"]), ["egypt", "arabia", "persia", "indus", "zz"])
    try expectEqual(["egypt", "arabia", "persia", "khorasan", "indus", "anatolia", "mystery"].map(PnvRegions.label),
                    ["Maghreb", "Mashriq", "Persia", "Khorasan", "Indus", "Anatolia", "mystery"])
}

func pnvSummaryLine() throws {
    let roster = [try pnvAccount("a1", "arabia"), try pnvAccount("a2", "indus"), try pnvAccount("a3", "indus")]
    let facets = try decode(PnvFacets.self, #"{"totals":{"media":99474},"accounts":[{"slug":"a1","media":5},{"slug":"a2","media":0}]}"#)
    // a2 has no media; a3 is not in the counts at all and stays.
    try expectEqual(PnvAPI.summary(roster: roster, facets: facets), "99,474 pictures and videos \u{00B7} 2 accounts \u{00B7} 2 regions")
    // A build held to videos must not state the mixed count of pictures and videos.
    try expectEqual(PnvAPI.summary(roster: roster, facets: facets, withCount: false), "2 accounts \u{00B7} 2 regions")
    try expectEqual(PnvAPI.summary(roster: roster, facets: nil), "3 accounts")
    try expectEqual(PnvAPI.summary(roster: roster, facets: try decode(PnvFacets.self, #"{"accounts":[]}"#)), "3 accounts")
}

func pnvCaptions() throws {
    let dba = try pnvRow(#"{"media_key":"k","kind":"image","corpus":"dba","shortcode":"AbC_1","da_id":null}"#)
    try expectEqual(PnvAPI.captionRequest(for: dba)?.url?.absoluteString,
                    "https://qojysegeddztsxdmhjfb.supabase.co/rest/v1/dba_posts?select=shortcode,caption&shortcode=in.(AbC_1)")
    let da = try pnvRow(#"{"media_key":"da-9","kind":"image","corpus":"digital_archive","da_id":9}"#)
    try expectEqual(PnvAPI.captionRequest(for: da)?.url?.absoluteString,
                    "https://qojysegeddztsxdmhjfb.supabase.co/rest/v1/digital_archive?select=id,description&id=in.(9)")
    // Khajistan TV rows have neither.
    let ktv = try pnvRow(#"{"media_key":"ktv-a","kind":"video","corpus":"khajistan-tv","media_host":"ktv"}"#)
    try expectEqual(PnvAPI.captionRequest(for: ktv), nil)
    try expectEqual(PnvAPI.caption(from: Data(#"[{"shortcode":"x","caption":"Lahore, 1990 https://t.co/abc #lahore  #old\n\nbazaar"}]"#.utf8)), "Lahore, 1990 bazaar")
    try expectEqual(PnvAPI.caption(from: Data(#"[{"id":9,"description":"A shrine."}]"#.utf8)), "A shrine.")
    // Nothing left after the strip, no rows, and not JSON at all are all no caption.
    try expectEqual(PnvAPI.caption(from: Data(##"[{"caption":"#a #b https://x.y"}]"##.utf8)), nil)
    try expectEqual(PnvAPI.caption(from: Data("[]".utf8)), nil)
    try expectEqual(PnvAPI.caption(from: Data("nope".utf8)), nil)
}

func pnvMetaLine() throws {
    let row = try pnvRow(#"{"media_key":"k","kind":"video","width":1170,"height":2080,"taken_at":"2026-08-27T04:29:06+00:00"}"#)
    try expectEqual(PnvAPI.metaLine(for: row, regionToken: "arabia", date: { _ in "Aug 27, 2026" }), "Video \u{00B7} Mashriq \u{00B7} Aug 27, 2026 \u{00B7} 1170\u{00D7}2080")
    let bare = try pnvRow(#"{"media_key":"k","kind":"image"}"#)
    try expectEqual(PnvAPI.metaLine(for: bare, regionToken: nil, date: { _ in "x" }), "Picture")
}

func pnvLayoutPlacesEachRowInTheShortestColumn() throws {
    func r(_ key: String, _ w: Int?, _ h: Int?) throws -> PnvRow {
        let size = (w != nil && h != nil) ? #","width":\#(w!),"height":\#(h!)"# : ""
        return try pnvRow(#"{"media_key":"\#(key)","kind":"image"\#(size)}"#)
    }
    // Heights (h/w + .03): tall 2.03, square 1.03, wide .53, unknown 1.03.
    let rows = [try r("tall", 1, 2), try r("sq", 1, 1), try r("wide", 2, 1), try r("unk", nil, nil), try r("wide2", 2, 1)]
    let cols = PnvLayout.columns(rows, count: 3).map { $0.map(\.media_key) }
    // tall -> 0, sq -> 1, wide -> 2 (0 is 2.03, 1 is 1.03, 2 is 0), unk -> 2 (.53 < 1.03), wide2 -> 2 (1.56 vs 1.03: goes to 1).
    try expectEqual(cols, [["tall"], ["sq", "wide2"], ["wide", "unk"]])
    // Appending never moves a tile already placed.
    let longer = rows + [try r("more", 1, 1), try r("more2", 3, 4)]
    let before = PnvLayout.columns(rows, count: 3)
    let after = PnvLayout.columns(longer, count: 3)
    for k in 0..<3 { try expect(Array(after[k].prefix(before[k].count)) == before[k], "column \(k) moved") }
    try expectEqual(PnvLayout.columns(rows, count: 0).count, 0)
    try expectEqual(PnvLayout.columns([], count: 4).map(\.count), [0, 0, 0, 0])
    try expectEqual(PnvLayout.columns(rows, count: 1).first?.count, 5)
}

func adultNoticeSuppressionRule() throws {
    // The site's three states, plus a confirmed account.
    try expectEqual(AdultNotice.shouldShow(stored: nil, session: nil, confirmed18: false), true)
    try expectEqual(AdultNotice.shouldShow(stored: "dismissed", session: nil, confirmed18: false), false)
    try expectEqual(AdultNotice.shouldShow(stored: nil, session: "ok", confirmed18: false), false)
    try expectEqual(AdultNotice.shouldShow(stored: nil, session: nil, confirmed18: true), false)
    // Negative: any other stored value is not a dismissal.
    try expectEqual(AdultNotice.shouldShow(stored: "ok", session: "dismissed", confirmed18: false), true)
    try expectEqual(AdultNotice.shouldShow(stored: "", session: "", confirmed18: false), true)
    try expectEqual(AdultNotice.key, "kj_adult_notice")
}

func adultNoticeProfileRequest() throws {
    let id = "0b9d1c5e-6f2a-4c53-9a7e-1d2c3b4a5f60"
    let request = try require(PnvAPI.profileRequest(userId: id, accessToken: "TOKEN"))
    try expectEqual(request.url?.absoluteString, "https://qojysegeddztsxdmhjfb.supabase.co/rest/v1/profiles?select=nsfw_age_confirmed&id=eq.\(id)")
    // It is the viewer's own token, with the anon key beside it.
    try expectEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer TOKEN")
    try expectEqual(request.value(forHTTPHeaderField: "apikey"), KJConfig.anonKey)
    // Negative: an id that is not an id adds no filter and sends nothing.
    for bad in ["", "x&select=*", "a b", "1) or (1=1", "ABCDEF"] {
        try expectEqual(PnvAPI.profileRequest(userId: bad, accessToken: "T"), nil, bad)
    }
}

func adultNoticeWordingIsTheSitesOwn() throws {
    let js = String(decoding: try realFile("scripts/kj-adult-notice.js"), as: UTF8.self)
    let start = try require(js.range(of: "<strong>"), "no <strong> in the notice")
    let end = try require(js.range(of: "</p>' +", range: start.upperBound..<js.endIndex), "no </p> in the notice")
    // The copy is JS string fragments joined with +; join them back.
    var text = String(js[start.upperBound..<end.lowerBound])
    text = text.replacingOccurrences(of: "</strong>", with: "|")
    text = text.replacingOccurrences(of: #"'\s*\+\s*'"#, with: "", options: .regularExpression)
    let parts = text.split(separator: "|").map(String.init)
    try expectEqual(parts.count, 2, text)
    try expectEqual(parts[0], AdultNotice.heading)
    try expectEqual(parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "' ")), AdultNotice.body)
    try expect(js.contains("Don\u{2019}t ask again</label>") || js.contains("Don’t ask again"), "checkbox label changed")
    try expect(js.contains("'localStorage'") && js.contains("'dismissed'") && js.contains("var KEY = 'kj_adult_notice'"))
}

// MARK: - Khajistan Radio mixes

func realMixRegister() throws -> MixRegister {
    try JSONDecoder().decode(MixRegister.self, from: try realFile("data/radio/mixtapes.json"))
}

func realMixesDecodeAndAllPlay() throws {
    let data = try realFile("data/radio/mixtapes.json")
    let register = try JSONDecoder().decode(MixRegister.self, from: data)
    let raw = try require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    try expectEqual(register.mixes.count, raw["mix_count"] as? Int, "the register's own count")
    let playable = Mixes.playable(register.mixes)
    try expectEqual(playable.count, register.mixes.count, "every mix in the register plays")
    try expectEqual(playable.map(\.id), register.mixes.map(\.id), "the register's order is kept")
    for mix in playable {
        let url = try require(Mixes.playURL(mix), mix.id)
        try expectEqual(url.scheme, "https")
        try expect(url.pathExtension == "mp3", mix.id)
    }
    // Where the record says a place, the label says it; where it says none, there is none.
    let byID = Dictionary(uniqueKeysWithValues: register.mixes.map { ($0.id, $0) })
    try expectEqual(byID["mix_psychedelistan"]?.place, "Kurdistan")
    try expectEqual(byID["mix_pia"]?.place, "Pakistan")
    try expectEqual(byID["mix_mashriq_maghreb"]?.place, nil)
    try expectEqual(byID["mix_pia"]?.program_block, "Prime Signal")
}

func mixPresentationRules() throws {
    let both = try decode(Mix.self, #"{"id":"a","title":"  ","play_url":"https://x.example/a.mp3","country":"Pakistan","territory":"Punjab","mixed_by":" DJ Z "}"#)
    try expectEqual(both.name, "Khajistan Radio mix")
    try expectEqual(both.place, "Punjab, Pakistan")
    try expectEqual(both.attribution, "A Khajistan Radio mix, mixed by DJ Z and carried by Khajistan.")
    let same = try decode(Mix.self, #"{"id":"a","title":"T","play_url":"https://x.example/a.mp3","country":"Cyprus","territory":"Cyprus"}"#)
    try expectEqual(same.place, "Cyprus")
    try expectEqual(same.name, "T")
    try expectEqual(same.attribution, "A Khajistan Radio mix, made and carried by Khajistan.")
    // Negative: blank strings are no place and no maker.
    let blank = try decode(Mix.self, #"{"id":"a","play_url":"https://x.example/a.mp3","country":" ","territory":"","mixed_by":""}"#)
    try expectEqual(blank.place, nil)
    try expectEqual(blank.attribution, "A Khajistan Radio mix, made and carried by Khajistan.")
}

func mixesRefuseWhatMustNotPlay() throws {
    func mix(_ extra: String) throws -> Mix { try decode(Mix.self, #"{"id":"m",\#(extra)}"#) }
    let good = try mix(#""play_url":"https://qojysegeddztsxdmhjfb.supabase.co/storage/v1/object/public/audio/a.mp3""#)
    let hidden = try mix(#""play_url":"https://x.example/a.mp3","hidden":true"#)
    let notHidden = try mix(#""play_url":"https://x.example/a.mp3","hidden":false"#)
    try expectEqual(Mixes.playable([good, hidden, notHidden]).count, 2)
    for bad in ["http://x.example/a.mp3", "https://localhost/a.mp3", "https://printer.local/a.mp3", "https://10.0.0.5/a.mp3",
                "https://192.168.1.9/a.mp3", "https://172.20.0.1/a.mp3", "https://127.0.0.1/a.mp3", "https://169.254.1.1/a.mp3",
                "https://0.0.0.0/a.mp3", "https://[::1]/a.mp3", "file:///etc/passwd", "not a url", ""] {
        try expectEqual(Mixes.playable([try mix(#""play_url":"\#(bad)""#)]).count, 0, bad)
    }
    // Negative: the public neighbours of the private ranges are fine.
    for ok in ["https://172.32.0.1/a.mp3", "https://172.15.0.1/a.mp3", "https://11.0.0.1/a.mp3", "https://193.168.0.1/a.mp3"] {
        try expectEqual(Mixes.playable([try mix(#""play_url":"\#(ok)""#)]).count, 1, ok)
    }
    try expectEqual(Mixes.registerURL.absoluteString, "https://khajistan-archive.pages.dev/data/radio/mixtapes.json")
}

func mixClockFormat() throws {
    try expectEqual(Mixes.clock(0), "0:00")
    try expectEqual(Mixes.clock(9.9), "0:09")
    try expectEqual(Mixes.clock(75), "1:15")
    try expectEqual(Mixes.clock(3599), "59:59")
    try expectEqual(Mixes.clock(3600), "1:00:00")
    try expectEqual(Mixes.clock(5053), "1:24:13")
    try expectEqual(Mixes.clock(-1), "\u{2014}:\u{2014}")
    try expectEqual(Mixes.clock(.nan), "\u{2014}:\u{2014}")
    try expectEqual(Mixes.clock(.infinity), "\u{2014}:\u{2014}")
}

// MARK: - The dancer: reverence and the beat gate

/// A seeded generator, so a synthetic signal is the same signal on every run.
struct SplitMix {
    var state: UInt64
    mutating func next() -> Double {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        z ^= z >> 31
        return Double(z >> 11) / Double(1 << 53)
    }
    mutating func between(_ a: Double, _ b: Double) -> Double { a + (b - a) * next() }
}

func reverenceFollowsTheSitesRule() throws {
    func reverent(_ name: String?, native: String? = nil, broadcaster: String? = nil,
                  reverent flag: Bool? = nil, visualiser: Bool? = nil) -> Bool {
        Reverence.isReverent(name: name, nativeName: native, broadcaster: broadcaster, reverent: flag, visualiser: visualiser)
    }
    // Positive: the channels' own words.
    for name in ["Saut-ul-Quran", "Quran Radio", "QURAN FM", "Qur'an Kareem", "Holy Koran", "Koranic Studies",
                 "Recitation 24/7", "Radio Tilawat", "Tilawah Channel", "Nida al-Islam", "NIDA ALISLAM"] {
        try expect(reverent(name), "\(name) must be reverent")
    }
    try expect(reverent("Radio 1", native: "إذاعة القرآن الكريم"), "Arabic native name")
    try expect(reverent("Radio 1", native: "قُرْآن"), "Arabic with harakat stripped")
    try expect(reverent("Radio 1", native: "قرـآن"), "Arabic with a tatweel stripped")
    try expect(reverent("Radio 1", broadcaster: "تلاوة"), "the broadcaster field counts")
    try expect(reverent("Radio 1", native: "نداء الإسلام"), "Nida al-Islam in Arabic")
    try expect(reverent("Al-Qur\u{02BE}\u{0101}n Radio"), "a romanised Qur\u{02BE}\u{0101}n with its diacritics")
    // A person's ruling on the record beats the name.
    try expect(reverent("City FM89", reverent: true), "reverent: true")
    try expect(reverent("City FM89", visualiser: false), "visualiser: false")
    // Owner, 2026-11-26: every religious station, not only Quran radio, plays Nature only.
    for name in ["Live Kirtan from Golden Temple", "Radio Islam", "Nida Al Islam", "Naija Gospel Radio",
                 "Suara Masjid Mekarindah", "Naat", "Jumeraat Qawwali", "Jihadi Jams"] {
        try expect(reverent(name), "\(name) must be reverent")
    }
    try expect(reverent("Radio 1", native: "راديو الكتاب المقدس"), "the Bible in Arabic")
    try expect(Reverence.isReverent(name: "Hayat FM 104.7", nativeName: nil, broadcaster: nil, genres: ["faith"]), "faith tag")
    try expect(!Reverence.isReverent(name: "Hayat FM 104.7", nativeName: nil, broadcaster: nil, genres: ["music"]), "music tag")
    // Negative: music, news, places whose names contain the words, and the switches the other way.
    for name in ["FM 101 Lahore", "City FM89", "Punjab Rocks Radio", "Islamabad Station", "Radio Mazandaran",
                 "Radio Mariachi", "Hi Tea"] {
        try expect(!reverent(name), "\(name) must not be reverent")
    }
    try expect(!reverent("City FM89", reverent: false, visualiser: true), "explicit false/true change nothing")
    try expect(!reverent("Radio 1", native: "إذاعة الشرق"), "an Arabic name without the words")
    try expect(!reverent(nil), "no name")
    try expect(!reverent("", native: "", broadcaster: ""), "empty fields")
    // Channel's own fields reach the rule.
    let channel = try decode(Channel.self, """
    {"id":"x","name":"Mehfil","nativeName":null,"mediaType":"radio","streams":[],"broadcaster":"Saut ul Quran Network"}
    """)
    try expect(channel.isReverent, "Channel.isReverent reads the broadcaster")
    let ruled = try decode(Channel.self, """
    {"id":"y","name":"Mehfil","mediaType":"radio","streams":[],"visualiser":false}
    """)
    try expect(ruled.isReverent, "Channel.isReverent reads visualiser:false")
    let plain = try decode(Channel.self, """
    {"id":"z","name":"Mehfil","mediaType":"radio","streams":[]}
    """)
    try expect(!plain.isReverent, "an ordinary channel")
}

/// 20 ms bins of a drum pattern at `binsPerBeat`: a kick on the beat, a hat on the off-beat,
/// a little timing slack and a noise floor.
func drumEnvelope(_ rng: inout SplitMix, bins: Int = 400, binsPerBeat: Int = 25) -> [Double] {
    var e = (0..<bins).map { _ in rng.next() * 0.06 }
    var beat = Int(rng.next() * Double(binsPerBeat))
    while beat < bins {
        let at = beat + Int(rng.between(-1, 2))
        for (k, a) in [1.0, 0.5, 0.2].enumerated() where at + k >= 0 && at + k < bins { e[at + k] += a * rng.between(0.8, 1.0) }
        let hat = at + binsPerBeat / 2
        if hat < bins { e[hat] += rng.between(0.2, 0.4) }
        beat += binsPerBeat
    }
    return e
}

/// 20 ms bins of speech: syllables at irregular spacing and loudness, in phrases with pauses.
func speechEnvelope(_ rng: inout SplitMix, bins: Int = 400) -> [Double] {
    var e = (0..<bins).map { _ in rng.next() * 0.06 }
    var at = Int(rng.next() * 10)
    var left = Int(rng.between(3, 9))
    while at < bins {
        let a = rng.between(0.3, 1.0)
        for (k, shape) in [1.0, 0.7, 0.35].enumerated() where at + k < bins { e[at + k] += a * shape }
        left -= 1
        if left == 0 {
            at += Int(rng.between(15, 46))      // a pause between phrases, 300–900 ms
            left = Int(rng.between(3, 9))
        } else {
            at += Int(rng.between(6, 19))       // the next syllable, 120–360 ms on
        }
    }
    return e
}

func percentile(_ values: [Double], _ p: Double) -> Double {
    let sorted = values.sorted()
    return sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * p))]
}

func beatScoreSeparatesADrumFromAVoice() throws {
    var rng = SplitMix(state: 20261005)
    // The synthetic 500 ms pulse is the case the site says scores high.
    var pulse = [Double](repeating: 0, count: 400)
    for i in stride(from: 3, to: 400, by: 25) { pulse[i] = 1 }
    try expect(BeatTracker.score(pulse) > 0.5, "a 500 ms pulse scored \(BeatTracker.score(pulse))")
    // Distributions, not samples: fifty windows of each.
    var drums: [Double] = [], voices: [Double] = []
    for _ in 0..<50 {
        drums.append(BeatTracker.score(drumEnvelope(&rng, binsPerBeat: Int(rng.between(20, 36)))))
        voices.append(BeatTracker.score(speechEnvelope(&rng)))
    }
    let drumMedian = percentile(drums, 0.5), drumLow = percentile(drums, 0.1), voiceP90 = percentile(voices, 0.9)
    print("    beat score: drum median \(String(format: "%.3f", drumMedian)), p10 \(String(format: "%.3f", drumLow)); voice p90 \(String(format: "%.3f", voiceP90)), max \(String(format: "%.3f", voices.max()!))")
    // The site's measured line: music .19–.28 and above, dialogue never above .17 at p90.
    try expect(drumLow > 0.20, "a steady drum must clear the .20 bar (p10 \(drumLow))")
    try expect(voiceP90 <= 0.17, "a voice must stay under .17 at p90 (got \(voiceP90))")
    // Nothing moving is no beat.
    try expectEqual(BeatTracker.score([Double](repeating: 0.4, count: 400)), 0)
    try expectEqual(BeatTracker.score([]), 0)
}

/// Feeds the tracker a 512-bin spectrum at 60 frames a second for `seconds`, the way kj-scope.js
/// reads an AnalyserNode, and returns the times (ms) at which the gate was open.
func runTracker(_ tracker: inout BeatTracker, seconds: Double, from start: Double = 0, gateOpen: Bool = false,
                level: (Double) -> Double, band: (Double) -> ClosedRange<Int> = { _ in 0...511 },
                noise: Double = 4, rng: inout SplitMix) -> [Double] {
    var open: [Double] = []
    var t = start
    var on = gateOpen
    while t < start + seconds * 1000 {
        let l = level(t), range = band(t)
        let spectrum: [UInt8] = (0..<512).map { i in
            let lift = range.contains(i) ? l * 150 : 0
            return UInt8(max(0, min(255, 40 + lift + rng.next() * noise)))
        }
        tracker.feed(spectrum, at: t)
        on = tracker.grooving(at: t, on: on)
        if on { open.append(t) }
        t += 1000.0 / 60
    }
    return open
}

func beatGateOpensOnADrumAndNotOnAVoice() throws {
    var rng = SplitMix(state: 7)
    // A drum at 120 BPM: a hit every 500 ms that rings for about 80 ms.
    var drum = BeatTracker()
    let kick: (Double) -> Double = { t in exp(-t.truncatingRemainder(dividingBy: 500) / 80) }
    let drumOpen = runTracker(&drum, seconds: 30, level: kick, rng: &rng)
    let firstOpen = try require(drumOpen.first, "the gate never opened on a steady drum")
    print("    drum: gate open at \(String(format: "%.1f", firstOpen / 1000)) s, open \(drumOpen.count) of 1800 frames, period \(String(format: "%.3f", drum.period)) s")
    // The envelope needs four seconds before it is scored; FM 101 Lahore opened in 6 s on the site.
    try expect(firstOpen >= 4000 && firstOpen <= 8000, "opened at \(firstOpen) ms")
    try expect(Double(drumOpen.count) > 0.7 * 1800, "the gate must stay open on the drum")
    try expect(abs(drum.period - 0.5) < 0.05, "the beat clock locks to 500 ms (\(drum.period))")

    // The same drum ends in digital silence: within the 2.5 s recent-onset rule the gate shuts.
    let silenceStart = 30000.0
    // The gate is open as the drum stops (hysteresis keeps it open on a lower groove), and the
    // silence starts from that open state.
    try expect((drumOpen.last ?? 0) >= silenceStart - 100, "the gate was not open as the drum ended")
    let after = runTracker(&drum, seconds: 6, from: silenceStart, gateOpen: true, level: { _ in 0 }, noise: 0, rng: &rng)
    try expect(after.allSatisfy { $0 < silenceStart + 2600 }, "a track that ends must not keep the gate open")

    // Speech: syllables at irregular spacing and loudness, each in its own part of the spectrum.
    var voice = BeatTracker()
    var syllables: [(at: Double, a: Double, band: ClosedRange<Int>)] = []
    var at = 0.0, left = 5
    while at < 60000 {
        let lo = Int(rng.between(8, 200))
        syllables.append((at, rng.between(0.3, 1.0), lo...(lo + Int(rng.between(40, 160)))))
        left -= 1
        if left == 0 { at += rng.between(300, 900); left = Int(rng.between(3, 9)) } else { at += rng.between(120, 360) }
    }
    func syllable(_ t: Double) -> (Double, ClosedRange<Int>) {
        guard let s = syllables.last(where: { $0.at <= t }) else { return (0, 0...0) }
        return (s.a * exp(-(t - s.at) / 70), s.band)
    }
    let voiceOpen = runTracker(&voice, seconds: 60, level: { syllable($0).0 }, band: { syllable($0).1 }, rng: &rng)
    print("    voice: gate open \(voiceOpen.count) of 3600 frames, last score \(String(format: "%.3f", voice.beat)), smoothed \(String(format: "%.3f", voice.groove))")
    try expect(voiceOpen.isEmpty, "a voice opened the gate \(voiceOpen.count) times")

    // A steady noise floor and silence never open it.
    var hiss = BeatTracker()
    try expect(runTracker(&hiss, seconds: 20, level: { _ in 0 }, rng: &rng).isEmpty, "hiss opened the gate")
}

func beatGateHysteresis() throws {
    // .20 to come on, .14 to stay on, and only with an onset in the last 2.5 s.
    var rng = SplitMix(state: 11)
    var tracker = BeatTracker()
    _ = runTracker(&tracker, seconds: 12, level: { t in exp(-t.truncatingRemainder(dividingBy: 500) / 80) }, rng: &rng)
    let now = 12000.0
    try expect(tracker.groove > 0.20, "precondition: the drum scored \(tracker.groove)")
    try expect(tracker.grooving(at: now, on: false) && tracker.grooving(at: now, on: true))
    try expect(!tracker.grooving(at: tracker.lastOnset + 2500, on: true), "an onset 2.5 s old is not recent")
    // A clock that runs backwards is a new signal.
    tracker.feed([UInt8](repeating: 40, count: 512), at: 100)
    try expectEqual(tracker.groove, 0)
    // ...also when only advance(to:) saw the seek, before the next spectrum (CodeRabbit, 2026-12-11).
    var seeked = BeatTracker()
    var rng2 = SplitMix(state: 11)
    _ = runTracker(&seeked, seconds: 12, level: { t in exp(-t.truncatingRemainder(dividingBy: 500) / 80) }, rng: &rng2)
    try expect(seeked.groove > 0.20, "precondition: the drum scored \(seeked.groove)")
    seeked.advance(to: 2000)
    seeked.feed([UInt8](repeating: 40, count: 512), at: 2020)
    try expectEqual(seeked.groove, 0)
}

func dancerStageEntersDancesAndLeaves() throws {
    var rng = SplitMix(state: 3)
    var stage = DancerStage(random: { rng.next() })
    var now = 0.0
    func run(_ ms: Double, grooving: Bool, beat: Double = 0.3, groove: Double = 0.25) -> [DancerStage.Frame] {
        var frames: [DancerStage.Frame] = []
        let end = now + ms
        while now < end {
            frames.append(stage.step(now: now, grooving: { _ in grooving }, beat: beat, groove: groove, count: Int(now / 500)))
            now += 1000.0 / 60
        }
        return frames
    }
    // A voice: he never comes on.
    try expect(run(20000, grooving: false).allSatisfy { $0 == .blank }, "a voice brought him on")
    try expectEqual(stage.name, .off)
    // An ambiguous beat must hold a full second before the entrance.
    let early = run(990, grooving: true)
    try expect(early.allSatisfy { $0 == .blank }, "he came on before the second was up")
    _ = run(40, grooving: true)
    try expectEqual(stage.name, .enter)
    try expect(DancerPieces.enter.contains { $0.0 == stage.kind }, "an entrance from the table")
    _ = run(2000, grooving: true)
    try expectEqual(stage.name, .on)
    let dancing = run(8000, grooving: true)
    try expect(dancing.allSatisfy { if case .dance = $0 { return true } else { return false } }, "he dances once on")
    // Lulls under five seconds keep him on; five seconds of no beat send him off by an exit.
    _ = run(4900, grooving: false)
    try expectEqual(stage.name, .on)
    _ = run(200, grooving: false)
    try expectEqual(stage.name, .leave)
    try expect(DancerPieces.exit.contains { $0.0 == stage.kind }, "an exit from the table")
    _ = run(4300, grooving: false)
    try expectEqual(stage.name, .off)

    // A strong rhythm enters within a quarter second.
    _ = run(300, grooving: true, beat: 0.6, groove: 0.45)
    try expectEqual(stage.name, .enter)

    // The channel goes: he leaves by an exit and is seen off with no signal under him.
    _ = run(3000, grooving: true)
    try expect(stage.leave(now: now), "a dancer on stage is owed an exit")
    var frames = 0
    // Bounded: an exit that never ends fails here rather than hanging the run.
    while stage.stepLeaving(now: now) != .blank, frames < 60 * 30 { now += 1000.0 / 60; frames += 1 }
    try expect(frames < 60 * 30, "the exit never reached blank")
    try expect(frames > 60, "the exit plays out (\(frames) frames)")
    try expect(!stage.leave(now: now), "nothing is owed when he is off")

    // Half a second of ambiguous beat, then one strong frame: the quarter second runs from the
    // strong frame, not from the first ambiguous one (CodeRabbit, 2026-12-11).
    stage.reset()
    _ = run(500, grooving: true)
    _ = run(20, grooving: true, beat: 0.6, groove: 0.45)
    try expectEqual(stage.name, .off)
    _ = run(300, grooving: true, beat: 0.6, groove: 0.45)
    try expectEqual(stage.name, .enter)
}

func dancerMovesFollowTheSite() throws {
    try expectEqual(DancerMoves.all.count, 32)
    try expectEqual(DancerMoves.hold.count, 9)
    try expect(DancerMoves.hold.isSubset(of: Set(DancerMoves.all)), "every held step is a move")
    try expect(!DancerMoves.list(for: .base).contains("Kawliya"), "Kawliya belongs to the long-haired figure")
    try expect(DancerMoves.list(for: .hairy).contains("Kawliya"))
    var rng = SplitMix(state: 99)
    var counts = [String: Int](), current = 0
    let list = DancerMoves.list(for: .base)
    for _ in 0..<22000 {
        let next = DancerMoves.next(in: list, after: current, random: rng.next())
        try expect(next != current, "a move repeated back to back")
        current = next
        counts[list[next], default: 0] += 1
    }
    // Twerk is weighted four to one.
    let twerk = Double(counts["Twerk"] ?? 0), dabke = Double(counts["Dabke"] ?? 1)
    try expect(twerk / dabke > 3 && twerk / dabke < 5, "Twerk \(twerk) against Dabke \(dabke)")
}

// Owner, 2026-11-16: the video steps repeat longer — 16 beats each, every other move 8.
// Walked for BOTH figures: the long-haired one draws from a different list (Kawliya), so the
// held index points at a different name there.
func holdRuns(seed: UInt64) throws -> String {
    var rng = SplitMix(state: seed)
    var stage = DancerStage(random: { rng.next() })
    var now = 0.0, count = 0
    func frame() -> DancerStage.Frame {
        let f = stage.step(now: now, grooving: { _ in true }, beat: 0.6, groove: 0.45, count: count)
        now += 1000.0 / 60
        return f
    }
    // Bounded: a stage stuck before .on fails with the seed rather than hanging the run.
    var entering = 0
    while stage.name != .on, entering < 60 * 30 { _ = frame(); entering += 1 }
    try expect(stage.name == .on, "the dancer never reached .on (seed \(seed), stage \(stage.name))")
    var moves: [String] = []
    for beat in (count + 1)...(count + 1600) {
        count = beat
        guard case .dance(let m) = frame() else { throw Failure(description: "beat \(beat) is not a dance frame (seed \(seed), stage \(stage.name))") }
        moves.append(m)
    }
    // Runs of one move, the first and last cut off by the window.
    var runs: [(String, Int)] = []
    for m in moves { if let last = runs.last, last.0 == m { runs[runs.count - 1].1 += 1 } else { runs.append((m, 1)) } }
    let whole = runs.dropFirst().dropLast()
    try expect(whole.contains { DancerMoves.hold.contains($0.0) }, "no video step came up in 1600 beats (seed \(seed))")
    for (m, n) in whole {
        try expectEqual(n, DancerMoves.hold.contains(m) ? 16 : 8, "\(m), cast \(stage.cast), seed \(seed)")
    }
    return stage.cast
}

func dancerVideoStepsHoldTwoRuns() throws {
    var casts = Set<String>()
    for seed in UInt64(1)...12 { casts.insert(try holdRuns(seed: seed)) }
    try expectEqual(casts, Set(DancerCast.keys), "the hold walked on every figure")
}

// The Swift lists are the site's lists. Tests/Fixtures/dancer-moves.json is MOVES and HOLD as
// scripts/dancer-moves-fixture.mjs read them out of kj-scope.js; it is compared on every run, CI
// included. Where the site is checked out (KJ_ARCHIVE), the fixture is also checked against it,
// so a stale fixture is caught too.
func dancerMovesMatchKjScope() throws {
    struct Fixture: Decodable { let moves: [String]; let hold: [String] }
    let data = try Data(contentsOf: fixtureURL.deletingLastPathComponent().appendingPathComponent("dancer-moves.json"))
    let fixture = try JSONDecoder().decode(Fixture.self, from: data)
    try expectEqual(DancerMoves.all, fixture.moves, "DancerMoves.all against the site's MOVES")
    try expectEqual(DancerMoves.hold, Set(fixture.hold), "DancerMoves.hold against the site's HOLD")

    guard let raw = try? realFile("scripts/kj-scope.js") else { return }   // CI: fixture only
    let js = String(decoding: raw, as: UTF8.self)
    func names(after marker: String, until close: Character) throws -> [String] {
        let start = try require(js.range(of: marker)).upperBound
        let end = try require(js[start...].firstIndex(of: close))
        var out: [String] = [], cur = "", inside = false
        for ch in js[start..<end] {
            if ch == "\"" { if inside { out.append(cur); cur = "" }; inside.toggle() } else if inside { cur.append(ch) }
        }
        return out
    }
    try expectEqual(try names(after: "var MOVES = [", until: "]"), fixture.moves, "dancer-moves.json is stale: rerun dancer-moves-fixture.mjs")
    try expectEqual(Set(try names(after: "var HOLD = {", until: "}")), Set(fixture.hold), "dancer-moves.json is stale: rerun dancer-moves-fixture.mjs")
}

// Hands on hips by number: the elbow goes OUT and the forearm comes back DOWN and IN to the hip.
// The first version bent the forearm up; this is the check that would have caught it.
func dancerHandsOnHipsPose() throws {
    for side in [-1.0, 1.0] {
        for p in stride(from: 0.0, to: 2 * Double.pi, by: 0.5) {
            let o = pose("Hands on hips", p, side, 0, 0, 0, 0)
            let fore = o.arm + o.fore
            try expect(cos(o.arm) * side > 0, "elbow out, side \(side)")
            try expect(cos(fore) * side < 0 && sin(fore) > 0, "forearm down and in, side \(side), got \(fore)")
        }
    }
}

// MARK: - Runner

// MARK: - The Screening Room (vod.json, as open-frequencies.js reads it)

func vodFixture() throws -> (catalogue: FilmCatalogue, raw: [[String: Any]]) {
    let data = try Data(contentsOf: fixtureURL.deletingLastPathComponent().appendingPathComponent("vod-fixture.json"))
    let raw = try require((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["films"] as? [[String: Any]])
    return (try JSONDecoder().decode(FilmCatalogue.self, from: data), raw)
}

func film(_ json: String) throws -> Film { try decode(Film.self, json) }

func vodFixtureDecodes() throws {
    let (catalogue, raw) = try vodFixture()
    try expectEqual(catalogue.films.count, raw.count)
    try expectEqual(catalogue.films.count, 32)
    let offered = Films.offered(catalogue.films)
    try expectEqual(offered.map(\.handle), raw.compactMap { $0["handle"] as? String }, "every film offered, in the file's order")
    // 30 carry a preview clip, as the site's filmChannel() comment says; every one builds a URL.
    try expectEqual(offered.filter { Films.previewURL($0) != nil }.count, raw.filter { ($0["preview_uid"] as? String)?.isEmpty == false }.count)
    try expectEqual(offered.filter { Films.previewURL($0) != nil }.count, 30)
    for f in offered {
        let preview = Films.previewURL(f)
        if let preview { try expect(preview.absoluteString.hasPrefix("https://\(KJConfig.streamHost)/") && preview.absoluteString.hasSuffix("/manifest/video.m3u8"), f.handle) }
        try expect(Films.posterURL(f, origin: KJConfig.site) != nil, "poster \(f.handle)")
        // The full film's own id is never something the app can reach.
        if let uid = raw.first(where: { $0["handle"] as? String == f.handle })?["stream_uid"] as? String, !uid.isEmpty {
            try expect(preview?.absoluteString.contains(uid) != true, "preview is not the full film \(f.handle)")
        }
    }
    let byHandle = Dictionary(uniqueKeysWithValues: offered.map { ($0.handle, $0) })
    let showgirls = try require(byHandle["showgirls-of-pakistan-2021-khajistan"])
    try expectEqual(Films.displayTitle(showgirls), "Showgirls of Pakistan (2021)", "the year is not printed twice")
    try expectEqual(Films.detail(showgirls), "105 minutes \u{00B7} Pakistan")
    try expectEqual(Films.detail(try require(byHandle["jism-2006-khajistan"])), "121 minutes \u{00B7} Urdu \u{00B7} Pakistan")
    try expectEqual(Films.posterURL(showgirls, origin: KJConfig.site)?.absoluteString,
                    "https://khajistan-archive.pages.dev/assets/film-vault/showgirls-of-pakistan-2021-khajistan.png")
    // A handle in Persian script is percent-encoded the way encodeURIComponent encodes it.
    let persian = try require(byHandle["nirt-شبکه-صفر"])
    try expectEqual(Films.pageURL(persian).absoluteString,
                    "https://khajistan-archive.pages.dev/film/nirt-%D8%B4%D8%A8%DA%A9%D9%87-%D8%B5%D9%81%D8%B1")
    try expectEqual(Films.pageURL(showgirls).absoluteString, "https://khajistan-archive.pages.dev/film/showgirls-of-pakistan-2021-khajistan")
}

func vodLanguagesTakeEitherShape() throws {
    try expectEqual(try film(#"{"handle":"a","title":"A","languages":["Urdu","Punjabi"]}"#).languages?.text, "Urdu, Punjabi")
    try expectEqual(try film(#"{"handle":"a","title":"A","languages":"Pashto"}"#).languages?.text, "Pashto")
    try expectEqual(try film(#"{"handle":"a","title":"A"}"#).languages, nil)
    try expectEqual(Films.offered([try film(#"{"handle":"","title":"A"}"#), try film(#"{"handle":"b"}"#), try film(#"{"handle":"c","title":""}"#)]).count, 0,
                    "no handle or no title is not offered")
}

/// marqueeOffer(): rent first, then the licence, else nothing; the figure is the record's own.
func vodOfferLine() throws {
    let rent = "Rent $6 \u{00B7} 48 hours to finish"
    try expectEqual(Films.offer(try film(#"{"handle":"a","title":"A","rent":6}"#)), rent)
    try expectEqual(Films.offer(try film(#"{"handle":"a","title":"A","rent":6,"licence_price":1200}"#)), rent, "rent outranks the licence")
    try expectEqual(Films.offer(try film(#"{"handle":"a","title":"A","rent":6,"buy":20}"#)), rent, "the line quotes the rent, never the purchase")
    try expectEqual(Films.offer(try film(#"{"handle":"a","title":"A","licence_price":1200}"#)), "Institutional licence \u{00B7} by inquiry on the film's page")
    try expectEqual(Films.offer(try film(#"{"handle":"a","title":"A","rent":7.5}"#)), "Rent $7.5 \u{00B7} 48 hours to finish", "no price constant: the record's figure")
    try expectEqual(Films.offer(try film(#"{"handle":"a","title":"A","rent":0}"#)), "Rent $0 \u{00B7} 48 hours to finish", "0 is a value, as rent != null is in JS")
    // Negative cases: nothing to quote is no line, a purchase alone is no line, null is absence.
    try expectEqual(Films.offer(try film(#"{"handle":"a","title":"A"}"#)), nil)
    try expectEqual(Films.offer(try film(#"{"handle":"a","title":"A","buy":20}"#)), nil)
    try expectEqual(Films.offer(try film(#"{"handle":"a","title":"A","rent":null,"licence_price":null}"#)), nil)
    // Over the real catalogue as of 2026-10-05, when the owner took the films off sale (archive
    // 260568a92: every rent and buy cleared): no rent line anywhere, the 24 licensed titles carry
    // the licence line, and the 8 retail titles carry none, as marqueeOffer() gives them none.
    let offers = Films.offered(try vodFixture().catalogue.films).map(Films.offer)
    try expectEqual(offers.filter { $0 == rent }.count, 0)
    try expectEqual(offers.filter { $0?.hasPrefix("Institutional licence") == true }.count, 24)
    try expectEqual(offers.filter { $0 == nil }.count, 8)
}

let receiverRegionIDs: Set<String> = ["indus", "parsistan", "khorasan", "arabia", "levant", "maghreb", "qafqaz", "anatolia", "egypt-nile"]

/// broadcastRegionFor() on a film's region: a receiver id passes, a site key maps, none is nowhere.
func vodRegionFiling() throws {
    try expectEqual(Films.filedRegion("indus", known: receiverRegionIDs), "indus")
    try expectEqual(Films.filedRegion("parsistan", known: receiverRegionIDs), "parsistan")
    try expectEqual(Films.filedRegion("persia", known: receiverRegionIDs), "parsistan", "the site key persia is the receiver's parsistan")
    try expectEqual(Films.filedRegion(" Persia ", known: receiverRegionIDs), "parsistan")
    try expectEqual(Films.filedRegion("mashriq", known: receiverRegionIDs), "arabia")
    try expectEqual(Films.filedRegion("egypt", known: receiverRegionIDs), "maghreb")
    try expectEqual(Films.filedRegion("caucasus", known: receiverRegionIDs), "qafqaz")
    try expectEqual(Films.filedRegion("egypt-nile", known: receiverRegionIDs), "egypt-nile", "a registry id is never re-mapped")
    try expectEqual(Films.filedRegion(nil, known: receiverRegionIDs), nil)
    try expectEqual(Films.filedRegion("", known: receiverRegionIDs), nil)
    // Over the real catalogue: Indus 11, Persia 19 (eleven "persia", eight "parsistan"), two unfiled.
    let films = Films.offered(try vodFixture().catalogue.films)
    var tally: [String: Int] = [:]
    for f in films { tally[Films.filedRegion(f.region, known: receiverRegionIDs) ?? "(none)", default: 0] += 1 }
    try expectEqual(tally, ["indus": 11, "parsistan": 19, "(none)": 2])
    try expect(films.filter { Films.filedRegion($0.region, known: receiverRegionIDs) == nil }.allSatisfy { $0.handle.hasPrefix("spasial-") },
               "the two unfiled are the Spasial programmes")
}

/// App Store submissions leave the Spasial Program tapes out; Friends and device builds keep them.
func vodStoreCatalogHidesSpasial() throws {
    let catalogue = try vodFixture().catalogue.films
    let spasial = [
        "spasial-program-narrow-corridor-pashto-punjabi",
        "spasial-program-living-room-television-program",
    ]
    let full = Films.offered(catalogue)
    try expectEqual(full.count, 32)
    try expect(spasial.allSatisfy { handle in full.contains { $0.handle == handle } },
               "the fixture still carries both Spasial tapes")
    let tape2 = try require(full.first { $0.handle == spasial[0] })
    try expectEqual(tape2.module, "spasial")
    try expectEqual(tape2.content_advisory, "Explicit sexual content. Adults only.")
    let tape1 = try require(full.first { $0.handle == spasial[1] })
    try expectEqual(tape1.module, "spasial")
    try expect(tape1.content_advisory?.contains("sexual imagery") == true)

    try expect(Films.hidesAdults(appStore: true, friends: false), "an App Store submission hides adults-only films")
    try expect(!Films.hidesAdults(appStore: true, friends: true), "the Friends archive keeps the full catalogue")
    try expect(!Films.hidesAdults(appStore: false, friends: false), "a device or debug build keeps the full catalogue")
    try expect(!Films.hidesAdults(appStore: false, friends: true), "Friends without the store flag still keeps the full catalogue")

    let store = Films.offered(catalogue, hidingAdults: Films.hidesAdults(appStore: true, friends: false))
    try expectEqual(store.count, 30)
    try expect(spasial.allSatisfy { handle in !store.contains { $0.handle == handle } },
               "the App Store catalogue leaves both Spasial tapes out")
    try expect(store.contains { $0.handle == "showgirls-of-pakistan-2021-khajistan" })
    try expect(store.contains { $0.handle == "jism-2006-khajistan" })
    try expect(store.contains { $0.handle == "filmfarsi-trailers-vol-1-khajistan" })
    try expectEqual(store.map(\.handle), full.filter { !spasial.contains($0.handle) }.map(\.handle),
                    "every other film stays, in the file's order")

    for friendsOrDevice in [
        Films.hidesAdults(appStore: true, friends: true),
        Films.hidesAdults(appStore: false, friends: false),
        Films.hidesAdults(appStore: false, friends: true),
    ] {
        let kept = Films.offered(catalogue, hidingAdults: friendsOrDevice)
        try expectEqual(kept.map(\.handle), full.map(\.handle), "Friends and device builds do not filter the Spasial tapes")
    }

    // A later adults-only advisory is held even without the spasial module; a mature-themes
    // line on an ordinary film is not, so archival cinema is not swept out with the tapes.
    let explicit = try film(#"{"handle":"later-explicit","title":"Later Explicit","content_advisory":"Explicit sexual content. Adults only."}"#)
    try expect(Films.heldFromAppStore(explicit))
    let mature = try film(#"{"handle":"jism-2006-khajistan","title":"Jism (2006)","content_advisory":"Contains mature themes."}"#)
    try expect(!Films.heldFromAppStore(mature), "mature themes alone do not hold a film")
    try expect(!Films.heldFromAppStore(try require(full.first { $0.handle == "jism-2006-khajistan" })))
}

/// requestFilmToken(): POST {"film_handle"} with the session, and what the answer means.
func vodTokenRequestAndAnswer() throws {
    let request = Films.tokenRequest(handle: "nirt-bonbast", accessToken: "tok")
    try expectEqual(request.url?.absoluteString, "https://qojysegeddztsxdmhjfb.supabase.co/functions/v1/vod-token")
    try expectEqual(request.httpMethod, "POST")
    try expectEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
    try expectEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
    try expectEqual(request.cachePolicy, .reloadIgnoringLocalAndRemoteCacheData)
    let body = try require(try JSONSerialization.jsonObject(with: try require(request.httpBody)) as? [String: String])
    try expectEqual(body, ["film_handle": "nirt-bonbast"])

    try expectEqual(Films.access(status: 200, body: Data(#"{"token":"a.b-c_d","kind":"rent","expires_at":"2026-10-07T10:00:00Z"}"#.utf8)),
                    .granted(token: "a.b-c_d", kind: "rent", expiresAt: "2026-10-07T10:00:00Z"))
    try expectEqual(Films.access(status: 200, body: Data(#"{"kind":"rent"}"#.utf8)), .refused(status: 409), "2xx without a token is 409")
    try expectEqual(Films.access(status: 200, body: Data("not json".utf8)), .refused(status: 409))
    try expectEqual(Films.access(status: 403, body: Data(#"{"token":"x"}"#.utf8)), .refused(status: 403), "a token on a refusal is not used")
    try expectEqual(Films.access(status: 401, body: Data()), .refused(status: 401))
    try expectEqual(Films.fullFilmURL(token: "a.b-c_d")?.absoluteString,
                    "https://\(KJConfig.streamHost)/a.b-c_d/manifest/video.m3u8")
    try expectEqual(Films.fullFilmURL(token: "a/b?c")?.absoluteString,
                    "https://\(KJConfig.streamHost)/a%2Fb%3Fc/manifest/video.m3u8", "a token cannot leave its path segment")
}

/// denyText(): the site's words, by status and by what a SKU can actually charge.
func vodDenyText() throws {
    let rentable = try film(#"{"handle":"a","title":"A","rent":6,"licence_price":1200}"#)
    try expectEqual(Films.denyText(try film(#"{"handle":"a","title":"A","rent":3}"#), status: 403), "This film is not on your Khajistan account yet. Rent it at screening.khajistan.com, then press Watch the full film again.", "the $3 films rent too")
    try expectEqual(Films.denyText(rentable, status: 401), "Sign in to the Khajistan account that holds this film, then press Watch the full film again.")
    try expectEqual(Films.denyText(rentable, status: 403), "This film is not on your Khajistan account yet. Rent it at screening.khajistan.com, then press Watch the full film again.")
    let buyOnly = try film(#"{"handle":"a","title":"A","rent":7,"buy":20}"#)
    try expectEqual(Films.denyText(buyOnly, status: 403), "This film is not on your Khajistan account yet. Buy it at screening.khajistan.com, then press Watch the full film again.",
                    "a rent with no SKU at its price does not say rent")
    let licensed = try film(#"{"handle":"a","title":"A","licence_price":1200}"#)
    try expectEqual(Films.denyText(licensed, status: 403), "This film is licensed rather than sold. Screening and institutional terms are by inquiry.")
    try expectEqual(Films.denyText(try film(#"{"handle":"a","title":"A","buy":99}"#), status: 403), "This film is not on your Khajistan account yet.")
    for status in [0, 400, 409, 500, 503] {
        try expectEqual(Films.denyText(rentable, status: status), Films.faultText, "status \(status) is ours")
    }
    try expect(Films.faultText.hasSuffix("write to info@khajistan.com"))
}

/// The SKU table is a copy of the site's VARIANTS; this fails when the two disagree.
func vodVariantsMatchTheSite() throws {
    let js = String(decoding: try realFile("scripts/open-frequencies.js"), as: UTF8.self)
    let start = try require(js.range(of: "var VARIANTS = {"), "VARIANTS in open-frequencies.js")
    let block = String(js[start.upperBound...].prefix { $0 != ";" })
    func parse(_ kind: String) throws -> [Int: String] {
        let line = try require(block.components(separatedBy: "\n").first { $0.trimmingCharacters(in: .whitespaces).hasPrefix(kind + ":") }, kind)
        var out: [Int: String] = [:]
        let body = line[try require(line.firstIndex(of: "{"))...].components(separatedBy: "//")[0]
        for pair in body.split(whereSeparator: { $0 == "," || $0 == "{" || $0 == "}" }) {
            if pair.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            let parts = pair.split(separator: ":")
            // An entry this parser cannot read (a quoted key, say) fails here, never skipped.
            guard parts.count == 2, let price = Int(parts[0].trimmingCharacters(in: .whitespaces)) else {
                throw Failure(description: "unreadable \(kind) entry in VARIANTS: \(pair)")
            }
            out[price] = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: " \"/")).components(separatedBy: "\"").first
        }
        return out
    }
    try expectEqual(try parse("rent"), try require(Films.variants["rent"]))
    try expectEqual(try parse("buy"), try require(Films.variants["buy"]))
    // The comparator can fail: a table with one price moved does not match.
    try expect(try parse("rent") != [7: "50071506125014"])
    try expectEqual(Films.variant("rent", 6), "50071506125014")
    try expectEqual(Films.variant("rent", 6.5), nil)
    try expectEqual(Films.variant("buy", nil), nil)
    try expectEqual(Films.variant("rent", 1e20), nil)   // a price no Int holds is no SKU, not a trap
}

func vodAccessLine() throws {
    let utc = try require(TimeZone(identifier: "UTC"))
    try expectEqual(Films.accessLine(kind: "staff", expiresAt: nil), "Staff access")
    try expectEqual(Films.accessLine(kind: "subscription", expiresAt: "2027-01-01T00:00:00Z"), "All Access annual")
    try expectEqual(Films.accessLine(kind: "rent", expiresAt: "2026-10-07T15:00:00Z", timeZone: utc), "Rented \u{00B7} until Oct 7, 3:00 PM")
    try expectEqual(Films.accessLine(kind: "rent", expiresAt: "2026-10-07T15:04:05.123+00:00", timeZone: utc), "Rented \u{00B7} until Oct 7, 3:04 PM")
    try expectEqual(Films.accessLine(kind: "residency", expiresAt: "2026-11-01T09:30:00Z", timeZone: utc), "Yours until Nov 1, 9:30 AM")
    try expectEqual(Films.accessLine(kind: "rent", expiresAt: "not a date"), "Rented")
    try expectEqual(Films.accessLine(kind: "buy", expiresAt: nil), "Bought \u{2014} yours to keep")
    try expectEqual(Films.accessLine(kind: nil, expiresAt: nil), "On your Khajistan account")
}

func vodPathsRefuseOtherHosts() throws {
    try expectEqual(Films.posterURL(try film(#"{"handle":"a","title":"A","poster":"//evil.example/x.png"}"#), origin: KJConfig.site), nil)
    try expectEqual(Films.posterURL(try film(#"{"handle":"a","title":"A","poster":"https://evil.example/x.png"}"#), origin: KJConfig.site), nil)
    try expectEqual(Films.posterURL(try film(#"{"handle":"a","title":"A","poster":"/assets/film-vault/nirt-شبکه-صفر.jpg"}"#), origin: KJConfig.site)?.absoluteString,
                    "https://khajistan-archive.pages.dev/assets/film-vault/nirt-%D8%B4%D8%A8%DA%A9%D9%87-%D8%B5%D9%81%D8%B1.jpg")
    try expectEqual(Films.previewURL(try film(#"{"handle":"a","title":"A","preview_uid":"../x"}"#)), nil, "a preview id is one path segment")
    try expectEqual(Films.previewURL(try film(#"{"handle":"a","title":"A","preview_uid":""}"#)), nil)
    try expectEqual(Films.catalogueURL(origin: KJConfig.site).absoluteString, "https://khajistan-archive.pages.dev/data/khajistan-tv/vod.json")
}

// MARK: - Subtitles: WebVTT

func vttParsesCues() throws {
    let file = "\u{FEFF}WEBVTT - prepared\r\nKind: captions\r\n\r\nNOTE this block is a comment\r\nover two lines\r\n\r\nSTYLE\r\n::cue { color: red }\r\n\r\n"
        + "cue-2\r\n00:01:02.500 --> 00:01:04.000 line:85% align:center\r\n<i>Second</i> &amp; <c.loud>last</c>\r\nof two lines\r\n\r\n"
        + "00:01.000 --> 00:02.250\r\n<v Narrator>First &lt;one&gt;\r\n\r\n"
        + "01:00:00.000 --> 01:00:01.000\rمرحبا\r"
    let cues = try require(WebVTT.parse(file))
    try expectEqual(cues.count, 3)
    try expectEqual(cues[0], SubtitleCue(start: 1, end: 2.25, text: "First <one>"))
    try expectEqual(cues[1], SubtitleCue(start: 62.5, end: 64, text: "Second & last\nof two lines"))
    try expectEqual(cues[2], SubtitleCue(start: 3600, end: 3601, text: "مرحبا"))
    try expectEqual(WebVTT.parse("WEBVTT")?.count, 0)
    try expectEqual(WebVTT.parse("WEBVTT\tfile\n\n00:00.000 --> 00:01.000\nx")?.count, 1)
}

func vttRefusesWhatIsNotAFile() throws {
    try expect(WebVTT.parse("") == nil)
    try expect(WebVTT.parse("WEBVTTX\n\n00:00.000 --> 00:01.000\nx") == nil, "a signature must end at a space or the line")
    try expect(WebVTT.parse("1\n00:00:00,000 --> 00:00:01,000\nan SRT file") == nil)
    try expect(WebVTT.parse("<html>Unauthorized</html>") == nil, "a gate page is not a subtitle file")
}

func vttSkipsMalformedCues() throws {
    let file = """
    WEBVTT

    00:00:1.000 --> 00:00:02.000
    one-digit seconds

    00:00:60.000 --> 00:01:01.000
    sixty seconds

    00:00.00 --> 00:01.000
    two-digit fraction

    0:00:01.000 --> 0:00:02.000
    one-digit hours

    00:05.000 --> 00:04.000
    ends before it starts

    00:05.000 00:06.000
    no arrow

    00:07.000 --> 00:08.000

    a
    b
    00:09.000 --> 00:10.000
    timing on the third line

    00:11.000 --> 00:12.000
    the one good cue
    """
    let cues = try require(WebVTT.parse(file))
    try expectEqual(cues.map(\.text), ["the one good cue"])
    for bad in ["", "1.000", "00:00:00", "00:00:00.0000", "aa:bb.ccc", "00:+1.000", "00:00.+12", "-1:00.000"] {
        try expect(WebVTT.timestamp(bad) == nil, bad)
    }
    try expectEqual(WebVTT.timestamp("123:04:05.006"), 123 * 3600 + 245.006)
    try expect(WebVTT.timestamp("3000000000000000:00:00.000") != nil, "a huge hours field parses, no trap")
}

func vttTextAtTime() throws {
    let cues = [SubtitleCue(start: 1, end: 3, text: "a"), SubtitleCue(start: 2, end: 4, text: "b\nc")]
    try expect(WebVTT.text(at: 0.999, in: cues) == nil)
    try expectEqual(WebVTT.text(at: 1, in: cues), "a")
    try expectEqual(WebVTT.text(at: 2.5, in: cues), "a\nb\nc")
    try expectEqual(WebVTT.text(at: 3, in: cues), "b\nc", "an end time is exclusive")
    try expect(WebVTT.text(at: 4, in: cues) == nil)
}

/// Every prepared file on the site parses, and the cue count matches the file's own timing lines,
/// counted by a different route than the parser's.
func vttRealFilesParse() throws {
    let directory = repoRoot.appendingPathComponent("assets/tv-subtitles")
    guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path), !names.isEmpty else {
        throw Skip(reason: "assets/tv-subtitles is not in this checkout")
    }
    // A timing line the format allows: minutes and seconds 00-59, three-digit fraction. Five site
    // files carry "00:26:60.000" (the writer rounds 59.9996 s up); a browser drops that cue, and so
    // does the parser. They are listed, not counted (2026-12-11).
    let valid = "([0-9]{2,}:)?[0-5][0-9]:[0-5][0-9]\\.[0-9]{3}"
    let timing = try NSRegularExpression(pattern: "^\(valid) --> \(valid)( |$)")
    var total = 0, refused: [String] = []
    for name in names.sorted() where name.hasSuffix(".vtt") {
        let text = try String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8)
        let cues = try require(WebVTT.parse(text), name)
        let lines = text.components(separatedBy: "\n").filter { $0.contains(" --> ") }
        let good = lines.filter { timing.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }
        refused += lines.filter { !good.contains($0) }.map { "\(name): \($0)" }
        try expectEqual(cues.count, good.count, name)
        try expect(cues.allSatisfy { $0.end > $0.start && !$0.text.isEmpty }, name)
        total += cues.count
    }
    if !refused.isEmpty { print("      \(refused.count) timing line(s) the format refuses:\n        " + refused.joined(separator: "\n        ")) }
    try expect(refused.count < 20, "\(refused.count) refused timing lines")
    try expect(total > 1000, "\(total) cues")
}

func programmeCarriesSubtitleURL() throws {
    let programme = try decode(Programming.Programme.self, #"{"id":"tv-1","title":"t","subtitle_url":"/assets/tv-subtitles/tv-1.en.vtt"}"#)
    try expectEqual(programme.subtitle_url, "/assets/tv-subtitles/tv-1.en.vtt")
    try expect(try decode(Programming.Programme.self, #"{"id":"tv-2","title":"t"}"#).subtitle_url == nil)
}

// MARK: - Subtitles: the plate and the direction

/// The three plates against the site's own stylesheet, read from the checkout.
func captionPlateMatchesTheSite() throws {
    let css = String(decoding: try realFile("styles/kj-captions.css"), as: UTF8.self)
    for skin in Skin.allCases {
        let marker = ".captions-audio-line[data-kj-caption-skin=\"\(skin.rawValue)\"] > span{"
        let rule = try require(css.components(separatedBy: marker).dropFirst().first?.components(separatedBy: "}").first, skin.rawValue)
        /// "#000" and "#F3FB04" alike, as a 24-bit value.
        func hex(_ property: String) throws -> UInt32? {
            let found = try require(rule.range(of: "(?<![-a-z])\(property):#[0-9A-Fa-f]{3,6}(?![0-9A-Fa-f])", options: .regularExpression), "\(skin) \(property) is an opaque 3- or 6-digit colour")
            var digits = String(rule[found].split(separator: "#")[1])
            if digits.count == 3 { digits = digits.map { "\($0)\($0)" }.joined() }
            return UInt32(digits, radix: 16)
        }
        try expectEqual(try hex("color"), skin.captionTextHex, "\(skin) text")
        try expectEqual(try hex("background-color"), skin.captionPlateHex, "\(skin) plate")
    }
}

func captionDirection() throws {
    for rtl in ["یہ اردو ہے", "این فارسی است.", "هذا عربي", "זה עברית", "«123» مرحبا", "ڈرامہ"] {
        try expect(CaptionText.isRightToLeft(rtl), rtl)
    }
    for ltr in ["English line.", "123 456", "", "— Hello مرحبا", "Привет"] {
        try expect(!CaptionText.isRightToLeft(ltr), ltr)
    }
    try expectEqual(CaptionText.lines("a\n\nb"), ["a", "b"])
}

// MARK: - Subtitles: a film's tracks

func filmSubtitleChoice() throws {
    try expectEqual(SubtitleChoice.distinct(["en", "en-forced", "fa-IR", "", "UR"]), ["en", "fa", "ur"])
    try expect(SubtitleChoice.desired(available: ["en", "fa"], stored: "off", preferred: ["en"]) == nil, "off is remembered")
    try expectEqual(SubtitleChoice.desired(available: ["en", "fa"], stored: "fa", preferred: ["en-US"]), "fa")
    try expectEqual(SubtitleChoice.desired(available: ["en", "fa"], stored: "de", preferred: ["fa-IR", "en"]), "fa")
    try expectEqual(SubtitleChoice.desired(available: ["en", "fa"], stored: nil, preferred: ["de"]), "en")
    try expect(SubtitleChoice.desired(available: ["fa", "ur"], stored: nil, preferred: ["de"]) == nil, "nothing else is guessed")
    try expect(SubtitleChoice.desired(available: [], stored: "en", preferred: ["en"]) == nil)
    // A choice stays with its film: Persian picked on one film is not read for another.
    let iranian = SubtitleChoice.filmKey("gav-1969"), razia = SubtitleChoice.filmKey("razia-phas-gayi-ghundon-main-2015-khajistan")
    try expect(iranian != razia, "each film keeps its own choice")
    try expect(iranian != SubtitleChoice.storeKey && razia != SubtitleChoice.storeKey, "the old shared choice is not read")
    // The viewer's subtitle look: the plate until one is chosen, and one press moves to the other.
    try expectEqual(CaptionStyle.plate.next, .bare)
    try expectEqual(CaptionStyle.bare.next, .plate)
    try expectEqual(CaptionStyle.bare.label, "Yellow text")
    try expectEqual(Skin.argb(Skin.bareCaptionHex), Skin.argb(0xF3FB04))
    // The full film moves under the remote as Apple's player moves it.
    try expectEqual(FilmTransport.scanSpeed(heldFor: 0.5), 8)
    try expectEqual(FilmTransport.scanSpeed(heldFor: 3), 24)
    try expectEqual(FilmTransport.scanSpeed(heldFor: 6), 64)
    try expectEqual(FilmTransport.scanStep(heldFor: 0), 2)
    try expectEqual(FilmTransport.scrubSeconds(points: 1000, duration: 7200), 720)
    try expectEqual(FilmTransport.scrubSeconds(points: -500, duration: 300), -30)
    try expectEqual(FilmTransport.scrubSeconds(points: 1000, duration: nil), 60)
    try expectEqual(FilmTransport.clamp(-5, duration: 100), 0)
    try expectEqual(FilmTransport.clamp(150, duration: 100), 99)
    try expectEqual(FilmTransport.clamp(50, duration: nil), 50)
    try expectEqual(FilmTransport.remaining(30, of: 3725), "-1:01:35")
    try expectEqual(FilmTransport.remaining(200, of: 100), "-0:00")
    // A film's subtitles in the picture-in-picture window take the skin's caption colours, as ARGB 0 to 1.
    try expectEqual(Skin.argb(Skin.day.captionTextHex), [1, 0, 0, 0])
    try expectEqual(Skin.argb(Skin.grove.captionPlateHex), [1, 0, 40.0 / 255, 0])
    try expectEqual(Skin.argb(0xF3FB04), [1, 243.0 / 255, 251.0 / 255, 4.0 / 255])
    let listed = [SubtitleLanguage(code: "ur", name: "Urdu", native: "اردو"), SubtitleLanguage(code: "en", name: "English", native: "")]
    try expectEqual(SubtitleChoice.label("ur", listed: listed, fallback: "ur"), "Urdu \u{00B7} اردو")
    try expectEqual(SubtitleChoice.label("en", listed: listed, fallback: nil), "English")
    try expectEqual(SubtitleChoice.label("fa", listed: listed, fallback: "Farsi"), "Farsi")
    try expectEqual(SubtitleChoice.label("fa", listed: listed, fallback: nil), "FA")
}

func transmissionSubtitleFileLanguage() throws {
    try expectEqual(SubtitleChoice.fileLanguage("/assets/tv-subtitles/tv-prerev-mp4-3.en.vtt"), "en")
    try expectEqual(SubtitleChoice.fileLanguage("/assets/tv-subtitles/tv-prerev-mp4-3.fa.vtt"), "fa")
    try expectEqual(SubtitleChoice.fileLanguage("/assets/tv-subtitles/x.PA.VTT"), "pa")
    // Negative cases: no language in the name, a word that is not a code, a path whose folder has dots.
    try expectEqual(SubtitleChoice.fileLanguage("/assets/tv-subtitles/tv-item-arman.vtt"), "en")
    try expectEqual(SubtitleChoice.fileLanguage("/assets/tv-subtitles/tv-item.final.vtt"), "en")
    try expectEqual(SubtitleChoice.fileLanguage("/assets/v1.fa/tv-item.vtt"), "en")
    try expectEqual(SubtitleChoice.fileLanguage(""), "en")
    // A region or a three-letter code, and a query, read as the website reads them (tvSubFileLang).
    try expectEqual(SubtitleChoice.fileLanguage("/assets/tv-subtitles/x.fa-IR.vtt"), "fa")
    try expectEqual(SubtitleChoice.fileLanguage("/assets/tv-subtitles/x.prs.vtt"), "prs")
    try expectEqual(SubtitleChoice.fileLanguage("/assets/tv-subtitles/x.ur.vtt?v=2"), "ur")
    try expectEqual(SubtitleChoice.fileLanguage("/assets/tv-subtitles/x.vtt?lang=fa.vtt"), "en")
    try expectEqual(SubtitleChoice.fileLanguage("/assets/tv-subtitles/x.fa-ir-extra.vtt"), "en")
    try expectEqual(SubtitleChoice.fileLanguage("/assets/tv-subtitles/x.f4.vtt"), "en")
    try expectEqual(SubtitleChoice.fileLanguage("/assets/tv-subtitles/x.raw.vtt"), "en")
    try expectEqual(SubtitleChoice.langOf("est"), "est")
    try expectEqual(SubtitleChoice.langOf("fa_IR"), "fa")
    try expectEqual(SubtitleChoice.langOf("en-GB"), "en")
    try expectEqual(SubtitleChoice.label("prs", listed: SubtitleChoice.house, fallback: nil), "Dari \u{00B7} دری")
    try expectEqual(SubtitleChoice.label("fr", listed: SubtitleChoice.house, fallback: nil), "French \u{00B7} français")
    try expectEqual(SubtitleChoice.label("pa", listed: SubtitleChoice.house, fallback: nil), "Punjabi \u{00B7} پنجابی")
    try expectEqual(SubtitleChoice.label("en", listed: SubtitleChoice.house, fallback: nil), "English")
    try expectEqual(SubtitleChoice.label("he", listed: SubtitleChoice.house, fallback: "Hebrew (device)"), "Hebrew \u{00B7} עברית")
}

func filmSubtitleLanguagesDecode() throws {
    let catalogue = try JSONDecoder().decode(FilmCatalogue.self, from: try realFile("data/khajistan-tv/vod.json"))
    let showgirls = try require(catalogue.films.first { $0.handle == "showgirls-of-pakistan-2021-khajistan" })
    try expectEqual(showgirls.subtitle_languages?.first, SubtitleLanguage(code: "ur", name: "Urdu", native: "اردو"))
    try expect(catalogue.films.contains { $0.subtitle_languages == nil }, "a film with no list still decodes")
}

// MARK: - Live captions: who may caption

func liveChannel(_ overrides: [String: Any] = [:]) throws -> Channel {
    var base: [String: Any] = ["mediaType": "tv", "primaryLanguage": "Urdu", "country": "Pakistan", "regionIds": ["indus"]]
    for (key, value) in overrides { base[key] = value }
    return try channelWith(base)
}

func liveCaptionEligibility() throws {
    let accuracy = try decode(CaptionAccuracy.self, #"{"extended_regions":["bengal","nusantara"],"languages":{"bn":{"name":"Bengali"},"prs":{"name":"Dari"}},"by_channel":{"nus-measured":{"name":"Malay"}}}"#)
    // Offered.
    for media in ["tv", "radio", "camera"] {
        try expect(CaptionRules.eligible(try liveChannel(["mediaType": media]), detected: nil, accuracy: accuracy), media)
    }
    try expect(CaptionRules.eligible(try liveChannel(["primaryLanguage": NSNull(), "country": "Borderland / diaspora"]), detected: nil, accuracy: nil),
               "no language known is Auto, and offered")
    try expect(CaptionRules.eligible(try liveChannel(["regionIds": ["bengal"], "primaryLanguage": "Bengali"]), detected: nil, accuracy: accuracy),
               "an extension with a measured language")
    try expect(CaptionRules.eligible(try liveChannel(["id": "nus-measured", "regionIds": ["nusantara"], "primaryLanguage": "Malay"]), detected: nil, accuracy: accuracy),
               "an extension channel measured by itself")
    try expect(CaptionRules.eligible(try liveChannel(["primaryLanguage": "Pashto"]), detected: DetectedLanguage(lang_code: nil, confirmed_lang_code: "fa", needs_confirmation: nil), accuracy: nil),
               "listeners' confirmed language outranks the registry")
    // Refused.
    for media in ["analog", "sound", "vod", "mixtape", ""] {
        try expect(!CaptionRules.eligible(try liveChannel(["mediaType": media]), detected: nil, accuracy: nil), "house or film: \(media)")
    }
    try expect(!CaptionRules.eligible(try liveChannel(["activeStreamId": NSNull()]), detected: nil, accuracy: nil), "nothing to listen to")
    let pashto = try liveChannel(["primaryLanguage": "Pashto"])
    try expect(!CaptionRules.eligible(pashto, detected: nil, accuracy: nil))
    try expectEqual(CaptionRules.parkedReason(pashto, detected: nil, accuracy: nil), CaptionRules.parked["ps"]!)
    let kashmiri = try liveChannel(["languageCode": "ks"])
    try expect(!CaptionRules.eligible(kashmiri, detected: nil, accuracy: nil))
    try expectEqual(CaptionRules.parkedReason(kashmiri, detected: nil, accuracy: nil), "No captions: Kashmiri is not on the live recogniser.")
    let malay = try liveChannel(["regionIds": ["nusantara"], "primaryLanguage": "Malay"])
    try expect(!CaptionRules.eligible(try liveChannel(["regionIds": ["nusantara"], "primaryLanguage": "Indonesian"]), detected: nil, accuracy: accuracy))
    try expectEqual(CaptionRules.parkedReason(malay, detected: nil, accuracy: accuracy), "No captions here yet: Malay has not been measured on this atlas.")
    try expect(CaptionRules.eligible(malay, detected: nil, accuracy: nil), "before the measurement file lands an extension reads as core")
    try expect(!CaptionRules.eligible(try liveChannel(["primaryLanguage": "Urdu"]), detected: DetectedLanguage(lang_code: nil, confirmed_lang_code: "sd", needs_confirmation: nil), accuracy: nil),
               "a confirmed Sindhi channel is not captioned as Urdu")
    try expectEqual(CaptionRules.parkedReason(try liveChannel(), detected: nil, accuracy: nil), "", "an offered channel says nothing")
}

func liveCaptionLanguageOrder() throws {
    try expectEqual(CaptionRules.effectiveLangCode(try liveChannel(["languageCode": "pa", "detectedLanguageName": "Urdu"]), detected: nil), "pa")
    try expectEqual(CaptionRules.effectiveLangCode(try liveChannel(["detectedLanguageName": "Arabic"]), detected: nil), "ar")
    try expectEqual(CaptionRules.effectiveLangCode(try liveChannel(["primaryLanguage": "Dari"]), detected: nil), "fa")
    try expectEqual(CaptionRules.effectiveLangCode(try liveChannel(["primaryLanguage": "Persian, Dari"]), detected: nil), "fa")
    for country in ["Egypt", "Pakistan", "Iran", "Turkey", "Morocco"] {
        let unknown = try liveChannel(["primaryLanguage": NSNull(), "country": country])
        try expect(CaptionRules.effectiveLangCode(unknown, detected: nil) == nil, "country is not language evidence")
        try expect(CaptionRules.eligible(unknown, detected: nil, accuracy: nil), "unknown source stays Auto")
    }
    try expect(CaptionRules.effectiveLangCode(try liveChannel(["primaryLanguage": NSNull(), "country": "Israel"]), detected: nil) == nil, "two-language countries are held")
    try expectEqual(CaptionRules.effectiveLangCode(try liveChannel(), detected: DetectedLanguage(lang_code: "pa", confirmed_lang_code: nil, needs_confirmation: true)), "pa")
}

// MARK: - Live captions: the server's answers

func liveCaptionServerAnswers() throws {
    try expectEqual(CaptionRules.startRefusal("sign_in_required"), "Sign in under Account to use live captions.")
    try expectEqual(CaptionRules.startRefusal("credits_exhausted"), "Your free caption minutes are used up. The channel keeps playing.")
    try expectEqual(CaptionRules.startRefusal("email_unverified"), "Verify your email address to use your caption allowance.")
    try expectEqual(CaptionRules.startRefusal("not_live"), "Live captions are for live television and radio. This channel carries its own subtitles.")
    try expectEqual(CaptionRules.startRefusal("daily_cap_reached"), "Live captioning has reached its spending limit for now. Nothing was counted against your minutes.")
    try expectEqual(CaptionRules.heartbeatRefusal("monthly_cap_reached"), "Live captioning has reached its spending limit for now. The channel keeps playing.")
    try expect(CaptionRules.startRefusal("at_capacity").hasPrefix("As many channels as we can caption at once"))
    try expectEqual(CaptionRules.startRefusal("settings_unavailable"), "Live captioning is not configured at the source right now.")
    try expectEqual(CaptionRules.startRefusal("atomic_protocol_required"), "Captions could not be started for this channel just now. Nothing was counted against your minutes.")
    try expectEqual(CaptionRules.startRefusal(nil), CaptionRules.startRefusal("anything new"))
    try expectEqual(CaptionRules.heartbeatRefusal("rate_limited"), "Live captions are unavailable right now. The channel keeps playing.")
    try expectEqual(CaptionRules.heartbeatRefusal("passphrase_required"), "Live captions are not open on this television right now. The channel keeps playing.")
    try expect(!CaptionRules.startRefusal("passphrase_incorrect").contains("passphrase"), "the TV names no passphrase step it does not have")

    try expectEqual(CaptionRules.label(on: false, balance: nil), "Captions")
    try expectEqual(CaptionRules.label(on: false, balance: .infinity), "Captions")
    try expectEqual(CaptionRules.label(on: false, balance: 600), "Captions \u{00B7} 10 min left")
    try expectEqual(CaptionRules.label(on: false, balance: 61), "Captions \u{00B7} 2 min left")
    try expectEqual(CaptionRules.label(on: true, balance: 0), "Captions \u{00B7} English \u{00B7} 0 min left")
    try expectEqual(CaptionRules.label(on: true, balance: .infinity), "Captions \u{00B7} English")
    try expectEqual(CaptionRules.label(on: true, balance: 60, reserved: 1e30), "Captions \u{00B7} English")

    let allowed = try decode(CaptionReply.self, #"{"allowed":true,"billing_mode":"enforced","session_id":"s-1","lease_expires_at":"2026-10-05T12:01:30.000Z","unlimited":false,"remaining_seconds":540,"heartbeat_seconds":30}"#)
    let now = try require(CaptionRules.isoDate("2026-10-05T12:00:00Z"))
    try expectEqual(CaptionRules.balance(of: allowed), 540)
    try expect(CaptionRules.leaseExpiry(of: allowed, session: "s-1", now: now) != nil)
    try expect(CaptionRules.leaseExpiry(of: allowed, session: "s-2", now: now) == nil, "another session's lease is not ours")
    try expect(CaptionRules.leaseExpiry(of: allowed, session: "s-1", now: now.addingTimeInterval(91)) == nil, "a lapsed lease is refused")
    let uncapped = try decode(CaptionReply.self, #"{"allowed":true,"unlimited":true,"remaining_seconds":null}"#)
    try expectEqual(CaptionRules.balance(of: uncapped), .infinity)
    let refused = try decode(CaptionReply.self, #"{"allowed":false,"reason":"credits_exhausted","billing_mode":"enforced","session_id":"s-1","remaining_seconds":0}"#)
    try expectEqual(refused.reason, "credits_exhausted")
    try expect(CaptionRules.leaseExpiry(of: refused, session: "s-1", now: now) == nil)
}

func liveCaptionRequests() throws {
    let start = CaptionRules.demandRequest(action: "start", channelId: "indus-ptv-news", viewerId: "vabc", sessionId: "s-1", accessToken: "user.jwt")
    try expectEqual(start.url, URL(string: "https://qojysegeddztsxdmhjfb.supabase.co/functions/v1/request-captions"))
    try expectEqual(start.httpMethod, "POST")
    try expectEqual(start.value(forHTTPHeaderField: "Authorization"), "Bearer user.jwt")
    try expectEqual(start.value(forHTTPHeaderField: "apikey"), KJConfig.anonKey)
    let body = try require(try JSONSerialization.jsonObject(with: try require(start.httpBody)) as? [String: Any])
    try expectEqual(Set(body.keys), ["channel_id", "viewer_id", "mode", "action", "session_id", "src_lang", "pass"])
    try expectEqual(body["mode"] as? String, "english")
    try expectEqual(body["channel_id"] as? String, "indus-ptv-news")
    try expect(body["src_lang"] is NSNull, "automatic language")
    try expect(body["billing_path"] == nil, "the site speaks the enforced contract, not atomic_v1")
    let stop = CaptionRules.demandRequest(action: "stop", channelId: "c", viewerId: "v", sessionId: nil, accessToken: "t")
    let stopBody = try require(try JSONSerialization.jsonObject(with: try require(stop.httpBody)) as? [String: Any])
    try expectEqual(Set(stopBody.keys), ["channel_id", "viewer_id", "mode", "action", "session_id"])
    try expect(stopBody["session_id"] is NSNull)

    let wire = CaptionRules.wireRequest(channelId: "a&b", now: try require(CaptionRules.isoDate("2026-10-05T12:00:30Z")), accessToken: "user.jwt")
    let wireURL = try require(wire.url?.absoluteString)
    try expect(wireURL.hasPrefix("https://qojysegeddztsxdmhjfb.supabase.co/rest/v1/live_caption_wire?select="))
    try expect(wireURL.contains("&channel_id=eq.a%26b&"), wireURL)
    try expect(wireURL.contains("created_at=gte.2026-10-05T12%3A00%3A00Z"), wireURL)
    try expect(wireURL.hasSuffix("&order=id.desc&limit=50"))
    try expectEqual(wire.value(forHTTPHeaderField: "Authorization"), "Bearer user.jwt", "the wire is read as the account, never anon")

    let row = CaptionWireRow(id: 7, channel_id: "c", text: "سلام", english: nil, lang: "fa", script: nil, at_epoch: 1, spoken_seconds: 2, final: true, uncertain: false, program_epoch: nil)
    let translate = CaptionRules.translateRequest(row: row, channelLang: "ur", sessionId: "s-1", accessToken: "t")
    let tBody = try require(try JSONSerialization.jsonObject(with: try require(translate.httpBody)) as? [String: Any])
    try expectEqual(tBody["wire_id"] as? Int, 7)
    try expectEqual(tBody["source_lang"] as? String, "fa")
    try expectEqual(tBody["target"] as? String, "en")
}

// MARK: - Live captions: what is painted

func liveCaptionEnglishGate() throws {
    func row(_ text: String, english: String?, lang: String? = "ur", script: String? = nil) -> CaptionWireRow {
        CaptionWireRow(id: 1, channel_id: "c", text: text, english: english, lang: lang, script: script, at_epoch: 1, spoken_seconds: 2, final: true, uncertain: nil, program_epoch: nil)
    }
    try expectEqual(CaptionRules.english(for: row("آج کی خبریں", english: "Today's news")), "Today's news")
    try expectEqual(CaptionRules.english(for: row("Hello there", english: nil, lang: "en")), "Hello there", "English speech paints as itself")
    // The production detector emits "latin"; older rows used ISO "Latn".
    for script in ["latin", "LATIN", "Latn", "latn"] {
        let wire = Data(#"{"id":7,"channel_id":"c","text":"Live from London.","english":null,"lang":"en","script":"SCRIPT","final":true}"#.replacingOccurrences(of: "SCRIPT", with: script).utf8)
        let decoded = try JSONDecoder().decode(CaptionWireRow.self, from: wire)
        try expect(CaptionRules.isEnglishSource(decoded), "worker script tag \(script) admits English source immediately")
        try expectEqual(CaptionRules.english(for: decoded), "Live from London.", "English source needs no translation request")
        try expect(!CaptionRules.isEnglishSource(row("Live أخبار", english: nil, lang: "en", script: script)), "script metadata cannot override actual non-Latin letters")
        try expect(!CaptionRules.isEnglishSource(row("Bonjour", english: nil, lang: "fr", script: script)), "Latin script alone does not imply English")
    }
    try expect(CaptionRules.english(for: row("آج کی خبریں", english: nil)) == nil, "no English, nothing to paint")
    try expect(CaptionRules.english(for: row("Hello", english: nil, lang: "en", script: "Arab")) == nil, "a contradictory script tag is not English")
    for bad in ["آج کی news", "As an AI language model, I cannot", "Translation note: unclear", "```json", #"{"english":"x"}"#,
                "I'm unable to provide a meaningful translation of this fragment.", "Could you please provide the complete sentence to be translated?",
                "The input appears to be incomplete."] {
        try expect(CaptionRules.english(for: row("آج", english: bad)) == nil, bad)
    }
    for good in ["Surely the minister will speak.", "Here is the minister.", "We cannot translate love into numbers, he said."] {
        try expectEqual(CaptionRules.english(for: row("آج", english: good)), good)
    }
    try expect(CaptionRules.admits(row("کل", english: nil), channelId: "c"))
    try expect(!CaptionRules.admits(row("…!", english: nil), channelId: "c"), "a line with no letter is not a caption")
    try expect(!CaptionRules.admits(row("x", english: nil), channelId: "other"), "another channel's row")
    let partial = CaptionWireRow(id: 2, channel_id: "c", text: "x", english: nil, lang: "en", script: nil, at_epoch: 1, spoken_seconds: nil, final: false, uncertain: nil, program_epoch: nil)
    try expect(!CaptionRules.admits(partial, channelId: "c"), "a partial is not painted")
}

func liveCaptionBlocks() throws {
    let long = "The minister said that the new road from Peshawar to Jalalabad would open before the winter and that tolls would be lower than the old road's tolls for every lorry"
    let blocks = CaptionRules.blocks(long)
    try expect(blocks.count >= 2)
    for block in blocks {
        let lines = block.components(separatedBy: "\n")
        try expect(lines.count <= 2, block)
        try expect(lines.allSatisfy { $0.count <= CaptionRules.lineChars }, block)
    }
    try expectEqual(blocks.joined(separator: " ").replacingOccurrences(of: "\n", with: " "), long, "every word kept, in order")
    try expectEqual(CaptionRules.blocks("one two three"), ["one two three"])
    let pair = try require(CaptionRules.blocks("aaaa bbbb cccc dddd eeee ffff gggg hhhh iiii jjjj kkkk").first)
    let halves = pair.components(separatedBy: "\n")
    try expectEqual(halves.count, 2)
    try expect(abs(halves[0].count - halves[1].count) <= 5, "the pair is balanced: \(halves)")
    let name = String(repeating: "ب", count: 50)
    try expectEqual(CaptionRules.blocks(name).first?.replacingOccurrences(of: "\n", with: ""), name, "a long word is split, never dropped")
    try expect(CaptionRules.blocks(name).first?.components(separatedBy: "\n").allSatisfy { $0.count <= 42 } == true)

    let short = CaptionRules.timed("Yes.", at: 10, spokenSeconds: 0.4)
    try expectEqual(short, [SubtitleCue(start: 10, end: 12, text: "Yes.")], "two seconds at least")
    let slow = CaptionRules.timed("A short line", at: 0, spokenSeconds: 30)
    try expectEqual(slow.first?.end, 7, "seven at most")
    let two = CaptionRules.timed(long, at: 100, spokenSeconds: 12)
    try expect(two.count >= 2, "the long text is more than one cue")
    try expectEqual(two.map(\.text), CaptionRules.blocks(long), "every block is timed, none dropped")
    try expectEqual(two.first?.start, 100)
    for (a, b) in zip(two, two.dropFirst()) { try expectEqual(b.start, a.end, "blocks follow one another") }
}

func liveCaptionSustainedSpeech() throws {
    let phrase = "A train leaves the station for the next town while the morning market is still opening its doors."
    let blocks = CaptionRules.blocks(phrase)
    try expectEqual(blocks.count, 2)
    try expect(blocks.allSatisfy { $0.count >= 40 }, "a few trailing words should not cost another two seconds")
    try expectEqual(blocks.joined(separator: " ").replacingOccurrences(of: "\n", with: " "), phrase)
    try expect(blocks.flatMap { $0.split(separator: "\n") }.allSatisfy { $0.count <= 42 })
    var timeline = CaptionTimeline()
    for i in 0..<10 {
        let at = 100.0 + Double(i) * 5.2
        timeline.append(phrase, at: at, spoken: 5.6, now: at - 3)
        let current = try require(timeline.cues.last(where: { $0.text == blocks[0] }))
        try expect(abs(current.start - at) < 0.25, "overlapping speech durations must not accumulate")
        for plate in timeline.cues {
            try expect(plate.end - plate.start >= 2 - 0.0001)
            try expect(plate.end - plate.start >= Double(plate.text.filter { $0 != "\n" }.count) / 22 - 0.0001)
        }
    }
    try expectEqual(timeline.dropped, 0)
    var separate = CaptionTimeline()
    separate.append("Tomorrow.", at: 110, spoken: 3, now: 100)
    separate.append("Goodbye.", at: 112.4, spoken: 2, now: 100)
    try expectEqual(separate.cues.map(\.start), [110, 112.4], "do not paint another line seconds early")
    var nested = CaptionTimeline()
    nested.append("An extended pause.", at: 110, spoken: 7, now: 100)
    nested.append("The reply.", at: 115, spoken: 2, now: 100)
    try expectEqual(nested.cues.map(\.start), [110, 115], "a long pause cannot reveal a reply five seconds early")

    var dense = CaptionTimeline()
    let long = Array(repeating: "today", count: 25).joined(separator: " ")
    dense.append(long, at: 110, spoken: 6.1, now: 100)
    dense.append("The next report.", at: 116.2, spoken: 2, now: 100)
    let last = try require(dense.cues.last)
    try expect(last.start < 117.2, "keep a dense translation from delaying the next line by a second")
    let text = dense.cues.map(\.text).joined(separator: " ").replacingOccurrences(of: "\n", with: " ")
    try expectEqual(text, long + " The next report.")
}

func liveCaptionClock() throws {
    try expectEqual(CaptionRules.mediaTime(atEpoch: 1000, now: 1012, mediaNow: 50, behindLive: 24), 62, "12 s of lag under a 24 s hold lands 12 s ahead")
    try expectEqual(CaptionRules.mediaTime(atEpoch: 1000, now: 1030, mediaNow: 50, behindLive: 24), 44, "preserve late source time for the scheduler")
    try expectEqual(CaptionRules.mediaTime(atEpoch: 1000, now: 1012, mediaNow: 50, behindLive: 0), 38, "source time remains visible to the placement policy")
    try expect(CaptionRules.mediaTime(atEpoch: 1000, now: 1181, mediaNow: 0, behindLive: 0) == nil, "skewed by over three minutes")
    try expect(CaptionRules.mediaTime(atEpoch: 1031, now: 1000, mediaNow: 0, behindLive: 0) == nil, "from the future")
    try expectEqual(CaptionRules.holdTarget(lags: [], ceiling: 60), 24)
    try expectEqual(CaptionRules.holdTarget(lags: [10, 12, 30, 31, 33, 35, 36, 37, 38, 40], ceiling: 60), 44)
    try expectEqual(CaptionRules.holdTarget(lags: [50, 55], ceiling: 30), 30, "never past the live window")
}

func liveCaptionBoundedTimeline() throws {
    var timeline = CaptionTimeline()
    timeline.append("Already reading this.", at: 100, spoken: 3, now: 100)
    let active = try require(timeline.cues.first)
    for i in 0..<40 {
        timeline.append("New sentence number \(i) has enough words for a whole plate.", at: 100 + Double(i) * 0.1, spoken: 2, now: 100)
    }
    try expectEqual(timeline.cues.first, active, "a reconnect burst cannot cut the active line")
    try expect(timeline.dropped > 0, "an overload must be accounted for")
    try expect(timeline.cues.contains { $0.text.contains("number 39") }, "fresh speech wins over stale unseen backlog")
    for (a, b) in zip(timeline.cues, timeline.cues.dropFirst()) {
        try expect(a.end <= b.start, "one plate at a time")
    }
    try expect((timeline.cues.last?.start ?? 100) <= 110, "40-row burst cannot build 30 seconds of backlog")
    for cue in timeline.cues { try expect(cue.end - cue.start >= 2, "never flash to catch up") }

    var compact = CaptionTimeline()
    for i in 0..<5 { compact.append("Word\(i).", at: 110 + Double(i) * 0.2, spoken: 0.2, now: 100) }
    try expectEqual(compact.cues.count, 1, "short unseen fragments share a two-line plate")
    try expectEqual(compact.dropped, 0, "compaction preserves every word")
    try expect(compact.cues[0].text.contains("Word0.") && compact.cues[0].text.contains("Word4."))
    try expect(compact.cues[0].end <= 113, "five short phrases do not add ten seconds")

    var ordered = CaptionTimeline()
    ordered.append("Later source sentence.", at: 120, spoken: 2, now: 100)
    ordered.append("Earlier source sentence.", at: 110, spoken: 2, now: 100)
    try expectEqual(ordered.cues.map(\.start), [110, 120], "recoveries sort by source time")
    ordered.advance(to: 121)
    let current = ordered.cues
    ordered.append("obsolete recovery", at: 90, spoken: 2, now: 121)
    try expectEqual(ordered.cues, current, "old rows cannot displace current speech")
    ordered.append("bad clock", at: .infinity, spoken: 2, now: 121)
    try expectEqual(ordered.cues, current)
    ordered.advance(to: 123)
    try expect(ordered.cues.isEmpty)

    var reordered = CaptionTimeline()
    reordered.append("First.", at: 110, spoken: 2, now: 100)
    reordered.append("Third.", at: 112, spoken: 2, now: 100)
    reordered.append("Second.", at: 111, spoken: 2, now: 100)
    try expectEqual(reordered.cues.map(\.text).joined(separator: " ").replacingOccurrences(of: "\n", with: " "), "First. Second. Third.", "compaction retains every source anchor for reordering")

    var contained = CaptionTimeline()
    contained.append("Long thought.", at: 110, spoken: 7, now: 100)
    contained.append("Yes.", at: 111, spoken: 2, now: 100)
    try expectEqual(contained.cues.last?.end, 117, "compaction cannot shorten the earlier source span")

    var rewind = CaptionTimeline()
    rewind.append("At the source moment.", at: 94, spoken: 2, now: 90)
    try expectEqual(rewind.cues.first?.start, 94, "after 100→90 seek the cue is at 94, never pre-seek 100")
    try expectEqual(WebVTT.text(at: 93.9, in: rewind.cues), nil)
    try expectEqual(WebVTT.text(at: 94, in: rewind.cues), "At the source moment.")
}

func liveCaptionRealtime() throws {
    try expectEqual(CaptionRealtime.socketURL().absoluteString,
                    "wss://qojysegeddztsxdmhjfb.supabase.co/realtime/v1/websocket?apikey=\(KJConfig.anonKey)&vsn=1.0.0")
    let join = try jsonObject(CaptionRealtime.join(channelId: "indus-x", accessToken: "user.jwt", ref: "1"))
    try expectEqual(join["topic"] as? String, "realtime:captions:indus-x")
    try expectEqual(join["event"] as? String, "phx_join")
    let payload = try require(join["payload"] as? [String: Any])
    try expectEqual(payload["access_token"] as? String, "user.jwt")
    let changes = try require(((payload["config"] as? [String: Any])?["postgres_changes"] as? [[String: Any]])?.first)
    try expectEqual(changes["table"] as? String, "live_caption_wire")
    try expectEqual(changes["filter"] as? String, "channel_id=eq.indus-x")
    try expectEqual(changes["event"] as? String, "INSERT")
    let subscriptions = try require((payload["config"] as? [String: Any])?["postgres_changes"] as? [[String: Any]])
    try expectEqual(subscriptions.compactMap { $0["event"] as? String }, ["INSERT", "UPDATE"])
    try expect(subscriptions.allSatisfy { ($0["filter"] as? String) == "channel_id=eq.indus-x" }, "both event types stay scoped to the channel")

    let insert = #"{"event":"postgres_changes","payload":{"data":{"type":"INSERT","schema":"public","table":"live_caption_wire","record":{"id":42,"channel_id":"indus-x","text":"خبر","english":"News","lang":"ur","at_epoch":1759666000.5,"spoken_seconds":1.8,"final":true,"sn":12,"program_epoch":null}},"ids":[1]},"ref":null,"topic":"realtime:captions:indus-x"}"#
    guard case .row(let row) = CaptionRealtime.event(insert, channelId: "indus-x") else { throw Failure(description: "an insert must be a row") }
    try expectEqual(row.id, 42)
    try expectEqual(row.english, "News")
    try expectEqual(row.at_epoch, 1759666000.5)
    let update = insert.replacingOccurrences(of: "\"type\":\"INSERT\"", with: "\"type\":\"UPDATE\"")
    guard case .row(let updatedRow) = CaptionRealtime.event(update, channelId: "indus-x") else { throw Failure(description: "late-English UPDATE must decode") }
    try expectEqual(updatedRow.id, row.id)
    try expectEqual(CaptionRealtime.event(insert, channelId: "other"), .other, "another channel's topic")
    try expectEqual(CaptionRealtime.event(#"{"event":"phx_reply","payload":{"status":"ok","response":{}},"ref":"1","topic":"realtime:captions:indus-x"}"#, channelId: "indus-x"), .subscribed)
    try expectEqual(CaptionRealtime.event(#"{"event":"phx_reply","payload":{"status":"error","response":{}},"ref":"1","topic":"realtime:captions:indus-x"}"#, channelId: "indus-x"), .closed)
    try expectEqual(CaptionRealtime.event(#"{"event":"phx_reply","payload":{"status":"ok"},"ref":"2","topic":"phoenix"}"#, channelId: "indus-x"), .other)
    try expectEqual(CaptionRealtime.event("not json", channelId: "indus-x"), .other)
    try expectEqual(CaptionRealtime.event(#"{"event":"postgres_changes","payload":{"data":{"type":"DELETE","record":{}}},"topic":"realtime:captions:indus-x"}"#, channelId: "indus-x"), .other)
}

func liveCaptionRealChannelsDecode() throws {
    let shard = try JSONDecoder().decode(RegionShard.self, from: try realFile("data/open-frequencies/regions/indus.json"))
    let offered = shard.channels.filter { CaptionRules.eligible($0, detected: nil, accuracy: nil) }
    try expect(!offered.isEmpty, "Indus offers captions somewhere")
    try expect(offered.count < shard.channels.count || shard.channels.allSatisfy { CaptionRules.liveMedia.contains($0.mediaType) })
    let accuracy = try JSONDecoder().decode(CaptionAccuracy.self, from: try realFile("data/open-frequencies/caption-accuracy.json"))
    try expect((accuracy.extended_regions ?? []).contains("bengal"))
    try expect(accuracy.languages?["ur"] != nil)
}


// MARK: - Reading Room

struct RRCard: Decodable {
    struct Issue: Decodable, Equatable { let slug: String; let id: String; let label: String; let pages: Int }
    let slug: String
    let name: String
    let native: String
    let region: String
    let members: [String]
    let issues: [Issue]
}

/// The site's cards and the app's, field by field. Any difference names the card and the field.
func rrCompare(_ titles: [RRTitle], _ expected: [RRCard]) throws {
    try expectEqual(titles.count, expected.count, "card count")
    for (mine, theirs) in zip(titles, expected) {
        try expectEqual(mine.slug, theirs.slug, "slug order")
        try expectEqual(mine.name, theirs.name, "name of \(theirs.slug)")
        try expectEqual(mine.native, theirs.native, "native of \(theirs.slug)")
        try expectEqual(mine.region, theirs.region, "region of \(theirs.slug)")
        try expectEqual(mine.memberSlugs, theirs.members, "members of \(theirs.slug)")
        try expectEqual(mine.issues.count, theirs.issues.count, "issue count of \(theirs.slug)")
        for (a, b) in zip(mine.issues, theirs.issues) {
            try expectEqual(a.slug, b.slug, "issue slug in \(theirs.slug)")
            try expectEqual(a.id, b.id, "issue id in \(theirs.slug)")
            try expectEqual(a.label, b.label, "issue label in \(theirs.slug)")
            try expectEqual(a.pages, b.pages, "issue pages in \(theirs.slug)")
        }
    }
}

func readingGroupingMatchesTheSite() throws {
    let dir = fixtureURL.deletingLastPathComponent()
    let feed = try require(RRAPI.titles(fromFeed: Data(contentsOf: dir.appendingPathComponent("rr-sample-catalogue.json"))))
    let expected = try JSONDecoder().decode([RRCard].self, from: Data(contentsOf: dir.appendingPathComponent("rr-sample-expected.json")))
    try expect(feed.count > 250, "the sample feed decodes whole: \(feed.count)")
    try expect(expected.count > 90)
    try rrCompare(RRCatalogue.titles(from: feed), expected)
}

/// The same comparison over the whole baked feed, when this checkout has it and the site's cards for it
/// (scripts/rr-grouping-fixture.mjs writes both).
func readingGroupingMatchesTheSiteOnTheFullFeed() throws {
    let env = ProcessInfo.processInfo.environment
    guard let feedPath = env["KJ_RR_FEED"], let expectedPath = env["KJ_RR_EXPECTED"] else {
        throw Skip(reason: "set KJ_RR_FEED and KJ_RR_EXPECTED (scripts/rr-grouping-fixture.mjs writes the expected cards)")
    }
    struct Baked: Decodable { let rows: [RRLossy<RRCollection>] }
    let baked = try JSONDecoder().decode(Baked.self, from: Data(contentsOf: URL(fileURLWithPath: feedPath)))
    let rows = baked.rows.compactMap(\.value)
    try expect(rows.count == baked.rows.count, "every baked row decodes")
    let expected = try JSONDecoder().decode([RRCard].self, from: Data(contentsOf: URL(fileURLWithPath: expectedPath)))
    let titles = RRCatalogue.titles(from: rows)
    try rrCompare(titles, expected)
    // And nothing is lost: every collection is a card's member or was absorbed into a card's issue.
    let issuesIn = titles.reduce(0) { $0 + $1.issues.count }
    try expect(issuesIn >= rows.filter { !($0.issues ?? []).isEmpty }.count - 1)
    print("  \(rows.count) collections -> \(titles.count) titles, \(issuesIn) issues")
}

func readingTitleSplitting() throws {
    let split = RRCatalogue.splitTitle
    try expectEqual(split("Cinema 5 (April May 1976)")?.base, "Cinema 5")
    try expectEqual(split("Cinema 5 (April May 1976)")?.label, "April May 1976")
    try expectEqual(split("Archie (Arabic)")?.label, "Arabic")
    try expectEqual(split("Al-Sa\u{02BF}at (Urdu), part 1")?.base, "Al-Sa\u{02BF}at (Urdu)")
    try expectEqual(split("Al-Sa\u{02BF}at (Urdu), part 1")?.label, "part 1")
    // The em dash and the en dash both separate; a bare title does not.
    try expectEqual(split("Family \u{2014} June")?.label, "June")
    try expectEqual(split("Family \u{2013} June")?.base, "Family")
    try expectEqual(split("Bassim") == nil, true)
    // ", part 2" is a designator only at the end and only as the literal word.
    try expectEqual(split("Fath al-Ghara\u{02BE}ib, part 4")?.base, "Fath al-Ghara\u{02BE}ib")
    try expectEqual(split("Fath al-Ghara\u{02BE}ib, part 4")?.label, "part 4")
    try expectEqual(split("Hello, world") == nil, true)
    try expectEqual(split("") == nil, true)
    // Keys: case, spacing and punctuation go; letters and digits in any script stay.
    try expectEqual(RRCatalogue.titleKey("Al-Wafd"), RRCatalogue.titleKey("al-Wafd"))
    try expectEqual(RRCatalogue.titleKey("TV Times"), "tvtimes")
    try expectEqual(RRCatalogue.titleKey("Tv-Times"), "tvtimes")
    try expectEqual(RRCatalogue.titleKey("\u{0645}\u{062C}\u{0644}\u{0647} 12!"), "\u{0645}\u{062C}\u{0644}\u{0647}12")
    try expectEqual(RRCatalogue.titleKey("--"), "")
    // A language is not an issue designator.
    for language in ["Arabic", " urdu ", "Pashto", "Dari"] { try expect(RRCatalogue.isEditionLanguage(language), language) }
    for label in ["April 1974", "part 1", "", "Arabian"] { try expect(!RRCatalogue.isEditionLanguage(label), label) }
}

func readingGroupingByHand() throws {
    func col(_ slug: String, _ title: String, _ region: String = "indus", _ issues: [(String, Int)] = [("", 10)]) -> RRCollection {
        RRCollection(slug: slug, title: title, region: region, issues: issues.map { RRIssueRow(id: $0.0.isEmpty ? slug : $0.0, label: nil, pages: $0.1) })
    }
    // One publication filed as per-issue collections is one card holding every issue, in numeric order.
    let weekly = RRCatalogue.titles(from: [
        col("w-10", "Weekly (No.10)"), col("w-2", "Weekly (No.2)"), col("w-9", "Weekly (No.9)"),
    ])
    try expectEqual(weekly.count, 1)
    try expectEqual(weekly[0].name, "Weekly")
    try expectEqual(weekly[0].issues.map(\.label), ["No.2", "No.9", "No.10"])
    try expectEqual(weekly[0].issues.map(\.slug), ["w-2", "w-9", "w-10"])
    // The card takes its slug from the first member in the FEED's order, not the sorted one.
    try expectEqual(weekly[0].slug, "w-10")
    // Region keeps two printings of one name apart.
    let regions = RRCatalogue.titles(from: [col("shama-a", "Shama", "indus"), col("shama-b", "Shama", "hindustan")])
    try expectEqual(regions.count, 2)
    let samePlace = RRCatalogue.titles(from: [col("devta", "Devta"), col("oak-devta", "devta")])
    try expectEqual(samePlace.count, 1, "the same name in the same region is one card")
    // Two editions that disagree about the language are two cards, each saying which.
    let editions = RRCatalogue.titles(from: [col("dawat-pashto", "Da'wat (Pashto)"), col("dawat-urdu", "Da'wat (Urdu)")])
    try expectEqual(editions.map(\.name), ["Da'wat (Pashto)", "Da'wat (Urdu)"])
    // A title that declares nothing is its own card, under its full title; the parenthetical native
    // title drops from the name and rides on its own line.
    let single = RRCatalogue.titles(from: [col("asrar", "Asrar-i Qasimi (\u{0627}\u{0633}\u{0631}\u{0627}\u{0631} \u{0642}\u{0627}\u{0633}\u{0645}\u{06CC})")])
    try expectEqual(single[0].name, "Asrar-i Qasimi")
    try expectEqual(single[0].native, "\u{0627}\u{0633}\u{0631}\u{0627}\u{0631} \u{0642}\u{0627}\u{0633}\u{0645}\u{06CC}")
    // An empty title is keyed by its slug and named by it, as words (rrPrettyName).
    let blank = RRCatalogue.titles(from: [col("x-1", ""), col("x-2", "")])
    try expectEqual(blank.count, 2)
    try expectEqual(blank.map(\.name), ["x 1", "x 2"])
    // A family is declared by slug, so the title is the publication, never the issue.
    let family = RRCatalogue.titles(from: [
        col("gol-agha-y1-n2", "Gol Agha Weekly Year.1 No.2"), col("gol-agha-y1-n9", "Gol Agha Weekly Year.1 No.9"),
    ])
    try expectEqual(family.count, 1)
    try expectEqual(family[0].slug, "gol-agha")
    try expectEqual(family[0].name, "Gol Agha")
    try expectEqual(family[0].issues.map(\.label), ["Weekly Year.1 No.2", "Weekly Year.1 No.9"])
    // A child collection a parent already carries is absorbed, and serves the pages where it is as complete.
    let parent = RRCollection(slug: "kb", title: "Kb", region: "persia",
                              issues: [RRIssueRow(id: "n1", label: "One", pages: 8), RRIssueRow(id: "n2", label: "Two", pages: 8)])
    let better = col("kb-n1", "Kb One", "persia", [("", 12)])
    let shorter = col("kb-n2", "Kb Two", "persia", [("", 5)])
    let merged = RRCatalogue.titles(from: [parent, better, shorter])
    try expectEqual(merged.count, 1, "the children are not cards")
    try expectEqual(merged[0].issues.map(\.slug), ["kb-n1", "kb"], "the complete copy serves, the shorter does not")
    try expectEqual(merged[0].issues.map(\.pages), [12, 8])
    try expectEqual(merged[0].issues[0].id, "", "a child's pages sit at <slug>/<slug>-pNNN")
    // A row with no issues is a card with none, never a crash.
    let empty = RRCatalogue.titles(from: [RRCollection(slug: "e", title: "E", region: nil, issues: nil)])
    try expectEqual(empty[0].issues.count, 0)
    try expectEqual(empty[0].region, "unknown")
    try expectEqual(RRCatalogue.titles(from: []).count, 0)
}

func readingFeedRowsDecodeLeniently() throws {
    let data = Data("""
    [{"collection_slug":"a","collection_title":"A","collection_region":"indus","issues":[{"id":"x","label":"X","pages":"12"},{"id":"y","pages":7.0},{"id":"z"}]},
     {"collection_title":"no slug"},
     {"collection_slug":"b","collection_title":null,"collection_region":null,"issues":null}]
    """.utf8)
    let rows = try require(RRAPI.titles(fromFeed: data))
    try expectEqual(rows.map(\.collection_slug), ["a", "b"], "a row that does not decode is dropped, not the feed")
    try expectEqual(rows[0].issues?.map(\.pages), [12, 7, 0])
    // A count out of range clamps; Int(1e30) and a sum near Int.max used to trap.
    let wild = try require(RRAPI.titles(fromFeed: Data("""
    [{"collection_slug":"w","issues":[{"id":"a","pages":1e30},{"id":"b","pages":9223372036854775807},{"id":"c","pages":-4}]}]
    """.utf8)))
    try expectEqual(wild[0].issues?.map(\.pages), [RRIssueRow.maxPages, RRIssueRow.maxPages, 0])
    try expect(RRAPI.titles(fromFeed: Data("{}".utf8)) == nil, "an object is not a feed")
}

func readingCanonicalIssues() throws {
    func row(_ slug: String, _ id: String, pages: Int = 12, region: String = "indus") -> RRCollection {
        RRCollection(slug: slug, title: slug, region: region, issues: [RRIssueRow(id: id, label: nil, pages: pages)])
    }
    let family = "bachon-ka-shakespeare", id = "antony-and-cleopatra"
    let old = family + "-" + id
    let parent = row(family, id), child = row(old, "seq0001")
    for pair in [[parent, child], [child, parent]] {
        let titles = RRCatalogue.titles(from: pair)
        try expectEqual(titles.count, 1)
        let canonical = try require(titles.first?.issues.first)
        try expectEqual(canonical.slug, family)
        try expectEqual(canonical.id, id)
        try expectEqual(RRPath.endpoint(canonical, page: 3), family + "/" + old + "-p003")
    }
    var two = parent, twoChildren = child
    two.issues = (parent.issues ?? []) + (parent.issues ?? [])
    twoChildren.issues = (child.issues ?? []) + (child.issues ?? [])
    for pair in [[two, child], [parent, twoChildren], [parent, row(old, "wrong")],
                 [parent, row(old, "seq0001", pages: 11)], [parent, row(old, "seq0001", pages: 13)],
                 [parent, row(old, "seq0001", region: "elsewhere")], [row(family, id, pages: 0), row(old, "seq0001", pages: 0)],
                 [row(family, "other"), child], [parent, parent, child], [parent, child, child], [child]] {
        try expect(RRCatalogue.titles(from: pair).contains { $0.memberSlugs.contains(old) }, "keep a questionable duplicate")
    }
    let june = RRCatalogue.titles(from: [row("naunehal", "2007"), row("hamdard-naunehal", "2007-06")])
    try expectEqual(june.map(\.slug), ["hamdard-naunehal"])
    try expectEqual(june.first?.issues.first?.id, "2007-06")
    let actual = try require(RRCatalogue.titles(from: [row("dheink", "dheink")]).first?.issues.first)
    try expectEqual(actual.id, "dheink")
    try expectEqual(RRPath.endpoint(actual, page: 1), "dheink/dheink-dheink-p001")
    for (slug, id, path) in [
        ("oak-tiger", "part-01", "oak-tiger/oak-tiger-part-01"),
        ("oak-roman", "1976-01", "oak-roman/oak-roman-1976-01"),
        ("oak-roman", "oak-digestsX", "oak-roman/oak-roman-oak-digestsX"),
        ("al-fukaha-hilal", "nawadir-hilal-01", "nawadir-hilal/nawadir-hilal-01"),
        ("al-fukaha", "262", "al-fukaha/al-fukaha-262"),
        ("molla-nasredin-tabriz", "molla-nasredin-1907", "molla-nasredin/molla-nasredin-1907")
    ] {
        let issue = RRIssue(slug: slug, id: id, label: "L", pages: 4, index: 0)
        try expectEqual(RRPath.endpoint(issue, page: 1), path + "-p001")
        try expectEqual(RRPath.issuePrefix(issue), path)
    }
}

func readingIssueOrder() throws {
    func run(_ labels: [String], ids: [String]? = nil, members: [String] = ["t"]) -> [String] {
        let issues = labels.enumerated().map { i, label in RRIssue(slug: "t", id: ids?[i] ?? "", label: label, pages: 4, index: i) }
        let out = RRIssueOrder.ordered(issues, memberSlugs: members)
        return out.map(\.label)
    }
    // 28 Cinema: the site lists it by date, not by the number in front.
    try expectEqual(run(["5 (April May 1976)", "52 (July 1973)", "53 (March 1974)", "52 (August 1973)"]),
                    ["52 (July 1973)", "52 (August 1973)", "53 (March 1974)", "5 (April May 1976)"])
    let ordered = RRIssueOrder.ordered((0..<3).map { RRIssue(slug: "t", id: "", label: ["Jan 1975", "Jan 1973", "Jan 1974"][$0], pages: 1, index: $0) }, memberSlugs: ["t"])
    try expectEqual(ordered.map(\.label), ["Jan 1973", "Jan 1974", "Jan 1975"])
    try expectEqual(ordered.map(\.index), [0, 1, 2], "positions follow the new order")
    // An undated issue goes last; at four of five dated (80%) the title is still put in date order.
    try expectEqual(run(["Special", "June 1961", "Jan 1960", "Dec 1959", "March 1960"]),
                    ["Dec 1959", "Jan 1960", "March 1960", "June 1961", "Special"])
    // A label that is only digits is not a date: "1959" here leaves three of five dated, so nothing moves.
    try expectEqual(run(["Special", "June 1961", "Jan 1960", "1959", "March 1960"]), ["Special", "June 1961", "Jan 1960", "1959", "March 1960"])
    // Eleven of fourteen dated is under 80%: nothing moves. Twelve of fifteen is exactly 80%: date order.
    let fourteen = (0..<11).map { "Jan \(1990 - $0)" } + ["A", "B", "C"]
    try expectEqual(run(fourteen), fourteen)
    let fifteen = (0..<12).map { "Jan \(1990 - $0)" } + ["A", "B", "C"]
    try expectEqual(run(fifteen), (0..<12).map { "Jan \(1979 + $0)" } + ["A", "B", "C"])
    // Too few dates: ids that are all plain numbers go in number order (No.9 before No.10).
    try expectEqual(run(["10", "9", "2"], ids: ["10", "9", "2"]), ["2", "9", "10"])
    // A bare four-digit id is neither a number (it could be a year) nor a date (it could be a number): it stays put.
    try expectEqual(run(["1977", "1975", "1976"], ids: ["1977", "1975", "1976"]), ["1977", "1975", "1976"])
    // Solar Hijri dates: Esfand 1349 comes before Farvardin 1350, and each takes the site's label.
    try expectEqual(run(["1350-01-05", "1349-12-20", "1350-02-01"], ids: ["1350-01-05", "1349-12-20", "1350-02-01"]),
                    ["20 Esfand 1349", "5 Farvardin 1350", "1 Ordibehesht 1350"])
    // Left alone: two issues, and labels with no order in them.
    try expectEqual(run(["1976", "1973"]), ["1976", "1973"])
    try expectEqual(run(["Red", "Blue", "Green"]), ["Red", "Blue", "Green"])
    // An issue number is not a year: "No. 1975" does not date an issue.
    try expectEqual(run(["No. 1975", "No. 1973", "No. 1974"]), ["No. 1975", "No. 1973", "No. 1974"])

    // Titles with a table of their own. Each expectation is the site's rrOrderIssues run on the same ids.
    func table(_ slug: String, _ ids: [String]) -> [String] {
        let issues = ids.enumerated().map { RRIssue(slug: slug, id: $1, label: $1, pages: 4, index: $0) }
        return RRIssueOrder.ordered(issues, memberSlugs: [slug]).map(\.id)
    }
    // Tamasha by running number; an id the table does not read goes last. Two issues are sorted too.
    try expectEqual(table("tamasha", ["5-abcdef-229", "1-abcdef-3", "x", "3-abcdef-120"]), ["1-abcdef-3", "3-abcdef-120", "5-abcdef-229", "x"])
    try expectEqual(table("tamasha", ["2-abcdef-9", "1-abcdef-3"]), ["1-abcdef-3", "2-abcdef-9"])
    // Khandaniha: in folder 11 file 1 is year 12's No. 1, so it follows No. 106; the essay comes after the issues.
    try expectEqual(table("khandaniha", ["u828fa0", "11-abcdef-1", "11-abcdef-106", "sal2-sh005", "nope"]),
                    ["sal2-sh005", "11-abcdef-106", "11-abcdef-1", "u828fa0", "nope"])
    // Devta: Omar Ali Khan's dg-0023 is Part 2 and dg-0013 Part 34; a number not in his table goes last.
    try expectEqual(table("devta", ["oak-digests-oak-dg-0013", "part-04", "oak-digests-oak-dg-9999", "oak-digests-oak-dg-0023"]),
                    ["oak-digests-oak-dg-0023", "part-04", "oak-digests-oak-dg-0013", "oak-digests-oak-dg-9999"])
    // Tintin: the folder suffix is the volume's place, not its year (__2 is year 5, __1 year 8); dated issues after.
    try expectEqual(table("tintin-arabic", ["no0001", "2008-10-11", "no0001__9", "no0040", "no0001__2", "no0001__1"]),
                    ["no0001__2", "no0001__1", "no0040", "no0001", "2008-10-11", "no0001__9"])
    // Kayhan Bacheha: era before number, so our 1358 No. 500 follows the new series' No. 102.
    try expectEqual(table("keyhan-bacheha", ["kb-1358-01-01-n500", "qabl-az-enqelab-722", "baad-az-enqelab-102", "kb-1349-10-27-n722"]),
                    ["qabl-az-enqelab-722", "kb-1349-10-27-n722", "baad-az-enqelab-102", "kb-1358-01-01-n500"])
    // Omar Ali Khan's magazines: printed dates first, then the issues that print none, by catalogue number.
    try expectEqual(table("oak-roman", ["oak-dg-0001", "oak-dg-0003", "1968-12", "oak-dg-0002"]), ["1968-12", "oak-dg-0002", "oak-dg-0003", "oak-dg-0001"])
    // Ankabut: the loose year-2 copy of serial 3 sits just after the bound one.
    try expectEqual(table("ankabut", ["44", "u442603-ud17ae3-3", "3", "zz"]), ["3", "u442603-ud17ae3-3", "44", "zz"])
    // The same ids on a title with no table are left alone.
    try expectEqual(table("t", ["5-abcdef-229", "1-abcdef-3", "x", "3-abcdef-120"]), ["5-abcdef-229", "1-abcdef-3", "x", "3-abcdef-120"])
}

/// One id past Int's range trapped while the shelf was being built, and every title went with it.
func readingHugeIssueNumbers() throws {
    func labels(_ slug: String, _ ids: [String]) -> [String] {
        let issues = ids.enumerated().map { RRIssue(slug: slug, id: $1, label: $1, pages: 4, index: $0) }
        return RRIssueOrder.ordered(issues, memberSlugs: [slug]).map(\.label)
    }
    let past = "9223372036854775808"   // Int.max + 1
    let endless = String(repeating: "9", count: 400)   // reads as infinity
    for big in [past, endless] {
        for id in ["no\(big)", "1975-01-02-no\(big)", "t1320sh-\(big)", "1320-\(big)"] {
            try expectEqual(labels("t", [id]), [id])
        }
        try expectEqual(labels("tintin-arabic", ["no\(big)", "no0001__\(big)", "no0040"]), ["Year 8 · No. 40", "no\(big)", "no0001__\(big)"])
    }
    // The largest that fits is still a number, with no overflow in the year's thousands.
    try expectEqual(labels("t", ["no9223372036854775807"]), ["No. 9223372036854775807"])
    try expectEqual(labels("tintin-arabic", ["no9223372036854775807"]), ["Year 8 · No. 9223372036854775807"])
    // ICU's \d takes Persian digits, which the site's does not and Int() cannot read: the year was
    // force-unwrapped, and "13\u{06F5}\u{06F7} sh" was dated to the year 621 and put first.
    try expectEqual(labels("t", ["13\u{06F5}\u{06F7}-01-02"]), ["13\u{06F5}\u{06F7}-01-02"])
    try expectEqual(labels("t", ["13\u{06F5}\u{06F7} sh", "Jan 1975", "Jan 1973", "Jan 1974", "Jan 1976"]),
                    ["Jan 1973", "Jan 1974", "Jan 1975", "Jan 1976", "13\u{06F5}\u{06F7} sh"])
    // A grant's life at the end of Int's range is no life, not an overflow.
    try expect(RRPageAnswer(status: 200, object: ["ttl": Int.min]).reuseFor == nil)
}

/// "Continue" and the page marks keep an issue's key, which ends in its position; the catalogue
/// moves issues. The iPhone needed the whole key to match, so a new issue lost every place after it.
func readingPlaceFollowsItsIssue() throws {
    func title(_ issues: [(slug: String, id: String, label: String)]) -> RRTitle {
        RRTitle(slug: "t", name: "T", native: "", region: "indus", memberSlugs: ["t"], issues: issues.enumerated().map {
            RRIssue(slug: $1.slug, id: $1.id, label: $1.label, pages: 9, index: $0)
        })
    }
    let before = title([("t", "2", "Two"), ("t", "3", "Three")])
    let after = title([("t", "1", "One"), ("t", "2", "Two"), ("t", "3", "Three")])
    try expectEqual(before.issues[0].key, "t|2|0")
    try expectEqual(after.issue(key: "t|2|0", label: "Two")?.index, 1, "moved from first to second")
    try expectEqual(after.issue(key: "t|3|1", label: "Three")?.index, 2)
    try expectEqual(after.issue(key: "t|2|0", label: "2")?.index, 1, "one issue has that id: a renamed label does not lose it")
    // Two issues share a slug and id: the position and the label must both agree, or it is neither.
    let twins = title([("t", "", "Red"), ("t", "", "Blue")])
    try expectEqual(twins.issue(key: "t||1", label: "Blue")?.index, 1)
    try expect(twins.issue(key: "t||0", label: "Blue") == nil, "the position names the neighbour")
    try expect(twins.issue(key: "t||5", label: "Blue") == nil)
    // Gone from the shelf, and what is no key at all.
    for bad in ["t|9|0", "", "t", "t|2|", "t|2|x"] { try expect(after.issue(key: bad) == nil, bad) }
}

/// A part served from its own collection has an empty storage id. Ordered by that id its table
/// could not read it, so Part 1 followed Part 2.
func readingAbsorbedIssueOrder() throws {
    func shelf(_ slug: String, _ ids: [String], better: String) throws -> RRTitle {
        let parent = RRCollection(slug: slug, title: "T", region: "indus", issues: ids.map { RRIssueRow(id: $0, label: nil, pages: 8) })
        let child = RRCollection(slug: slug + "-" + better, title: "C", region: "indus", issues: [RRIssueRow(id: "", label: nil, pages: 8)])
        let titles = RRCatalogue.titles(from: [parent, child])
        try expectEqual(titles.count, 1)
        return titles[0]
    }
    // By a title's table.
    let parts = try shelf("oak-shikari", ["part-1", "part-2"], better: "part-1")
    try expectEqual(parts.issues.map(\.label), ["Part 1", "Part 2"])
    try expectEqual(parts.issues.map(\.slug), ["oak-shikari-part-1", "oak-shikari"])
    try expectEqual(parts.issues.map(\.id), ["", "part-2"], "its pages still sit at <slug>/<slug>-pNNN")
    // By the shape of the ids, and by date.
    let numbers = try shelf("t", ["no0003", "no0001", "no0002"], better: "no0001")
    try expectEqual(numbers.issues.map(\.label), ["No. 1", "No. 2", "No. 3"])
    let dated = try shelf("t", ["1975-03-01-no3", "1975-01-01-no1", "1975-02-01-no2"], better: "1975-01-01-no1")
    try expectEqual(dated.issues.map(\.label), ["1975-01-01 · No. 1", "1975-02-01 · No. 2", "1975-03-01 · No. 3"])
}

// Each expectation is the site's own function (rrOrderIssues, rrPrettyName, zhvLabel) run on the same input.
func readingLabels() throws {
    func labels(_ slug: String, _ ids: [String]) -> [String] {
        let issues = ids.enumerated().map { RRIssue(slug: slug, id: $1, label: $1, pages: 4, index: $0) }
        return RRIssueOrder.ordered(issues, memberSlugs: [slug]).map(\.label)
    }
    // An id-shaped issue is renamed even on a title too small to sort.
    try expectEqual(labels("t", ["t1320sh-00002", "t1320sh-00001"]), ["1320 · No. 2", "1320 · No. 1"])
    // Table titles take the table's label; an id the table does not read keeps its own.
    try expectEqual(labels("tamasha", ["5-abcdef-229", "1-abcdef-3", "x"]), ["Year 1 · No. 3", "Year 5 · No. 229", "x"])
    try expectEqual(labels("khandaniha", ["u828fa0", "11-abcdef-1", "1-abcdef-8", "3-abcdef-52-53"]),
                    ["Year 1 · Supplement", "Year 3 · Nos. 52–53", "Year 12 · No. 1", "Essay on the magazine, by Farid Qasemi"])
    try expectEqual(labels("devta", ["oak-digests-oak-dg-0023", "part-04"]), ["Part 2", "Part 4"])
    try expectEqual(labels("tintin-arabic", ["no0001__2", "2008-10-11"]), ["Year 5 · No. 1", "2008-10-11"])
    try expectEqual(labels("keyhan-bacheha", ["kb-1358-01-01-n500", "baad-az-enqelab-102", "baad-az-enqelab-103-x-01021358-y"]),
                    ["No. 102 (new series)", "No. 103 · 1358-02-01", "No. 500 · 1358-01-01"])
    try expectEqual(labels("kayhan-salnameh", ["1354-1355", "1341"]), ["1341 (1962–63)", "1354–1355 (1975–77)"])
    try expectEqual(labels("oak-roman", ["oak-dg-0001", "1968-12"]), ["1968-12", "Aar Paar, song booklet"])
    try expectEqual(labels("ankabut", ["u442603-ud17ae3-3", "007"]), ["No. 3 (one loose page)", "No. 7"])

    // Names stored like file names read as words; the izafe, the article and -nama keep their hyphen.
    for (stored, shown) in [("Bachon-Ka-Digest", "Bachon Ka Digest"), ("Rose_al-Youssef", "Rose al-Youssef"),
                            ("Akhbar-e-Watan", "Akhbar-e-Watan"), ("Spider-Man-Comics-vol2", "Spider-Man Comics Vol. 2"),
                            ("Already Spaced-Title", "Already Spaced-Title"), ("Tv-Times (\u{0679}\u{06CC} \u{0648}\u{06CC})", "TV Times (\u{0679}\u{06CC} \u{0648}\u{06CC})"),
                            ("Safar-Nama-E-Iran", "Safar-Nama-e-Iran"), ("Plain", "Plain")] {
        try expectEqual(RRCatalogue.prettyName(stored), shown, stored)
    }
    try expectEqual(RRCatalogue.zhvandunLabel("1353-01-17"), "17 Hamal 1353 · 6 Apr 1974")
    try expectEqual(RRCatalogue.zhvandunLabel("1353-04-01"), "1 Saratan 1353 · 22 Jun 1974")
    try expectEqual(RRCatalogue.zhvandunLabel("bad"), "bad")
}

func readingPaths() throws {
    let plain = RRIssue(slug: "al-kawakib", id: "1960-01-26", label: "L", pages: 40, index: 0)
    try expectEqual(RRPath.endpoint(plain, page: 3), "al-kawakib/al-kawakib-1960-01-26-p003")
    // A collection ingested as one issue has no issue segment.
    let single = RRIssue(slug: "tilism-e-hoshruba", id: "", label: "L", pages: 9, index: 0)
    try expectEqual(RRPath.endpoint(single, page: 2), "tilism-e-hoshruba/tilism-e-hoshruba-p002")
    // The feed echoes the slug back as the id for those; it is read as no id.
    let echoed = RRIssue(slug: "tilism-e-hoshruba", id: "tilism-e-hoshruba", label: "L", pages: 9, index: 0)
    try expectEqual(RRPath.endpoint(echoed, page: 2), "tilism-e-hoshruba/tilism-e-hoshruba-p002")
    // Pages that sit under another collection's folder: the id already carries the stem.
    let oak = RRIssue(slug: "oak-chitrali", id: "oak-digests-oak-dg-0011", label: "L", pages: 9, index: 0)
    try expectEqual(RRPath.endpoint(oak, page: 1), "oak-digests/oak-digests-oak-dg-0011-p001")
    let delhi = RRIssue(slug: "shama-delhi", id: "shama-periodical-1986-09", label: "L", pages: 9, index: 0)
    try expectEqual(RRPath.endpoint(delhi, page: 1), "shama-periodical/shama-periodical-1986-09-p001")
    // Four-digit pages, for the two titles that carry them and for a slug a retry proved.
    let penn = RRIssue(slug: "urdu-afsane-mein-jins-ki-riwayat-poorab-academy", id: "", label: "L", pages: 9, index: 0)
    try expectEqual(RRPath.endpoint(penn, page: 7), "urdu-afsane-mein-jins-ki-riwayat-poorab-academy/urdu-afsane-mein-jins-ki-riwayat-poorab-academy-p0007")
    try expectEqual(RRPath.endpoint(plain, page: 3, extra: ["al-kawakib"]), "al-kawakib/al-kawakib-1960-01-26-p0003")
    try expectEqual(RRPath.endpoint(plain, page: 1234), "al-kawakib/al-kawakib-1960-01-26-p1234")
    let twin = try require(RRPath.fourDigitTwin(of: "al-kawakib/al-kawakib-1960-01-26-p003"))
    try expectEqual(twin.path, "al-kawakib/al-kawakib-1960-01-26-p0003")
    try expectEqual(twin.slug, "al-kawakib")
    try expect(RRPath.fourDigitTwin(of: "urdu-afsane-mein-jins-ki-riwayat-poorab-academy/x-p0007") == nil, "already four digits")
    try expect(RRPath.fourDigitTwin(of: "nope") == nil)
    try expectEqual(RRPath.issuePrefix(plain), "al-kawakib/al-kawakib-1960-01-26")
    try expectEqual(RRPath.issuePrefix(penn), "urdu-afsane-mein-jins-ki-riwayat-poorab-academy/urdu-afsane-mein-jins-ki-riwayat-poorab-academy")
    // The card shows the declared cover page of a title whose first page is not its cover.
    let hoshruba = RRTitle(slug: "tilism-e-hoshruba", name: "T", native: "", region: "indus", memberSlugs: [], issues: [single])
    try expectEqual(RRPath.coverEndpoint(hoshruba), "tilism-e-hoshruba/tilism-e-hoshruba-p002")
    // The probe asks for a page past the preview and past the cover: 3, or one past a declared cover.
    try expectEqual(RRPath.probeEndpoint(hoshruba), "tilism-e-hoshruba/tilism-e-hoshruba-p003", "cover page 2: ask for page 3")
    let iskandar = RRTitle(slug: "tilism-i-iskandar-1", name: "T", native: "", region: "indus", memberSlugs: [],
                           issues: [RRIssue(slug: "tilism-i-iskandar-1", id: "", label: "L", pages: 40, index: 0)])
    try expectEqual(RRPath.probeEndpoint(iskandar), "tilism-i-iskandar-1/tilism-i-iskandar-1-p004", "cover page 3, which is free: ask for page 4")
    let long = RRIssue(slug: "tilism-e-hoshruba", id: "", label: "L", pages: 30, index: 0)
    let longTitle = RRTitle(slug: "tilism-e-hoshruba", name: "T", native: "", region: "indus", memberSlugs: [], issues: [long])
    try expectEqual(RRPath.probeEndpoint(longTitle), "tilism-e-hoshruba/tilism-e-hoshruba-p003")
    let ordinary = RRTitle(slug: "al-kawakib", name: "A", native: "", region: "indus", memberSlugs: [], issues: [plain])
    try expectEqual(RRPath.probeEndpoint(ordinary), "al-kawakib/al-kawakib-1960-01-26-p003")
    let tiny = RRTitle(slug: "al-kawakib", name: "A", native: "", region: "indus", memberSlugs: [],
                       issues: [RRIssue(slug: "al-kawakib", id: "", label: "L", pages: 2, index: 0)])
    try expectEqual(RRPath.probeEndpoint(tiny), nil, "a two-leaf issue has no page past the preview")
    // A probe page the shelf does not hold is asked again further on, while the issue is long enough.
    try expectEqual(RRPath.probeEndpoint(ordinary, skipping: 2), "al-kawakib/al-kawakib-1960-01-26-p005")
    try expectEqual(RRPath.probeEndpoint(tiny, skipping: 1), nil)
    let shortRun = RRTitle(slug: "al-kawakib", name: "A", native: "", region: "indus", memberSlugs: [],
                           issues: [RRIssue(slug: "al-kawakib", id: "", label: "L", pages: 3, index: 0)])
    try expectEqual(RRPath.probeEndpoint(shortRun, skipping: 1), nil, "no page 4 in a three-page issue")
    // An issue's own cover: the title's cover page for the first, page 1 for the rest.
    let second = RRIssue(slug: "tilism-e-hoshruba", id: "b", label: "L", pages: 30, index: 1)
    let two = RRTitle(slug: "tilism-e-hoshruba", name: "T", native: "", region: "indus", memberSlugs: [], issues: [long, second])
    try expectEqual(RRPath.issueCoverEndpoint(two, long), "tilism-e-hoshruba/tilism-e-hoshruba-p002")
    try expectEqual(RRPath.issueCoverEndpoint(two, second), "tilism-e-hoshruba/tilism-e-hoshruba-b-p001")
}

func readingPageAnswers() throws {
    let host = KJConfig.supabase.absoluteString
    let ok = RRPageAnswer.parse(status: 200, body: Data(#"{"url":"\#(host)/storage/v1/object/public/khajistan-digital-archive/a/a-p001.jpg","preview":true,"ttl":600}"#.utf8))
    try expectEqual(RRPageOutcome.decide(ok), .page(URL(string: "\(host)/storage/v1/object/public/khajistan-digital-archive/a/a-p001.jpg")!))
    try expectEqual(RRAccess.classify(ok), .open)
    // The two 401s the function gives, told apart by accountRequired.
    let account = RRPageAnswer.parse(status: 401, body: Data(#"{"error":"sign in to read","gated":true,"accountRequired":true}"#.utf8))
    try expectEqual(RRPageOutcome.decide(account), .signIn)
    try expectEqual(RRAccess.classify(account), .accountOpen)
    let paid = RRPageAnswer.parse(status: 401, body: Data(#"{"error":"reading-room subscription required","gated":true}"#.utf8))
    try expectEqual(RRPageOutcome.decide(paid), .members)
    try expectEqual(RRAccess.classify(paid), .members)
    // A signed-in viewer outside their wing, or short of the annual tier, meets the same gate.
    for body in [#"{"error":"outside your wing","gated":true,"outsideScope":true}"#, #"{"error":"annual membership required","gated":true,"annualRequired":true}"#] {
        let refused = RRPageAnswer.parse(status: 403, body: Data(body.utf8))
        try expectEqual(RRPageOutcome.decide(refused), .members)
        try expectEqual(RRAccess.classify(refused), .members)
    }
    let closed = RRPageAnswer.parse(status: 403, body: Data(#"{"error":"reading_room_closed","gated":true}"#.utf8))
    try expectEqual(RRPageOutcome.decide(closed), .closed)
    // Rights: 451, and the body's own flag, either one.
    let rights = RRPageAnswer.parse(status: 451, body: Data(#"{"error":"not available","rightsPending":true}"#.utf8))
    try expectEqual(RRPageOutcome.decide(rights), .rights)
    try expectEqual(RRAccess.classify(rights), .rightsPending)
    try expectEqual(RRPageOutcome.decide(RRPageAnswer.parse(status: 200, body: Data(#"{"rightsPending":true}"#.utf8))), .rights)
    // An absent page, a fault, a body that is not JSON.
    let missing = RRPageAnswer.parse(status: 404, body: Data(#"{"error":"page not found"}"#.utf8))
    try expectEqual(RRPageOutcome.decide(missing), .missing)
    try expectEqual(RRAccess.classify(missing), nil, "no verdict, no line")
    try expectEqual(RRPageOutcome.decide(RRPageAnswer.parse(status: 503, body: Data(#"{"error":"storage unavailable"}"#.utf8))), .unavailable)
    try expectEqual(RRPageOutcome.decide(RRPageAnswer.parse(status: 500, body: Data("<html>".utf8))), .unavailable)
    try expectEqual(RRAccess.classify(nil), nil)
    // A 200 with no address, or one on another host, is not a readable page: no "Free" line.
    try expectEqual(RRAccess.classify(RRPageAnswer.parse(status: 200, body: Data("{}".utf8))), nil)
    try expectEqual(RRAccess.classify(RRPageAnswer.parse(status: 200, body: Data(#"{"url":"https://evil.example/a.jpg"}"#.utf8))), nil)
    // An address on another host, or not https, is not an answer.
    for url in ["https://evil.example/a.jpg", "http://\(KJConfig.supabase.host!)/a.jpg", "//evil.example/a.jpg", "file:///etc/passwd"] {
        let foreign = RRPageAnswer.parse(status: 200, body: Data(#"{"url":"\#(url)"}"#.utf8))
        try expect(foreign.url == nil, url)
        try expectEqual(RRPageOutcome.decide(foreign), .unavailable, url)
    }
    // The tag on a card is the shelf's own wording.
    try expectEqual([RRAccess.open, .accountOpen, .members, .rightsPending].map(\.tag),
                    ["Free \u{2014} read in full", "Free \u{2014} sign in to read", "Members", "Rights pending"])
}

func readingBatchAnswers() throws {
    let host = KJConfig.supabase.absoluteString
    let body = Data("""
    {"results":{"a/a-p001":{"status":200,"url":"\(host)/storage/v1/object/public/x/a-p001.webp","preview":true},
                "a/a-p003":{"status":401,"error":"sign in to read","gated":true,"accountRequired":true},
                "b/b-p003":{"status":451,"rightsPending":true},
                "c/c-p003":{"error":"no status"}},"ttl":600}
    """.utf8)
    let out = RRPageAnswer.parseBatch(body)
    try expectEqual(out.count, 3, "an entry with no status is dropped")
    try expectEqual(RRAccess.classify(out["a/a-p003"]), .accountOpen)
    try expectEqual(RRAccess.classify(out["b/b-p003"]), .rightsPending)
    try expectEqual(RRPageOutcome.decide(try require(out["a/a-p001"])), .page(URL(string: "\(host)/storage/v1/object/public/x/a-p001.webp")!))
    try expectEqual(RRPageAnswer.parseBatch(Data("[]".utf8)).count, 0)
    try expectEqual(RRPageAnswer.parseBatch(Data("nope".utf8)).count, 0)
}

func readingRequests() throws {
    let feed = RRAPI.catalogueRequest(offset: 1000)
    try expectEqual(feed.httpMethod, "POST")
    try expectEqual(feed.url?.host, KJConfig.supabase.host)
    try expectEqual(feed.url?.path, "/rest/v1/rpc/reading_room_catalogue")
    let query = feed.url?.query ?? ""
    try expect(query.contains("order=collection_slug.asc") && query.contains("limit=1000") && query.contains("offset=1000"), query)
    try expectEqual(feed.value(forHTTPHeaderField: "apikey"), KJConfig.anonKey)
    try expectEqual(feed.value(forHTTPHeaderField: "Authorization"), "Bearer \(KJConfig.anonKey)")
    // Every request the Reading Room makes carries the public key and nothing else of ours.
    let page = RRAPI.pageRequest(path: "a/a-p001", size: "full", accessToken: nil)
    try expectEqual(page.url, RRAPI.pageFunction)
    try expectEqual(page.value(forHTTPHeaderField: "Authorization"), "Bearer \(KJConfig.anonKey)")
    let signed = RRAPI.pageRequest(path: "a/a-p001", size: "full", accessToken: "viewer-token")
    try expectEqual(signed.value(forHTTPHeaderField: "Authorization"), "Bearer viewer-token")
    try expectEqual(signed.value(forHTTPHeaderField: "apikey"), KJConfig.anonKey)
    let sent = try jsonObject(String(decoding: try require(signed.httpBody), as: UTF8.self))
    try expectEqual(sent["path"] as? String, "a/a-p001")
    try expectEqual(sent["size"] as? String, "full")
    // A batch is capped at what the function takes.
    let paths = (0..<100).map { "a/a-p\($0)" }
    let batch = RRAPI.batchRequest(paths: paths, size: "sm", accessToken: nil)
    let sentBatch = try jsonObject(String(decoding: try require(batch.httpBody), as: UTF8.self))
    try expectEqual((sentBatch["paths"] as? [String])?.count, 64)
    // Reads only: the one POST to the database is an RPC that answers a question.
    for request in [RRAPI.rightsRequest(), RRAPI.provenanceRequest(offset: 0), RRAPI.sensitiveRequest(collection: "x")] {
        try expectEqual(request.httpMethod, "GET")
    }
    let numbers = RRAPI.pageNumbersRequest(prefix: "a/a")
    try expectEqual(numbers.url?.path, "/rest/v1/rpc/rr_issue_pages")
    // The warned-pages query asks for visible pages in the one state that warns, and a slug cannot break out of it.
    let warned = RRAPI.sensitiveRequest(collection: "a&hide=eq.true").url?.absoluteString ?? ""
    try expect(warned.contains("hide=eq.false") && warned.contains("visibility_state=eq.public_warning"), warned)
    try expect(warned.contains("collection_slug=eq.a%26hide%3Deq.true"), warned)
}

func passportSaveRefs() throws {
    // The website writes channel:<slug> first, and an unlike removes every name the channel answers to.
    try expectEqual(PassportSaves.channelRefs(slug: "7tv-cadiz", id: "radio-es-7tv-cadiz", legacyIds: ["old-7tv"]),
                    ["channel:7tv-cadiz", "channel:radio-es-7tv-cadiz", "channel:old-7tv"])
    // No slug: the id stands in. A name the table would refuse is left out, never sent.
    try expectEqual(PassportSaves.channelRefs(slug: nil, id: "ktv-channel-1", legacyIds: nil), ["channel:ktv-channel-1"])
    try expectEqual(PassportSaves.channelRefs(slug: "a b", id: "ok-id", legacyIds: ["x;drop"]), ["channel:ok-id"])
    try expectEqual(PassportSaves.titleRef(slug: "abkari"), "reading-room:abkari")
    try expect(PassportSaves.titleRef(slug: "a&b") == nil, "a slug the table refuses gives no ref")
    try expectEqual(PassportSaves.titleHref(slug: "abkari"), "/reading-room.html?m=abkari")
    try expectEqual(PassportSaves.channelHref(slug: "7tv-cadiz", id: "x"), "/open-frequencies?channel=7tv-cadiz")
}

func passportSaveRequests() throws {
    let user = "0f2b6a1e-1111-4c4c-9a9a-0123456789ab"
    guard let insert = PassportSaves.insertRequest(userId: user, ref: "channel:7tv-cadiz", wing: "receiver", title: "7TV", href: "/open-frequencies?channel=7tv-cadiz", accessToken: "T") else {
        throw Failure(description: "an insert for a good row must be built")
    }
    try expectEqual(insert.httpMethod, "POST")
    try expectEqual(insert.url?.path, "/rest/v1/passport_saves")
    try expectEqual(insert.value(forHTTPHeaderField: "Authorization"), "Bearer T")
    let row = (try JSONSerialization.jsonObject(with: insert.httpBody ?? Data())) as? [String: String] ?? [:]
    try expectEqual(row["object_ref"], "channel:7tv-cadiz")
    try expectEqual(row["user_id"], user)
    try expectEqual(row["wing"], "receiver")
    // The delete names the account and every ref, and nothing else.
    let delete = PassportSaves.deleteRequest(userId: user, refs: ["channel:a", "channel:b"], accessToken: "T")
    try expectEqual(delete?.httpMethod, "DELETE")
    let query = delete?.url?.query?.removingPercentEncoding ?? ""
    try expect(query.contains("user_id=eq.\(user)") && query.contains("object_ref=in.(\"channel:a\",\"channel:b\")"), query)
    // Negative: a malformed account id or an unsafe ref builds no request at all.
    try expect(PassportSaves.listRequest(userId: "x&select=*", accessToken: "T") == nil, "an unsafe user id must not reach the query")
    try expect(PassportSaves.deleteRequest(userId: user, refs: ["channel:a),or(1.eq.1"], accessToken: "T") == nil, "an unsafe ref must not reach the query")
    try expect(PassportSaves.deleteRequest(userId: user, refs: [], accessToken: "T") == nil, "an empty delete is never sent")
}

func chatRoomsGrouped() throws {
    func room(_ slug: String, region: String? = nil, kind: String = "house", category: String = "public", adult: Bool = false, status: String = "approved") -> ChatRoom {
        ChatRoom(slug: slug, label: slug, kind: kind, region: region, country: nil, category: category, adult: adult, description: nil, status: status, slow_mode_seconds: 0)
    }
    // created_at order, as the rooms request returns them
    let rooms = [
        room("khajistan"),
        room("food"),
        room("w4w"),
        room("het4het", category: "partners", adult: true),
        room("m4m"),
        room("t4t"),
        room("lahore-tea", region: "indus", kind: "visitor"),
        room("persia-pending", region: "persia", kind: "visitor", status: "pending"),
        room("grown-ups", adult: true),
    ]
    let groups = ChatRules.grouped(rooms)
    try expectEqual(groups.count, 1, "one list, no region groups")
    // T4T, M4M, W4W first (owner, 2026-10-29), then the rest in the order they were made.
    try expectEqual(groups[0].rooms.map(\.slug), ["t4t", "m4m", "w4w", "khajistan", "food", "lahore-tea"])
    // Never offered: a Partners or adult room, or one the desk has not approved.
    try expectEqual(ChatRules.grouped([room("het4het", category: "partners", adult: true)]).count, 0, "no rooms, no group")
    // A main room still marked 18+ is left out like any other.
    try expect(!ChatRules.grouped([room("t4t", category: "partners", adult: true), room("food")])[0].rooms.contains { $0.slug == "t4t" })
}

func chatRequestsAndRefusals() throws {
    let user = "0f2b6a1e-1111-4c4c-9a9a-0123456789ab"
    try expect(ChatRules.cleaned("   ") == nil, "an empty line is not sent")
    try expect(ChatRules.cleaned(String(repeating: "a", count: 2001)) == nil, "over 2,000 characters is not sent")
    try expectEqual(ChatRules.cleaned("  salaam \n"), "salaam")
    // The table counts code points: a vocalised word is longer than it looks.
    let vocalised = String(repeating: "\u{0628}\u{064E}", count: 1001)   // 1,001 graphemes, 2,002 code points
    try expect(vocalised.count == 1001 && ChatRules.cleaned(vocalised) == nil, "2,002 code points is over the table's limit")
    // An expired sign-in is said as one, not as a ban.
    try expectEqual(ChatRules.explain(status: 401, body: Data("{\"message\":\"JWT expired\"}".utf8)), "Your sign-in has run out. Sign in again under Account.")
    try expectEqual(ChatRules.explain(status: 403, body: Data("new row violates row-level security policy".utf8)), "The room refused that. Booted, banned, slow mode, or the room is not open to you.")
    guard let post = ChatAPI.postRequest(room: "khajistan", body: " hello ", userId: user, handle: "omar", token: "T") else {
        throw Failure(description: "a good line must build a request")
    }
    let row = (try JSONSerialization.jsonObject(with: post.httpBody ?? Data())) as? [String: String] ?? [:]
    try expectEqual(row["body"], "hello")
    try expectEqual(row["kind"], "text")
    try expectEqual(post.value(forHTTPHeaderField: "Authorization"), "Bearer T")
    // Negative: a room or user id that could break out of the query builds no request.
    try expect(ChatAPI.historyRequest(room: "khajistan&select=*", before: nil, token: nil) == nil, "unsafe room slug")
    try expect(ChatAPI.postRequest(room: "khajistan", body: "x", userId: "x),or(1.eq.1", handle: "h", token: "T") == nil, "unsafe user id")
    try expect(ChatAPI.claimHandleRequest(want: "Omar!", token: "T") == nil, "a handle the site refuses is not asked for")
    try expectEqual(ChatAPI.historyRequest(room: "khajistan", before: 120, token: nil)?.url?.query?.contains("id=lt.120"), true)
    // A line the desk hid, or one past its clock, is not shown.
    let hidden = ChatMessage(id: 1, room_slug: "khajistan", author_id: nil, author_handle: nil, body: "x", kind: "text", created_at: "2026-10-06T10:00:00Z", hidden_at: "2026-10-06T10:01:00Z", removed_at: nil, expires_at: nil)
    let expired = ChatMessage(id: 2, room_slug: "khajistan", author_id: nil, author_handle: "a", body: "x", kind: "text", created_at: "2026-10-06T10:00:00Z", hidden_at: nil, removed_at: nil, expires_at: "2026-10-06T11:00:00.000Z")
    try expect(!hidden.isVisible(), "hidden")
    try expect(!expired.isVisible(now: ChatClock.date("2026-10-06T12:00:00Z")!), "expired")
    try expect(expired.isVisible(now: ChatClock.date("2026-10-06T10:30:00Z")!), "not yet expired")
    try expectEqual(hidden.who, "a closed account")
}

func chatModerationPlan() throws {
    func change(_ id: Int64, _ state: String, _ at: String) -> ChatLineState {
        try! JSONDecoder().decode(ChatLineState.self, from: Data("{\"message_id\":\(id),\"state\":\"\(state)\",\"at\":\"\(at)\"}".utf8))
    }
    let row = ChatMessage(id: 7, room_slug: "khajistan", author_id: nil, author_handle: "a", body: "x", kind: "text", created_at: "2026-12-16T09:00:00Z", hidden_at: nil, removed_at: nil, expires_at: nil)
    let start = ChatClock.date("2026-12-16T09:00:00Z")!
    let t1 = "2026-12-16T10:00:01Z", t2 = "2026-12-16T10:00:02Z", t3 = "2026-12-16T10:00:03Z", t4 = "2026-12-16T10:00:04Z"
    // Line 3 hidden, line 7 restored, line 5 hidden, line 7 hidden again: oldest first.
    let ordered = [change(3, "hidden", t1), change(7, "visible", t2), change(5, "hidden", t3), change(7, "hidden", t4)]
    func plan(fetchWorks: Bool, applied: Set<String> = []) -> (steps: [ChatModeration.Step], applied: Set<String>, since: Date) {
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var out: (steps: [ChatModeration.Step], applied: Set<String>, since: Date)!
        Task.detached {
            out = await ChatModeration.plan(ordered, applied: applied, since: start) { _ in fetchWorks ? [row] : nil }
            done.signal()
        }
        done.wait()
        return out
    }
    // The restore of line 7 cannot be fetched: line 5's hide still applies (it used to stop the loop),
    // line 7's later hide waits behind its restore, and the window stops before the restore.
    let failed = plan(fetchWorks: false)
    try expectEqual(failed.steps, [.hide(3), .hide(5)])
    try expectEqual(failed.applied, ["3|\(t1)", "5|\(t3)"])
    try expectEqual(failed.since, ChatClock.date(t1)!)
    // The next poll fetches it: the restore, then the newer hide, in that order; the window moves to the end.
    let retried = plan(fetchWorks: true, applied: failed.applied)
    try expectEqual(retried.steps, [.restore(7, [row]), .hide(7)])
    try expectEqual(retried.since, ChatClock.date(t4)!)
}

/// A chat room's server: two lines, the moderation changes the test sets, and line 8 held back
/// until `release()`, so a report can land while a poll waits for it.
final class StubChatProtocol: URLProtocol, @unchecked Sendable {
    // Set on the test's thread and read on URLSession's own: every access goes through the lock.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var _states = "[]"
    nonisolated(unsafe) private static var _holds = false
    nonisolated(unsafe) private static var _held: StubChatProtocol?
    static var states: String { get { lock.withLock { _states } } set { lock.withLock { _states = newValue } } }
    static var holds: Bool { get { lock.withLock { _holds } } set { lock.withLock { _holds = newValue } } }
    static var isHeld: Bool { lock.withLock { _held != nil } }
    static let line = { (id: Int) in
        "{\"id\":\(id),\"room_slug\":\"khajistan\",\"author_id\":\"\(user)\",\"author_handle\":\"a\",\"body\":\"x\",\"kind\":\"text\",\"created_at\":\"2026-12-25T09:00:00Z\"}"
    }
    static let user = "00000000-0000-0000-0000-000000000001"
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url?.absoluteString ?? ""
        switch request.httpMethod {
        case "POST": answer(201, "")
        case "DELETE": answer(200, "[{\"id\":7}]")
        default:
            if url.contains("chat_message_state") { answer(200, Self.states)
            } else if url.contains("id=eq.7") { answer(200, "[\(Self.line(7))]")
            } else if url.contains("id=eq.8") {
                let waits = Self.lock.withLock { if Self._holds { Self._held = self }; return Self._holds }
                if !waits { answer(200, "[\(Self.line(8))]") }
            } else if url.contains("id=gt.") { answer(200, "[]")
            } else { answer(200, "[\(Self.line(8)),\(Self.line(7))]") }
        }
    }
    static func release() {
        let waiting = lock.withLock { defer { _holds = false; _held = nil }; return _held }
        waiting?.answer(200, "[\(line(8))]")   // outside the lock: the client calls back
    }
    private func answer(_ status: Int, _ body: String) {
        let reply = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: reply, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// Desk restores of lines 7 and 8 are being read when the viewer reports (or deletes) line 7. The
/// restore of 7 was already fetched, and it put the line back until the next poll.
func aRestoreOnTheWayDoesNotUndoAReportOrADelete() throws {
    /// Runs main-actor work from this synchronous test, for at most ten seconds.
    func finish(_ what: String, _ body: @escaping @MainActor () async throws -> Void) throws {
        nonisolated(unsafe) var result: Result<Void, Error>?
        Task { @MainActor in
            do { try await body(); result = .success(()) } catch { result = .failure(error) }
        }
        let limit = Date().addingTimeInterval(10)
        while result == nil, Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        guard let result else { throw Failure(description: "\(what): not done in 10 s") }
        try result.get()
    }
    func change(_ id: Int, _ state: String, _ second: Int) -> String {
        "{\"message_id\":\(id),\"state\":\"\(state)\",\"at\":\"2026-12-25T10:00:0\(second)Z\"}"
    }
    let room = try decode(ChatRoom.self, "{\"slug\":\"khajistan\",\"label\":\"K\",\"kind\":\"room\",\"status\":\"approved\"}")
    for deletes in [false, true] {
        let act = deletes ? "delete" : "report"
        try finish(act) {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [StubChatProtocol.self]
            let feed = ChatFeed(room: room, config: config) { ("T", StubChatProtocol.user) }
            StubChatProtocol.states = "[\(change(7, "visible", 1)),\(change(8, "visible", 2))]"
            StubChatProtocol.holds = true
            await feed.loadOlder()
            try expectEqual(feed.lines.map(\.id), [7, 8])
            let mine = feed.lines[0]
            // A line sent polls at once: that poll stops at line 8's fetch, with line 7's restore in hand.
            let poll = Task { await feed.send("hello", handle: "a") }
            let limit = Date().addingTimeInterval(5)
            while !StubChatProtocol.isHeld, Date() < limit { try await Task.sleep(for: .milliseconds(5)) }
            try expect(StubChatProtocol.isHeld, "the poll reached line 8")
            if deletes {
                let deleted = await feed.delete(mine)
                try expect(deleted, "deleted")
            } else {
                _ = await feed.report(mine)
            }
            try expectEqual(feed.lines.map(\.id), [8], "gone at once")
            StubChatProtocol.release()
            _ = await poll.value
            try expectEqual(feed.lines.map(\.id), [8], "the older restore does not bring it back after a \(act)")
            // The next poll reads the server's own hide after the restore, and the line stays gone.
            StubChatProtocol.states = "[\(change(7, "visible", 1)),\(change(8, "visible", 2)),\(change(7, "hidden", 3))]"
            _ = await feed.send("hello", handle: "a")
            try expectEqual(feed.lines.map(\.id), [8])
            // Negative: a restore made after it does bring the line back.
            StubChatProtocol.states = "[\(change(7, "hidden", 3)),\(change(7, "visible", 4))]"
            _ = await feed.send("hello", handle: "a")
            try expectEqual(feed.lines.map(\.id), [7, 8], "a newer restore")
        }
    }
}

func chatMediaLines() throws {
    func line(_ kind: String, _ ref: String?) -> ChatMessage {
        ChatMessage(id: 9, room_slug: "khajistan", author_id: nil, author_handle: "a", body: "[gif]", kind: kind, created_at: "2026-10-06T10:00:00Z", hidden_at: nil, removed_at: nil, expires_at: nil, asset_ref: ref)
    }
    // The two kinds the room draws as pictures, as kj-chat.js writes them.
    try expectEqual(ChatMedia.of(line("gif", "gif:Lollywood_dance-01.gif")),
                    .gif(URL(string: "https://qojysegeddztsxdmhjfb.supabase.co/storage/v1/object/public/video-gifs/Lollywood_dance-01.gif")!))
    try expectEqual(ChatMedia.of(line("pnv", "pnv:da:12345")), .archive(key: "da:12345"))
    // Negative: a name the site's picker would not offer, a kind and ref that disagree, no ref, and text.
    for ref in ["gif:../secret.gif", "gif:a/b.gif", "gif:.gif", "gif:x.png", "gif:", "pnv:x.gif", "x.gif"] {
        try expect(ChatMedia.of(line("gif", ref)) == nil, ref)
    }
    for ref in ["pnv:", "gif:x.gif", "pnv:a b", "pnv:" + String(repeating: "k", count: 201)] {
        try expect(ChatMedia.of(line("pnv", ref)) == nil, ref)
    }
    try expect(ChatMedia.of(line("gif", nil)) == nil, "no ref")
    try expect(ChatMedia.of(line("text", "gif:x.gif")) == nil, "a text line is text")
    try expect(ChatMedia.of(line("sticker", "sticker:handle")) == nil, "stickers stay text")
    // A 10 ms GIF delay plays at 100 ms, as in a browser; a real delay is kept.
    try expectEqual(ChatMedia.gifDelay(0.01), 0.1)
    try expectEqual(ChatMedia.gifDelay(nil), 0.1)
    try expectEqual(ChatMedia.gifDelay(.nan), 0.1)
    try expectEqual(ChatMedia.gifDelay(0.04), 0.04)
    // The column is read when the server sends it and is absent from older rows.
    let decoded = try JSONDecoder().decode([ChatMessage].self, from: Data("""
    [{"id":1,"room_slug":"k","author_id":null,"author_handle":"a","body":"[gif]","kind":"gif","asset_ref":"gif:x.gif","created_at":"2026-10-06T10:00:00Z","hidden_at":null,"removed_at":null,"expires_at":null},
     {"id":2,"room_slug":"k","author_id":null,"author_handle":"a","body":"hi","kind":"text","created_at":"2026-10-06T10:00:00Z","hidden_at":null,"removed_at":null,"expires_at":null}]
    """.utf8))
    try expectEqual(decoded.map(\.asset_ref), ["gif:x.gif", nil])
    try expect(ChatAPI.historyRequest(room: "khajistan", before: nil, token: nil)?.url?.query?.contains("asset_ref") == true, "history asks for asset_ref")
    // One Pics/Vids row by its key, encoded.
    let request = PnvAPI.rowRequest(mediaKey: "da:1 2")
    try expect(request.url?.absoluteString.hasSuffix("media_key=eq.da%3A1%202&limit=1") == true, request.url?.absoluteString ?? "")
}

func readingAnswerReuse() throws {
    func answer(_ status: Int, ttl: Int? = nil) -> RRPageAnswer {
        var object: [String: Any] = [:]
        if let ttl { object["ttl"] = ttl }
        return RRPageAnswer(status: status, object: object)
    }
    try expectEqual(answer(200, ttl: 600).reuseFor, 480)
    try expectEqual(answer(200, ttl: 300).reuseFor, 290)
    try expect(answer(200, ttl: 5).reuseFor == nil, "a URL about to expire is not reused")
    // An allowed page is rechecked before its URL runs out, however short the grant.
    try expectEqual(answer(200, ttl: 600).renewAfter, 480)
    try expectEqual(answer(200, ttl: 300).renewAfter, 290)
    try expectEqual(answer(200, ttl: 5).renewAfter, 2.5)
    try expectEqual(answer(200, ttl: 1).renewAfter, 0.5)
    try expect(answer(200, ttl: 0).renewAfter > 0, "a spent grant is not rechecked in a tight loop")
    try expectEqual(answer(451).reuseFor, 480)
    try expectEqual(answer(401).reuseFor, 60)
    try expectEqual(answer(403).reuseFor, 60)
    for status in [400, 404, 408, 429, 500, 503] {
        try expect(answer(status).reuseFor == nil, "status \(status) is not a decision and must not be reused")
    }
}

func flightChoiceByTuneTime() throws {
    let flights: [(name: String, length: Double)] = [("swerve", 4.04), ("hover", 4.67), ("loop", 8.04), ("twirl", 9.46)]
    try expectEqual(FlightChoice.pool(flights, expected: 2.5), ["swerve", "hover"])
    try expectEqual(FlightChoice.pool(flights, expected: 4.3), ["loop"])
    try expectEqual(FlightChoice.pool(flights, expected: 6.5), ["loop"])
    try expectEqual(FlightChoice.pool(flights, expected: 8.3), ["twirl"])
    // Longer than any flight, or no sensible number at all: the longest, never nothing.
    try expectEqual(FlightChoice.pool(flights, expected: 20), ["twirl"])
    try expectEqual(FlightChoice.pool(flights, expected: .nan), ["twirl"])
    try expectEqual(FlightChoice.pool([], expected: 2.5), [])
    // Every flight in a pool takes its turn, and none flies twice running.
    let three = ["a", "b", "c"]
    var flown: [String] = []
    var last: String?
    for _ in 0..<6 { last = FlightChoice.next(in: three, after: last); flown.append(last!) }
    try expectEqual(flown, ["a", "b", "c", "a", "b", "c"])
    try expectEqual(FlightChoice.next(in: ["only"], after: "only"), "only")
    try expectEqual(FlightChoice.next(in: three, after: "gone"), "a")
    // The running time: the first reading stands, then half and half. A channel that tunes
    // quickly after one slow start comes back to the short flights.
    try expectEqual(FlightChoice.blend(nil, 6.0), 6.0)
    var t = FlightChoice.blend(nil, 6.0)
    for _ in 0..<4 { t = FlightChoice.blend(t, 0.6) }
    try expect(FlightChoice.pool(flights, expected: t) == ["swerve", "hover"], "after four quick tunes (\(t) s) the short flights return")
}

func readingPageMap() throws {
    // 1...N changes nothing.
    let same = RRPageMap.resolve([1, 2, 3, 4], declared: 4)
    try expectEqual(same.pages, 4)
    try expect(same.map == nil)
    // A page taken off the shelf leaves a hole: position 3 shows stored page 4, and the count is the live count.
    let hole = RRPageMap.resolve([1, 2, 4, 5], declared: 5)
    try expectEqual(hole.pages, 4)
    try expectEqual(hole.map, [1, 2, 4, 5])
    try expectEqual(RRPageMap.stored(3, map: hole.map), 4)
    try expectEqual(RRPageMap.stored(99, map: hole.map), 5, "a position past the end is clamped")
    try expectEqual(RRPageMap.stored(0, map: hole.map), 1)
    // No rows is an unindexed issue: 1...N as declared. A failed request is the same.
    try expectEqual(RRPageMap.resolve([], declared: 7).pages, 7)
    try expectEqual(RRPageMap.resolve(nil, declared: 7).pages, 7)
    try expect(RRPageMap.resolve(nil, declared: 7).map == nil)
    try expectEqual(RRPageMap.stored(5, map: nil), 5)
    try expectEqual(RRAPI.pageNumbers(from: Data("[1,2,3]".utf8)), [1, 2, 3])
    try expect(RRAPI.pageNumbers(from: Data(#"{"error":"x"}"#.utf8)) == nil)
}

func readingContentWarnings() throws {
    let data = Data("""
    [{"resource_endpoint":"a/a-p004","sensitive_flags":["blood","dead_body","blood"]},
     {"resource_endpoint":"a/a-p005","sensitive_flags":[]},
     {"resource_endpoint":"a/a-p006","sensitive_flags":null},
     {"resource_endpoint":"a/a-p007","sensitive_flags":["weapon"]}]
    """.utf8)
    let flags = RRSensitive.flags(from: data)
    try expectEqual(Set(flags.keys), ["a/a-p004", "a/a-p007"], "a page with no flags is not warned")
    try expectEqual(RRSensitive.sentence(try require(flags["a/a-p004"])), "This page shows blood and a dead body.")
    try expectEqual(RRSensitive.sentence(["war_casualty", "graphic_violence", "nudity"]), "This page shows war casualties, graphic violence and nudity.")
    try expectEqual(RRSensitive.sentence(["weapon"]), "This page shows a weapon.")
    try expectEqual(RRSensitive.sentence(["something_new"]), "This page shows something new.")
    try expectEqual(RRSensitive.phrase([]), "material some readers will not want to see unannounced")
    try expectEqual(RRSensitive.flags(from: Data("nope".utf8)).count, 0)
}

func readingShelves() throws {
    func title(_ slug: String, region: String = "indus", issues: Int = 2, pages: Int = 10) -> RRTitle {
        RRTitle(slug: slug, name: slug, native: "", region: region, memberSlugs: [slug],
                issues: (0..<issues).map { RRIssue(slug: slug, id: "\($0)", label: "L", pages: pages, index: $0) })
    }
    let index = try require(RRModuleIndex.parse(Data("""
    {"modules":[{"key":"arabic","name":"Arabic","native":"x"},{"key":"urdu","name":"Urdu","native":null},{"key":"pashto","name":"Pashto"}],
     "shelves":[{"key":"children","name":"Children"},{"key":"romance","name":"Romance"},{"key":"cinema","name":"Cinema & Showbusiness"}],
     "assign":{"a":{"module":"urdu","shelf":"cinema"},"b":{"module":"urdu","shelf":"children"},"c":{"module":"urdu","shelf":"romance"},
               "d":{"module":"arabic","shelf":"mystery"},"e":{"module":"urdu"},"f":{"module":null,"shelf":"cinema"},"h":{"module":"pashto","shelf":"romance"}}}
    """.utf8)))
    let titles = [title("a"), title("b"), title("c"), title("d"), title("e"), title("f"), title("g"), title("h")]
    let tabs = RRShelves.tabs(titles: titles, index: index, rights: ["b"])
    // Tabs follow the index's order, a language with nothing is not a tab, Unfiled closes the list.
    try expectEqual(tabs.map(\.id), ["arabic", "urdu", "unfiled"], "pashto holds only a romance title: no tab with a count and no rows")
    try expectEqual(tabs[1].rows.map(\.id), ["children", "cinema", "unfiled"], "the index's shelf order, romance not offered, no shelf last")
    try expectEqual(tabs[1].rows.map(\.name), ["Children", "Cinema & Showbusiness", "Unfiled"])
    try expectEqual(tabs[0].rows.map(\.name), ["Mystery"], "a shelf the index does not define is named from its key, never printed raw")
    try expectEqual(tabs[2].rows[0].titles.map(\.slug), ["f", "g"], "no module, or none that exists, is unfiled")
    // Figures: the room's three, rights-held titles named beside and left out of them.
    try expectEqual(tabs[1].depth, "2 titles \u{00B7} 4 issues \u{00B7} 40 pages \u{00B7} 1 cover-only, pending rights", "urdu shows a, b (held), e; c is on the romance shelf, which is not offered, so it is not counted")
    try expectEqual(RRShelves.depthLine([title("a", issues: 1, pages: 1)], rights: []), "1 title \u{00B7} 1 issue \u{00B7} 1 pages")
    try expectEqual(RRShelves.depthLine([title("a", issues: 1, pages: 0)], rights: []), "1 title \u{00B7} 1 issue", "no pages, no pages figure")
    // Without the index: one tab, a row per region, west to east, the unlabelled last.
    let flat = RRShelves.tabs(titles: [title("p", region: "persia"), title("m", region: "levant"), title("i", region: "indus"), title("z", region: "mars")],
                              index: nil, rights: [])
    try expectEqual(flat.count, 1)
    try expectEqual(flat[0].rows.map(\.name), ["Mashriq", "Persia", "Indus", "Other"])
    try expectEqual(RRShelves.tabs(titles: [], index: nil, rights: []).count, 0)
    // The index must carry modules to be one.
    try expect(RRModuleIndex.parse(Data(#"{"modules":[],"shelves":[],"assign":{}}"#.utf8)) == nil)
    try expect(RRModuleIndex.parse(Data(#"{"modules":[{"key":"a","name":"A"}]}"#.utf8)) == nil)
    // Region words: a finer token answers to its umbrella; a token under none is blank.
    try expectEqual(RRRegions.label("levant"), "Mashriq")
    try expectEqual(RRRegions.label("maghreb"), "Maghreb")
    try expectEqual(RRRegions.label("mashriq"), "")
    try expectEqual(RRRegions.label("iran"), "Persia")
    try expectEqual(RRRegions.label("unknown"), "")
    try expectEqual(RRRegions.label("hindustan"), "Delhi \u{00B7} Awadh")
}

func readingWords() throws {
    let paid = RRWords.membersGate(titleName: "Filmart", issueLabel: "June 1962", pages: 80)
    try expectEqual(paid.heading, "Membership required")
    try expect(paid.text.hasPrefix("You've read the free preview \u{2014} the first 2 pages of \u{201C}Filmart\u{201D} (June 1962). The full issue runs 80 pages"), paid.text)
    try expect(RRWords.membersGate(titleName: "Filmart", issueLabel: "unknown-1", pages: 3).text.contains("\u{201C}Filmart\u{201D}. The full"), "an unknown label is not printed")
    // Membership is not sold on the TV (owner, 2026-10-06): the gate sends the viewer to the
    // website and quotes no price.
    try expect(paid.text.contains("khajistan.com"), paid.text)
    try expect(!paid.text.lowercased().contains("scan"), "no code to scan since 2026-10-06")
    try expect(!paid.text.contains("$") && !paid.text.contains("All Access"), paid.text)
    let account = RRWords.accountGate(titleName: "Censor", issueLabel: "", pages: 2)
    try expectEqual(account.heading, "Free to read \u{2014} sign in to continue")
    try expect(account.text.hasSuffix("All 2 pages are free \u{2014} a Khajistan account is all it takes. No Pass, no payment."), account.text)
    try expect(RRWords.rightsBody(issueCount: 3, khajistanScanned: true).hasPrefix("Khajistan has digitised and preserved all 3 issues of this title."))
    try expect(RRWords.rightsBody(issueCount: 1, khajistanScanned: true).hasPrefix("Khajistan has digitised and preserved the one issue of this title."))
    try expect(RRWords.rightsBody(issueCount: 3, khajistanScanned: false).hasPrefix("All 3 issues of this title are preserved."))
    try expect(RRWords.rightsBody(issueCount: 1, khajistanScanned: false).hasPrefix("The one issue of this title is preserved."))
    try expect(RRWords.rightsBody(issueCount: 2, khajistanScanned: false).hasSuffix("until rights for this material are cleared."))
    try expectEqual(RRWords.depth(issues: 1, pages: 5, held: true), "1 issue \u{00B7} 5 pages preserved, cover only")
    try expectEqual(RRWords.depth(issues: 2, pages: 0, held: false), "2 issues")
    try expectEqual(RRWords.missingPage(4), "Page 4 unavailable \u{2014} not yet in the archive")
    // The Avoid list holds for what the app says in its own voice.
    let own = [RRWords.lede, RRWords.residencyText, RRWords.researchersAsk, RRWords.signInDoor]
    for line in own { try expect(!line.lowercased().contains("this matters"), line) }
}

func readingProvenance() throws {
    func row(_ source: String?, _ upstream: String?) -> RRProvenanceRow { RRProvenanceRow(collection_slug: "x", provenance_source: source, source_upstream: upstream) }
    try expect(RRProvenance.isKhajistanScan(row("Khajistan scan", nil)))
    try expect(RRProvenance.isKhajistanScan(row("Digitized by Khajistan \u{2014} Arvin Sehhatigdiri, Istanbul, Turkey", nil)))
    try expect(RRProvenance.isKhajistanScan(row("KHAJISTAN", "")))
    try expect(!RRProvenance.isKhajistanScan(row("Khajistan scan", "ia:some-item")), "received from upstream is not ours")
    try expect(!RRProvenance.isKhajistanScan(row("ACKU", nil)))
    try expect(!RRProvenance.isKhajistanScan(row(nil, nil)), "no line is unread, not ours")
    let rows = try require(RRProvenance.rows(from: Data(#"[{"collection_slug":"a","provenance_source":"ACKU","source_upstream":null},{"nope":1}]"#.utf8)))
    try expectEqual(rows.count, 1)
}


func receiverOpeningDoesNotRestartOrOverrideIntent() throws {
    var opening = ReceiverOpeningPlayback()
    try expect(opening.begin(active: true, ready: false, explicitDestination: false) == nil)
    let ticket = opening.begin(active: true, ready: true, explicitDestination: false)!
    try expect(opening.admits(ticket))
    try expect(opening.begin(active: true, ready: true, explicitDestination: false) == nil, "render/player dismissal must not restart")
    opening.manualInteraction()
    try expect(!opening.admits(ticket), "pending automatic surf cannot override manual navigation")
    try expect(opening.begin(active: true, ready: true, explicitDestination: false) == nil)
    _ = opening.begin(active: false, ready: true, explicitDestination: false)
    try expect(opening.begin(active: true, ready: true, explicitDestination: false) != nil, "new Receiver visit starts once")
    var linked = ReceiverOpeningPlayback()
    try expect(linked.begin(active: true, ready: true, explicitDestination: true) == nil)
    try expect(linked.begin(active: true, ready: true, explicitDestination: false) == nil, "clearing a deep link does not trigger shuffle")
}

func receiverCaptionsRespectDeniedRights() throws {
    var channel = try eligibilityChannel("caption-rights")
    channel.captionsDenied = true
    try expect(!CaptionRules.eligible(channel, detected: nil, accuracy: nil))
    try expectEqual(CaptionRules.parkedReason(channel, detected: nil, accuracy: nil), "Captions are unavailable for this channel.")
    let data = Data(#"{"id":"rights","name":"Rights","mediaType":"tv","streams":[],"captionsDenied":true}"#.utf8)
    let decoded = try JSONDecoder().decode(Channel.self, from: data)
    try expectEqual(decoded.captionsDenied, true, "payload rights refusal must be decoded")
}

func captionContinuationRejectsStalePaidWork() throws {
    let captured = CaptionContinuation(generation: 4, channelID: "channel-a", sessionID: "session-a")
    try expect(captured.admits(generation: 4, channelID: "channel-a", sessionID: "session-a", on: true, cancelled: false))
    try expect(!captured.admits(generation: 5, channelID: "channel-a", sessionID: "session-a", on: true, cancelled: false), "off/on while refreshing token invalidates old work")
    try expect(!captured.admits(generation: 4, channelID: "channel-b", sessionID: "session-a", on: true, cancelled: false), "channel change blocks dispatch")
    try expect(!captured.admits(generation: 4, channelID: "channel-a", sessionID: "session-b", on: true, cancelled: false), "new billing session blocks dispatch")
    try expect(!captured.admits(generation: 4, channelID: "channel-a", sessionID: "session-a", on: false, cancelled: false), "off blocks dispatch and response consumption")
    try expect(!captured.admits(generation: 4, channelID: "channel-a", sessionID: "session-a", on: true, cancelled: true), "cancelled translation cannot dispatch")
}

func receiverPauseInvalidatesPendingResolver() throws {
    var intent = ReceiverTuneIntent()
    let initial = intent.begin()
    try expect(intent.admits(initial))
    intent.cancel()
    try expect(!intent.admits(initial), "first Pause during connection prevents a late resolve from attaching")
    let resumed = intent.begin()
    try expect(intent.admits(resumed), "explicit Play permits a new resolve")
    try expect(!intent.admits(initial), "old readiness cannot join the new play intent")
    let changed = intent.begin()
    try expect(!intent.admits(resumed), "channel change invalidates old resolver")
    intent.cancel()
    try expect(!intent.admits(changed), "pause during channel change blocks incoming playback")
}

/// The app's direction rule is the site's: the same region set, read out of reading-room-app.js,
/// and the per-issue override both ways.
func readingDirectionMatchesTheSite() throws {
    let js = String(decoding: try realFile("scripts/reading-room-app.js"), as: UTF8.self)
    let start = try require(js.range(of: "const RR_RTL_REGIONS = new Set(["), "RR_RTL_REGIONS in reading-room-app.js")
    let block = String(js[start.upperBound...].prefix { $0 != "]" })
    let site = Set(block.components(separatedBy: ",").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \n'\"")) }.filter { !$0.isEmpty })
    try expectEqual(site, RRDirection.rightToLeftRegions)
    try expect(site != RRDirection.rightToLeftRegions.subtracting(["persia"]), "the comparator can fail")
    // Every override the site lists, not only the app's: a slug added or dropped on either side fails.
    let table = try require(js.range(of: "const RR_DIRECTION_BY_ISSUE = {"), "RR_DIRECTION_BY_ISSUE in reading-room-app.js")
    let end = try require(js[table.upperBound...].range(of: "function rrRtlFor"), "end of RR_DIRECTION_BY_ISSUE")
    let body = String(js[table.upperBound..<end.lowerBound])
    var siteExcept = Set<String>()
    for piece in body.components(separatedBy: "new Set([").dropFirst() {
        let list = piece.prefix { $0 != "]" }
        for item in list.components(separatedBy: ",") {
            let slug = item.trimmingCharacters(in: CharacterSet(charactersIn: " \n'\""))
            if !slug.isEmpty { siteExcept.insert(slug) }
        }
    }
    try expectEqual(siteExcept, RRDirection.byIssue.values.reduce(into: Set<String>()) { $0.formUnion($1.except) })
    try expect(body.contains("'molla-nasraddin': {\n    ltr: true"), "the site's Molla Nasredin default is left to right")
}

func readingDirectionRules() throws {
    func title(_ slug: String, _ region: String) -> RRTitle {
        RRTitle(slug: slug, name: slug, native: "", region: region, memberSlugs: [slug], issues: [])
    }
    func issue(_ slug: String) -> RRIssue { RRIssue(slug: slug, id: "1", label: "", pages: 4, index: 0) }
    try expect(RRDirection.isRightToLeft(title("kayhan", "persia"), nil), "Persia reads right to left")
    try expect(!RRDirection.isRightToLeft(title("ses", "anatolia"), nil), "Anatolia reads left to right")
    let molla = title("molla-nasraddin", "persia")
    try expect(!RRDirection.isRightToLeft(molla, issue("molla-nasraddin-3-molla-nasredin-1911-1-2")), "the reprint runs left to right")
    try expect(RRDirection.isRightToLeft(molla, issue("molla-nasraddin-3-molla-nasredin-1906-1-39")), "the 1906 volume runs right to left")
}

/// Every product of the real catalogue stands on the shelf the website's own code puts it on
/// (scripts/bazaar-shelf-fixture.mjs runs kj-typetag.js and writes KJ_BAZAAR_EXPECTED).
func bazaarShelvesMatchTheSite() throws {
    guard let expectedPath = ProcessInfo.processInfo.environment["KJ_BAZAAR_EXPECTED"] else {
        throw Skip(reason: "set KJ_BAZAAR_EXPECTED (scripts/bazaar-shelf-fixture.mjs writes it)")
    }
    let catalogue = try JSONDecoder().decode(BazaarCatalogue.self, from: try realFile(Bazaar.cataloguePath))
    let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: expectedPath))) as? [String: Any] ?? [:]
    let expected = raw.mapValues { $0 as? String }
    try expectEqual(expected.count, catalogue.products.count, "the fixture covers the same catalogue")
    // The same products, not only the same number: a stale key would read as an unshelved nil below.
    try expectEqual(Set(expected.keys), Set(catalogue.products.map(\.h)), "the fixture's keys are the catalogue's")
    var mismatched: [String] = []
    for product in catalogue.products {
        let mine = Bazaar.shelf(product)?.rawValue
        if mine != (expected[product.h] ?? nil) { mismatched.append(product.h) }
    }
    try expect(mismatched.isEmpty, "\(mismatched.count) shelves differ, e.g. \(mismatched.prefix(5))")
    try expect(catalogue.products.contains { Bazaar.shelf($0) != nil }, "the shelf is not empty")
}

func bazaarRules() throws {
    func product(_ type: String?, _ title: String, tags: [String] = [], pp: Double? = 18, pd: Double? = nil, o: Int? = nil, so: Int? = nil, image: String? = "https://cdn.shopify.com/s/files/1/x.jpg") -> BazaarProduct {
        BazaarProduct(h: "h", t: title, i: image, p: pp, c: "USD", pt: type, r: nil, l: nil, tags: tags, pp: pp, pd: pd, so: so, o: o)
    }
    try expectEqual(Bazaar.shelf(product("T-Shirt", "Lollywood Tee")), .apparel)
    try expectEqual(Bazaar.shelf(product("Poster", "Film poster", o: 1)), nil, "an original holding is not sold on the Bazaar")
    try expectEqual(Bazaar.shelf(product("Book", "A Press title")), nil, "printed matter is not on the Bazaar")
    try expectEqual(Bazaar.shelf(product("Apparel & Accessories", "Mujra Masti Iron-on Embroidered Patch")), nil, "a patch typed apparel is retired")
    try expectEqual(Bazaar.shelf(product("Accessories", "I Am Pure Canvas Tote Bag")), .objects, "a canvas tote bag is still for sale")
    try expectEqual(Bazaar.shelf(product("Paper products", "Allah Hoo", tags: ["type:sticker"])), .stickers)
    try expectEqual(Bazaar.shelf(product("Home Decor", "Maula Jatt Movie Poster \u{2014} Metal Panel")), .objects, "metal stays an object")
    try expectEqual(Bazaar.shelf(product("Home Decor", "Maula Jatt Matte Print")), .prints)
    try expectEqual(Bazaar.shelf(product("Stickers", "Sticker", pp: nil, pd: 3)), nil, "digital-only leaves the shelf")
    try expectEqual(Bazaar.shelf(product("Stickers", "Sticker", image: nil)), nil, "no image, no card")
    try expectEqual(Bazaar.priceLine(product("Poster", "x", pp: 18)), "$18")
    try expectEqual(Bazaar.priceLine(product("Poster", "x", pp: 4.5)), "$4.50")
    try expectEqual(Bazaar.priceLine(product("Poster", "x", pp: 2800)), "$2,800")
    try expectEqual(Bazaar.priceLine(product("Poster", "x", pp: 2800.01)), "Price on request")
    try expectEqual(Bazaar.priceLine(product("Poster", "x", so: 1)), "Sold out")
    try expect(Bazaar.imageURL("assets/products/350cabf9dbe894ad.webp") != nil)
    try expectEqual(Bazaar.imageURL("https://evil.example/s/files/x.jpg"), nil)
    try expectEqual(Bazaar.imageURL("assets/products/../../x.webp\u{0000}"), nil)
    try expectEqual(Bazaar.imageURL("https://cdn.shopify.com/s/files/1/a.jpg?v=2", width: 320)?.absoluteString,
                    "https://cdn.shopify.com/s/files/1/a.jpg?v=2&width=320")
    try expectEqual(ShopStorefront.safeCheckout("https://khajistan.myshopify.com/cart/c/abc?key=1")?.absoluteString,
                    "https://khajistan.myshopify.com/cart/c/abc?key=1&skip_shop_pay=true")
    try expectEqual(ShopStorefront.safeCheckout("https://khajistan.myshopify.com.evil.example/cart"), nil)
    try expectEqual(ShopStorefront.safeCheckout("http://khajistan.com/checkouts/1"), nil)
    try expectEqual(ShopStorefront.productAnswer(from: Data(#"{"data":{"product":null}}"#.utf8)), .notForSale, "an unpublished product is not a fault")
    try expectEqual(ShopStorefront.productAnswer(from: Data(#"{"errors":[{"message":"x"}]}"#.utf8)), .unreadable, "an error is not 'not for sale'")
    // A variant carries its own picture when the shop links one, and decodes without one (owner 2026-11-27).
    let framed = Data(#"{"data":{"product":{"title":"P","descriptionHtml":null,"images":{"nodes":[{"url":"https://cdn.example/a.jpg"}]},"variants":{"nodes":[{"id":"v1","title":"50 × 70 cm, oak frame","availableForSale":true,"price":{"amount":"90.0","currencyCode":"USD"},"image":{"url":"https://cdn.example/oak.jpg"}},{"id":"v2","title":"50 × 70 cm","availableForSale":true,"price":{"amount":"50.0","currencyCode":"USD"},"image":null}]}}}}"#.utf8)
    guard case .found(let product) = ShopStorefront.productAnswer(from: framed) else { throw Failure(description: "a product with variant pictures did not decode") }
    try expectEqual(product.variants.first?.image?.url, URL(string: "https://cdn.example/oak.jpg"))
    try expectEqual(product.variants.last?.image, nil, "an option with no picture keeps none")
    let errors = Data(#"{"data":{"cartCreate":{"cart":null,"userErrors":[{"message":"Sold out"}]}}}"#.utf8)
    try expectEqual(ShopStorefront.checkout(from: errors), .failure(.refused("Sold out")))
    let ok = Data(#"{"data":{"cartCreate":{"cart":{"checkoutUrl":"https://khajistan.com/cart/c/1"},"userErrors":[]}}}"#.utf8)
    try expectEqual(ShopStorefront.checkout(from: ok), .success(URL(string: "https://khajistan.com/cart/c/1?skip_shop_pay=true")!))
}

/// Every database decodes from its real file and keeps every record the file holds, counted by a
/// different route than the reader's: the raw JSON array, or the censor page's <article> blocks.
/// Fixed counts went stale as the site grew (censor 52 to 253 after the one-database merge,
/// 2026-11-28; dramas 1,599 to 1,625; Sex Fury 65 to 381), so the file is the answer.
func databasesDecodeTheRealFiles() throws {
    func records(_ db: ArchiveDatabase) throws -> [DBRecord] {
        try db.records(try db.paths.map { try realFile($0) })
    }
    // nil: the file is a top-level array; else the key of the array.
    let keys: [ArchiveDatabase: String?] = [
        .pakistanMusic: nil, .nationalBroadcasts: "services", .arabicMusic: "records", .persianMusic: "records",
        .iranianCinema: nil, .pakistaniCinema: nil, .turkishCinema: "records", .screenMarks: "records",
        .pakistaniDramas: nil, .censorCertificates: nil,
    ]
    func held(_ db: ArchiveDatabase) throws -> Int {
        let data = try realFile(db.paths[0])
        if db == .censorCertificates {
            let html = String(decoding: data, as: UTF8.self)
            return try NSRegularExpression(pattern: "<article[\\s>]").numberOfMatches(in: html, range: NSRange(html.startIndex..., in: html))
        }
        let root = try JSONSerialization.jsonObject(with: data)
        let list = (keys[db] ?? nil).map { (root as? [String: Any])?[$0] } ?? root
        return try require(list as? [Any], "\(db.title): no record array").count
    }
    // Every count is checked before any failure, so one run names all that drifted.
    var drifted: [String] = []
    for db in keys.keys.sorted(by: { $0.title < $1.title }) {
        let all = try records(db), count = try held(db)
        if all.count != count { drifted.append("\(db.title): read \(all.count) of \(count)") }
        // A floor written here, not read from the file: a truncated file is not a database.
        if all.count < 50 { drifted.append("\(db.title): only \(all.count)") }
        try expectEqual(Set(all.map(\.id)).count, all.count, "\(db.title) ids are unique")
    }
    try expect(drifted.isEmpty, "record counts: " + drifted.joined(separator: "; "))
    // logos.html shows review == false with an image file, and nothing else.
    let raw = try JSONSerialization.jsonObject(with: try realFile("data/logos.json")) as? [String: Any]
    let shown = ((raw?["records"] as? [[String: Any]]) ?? []).filter { ($0["review"] as? Bool) == false && ($0["image_file"] as? String)?.isEmpty == false }
    let logos = try records(.logos)
    try expectEqual(logos.count, shown.count, "Logos: the page's review rule")
    try expect(logos.contains { $0.image?.path.contains("/thumb/") == true }, "level-2 logos use their WebP thumb")
    try expect(!logos.contains { $0.image?.pathExtension.lowercased() == "svg" }, "no SVG is offered as a picture")
    // The Persian index decodes its dictionaries: no record shows a bare index as a performer.
    let persian = try records(.persianMusic)
    try expect(persian.contains { $0.fields.contains { $0.label == "Performer" && Int($0.value) == nil } })
    // Censor certificates link to their scan in the Reading Room.
    let censor = try records(.censorCertificates)
    try expect(censor.allSatisfy { $0.link?.absoluteString.contains("reading-room?m=censor-records") == true }, "every certificate has its scan")
    try expect(censor.contains { $0.native != nil }, "Urdu titles are read")
}

func databaseQuery() throws {
    func record(_ title: String, _ language: String) -> DBRecord {
        DBRead.make(id: title, title: title, subtitle: [], facets: ["Language": language], fields: [("Performer", "Noor Jehan")], link: nil)!
    }
    let all = [record("Aa Intezar Hai Tera", "Urdu"), record("Sohni Mahiwal", "Punjabi"), record("Chan Kithan", "Punjabi")]
    try expectEqual(DBQuery.filter(all, text: "noor intezar", facets: [:]).map(\.title), ["Aa Intezar Hai Tera"], "every word must match")
    try expectEqual(DBQuery.filter(all, text: "", facets: ["Language": "Punjabi"]).count, 2)
    try expectEqual(DBQuery.filter(all, text: "intezar", facets: ["Language": "Punjabi"]).count, 0, "facet and words together")
    try expectEqual(DBQuery.values("Language", in: all).map(\.value), ["Punjabi", "Urdu"])
    func dated(_ title: String, _ year: String?) -> DBRecord {
        DBRead.make(id: title, title: title, subtitle: [], facets: [:], fields: [("Year", year)], link: nil)!
    }
    let years = [dated("b", "1975"), dated("a", nil), dated("c", "1960")]
    try expectEqual(DBQuery.sort(years, by: .newest).map(\.title), ["b", "c", "a"], "newest first, undated last")
    try expectEqual(DBQuery.sort(years, by: .oldest).map(\.title), ["c", "b", "a"], "oldest first, undated last")
    try expectEqual(DBQuery.sort(years, by: .title).map(\.title), ["a", "b", "c"])
    try expectEqual(DBQuery.sort(years, by: .listed).map(\.title), ["b", "a", "c"], "as listed is the file's order")
    try expectEqual(DBRead.text("None"), nil)
    try expectEqual(DBRead.text(NSNumber(value: true)), nil, "a boolean is not a value to show")
    try expectEqual(DBRead.text(["Drama", "None", "Romance"]), "Drama, Romance")
    try expectEqual(DBRead.text(1945.0), "1945")
    try expectEqual(DBRead.year("1979-04-01"), 1979)
    try expectEqual(DBRead.year("0"), nil)
    let coded = DBRead.make(id: "x", title: "T", subtitle: [], facets: [:], fields: [("Status", "strong_source_verified"), ("Path", "a_b/c")], link: nil)!
    try expectEqual(coded.fields.map(\.value), ["strong source verified", "a_b/c"], "only a whole code-style value is spaced")
}

/// The Madrassa reads its sources as the pages do, at the counts site-counts.json states, and an
/// essay's body loses none of its words on the way to blocks.
func madrassaReadsTheRealSources() throws {
    let page = String(decoding: try realFile(MadrassaEntries.pagePath), as: UTF8.self)
    let entries = try require(MadrassaEntries.entries(fromPage: page), "ENTRIES evaluates")
    try expectEqual(entries.count, 15, "the page's reference entries")
    try expect(entries.contains { $0.id == "omar-ali-khan" && ($0.press ?? []).count > 0 })
    try expectEqual(MadrassaEntries.entries(fromPage: "<html>no list here</html>"), nil, "a page without the list is not read as empty")

    let posts = try JSONDecoder().decode([MadrassaPost].self, from: try realFile(MadrassaWritings.feedPath))
    let knowledge = MadrassaWritings.knowledge(posts)
    let counts = try JSONSerialization.jsonObject(with: try realFile("data/site-counts.json")) as? [String: Any]
    let figures = counts?["counts"] as? [String: Int] ?? [:]
    try expectEqual(knowledge.filter(MadrassaWritings.isForensics).count, figures["madrassa_forensics"] ?? -1, "forensics")
    try expectEqual(knowledge.filter { !MadrassaWritings.isForensics($0) }.count, figures["madrassa_writings"] ?? -1, "writings")
    try expect(knowledge.filter(MadrassaWritings.isForensics).allSatisfy { !MadrassaWritings.listTitle($0).lowercased().hasPrefix("archive forensics") })

    func words(_ text: String) -> Int { text.split(whereSeparator: { $0.isWhitespace }).count }
    for post in knowledge {
        let body = post.body ?? ""
        let blocks = ArticleHTML.blocks(body)
        try expect(!blocks.isEmpty, "\(post.handle) has blocks")
        let kept = blocks.reduce(0) { total, block in
            switch block {
            case .heading(let t): return total + words(t)
            case .paragraph(let a), .quote(let a), .item(let a): return total + words(String(a.characters))
            case .row(let cells): return total + cells.reduce(0) { $0 + words($1) }
            case .image, .embed, .rule: return total
            }
        }
        let whole = words(ArticleHTML.text(body))
        try expect(Double(kept) >= Double(whole) * 0.97, "\(post.handle): \(kept) of \(whole) words reach the screen")
    }

    let lughat = try JSONDecoder().decode(LughatFile.self, from: try realFile(Lughat.path))
    try expectEqual(lughat.entries.count, figures["lughat_entries"] ?? -1, "dictionary entries")
    try expectEqual(lughat.entries.filter(Lughat.isSetApart).count, 151, "High and Restricted are set apart, none removed")
}

func articleHTMLRules() throws {
    let blocks = ArticleHTML.blocks(#"<h2>Head</h2><p>One <a href="https://example.org/a">link</a> &amp; more&nbsp;text.</p><script>alert(1)</script><p><img src="https://cdn.shopify.com/x.jpg" alt="A &quot;scan&quot;"></p><blockquote>Said.</blockquote><ul><li>Item</li></ul><p><img src="javascript:x"></p>"#)
    try expectEqual(blocks.count, 5, "script and an unsafe image are dropped, the rest kept")
    let table = ArticleHTML.blocks(#"<div>Loose text</div><table><tr><td><strong>t</strong></td><td>اردو</td></tr></table><iframe src="x"></iframe><audio></audio>"#)
    try expectEqual(table, [.paragraph(AttributedString("Loose text")), .row(["t", "اردو"]), .embed], "div text, a row, one embed note")
    if case .paragraph(let text) = blocks[1] {
        try expectEqual(String(text.characters), "One link & more\u{00A0}text.")
        try expect(text.runs.contains { $0.link == URL(string: "https://example.org/a") }, "the link survives")
    } else { try expect(false, "second block is a paragraph") }
    if case .image(_, let alt) = blocks[2] { try expectEqual(alt, "A \"scan\"") } else { try expect(false, "third block is the image") }
    try expectEqual(ArticleHTML.decodeEntities("&amp;lt; &#1606; &#x645;"), "&lt; \u{0646} \u{0645}", "an escaped entity stays escaped")
    try expectEqual(ArticleHTML.decodeEntities("caf&eacute; &#12a;"), "caf\u{00E9} &#12a;", "a known entity decodes, an unreadable one stays as written")
    try expectEqual(ArticleHTML.attribute("alt", in: #"data-alt="x" alt="Women's rights""#), "Women's rights", "an apostrophe in a quoted value; data-alt is not alt")
    try expectEqual(ArticleHTML.attribute("href", in: "href=https://x"), "https://x", "an unquoted value")
    try expectEqual(ArticleHTML.text("a<br>\nb"), "a\nb", "a source line break beside <br> is not a second break")
    _ = ArticleHTML.inline(#"<a href="x" </a>"#)   // a tag with no closing bracket of its own must not trap
    // A link around a picture leaves no tag text behind (refute pass, 2026-10-27).
    let linked = ArticleHTML.blocks(#"<p><a href="https://cdn.shopify.com/x"><img src="https://cdn.shopify.com/y.jpg"></a></p><p>After.</p>"#)
    try expectEqual(linked, [.image(URL(string: "https://cdn.shopify.com/y.jpg")!, alt: nil), .paragraph(AttributedString("After."))])
    // Text before the first cell does not run into it; a quote or list item keeps its shape around a <p>.
    try expectEqual(ArticleHTML.blocks(#"<table><tr>stray<td>A</td><td>B</td></tr></table>"#), [.paragraph(AttributedString("stray")), .row(["A", "B"])])
    try expectEqual(ArticleHTML.blocks(#"<blockquote><p>Said.</p></blockquote><ul><li><p>Item</p></li></ul>"#),
                    [.quote(AttributedString("Said.")), .item(AttributedString("Item"))])
    try expectEqual(DBRead.text(NSNumber(value: 1e20)), "1e+20", "a number too big for Int is shown, not a crash")
}

func savesFilmAndPnvRefs() throws {
    try expectEqual(PassportSaves.filmRef("zinda-laash"), "tv:zinda-laash")
    try expectEqual(PassportSaves.filmHref("zinda laash"), "/film/zinda%20laash")
    try expectEqual(PassportSaves.pnvRef("abc_123"), "pnv:abc_123")
    try expectEqual(PassportSaves.pnvRef("bad key"), nil, "a key the table's check refuses is not sent")
    let user = "6f0c2d2e-6b57-4e0f-9a64-1d2b3c4d5e6f"
    let pnv = try require(PassportSaves.insertRequest(userId: user, ref: "pnv:abc", wing: PassportSaves.bornDigitalWing, title: nil, href: "/canvas?item=abc", accessToken: "t"))
    let body = try JSONSerialization.jsonObject(with: try require(pnv.httpBody)) as? [String: Any] ?? [:]
    try expect(body["title"] == nil, "a Pics/Vids save carries no title, as the website's")
    try expectEqual(body["wing"] as? String, "born-digital")
    try expect(PassportSaves.deleteRequest(userId: user, refs: ["tv:zinda-laash", "pnv:abc"], accessToken: "t") != nil, "film and Pics/Vids saves can be removed")
    try expectEqual(PassportSaves.deleteRequest(userId: user, refs: ["poster:x"], accessToken: "t"), nil, "a ref this app never writes is not deleted from here")
    let list = try require(PassportSaves.listRequest(userId: user, accessToken: "t")).url?.absoluteString ?? ""
    try expect(list.contains("wing=in.(receiver,reading-room,born-digital,other)"))
}

// MARK: - Live stills: the cache's bound and the plan's throttle

func letterboxCutsBlackBarsAndLeavesDarkPicturesWhole() throws {
    // A 16:9 frame carrying a 4:3 picture: 12 columns of 100, the outer 2 on each side black.
    let pillar = Letterbox.content(rows: Array(repeating: 0.5, count: 9),
                                   columns: [0, 0.01] + Array(repeating: 0.4, count: 8) + [0.02, 0])
    try expectClose(pillar.x, 2.0 / 12); try expectClose(pillar.width, 8.0 / 12)
    try expectClose(pillar.y, 0); try expectClose(pillar.height, 1)
    // Bars top and bottom.
    let box = Letterbox.content(rows: [0, 0.3, 0.3, 0.3, 0.3, 0.3, 0.3, 0.3, 0.3, 0],
                                columns: Array(repeating: 0.3, count: 16))
    try expectClose(box.y, 0.1); try expectClose(box.height, 0.8)
    // Negative: a picture with no bars is untouched.
    let full = Letterbox.content(rows: Array(repeating: 0.3, count: 9), columns: Array(repeating: 0.3, count: 16))
    try expect(full == (0, 0, 1, 1))
    // Negative: a dark scene whose lit part is a small patch is a picture, not a letterbox.
    let night = Letterbox.content(rows: [0, 0, 0, 0, 0.5, 0, 0, 0, 0], columns: Array(repeating: 0.3, count: 16))
    try expect(night == (0, 0, 1, 1))
    // Negative: a night sky over the top 30% with no bar at the foot is one-sided, so kept whole.
    let sky = Letterbox.content(rows: [0.02, 0.03, 0.03] + Array(repeating: 0.4, count: 7),
                                columns: Array(repeating: 0.3, count: 16))
    try expect(sky == (0, 0, 1, 1), "\(sky)")
    // Negative: a logo lighting one pillar leaves the axis whole rather than cutting off-centre.
    // 48 columns, bars of 6 each side, the logo lighting 4 of the right bar's 6.
    let logo = Letterbox.content(rows: Array(repeating: 0.4, count: 27),
                                 columns: Array(repeating: 0, count: 6) + Array(repeating: 0.4, count: 36)
                                     + Array(repeating: 0.2, count: 4) + [0, 0])
    // The same bars with no logo are a pair and are cut.
    let bars = Letterbox.content(rows: Array(repeating: 0.4, count: 27),
                                 columns: Array(repeating: 0, count: 6) + Array(repeating: 0.4, count: 36) + Array(repeating: 0, count: 6))
    try expectClose(bars.x, 6.0 / 48); try expectClose(bars.width, 36.0 / 48)
    try expect(logo == (0, 0, 1, 1), "\(logo)")
    // Negative: an all-black frame is returned whole.
    try expect(Letterbox.content(rows: [0, 0], columns: [0, 0]) == (0, 0, 1, 1))
}

func stillCacheKeepsItsBoundAndDropsTheOldestFirst() throws {
    var cache = StillCache<String>(costLimit: 1000, maxAge: 600)
    for i in 0..<5 { cache.insert("p\(i)", for: "c\(i)", cost: 300, now: Double(i)) }
    // 5 x 300 into 1000: only the last three fit, and the first two went first.
    try expectEqual(cache.count, 3)
    try expectEqual(cache.totalCost, 900)
    try expect(cache.value(for: "c0", now: 5) == nil && cache.value(for: "c1", now: 5) == nil)
    try expectEqual(cache.value(for: "c4", now: 5), "p4")
    // Taking a channel again replaces it and moves it to the back of the queue.
    cache.insert("p2b", for: "c2", cost: 300, now: 6)
    try expectEqual(cache.totalCost, 900)
    cache.insert("p5", for: "c5", cost: 300, now: 7)
    try expect(cache.value(for: "c3", now: 7) == nil, "c3 is now the oldest and goes")
    try expectEqual(cache.value(for: "c2", now: 7), "p2b")
    // Never over the bound, and a still bigger than the whole bound is refused outright.
    cache.insert("huge", for: "big", cost: 1001, now: 8)
    try expect(cache.value(for: "big", now: 8) == nil && cache.totalCost <= 1000)
    // Old stills read as missing; removeAll empties it.
    try expect(cache.value(for: "c5", now: 7 + 601) == nil)
    try expectEqual(cache.value(for: "c5", now: 7 + 600), "p5")
    cache.removeAll()
    try expectEqual(cache.count, 0)
    try expectEqual(cache.totalCost, 0)
}

func stillPlanTakesOneAtATimeSpacedAndCapped() throws {
    var plan = StillPlan()
    let wanted = (0..<30).map { "c\($0)" }
    var have: Set<String> = ["c0"]
    // c0 already has a still: the first taken is c1.
    try expectEqual(plan.next(wanted: wanted, has: { have.contains($0) }, now: 0), "c1")
    // Busy: nothing else starts while one is being taken, however long it takes.
    try expect(plan.next(wanted: wanted, has: { have.contains($0) }, now: 10) == nil)
    plan.finished()
    have.insert("c1")
    // Spaced: not before 1.5 s after the last start.
    var plan2 = StillPlan()
    try expectEqual(plan2.next(wanted: wanted, has: { _ in false }, now: 100), "c0")
    plan2.finished()
    try expect(plan2.next(wanted: wanted, has: { _ in false }, now: 101.4) == nil)
    try expectClose(plan2.wait(now: 101), 0.5)
    try expectEqual(plan2.next(wanted: wanted, has: { _ in false }, now: 101.5), "c1")
    plan2.finished()
    // A channel tried once is not tried again in the visit, even with no still from it.
    try expectEqual(plan2.next(wanted: ["c1", "c2"], has: { _ in false }, now: 103), "c2")
    plan2.finished()
    try expect(plan2.next(wanted: ["c1", "c2"], has: { _ in false }, now: 105) == nil)
    // Capped: twelve in a visit and no more.
    var plan3 = StillPlan()
    var taken: [String] = []
    var now = 0.0
    while now < 1000 {
        if let id = plan3.next(wanted: wanted, has: { _ in false }, now: now) { taken.append(id); plan3.finished() }
        now += 0.5
    }
    try expectEqual(taken.count, StillPlan.perVisit)
    #if os(tvOS)
    try expectEqual(StillPlan.perVisit, 28)
    #else
    try expectEqual(StillPlan.perVisit, 24)
    #endif
    try expect(plan3.exhausted)
    try expectEqual(Set(taken).count, taken.count, "no channel twice")
}

// MARK: - The song on air

func nowPlayingReadsTheRPC() throws {
    try expectEqual(NowPlaying.parse(Data(#"[{"artist":"TLC","title":"No Scrubs","heard_at":"x"}]"#.utf8)), "TLC \u{2013} No Scrubs")
    try expectEqual(NowPlaying.parse(Data(#"[{"artist":null,"title":"Ya Am Al Shal"}]"#.utf8)), "Ya Am Al Shal")
    // Nothing on air is "", which clears the line; an unreadable answer is nil, which keeps it.
    try expectEqual(NowPlaying.parse(Data("[]".utf8)), "")
    try expectEqual(NowPlaying.parse(Data(#"[{"artist":"A","title":"  "}]"#.utf8)), "")
    try expectEqual(NowPlaying.parse(Data(#"{"message":"No API key"}"#.utf8)), nil)
    try expectEqual(NowPlaying.caption(song: "A \u{2013} B", mediaType: "tv"), "Now playing: A \u{2013} B")
    try expectEqual(NowPlaying.caption(song: "", mediaType: "radio"), NowPlaying.unavailable)
    try expectEqual(NowPlaying.caption(song: "", mediaType: "tv"), nil)
}

func houseSongsFindTheSpan() throws {
    let file = #"{"_meta":{},"songs":{"tvx-1":[[80,252,"Walid Sarkis","Ya Am Al Shal"],[300,400,"","Untitled"]]}}"#
    let spans = try require(HouseSongs.decode(Data(file.utf8))?["tvx-1"])
    try expectEqual(spans.count, 2)
    try expectEqual(HouseSongs.song(in: spans, at: 80), "Walid Sarkis \u{2013} Ya Am Al Shal")
    try expectEqual(HouseSongs.song(in: spans, at: 251.9), "Walid Sarkis \u{2013} Ya Am Al Shal")
    // The end is exclusive, the gap between songs is silent, and a span with no artist is the title.
    try expectEqual(HouseSongs.song(in: spans, at: 252), "")
    try expectEqual(HouseSongs.song(in: spans, at: 79.9), "")
    try expectEqual(HouseSongs.song(in: spans, at: 350), "Untitled")
    try expectEqual(HouseSongs.decode(Data("not json".utf8)), nil)
    // A null artist is no artist; a span that does not read is dropped alone, never the file.
    let rough = #"{"songs":{"a":[[1,9,null,"T"],["x",2,"A","B"]],"b":[[0,5,"A","B"]]}}"#
    let read = try require(HouseSongs.decode(Data(rough.utf8)))
    try expectEqual(read["a"], [SongSpan(start: 1, end: 9, artist: "", title: "T")])
    try expectEqual(read["b"]?.count, 1)
    let oops = try require(HouseSongs.decode(Data(#"{"songs":{"a":"oops","b":[[0,5,"A","B"]]}}"#.utf8)))
    try expectEqual(oops["a"], [])
    try expectEqual(oops["b"]?.count, 1)
}

func nowPlayingKeepsThroughMisses() throws {
    var s = NowPlaying.step(kept: "", failures: 0, answer: "A \u{2013} B")
    try expectEqual(s.kept, "A \u{2013} B")
    // Two failed calls keep the song; the third drops it.
    s = NowPlaying.step(kept: s.kept, failures: s.failures, answer: nil)
    s = NowPlaying.step(kept: s.kept, failures: s.failures, answer: nil)
    try expectEqual(s.kept, "A \u{2013} B")
    s = NowPlaying.step(kept: s.kept, failures: s.failures, answer: nil)
    try expectEqual(s.kept, "")
    // An answer of nothing clears at once, and any answer resets the count.
    try expectEqual(NowPlaying.step(kept: "X", failures: 0, answer: "").kept, "")
    try expectEqual(NowPlaying.step(kept: "X", failures: 2, answer: "Y").failures, 0)
}

// MARK: - Server clock (2026-11-10, mirrors archive tests/station_clock_next_test.mjs)

func serverClockCorrectsASlowDevice() throws {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    // Server 10 minutes ahead of a device whose round trip took 0.1 s.
    let skew = ServerClock.apply(server: t0.addingTimeInterval(600), sent: t0, received: t0.addingTimeInterval(0.1))
    try expectClose(skew, 600.45)
    try expectClose(ServerClock.now(t0).timeIntervalSince(t0), 600.45)
    // A corrected device drops the old skew rather than keeping it.
    try expectEqual(ServerClock.apply(server: t0, sent: t0, received: t0), 0)
    try expectEqual(ServerClock.now(t0), t0)
}

func serverClockFloorKeepsAnAccurateDevice() throws {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    try expectEqual(ServerClock.apply(server: t0.addingTimeInterval(1.499), sent: t0, received: t0), 0)   // 1.999 s
    try expectClose(ServerClock.apply(server: t0.addingTimeInterval(1.501), sent: t0, received: t0), 2.001)
    try expectClose(ServerClock.apply(server: t0.addingTimeInterval(-240), sent: t0, received: t0), -239.5)
    // A backwards round trip changes nothing.
    try expectClose(ServerClock.apply(server: t0.addingTimeInterval(900), sent: t0, received: t0.addingTimeInterval(-1)), -239.5)
    _ = ServerClock.apply(server: t0, sent: t0, received: t0)
}

func serverClockIgnoresASupersededRequest() throws {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    _ = ServerClock.apply(server: t0.addingTimeInterval(600), sent: t0, received: t0.addingTimeInterval(0.1))
    // A request older than the newest one finishes late: its reading is not published.
    let stale = ServerClock.generation - 1
    try expectClose(ServerClock.apply(server: t0.addingTimeInterval(-900), sent: t0, received: t0, generation: stale), 600.45)
    try expectClose(ServerClock.currentSkew, 600.45)
    // The newest request does publish.
    try expectEqual(ServerClock.apply(server: t0, sent: t0, received: t0, generation: ServerClock.generation), 0)
}

func serverClockReadsTheHTTPDateHeader() throws {
    let d = try expectNotNil(ServerClock.parseHTTPDate("Tue, 10 Nov 2026 07:02:54 GMT"))
    try expectEqual(d.timeIntervalSince1970, 1_794_294_174)
    try expect(ServerClock.parseHTTPDate("not a date") == nil)
    try expect(ServerClock.parseHTTPDate(nil) == nil)
}


/// Answers every request with a `Date` header, or fails when `dateHeader` is nil.
final class StubClockProtocol: URLProtocol {
    nonisolated(unsafe) static var dateHeader: String?
    nonisolated(unsafe) static var requests = 0
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests += 1
        guard let header = Self.dateHeader else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return
        }
        let reply = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Date": header])!
        client?.urlProtocol(self, didReceive: reply, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// Drops the connection for the first `drops` requests, then answers 200.
final class StubDropProtocol: URLProtocol {
    nonisolated(unsafe) static var drops = 0
    nonisolated(unsafe) static var requests = 0
    nonisolated(unsafe) static var error = URLError(.networkConnectionLost)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests += 1
        if Self.requests <= Self.drops { client?.urlProtocol(self, didFailWithError: Self.error); return }
        let reply = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: reply, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("ok".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// Counts the askings a burst starts. A class so the @Sendable closure can count.
final class AskingCounter: @unchecked Sendable {
    private let lock = NSLock(); private var n = 0
    func hit() { lock.withLock { n += 1 } }
    var count: Int { lock.withLock { n } }
}

func aBurstOfFailuresStartsOneAsking() throws {
    let counter = AskingCounter()
    let real = SupabaseRoute.decider
    defer { SupabaseRoute.decider = real; SupabaseRoute.forgetAsking() }
    SupabaseRoute.forgetAsking()
    SupabaseRoute.decider = {
        counter.hit()
        try? await Task.sleep(for: .milliseconds(200))   // a probe in flight
        return .direct
    }
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        await withTaskGroup(of: Void.self) { group in
            // Thirty requests fail in the same blink: each forgets and asks, as reconsider() does.
            for _ in 0..<30 { group.addTask { SupabaseRoute.askAgain(); _ = await SupabaseRoute.settle() } }
        }
        done.signal()
    }
    try expect(done.wait(timeout: .now() + 10) == .success, "the burst settled")
    try expect(counter.count == 1, "thirty failures started \(counter.count) askings, not one")
    // Past the window the next failure asks again.
    SupabaseRoute.forgetAsking()
    let again = DispatchSemaphore(value: 0)
    Task.detached { SupabaseRoute.askAgain(); _ = await SupabaseRoute.settle(); again.signal() }
    try expect(again.wait(timeout: .now() + 10) == .success)
    try expect(counter.count == 2, "a later failure asks again")
}

func aRequestStartedOnTheOldRouteRetriesOnTheNewOne() throws {
    let real = SupabaseRoute.decider
    defer { SupabaseRoute.decider = real; SupabaseRoute.forgetAsking() }
    SupabaseRoute.decider = { .proxy }
    func ask(from route: SupabaseRoute.Path) -> Bool {
        SupabaseRoute.forgetAsking()
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var answer = false
        Task.detached { answer = await SupabaseRoute.reconsider(after: URLError(.cannotConnectToHost), from: route); done.signal() }
        done.wait()
        return answer
    }
    // The request left on direct and the proxy now answers: go again, whatever route the app holds now.
    try expect(ask(from: .direct), "direct failed, proxy works")
    // The request already left on the proxy: the proxy answering is not a new way.
    try expect(!ask(from: .proxy), "proxy failed, proxy is not another route")
}

func aDroppedConnectionIsSentOnceMoreForARepeatableRequestOnly() throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [StubDropProtocol.self]
    let session = URLSession(configuration: config)
    // The site's own address: not the project, so no route is reconsidered.
    let url = URL(string: "https://example.test/data/khajistan-tv/programming-2026-12.json")!
    func run(_ method: String, drops: Int, error: URLError = URLError(.networkConnectionLost)) throws -> (status: Int?, requests: Int) {
        StubDropProtocol.drops = drops; StubDropProtocol.requests = 0; StubDropProtocol.error = error
        var request = URLRequest(url: url); request.httpMethod = method
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var status: Int?
        let task = Task {
            status = (try? await SupabaseRoute.data(for: request, session: session)).flatMap { ($0.1 as? HTTPURLResponse)?.statusCode }
            done.signal()
        }
        // Bounded: a request that never finishes fails this case by name instead of hanging the run.
        guard done.wait(timeout: .now() + 20) == .success else {
            task.cancel()
            throw Failure(description: "\(method) with \(drops) dropped connection(s) never finished")
        }
        return (status, StubDropProtocol.requests)
    }
    var r = try run("GET", drops: 1)
    try expectEqual([r.status ?? -1, r.requests], [200, 2], "a GET whose connection dropped is sent again and answers")
    r = try run("GET", drops: 1, error: URLError(.secureConnectionFailed))
    try expectEqual([r.status ?? -1, r.requests], [200, 2], "a cut TLS handshake (-1200) too")
    r = try run("GET", drops: 2)
    try expectEqual([r.status ?? -1, r.requests], [-1, 2], "once, not forever")
    r = try run("HEAD", drops: 1)
    try expectEqual([r.status ?? -1, r.requests], [200, 2], "a HEAD too")
    r = try run("POST", drops: 1)
    try expectEqual([r.status ?? -1, r.requests], [-1, 1], "a POST is never sent twice")
    r = try run("GET", drops: 1, error: URLError(.notConnectedToInternet))
    try expectEqual([r.status ?? -1, r.requests], [-1, 1], "no network is not a dropped connection")
    // The rule itself, for the project's own requests: no route open fails at once.
    let get = URLRequest(url: url), lost = URLError(.networkConnectionLost)
    try expect(SupabaseRoute.retriesDropped(lost, request: get, onProject: true, path: .direct))
    try expect(SupabaseRoute.retriesDropped(lost, request: get, onProject: true, path: .proxy))
    try expect(!SupabaseRoute.retriesDropped(lost, request: get, onProject: true, path: .unreachable))
    try expect(SupabaseRoute.retriesDropped(lost, request: get, onProject: false, path: .unreachable), "the site is not the project")
    try expect(!SupabaseRoute.retriesDropped(CancellationError(), request: get, onProject: false, path: .direct))
    // Which failures start a new asking and which share the last one.
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    func asks(after seconds: TimeInterval, decidedAfter: TimeInterval?, _ chosen: SupabaseRoute.Path) -> Bool {
        SupabaseRoute.asksAgain(now: t0.addingTimeInterval(seconds), started: t0,
                                decided: decidedAfter.map { t0.addingTimeInterval($0) } ?? t0.addingTimeInterval(-60), chosen: chosen)
    }
    try expect(!asks(after: 0.1, decidedAfter: nil, .direct), "a second failure in the same blink shares the probe in flight")
    try expect(!asks(after: 3.0, decidedAfter: nil, .direct), "a probe at its 3.0 s limit is still shared")
    try expect(!asks(after: 1, decidedAfter: 0.4, .direct), "a fresh answer that a way is open is shared")
    try expect(!asks(after: 1, decidedAfter: 0.4, .proxy))
    try expect(asks(after: 3.6, decidedAfter: 0.4, .direct), "past the window, ask")
    try expect(SupabaseRoute.shareWindow > SupabaseRoute.probeLimit + 0.5, "longer than the longest probe")
    try expect(asks(after: 1, decidedAfter: 0.4, .unreachable), "a finished 'no way open' is never reused: Wi-Fi may be back")
    try expect(!asks(after: 1, decidedAfter: nil, .unreachable), "unreachable from an EARLIER answer, new probe in flight: shared")
    try expect(SupabaseRoute.asksAgain(now: Date(), started: .distantPast, decided: .distantPast, chosen: .direct), "the first failure of a launch asks")
    try expect(asks(after: -30, decidedAfter: nil, .direct), "a clock set backwards asks, and does not share until it catches up")
}

func aPlayerIsRetunedOnlyForTheNetwork() throws {
    func retunes(_ error: Error?, _ logged: [(domain: String, code: Int)] = [], stalled: Bool = false) -> Bool {
        SupabaseRoute.retunesPlayback(error: error, logged: logged, stalled: stalled)
    }
    for code in [URLError.Code.timedOut, .cannotConnectToHost, .networkConnectionLost, .notConnectedToInternet, .secureConnectionFailed] {
        try expect(retunes(URLError(code)), "\(code.rawValue) is the network")
    }
    let wrapped = NSError(domain: "AVFoundationErrorDomain", code: -11800,
                          userInfo: [NSUnderlyingErrorKey: NSError(domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost)])
    try expect(retunes(wrapped), "AVFoundation's error wrapping a dropped connection")
    try expect(!retunes(URLError(.badServerResponse)), "an answer that came back")
    try expect(!retunes(URLError(.userAuthenticationRequired)))
    // CodeRabbit, PR 131/133: the sign-in refusal stays shut on a stall, and a refusal under a
    // network error is still a refusal.
    try expect(!retunes(URLError(.userAuthenticationRequired), stalled: true), "an authentication error on a stall stays shut")
    let refusalUnderDrop = NSError(domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost,
                                   userInfo: [NSUnderlyingErrorKey: NSError(domain: "CoreMediaErrorDomain", code: -12660)])
    try expect(!retunes(refusalUnderDrop), "a 403 under a dropped connection stays shut")
    try expect(!retunes(NSError(domain: "CoreMediaErrorDomain", code: -12660)), "a 403 refusal")
    try expect(!retunes(nil), "an item failure with no cause")
    try expect(retunes(nil, stalled: true), "a carrier that stopped sending")
    try expect(retunes(nil, [(NSURLErrorDomain, NSURLErrorTimedOut)], stalled: true))
    try expect(!retunes(nil, [("CoreMediaErrorDomain", 404)], stalled: true), "a stall after a 404 is not the network")
    try expect(!retunes(URLError(.networkConnectionLost), [("CoreMediaErrorDomain", 403)]), "a gate refused once stays shut")
    try expect(!retunes(nil, [("CoreMediaErrorDomain", -12937)], stalled: true), "an authentication error stays shut")
    // The newest entry's age: a network blip long ago earns a later item failure nothing, while
    // an old answer that came back still says the stall is not the network.
    let timedOut = [(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)]
    let old = SupabaseRoute.logRecency + 1
    try expect(SupabaseRoute.retunesPlayback(error: nil, logged: timedOut, lastAge: 20, stalled: false), "a recent timeout")
    try expect(!SupabaseRoute.retunesPlayback(error: nil, logged: timedOut, lastAge: old, stalled: false), "an old timeout, a failure now")
    try expect(!SupabaseRoute.retunesPlayback(error: URLError(.badServerResponse), logged: timedOut, lastAge: old, stalled: false))
    try expect(SupabaseRoute.retunesPlayback(error: nil, logged: timedOut, lastAge: old, stalled: true), "a stall is the network by itself")
    try expect(!SupabaseRoute.retunesPlayback(error: nil, logged: [("CoreMediaErrorDomain", 404)], lastAge: old, stalled: true),
               "an old 404 still says a stall is not the network")
    try expect(SupabaseRoute.retunesPlayback(error: nil, logged: timedOut, lastAge: nil, stalled: false), "an undated entry counts")
}

func serverClockKeepsNoFailedReadingAndForceReplacesAnOldOne() throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [StubClockProtocol.self]
    let session = URLSession(configuration: config)
    let file = URL(string: "https://example.test/scripts/kj-station-clock.js")!
    let http = DateFormatter()
    http.locale = Locale(identifier: "en_US_POSIX"); http.timeZone = TimeZone(identifier: "GMT")
    http.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
    func run(force: Bool) throws -> TimeInterval {
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var out: TimeInterval = .nan
        let task = Task { out = await ServerClock.sync(clockFile: file, session: session, force: force); done.signal() }
        guard done.wait(timeout: .now() + 20) == .success else {
            task.cancel()
            throw Failure(description: "ServerClock.sync(force: \(force)) never returned")
        }
        return out
    }
    _ = ServerClock.apply(server: Date(), sent: Date(), received: Date())      // start from 0
    StubClockProtocol.dateHeader = nil
    try expectEqual(try run(force: true), 0, "no answer keeps the device clock")
    // The failure was not kept: an ordinary call asks again, and takes the server's +10 min.
    StubClockProtocol.dateHeader = http.string(from: Date().addingTimeInterval(600))
    try expectClose(try run(force: false), 600, tolerance: 1.5)
    // A held reading answers without a request.
    let asked = StubClockProtocol.requests
    try expectClose(try run(force: false), 600, tolerance: 1.5)
    try expectEqual(StubClockProtocol.requests, asked)
    // Back on the screen with the device set right: force replaces the old skew.
    StubClockProtocol.dateHeader = http.string(from: Date())
    try expectEqual(try run(force: true), 0)
}


/// The caption plate in the picture-in-picture window is sized for the window, not the screen.
func pipCaptionIsSizedForTheWindow() throws {
    // 6% of the frame: 115 px on a 1920 frame, over twice full screen's 2.7% (52 px), so it reads in the corner.
    try expectEqual(PiPCaptionLayout.fontSize(frameWidth: 1920), 115)
    try expect(PiPCaptionLayout.fontSize(frameWidth: 1920) > 52, "bigger than full screen's type")
    try expectEqual(PiPCaptionLayout.fontSize(frameWidth: 640), 38)
    try expectEqual(PiPCaptionLayout.fontSize(frameWidth: 0), 0)
    // The plate: centred, its foot 5% above the bottom, padded 0.4 em by 0.12 em.
    let frame = CGSize(width: 1920, height: 1080)
    let (plate, text) = PiPCaptionLayout.plate(text: CGSize(width: 800, height: 100), fontSize: 100, frame: frame)
    try expectEqual(plate, CGRect(x: 520, y: 902, width: 880, height: 124))
    try expectEqual(plate.maxY, frame.height * 0.95)
    try expectEqual(text.minX, 560)
    try expectEqual(text.minY, plate.minY + 12)
    // A line wider than the frame keeps the plate inside it.
    let wide = PiPCaptionLayout.plate(text: CGSize(width: 1900, height: 100), fontSize: 100, frame: frame).plate
    try expect(wide.minX >= 0 && wide.maxX <= frame.width, "plate stays in the frame")
}

/// Who closed the PiP window decides what follows: full screen reopens, Close ends, Stop does
/// neither, and AVKit's restore request after Close or Stop is not the viewer asking.
func pipLifecycleReadsWhoClosedTheWindow() throws {
    // The window's own full-screen control: AVKit asks to restore, then stops.
    var life = PiPLifecycle()
    life.started()
    try expect(life.systemRestoreAsked(), "the window's control opens the screen")
    try expect(!life.stopped(), "a restore does not end the signal")
    try expect(!life.isActive)
    // The bar's Full screen: the screen opens once; AVKit's own restore request after it does not open it again.
    life.started()
    try expect(life.restoreAsked())
    try expect(!life.systemRestoreAsked(), "the bar already opened the screen")
    try expect(!life.restoreAsked(), "a second press does nothing")
    try expect(!life.stopped())
    // The bar's Close: AVKit still asks to restore, which must not open the screen; the signal ends.
    life.started()
    try expect(life.closeAsked())
    try expect(!life.systemRestoreAsked(), "Close is not a restore")
    try expect(life.stopped(), "Close ends the signal")
    // The window's own close: no restore request at all; the signal ends.
    life.started()
    try expect(life.stopped(), "the window's close ends the signal")
    // Stop (another signal started): no restore, no end.
    life.started()
    try expect(life.stopAsked())
    try expect(!life.stopAsked(), "stop is asked once")
    try expect(!life.systemRestoreAsked(), "Stop is not a restore")
    try expect(!life.stopped(), "Stop does not end what the next signal replaced")
    // Stop during a restore leaves the restore alone.
    life.started()
    try expect(life.restoreAsked())
    try expect(!life.stopAsked(), "the screen opening is not stopped")
    try expect(!life.stopped())
    // Nothing is asked of a window that is not up.
    try expect(!life.restoreAsked() && !life.closeAsked() && !life.stopAsked(), "a closed window takes no asks")
}

/// The PiP window loads each programme's subtitles once, as the channel moves on.
func pipFollowerLoadsEachProgrammeOnce() throws {
    var follower = ChangeFollower<String>(loaded: "a")
    try expect(!follower.changed(to: "a"), "what the screen loaded is not loaded again")
    try expect(follower.changed(to: "b"), "a handover loads the next programme")
    try expect(!follower.changed(to: "b"), "once")
    try expect(follower.changed(to: nil), "off air clears")
    try expect(follower.changed(to: "c"))
    var unloaded = ChangeFollower<String>(loaded: nil)
    try expect(unloaded.changed(to: "a"), "subtitles the screen had not finished loading are loaded")
    // Keyed on the programme and its signal: a rejoin of the same programme on a new signal, faster
    // than one tick, still reloads; the same signal does not; tuning is no key at all.
    let one = URL(string: "https://example.test/a.m3u8?t=1"), two = URL(string: "https://example.test/a.m3u8?t=2")
    var signal = ChangeFollower<String>(loaded: PiPSubtitleKey.of(programme: "p1", signal: one))
    try expect(!signal.changed(to: PiPSubtitleKey.of(programme: "p1", signal: one)), "same programme, same signal")
    try expect(signal.changed(to: PiPSubtitleKey.of(programme: "p1", signal: two)), "same programme, new signal reloads")
    try expect(PiPSubtitleKey.of(programme: nil, signal: two) == nil, "tuning has no key")
}

/// The window's subtitle follower, read ten times a second: one load per key, a track handed to tvOS
/// once and only when loaded (a closed tv_subtitles() answer loads none), and nothing after the end.
func pipSubtitleStepLoadsAndHandsOff() throws {
    var step = PiPSubtitleStep(loaded: "p1")
    try expectEqual(step.read(key: "p1", hasTracks: true, handedOff: false), .init(load: false, handOff: true))
    try expectEqual(step.read(key: "p1", hasTracks: true, handedOff: true), .init(), "handed off once")
    try expectEqual(step.read(key: "p2", hasTracks: false, handedOff: false), .init(load: true, handOff: false),
                    "a handover loads; nothing loaded yet, nothing handed off")
    try expectEqual(step.read(key: "p2", hasTracks: false, handedOff: false), .init(), "a closed answer: no load again, no hand-off")
    try expectEqual(step.read(key: "p2", hasTracks: true, handedOff: false), .init(load: false, handOff: true), "an open one hands off")
    step.end()
    try expectEqual(step.read(key: "p3", hasTracks: true, handedOff: false), .init(), "the window is done: nothing")
}

/// The window's language once tvOS draws: a stored file's moves to the manifest's, the rest stay.
func pipWindowChoiceMovesOffAStoredFile() throws {
    let manifest = ["en", "fa"]
    try expectEqual(SubtitleChoice.windowChoice(current: "ur", manifest: manifest, stored: "ur", preferred: ["en-US"]), "en")
    try expectEqual(SubtitleChoice.windowChoice(current: "ur", manifest: manifest, stored: "ur", preferred: ["fa-IR"]), "fa",
                    "the device's language when the manifest has it")
    try expectEqual(SubtitleChoice.windowChoice(current: "fa", manifest: manifest, stored: "fa", preferred: ["en-US"]), "fa",
                    "a manifest language stays")
    try expectEqual(SubtitleChoice.windowChoice(current: nil, manifest: manifest, stored: "off", preferred: ["en-US"]), nil,
                    "off stays off")
}

/// The window's own Play is passed on once, for the item it paused; a new item that loads paused (a
/// rejoin, a handover) never is, so a rejoin cannot set off another; the bar holds what was asked.
func pipPlayFollowerPassesOnTheWindowsOwnPlayOnce() throws {
    let itemA = NSObject(), itemB = NSObject(), itemC = NSObject()   // held, so the identifiers differ
    let a = ObjectIdentifier(itemA), b = ObjectIdentifier(itemB), c = ObjectIdentifier(itemC)
    var follow = PiPPlayFollower(playing: true)
    try expectEqual(follow.read(playing: true, item: a, at: 0), .none)
    // The window's own Pause, then Play on the same item: each passed on once.
    try expectEqual(follow.read(playing: false, item: a, at: 1), .windowPause)
    try expect(!follow.shown, "the bar shows Paused")
    try expectEqual(follow.read(playing: false, item: a, at: 1.1), .none, "once")
    try expectEqual(follow.read(playing: true, item: a, at: 5), .windowPlay)
    try expectEqual(follow.read(playing: true, item: a, at: 5.1), .none, "once")
    // The rejoin it sets off: stop, the new item loads paused (a seek before play), then plays.
    // None of it is the window's: no loop (Fable round 4 ran exactly this order).
    try expectEqual(follow.read(playing: false, item: nil, at: 6), .none)
    try expectEqual(follow.read(playing: false, item: b, at: 7), .none)
    try expectEqual(follow.read(playing: false, item: b, at: 8), .none)
    try expectEqual(follow.read(playing: true, item: b, at: 9), .none, "a rejoin's new item is not the window's Play")
    // A handover: the next item loads paused, then plays. Nothing.
    try expectEqual(follow.read(playing: false, item: c, at: 10), .none)
    try expectEqual(follow.read(playing: true, item: c, at: 11), .none, "a handover is not the window's Play")
    // The bar's Play: shown at once, held while the player catches up, never passed on.
    var bar = PiPPlayFollower(playing: true)
    _ = bar.read(playing: true, item: a, at: 0)
    bar.ask(false, at: 0.5)
    try expectEqual(bar.read(playing: false, item: a, at: 0.6), .none, "the bar's own Pause is not passed on again")
    bar.ask(true, at: 1)
    try expect(bar.shown, "the bar shows Playing at once")
    try expectEqual(bar.read(playing: false, item: nil, at: 1.5), .none)
    try expect(bar.shown, "held while the retune runs")
    try expectEqual(bar.read(playing: false, item: b, at: 2), .none)
    try expectEqual(bar.read(playing: true, item: b, at: 3), .none, "the bar's own Play is not passed on again")
    // The bar's Pause, then the window's own Play of the same item: the window's (Fable round 5).
    var mixed = PiPPlayFollower(playing: true)
    _ = mixed.read(playing: true, item: a, at: 0)
    mixed.ask(false, at: 1)
    try expectEqual(mixed.read(playing: false, item: a, at: 1.2), .none)
    try expectEqual(mixed.read(playing: true, item: a, at: 4), .windowPlay, "the window's Play after the bar's Pause")
    // The window's Play on a broadcast: the bar asks for Playing and holds it through the rejoin's
    // stop and the new item loading paused; nothing more is passed on (Fable round 7).
    var rejoin = PiPPlayFollower(playing: true)
    _ = rejoin.read(playing: true, item: a, at: 0)
    try expectEqual(rejoin.read(playing: false, item: a, at: 1), .windowPause)
    try expectEqual(rejoin.read(playing: true, item: a, at: 3), .windowPlay)
    rejoin.ask(true, at: 3)
    try expectEqual(rejoin.read(playing: false, item: nil, at: 3.2), .none)
    try expect(rejoin.shown, "Playing held through the rejoin's stop")
    try expectEqual(rejoin.read(playing: false, item: b, at: 4), .none)
    try expect(rejoin.shown, "and through the new item loading")
    try expectEqual(rejoin.read(playing: true, item: b, at: 5), .none, "the rejoin's own Play is not passed on")
    try expect(rejoin.shown)
    // A Play the player never follows lets go after the hold.
    var stuck = PiPPlayFollower(playing: false)
    stuck.ask(true, at: 0)
    _ = stuck.read(playing: false, item: a, at: PiPPlayFollower.hold + 1)
    try expect(!stuck.shown, "after the hold the bar shows what the player does")
    withExtendedLifetime((itemA, itemB, itemC)) {}
}

/// The window reads its caption source on every tick, drawn or not: reading follows a handover.
func pipCaptionFeedReadsEveryTick() throws {
    var reads = 0
    try expect(PiPCaptionFeed.drawn(read: { reads += 1; return "a line" }, intoPicture: false) == nil, "a stream's picture gets no plate")
    try expectEqual(reads, 1, "but the source is read, so a handover is followed")
    try expectEqual(PiPCaptionFeed.drawn(read: { reads += 1; return "a line" }, intoPicture: true), "a line")
    try expect(PiPCaptionFeed.drawn(read: { "" }, intoPicture: true) == nil, "an empty line draws nothing")
    try expectEqual(reads, 2)
}

/// The window's own Play brings a low sound back up, but not a muted broadcast awaiting its rejoin.
func pipSoundFadesBackOnlyWhereItShould() throws {
    try expect(PiPSound.fadesBack(paused: true, followsWindow: true, muted: false, nowPlaying: true, volume: 0, holdsSound: false),
               "a film paused mid-fade comes back up")
    try expect(!PiPSound.fadesBack(paused: true, followsWindow: true, muted: true, nowPlaying: true, volume: 0, holdsSound: false),
               "a muted broadcast is not heard at its old place before the rejoin")
    try expect(!PiPSound.fadesBack(paused: true, followsWindow: false, muted: false, nowPlaying: true, volume: 0, holdsSound: false),
               "outside the window a Play read on Paused is a late callback")
    try expect(!PiPSound.fadesBack(paused: true, followsWindow: true, muted: false, nowPlaying: true, volume: 1, holdsSound: false))
    try expect(!PiPSound.fadesBack(paused: true, followsWindow: true, muted: false, nowPlaying: true, volume: 0, holdsSound: true))
    try expect(!PiPSound.fadesBack(paused: false, followsWindow: true, muted: false, nowPlaying: true, volume: 0, holdsSound: false))
}

/// Screen & Signal (owner, 2026-11-17): tv_subtitles() answers, read as subtitles() in kj-transmission-auth.js reads them.
func storedSubtitlesAnswer() throws {
    func need<T>(_ value: T?, line: Int = #line) throws -> T {
        guard let value else { throw Failure(description: "line \(line): unexpected nil") }
        return value
    }
    let vtt = "WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nx\n"
    func answer(_ json: String) -> StoredSubtitles { StoredSubtitles.parse(Data(json.utf8)) }
    let open = answer(#"{"access":"sample","week":"2026-W47","tracks":[{"lang":"en","vtt":"\#(vtt.replacingOccurrences(of: "\n", with: "\\n"))"},{"lang":"fa","vtt":"\#(vtt.replacingOccurrences(of: "\n", with: "\\n"))"}]}"#)
    try expect(open.open && open.access == .sample)
    try expectEqual(open.tracks.map(\.lang), ["en", "fa"])
    // Which prepared file opens: remembered, then device, then the named file, then the first; never off.
    let have = ["ar", "en", "fa", "ur"]
    try expectEqual(SubtitleChoice.fileOpener(available: have, stored: "ur", preferred: ["fa-IR"], named: "en"), "ur")
    try expectEqual(SubtitleChoice.fileOpener(available: have, stored: "off", preferred: ["fa-IR"], named: "en"), "fa")
    try expectEqual(SubtitleChoice.fileOpener(available: have, stored: nil, preferred: ["de-DE"], named: "en"), "en")
    try expectEqual(SubtitleChoice.fileOpener(available: ["ar", "ur"], stored: "he", preferred: [], named: "en"), "ar")
    try expect(SubtitleChoice.fileOpener(available: [], stored: "en", preferred: ["en"], named: "en") == nil)
    try expect(answer(#"{"access":"subscriber","tracks":[]}"#).open)
    // Closed: none (even carrying text), an unknown access, an error body, garbage.
    for body in [#"{"access":"none","tracks":[{"lang":"en","vtt":"WEBVTT"}]}"#, #"{"access":"all","tracks":[]}"#,
                 #"{"code":"42501","message":"permission denied"}"#, "not json", "[]"] {
        try expect(answer(body) == .closed, body)
    }
    // Tracks that are not a two-letter language or not WebVTT are dropped.
    let mixed = answer(#"{"access":"subscriber","tracks":[{"lang":"english","vtt":"WEBVTT"},{"lang":"en","vtt":"<html>"},{"lang":"AR","vtt":"WEBVTT"},{"lang":"ar","vtt":"WEBVTT"}]}"#)
    try expectEqual(mixed.tracks.map(\.lang), ["ar"])
    // The request: POST, the viewer's token, the programme in the body, never cached.
    let r = try need(StoredSubtitles.request(programme: "tv-jj-x", accessToken: "tok"))
    try expectEqual(r.httpMethod, "POST")
    try expect(r.url!.path.hasSuffix("/rest/v1/rpc/tv_subtitles"))
    try expectEqual(r.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
    try expectEqual(r.cachePolicy, .reloadIgnoringLocalAndRemoteCacheData)
    let sent = try JSONSerialization.jsonObject(with: try need(r.httpBody)) as? [String: String]
    try expectEqual(sent, ["p_programme": "tv-jj-x"])
    try expect(StoredSubtitles.request(programme: "", accessToken: "tok") == nil)
    try expect(StoredSubtitles.request(programme: String(repeating: "x", count: 201), accessToken: "tok") == nil)
    // Asked at once, then again after failures, growing, under a minute in all.
    try expectEqual(StoredSubtitles.retryDelays.first, 0)
    try expect(zip(StoredSubtitles.retryDelays, StoredSubtitles.retryDelays.dropFirst()).allSatisfy { $0 < $1 }, "delays grow")
    try expect(StoredSubtitles.retryDelays.reduce(0, +) < 60, "retries end inside a minute")
}

/// The Roman line under a Persian programme name (owner, 2026-11-17: "name of film should also be
/// in roman"), the guide's line, and the year, all from the schedule the site writes.
func programmeDecodesRomanTitleAndYear() throws {
    func decode(_ json: String) throws -> Programming.Programme {
        try JSONDecoder().decode(Programming.Programme.self, from: Data(json.utf8))
    }
    let film = try decode(#"{"id":"a","title":"x","display_title":"اول هیکل","display_title_en":" Aval Heykal ","year":1967}"#)
    try expectEqual(film.secondTitle, "Aval Heykal")
    try expectEqual(film.year, 1967)
    // No second form, no display name, or the same name twice: no second line.
    try expect(try decode(#"{"id":"b","title":"x","display_title":"دشمن"}"#).secondTitle == nil)
    try expect(try decode(#"{"id":"c","title":"x","display_title_en":"Orphan"}"#).secondTitle == nil)
    try expect(try decode(#"{"id":"d","title":"x","display_title":"Arman","display_title_en":"Arman"}"#).secondTitle == nil)
    try expect(try decode(#"{"id":"e","title":"x","display_title":"دشمن","display_title_en":"  "}"#).secondTitle == nil)
    try expect(try decode(#"{"id":"f","title":"x"}"#).year == nil)
    // A year that is not a number, or a name that is not a string, is dropped, not fatal to the month.
    let odd = try decode(#"{"id":"g","title":"x","display_title":"دشمن","display_title_en":7,"year":"1970s"}"#)
    try expect(odd.year == nil && odd.secondTitle == nil)

    func air(_ p: Programming.Programme, nowName: String?) -> OnAir {
        var a = OnAir(channelId: "iran-film", date: "2026-11-04",
                      slot: Programming.Slot(start: "00:00", start_minute: 0, minutes: 1440, show: "filmfarsi", programmes: [0]),
                      rosterIndex: 0, show: Programming.Show(slug: "filmfarsi", name: "Filmfarsi", line: nil, channel: "iran-film"),
                      programmeId: p.id, programme: p, into: 0, seekTo: 0, startLabel: "00:00", endLabel: "24:00")
        a.nowName = nowName
        return a
    }
    // The headline is the film's own name: the second line and the guide's isolated pair.
    let on = air(film, nowName: "اول هیکل")
    try expectEqual(on.secondTitle, "Aval Heykal")
    try expectEqual(on.guideLine, "\u{2068}اول هیکل\u{2069} \u{00B7} Aval Heykal")
    // The show stands in for an untitled programme: no second line under the show's name.
    let standIn = air(film, nowName: "Filmfarsi")
    try expect(standIn.secondTitle == nil)
    try expectEqual(standIn.guideLine, "Filmfarsi")
    try expectEqual(air(film, nowName: nil).guideLine, "Filmfarsi")
    // The year shows, unless a name on the strip already carries it.
    try expectEqual(on.shownYear(headline: "اول هیکل"), "1967")
    let dated = try decode(#"{"id":"h","title":"x","display_title":"آرایشگاه آفتاب","display_title_en":"Arayeshgah-e Aftab, dir. Naser Taghvai (1977)","year":1977}"#)
    try expect(air(dated, nowName: "آرایشگاه آفتاب").shownYear(headline: "آرایشگاه آفتاب") == nil, "the Roman name carries the year")
    let inName = try decode(#"{"id":"i","title":"x","display_title":"Badla (1987)","year":1987}"#)
    try expect(air(inName, nowName: "Badla (1987)").shownYear(headline: "Badla (1987)") == nil, "the headline carries the year")
}

/// The full film's control row (owner, 2026-11-18: Down reaches subtitles, stop/play and pip).
func filmControlRowOffersPlayAndPiP() throws {
    typealias C = FilmTransport.Control
    try expectEqual(FilmTransport.controls(hasSubtitles: true, pipOffered: true), [C.subtitles, .playPause, .pip, .stop])
    try expectEqual(FilmTransport.controls(hasSubtitles: false, pipOffered: true), [C.playPause, .pip, .stop])
    try expectEqual(FilmTransport.controls(hasSubtitles: true, pipOffered: false), [C.subtitles, .playPause, .stop])
    // Read step by step: each answer is (vertical, slideDown).
    func run(_ points: [(Double, Double)]) -> [(Bool, Bool)] {
        var reader = FilmTransport.PanReader()
        return points.map { let r = reader.read(x: $0.0, y: $0.1); return (r.vertical, r.slideDown) }
    }
    // Across 300, then down 120 without lifting: the turn is vertical at once, and the slide fires once.
    let turned = run([(100, 0), (200, 0), (300, 0), (302, 40), (303, 80), (304, 120), (305, 160)])
    try expect(turned.prefix(3).allSatisfy { !$0.0 }, "the scrub runs across")
    try expect(turned[3].0 && !turned[3].1, "the turn down is vertical, not yet far enough")
    try expectEqual(turned.filter(\.1).count, 1, "the slide down fires once")
    try expect(turned[4].1, "fires past 60 points from the turn, not from where the thumb went down")
    // A scrub drifting down as it runs across stays a scrub.
    try expect(run([(100, 20), (200, 40), (300, 60), (400, 80)]).allSatisfy { !$0.0 && !$0.1 }, "drift is a scrub")
    // A slide up, and a rest of the thumb, do not leave the bar.
    try expect(!run([(0, -50), (0, -120), (0, -200)]).contains { $0.1 }, "a slide up")
    try expect(!run([(2, 20), (3, 40)]).contains { $0.1 }, "a rest of the thumb")
    // Back across after going down starts the slide over.
    try expect(!run([(0, 40), (100, 40), (100, 80)]).contains { $0.1 }, "40 down, across, 40 down is not 60")
}

/// The schedule kept on the device: its ETag is offered only with its body, and a new month
/// replaces the old one.
func scheduleCacheKeepsOneMonthWithItsTag() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kj-schedule-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let cache = ScheduleCache(directory: dir)
    // Nothing held: nothing to offer (negative case).
    try expect(cache.etag(month: "2026-11") == nil && cache.data(month: "2026-11") == nil)
    cache.store(Data("{\"a\":1}".utf8), etag: "\"e1\"", month: "2026-11")
    try expectEqual(cache.etag(month: "2026-11"), "\"e1\"")
    try expectEqual(cache.data(month: "2026-11"), Data("{\"a\":1}".utf8))
    // A body gone (purged) takes its tag with it: no 304 can be asked for with nothing to answer it.
    try FileManager.default.removeItem(at: dir.appendingPathComponent("programming-2026-11.cache"))
    try expect(cache.etag(month: "2026-11") == nil && cache.data(month: "2026-11") == nil)
    // A file holding a tag and no body offers neither (negative case).
    try Data("\"e9\"\n".utf8).write(to: dir.appendingPathComponent("programming-2026-11.cache"))
    try expect(cache.etag(month: "2026-11") == nil && cache.data(month: "2026-11") == nil)
    // A tag that would break the one-line header, or an empty one, is not kept.
    cache.store(Data("{}".utf8), etag: "\"a\nb\"", month: "2026-11")
    try expect(cache.etag(month: "2026-11") == nil)
    cache.store(Data("{}".utf8), etag: "", month: "2026-11")
    try expect(cache.etag(month: "2026-11") == nil)
    // Two stores: the pair on disk is always one store's tag with that store's body.
    cache.store(Data("{\"old\":1}".utf8), etag: "\"e-old\"", month: "2026-11")
    cache.store(Data("{\"new\":1}".utf8), etag: "\"e-new\"", month: "2026-11")
    try expectEqual(cache.etag(month: "2026-11"), "\"e-new\"")
    try expectEqual(cache.data(month: "2026-11"), Data("{\"new\":1}".utf8))
    // The next month drops the last.
    cache.store(Data("{}".utf8), etag: "\"e1\"", month: "2026-11")
    cache.store(Data("{\"b\":2}".utf8), etag: "\"e2\"", month: "2026-12")
    try expect(cache.etag(month: "2026-11") == nil && cache.data(month: "2026-11") == nil)
    try expectEqual(cache.etag(month: "2026-12"), "\"e2\"")
    try expectEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).count, 1)
    // clear() drops every month.
    cache.clear()
    try expect(cache.etag(month: "2026-12") == nil && cache.data(month: "2026-12") == nil)
}

/// The Apple TV's Pics/Vids shows videos only (owner, 2026-11-20: "only videos from the pics n vids
/// on the appletv"). A photo that comes back from the server anyway never reaches a shelf.
func pnvVideosOnlyDropsEveryPhoto() throws {
    func row(_ k: String, _ kind: String) -> PnvRow {
        PnvRow(media_key: k, account: nil, account_key: nil, shortcode: nil, kind: kind, resource_type: nil, media_host: nil,
               resource_endpoint: nil, width: nil, height: nil, taken_at: nil, corpus: nil, da_id: nil)
    }
    let mixed = [row("v1", "video"), row("p1", "image"), row("v2", "video"), row("x1", "gif"), row("p2", "image")]
    let shown = PnvKind.shown(mixed, only: .video)
    try expectEqual(shown.map(\.media_key), ["v1", "v2"], "a photo, or anything not a video, is dropped")
    try expect(shown.allSatisfy(\.isVideo))
    let videos = [row("v1", "video"), row("v2", "video"), row("v3", "video")]
    try expectEqual(PnvKind.shown(videos, only: .video).map(\.media_key), ["v1", "v2", "v3"], "an all-video feed is kept whole, in order")
    try expectEqual(PnvKind.shown(mixed, only: nil).count, mixed.count, "no kind keeps every row")
}

func visualizerShuffleBagShowsEveryPiece() throws {
    let rows = (1...5).map { VisualizerPiece(id: "p\($0)", title: nil, category: nil, seconds: 1800, play_url: "u", reverent: nil) }
        + [VisualizerPiece(id: "n", title: nil, category: "Nature", seconds: 900, play_url: "u", reverent: true)]
    var seen: [String] = [], shown: [String] = []
    for k in 0..<6 {
        let d = try require(Visualizer.draw(rows, reverent: false, seen: seen, roll: Double(k % 3) / 3, startRoll: 0.5))
        try expect(!shown.contains(d.piece.id), "a piece came back before every piece had its turn")
        try expect(d.offset >= 0 && d.offset + 60 <= d.piece.seconds, "the start point lies inside the piece")
        shown.append(d.piece.id); seen = d.seen
    }
    try expectEqual(Set(shown), Set(["p1", "p2", "p3", "p4", "p5", "n"]))
    // The bag refills, never with the piece just shown.
    for roll in [0.0, 0.5, 0.99] {
        let d = try require(Visualizer.draw(rows, reverent: false, seen: seen, roll: roll, startRoll: 0))
        try expect(d.piece.id != shown.last, "the refill repeated the piece just shown")
        try expectEqual(d.seen, [d.piece.id])
    }
    // Nature only on a reverent channel; a sound channel draws every piece, Nature too.
    try expectEqual(Visualizer.draw(rows, reverent: true, seen: [], roll: 0.7, startRoll: 0)?.piece.id, "n")
    try expectEqual(Visualizer.draw(rows, reverent: false, seen: ["p1", "p2", "p3", "p4", "p5"], roll: 0, startRoll: 0)?.piece.id, "n")
    try expect(Visualizer.draw(rows.filter { $0.reverent != true }, reverent: true, seen: [], roll: 0, startRoll: 0) == nil)
    try expect(Visualizer.draw([], reverent: false, seen: [], roll: 0, startRoll: 0) == nil)
    // CodeRabbit, PR 135: two rows with one id refill without a crash, repeating the only piece.
    let twin = [rows[0], rows[0]]
    try expectEqual(Visualizer.draw(twin, reverent: false, seen: ["p1"], roll: 0.99, startRoll: 0)?.piece.id, "p1")
    try expect(Visualizer.seenKey(reverent: true) != Visualizer.seenKey(reverent: false), "Nature keeps its own bag")
}

func visualizerPicksByTheHalfHour() throws {
    let rows = Visualizer.rows(from: Data("""
    [{"id":"a","title":"A","category":"Roads","seconds":600,"play_url":"https://x/functions/v1/tv-play?id=a"},
     {"id":"b","seconds":3600,"play_url":"https://x/functions/v1/tv-play?id=b"},
     {"id":"n","seconds":900,"play_url":"https://x/functions/v1/tv-play?id=n","reverent":true},
     {"id":"bad","seconds":0,"play_url":"https://x"},
     {"id":"nourl","seconds":60,"play_url":""},
     {"title":"no id"}]
    """.utf8))
    try expectEqual(rows.map(\.id), ["a", "b", "n"])
    // Slot 0 (00:00-00:30 UTC on 1970-01-01... any multiple of 1800 s): index 0 of the sound rows.
    let t0 = Date(timeIntervalSince1970: 1800 * 999)             // slot 999: index 0 of the three rows
    var p = try require(Visualizer.pick(rows, reverent: false, now: t0))
    try expectEqual(p.piece.id, "a")
    try expectClose(p.offset, (1800.0 * 999).truncatingRemainder(dividingBy: 600))
    try expectEqual(p.until, Date(timeIntervalSince1970: 1800 * 1000))
    // 29 min later: same piece, offset moved on with the clock.
    p = try require(Visualizer.pick(rows, reverent: false, now: t0.addingTimeInterval(1799)))
    try expectEqual(p.piece.id, "a")
    try expectClose(p.offset, (1800.0 * 999 + 1799).truncatingRemainder(dividingBy: 600))
    // The next half hour: the next piece.
    p = try require(Visualizer.pick(rows, reverent: false, now: t0.addingTimeInterval(1800)))
    try expectEqual(p.piece.id, "b")
    // Reverent channels play nature pieces only; a sound channel reaches Nature in its turn.
    try expectEqual(Visualizer.pick(rows, reverent: false, now: t0.addingTimeInterval(3600))?.piece.id, "n")
    try expectEqual(Visualizer.pick(rows, reverent: true, now: t0)?.piece.id, "n")
    try expect(Visualizer.pick(rows, reverent: true, now: t0.addingTimeInterval(1800))?.piece.id == "n")
    try expect(Visualizer.pick(rows.filter { $0.reverent != true }, reverent: true, now: t0) == nil)
    try expect(Visualizer.pick([], reverent: false, now: t0) == nil)
    // A real duration shorter than the row's still wraps inside the file.
    try expectClose(Visualizer.offset(of: rows[0], at: Date(timeIntervalSince1970: 1250), duration: 500), 250)
}

/// Only a piece that played, or whose file is broken, is spent (PR 138 review: "Failures consume the
/// visualizer bag"). Sign-in, a refused link and a timeout are `.notNow`.
func visualizerBagKeepsAPieceThatFailedForNow() throws {
    let rows = (1...4).map { VisualizerPiece(id: "p\($0)", title: nil, category: nil, seconds: 1800, play_url: "u", reverent: nil) }
    // A signed-out viewer: every try fails for now, round after round. The stored bag never changes,
    // and each round still tries a piece it has not tried yet.
    let stored = ["p1"]
    var passed: [String] = [], tried: [String] = []
    for k in 0..<3 {
        let d = try require(Visualizer.draw(rows, reverent: false, seen: stored, passed: passed, roll: Double(k) / 3, startRoll: 0))
        try expect(!passed.contains(d.piece.id) && d.piece.id != "p1", "a piece skipped for now, or spent, was drawn again")
        try expectEqual(Visualizer.bag(after: .notNow, stored: stored, drawn: d.seen), stored, "a try that failed for now spent a piece")
        try expectEqual(Visualizer.bag(after: .superseded, stored: stored, drawn: d.seen), stored)
        passed.append(d.piece.id)
        tried.append(d.piece.id)
    }
    try expectEqual(Set(tried), ["p2", "p3", "p4"])
    // The outage ends and a piece plays: it alone joins the bag; the pieces skipped keep their turn.
    let d = try require(Visualizer.draw(rows, reverent: false, seen: stored, passed: ["p2"], roll: 0, startRoll: 0))
    try expectEqual(d.piece.id, "p3")
    try expectEqual(Visualizer.bag(after: .shown, stored: stored, drawn: d.seen), ["p1", "p3"])
    // A broken file is spent too, so the bag moves past it.
    try expectEqual(Visualizer.bag(after: .broken, stored: stored, drawn: d.seen), ["p1", "p3"])
    // Every piece spent or skipped: the bag refills with the one piece that can play, p1, though it
    // was the last one shown. A skipped piece is not drawn ahead of it (PR 156 review, round 1).
    for roll in [0, 0.34, 0.67, 0.99] {
        let refill = try require(Visualizer.draw(rows, reverent: false, seen: stored, passed: ["p2", "p3", "p4"], roll: roll, startRoll: 0))
        try expectEqual(refill.piece.id, "p1", "roll \(roll)")
        try expectEqual(Visualizer.bag(after: .shown, stored: stored, drawn: refill.seen), ["p1"])
    }
    // With a choice, the refill still leaves out the piece just shown, and the skipped one.
    let choice = try require(Visualizer.draw(rows, reverent: false, seen: ["p3", "p4", "p1"], passed: ["p2"], roll: 0, startRoll: 0))
    try expectEqual(choice.piece.id, "p3")
    let far = try require(Visualizer.draw(rows, reverent: false, seen: ["p3", "p4", "p1"], passed: ["p2"], roll: 0.99, startRoll: 0))
    try expectEqual(far.piece.id, "p4")
    // Every piece skipped: the list rules nothing out, and a piece not yet shown is tried again.
    let all = try require(Visualizer.draw(rows, reverent: false, seen: stored, passed: ["p2", "p3", "p4", "p1"], roll: 0, startRoll: 0))
    try expectEqual(all.piece.id, "p2")

    // Two pieces, the stored bag ["p1"], and p2 refused every time, as VisualizerPlayer.run draws:
    // p1 is shown on the try after each refusal, and p2 is never drawn twice in a row.
    let two = Array(rows.prefix(2))
    var bag = ["p1"], skipped: [String] = [], drawn: [String] = []
    for k in 0..<12 {
        let pick = try require(Visualizer.draw(two, reverent: false, seen: bag, passed: skipped, roll: Double(k % 4) / 4, startRoll: 0))
        let outcome: VisualizerOutcome = pick.piece.id == "p2" ? .notNow : .shown
        bag = Visualizer.bag(after: outcome, stored: bag, drawn: pick.seen)
        skipped = Visualizer.passed(after: outcome, piece: pick.piece.id, passed: skipped, rows: two, reverent: false)
        drawn.append(pick.piece.id)
    }
    try expectEqual(drawn, Array(repeating: ["p2", "p1"], count: 6).flatMap { $0 })
    try expectEqual(bag, ["p1"], "the refused piece was spent")

    // The same two pieces, and p1 times out once, on its first try (PR 156 review, round 2). Both are
    // then passed; p1 works again and must be drawn on the try after each refusal of p2, as before.
    bag = ["p1"]; skipped = []; drawn = []
    var shown: [String] = [], p1Tries = 0
    for k in 0..<12 {
        let pick = try require(Visualizer.draw(two, reverent: false, seen: bag, passed: skipped, roll: Double(k % 4) / 4, startRoll: 0))
        var outcome = VisualizerOutcome.notNow
        if pick.piece.id == "p1" { p1Tries += 1; if p1Tries > 1 { outcome = .shown } }
        bag = Visualizer.bag(after: outcome, stored: bag, drawn: pick.seen)
        skipped = Visualizer.passed(after: outcome, piece: pick.piece.id, passed: skipped, rows: two, reverent: false)
        drawn.append(pick.piece.id)
        if outcome == .shown { shown.append(pick.piece.id) }
    }
    try expectEqual(drawn, Array(repeating: ["p2", "p1"], count: 6).flatMap { $0 }, "a piece that failed once was not tried again")
    try expectEqual(shown, Array(repeating: "p1", count: 5))
    try expectEqual(bag, ["p1"])
    // p1's file is broken every time and p2 times out once, then works (PR 156 review, round 3).
    // p2 must come back; before, the list stayed ["p2"] and only the broken p1 was drawn.
    bag = ["p1"]; skipped = []; drawn = []; shown = []
    var p2Tries = 0
    for k in 0..<12 {
        let pick = try require(Visualizer.draw(two, reverent: false, seen: bag, passed: skipped, roll: Double(k % 4) / 4, startRoll: 0))
        var outcome = VisualizerOutcome.broken
        if pick.piece.id == "p2" { p2Tries += 1; outcome = p2Tries > 1 ? .shown : .notNow }
        bag = Visualizer.bag(after: outcome, stored: bag, drawn: pick.seen)
        skipped = Visualizer.passed(after: outcome, piece: pick.piece.id, passed: skipped, rows: two, reverent: false)
        drawn.append(pick.piece.id)
        if outcome == .shown { shown.append(pick.piece.id) }
    }
    try expectEqual(drawn, Array(repeating: ["p2", "p1"], count: 6).flatMap { $0 }, "a piece that failed once was shut out by a broken one")
    try expectEqual(shown, Array(repeating: "p2", count: 5))
    // p1 and p2 are broken every time and p3 times out once, then works (PR 156 review, round 4).
    // Before, the list stayed ["p3"] and the two broken pieces took every draw.
    let three = Array(rows.prefix(3))
    bag = []; skipped = []; drawn = []; shown = []
    var p3Tries = 0
    for _ in 0..<12 {
        let pick = try require(Visualizer.draw(three, reverent: false, seen: bag, passed: skipped, roll: 0.99, startRoll: 0))
        var outcome = VisualizerOutcome.broken
        if pick.piece.id == "p3" { p3Tries += 1; outcome = p3Tries > 1 ? .shown : .notNow }
        bag = Visualizer.bag(after: outcome, stored: bag, drawn: pick.seen)
        skipped = Visualizer.passed(after: outcome, piece: pick.piece.id, passed: skipped, rows: three, reverent: false)
        drawn.append(pick.piece.id)
        if outcome == .shown { shown.append(pick.piece.id) }
    }
    try expectEqual(Array(drawn.prefix(4)), ["p3", "p2", "p1", "p3"], "a piece that failed once was shut out by two broken ones")
    try expectEqual(shown.count, 4, "drawn \(drawn)")
    // The list itself: the pieces tried since one last played. A failed try adds its piece, a broken
    // file too; when that names every piece the list starts again with that piece alone.
    try expectEqual(Visualizer.passed(after: .notNow, piece: "p2", passed: [], rows: two, reverent: false), ["p2"])
    try expectEqual(Visualizer.passed(after: .notNow, piece: "p2", passed: ["p2"], rows: two, reverent: false), ["p2"])
    try expectEqual(Visualizer.passed(after: .notNow, piece: "p1", passed: ["p2"], rows: two, reverent: false), ["p1"])
    try expectEqual(Visualizer.passed(after: .notNow, piece: "p3", passed: ["p2"], rows: rows, reverent: false), ["p2", "p3"])
    try expectEqual(Visualizer.passed(after: .shown, piece: "p1", passed: ["p2"], rows: two, reverent: false), [])
    try expectEqual(Visualizer.passed(after: .broken, piece: "p1", passed: ["p2"], rows: two, reverent: false), ["p1"])
    try expectEqual(Visualizer.passed(after: .broken, piece: "p1", passed: ["p2"], rows: three, reverent: false), ["p2", "p1"])
    try expectEqual(Visualizer.passed(after: .broken, piece: "p3", passed: ["p2", "p1"], rows: three, reverent: false), ["p3"])
    try expectEqual(Visualizer.passed(after: .superseded, piece: "p1", passed: ["p2"], rows: two, reverent: false), ["p2"])
    // One piece alone: the list names it, and `draw` still draws it.
    try expectEqual(Visualizer.passed(after: .notNow, piece: "p1", passed: [], rows: [rows[0]], reverent: false), ["p1"])
    try expectEqual(Visualizer.draw([rows[0]], reverent: false, seen: [], passed: ["p1"], roll: 0, startRoll: 0)?.piece.id, "p1")
    // A religious channel counts only its own pieces: one Nature piece refused fills the list.
    let mixed = two + [VisualizerPiece(id: "n", title: nil, category: nil, seconds: 1800, play_url: "u", reverent: true)]
    try expectEqual(Visualizer.passed(after: .notNow, piece: "n", passed: ["p1"], rows: mixed, reverent: true), ["n"])
    try expectEqual(Visualizer.passed(after: .notNow, piece: "n", passed: [], rows: mixed, reverent: false), ["n"])
    try expectEqual(Visualizer.passed(after: .notNow, piece: "n", passed: ["p1"], rows: mixed, reverent: false), ["p1", "n"])
    // A religious channel with two Nature pieces among the sound pieces (PR 156 review, round 4):
    // n1 times out once and n2's file is broken. The sound pieces are never in the list, and the
    // list must start again without waiting for them, or n1 stays in it.
    let nature = mixed + [VisualizerPiece(id: "n2", title: nil, category: nil, seconds: 1800, play_url: "u", reverent: true)]
    try expectEqual(Visualizer.passed(after: .broken, piece: "n2", passed: ["n"], rows: nature, reverent: true), ["n2"])
    bag = ["p1"]; skipped = []; drawn = []; shown = []
    var nTries = 0
    for _ in 0..<8 {
        let pick = try require(Visualizer.draw(nature, reverent: true, seen: bag, passed: skipped, roll: 0, startRoll: 0))
        var outcome = VisualizerOutcome.broken
        if pick.piece.id == "n" { nTries += 1; outcome = nTries > 1 ? .shown : .notNow }
        bag = Visualizer.bag(after: outcome, stored: bag, drawn: pick.seen)
        skipped = Visualizer.passed(after: outcome, piece: pick.piece.id, passed: skipped, rows: nature, reverent: true)
        try expect(skipped.count < 2, "the list named both Nature pieces: \(skipped)")
        drawn.append(pick.piece.id)
        if outcome == .shown { shown.append(pick.piece.id) }
    }
    try expectEqual(drawn, Array(repeating: ["n", "n2"], count: 4).flatMap { $0 }, "a Nature piece that failed once was shut out, or a sound piece was drawn")
    try expectEqual(shown, ["n", "n", "n"])

    // What a failed file counts as: the network and a refusal may pass; anything else is the file.
    func error(_ domain: String, _ code: Int, under: NSError? = nil) -> NSError {
        NSError(domain: domain, code: code, userInfo: under.map { [NSUnderlyingErrorKey: $0] } ?? [:])
    }
    try expectEqual(Visualizer.outcome(ofFailure: error(NSURLErrorDomain, NSURLErrorNotConnectedToInternet)), .notNow)
    try expectEqual(Visualizer.outcome(ofFailure: error("AVFoundationErrorDomain", -11800, under: error(NSURLErrorDomain, NSURLErrorTimedOut))), .notNow)
    try expectEqual(Visualizer.outcome(ofFailure: error("AVFoundationErrorDomain", -11800, under: error(NSOSStatusErrorDomain, -12660))), .notNow, "a 403 is a refusal")
    try expectEqual(Visualizer.outcome(ofFailure: error("AVFoundationErrorDomain", -11829)), .broken, "a file that cannot be opened")
    try expectEqual(Visualizer.outcome(ofFailure: nil), .broken)
    try expect(VisualizerOutcome.shown.countsAsSeen && VisualizerOutcome.broken.countsAsSeen)
    try expect(!VisualizerOutcome.notNow.countsAsSeen && !VisualizerOutcome.superseded.countsAsSeen)
}

/// PR 156, round 5. Rounds 2, 3 and 4 each found one more arrangement where a piece that works was
/// never shown again. This runs every small arrangement through the three functions
/// VisualizerPlayer.run calls, in its order, and names the first arrangement that breaks a rule.
func visualizerNoArrangementShutsAPieceOut() throws {
    // What a piece does on each try: plays, has a broken file, never opens, opens on its 2nd or 3rd try,
    // or plays once and then never opens again.
    enum Kind: String, CaseIterable { case works, broken, never, once, twice, lapses }
    func outcome(_ kind: Kind, try n: Int) -> VisualizerOutcome {
        switch kind {
        case .works: return .shown
        case .broken: return .broken
        case .never: return .notNow
        case .once: return n > 1 ? .shown : .notNow
        case .twice: return n > 2 ? .shown : .notNow
        case .lapses: return n == 1 ? .shown : .notNow
        }
    }
    func piece(_ id: String, reverent: Bool?) -> VisualizerPiece {
        VisualizerPiece(id: id, title: nil, category: nil, seconds: 1800, play_url: "u", reverent: reverent)
    }
    // Every ordered choice of pieces: a stored bag keeps the order its pieces were spent in.
    func orders(_ ids: [String]) -> [[String]] {
        [[]] + ids.flatMap { id in orders(ids.filter { $0 != id }).map { [id] + $0 } }
    }
    let rolls: [(name: String, at: (Int) -> Double)] = [
        ("0", { _ in 0 }), ("0.999", { _ in 0.999 }), ("k%3/3", { Double($0 % 3) / 3 }),
        ("k%2/2", { Double($0 % 2) / 2 }), ("k%4/4", { Double($0 % 4) / 4 }),
        ("k%5/5", { Double($0 % 5) / 5 }), ("k%7/7", { Double($0 % 7) / 7 }),
    ]
    // The limits are written here and are not read from the rule. With n pieces, m = n - 1 others:
    //   waitLimit  the most tries the others get between two tries of one piece, m*m + m + 1.
    //              m while the list of failed pieces fills and starts again; m(m+1)/2 in a round of
    //              the bag, where each piece that plays lets the failed ones be tried again; 1 for
    //              the refill; m(m-1)/2 in the next round, which has one piece fewer. One piece
    //              alone is tried every time.
    //   shownLimit the most tries in a row that do not show a piece that works, 3 * waitLimit + 2:
    //              the slowest piece here opens on its third try, so three waits and two failed tries.
    let waitLimit = [1: 0, 2: 3, 3: 7, 4: 13]
    let shownLimit = [1: 2, 2: 11, 3: 23, 4: 41]
    var runs = 0
    for count in 1...4 {
        let ids = (1...count).map { "p\($0)" }
        let wait = try require(waitLimit[count]), gap = try require(shownLimit[count])
        // Long enough for a piece to pass its limit. Four pieces take the first three rolls on a
        // sound channel and the first on a religious one, to keep the run short; fewer take all
        // seven and the first three.
        let tries = gap + 4
        let rollCount = count < 4 ? (sound: 7, nature: 3) : (sound: 3, nature: 1)
        var kinds = [[Kind]]([[]])
        for _ in ids { kinds = kinds.flatMap { head in Kind.allCases.map { head + [$0] } } }
        // Up to three pieces: every stored bag. Four pieces: the empty bag, each single piece and the
        // full bag both ways round. Always two bags that name a piece no longer in the list.
        let bags = (count < 4 ? orders(ids) : [[]] + ids.map { [$0] } + [ids, ids.reversed()]) + [["gone"], [ids[0], "gone"]]
        for kindList in kinds {
            let eventually = kindList.map { $0 != .broken && $0 != .never && $0 != .lapses }
            // The same pieces on a sound channel, then as the Nature pieces of a religious channel
            // whose list and bag also hold sound pieces, which must never be drawn or counted there.
            for reverent in [false, true] {
                let rows = reverent
                    ? [piece("s1", reverent: nil)] + ids.map { piece($0, reverent: true) } + [piece("s2", reverent: false)]
                    : ids.map { piece($0, reverent: nil) }
                for bag in bags {
                    for roll in rolls.prefix(reverent ? rollCount.nature : rollCount.sound) {
                        runs += 1
                        var stored = reverent ? ["s1"] + bag : bag
                        var passed: [String] = [], drawn: [String] = []
                        var tried = [Int](repeating: 0, count: count)
                        var lastTry = [Int](repeating: -1, count: count), lastShown = [Int](repeating: -1, count: count)
                        var failedLast = -1
                        let name = { "\(count) pieces \(kindList.map(\.rawValue)), stored bag \(bag), roll \(roll.name), reverent \(reverent); drawn \(drawn)" }
                        for k in 0..<tries {
                            let pick = try require(Visualizer.draw(rows, reverent: reverent, seen: stored, passed: passed, roll: roll.at(k), startRoll: 0), "no piece drawn")
                            let id = pick.piece.id
                            drawn.append(id)
                            let i = try require(ids.firstIndex(of: id), "\(name()): \(id) does not suit the channel")
                            tried[i] += 1
                            let how = outcome(kindList[i], try: tried[i])
                            // (b) A piece that failed is not the next one drawn while another piece suits.
                            try expect(count == 1 || i != failedLast, "\(name()): \(id) failed and was drawn again at once")
                            // (c) A try that failed for now leaves the bag as it was.
                            let after = Visualizer.bag(after: how, stored: stored, drawn: pick.seen)
                            if how == .notNow { try expectEqual(after, stored, "\(name()): a try that failed for now changed the bag") }
                            stored = after
                            passed = Visualizer.passed(after: how, piece: id, passed: passed, rows: rows, reverent: reverent)
                            failedLast = how == .shown ? -1 : i
                            lastTry[i] = k
                            if how == .shown { lastShown[i] = k }
                            for j in 0..<count {
                                // Every piece, failing or not, keeps being tried: a file or a link can come back.
                                // k - lastTry[j] is the number of draws, this one included, since this piece's last try (0 for the piece just drawn).
                                try expect(k - lastTry[j] <= wait, "\(name()): the others had \(k - lastTry[j]) tries since \(ids[j]) was last tried (limit \(wait))")
                                // (a) A piece that works is shown.
                                if eventually[j] {
                                    try expect(k - lastShown[j] <= gap, "\(name()): \(ids[j]) works and was not shown for \(k - lastShown[j]) tries (limit \(gap))")
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    try expectEqual(runs, (6 * 4 + 36 * 7 + 216 * 18) * 10 + 1296 * 9 * 4, "the number of arrangements run")
}

func visualizerModesCycle() throws {
    try expectEqual(VisualizerMode.current(reverent: false, stored: nil, storedNature: nil), .khajistan)
    try expectEqual(VisualizerMode.current(reverent: true, stored: "khajistan", storedNature: nil), .nature)
    try expectEqual(VisualizerMode.current(reverent: false, stored: "khajistan", storedNature: "nature"), .khajistan)
    try expectEqual(VisualizerMode.current(reverent: true, stored: "dancer", storedNature: "nature"), .nature)
    // The dancer is never a reverent choice, and nature never a sound one (negative cases).
    try expectEqual(VisualizerMode.current(reverent: true, stored: nil, storedNature: "dancer"), .nature)
    try expectEqual(VisualizerMode.current(reverent: false, stored: "nature", storedNature: nil), .khajistan)
    try expectEqual(VisualizerMode.dancer.next(reverent: false), .khajistan)
    try expectEqual(VisualizerMode.khajistan.next(reverent: false), .off)
    try expectEqual(VisualizerMode.off.next(reverent: false), .dancer)
    try expectEqual(VisualizerMode.off.next(reverent: true), .nature)
    try expectEqual(VisualizerMode.nature.next(reverent: true), .off)
    try expectEqual(VisualizerMode.khajistan.label, "Visualizer \u{00B7} Khajistan")
    // The iPhone has no dancer: it cycles off, khajistan, Khajistan by default; a stored dancer reads as the default.
    try expectEqual(VisualizerMode.current(reverent: false, stored: nil, storedNature: nil, dancer: false), .khajistan)
    try expectEqual(VisualizerMode.current(reverent: false, stored: "dancer", storedNature: nil, dancer: false), .khajistan)
    try expectEqual(VisualizerMode.current(reverent: false, stored: "off", storedNature: nil, dancer: false), .off)
    try expectEqual(VisualizerMode.current(reverent: false, stored: "khajistan", storedNature: nil, dancer: false), .khajistan)
    try expectEqual(VisualizerMode.off.next(reverent: false, dancer: false), .khajistan)
    try expectEqual(VisualizerMode.khajistan.next(reverent: false, dancer: false), .off)
    try expectEqual(VisualizerMode.off.next(reverent: true, dancer: false), .nature)
}

func afterHoursCarriesNoCaptions() throws {
    let p = try decode(Programming.self, """
    {"_meta":{"channels":[{"id":"after-hours","number":1,"name":"Channel 1 · After Hours"},
                          {"id":"iran-film","number":2,"name":"Channel 2 · Iranian Films"}]},
     "shows":{},"programme_order":[],"programmes":{},"days":[]}
    """)
    try expect(!StationClock.carriesCaptions(p, number: 1), "After Hours carries no captions")
    try expect(StationClock.carriesCaptions(p, number: 2), "a film channel keeps its captions")
    // A different channel at number 1 keeps them: the rule follows the id, not the number.
    let old = try decode(Programming.self, """
    {"_meta":{"channels":[{"id":"transfers","number":1,"name":"Channel 1"}]},
     "shows":{},"programme_order":[],"programmes":{},"days":[]}
    """)
    try expect(StationClock.carriesCaptions(old, number: 1), "number 1 alone is not After Hours")
}

/// The Lost Lollywood Soundtracks fade at a handover (owner, 2026-12-21: "i need fade between the
/// files playing on the lollywood soundtracks channel on the transmission so they dont abruptly
/// stop before a new track starts", then the crossfade, then "Schedule counts it"). The website's
/// attachHandoverFade, crossfadeHandover and runSeconds (archive PR 328, 0ecd1fae5). Figures
/// written here, not read from HandoverFade.
func handoverFadeOnlyOnTheSoundtracks() throws {
    func programme(_ show: String, cleanEnd: Double?, crossfade: Double? = nil) -> Programming.Programme {
        var p = Programming.Programme(id: "tv-yh-x", title: "x", seconds: 200, nominal_minutes: nil, clean_start: 10,
                                      clean_end: cleanEnd, show: show, channel: 6, play_url: nil, audio_only: true,
                                      custodian: nil, transfer: nil, work_kind: nil, country: nil, description: nil,
                                      subtitle_url: nil)
        p.crossfade = crossfade
        return p
    }
    func air(_ show: String, cleanEnd: Double?, crossfade: Double? = nil, seekTo: Double = 0) -> OnAir {
        let p = programme(show, cleanEnd: cleanEnd, crossfade: crossfade)
        return OnAir(channelId: "ch6", date: "2026-12-21",
                     slot: Programming.Slot(start: "00:00", start_minute: 0, minutes: 1440, show: show, programmes: [0]),
                     rosterIndex: 0, show: Programming.Show(slug: show, name: show, line: nil, channel: "ch6"),
                     programmeId: p.id, programme: p, into: 0, seekTo: seekTo, startLabel: "00:00", endLabel: "24:00")
    }
    // The clock counts the overlap where the schedule marks it, on the mark and not the show.
    try expectEqual(StationClock.runSeconds(programme("lollywood-soundtracks", cleanEnd: 20)), 170)
    try expectEqual(StationClock.runSeconds(programme("lollywood-soundtracks", cleanEnd: 20, crossfade: 4)), 166)
    try expectEqual(StationClock.runSeconds(programme("state-tv", cleanEnd: 20, crossfade: 4)), 166)
    try expectEqual(StationClock.runSeconds(programme("lollywood-soundtracks", cleanEnd: 20, crossfade: 0)), 170)
    // The mark decodes; a wrong type is dropped, never fatal to the month.
    let decoder = JSONDecoder()
    let marked = try decoder.decode(Programming.Programme.self, from: Data(#"{"id":"a","title":"a","crossfade":4}"#.utf8))
    try expectEqual(marked.crossfade, 4)
    let odd = try decoder.decode(Programming.Programme.self, from: Data(#"{"id":"b","title":"b","crossfade":"4"}"#.utf8))
    try expectEqual(odd.crossfade, nil)

    // Marked: the handover is the crossing point, crossfade seconds before the music ends, and
    // both fades take the mark's length. No fade-out before it: the crossing fades the old file.
    let crossing = air("lollywood-soundtracks", cleanEnd: 20, crossfade: 4)
    try expectEqual(HandoverFade.crossfade(crossing), 4)
    try expectEqual(ProgrammeEnd.tail(crossing), 20)
    try expect(ProgrammeEnd.reached(at: 176, duration: 200, tail: 20 + 4))
    try expect(!ProgrammeEnd.reached(at: 175.9, duration: 200, tail: 20 + 4))
    // Only a soundtrack crosses: a mark anywhere else changes the clock and nothing in the player.
    try expectEqual(HandoverFade.crossfade(air("state-tv", cleanEnd: 20, crossfade: 4)), nil)
    try expect(HandoverFade.fadeOut(crossing) == nil)
    try expectEqual(HandoverFade.fadeIn(crossing, handover: true), 4)
    try expectEqual(HandoverFade.fadeIn(air("lollywood-soundtracks", cleanEnd: 20, crossfade: 6), handover: true), 6)

    // Unmarked soundtrack: fade out over the 4 s before the music ends, hand over there, and the
    // next fades in over 4 s.
    let soundtrack = air("lollywood-soundtracks", cleanEnd: 20)
    try expectEqual(HandoverFade.crossfade(soundtrack), nil)
    try expectEqual(ProgrammeEnd.tail(soundtrack), 20)
    try expectEqual(HandoverFade.fadeOut(soundtrack)?.tail, 20)
    try expectEqual(HandoverFade.fadeOut(soundtrack)?.seconds, 4)
    try expectEqual(HandoverFade.fadeOut(air("lollywood-soundtracks", cleanEnd: nil))?.tail, 0)
    try expectEqual(HandoverFade.fadeIn(soundtrack, handover: true), 4)
    // Also when the file joins the clock past its head: keyed on the handover, not the position.
    try expectEqual(HandoverFade.fadeIn(air("lollywood-soundtracks", cleanEnd: 20, seekTo: 37), handover: true), 4)
    // A viewer tuning in gets the player's own ramp.
    try expectEqual(HandoverFade.fadeIn(soundtrack, handover: false), nil)
    // No other show fades.
    let other = air("state-tv", cleanEnd: 20)
    try expect(HandoverFade.fadeOut(other) == nil)
    try expectEqual(HandoverFade.fadeIn(other, handover: true), nil)

    // A 200 s file with 20 s of dead air: the music ends at 180, so the fade runs 176 to 180.
    try expectEqual(HandoverFade.outRamp(at: 175.9, duration: 200, tail: 20), nil)
    try expectEqual(HandoverFade.outRamp(at: 176, duration: 200, tail: 20), 4)
    try expectEqual(HandoverFade.outRamp(at: 179.5, duration: 200, tail: 20), 0.5)
    try expectEqual(HandoverFade.outRamp(at: 190, duration: 200, tail: 20), 0)
    try expectEqual(HandoverFade.outRamp(at: 0, duration: .nan, tail: 0), nil)
}

/// A programme hands over at its clean_end, as the site's receiver does and as the station clock
/// counts it (owner, 2026-12-21: "Fix the apps"): 120 of the 654 soundtracks end in up to 29.5 s
/// of silence, and an app that played to the file's end put that dead air between two tracks.
/// Figures written here, not read from ProgrammeEnd.
func programmeHandsOverAtItsCleanEnd() throws {
    func air(_ show: String, cleanEnd: Double?) -> OnAir {
        let p = Programming.Programme(id: "p", title: "p", seconds: 200, nominal_minutes: nil, clean_start: nil,
                                      clean_end: cleanEnd, show: show, channel: 1, play_url: nil, audio_only: nil,
                                      custodian: nil, transfer: nil, work_kind: nil, country: nil, description: nil,
                                      subtitle_url: nil)
        return OnAir(channelId: "c", date: "2026-12-21",
                     slot: Programming.Slot(start: "00:00", start_minute: 0, minutes: 1440, show: show, programmes: [0]),
                     rosterIndex: 0, show: Programming.Show(slug: show, name: show, line: nil, channel: "c"),
                     programmeId: p.id, programme: p, into: 0, seekTo: 0, startLabel: "00:00", endLabel: "24:00")
    }
    // Every show, as on the site: a soundtrack's silence and an uploader's closing slide alike.
    try expectEqual(ProgrammeEnd.tail(air("lollywood-soundtracks", cleanEnd: 20)), 20)
    try expectEqual(ProgrammeEnd.tail(air("mujra-masti", cleanEnd: 7.5)), 7.5)
    // No clean_end, or zero: the file plays to its end.
    try expectEqual(ProgrammeEnd.tail(air("lollywood-soundtracks", cleanEnd: nil)), nil)
    try expectEqual(ProgrammeEnd.tail(air("lollywood-soundtracks", cleanEnd: 0)), nil)
    // A 200 s file with 20 s of dead air hands over at 180, not 200.
    try expect(!ProgrammeEnd.reached(at: 179.9, duration: 200, tail: 20))
    try expect(ProgrammeEnd.reached(at: 180, duration: 200, tail: 20))
    try expect(ProgrammeEnd.reached(at: 190, duration: 200, tail: 20))
    try expect(!ProgrammeEnd.reached(at: 190, duration: .nan, tail: 20), "a length not yet known never ends early")
    try expect(!ProgrammeEnd.reached(at: 0, duration: 0, tail: 20))
    // The Apple TV cues the next programme 30 s before the handover, not before the file's end.
    try expectEqual(ProgrammeEnd.length(duration: 200, tail: 20), 180)
    try expectEqual(ProgrammeEnd.length(duration: 200, tail: nil), 200)
    try expect(ProgrammeCue.due(duration: ProgrammeEnd.length(duration: 200, tail: 20), at: 155))
    try expect(!ProgrammeCue.due(duration: ProgrammeEnd.length(duration: 200, tail: 20), at: 145))
}

/// The strip's-end watch leaves a marked soundtrack to its own crossing only where that crossing
/// will happen in time: never for a file too short to cross, and not within half a second of the
/// handover, where the 4 Hz crossing tick can come after it. Figures written here.
func stripWatchLeavesOnlyACrossingThatWillHappen() throws {
    // A 200 s file, 20 s of dead air, a 4 s crossfade: the crossing point is 176 s.
    try expect(HandoverFade.crossesBefore(at: 172.6, duration: 200, tail: 20, cross: 4, within: 4), "3.4 s to go of 4")
    try expect(HandoverFade.crossesBefore(at: 177, duration: 200, tail: 20, cross: 4, within: 4), "already past it")
    // Within half a second of the handover it might cross too late: the watch fades it.
    try expect(!HandoverFade.crossesBefore(at: 172.2, duration: 200, tail: 20, cross: 4, within: 4), "3.8 s to go of 4")
    try expect(!HandoverFade.crossesBefore(at: 170, duration: 200, tail: 20, cross: 4, within: 4))
    // Music no longer than the crossfade never crosses (the player's own `music > cross`), so the
    // watch fades it.
    try expect(!HandoverFade.crossesBefore(at: 1, duration: 200, tail: 197, cross: 4, within: 4), "3 s of music, 4 s crossfade")
    try expect(!HandoverFade.crossesBefore(at: 1, duration: 200, tail: 196, cross: 4, within: 4), "music equal to the crossfade")
    // A length not yet known: the watch fades it.
    try expect(!HandoverFade.crossesBefore(at: 100, duration: .nan, tail: 20, cross: 4, within: 4))
}

/// Whether a crossing will be taken is read off the clock at the crossing, not when it is asked:
/// the strip's-end watch asks about 4 s ahead, when a strip's last programme is still on the
/// clock, and the crossing at the strip's end is then taken (the site's crossfadeHandover).
func crossingIsTakenWhereTheClockHasMovedOn() throws {
    let p = try syntheticSchedule()
    // 06:00 strip, roster 600 + 270 + 300 s: its last entry runs 870 to 1170 s in.
    let last = try require(StationClock.onAir(p, channel: 1, at: pkt(2026, 10, 10, 6, 14, 40)))
    try expectEqual(last.rosterIndex, 2)
    // While the clock still has it, no: handing over would start the strip again.
    try expect(!StationClock.crossingTaken(p, from: last, at: pkt(2026, 10, 10, 6, 19, 0)))
    // Asked at the same moment about a crossing 40 s later, when the clock is on the next
    // programme: yes. Asking "now" instead says no and fades a crossing that will happen.
    try expect(StationClock.crossingTaken(p, from: last, at: pkt(2026, 10, 10, 6, 19, 40)))
    // At the next strip: yes.
    try expect(StationClock.crossingTaken(p, from: last, at: pkt(2026, 10, 10, 7, 0, 5)))
    // Off air after it: no.
    try expect(!StationClock.crossingTaken(p, from: last, at: pkt(2026, 10, 10, 8, 0, 5)))
    // A strip's end, a second either side: the 23:00 strip (one programme) into the next day's
    // 00:00 strip.
    let lateNight = try require(StationClock.onAir(p, channel: 1, at: pkt(2026, 10, 10, 23, 30, 0)))
    try expect(!StationClock.crossingTaken(p, from: lateNight, at: pkt(2026, 10, 10, 23, 59, 59)))
    try expect(StationClock.crossingTaken(p, from: lateNight, at: pkt(2026, 10, 11, 0, 0, 0)))
    // Mid-roster: always.
    let first = try require(StationClock.onAir(p, channel: 1, at: pkt(2026, 10, 10, 6, 5, 0)))
    try expectEqual(first.rosterIndex, 0)
    try expect(StationClock.crossingTaken(p, from: first, at: pkt(2026, 10, 10, 6, 5, 0)))
}

let tests: [(String, () throws -> Void)] = [
    ("A crossing is taken where the clock has moved on", crossingIsTakenWhereTheClockHasMovedOn),
    ("The strip watch leaves only a crossing that will happen", stripWatchLeavesOnlyACrossingThatWillHappen),
    ("A programme hands over at its clean_end", programmeHandsOverAtItsCleanEnd),
    ("Handover fade: only the soundtracks, keyed on the handover", handoverFadeOnlyOnTheSoundtracks),
    ("Pics/Vids held to videos drops every photo", pnvVideosOnlyDropsEveryPhoto),
    ("programmeDecodesRomanTitleAndYear", programmeDecodesRomanTitleAndYear),
    ("filmControlRowOffersPlayAndPiP", filmControlRowOffersPlayAndPiP),
    ("pipSoundFadesBackOnlyWhereItShould", pipSoundFadesBackOnlyWhereItShould),
    ("pipCaptionFeedReadsEveryTick", pipCaptionFeedReadsEveryTick),
    ("pipPlayFollowerPassesOnTheWindowsOwnPlayOnce", pipPlayFollowerPassesOnTheWindowsOwnPlayOnce),
    ("pipLifecycleReadsWhoClosedTheWindow", pipLifecycleReadsWhoClosedTheWindow),
    ("pipFollowerLoadsEachProgrammeOnce", pipFollowerLoadsEachProgrammeOnce),
    ("pipSubtitleStepLoadsAndHandsOff", pipSubtitleStepLoadsAndHandsOff),
    ("pipWindowChoiceMovesOffAStoredFile", pipWindowChoiceMovesOffAStoredFile),
    ("pipCaptionIsSizedForTheWindow", pipCaptionIsSizedForTheWindow),
    ("After Hours carries no captions; the rule follows the id", afterHoursCarriesNoCaptions),
    ("visualizerPicksByTheHalfHour", visualizerPicksByTheHalfHour),
    ("visualizerShuffleBagShowsEveryPiece", visualizerShuffleBagShowsEveryPiece),
    ("Visualizer: a try that failed for now does not spend a piece", visualizerBagKeepsAPieceThatFailedForNow),
    ("Visualizer: no arrangement of failing pieces shuts a working piece out", visualizerNoArrangementShutsAPieceOut),
    ("visualizerModesCycle", visualizerModesCycle),
    ("scheduleCacheKeepsOneMonthWithItsTag", scheduleCacheKeepsOneMonthWithItsTag),
    ("Remote: a swipe is told from a press", remoteGestureTellsASwipeFromAPress),
    ("Remote map: the whole table", remoteMapIsTheOwnersTable),
    ("Remote: a random channel is never the one playing", remoteRandomChannelIsNeverTheOnePlaying),
    ("Remote: a double click is told from two single clicks", clickTallyTellsADoubleFromTwoSingles),
    ("Guide timeline: a run counts its songs", guideRunsCountTheirSongs),
    ("storedSubtitlesAnswer", storedSubtitlesAnswer),
    ("liveChannelsShowTheirLocalTime", liveChannelsShowTheirLocalTime),
    ("aGuideTurnSettlesItsRowsByTheRead", aGuideTurnSettlesItsRowsByTheRead),
    ("pnvShuffleWalkWrapsOnce", pnvShuffleWalkWrapsOnce),
    ("pnvNextLapNeverRepeatsAtTheSeam", pnvNextLapNeverRepeatsAtTheSeam),
    ("serverClockCorrectsASlowDevice", serverClockCorrectsASlowDevice),
    ("serverClockFloorKeepsAnAccurateDevice", serverClockFloorKeepsAnAccurateDevice),
    ("serverClockIgnoresASupersededRequest", serverClockIgnoresASupersededRequest),
    ("serverClockReadsTheHTTPDateHeader", serverClockReadsTheHTTPDateHeader),
    ("serverClockKeepsNoFailedReadingAndForceReplacesAnOldOne", serverClockKeepsNoFailedReadingAndForceReplacesAnOldOne),
    ("nowPlayingReadsTheRPC", nowPlayingReadsTheRPC),
    ("houseSongsFindTheSpan", houseSongsFindTheSpan),
    ("nowPlayingKeepsThroughMisses", nowPlayingKeepsThroughMisses),
    ("Letterbox cuts black bars and leaves dark pictures whole", letterboxCutsBlackBarsAndLeavesDarkPicturesWhole),
    ("Still cache keeps its bound and drops the oldest first", stillCacheKeepsItsBoundAndDropsTheOldestFirst),
    ("Still plan takes one at a time, spaced and capped", stillPlanTakesOneAtATimeSpacedAndCapped),
    ("Receiver first Pause invalidates pending resolver and channel change", receiverPauseInvalidatesPendingResolver),
    ("Caption continuation rejects stale paid work after token refresh", captionContinuationRejectsStalePaidWork),
    ("Receiver opening starts once and respects manual/deep-link intent", receiverOpeningDoesNotRestartOrOverrideIntent),
    ("Receiver captions preserve explicit rights refusals", receiverCaptionsRespectDeniedRights),
    ("Skin follows the sun: noon, midnight, 0 degrees, either side of +6", skinFollowsTheSun),
    ("Skin hex triples", skinColours),
    ("Skin choice: Automatic follows the sun, a fixed choice holds", skinChoiceResolvesAutomaticAndFixed),
    ("ReceiverIndex regions, URLs and medium lines", receiverIndexRegionsAndLines),
    ("ReceiverIndex without cameraFiles", receiverIndexWithoutCameraFiles),
    ("Channel decoding and active stream", channelDecodesAndFindsItsActiveStream),
    ("Channel.place drops what is unknown", channelPlaceDropsWhatIsNotKnown),
    ("Eligibility keeps the good, drops each withdrawal", eligibilityKeepsTheGoodAndDropsEachWithdrawal),
    ("Health older than two hours is not fresh", healthOlderThanTwoHoursIsNotFresh),
    ("Next live channel skips dead ones and wraps", nextLiveSkipsDeadChannelsAndWraps),
    ("Surf plan skips dead channels without spending the walk", surfPlanSkipsDeadChannelsWithoutSpendingTheWalk),
    ("Eligibility: duplicates once, sorted by name", eligibilityKeepsADuplicateOnceAndSortsByName),
    ("Controls fold the feeds", controlsFoldTheFeedsAndLastHealthRecordWins),
    ("Tiers on by default and medium labels", tiersAndMediumLabels),
    ("carrierURL encodes the stream id", carrierURLEncodesTheStreamID),
    ("Site sign-in outcomes", gateOutcomes),
    ("Carrier answer is validated", carrierAnswerIsValidated),
    ("validCarrier rules", validCarrierRules),
    ("Deep links parse", deepLinksParse),
    ("Deep links refuse what is not one", deepLinksRefuse),
    ("Transmission routes the three shapes", transmissionRoutesTheThreeShapes),
    ("Transmission never sends the token to another host", transmissionNeverSendsTheTokenToAnotherHost),
    ("Transmission rejects", transmissionRejects),
    ("Transmission requests", transmissionRequests),
    ("Transmission carriers", transmissionCarriers),
    ("Schedule URL, basic authorization, config", scheduleURLAndBasicAuthorization),
    ("Anon key is the site's anon role", anonKeyIsTheSitesAnonRole),
    ("Auth session from a body", authSessionFromBody),
    ("Auth refuses anonymous and malformed bodies", authSessionRefusesAnonymousAndMalformed),
    ("Auth error messages", authErrorMessages),
    ("Auth two-step sign-in", authTwoStep),
    ("Auth requests", authRequests),
    ("Session expiry and storage", sessionExpiryAndStorage),
    ("stationNow agrees with Calendar", stationNowAgreesWithCalendar),
    ("stationMonth follows Pakistan time", stationMonthFollowsPakistanTime),
    ("Clock labels", clockLabels),
    ("runSeconds rules", runSecondsRules),
    ("Guide timeline: the clock's answer, end to end", guideTimelineSynthetic),
    ("Guide timeline: a one-second seam between strips", guideTimelineSeamBetweenStrips),
    ("Guide timeline: what is under a minute joins the block before", guideTimelineJoinsWhatCannotBeSeen),
    ("Guide timeline: the same blocks whenever it is opened", guideTimelineReadsTheSameWhenOpened),
    ("Guide: which month to fetch", guideMonthToFetch),
    ("Guide timeline: off air never covers what follows it", guideTimelineKeepsWhatFollowsOffAir),
    ("Guide timeline: off air at the end of the months held", guideTimelineOffAirAtTheEndOfTheMonthsHeld),
    ("Guide timeline: dark across the month's end says when it is back", guideTimelineDarkAcrossTheMonthsEnd),
    ("Guide: the kind line reads the month that holds the cell", guideOnAirReadsTheMonthThatHoldsTheMoment),
    ("Guide: a programme carried past the last month held keeps its kind line", guideOnAirKeepsAProgrammeCarriedPastTheLastMonthHeld),
    ("Guide: the programme on now, across the month", guideNowNameAcrossTheMonth),
    ("Guide timeline: every day of a real month", guideTimelineRealMonth),
    ("Guide timeline: across the month's end", guideTimelineAcrossTheMonth),
    ("Guide timeline: the month after takes over at midnight", guideTimelineHandsOverAtMidnight),
    ("Guide grid: Right, Left, Up, Down and the window", guideGridMoves),
    ("Guide grid: a programme too short to read is folded into a neighbour", guideCellsFold),
    ("Guide grid: no cell too narrow to read, every day of a real month", guideCellsReadableRealMonth),
    ("Now and next: the next programme", nextProgrammeRule),
    ("Programme without a title decodes", programmeWithoutATitleDecodes),
    ("positionInSlot walks and wraps the roster", positionInSlotWalksAndWrapsTheRoster),
    ("slotAt and onAir on a hand-made schedule", slotAtAndOnAirOnTheSyntheticSchedule),
    ("The channel list follows the schedule order, Mujra first", channelListFollowsTheScheduleOrder),
    ("Channel Up and Down go round all seven channels", channelUpAndDownGoRoundTheDial),
    ("nextSlot rolls over every kind of day end", nextSlotRollsOverEveryKindOfDayEnd),
    ("Return time looks past tomorrow, and says the day a day or more off", returnTimeLooksPastTomorrow),
    ("Return time weighs each strip by its own day", returnTimeWeighsEachStripByItsOwnDay),
    ("A late-filed strip does not hide an earlier strip on the next day", aLateFiledStripDoesNotHideAnEarlierStripOnTheNextDay),
    ("A carried strip gives way when the day's own strip starts", aCarriedStripGivesWayWhenTheDaysOwnStripStarts),
    ("Up next names only a strip under a day away", upNextNamesOnlyAStripUnderADayAway),
    ("following() reads Up next from the clock", followingReadsUpNextFromTheClock),
    ("Up next crosses the month end from next_day", upNextCrossesTheMonthEndFromNextDay),
    ("The last programme of a full roster hands over, whatever the float sum", lastProgrammeHandsOverWhateverTheFloatSum),
    ("The last file ending on time tunes the next strip, with its end watch", lastFileEndingOnTimeTunesTheNextStrip),
    ("The last file at midnight tunes the next day's strip", lastFileAtMidnightTunesTomorrowsStrip),
    ("A short strip tuned early hands onward, not back", shortStripTunedEarlyHandsOnward),
    ("The month turns within the lead, and only then", monthTurnsOnlyWithinTheLead),
    ("A handover a hair before its whole second is on at that second", handoverAHairBeforeItsSecondIsOnAtThatSecond),
    ("The cut takes only the cued programme handed over", programmeCueTakesOnlyTheProgrammeHandedOver),
    ("following() walks the roster, then the clock", followingWalksTheRosterAndHandsBackToTheClock),
    ("upcoming() lists the next strips in order", upcomingListsTheNextStripsInOrder),
    ("A programme decodes year and part", programmeDecodesYearAndPart),
    ("upcoming() walks on from prev_day on the 1st", upcomingWalksOnFromPrevDay),
    ("secondsLeft() counts down to the slot end", secondsLeftCountsDownToTheSlotEnd),
    ("Real schedule: upcoming() agrees with onAir", realUpcomingAgreesWithOnAir),
    ("following() asked late keeps the last short ident in Up next", followingAskedLateKeepsTheLastShortIdentInUpNext),
    ("following() before a strip starts keeps the asked second", followingBeforeTheStripStartsKeepsTheAskedSecond),
    ("Real schedule: following() agrees with onAir at every handover", realFollowingAgreesWithOnAirAtEveryHandover),
    ("StationClock matches the site's JS (differential)", stationClockMatchesTheJS),
    ("StationClock matches the site's JS past midnight (seconds, prev_day)", stationClockMatchesTheJSPastMidnight),
    ("A dropped connection is sent once more, for GET and HEAD only", aDroppedConnectionIsSentOnceMoreForARepeatableRequestOnly),
    ("A player is retuned only for the network, never past a refusal", aPlayerIsRetunedOnlyForTheNetwork),
    ("A burst of failed requests starts one network check, not one each", aBurstOfFailuresStartsOneAsking),
    ("A request started on the old route retries on the new one", aRequestStartedOnTheOldRouteRetriesOnTheNewOne),
    ("The differential comparator can fail", differentialComparatorCanFail),
    ("Edges and the end of the grid", stationClockEdgesAndTheEndOfTheGrid),
    ("following() at every fixture instant", followingAgreesWithTheRosterAtEveryFixtureInstant),
    ("Real receiver-index.json decodes", realReceiverIndexDecodes),
    ("Real shards and withdrawal feeds decode", realShardsAndWithdrawalFeedsDecode),
    ("Every real region shard decodes", everyRealShardDecodes),
    ("Real programming decodes in every month", realProgrammingDecodesInEveryMonth),
    ("Real schedule clock invariants", realProgrammingClockInvariants),
    ("ViewBox parses and refuses", viewBoxParsesAndRefuses),
    ("SVGPath: absolute subpaths and implicit lineto", svgPathAbsoluteSubpaths),
    ("SVGPath: relative commands, H and V", svgPathRelativeCommands),
    ("SVGPath: number syntax and separators", svgPathNumberSyntax),
    ("SVGPath: short subpaths dropped, unreadable data stops", svgPathDropsShortSubpathsAndStopsOnTheUnreadable),
    ("Map fill follows luminance", mapFillFollowsLuminance),
    ("compose applies each rule on a hand-made map", composeAppliesEachRuleOnAHandMadeMap),
    ("compose holds a core shape tiered islamicate behind the switch", composeHoldsACoreShapeTheIndexTiersIslamicateBehindTheSwitch),
    ("Real core map composes, without the two doors", realRegionMapCoreOnly),
    ("Real map with the extensions composes, doors in place", realRegionMapWithExtensions),
    ("Real map with no regionFiles opens nothing", realMapWithoutRegionFilesOpensNothing),
    ("Real map shows the receiver's region names", realMapUsesReceiverNames),
    ("Pics/Vids: URLs match the site's KJMedia (differential)", pnvMediaMatchesTheSitesJS),
    ("Pics/Vids: the differential comparator can fail", pnvComparatorCanFail),
    ("Pics/Vids: Khajistan TV videos go through tv-play", pnvKtvVideosGoThroughTvPlay),
    ("Pics/Vids: rows decode, with and without a size", pnvRowsDecode),
    ("Pics/Vids: the page's requests", pnvRequests),
    ("Pics/Vids: Content-Range totals", pnvContentRange),
    ("Pics/Vids: account keys follow the roster and the fold", pnvAccountKeysFollowTheRosterAndTheFold),
    ("Pics/Vids: the Reel skips a broken video in the direction of the press", pnvReelSkipsInTheDirectionOfThePress),
    ("Pics/Vids: the summary line", pnvSummaryLine),
    ("Pics/Vids: captions", pnvCaptions),
    ("Pics/Vids: the viewer's meta line", pnvMetaLine),
    ("Pics/Vids: the shortest column takes the next tile", pnvLayoutPlacesEachRowInTheShortestColumn),
    ("Adult notice: the suppression rule", adultNoticeSuppressionRule),
    ("Adult notice: the profile request", adultNoticeProfileRequest),
    ("Adult notice: the wording is the site's own", adultNoticeWordingIsTheSitesOwn),
    ("Real mixtapes.json decodes and every mix plays", realMixesDecodeAndAllPlay),
    ("Mix presentation rules", mixPresentationRules),
    ("Mixes refuse what must not play", mixesRefuseWhatMustNotPlay),
    ("Mix clock format", mixClockFormat),
    ("Reverence follows the site's rule, both ways", reverenceFollowsTheSitesRule),
    ("Beat score separates a drum from a voice", beatScoreSeparatesADrumFromAVoice),
    ("Beat gate opens on a drum and not on a voice", beatGateOpensOnADrumAndNotOnAVoice),
    ("Beat gate hysteresis and reset", beatGateHysteresis),
    ("Dancer stage enters, dances and leaves", dancerStageEntersDancesAndLeaves),
    ("Dancer moves follow the site", dancerMovesFollowTheSite),
    ("Dancer video steps hold two runs", dancerVideoStepsHoldTwoRuns),
    ("Dancer moves match the site (fixture; kj-scope.js when present)", dancerMovesMatchKjScope),
    ("Dancer Hands on hips: elbow out, hand to the hip", dancerHandsOnHipsPose),
    ("Screening Room: vod.json fixture decodes", vodFixtureDecodes),
    ("Screening Room: languages take either shape", vodLanguagesTakeEitherShape),
    ("Screening Room: the offer line (marqueeOffer)", vodOfferLine),
    ("Screening Room: region filing (broadcastRegionFor)", vodRegionFiling),
    ("Screening Room: App Store catalogue hides Spasial tapes", vodStoreCatalogHidesSpasial),
    ("Screening Room: vod-token request and answer", vodTokenRequestAndAnswer),
    ("Screening Room: refusal wording (denyText)", vodDenyText),
    ("Screening Room: SKU table matches the site's VARIANTS", vodVariantsMatchTheSite),
    ("Screening Room: access line", vodAccessLine),
    ("Screening Room: paths stay on their host", vodPathsRefuseOtherHosts),
    ("Subtitles: WebVTT cues, timing, multi-line, BOM", vttParsesCues),
    ("Subtitles: WebVTT refuses what is not a file", vttRefusesWhatIsNotAFile),
    ("Subtitles: WebVTT skips malformed cues", vttSkipsMalformedCues),
    ("Subtitles: WebVTT text at a time", vttTextAtTime),
    ("Subtitles: the site's prepared files parse", vttRealFilesParse),
    ("Subtitles: a programme carries subtitle_url", programmeCarriesSubtitleURL),
    ("Subtitles: the plate matches kj-captions.css", captionPlateMatchesTheSite),
    ("Subtitles: right-to-left lines", captionDirection),
    ("Subtitles: a film's track choice", filmSubtitleChoice),
    ("Subtitles: a Transmission file's language from its name", transmissionSubtitleFileLanguage),
    ("Subtitles: vod.json subtitle_languages decode", filmSubtitleLanguagesDecode),
    ("Live captions: eligibility both ways", liveCaptionEligibility),
    ("Live captions: language order", liveCaptionLanguageOrder),
    ("Live captions: the server's answers in the site's words", liveCaptionServerAnswers),
    ("Live captions: request shapes", liveCaptionRequests),
    ("Live captions: the English gate", liveCaptionEnglishGate),
    ("Live captions: blocks of two 42-character lines", liveCaptionBlocks),
    ("Live captions: the clock and the hold", liveCaptionClock),
    ("Live captions: sustained speech stays aligned and readable", liveCaptionSustainedSpeech),
    ("Live captions: bounded timeline preserves readable source order", liveCaptionBoundedTimeline),
    ("Live captions: realtime messages", liveCaptionRealtime),
    ("Live captions: real channels and accuracy decode", liveCaptionRealChannelsDecode),
    ("Reading Room: rare, Khajistan, the rest, stamped", readingRoomRanksRareThenKhajistanThenRestThenStamped),
    ("Reading Room: covers past the budget are let go oldest first, never on screen", readingCoverBudget),
    ("Pics/Vids: a picture is kept by its address and its size", pnvImageKeyCarriesSize),
    ("Reading Room: direction set matches the site", readingDirectionMatchesTheSite),
    ("Bazaar: every shelf matches the site's own code (full catalogue)", bazaarShelvesMatchTheSite),
    ("Bazaar: shelves, retired lines, price gate, images, checkout", bazaarRules),
    ("Saves: films and Pics/Vids, as the table allows", savesFilmAndPnvRefs),
    ("Databases: every file decodes, every record kept", databasesDecodeTheRealFiles),
    ("Databases: search and facets", databaseQuery),
    ("Madrassa: entries, writings, dictionary from the real sources", madrassaReadsTheRealSources),
    ("Madrassa: article bodies to blocks", articleHTMLRules),
    ("Reading Room: direction by region and by issue", readingDirectionRules),
    ("Reading Room: titles group as the site groups them (sample, from the site's own code)", readingGroupingMatchesTheSite),
    ("Reading Room: titles group as the site groups them (full feed)", readingGroupingMatchesTheSiteOnTheFullFeed),
    ("Reading Room: title splitting and keys", readingTitleSplitting),
    ("Reading Room: grouping, by hand", readingGroupingByHand),
    ("Reading Room: a bad feed row is dropped, not the feed", readingFeedRowsDecodeLeniently),
    ("Reading Room: canonical aliases and mixed storage", readingCanonicalIssues),
    ("Reading Room: issue order follows the site", readingIssueOrder),
    ("Reading Room: names and issue labels follow the site", readingLabels),
    ("Reading Room: an issue number past Int's range is a label, not a crash", readingHugeIssueNumbers),
    ("Reading Room: an issue served from its own collection keeps its place", readingAbsorbedIssueOrder),
    ("Reading Room: a kept place follows its issue when the catalogue moves it", readingPlaceFollowsItsIssue),
    ("Reading Room: where a page lives", readingPaths),
    ("Reading Room: the page server's answers and the access line", readingPageAnswers),
    ("Reading Room: batch answers", readingBatchAnswers),
    ("Reading Room: requests are read-only and carry the public key", readingRequests),
    ("Reading Room: live page numbers", readingPageMap),
    ("Reading Room: content warnings", readingContentWarnings),
    ("Reading Room: shelves, tabs and figures", readingShelves),
    ("Reading Room: the site's words", readingWords),
    ("Saves: the refs the website writes", passportSaveRefs),
    ("Pigeon: the flight timed to the channel", flightChoiceByTuneTime),
    ("Reading Room: how long an answer is reused", readingAnswerReuse),
    ("Chat: rooms grouped as the site groups them", chatRoomsGrouped),
    ("Chat: requests, refusals, what is shown", chatRequestsAndRefusals),
    ("Chat: GIF and Pics/Vids lines, and what stays text", chatMediaLines),
    ("Chat: one failed restore does not keep other hidden lines up", chatModerationPlan),
    ("Chat: a restore on the way does not undo a report or a delete", aRestoreOnTheWayDoesNotUndoAReportOrADelete),
    ("Saves: requests, and refusals", passportSaveRequests),
    ("Saves: films in any script, and named collections", passportFilmRefsAndCollections),
    ("Database route: direct, or the site's /sb/ proxy", supabaseRouteRewrites),
    ("Transmission: a refusal is asked again only when the answer can change", refusalsAreAskedAgainOnlyWhenTheAnswerCanChange),
    ("TV sign-in from a phone: codes, requests, answers", tvSignInFromAPhone),
    ("Reading Room: provenance", readingProvenance),
    ("Surf: All, TV only, Radio only", surfMediumChoices),
    ("Surf: Any, Music, Film, Local", surfGenreChoices),
    ("Surf: one pool per atlas scope; cameras by region", shuffleScopesAndCameraRegions),
]

// MARK: - Database route

func supabaseRouteRewrites() throws {
    let signed = URL(string: "https://qojysegeddztsxdmhjfb.supabase.co/storage/v1/object/sign/rr/a%20b.jpg?token=t.k")!
    // Direct: every address as it is.
    try expectEqual(SupabaseRoute.routed(signed, via: .direct), signed)
    try expectEqual(SupabaseRoute.base(for: .direct).absoluteString, "https://qojysegeddztsxdmhjfb.supabase.co")
    // Proxy: the project's addresses move under the site's /sb/, path and query kept byte for byte.
    try expectEqual(SupabaseRoute.routed(signed, via: .proxy).absoluteString,
                    "https://khajistan-archive.pages.dev/sb/storage/v1/object/sign/rr/a%20b.jpg?token=t.k")
    try expectEqual(SupabaseRoute.base(for: .proxy).appendingPathComponent("rest/v1/rpc/x").absoluteString,
                    "https://khajistan-archive.pages.dev/sb/rest/v1/rpc/x")
    // A path and query joined onto the route keep the proxy's "/sb" (resolving "/rest/…" against it
    // would start from the site's root), and the query as written.
    try expectEqual(SupabaseRoute.url("/rest/v1/rpc/reading_room_catalogue?order=collection_slug.asc&limit=1000", via: .proxy)?.absoluteString,
                    "https://khajistan-archive.pages.dev/sb/rest/v1/rpc/reading_room_catalogue?order=collection_slug.asc&limit=1000")
    try expectEqual(SupabaseRoute.url("/rest/v1/x?a=eq.1", via: .direct)?.absoluteString, "https://qojysegeddztsxdmhjfb.supabase.co/rest/v1/x?a=eq.1")
    // A proxy address goes back to the project's own when the route turns direct, and a play_url built
    // on the proxy is still the project's tv-play, so its token is asked for.
    let onProxy = URL(string: "https://khajistan-archive.pages.dev/sb/functions/v1/tv-play?id=abc")!
    try expectEqual(SupabaseRoute.routed(onProxy, via: .direct).absoluteString,
                    "https://qojysegeddztsxdmhjfb.supabase.co/functions/v1/tv-play?id=abc")
    try expectEqual(SupabaseRoute.routed(onProxy, via: .proxy), onProxy)
    try expectEqual(SupabaseRoute.unrouted(URL(string: "https://khajistan-archive.pages.dev/reading-room.html")!).absoluteString,
                    "https://khajistan-archive.pages.dev/reading-room.html", "the site's own pages are not the project")
    if case .tvPlay = Transmission.route(for: onProxy.absoluteString) {} else { throw Failure(description: "a proxied tv-play is still tv-play") }
    if case .tvPlay = Transmission.route(for: "https://qojysegeddztsxdmhjfb.supabase.co/functions/v1/tv-play?id=abc") {} else {
        throw Failure(description: "a direct tv-play is tv-play")
    }
    // Anything not on the project's host is left alone, whatever the route.
    let elsewhere = URL(string: "https://customer-0svgnorro16tedsf.cloudflarestream.com/x/manifest/video.m3u8")!
    try expectEqual(SupabaseRoute.routed(elsewhere, via: .proxy), elsewhere)
    // The probe's verdicts: any answer from the project is the project; the proxy counts only when
    // it is the proxy answering (before the site is deployed, /sb/ is the site's own 404).
    try expect(SupabaseRoute.answers(status: 401, routeHeader: nil, viaProxy: false))
    try expect(!SupabaseRoute.answers(status: 404, routeHeader: nil, viaProxy: true), "the site's 404 is not the proxy")
    try expect(SupabaseRoute.answers(status: 401, routeHeader: "sb-proxy", viaProxy: true))
    try expect(!SupabaseRoute.answers(status: 502, routeHeader: "sb-proxy", viaProxy: true), "the proxy could not reach the project either")
    // Errors that mean "this address cannot be reached", as against an answer that came back.
    try expect(SupabaseRoute.isUnreachable(URLError(.cannotConnectToHost)))
    try expect(SupabaseRoute.isUnreachable(URLError(.timedOut)))
    try expect(!SupabaseRoute.isUnreachable(URLError(.cancelled)))
}

// MARK: - Saves: films in any script, collections

func passportFilmRefsAndCollections() throws {
    // A Latin handle keeps its ref as written; a Persian one is carried as hex the check allows.
    try expectEqual(PassportSaves.filmRef("showgirls-of-pakistan-2021-khajistan"), "tv:showgirls-of-pakistan-2021-khajistan")
    for handle in ["nirt-خسرو-میرزای-دوم", "nirt-جنگ-نوروزی-1357", "nirt-دنیای-خوب-ما", "nirt-شبکه-صفر"] {
        let ref = try expectNotNil(PassportSaves.filmRef(handle), handle)
        try expect(ref.hasPrefix("tv:u."), ref)
        try expect(PassportSaves.isRefSafe(String(ref.dropFirst(3))), "the table's check takes \(ref)")
        try expectEqual(PassportSaves.filmHandle(ref: ref), handle)
    }
    // Hex is only read back where it names a handle that needed it: a Latin handle that looks like
    // hex stays as written, and so does hex that is not UTF-8.
    try expectEqual(PassportSaves.filmHandle(ref: "tv:u.6162"), "u.6162")
    try expectEqual(PassportSaves.filmHandle(ref: "tv:u.ff"), "u.ff")
    try expectEqual(PassportSaves.filmHandle(ref: "tv:u.6"), "u.6")
    try expectEqual(PassportSaves.filmHandle(ref: "pnv:x"), nil)
    try expectEqual(PassportSaves.filmRef(String(repeating: "ک", count: 60)), nil, "over the table's 200")
    let user = "8f14e45f-ceea-467a-9575-5d1f5b2d0a11"
    let ref = PassportSaves.filmRef("nirt-شبکه-صفر")!
    try expectNotNil(PassportSaves.deleteRequest(userId: user, refs: [ref], accessToken: "t"), "a hex ref can be unsaved")

    // Collections: the columns the account is granted, as the website's saveCollection sends them.
    let made = try expectNotNil(PassportSaves.collectionInsertRequest(userId: user, name: "  Lollywood  ", keys: ["a", "b"], accessToken: "t"))
    try expectEqual(made.httpMethod, "POST")
    try expect(made.url!.absoluteString.hasSuffix("/rest/v1/phone_media_collections?select=id,name,media_keys"), made.url!.absoluteString)
    try expectEqual(made.value(forHTTPHeaderField: "Prefer"), "return=representation")
    let body = try JSONSerialization.jsonObject(with: made.httpBody!) as! [String: Any]
    try expectEqual(Set(body.keys), ["user_id", "name", "media_keys"])
    try expectEqual(body["name"] as? String, "Lollywood")
    try expectEqual(body["media_keys"] as? [String], ["a", "b"])
    try expectEqual(PassportSaves.collectionInsertRequest(userId: user, name: "   ", keys: [], accessToken: "t"), nil, "a name is needed")
    try expectEqual(PassportSaves.collectionInsertRequest(userId: user, name: String(repeating: "n", count: 121), keys: [], accessToken: "t"), nil)
    try expectEqual(PassportSaves.collectionInsertRequest(userId: user, name: "x", keys: Array(repeating: "k", count: 501), accessToken: "t"), nil)
    try expectEqual(PassportSaves.collectionInsertRequest(userId: user, name: "x", keys: ["bad\nkey"], accessToken: "t"), nil)
    let id = "0b7c0c8e-2d3a-4f61-9a43-0a5d2f1c9e77"
    let moved = try expectNotNil(PassportSaves.collectionUpdateRequest(userId: user, id: id, keys: ["a"], accessToken: "t"))
    try expectEqual(moved.httpMethod, "PATCH")
    try expect(moved.url!.absoluteString.hasSuffix("phone_media_collections?id=eq.\(id)&user_id=eq.\(user)&select=id,name,media_keys"), moved.url!.absoluteString)
    try expectEqual(moved.value(forHTTPHeaderField: "Prefer"), "return=representation", "a row back, or no change")
    let patch = try JSONSerialization.jsonObject(with: moved.httpBody!) as! [String: Any]
    try expectEqual(Set(patch.keys), ["media_keys"], "only a granted column")
    try expectEqual(PassportSaves.collectionUpdateRequest(userId: user, id: "1 or 1=1", keys: [], accessToken: "t"), nil)
}

// MARK: - TV sign-in from a phone

func tvSignInFromAPhone() throws {
    // Codes as typed, read and shown.
    try expectEqual(TVSignIn.normalise("qrt4-mxz7"), "QRT4MXZ7")
    try expectEqual(TVSignIn.normalise(" QRT4 MXZ7 "), "QRT4MXZ7")
    try expectEqual(TVSignIn.normalise("QRT4-MXZ0"), nil, "zero is not in the alphabet")
    try expectEqual(TVSignIn.normalise("QRT4-MXZA"), nil, "no vowels")
    try expectEqual(TVSignIn.normalise("QRT4-MX"), nil)
    try expectEqual(TVSignIn.display("qrt4mxz7"), "QRT4-MXZ7")
    // A camera's read: the TV's own QR address on the archive host, or a bare code; any other host is refused.
    try expectEqual(TVSignIn.code(fromScanned: "https://khajistan-archive.pages.dev/activate?code=QRT4-MXZ7"), "QRT4MXZ7")
    try expectEqual(TVSignIn.code(fromScanned: "QRT4-MXZ7"), "QRT4MXZ7")
    try expectEqual(TVSignIn.code(fromScanned: "https://evil.example/activate?code=QRT4-MXZ7"), nil)
    try expectEqual(TVSignIn.code(fromScanned: "http://khajistan-archive.pages.dev/activate?code=QRT4-MXZ7"), nil)
    try expectEqual(TVSignIn.code(fromScanned: "https://khajistan-archive.pages.dev/tv?code=QRT4-MXZ7"), nil)

    // Requests: the TV speaks with the public key; a phone with its own session.
    func body(_ request: URLRequest) throws -> [String: String] {
        try expectNotNil(try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: String])
    }
    let start = TVSignIn.startRequest()
    try expectEqual(start.httpMethod, "POST")
    try expect(start.url!.absoluteString.hasSuffix("/functions/v1/tv-sign-in"))
    try expectEqual(try body(start), ["action": "start"], "the TV sends no label of its own")
    try expectEqual(start.value(forHTTPHeaderField: "Authorization"), "Bearer \(KJConfig.anonKey)")
    try expectEqual(try body(TVSignIn.pollRequest(deviceCode: "d")), ["action": "poll", "device_code": "d"])
    let approve = try expectNotNil(TVSignIn.approveRequest(code: "qrt4-mxz7", accessToken: "USER"))
    try expectEqual(try body(approve), ["action": "approve", "user_code": "QRT4MXZ7"])
    try expectEqual(approve.value(forHTTPHeaderField: "Authorization"), "Bearer USER")
    try expectEqual(TVSignIn.peekRequest(code: "nope", accessToken: "USER"), nil)
    let verify = TVSignIn.verifyRequest(tokenHash: "abc")
    try expect(verify.url!.absoluteString.hasSuffix("/auth/v1/verify"))
    try expectEqual(try body(verify), ["type": "email", "token_hash": "abc"])

    // Answers.
    let started = #"{"device_code":"\#(String(repeating: "x", count: 43))","user_code":"QRT4-MXZ7","verification_uri":"https://khajistan-archive.pages.dev/activate","verification_uri_complete":"https://khajistan-archive.pages.dev/activate?code=QRT4-MXZ7","interval":5,"expires_in":600}"#
    try expectEqual(TVSignIn.start(from: Data(started.utf8))?.interval, 5)
    try expectEqual(TVSignIn.start(from: Data(#"{"device_code":"short","user_code":"QRT4-MXZ7","verification_uri":"https://a","verification_uri_complete":"https://a","interval":5,"expires_in":600}"#.utf8)), nil)
    try expectEqual(TVSignIn.poll(from: Data(#"{"status":"pending"}"#.utf8)), .pending)
    try expectEqual(TVSignIn.poll(from: Data(#"{"status":"slow_down"}"#.utf8)), .slowDown)
    try expectEqual(TVSignIn.poll(from: Data(#"{"status":"expired"}"#.utf8)), .expired)
    try expectEqual(TVSignIn.poll(from: Data(#"{"status":"approved","token_hash":"h","type":"email"}"#.utf8)), .approved(tokenHash: "h"))
    try expectEqual(TVSignIn.poll(from: Data(#"{"status":"approved"}"#.utf8)), nil, "approved with no hash is no answer")
    try expectEqual(TVSignIn.poll(from: Data(#"{"error":"server_error"}"#.utf8)), nil)
}

// MARK: - Shuffle

func surfChannel(_ id: String, _ medium: String, _ regions: [String]) throws -> Channel {
    let object: [String: Any] = ["id": id, "name": id, "mediaType": medium, "regionIds": regions,
                                 "streams": [["id": "s1", "format": "hls"]], "activeStreamId": "s1"]
    return try JSONDecoder().decode(Channel.self, from: try JSONSerialization.data(withJSONObject: object))
}

func surfMediumChoices() throws {
    try expect(ShuffleMedium.all.includes("tv") && ShuffleMedium.all.includes("radio"), "All takes TV and radio")
    try expect(!ShuffleMedium.all.includes("camera"), "All is not cameras")
    try expect(ShuffleMedium.tv.includes("tv") && !ShuffleMedium.tv.includes("radio"), "TV only")
    try expect(ShuffleMedium.radio.includes("radio") && !ShuffleMedium.radio.includes("tv"), "Radio only")
    try expectEqual(ShuffleMedium.stored(nil), .all, "a new device surfs everything")
    try expectEqual(ShuffleMedium.stored("tv"), .tv, "a kept choice stays")
    try expectEqual(ShuffleScope.stored("nonsense"), .main)
}

func surfGenreChoices() throws {
    func tagged(_ id: String, _ medium: String, _ genres: [String]?) throws -> Channel {
        var object: [String: Any] = ["id": id, "name": id, "mediaType": medium, "regionIds": ["indus"],
                                     "streams": [["id": "s1", "format": "hls"]], "activeStreamId": "s1"]
        if let genres { object["genres"] = genres }
        return try JSONDecoder().decode(Channel.self, from: try JSONSerialization.data(withJSONObject: object))
    }
    let index = try JSONDecoder().decode(ReceiverIndex.self, from: Data("""
    {"regions":[{"id":"indus","label":"Indus","kind":"state","tier":"heartbeat"}],
     "regionFiles":{"indus":"/data/i.json"},"regionCounts":{},"totals":{"channels":0,"live":0,"byMedium":{}}}
    """.utf8))
    let list = [try tagged("songs-tv", "tv", ["music"]), try tagged("songs-radio", "radio", ["music", "local"]),
                try tagged("film", "tv", ["film"]), try tagged("drama", "tv", ["drama"]),
                try tagged("news", "tv", ["news"]), try tagged("untagged", "radio", nil),
                try tagged("general", "tv", ["general"])]
    func pool(_ medium: ShuffleMedium, _ genre: SurfGenre) -> [String] {
        ShufflePick.pool([(region: "indus", channels: list)], index: index, medium: medium, scope: .main, genre: genre).map(\.id)
    }
    try expectEqual(pool(.all, .any).count, list.count, "Any keeps every channel, tagged or not")
    try expectEqual(pool(.all, .songs), ["songs-tv", "songs-radio"])
    try expectEqual(pool(.tv, .songs), ["songs-tv"], "genre and medium narrow together")
    try expectEqual(pool(.all, .film), ["film", "drama"], "Film takes drama too")
    try expectEqual(pool(.all, .local), ["songs-radio"])
    try expect(!pool(.all, .songs).contains("untagged") && !pool(.all, .songs).contains("general"),
               "an untagged or general channel is not a song channel")
    try expectEqual(SurfGenre.stored(nil), .any, "a new device surfs every genre")
    try expectEqual(SurfGenre.stored("songs"), .songs)
    try expectEqual(SurfGenre.allCases.map(\.label), ["Any", "Music", "Film", "Local"],
                    "the music filter reads Music (owner, 2026-11-04); its stored value stays songs")
    try expect(SurfChoice(medium: .all, scope: .main) != SurfChoice(medium: .all, scope: .main, genre: .songs),
               "each genre keeps its own surf history")
}

func shuffleScopesAndCameraRegions() throws {
    let json = """
    {"regions":[{"id":"indus","label":"Indus","kind":"state","tier":"heartbeat"},
                {"id":"anatolia","label":"Anatolia","kind":"state","tier":"core"},
                {"id":"nusantara","label":"Nusantara","kind":"state","tier":"islamicate"},
                {"id":"kashmir","label":"Kashmir","kind":"people","tier":"core"}],
     "regionFiles":{"indus":"/data/i.json","anatolia":"/data/a.json","nusantara":"/data/n.json"},
     "cameraFiles":{"nusantara":"/data/n-cam.json","anatolia":"/data/a-cam.json"},
     "regionCounts":{"indus":{"channels":78,"live":78,"byMedium":{"tv":38,"radio":40}},
                     "anatolia":{"channels":60,"live":60,"byMedium":{"tv":20,"radio":16,"camera":24}},
                     "nusantara":{"channels":400,"live":400,"byMedium":{"tv":4,"radio":20,"camera":376}}},
     "totals":{"channels":538,"live":538,"byMedium":{"tv":62,"radio":76,"camera":400}}}
    """
    let index = try JSONDecoder().decode(ReceiverIndex.self, from: Data(json.utf8))
    // The lists read for each scope. Kashmir has no list of its own (a people's region).
    try expectEqual(ShufflePick.regions(index, scope: .main), ["indus", "anatolia"])
    try expectEqual(ShufflePick.regions(index, scope: .extended), ["nusantara"])
    try expectEqual(ShufflePick.regions(index, scope: .everywhere), ["indus", "anatolia", "nusantara"])

    let indusTV = try surfChannel("indus-tv", "tv", ["indus"])
    let indusRadio = try surfChannel("indus-radio", "radio", ["indus"])
    let bothTV = try surfChannel("both-tv", "tv", ["anatolia", "nusantara"])  // filed in both atlases
    let nusRadio = try surfChannel("nus-radio", "radio", ["nusantara"])
    let camera = try surfChannel("cam", "camera", ["indus"])
    let lists: [String: [Channel]] = [
        "indus": [indusTV, indusRadio, camera],
        "anatolia": [bothTV, indusTV],  // indus-tv listed twice: surfed once
        "nusantara": [bothTV, nusRadio],
    ]
    func pool(_ medium: ShuffleMedium, _ scope: ShuffleScope) -> [String] {
        let read = ShufflePick.regions(index, scope: scope).map { (region: $0, channels: lists[$0] ?? []) }
        return ShufflePick.pool(read, index: index, medium: medium, scope: scope).map(\.id)
    }
    try expectEqual(pool(.all, .main), ["indus-tv", "indus-radio", "both-tv"], "main: every channel of the main atlas, once")
    try expectEqual(pool(.tv, .main), ["indus-tv", "both-tv"])
    try expectEqual(pool(.radio, .main), ["indus-radio"])
    try expectEqual(pool(.all, .extended), ["nus-radio"], "extended: a channel also filed in the main atlas is not surfed")
    try expectEqual(pool(.tv, .extended), [], "extended TV here is all main-atlas")
    try expectEqual(pool(.all, .everywhere), ["indus-tv", "indus-radio", "both-tv", "nus-radio"])
    try expect(!pool(.all, .everywhere).contains("cam"), "cameras are never surfed")
    // A channel that names no region is filed where its list came from.
    let unfiled = try JSONDecoder().decode(Channel.self, from: try JSONSerialization.data(withJSONObject: [
        "id": "unfiled", "name": "unfiled", "mediaType": "tv",
        "streams": [["id": "s1", "format": "hls"]], "activeStreamId": "s1"] as [String: Any]))
    let read = [(region: "nusantara", channels: [unfiled])]
    try expectEqual(ShufflePick.pool(read, index: index, medium: .all, scope: .extended).map(\.id), ["unfiled"])
    try expectEqual(ShufflePick.pool(read, index: index, medium: .all, scope: .main).map(\.id), [])
    // Cameras: the main atlas first, then the extensions; the total is the index's own count.
    try expectEqual(CameraRegions.ordered(index).map(\.id), ["anatolia", "nusantara"])
    try expectEqual(CameraRegions.total(index), 400)
}

// MARK: - Reading Room order

func readingRoomRanksRareThenKhajistanThenRestThenStamped() throws {
    func title(_ slug: String) -> RRTitle { RRTitle(slug: slug, name: slug, native: "", region: "", memberSlugs: [slug], issues: []) }
    let prov: [String: RRProvenanceRow] = [
        "kj-a": RRProvenanceRow(collection_slug: "kj-a", provenance_source: "Khajistan scan", source_upstream: nil),
        "kj-received": RRProvenanceRow(collection_slug: "kj-received", provenance_source: "Khajistan scan", source_upstream: "archive.org/x"),
        "rare-a": RRProvenanceRow(collection_slug: "rare-a", provenance_source: nil, source_upstream: nil, collection_tags: ["Rare"]),
        "kandahar-majalla": RRProvenanceRow(collection_slug: "kandahar-majalla", provenance_source: "Khajistan scan", source_upstream: nil),
    ]
    let order = ["rest-1", "kj-a", "kandahar-majalla", "rest-2", "rare-a", "kj-received"].map(title)
    let ranked = RRRank.ranked(order, provenance: prov).map(\.slug)
    // Rare, then Khajistan's own scans, then the rest in the order they had (a received copy is
    // not Khajistan's), and a stamped cover last even when Khajistan scanned it.
    try expectEqual(ranked, ["rare-a", "kj-a", "rest-1", "rest-2", "kj-received", "kandahar-majalla"])
}

// MARK: - Reading Room cover memory

func readingCoverBudget() throws {
    let mb = 1024 * 1024
    // Under the budget nothing goes.
    try expectEqual(RRCoverBudget.letGo([(10 * mb, false), (10 * mb, false)], budget: 60 * mb), [])
    // Over it, the oldest off screen go first, and only until the rest fit.
    let held = (0..<8).map { (bytes: 10 * mb, onScreen: $0 == 0 || $0 == 7) }
    try expectEqual(RRCoverBudget.letGo(held, budget: 60 * mb), [1, 2])
    // Covers on screen are kept even when they alone are over the budget.
    try expectEqual(RRCoverBudget.letGo([(40 * mb, true), (40 * mb, true)], budget: 60 * mb), [])
}

func pnvImageKeyCarriesSize() throws {
    let url = URL(string: "https://example.org/a.jpg")!
    // A 400 px tile and the 2,400 px viewer must not share a cache entry.
    try expect(PnvMedia.imageKey(url, maxPixel: 400) != PnvMedia.imageKey(url, maxPixel: 2400))
    try expectEqual(PnvMedia.imageKey(url, maxPixel: 400), PnvMedia.imageKey(URL(string: "https://example.org/a.jpg")!, maxPixel: 400))
    try expect(PnvMedia.imageKey(url, maxPixel: 400) != PnvMedia.imageKey(URL(string: "https://example.org/b.jpg")!, maxPixel: 400))
}

func pnvNextLapNeverRepeatsAtTheSeam() throws {
    func row(_ k: String) -> PnvRow {
        PnvRow(media_key: k, account: nil, account_key: nil, shortcode: nil, kind: "image", resource_type: nil, media_host: nil,
               resource_endpoint: nil, width: nil, height: nil, taken_at: nil, corpus: nil, da_id: nil)
    }
    let rows = ["a", "b", "c"].map(row)
    for _ in 0..<500 {
        let lap = PnvReel.nextLap(rows, after: "a")
        try expect(lap.first?.id != "a", "a lap never opens on the object just shown")
        try expectEqual(Set(lap.map(\.id)), ["a", "b", "c"], "a lap holds every object once")
        try expectEqual(lap.count, rows.count, "a lap holds no object twice")
    }
    // One object: nothing else to show, so it repeats (negative case of the swap).
    try expectEqual(PnvReel.nextLap([row("a")], after: "a").map(\.id), ["a"])
}

func liveChannelsShowTheirLocalTime() throws {
    func channel(_ country: String?, territory: String? = nil, name: String = "X") throws -> Channel {
        var object: [String: Any] = ["id": "c", "name": name, "mediaType": "tv", "streams": []]
        if let country { object["country"] = country }
        if let territory { object["territory"] = territory }
        return try JSONDecoder().decode(Channel.self, from: try JSONSerialization.data(withJSONObject: object))
    }
    // 2026-11-19 12:00 UTC.
    let noon = try require(ISO8601DateFormatter().date(from: "2026-11-19T12:00:00Z"))
    try expectEqual(LocalTime.label(for: try channel("Iran"), at: noon), "15:30 local time")
    try expectEqual(LocalTime.label(for: try channel("Pakistan"), at: noon), "17:00 local time")
    try expectEqual(LocalTime.label(for: try channel("Indonesia", territory: "Yogyakarta"), at: noon), "19:00 local time")
    try expectEqual(LocalTime.label(for: try channel("Indonesia", territory: "Denpasar"), at: noon), "20:00 local time")
    // Most Indonesian rows name their city only in the station's name (Fable, 2026-11-19).
    try expectEqual(LocalTime.label(for: try channel("Indonesia", territory: "Indonesia", name: "RRI Pro 1 Ambon FM 105.1"), at: noon), "21:00 local time")
    try expectEqual(LocalTime.label(for: try channel("Indonesia", territory: "Indonesia", name: "GS Radio Bali"), at: noon), "20:00 local time")
    try expectEqual(LocalTime.label(for: try channel("Indonesia", territory: "Indonesia", name: "Elshinta Surabaya FM 97.6"), at: noon), "19:00 local time")
    // No city, no time: three clocks and nothing to choose between them.
    try expect(LocalTime.label(for: try channel("Indonesia", territory: "Indonesia", name: "Bass FM 96.6"), at: noon) == nil)
    // A city word inside another word does not count.
    try expect(LocalTime.label(for: try channel("Indonesia", territory: "Indonesia", name: "Soloist FM"), at: noon) == nil)
    try expect(LocalTime.label(for: try channel("DR Congo"), at: noon) == nil)
    try expectEqual(LocalTime.label(for: try channel("Russia", name: "Bashkortostan 24"), at: noon), "17:00 local time")
    try expectEqual(LocalTime.label(for: try channel("Russia", territory: "Chechnya"), at: noon), "15:00 local time")
    // A clock nobody can tell is left out, never guessed.
    try expect(LocalTime.label(for: try channel("Borderland / diaspora"), at: noon) == nil)
    try expect(LocalTime.label(for: try channel(nil), at: noon) == nil)
    try expectEqual(try channel("Iran").placeAndTime(at: noon), "Iran \u{00B7} 15:30 local time")
    // Every zone named in the table is one the system knows.
    for (country, id) in LocalTime.zones { try expect(TimeZone(identifier: id) != nil, "\(country): \(id)") }
    // One kept formatter per zone (the guide reads a time per row per press), and kept per zone:
    // Tehran read after Karachi still reads Tehran's time.
    let tehran = try require(TimeZone(identifier: "Asia/Tehran"))
    try expect(LocalTime.formatter(tehran) === LocalTime.formatter(tehran), "the formatter is kept")
    try expect(LocalTime.formatter(tehran) !== LocalTime.formatter(try require(TimeZone(identifier: "Asia/Karachi"))))
    try expectEqual(LocalTime.label(for: try channel("Pakistan"), at: noon), "17:00 local time")
    try expectEqual(LocalTime.label(for: try channel("Iran"), at: noon), "15:30 local time")
}

func pnvShuffleWalkWrapsOnce() throws {
    let full = PnvAPI.shufflePageSize
    // A full page reads on from its last key.
    var s = PnvAPI.nextShuffleStep(start: 500, after: 499, end: nil, wrapped: false, lastKey: 900, rowCount: full)
    try expect(s.after == 900 && !s.wrapped && !s.done && s.end == nil)
    // The top reached: come round from 1, stopping where the walk began.
    s = PnvAPI.nextShuffleStep(start: 500, after: 900, end: nil, wrapped: false, lastKey: 950, rowCount: 3)
    try expect(s.after == 0 && s.end == 500 && s.wrapped && !s.done)
    // Back where it began: every row has been reached once.
    s = PnvAPI.nextShuffleStep(start: 500, after: 300, end: 500, wrapped: true, lastKey: 499, rowCount: 7)
    try expect(s.done)
    // A walk that started at 1 never wraps (negative case).
    s = PnvAPI.nextShuffleStep(start: 1, after: 0, end: nil, wrapped: false, lastKey: 40, rowCount: 10)
    try expect(s.done && !s.wrapped)
    try expectEqual(PnvRegions.label("horn"), "Horn of Africa")
    try expectEqual(PnvRegions.label("caucasus"), "Caucasus")
    // The request walks the key, never widens the account filter.
    let url = PnvAPI.shufflePageRequest(keys: ["a"], kind: .video, after: 10, end: 99).url!.absoluteString
    try expect(url.contains("shuffle_key=gt.10") && url.contains("shuffle_key=lt.99") && url.contains("account_key=in.(a)")
                && url.contains("kind=eq.video") && url.contains("order=shuffle_key.asc"))
}

var passed = 0, failed = 0, skipped = 0
for (name, body) in tests {
    do {
        try body()
        passed += 1
        print("PASS \(name)")
    } catch let skip as Skip {
        skipped += 1
        print("SKIP \(name): \(skip.reason)")
    } catch {
        failed += 1
        print("FAIL \(name): \(error)")
    }
}
print("\(tests.count) tests: \(passed) passed, \(failed) failed, \(skipped) skipped")
exit(failed == 0 ? 0 : 1)

/// GuideTurn: what a region's read does to the rows a guide turn showed (Fable, round 2).
func aGuideTurnSettlesItsRowsByTheRead() throws {
    let held = ["a", "b", "c"]
    // The same list: nothing on screen moves.
    try expectEqual(GuideTurn.outcome(held: held, read: .channels(held)), .leave)
    // A channel withdrawn while the controls were stale: the read replaces the rows.
    try expectEqual(GuideTurn.outcome(held: held, read: .channels(["a", "c"])), .show(["a", "c"]))
    // No list held (Loading on screen): the read is shown, even when it equals nothing held.
    try expectEqual(GuideTurn.outcome(held: nil, read: .channels(held)), .show(held))
    // A failed read never blanks a list on screen; with none, the region reads empty.
    try expectEqual(GuideTurn.outcome(held: held, read: .failed), .leave)
    try expectEqual(GuideTurn.outcome(held: nil, read: .failed), .show([]))
    // A read refused because the dial changed: the old dial's rows go, the region is read again,
    // and only once.
    try expectEqual(GuideTurn.outcome(held: held, read: .refused), .readAgain)
    try expectEqual(GuideTurn.outcome(held: nil, read: .refused, retried: true), .show([]))
    // The light stays on the channel it was on, by id, when rows above it go.
    try expectEqual(GuideTurn.litIndex(in: ["a", "c"], lit: "c", playing: "a"), 1)
    // A lit channel withdrawn: the light goes to the channel playing, else the first row.
    try expectEqual(GuideTurn.litIndex(in: ["a", "c"], lit: "b", playing: "c"), 1)
    try expectEqual(GuideTurn.litIndex(in: ["a", "c"], lit: nil, playing: "z"), 0)
    try expectEqual(GuideTurn.litIndex(in: [], lit: "a", playing: "a"), 0)
    // Picked from the rows while the read was out: the stepping list takes the read at any
    // length, so channels the controls withdrew are not stepped to (PR 163, Bugbot).
    try expectEqual(GuideTurn.steppingList(held, held: held, read: .channels(["b"])), ["b"])
    try expectEqual(GuideTurn.steppingList(held, held: held, read: .channels([])), [])
    try expectEqual(GuideTurn.steppingList(held, held: held, read: .channels(["a", "c"])), ["a", "c"])
    // A list the viewer already stepped into, a failed or a refused read: the list stands.
    try expectEqual(GuideTurn.steppingList(["x", "y"], held: held, read: .channels(["a"])), nil)
    try expectEqual(GuideTurn.steppingList(held, held: held, read: .failed), nil)
    try expectEqual(GuideTurn.steppingList(held, held: held, read: .refused), nil)
    // Left and Right from a listed channel wrap around.
    try expectEqual(GuideTurn.stepIndex(in: held, from: "c", delta: 1), 0)
    try expectEqual(GuideTurn.stepIndex(in: held, from: "a", delta: -1), 2)
    try expectEqual(GuideTurn.stepIndex(in: ["a"], from: "a", delta: 1), nil)
    // The read dropped the channel playing: Right goes to the first, Left to the last, and the
    // remote does not go dead (PR 163, CodeRabbit).
    try expectEqual(GuideTurn.stepIndex(in: ["a", "c", "d"], from: "b", delta: 1), 0)
    try expectEqual(GuideTurn.stepIndex(in: ["a", "c", "d"], from: "b", delta: -1), 2)
    try expectEqual(GuideTurn.stepIndex(in: ["c"], from: "b", delta: 1), 0)
    try expectEqual(GuideTurn.stepIndex(in: [], from: "b", delta: 1), nil)
}
