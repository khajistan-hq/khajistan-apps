import Foundation

// The Reading Room, as the website's reading-room.html and scripts/reading-room-app.js read it.
// Everything here is pure: rows in, titles out, answers in, decisions out. The network lives in
// Services/ReadingStore.swift. Line numbers below are reading-room-app.js as of 2026-10-06.
//
// What the app takes from the site and what it asks the server:
//   - WHICH titles exist: the reading_room_catalogue() RPC (the shelf is rr_catalogue_mv behind
//     it), grouped into titles as boot() groups it (:2017-2113). Nothing is read from
//     digital_archive_collections or digital_archive that the site's anonymous visitor cannot
//     read, and a row hidden from the catalogue is never asked for.
//   - WHO may read a page: the reading-room-page edge function, which is the gate. The app never
//     keeps its own list of free, account-open or members' titles (the site keeps three, in
//     lockstep with the function, :1400-1520); it asks the function and shows its answer. A
//     title's access line is the answer the function gives an anonymous visitor for a page past
//     the free preview, so it cannot disagree with what a page request then does.

// MARK: - Catalogue rows

/// One issue of a collection, as the RPC lists it. `childSlug` is set by the absorb pass when a
/// per-issue collection holds the better copy of this issue (:2037).
struct RRIssueRow: Decodable, Equatable, Sendable {
    var id: String?
    var label: String?
    var pages: Int
    var childSlug: String?

    init(id: String?, label: String?, pages: Int, childSlug: String? = nil) {
        self.id = id
        self.label = label
        self.pages = pages
        self.childSlug = childSlug
    }

    private enum CodingKeys: String, CodingKey { case id, label, pages }

    /// `Number(i.pages) || 0`: a count may arrive as a number or as text, and anything else is 0.
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        id = try? box.decode(String.self, forKey: .id)
        label = try? box.decode(String.self, forKey: .label)
        if let whole = try? box.decode(Int.self, forKey: .pages) {
            pages = whole
        } else if let fraction = try? box.decode(Double.self, forKey: .pages), fraction.isFinite {
            pages = Int(min(max(fraction, 0), Double(Self.maxPages)))
        } else if let text = try? box.decode(String.self, forKey: .pages), let whole = Int(text) {
            pages = whole
        } else {
            pages = 0
        }
        // A count out of range would trap in Int(_:) or in the page totals; no issue has a million pages.
        pages = min(max(pages, 0), Self.maxPages)
    }
    static let maxPages = 1_000_000
}

/// One row of reading_room_catalogue(): a collection and the issues it serves.
struct RRCollection: Decodable, Equatable, Sendable {
    let collection_slug: String
    let collection_title: String?
    let collection_region: String?
    var issues: [RRIssueRow]?

    init(slug: String, title: String?, region: String?, issues: [RRIssueRow]?) {
        collection_slug = slug
        collection_title = title
        collection_region = region
        self.issues = issues
    }
}

/// A feed row that does not decode is dropped, never the whole feed: one bad row must not empty the shelf.
struct RRLossy<T: Decodable>: Decodable {
    let value: T?

    init(from decoder: Decoder) throws {
        value = try? T(from: decoder)
    }
}

// MARK: - Titles

/// One issue of a title, addressed by the storage folder it lives in.
struct RRIssue: Equatable, Identifiable, Sendable {
    /// Where the pages are: the collection's slug, or the child collection's that holds a better copy.
    let slug: String
    /// The issue id as stored; empty for a collection ingested as one issue.
    let id: String
    let label: String
    let pages: Int
    /// Position in its title, which is what tells two issues with one id apart.
    let index: Int

    var key: String { "\(slug)|\(id)|\(index)" }
}

/// One title on the shelf: a publication, which may be several collections (:2079-2113).
struct RRTitle: Equatable, Identifiable, Sendable {
    let slug: String
    let name: String
    let native: String
    let region: String
    let memberSlugs: [String]
    let issues: [RRIssue]

    var id: String { slug }

    var pageTotal: Int { issues.reduce(0) { $0 + $1.pages } }

    /// Era where a title has one (none comes from the feed), else the region's name, else nothing (:2389).
    var byline: String { RRRegions.label(region) }

    /// The page the card shows: the declared cover page, else the first page (rrCoverPage, :1499).
    var coverPage: Int { RRPath.coverPages[slug] ?? 1 }
}

/// Region tokens, as the shelf names them (REGION_DISPLAY :1028, RR_REGION_UMBRELLA :2417).
enum RRRegions {
    static let display: [String: String] = [
        "arabia": "Mashriq", "egypt": "Maghreb", "persia": "Persia", "indus": "Indus",
        "hindustan": "Delhi \u{00B7} Awadh", "dakhan": "Dakhan", "khorasan": "Khorasan",
        "anatolia": "Anatolia", "british-india": "British India",
    ]
    /// A finer token answers to its umbrella.
    static let umbrella: [String: String] = [
        "arabia": "arabia", "levant": "arabia", "mesopotamia": "arabia",
        "egypt": "egypt", "maghreb": "egypt",
        "persia": "persia", "iran": "persia",
        "indus": "indus", "hindustan": "hindustan", "dakhan": "dakhan", "khorasan": "khorasan",
        "anatolia": "anatolia", "british-india": "british-india",
    ]
    /// The order the rows take when the module index is not available: west to east, as the receiver lists regions.
    static let order = ["arabia", "egypt", "anatolia", "persia", "khorasan", "indus", "hindustan", "dakhan", "british-india"]

    /// A display name, or nothing: an unfiled title shows a blank where a slug would be wrong (:2400-2420).
    static func label(_ token: String) -> String {
        display[token] ?? umbrella[token].flatMap { display[$0] } ?? ""
    }
}

// MARK: - Grouping

private struct RRFamily {
    let slug: String
    let prefix: String
    let name: String
    let native: String
    /// 'split' takes rrSplitTitle's parenthetical; 'strip' takes the title minus the family name.
    let split: Bool
}

enum RRCatalogue {
    /// The declared families (RR_SLUG_FAMILIES :1193): publications whose every issue is its own collection.
    private static let families = [
        RRFamily(slug: "gol-agha", prefix: "gol-agha-", name: "Gol Agha", native: "\u{06AF}\u{0644}\u{200C}\u{0622}\u{0642}\u{0627}", split: false),
        RRFamily(slug: "28-cinema", prefix: "28-cinema-", name: "Cinema", native: "\u{0633}\u{06CC}\u{0646}\u{0645}\u{0627}", split: false),
        RRFamily(slug: "49-film-and-art", prefix: "49-film-and-art-", name: "Film and Art", native: "\u{0641}\u{06CC}\u{0644}\u{0645} \u{0648} \u{0647}\u{0646}\u{0631}", split: true),
        RRFamily(slug: "molla-nasraddin", prefix: "molla-nasraddin-", name: "Molla Nasredin", native: "\u{0645}\u{0644}\u{0627} \u{0646}\u{0635}\u{0631}\u{0627}\u{0644}\u{062F}\u{06CC}\u{0646}", split: true),
        RRFamily(slug: "nigar", prefix: "nigar-", name: "Nigar", native: "\u{0646}\u{06AF}\u{0627}\u{0631}", split: false),
    ]

    private static let editionLanguages: Set<String> = [
        "arabic", "urdu", "persian", "farsi", "pashto", "dari", "english", "punjabi", "sindhi", "balochi",
        "turkish", "kurdish", "hebrew", "azerbaijani", "french", "russian",
    ]

    /// rrIsEditionLanguage (:1160): a language in the parenthesis names a different object, not a different issue.
    static func isEditionLanguage(_ label: String?) -> Bool {
        editionLanguages.contains((label ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    // Compiled once: building the shelf runs these over every row of the feed, and compiling a
    // pattern per call was most of what the title building cost.
    private static let labelledTitle = try! NSRegularExpression(pattern: #"^(.*?)\s*\((.+)\)\s*$"#)
    private static let partTitle = try! NSRegularExpression(pattern: #"^(.*?),\s*(part\s+\S+)\s*$"#, options: [.caseInsensitive])
    private static let nativeRun = try! NSRegularExpression(pattern: "[\u{0600}-\u{06FF}][^()]*")

    private static func firstMatch(_ regex: NSRegularExpression, in text: String) -> [String?]? {
        let whole = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: whole) else { return nil }
        return (0..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: text).map { String(text[$0]) }
        }
    }

    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// rrSplitTitle (:1126): [family, label] only where the title declares its label itself.
    static func splitTitle(_ title: String) -> (base: String, label: String)? {
        if let m = firstMatch(labelledTitle, in: title), let base = m[1], let label = m[2], !trimmed(base).isEmpty {
            return (trimmed(base), trimmed(label))
        }
        for separator in [" \u{2014} ", " \u{2013} "] {
            if let range = title.range(of: separator), range.lowerBound > title.startIndex {
                return (trimmed(String(title[..<range.lowerBound])), trimmed(String(title[range.upperBound...])))
            }
        }
        if let m = firstMatch(partTitle, in: title),
           let base = m[1], let label = m[2], !trimmed(base).isEmpty {
            return (trimmed(base), trimmed(label))
        }
        return nil
    }

    /// rrTitleKey (:1142): case, spacing and punctuation only. Letters and digits in any script survive.
    static func titleKey(_ title: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in title.lowercased().unicodeScalars {
            switch scalar.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
                 .decimalNumber, .letterNumber, .otherNumber:
                out.append(scalar)
            default:
                break
            }
        }
        return String(out)
    }

    /// rrFamilyLabel (:1212): the issue designator out of the recorded title, never invented.
    private static func familyLabel(_ family: RRFamily, title: String?, slug: String) -> String {
        let text = trimmed(title ?? "")
        if family.split, let parts = splitTitle(text), !parts.label.isEmpty { return parts.label }
        if text.lowercased().hasPrefix(family.name.lowercased()) {
            let rest = text.dropFirst(family.name.count)
                .drop(while: { " \t\n:\u{2014}\u{2013}-".contains($0) })
            let cleaned = trimmed(String(rest))
            if !cleaned.isEmpty { return cleaned }
        }
        return text.isEmpty ? slug : text
    }

    private static func pageTotal(_ collection: RRCollection) -> Int {
        (collection.issues ?? []).reduce(0) { $0 + $1.pages }
    }

    private struct Member {
        let collection: RRCollection
        let label: String?
    }

    private struct Bucket {
        var family: RRFamily?
        var base: String
        var region: String?
        var members: [Member]
    }

    // RR_DUPLICATE_ISSUE_LINKS on the site. These aliases keep the canonical copy.
    private static let aliases: [String: (legacy: String, parent: String, issue: String)] = [
        "bachon-ka-shakespeare-adley-ka-badla-mar": ("seq0001", "bachon-ka-shakespeare", "adley-ka-badla-mar-1953"),
        "bachon-ka-shakespeare-antony-and-cleopatra": ("seq0001", "bachon-ka-shakespeare", "antony-and-cleopatra"),
        "bachon-ka-shakespeare-ba-esmat-biwi-mar": ("seq0001", "bachon-ka-shakespeare", "ba-esmat-biwi-mar-1953"),
        "bachon-ka-shakespeare-dilchasp-khuwab-mar": ("seq0001", "bachon-ka-shakespeare", "dilchasp-khuwab-mar-1953"),
        "bachon-ka-shakespeare-ghalat-fehmi-mar": ("seq0001", "bachon-ka-shakespeare", "ghalat-fehmi-mar-1953"),
        "naunehal": ("2007", "hamdard-naunehal", "2007-06"),
    ]

    /// The titles the shelf shows for a catalogue feed, in the order boot() builds them (:2017-2113).
    /// The seeds the site keeps for 24 titles (names and issue labels typed by hand) are not read.
    static func titles(from feed: [RRCollection]) -> [RRTitle] {
        var cols = feed
        var index: [String: Int] = [:]
        var ambiguous = Set<String>()
        for (i, c) in cols.enumerated() {
            if index.updateValue(i, forKey: c.collection_slug) != nil { ambiguous.insert(c.collection_slug) }
        }

        // A per-issue collection its own parent already carries is absorbed into that parent (:2022-2032).
        var absorbed: [(child: String, parent: Int, match: Int)] = []
        var absorbedSlugs = Set<String>()
        for c in cols {
            let s = c.collection_slug
            if let alias = aliases[s] {
                // A stale alias must never fall through to prefix matching or replace the parent's copy.
                guard !ambiguous.contains(s), !ambiguous.contains(alias.parent),
                      let parent = index[alias.parent], cols[parent].collection_region == c.collection_region,
                      let legacy = c.issues, legacy.count == 1, legacy[0].id == alias.legacy, legacy[0].pages > 0,
                      let matches = cols[parent].issues?.filter({ $0.id == alias.issue }),
                      matches.count == 1, matches[0].pages == legacy[0].pages else { continue }
                absorbedSlugs.insert(s)
                continue
            }
            var cut = s.firstIndex(of: "-")
            while let at = cut, at > s.startIndex {
                if let parentIndex = index[String(s[..<at])] {
                    let suffix = String(s[s.index(after: at)...])
                    if let match = (cols[parentIndex].issues ?? []).firstIndex(where: { ($0.id ?? "") == suffix }) {
                        absorbed.append((s, parentIndex, match))
                        absorbedSlugs.insert(s)
                        break
                    }
                }
                cut = s[s.index(after: at)...].firstIndex(of: "-")
            }
        }
        // The parent serves the child's own copy where that copy is at least as complete (:2037).
        for a in absorbed {
            guard let childIndex = index[a.child] else { continue }
            let own = pageTotal(cols[childIndex])
            if own >= cols[a.parent].issues![a.match].pages {
                cols[a.parent].issues![a.match].childSlug = a.child
                cols[a.parent].issues![a.match].pages = own
            }
        }

        var order: [String] = []
        var buckets: [String: Bucket] = [:]
        for c in cols where !absorbedSlugs.contains(c.collection_slug) {
            let slug = c.collection_slug
            let title = c.collection_title ?? ""
            if let family = families.first(where: { slug.hasPrefix($0.prefix) }) {
                let key = "f:" + family.slug
                if buckets[key] == nil {
                    order.append(key)
                    buckets[key] = Bucket(family: family, base: family.name, region: c.collection_region, members: [])
                }
                buckets[key]!.members.append(Member(collection: c, label: familyLabel(family, title: title, slug: slug)))
                continue
            }
            // A title with no designator buckets on the title itself, a language designator stays in the key.
            let parts = splitTitle(title)
            let head: String
            if let parts, isEditionLanguage(parts.label) {
                head = trimmed(title)
            } else {
                head = parts?.base ?? trimmed(title)
            }
            let tkey = titleKey(head)
            let key = tkey.isEmpty ? "s:" + slug : "g:" + tkey + "|" + (c.collection_region ?? "")
            if buckets[key] == nil {
                order.append(key)
                buckets[key] = Bucket(family: nil, base: head, region: c.collection_region, members: [])
            }
            buckets[key]!.members.append(Member(collection: c, label: parts?.label))
        }

        return order.compactMap { key in buckets[key].flatMap(makeTitle) }
    }

    private static func makeTitle(_ bucket: Bucket) -> RRTitle? {
        guard let head = bucket.members.first?.collection else { return nil }
        let grouped = bucket.family != nil || (!bucket.base.isEmpty && bucket.members.count > 1)
        let members: [Member]
        if grouped {
            // Numeric collation, so Weekly No.9 sorts before No.10 (:2085).
            members = bucket.members.enumerated().sorted { a, b in
                let order = a.element.collection.collection_slug.compare(
                    b.element.collection.collection_slug, options: [.numeric], range: nil, locale: Locale(identifier: "en"))
                return order == .orderedSame ? a.offset < b.offset : order == .orderedAscending
            }.map(\.element)
        } else {
            members = bucket.members
        }
        let cardSlug = bucket.family?.slug ?? head.collection_slug
        let headTitle = (head.collection_title ?? "").isEmpty ? head.collection_slug : head.collection_title!
        let title = grouped ? bucket.base : headTitle
        let native: String
        if let family = bucket.family {
            native = family.native
        } else {
            native = firstMatch(nativeRun, in: title)?[0].map(trimmed) ?? ""
        }
        let name = isEditionLanguage(splitTitle(title)?.label)
            ? trimmed(title)
            : trimmed(title.components(separatedBy: "(")[0])
        var issues: [RRIssue] = []
        for member in members {
            let c = member.collection
            let rows = c.issues ?? []
            for row in rows {
                let rawId = row.id ?? ""
                let label: String
                if let override = member.label, !override.isEmpty, rows.count == 1 {
                    label = override
                } else if let own = row.label, !own.isEmpty, own != c.collection_slug {
                    label = own
                } else if let override = member.label, !override.isEmpty {
                    label = override
                } else {
                    label = rawId.isEmpty ? "Issue" : rawId
                }
                issues.append(RRIssue(
                    slug: row.childSlug ?? c.collection_slug,
                    id: row.childSlug != nil ? "" : RRPath.issueID(rawId, slug: c.collection_slug),
                    label: label, pages: max(row.pages, 0), index: issues.count))
            }
        }
        let region = (head.collection_region ?? "").isEmpty ? "unknown" : head.collection_region!
        let memberSlugs = members.map { $0.collection.collection_slug }
        return RRTitle(slug: cardSlug, name: name, native: native, region: region,
                       memberSlugs: memberSlugs, issues: RRIssueOrder.ordered(issues, memberSlugs: memberSlugs))
    }
}

// MARK: - Issue order

/// JavaScript's \b is ASCII-only; the boundaries below spell that out so Persian letters behave as on the site.
/// The order the site shows a title's issues in (rrOrderIssues -> rrOrderByIdShape, :2697). A title with at
/// least 80% dated issues goes in date order, undated last; otherwise a title where 90% of the ids share one
/// file-name shape goes in that shape's order; otherwise the order it came with stays. The 35 titles with a
/// table of their own on the site use that table instead (below). Order only: the site
/// also rewrites the label of an id-shaped issue, and the app keeps its own labels.
enum RRIssueOrder {
    static func ordered(_ issues: [RRIssue], memberSlugs: [String]) -> [RRIssue] {
        if let table = memberSlugs.lazy.compactMap({ tables[$0] }).first { return byTable(issues, table) }
        guard issues.count >= 3 else { return issues }
        let n = Double(issues.count)
        let shapes = issues.map { shape(id: $0.id, label: $0.label) }
        let dates = issues.indices.map { i in shapes[i]?.date ?? date(id: issues[i].id, label: shapes[i]?.label ?? issues[i].label) }
        var rows = Array(issues.indices)
        if Double(dates.compactMap { $0 }.count) >= 0.8 * n {
            rows.sort { a, b in
                switch (dates[a], dates[b]) {
                case let (x?, y?): return x != y ? x < y : a < b
                case (.some, nil): return true
                case (nil, .some): return false
                case (nil, nil): return a < b
                }
            }
        } else {
            // The most common shape; a tie goes to the shape seen first, as Object.keys + a stable sort give.
            var counts: [String: Int] = [:], seen: [String] = []
            for k in shapes.compactMap({ $0 }) {
                if counts[k.shape] == nil { seen.append(k.shape) }
                counts[k.shape, default: 0] += 1
            }
            if let top = seen.max(by: { counts[$0]! < counts[$1]! || (counts[$0]! == counts[$1]! && seen.firstIndex(of: $0)! > seen.firstIndex(of: $1)!) }),
               Double(counts[top]!) >= 0.9 * n {
                let key = { (i: Int) -> Double? in shapes[i].flatMap { $0.shape == top ? $0.n : nil } }
                rows.sort { a, b in
                    switch (key(a), key(b)) {
                    case let (x?, y?): return x != y ? x < y : a < b
                    case (.some, nil): return true
                    case (nil, .some): return false
                    case (nil, nil): return a < b
                    }
                }
            }
        }
        return reindexed(issues, rows)
    }

    private static func reindexed(_ issues: [RRIssue], _ rows: [Int]) -> [RRIssue] {
        rows.enumerated().map { position, i in
            RRIssue(slug: issues[i].slug, id: issues[i].id, label: issues[i].label, pages: issues[i].pages, index: position)
        }
    }

    // MARK: Titles with a table of their own (RR_ISSUE_ORDER, :2653)

    /// rrOrderIssues (:2740): the first member slug with a table decides. Issues it keys go first, by era and
    /// then number; the rest keep their order after them. Order only, as above: the site's table labels are not taken.
    struct Key { let era: Int; let n: Double }
    typealias Table = (RRIssue) -> Key?

    static let tables: [String: Table] = {
        var t: [String: Table] = [
            "keyhan-bacheha": kayhanBacheha, "kayhan-salnameh": kayhanSalnameh, "devta": devta, "oak-handbooks": oakHandbook,
            "khandaniha": khandaniha, "tamasha": tamasha, "tintin-arabic": tintin, "tintin-arabic-early": tintin,
            "ketabha-ye-mah": { i in ketabhaYeMah[i.id].map { Key(era: 0, n: $0) } },
            "chalangar": { i in chalangar[i.id].map { Key(era: 0, n: $0) } },
            "nahid": { i in nahid[i.id].map { Key(era: 0, n: $0) } },
            "ankabut": { i in
                if let n = ankabut[i.id] { return Key(era: 0, n: n) }
                return groups(digitsOnly, i.id) != nil ? Key(era: 0, n: num(i.id)) : nil
            },
        ]
        for s in ["oak-shikari", "oak-tiger", "oak-mujahid", "oak-shatir", "oak-sadiyon-ka-beta"] { t[s] = oakSerial }
        for s in ["oak-akhbar-e-jahan", "oak-chitrali", "oak-dhanak", "oak-digests", "oak-family", "oak-film-asia",
                  "oak-hum-nashin", "oak-international-film", "oak-palak", "oak-roman", "oak-rubi", "oak-shama",
                  "oak-shama-delhi", "oak-show-business", "oak-starlight", "oak-tv-times", "oak-ujala", "oak-waheed-murad"] { t[s] = oakMagazine }
        return t
    }()

    private static func byTable(_ issues: [RRIssue], _ table: Table) -> [RRIssue] {
        let keys = issues.map(table)
        let rows = issues.indices.sorted { a, b in
            switch (keys[a], keys[b]) {
            case let (x?, y?): return x.era != y.era ? x.era < y.era : x.n != y.n ? x.n < y.n : a < b
            case (.some, nil): return true
            case (nil, .some): return false
            case (nil, nil): return a < b
            }
        }
        return reindexed(issues, rows)
    }

    // The site's patterns use JavaScript's \d, which is ASCII only; [0-9] says the same to ICU.
    private static let digitsOnly = re(#"^[0-9]+$"#)
    private static let kbOurs = re(#"^kb-([0-9]{4})-[0-9]{2}-[0-9]{2}-n([0-9]+)$"#)
    private static let kbShayan = re(#"^(qabl|baad)-az-enqelab-([0-9]+)"#)
    private static let salnameh = re(#"^([0-9]{4})(?:-([0-9]{4}))?$"#)
    private static let oakDigest = re(#"^oak-digests-oak-dg-([0-9]{4})$"#)
    private static let devtaOwn = re(#"^(?:part-)?0*([0-9]+)$"#)
    private static let devtaSlug = re(#"^devta-part-0*([0-9]+)$"#)
    private static let partId = re(#"^part-0*([0-9]+)$"#)
    private static let oakMagId = re(#"^(?:oak-digests-)?oak-dg-([0-9]{4})$"#)
    private static let datedId = re(#"^[0-9]{4}-[0-9]{2}(?:-[0-9]{2})?$"#)
    private static let handbookId = re(#"^(?:oak-handbooks-)?oak-hb-([0-9]{4})$"#)
    private static let tintinId = re(#"^no0*([0-9]+)(?:__([0-9]+))?$"#)
    private static let khandSal = re(#"^sal([0-9]+)-sh0*([0-9]+)$"#)
    private static let khandFolder = re(#"^([0-9]+)-[0-9a-f]{6}-([0-9]+(?:-[0-9]+)*?)(?:-[0-9a-f]{6})?$"#)
    private static let tamashaId = re(#"^([0-9]+)-[0-9a-f]{6}-([0-9]+)$"#)

    /// rrKayhanBachehaIssue (:1319): ours before and after 1357, then Shayan Mashayekhi's two eras.
    private static func kayhanBacheha(_ i: RRIssue) -> Key? {
        let id = !i.id.isEmpty ? i.id : (i.slug.hasPrefix("keyhan-bacheha-") ? String(i.slug.dropFirst(15)) : i.slug)
        if let m = groups(kbOurs, id) { return Key(era: num(m[1]) <= 1357 ? 0 : 1, n: num(m[2])) }
        guard let m = groups(kbShayan, id) else { return nil }
        return Key(era: m[1] == "qabl" ? 0 : 1, n: num(m[2]))
    }
    /// rrKayhanSalnamehIssue (:1334): the volume's first year.
    private static func kayhanSalnameh(_ i: RRIssue) -> Key? {
        groups(salnameh, i.id).map { Key(era: 0, n: num($0[1])) }
    }
    /// rrDevtaIssue (:2052): Omar Ali Khan's catalogue numbers through their part table, our own by part.
    private static func devta(_ i: RRIssue) -> Key? {
        if let oak = groups(oakDigest, i.id) { return devtaOakParts[oak[1]].map { Key(era: 0, n: $0) } }
        let own = groups(devtaOwn, i.id) ?? (i.id.isEmpty ? groups(devtaSlug, i.slug) : nil)
        return own.map { Key(era: 0, n: num($0[1])) }
    }
    /// rrOakSerialIssue (:2073)
    private static func oakSerial(_ i: RRIssue) -> Key? {
        if let oak = groups(oakDigest, i.id) { return oakSerialParts[oak[1]].map { Key(era: 0, n: $0) } }
        return groups(partId, i.id).map { Key(era: 0, n: num($0[1])) }
    }
    /// rrOakMagIssue (:2178): the printed date; an issue the table says prints none goes last by catalogue number.
    private static func oakMagazine(_ i: RRIssue) -> Key? {
        let oak = groups(oakMagId, i.id)
        let entry: String?? = oak.flatMap { oakMag[$0[1]] }
        let printed: String? = entry ?? (groups(datedId, i.id) != nil ? i.id : nil)
        if entry == nil && printed == nil { return date(id: i.id, label: i.label).map { Key(era: 0, n: $0) } }
        guard let d = printed else { return Key(era: 1, n: num(oak![1])) }
        let p = d.split(separator: "-").map { num(String($0)) }
        let month = p.count > 1 && p[1] != 0 ? p[1] : 1, day = p.count > 2 && p[2] != 0 ? p[2] : 1
        return Key(era: 0, n: utc(p[0], month - 1, day))
    }
    /// rrOakHandbookIssue (:2599): A to Z by film.
    private static func oakHandbook(_ i: RRIssue) -> Key? {
        groups(handbookId, i.id).flatMap { oakHandbooks[$0[1]] }.map { Key(era: 0, n: $0) }
    }
    /// rrTintinIssue (:2615): the volume year read off the covers, then the number; dated issues after.
    private static func tintin(_ i: RRIssue) -> Key? {
        let early = i.slug == "tintin-arabic-early"
        guard i.slug == "tintin-arabic" || early, let m = groups(tintinId, i.id) else {
            return date(id: i.id, label: i.label).map { Key(era: 1, n: $0) }
        }
        let n = Int(num(m[1]))
        let year: Int?
        if m[2].isEmpty {
            year = early ? 1 : (n <= 33 ? 9 : 8)
        } else {
            let folder = early ? (n <= 24 ? [3, 2, 12, 13, 14, 15, 16] : n <= 26 ? [3, 2, 12, 13, 14, 15] : [3, 2])
                               : (n <= 33 ? [8, 5, 4, 7, 6] : [5, 4, 7, 6])
            let k = Int(num(m[2])) - 1
            year = folder.indices.contains(k) ? folder[k] : nil
        }
        return year.map { Key(era: 0, n: Double($0 * 1000 + n)) }
    }
    /// rrKhandanihaIssue (:2633): volume year, then number; in folders 2–14 file 1 is the next year's No. 1.
    private static func khandaniha(_ i: RRIssue) -> Key? {
        if i.id == "u828fa0" { return Key(era: 1, n: 0) }
        if let m = groups(khandSal, i.id) { return Key(era: 0, n: num(m[1]) * 1000 + num(m[2])) }
        guard let m = groups(khandFolder, i.id) else { return nil }
        let f = num(m[1]), nos = m[2].split(separator: "-").map { num(String($0)) }
        let y = nos.count == 1 && nos[0] == 1 && f >= 2 && f <= 14 ? f + 1 : f
        return Key(era: 0, n: y * 1000 + nos[0])
    }
    /// rrTamashaIssue (:2649): the running number, which does not restart with the year.
    private static func tamasha(_ i: RRIssue) -> Key? {
        groups(tamashaId, i.id).map { Key(era: 0, n: num($0[2])) }
    }

    // Generated from the site's own tables (reading-room-app.js at 0e2ec9b1b); sort keys only.
    private static let ketabhaYeMah: [String: Double] = [
        "t1334sh-00001": 1, "t1334sh-00002": 2, "t1334sh-00003": 3, "t1334sh-00004": 4, "t1335sh-00005": 5, "t1335sh-00006": 6,
        "t1335sh-00007": 7, "t1335sh-00008": 8, "t1336sh-00009": 9, "t1336sh-00010": 10, "t1336sh-00011": 11, "t1337sh-00012": 12,
        "t1337sh-00001": 13, "t1337sh-00002": 14, "t1337sh-00003": 15, "t1337sh-00004": 16, "t1337sh-00005": 17, "t1337sh-00006": 18,
        "t1337sh-00007": 19, "t1337sh-00008": 20, "t1337sh-00009": 21, "t1337sh-00010": 22, "t1338sh-00001": 23, "t1338sh-00002": 24,
        "t1338sh-00003": 25, "t1338sh-00004": 26, "t1338sh-00005": 27, "t1338sh-00006": 28, "t1339sh-00001-2": 29, "t1339sh-00003": 30,
        "t1339sh-00004-5": 31, "t1339sh-00006-7": 32, "t1339sh-00008-9": 33, "t1339sh-00010-11-12": 34, "t1340sh-00001-2-3": 35,
    ]
    private static let chalangar: [String: Double] = [
        "Sal-01-c5058e-1": 1, "Sal-01-c5058e-2": 2, "Sal-01-c5058e-3": 3, "Sal-01-c5058e-4-split": 4, "Sal-01-c5058e-5-split": 5, "Sal-01-c5058e-6-split": 6,
        "Sal-01-c5058e-7-split": 7, "Sal-01-c5058e-9-split": 9, "Sal-01-c5058e-13-split": 13, "Sal-01-c5058e-14-split": 14, "Sal-01-c5058e-15-split": 15, "Sal-01-c5058e-16-split": 16,
        "Sal-01-c5058e-17-split": 17, "Sal-01-c5058e-18-split": 18, "Sal-01-c5058e-19-split": 19, "Sal-01-c5058e-21-split": 21, "Sal-01-c5058e-22-split": 22, "Sal-01-c5058e-23-split": 23,
        "Sal-01-c5058e-26-split": 26, "Sal-01-c5058e-27-split": 27, "Sal-01-c5058e-28-split": 28, "Sal-01-c5058e-30-split": 30, "Sal-01-c5058e-33-split": 33, "Sal-01-c5058e-34-split": 34,
        "Sal-01-c5058e-35-split": 35, "Sal-01-c5058e-37-split": 37, "Sal-01-c5058e-38-split": 38, "Sal-01-c5058e-39-split": 39, "Sal-01-c5058e-40-split": 40, "Sal-01-c5058e-43-split": 43,
        "Sal-01-c5058e-45-split": 45, "Sal-01-c5058e-46-split": 46, "Sal-01-c5058e-47-split": 47, "Sal-01-c5058e-48-split": 48, "Sal-01-c5058e-49-split": 49, "Sal-01-c5058e-54-split": 54,
        "Sal-01-c5058e-55-split": 55, "Sal-01-c5058e-56-fix": 56, "Sal-01-c5058e-59-split": 59, "Sal-01-c5058e-62-split": 62, "Sal-01-c5058e-63-split": 63, "Sal-01-c5058e-64-split": 64,
        "Sal-01-c5058e-65-split": 65, "Sal-01-c5058e-66-split": 66, "Sal-01-c5058e-67-split": 67, "Sal-01-c5058e-68-split": 68, "Sal-01-c5058e-72-split": 72, "Sal-01-c5058e-74-split": 74,
        "Sal-01-c5058e-78-split": 78, "Sal-01-c5058e-79-split": 79, "Sal-01-c5058e-80-split": 80, "Sal-01-c5058e-81-split": 81, "Sal-01-c5058e-82-split": 82, "Sal-01-c5058e-83-split": 83,
        "Sal-01-c5058e-86-split": 86, "Sal-01-c5058e-88-split": 88, "Sal-01-c5058e-89-split": 89, "Sal-01-c5058e-90-split": 90, "Sal-01-c5058e-92-split": 92, "Sal-01-c5058e-93-split": 93,
        "Sal-01-c5058e-95-split": 95, "Sal-01-c5058e-98-split": 98, "Sal-01-c5058e-101-split": 101, "Sal-02-10c516-105-split": 105, "Sal-01-c5058e-10-split": 106, "Sal-02-10c516-107-split": 107,
        "Sal-02-10c516-109-split": 109, "Sal-02-10c516-111-split": 111, "Sal-02-10c516-112-split": 112, "Sal-02-10c516-113-split": 113, "Sal-02-10c516-114-split": 114, "Sal-02-10c516-115-split": 115,
        "Sal-02-10c516-116-split": 116, "Sal-02-10c516-119-split": 119, "Sal-02-10c516-121-split": 121, "Sal-02-10c516-122-split": 123, "Sal-02-10c516-124-split": 124, "Sal-02-10c516-125-split": 125,
        "Sal-02-10c516-126-split": 126, "Sal-02-10c516-127-split": 127, "Sal-02-10c516-131-split": 131, "Sal-02-10c516-133-split": 133, "Sal-02-10c516-134-split": 134, "Sal-02-10c516-137-split": 137,
        "Sal-02-10c516-138-split": 138, "Sal-02-10c516-139-split": 139, "Sal-02-10c516-140-split": 140, "Sal-02-10c516-141-split": 141, "Sal-02-10c516-142-split": 142, "Sal-02-10c516-143-split": 143,
        "Sal-02-10c516-144-split": 144, "Sal-02-10c516-145-split": 145, "Sal-02-10c516-146-split": 146, "Sal-02-10c516-147-split": 147, "Sal-02-10c516-148-split": 148, "Sal-02-10c516-150-split": 150,
        "Sal-02-10c516-152-split": 151.5, "Sal-02-10c516-154-split": 154, "Sal-02-10c516-155-split": 155, "Sal-02-10c516-156-split": 156, "Sal-02-10c516-157-fix": 157, "Sal-02-10c516-158-split": 158,
        "Sal-02-10c516-160-split": 160, "Sal-02-10c516-161-split": 161, "Sal-02-10c516-162-split": 162, "Sal-02-10c516-164-split": 164, "Sal-02-10c516-166-split": 166, "Sal-02-10c516-167-split": 167,
        "Sal-02-10c516-168-split": 168, "Sal-02-10c516-186-split": 184.5, "Sal-02-10c516-185-split": 185, "Sal-02-10c516-187-split": 187, "Sal-02-10c516-191-split": 191, "Sal-02-10c516-192-split": 192,
        "Sal-02-10c516-193-split": 193, "Sal-02-10c516-197-split": 195, "Sal-03-f03d71-4-split": 1004, "Sal-03-f03d71-5-split": 1005,
    ]
    private static let nahid: [String: Double] = [
        "1300-ta-1305-issues-536c62-nahid-1-f547a0-1300-no-1-ace930": 1, "1300-ta-1305-issues-536c62-nahid-1-f547a0-1300-no-2-b20a02": 2, "1300-ta-1305-issues-536c62-nahid-1-f547a0-1300-no-3-988c55": 3, "1300-ta-1305-issues-536c62-nahid-1-f547a0-1300-no-4-f03650": 4, "1300-ta-1305-issues-536c62-nahid-1-f547a0-1300-no-5-13184d": 5, "1300-ta-1305-issues-536c62-nahid-1-f547a0-1302-no-1-537722": 6,
        "1300-ta-1305-issues-536c62-nahid-1-f547a0-1302-no-2-26f842": 7, "1300-ta-1305-issues-536c62-nahid-1-f547a0-1302-no-3-0b88df": 8, "1300-ta-1305-issues-536c62-nahid-1-f547a0-1302-no-4-cee543": 9, "1300-ta-1305-issues-536c62-nahid-1-f547a0-1302-no-5-dfcd5e": 10, "1300-ta-1305-issues-536c62-nahid-1-f547a0-1302-no-6-1fbdc1": 11, "1300-ta-1305-issues-536c62-nahid-1-f547a0-1302-no-7-241057": 12,
        "1300-ta-1305-issues-536c62-nahid-1-f547a0-1302-no-8-994817": 13, "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-10-5c623f": 14, "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-11-7eab07": 15, "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-12-4be36d": 16, "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-13-ed84bc": 17, "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-14-c2aa35": 18,
        "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-15-c3a704": 19, "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-16-c59e63": 20, "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-17-d0e5a1": 21, "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-18-8a8f9b": 22, "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-19-4e28fd": 23, "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-20-929504": 24,
        "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-21-bfdc94": 25, "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-22-e310a3": 26, "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-23-776f4f": 27, "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-24-798096": 28, "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-25-7bae61": 29, "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-26-8d87a4": 30,
        "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-27-94b207": 31, "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-28-7df0d4": 32, "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-29-f2cf41": 33, "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-30-672d9a": 34, "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-31-dec274": 35, "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-32-0bdf46": 36,
        "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-33-3649f3": 37, "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-34-931286": 38, "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-35-5dc485": 39, "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-36-aed1e2": 40, "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-37-c7377c": 41, "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-38-5883e0": 42,
        "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-39-e7608b": 43, "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-40-8d3af1": 44, "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-41-5cc6ea": 45, "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-42-332a02": 46, "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-43-f5efd6": 47, "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-1-e67606": 48,
        "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-10-39f327": 49, "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-11-20e9e5": 50, "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-12-49c105": 51, "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-13-0d55b0": 52, "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-14-e99dc1": 53, "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-15-3b99f0": 54,
        "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-16-cb3615": 55, "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-17-c2da16": 56, "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-18-593f6a": 57, "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-19-dc1b86": 58, "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-2-db7ea3": 59, "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-20-3dd2e1": 60,
        "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-21-5b874d": 61, "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-22-1aa70c": 62, "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-23-1a730f": 63, "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-24-6422f4": 64, "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-25-fefba4": 65, "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-26-376af2": 66,
        "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-27-dc477c": 67, "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-28-98b087": 68, "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-29-faeb94": 69, "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-3-47aa4c": 70, "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-30-986e51": 71, "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-31-afaea6": 72,
        "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-32-6fdab3": 73, "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-33-09c151": 74, "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-34-b5de86": 75, "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-35-5c9750": 76, "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-36-1c261d": 77, "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-37-68752d": 78,
        "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-38-ccac36": 79, "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-39-6a0f8f": 80, "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-4-e9488a": 81, "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-40-33f925": 82, "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-41-06f77c": 83, "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-42-c3959e": 84,
        "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-43-984c95": 85, "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-44-8cf3c3": 86, "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-45-736b40": 87, "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-46-f174d9": 88, "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-47-58efad": 89, "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-48-c5309e": 90,
        "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-49-4f20ae": 91, "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-5-31efb4": 92, "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-50-7b8566": 93, "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-51-eb0295": 94, "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-6-8ab27b": 95, "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-7-57f335": 96,
        "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-8-ccbae3": 97, "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-9-245636": 98, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-1-bd3de2": 99, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-10-8f2624": 100, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-11-cb5486": 101, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-12-fa4408": 102,
        "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-13-26d335": 103, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-14-e99d43": 104, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-15-76e9ea": 105, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-16-8ea936": 106, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-17-4ad24e": 107, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-18-6d526d": 108,
        "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-19-61a89f": 109, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-2-7014f3": 110, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-20-2ccc35": 111, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-21-e6b154": 112, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-22-3618a0": 113, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-23-9c9d7d": 114,
        "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-24-7d0e19": 115, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-25-ae6273": 116, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-26-8073dc": 117, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-27-ae6a5e": 118, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-28-d3ee98": 119, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-29-dc2d82": 120,
        "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-3-56b86e": 121, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-30-ecd244": 122, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-31-01e4e8": 123, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-32-1c00e1": 124, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-33-a88e49": 125, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-34-c1e9f0": 126,
        "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-35-40fa08": 127, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-36-15ba5d": 128, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-37-df5c48": 129, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-38-d45f93": 130, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-39-89c5fb": 131, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-4-663530": 132,
        "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-40-dc1316": 133, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-41-138975": 134, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-42-a3443a": 135, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-43-01d907": 136, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-44-fdc334": 137, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-45-a970d2": 138,
        "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-46-e3b0bf": 139, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-47-2760e4": 140, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-48-6fc0d8": 141, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-49-93dcb5": 142, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-5-6c3f99": 143, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-50-ea0caa": 144,
        "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-51-65402f": 145, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-52-393032": 146, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-53-ab9e6e": 147, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-54-a08568": 148, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-55-6765a8": 149, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-56-bf6eb4": 150,
        "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-58-570b05": 151, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-59-425cab": 152, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-6-fc66d4": 153, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-60-49fe73": 154, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-61-47c24d": 155, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-62-caf649": 156,
        "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-63-45526a": 157, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-64-773486": 158, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-65-0d6534": 159, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-66-ea0926": 160, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-67-d17a7e": 161, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-68-b72120": 162,
        "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-69-1b1644": 163, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-7-652049": 164, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-70-d745de": 165, "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-8-a14294": 166, "t1305sh-d5882f-01-21660-split": 167, "t1305sh-d5882f-01-21661-split": 168,
        "t1305sh-d5882f-01-21663-split": 170, "t1305sh-d5882f-01-21664-split": 171, "t1305sh-d5882f-01-21665-split": 172, "t1305sh-d5882f-01-21666-split": 173, "t1305sh-d5882f-01-21667-split": 174, "t1305sh-d5882f-01-21668-split": 175,
        "t1305sh-d5882f-01-21669-split": 176, "t1305sh-d5882f-01-21670-split": 177, "t1305sh-d5882f-01-21673-split": 180, "t1305sh-d5882f-01-21674-split": 181, "t1305sh-d5882f-01-21675-split": 182, "t1305sh-d5882f-01-21676-split": 183,
        "t1305sh-d5882f-01-21677-split": 184, "t1305sh-d5882f-01-21678-split": 185, "t1305sh-d5882f-01-21679-split": 186, "t1305sh-d5882f-01-21680-split": 187, "t1305sh-d5882f-01-21684-split": 191, "t1305sh-d5882f-01-21685-split": 192,
        "t1305sh-d5882f-01-21686-split": 193, "t1305sh-d5882f-01-21687-split": 194, "t1305sh-d5882f-01-21688-split": 195, "t1305sh-d5882f-01-21689-split": 196, "t1305sh-d5882f-01-21690-split": 197, "t1305sh-d5882f-01-21691-split": 198,
        "t1305sh-d5882f-01-21692-split": 199, "t1305sh-d5882f-01-21693-split": 200, "t1305sh-d5882f-01-21694-split": 201, "t1305sh-d5882f-01-21695-split": 202, "t1305sh-d5882f-01-21696-split": 203, "t1305sh-d5882f-01-21697-split": 204,
        "t1305sh-d5882f-01-21698-split": 205, "t1305sh-d5882f-01-21699-split": 206, "t1305sh-d5882f-01-21700-split": 207, "t1305sh-d5882f-01-21701-split": 208, "t1305sh-d5882f-01-21702-split": 209, "t1305sh-d5882f-01-21703-split": 210,
        "t1305sh-d5882f-01-21704-split": 211, "t1305sh-d5882f-01-21705-split": 212, "t1305sh-d5882f-01-21706-split": 213, "t1305sh-d5882f-01-21707-split": 214, "t1305sh-d5882f-01-21708-split": 215, "t1305sh-d5882f-01-21709-split": 216,
        "t1305sh-d5882f-01-21710-split": 217, "t1305sh-d5882f-01-21711-split": 218, "t1305sh-d5882f-01-21712-split": 219, "t1305sh-d5882f-01-21713-split": 220, "t1305sh-d5882f-01-21714-split": 221, "t1305sh-d5882f-01-21715-split": 222,
        "t1305sh-d5882f-01-21716-split": 223, "t1305sh-d5882f-01-21717-split": 224, "t1305sh-d5882f-01-21718-split": 225, "t1305sh-d5882f-01-21719-split": 226, "t1305sh-d5882f-01-39395": 227, "t1306sh-00014-7-32-85f0b9": 228,
        "t1306sh-00014-7-33-9cd325": 229, "t1306sh-00014-7-34-aceb5f": 230, "t1306sh-00014-7-35-cd1727": 231, "t1306sh-00014-7-36-fdc122": 232, "t1306sh-00014-7-37-5925af": 233, "t1306sh-00014-7-38-8ece51": 234,
        "t1306sh-00014-7-39-66a74c": 235, "t1306sh-00014-7-40-b29dc1": 236, "t1306sh-00014-7-41-547a3d": 237, "t1306sh-00014-7-42-e54903": 238, "t1306sh-00014-7-43-f54c63": 239, "t1306sh-00014-7-44-dc7ff0": 240,
        "t1306sh-00014-7-45-ea9550": 241, "t1306sh-00014-7-46-053eec": 242, "t1306sh-00014-7-47-9b338a": 243, "t1306sh-00014-7-48-7afc3d": 244, "t1306sh-00014-7-49-7bf436": 245, "t1306sh-00014-7-50-b611bc": 246,
        "t1306sh-00014-7-51-97d585": 247, "t1306sh-00014-7-52-c40a0f": 248, "t1306sh-00014-7-53-3a9498": 249, "t1306sh-00014-7-54-97e0f6": 250, "t1306sh-00014-7-55-6c1d1f": 251, "t1306sh-00014-7-56-5ba49a": 252,
        "t1306sh-00014-7-57-005b2d": 253, "t1306sh-00014-7-59-112aa4": 254, "t1306sh-00014-7-60-990a6b": 255, "t1306sh-00014-7-61-9d9958": 256, "t1306sh-00014-7-62-e33d5a": 257, "t1306sh-00014-7-63-7a2a94": 258,
        "t1307sh-00001": 259, "t1307sh-00002": 260, "t1307sh-00003": 261, "t1307sh-00004": 262, "t1307sh-00005": 263, "t1307sh-00006": 264,
        "t1307sh-00007": 265, "t1307sh-00008": 266, "t1307sh-00009": 267, "t1307sh-00010": 268, "t1307sh-00011": 269, "t1307sh-00012": 270,
        "t1307sh-00013": 271, "t1307sh-00014": 272, "t1307sh-00015": 273, "t1307sh-00016": 274, "t1307sh-00017": 275, "t1307sh-00018": 276,
        "t1307sh-00019": 277, "t1307sh-00020": 278, "t1307sh-00021": 279, "t1307sh-00022": 280, "t1307sh-00023": 281, "t1307sh-00024": 282,
        "t1307sh-00025": 283, "t1307sh-00026": 284, "t1307sh-00027": 285, "t1307sh-00079": 286, "t1307sh-8-30-2cba83": 287, "t1307sh-zamime10": 288,
        "t1312sh-00001": 289, "t1312sh-00002": 290, "t1312sh-00003": 291, "t1312sh-00004": 292, "t1312sh-00005-karname-815e33": 293, "t1320sh-00001": 294,
        "t1320sh-00001m": 295, "t1320sh-00002": 296, "t1320sh-00003": 297, "t1320sh-00004": 298, "t1320sh-00005": 299, "t1320sh-00006": 300,
        "t1320sh-00007": 301, "t1320sh-00008": 302, "t1320sh-00009": 303, "t1320sh-00010": 304, "t1320sh-00011": 305, "t1320sh-00012": 306,
        "t1320sh-00013": 307, "t1320sh-00014": 308, "t1320sh-00015": 309, "t1320sh-00016": 310, "t1320sh-00017": 311, "t1320sh-00018": 312,
        "t1320sh-00019": 313, "t1320sh-00020": 314, "t1321sh-00005": 319, "t1321sh-00022": 321, "t1321sh-00023": 322, "t1321sh-00024": 323,
        "t1321sh-00026": 325, "t1321sh-00027": 326, "t1321sh-00028": 327, "t1321sh-00030": 329, "t1321sh-00031": 330, "t1321sh-00032": 331,
        "t1321sh-00033": 332, "t1321sh-00034": 333, "t1321sh-00035": 334, "t1321sh-00036": 335, "t1321sh-00037": 336, "t1321sh-00038": 337,
        "t1321sh-00039": 338, "t1321sh-00040": 339, "t1321sh-00041": 340, "t1321sh-00042": 341, "t1321sh-00043": 342, "t1321sh-00044": 343,
        "t1321sh-00045": 344, "t1321sh-00046": 345, "t1321sh-00047": 346, "t1321sh-00048": 347, "t1321sh-00049": 348, "t1321sh-00050": 349,
        "t1321sh-00051": 350, "t1321sh-00052": 351, "t1321sh-00053": 352, "t1321sh-00054": 353, "t1321sh-00055": 354, "t1321sh-00056": 355,
        "t1321sh-00057": 356, "t1321sh-00058": 357, "t1321sh-00059": 358, "t1321sh-00060": 359, "t1321sh-00061": 360, "t1321sh-00062": 361,
        "t1321sh-00063": 362, "t1321sh-00064": 363, "t1321sh-00065": 364, "t1321sh-00066": 365, "t1321sh-00067": 366, "t1321sh-00069": 368,
        "t1321sh-00070": 369, "t1321sh-00071": 370, "t1321sh-00072": 371, "t1321sh-00073": 372, "t1321sh-00074": 373, "t1321sh-00075": 374,
        "t1321sh-00076": 375, "t1321sh-00077": 376, "t1321sh-00078": 377, "t1322sh-00058": 378, "t1322sh-00059": 379, "t1322sh-00060": 380,
        "t1322sh-00061": 381, "t1322sh-15-15215": 382, "t1322sh-15-15216": 383, "t1322sh-15-15217": 384, "t1322sh-15-15218": 385, "t1322sh-15-15219": 386,
        "t1322sh-15-15220": 387, "t1322sh-15-15222": 389, "t1322sh-15-15223": 390, "t1322sh-15-15224": 391, "t1322sh-15-15225": 392, "t1322sh-15-15226": 393,
        "t1322sh-15-15227": 394, "t1322sh-15-15228": 395, "t1322sh-15-15229": 396, "t1322sh-15-15230": 397, "t1322sh-15-15231": 398, "t1322sh-15-15232": 399,
        "t1322sh-15-15233": 400, "t1322sh-15-15234": 401, "t1322sh-15-15235": 402, "t1322sh-15-15236": 403, "t1322sh-15-15237": 404, "t1322sh-15-15238": 405,
        "t1322sh-15-15239": 406, "t1322sh-15-15240": 407, "t1322sh-15-15241": 408, "t1322sh-15-15242": 409, "t1322sh-15-15243": 410, "t1322sh-15-15244": 411,
        "t1322sh-15-15245": 412, "t1322sh-15-15246": 413, "t1322sh-15-15247": 414, "t1322sh-15-15248": 415, "t1322sh-15-15249": 416, "t1322sh-15-15250": 417,
        "t1322sh-15-15251": 418, "t1322sh-15-15252": 419, "t1322sh-15-15253": 420, "t1322sh-15-15254": 421, "t1322sh-15-15255": 422, "t1322sh-15-15256": 423,
        "t1322sh-15-15257": 424, "t1322sh-15-15258": 425, "t1322sh-15-15259": 426, "t1322sh-15-15260": 427, "t1322sh-15-15261": 428, "t1322sh-15-15262": 429,
        "t1322sh-15-15263": 430, "t1322sh-15-15264": 431, "t1322sh-15-15265": 432, "t1322sh-15-15266": 433, "t1322sh-15-15267": 434, "t1322sh-15-15268": 435,
        "t1322sh-15-15269": 436, "t1322sh-15-15270": 437, "t1322sh-15-15271": 438, "t1322sh-15-15272": 439, "t1322sh-15-15273": 440, "t1322sh-15-15274": 441,
        "t1322sh-15-15275": 442, "t1322sh-15-15276": 443, "t1322sh-15-15277": 444, "t1322sh-15-15278": 445, "t1322sh-15-15279": 446, "t1322sh-15-15280": 447,
        "t1322sh-15-15281": 448, "t1322sh-15-15282": 449, "t1322sh-15-15283": 450, "t1322sh-15-15284": 451, "t1322sh-15-15285": 452, "t1322sh-15-15286": 453,
        "t1322sh-15-15287": 454, "t1322sh-15-15288": 455, "t1322sh-15-15289": 456, "t1322sh-15-15290": 457, "t1322sh-15-15291": 458, "t1322sh-15-15292": 459,
        "t1322sh-15-15293": 460, "t1322sh-15-15294": 461, "t1323sh-00002": 462, "t1323sh-00024": 463, "t1323sh-00027": 464, "t1323sh-00039": 465,
        "t1323sh-15-15295": 466, "t1323sh-15-15296": 467, "t1323sh-15-15297": 468, "t1323sh-15-15298": 469, "t1323sh-15-15299": 470, "t1323sh-15-15300": 471,
        "t1323sh-15-15301": 472, "t1323sh-15-15302": 473, "t1323sh-15-15303": 474, "t1323sh-15-15304": 475, "t1323sh-15-15305": 476, "t1323sh-15-15306": 477,
        "t1323sh-15-15307": 478, "t1323sh-15-15308": 479, "t1323sh-15-15309": 480, "t1323sh-15-15310": 481, "t1323sh-15-15311": 482, "t1323sh-15-15312": 483,
        "t1305sh-d5882f-01-21662-split": 169, "t1305sh-d5882f-01-21671-split": 178, "t1305sh-d5882f-01-21672-split": 179, "t1305sh-d5882f-01-21681-split": 188, "t1305sh-d5882f-01-21682-split": 189, "t1305sh-d5882f-01-21683-split": 190,
        "t1321sh-00001": 315, "t1321sh-00002": 316, "t1321sh-00003": 317, "t1321sh-00004": 318, "t1321sh-00021": 320, "t1321sh-00025": 324,
        "t1321sh-00029": 328, "t1321sh-00068": 367, "t1322sh-15-15221": 388,
    ]
    private static let ankabut: [String: Double] = [
        "23": 23, "25": 25, "29": 29, "31": 31, "32": 32, "33": 33,
        "42": 42, "43-44": 43, "u442603-s02-t1305sh-00002": 29.5, "u442603-s02-t1305sh-00004": 31.5, "u442603-ud17ae3-00005": 32.5, "u442603-s02-t1305sh-00007": 34.5,
        "u442603-s02-t1305sh-00008": 35.5, "u442603-s02-t1305sh-00009": 36.5, "u442603-s02-t1306sh-00010": 37.5, "u442603-s02-t1306sh-00011": 38.5, "u442603-s02-t1306sh-00012": 39.5, "u442603-s02-t1306sh-00013": 40.5,
        "u442603-s02-t1306sh-00014": 41.5, "u442603-s02-t1306sh-00015": 42.5, "u442603-s02-t1306sh-00016-17": 43.5, "u442603-ud17ae3-3": 3.7, "u442603-ud17ae3-27": 27.7, "u442603-ud17ae3-31": 31.7,
    ]
    private static let devtaOakParts: [String: Double] = [
        "0013": 34, "0014": 46, "0015": 10, "0016": 11, "0017": 12, "0018": 13,
        "0019": 14, "0020": 15, "0021": 16, "0022": 18, "0023": 2, "0024": 20,
        "0025": 19, "0026": 21, "0027": 22, "0028": 24, "0029": 25, "0030": 26,
        "0031": 27, "0032": 28, "0033": 3, "0034": 30, "0035": 33, "0036": 35,
        "0037": 36, "0038": 37, "0039": 38, "0040": 39, "0041": 43, "0042": 44,
        "0043": 47, "0044": 5, "0045": 6, "0046": 7, "0047": 17, "0048": 8,
        "0049": 9, "0050": 32,
    ]
    private static let oakSerialParts: [String: Double] = [
        "0134": 4, "0137": 7, "0136": 8, "0138": 9, "0126": 10, "0127": 12,
        "0128": 13, "0129": 14, "0130": 15, "0131": 16, "0135": 17, "0125": 18,
        "0132": 19, "0133": 20, "0148": 2, "0149": 3, "0150": 4, "0151": 5,
        "0152": 6, "0153": 7, "0154": 8, "0155": 9, "0145": 10, "0146": 11,
        "0147": 12, "0085": 6, "0086": 7, "0087": 8, "0083": 10, "0084": 11,
        "0122": 1, "0123": 2, "0106": 3, "0107": 4, "0108": 5,
    ]
    private static let oakMag: [String: String?] = [
        "0001": nil, "0002": "1983-09", "0003": "2016-05-09", "0004": "2008-11-17", "0005": "1991-04-22", "0006": "2009-09-07",
        "0007": "1976-09", "0008": "1993-06-14", "0009": nil, "0010": "1986", "0011": nil, "0012": nil,
        "0051": "1975-11", "0052": "1975-12", "0053": "1979-08", "0054": "1976-04", "0055": "1975-05", "0056": "1979-12",
        "0057": "1976-12", "0058": "1981-02", "0059": "2011-01-09", "0060": "2005-07-24", "0061": "1977-11-15", "0062": "1987-02",
        "0063": "1992-12", "0064": nil, "0065": nil, "0066": nil, "0067": nil, "0068": "1978-07-16",
        "0069": "1978-06-15", "0070": "1978-10-16", "0071": nil, "0072": nil, "0073": "1978-01-01", "0074": "1979-01-01",
        "0075": "1990-08", "0076": "1992-02-14", "0077": nil, "0078": nil, "0079": "1999-11", "0080": "2005-06-25",
        "0081": nil, "0082": "1984-08", "0088": "2000-10", "0089": "1976-11", "0090": "1982-02", "0091": "1980-02",
        "0092": "1979-11", "0093": "1975-08", "0094": "1979-05", "0095": "1980-01", "0096": "1980-08", "0097": "1986-12",
        "0098": "2002-01", "0099": nil, "0100": "1990-06", "0101": "1993-01", "0102": nil, "0103": "1979-05",
        "0104": "1980-03-17", "0105": "1979-07", "0109": "1989-11-20", "0110": nil, "0111": nil, "0112": "1981-02-01",
        "0113": "1991-02", "0114": "1993-07", "0115": "2003-08", "0116": "1992-02", "0117": "1991-07", "0118": "1991-04",
        "0119": "1960-09", "0120": "1979-12", "0121": "2003-02", "0124": "1993-12", "0139": "1986-09", "0140": "1987-02",
        "0141": "2008", "0142": "1984-06", "0143": "1982-07", "0144": "2014-05-11", "0156": nil, "0157": "1987-05",
        "0158": "1985-06", "0159": "1993-05", "0160": "1982-06-04", "0161": "1984-01-13", "0162": "1982-07-30", "0163": nil,
        "0164": nil,
    ]
    private static let oakHandbooks: [String: Double] = [
        "0001": 3, "0002": 4, "0003": 6, "0004": 7, "0005": 5, "0006": 8,
        "0007": 9, "0008": 10, "0009": 37, "0010": 38, "0011": 12, "0012": 17,
        "0013": 20, "0014": 21, "0015": 22, "0016": 23, "0017": 49, "0018": 52,
        "0019": 24, "0020": 1, "0021": 25, "0022": 2, "0023": 26, "0024": 27,
        "0025": 28, "0026": 29, "0027": 30, "0028": 31, "0029": 181, "0030": 32,
        "0031": 33, "0032": 35, "0033": 34, "0034": 36, "0035": 11, "0036": 374,
        "0037": 39, "0038": 41, "0039": 40, "0040": 43, "0041": 44, "0042": 45,
        "0043": 14, "0044": 13, "0045": 15, "0046": 16, "0047": 46, "0048": 47,
        "0049": 372, "0050": 375, "0051": 18, "0052": 19, "0053": 48, "0054": 377,
        "0055": 50, "0056": 53, "0057": 182, "0058": 54, "0059": 60, "0060": 76,
        "0061": 58, "0062": 59, "0063": 61, "0064": 62, "0065": 63, "0066": 64,
        "0067": 83, "0068": 65, "0069": 91, "0070": 67, "0071": 68, "0072": 55,
        "0073": 69, "0074": 71, "0075": 56, "0076": 72, "0077": 73, "0078": 74,
        "0079": 75, "0080": 57, "0081": 78, "0082": 80, "0083": 81, "0084": 82,
        "0085": 84, "0086": 85, "0087": 77, "0088": 79, "0089": 86, "0090": 70,
        "0091": 87, "0092": 88, "0093": 89, "0094": 66, "0095": 90, "0096": 92,
        "0097": 93, "0098": 94, "0099": 95, "0100": 96, "0101": 97, "0102": 99,
        "0103": 100, "0104": 98, "0105": 103, "0106": 105, "0107": 104, "0108": 136,
        "0109": 106, "0110": 107, "0111": 108, "0112": 109, "0113": 110, "0114": 111,
        "0115": 112, "0116": 114, "0117": 118, "0118": 115, "0119": 116, "0120": 117,
        "0121": 119, "0122": 121, "0123": 122, "0124": 123, "0125": 124, "0126": 125,
        "0127": 127, "0128": 128, "0129": 129, "0130": 130, "0131": 131, "0132": 133,
        "0133": 134, "0134": 132, "0135": 126, "0136": 135, "0137": 137, "0138": 113,
        "0139": 140, "0140": 141, "0141": 138, "0142": 139, "0143": 142, "0144": 143,
        "0145": 145, "0146": 42, "0147": 146, "0148": 147, "0149": 148, "0150": 149,
        "0151": 222, "0152": 159, "0153": 160, "0154": 150, "0155": 155, "0156": 152,
        "0157": 153, "0158": 156, "0159": 154, "0160": 158, "0161": 157, "0162": 151,
        "0163": 168, "0164": 164, "0165": 170, "0166": 171, "0167": 163, "0168": 165,
        "0169": 166, "0170": 167, "0171": 162, "0172": 169, "0173": 161, "0174": 172,
        "0175": 173, "0176": 174, "0177": 175, "0178": 178, "0179": 177, "0180": 176,
        "0181": 179, "0182": 180, "0183": 183, "0184": 184, "0185": 185, "0186": 186,
        "0187": 187, "0188": 188, "0189": 189, "0190": 190, "0191": 191, "0192": 192,
        "0193": 193, "0194": 200, "0195": 194, "0196": 255, "0197": 195, "0198": 196,
        "0199": 199, "0200": 197, "0201": 198, "0202": 201, "0203": 203, "0204": 204,
        "0205": 205, "0206": 206, "0207": 207, "0208": 202, "0209": 208, "0210": 221,
        "0211": 209, "0212": 397, "0213": 210, "0214": 211, "0215": 212, "0216": 213,
        "0217": 214, "0218": 218, "0219": 313, "0220": 215, "0221": 216, "0222": 217,
        "0223": 219, "0224": 220, "0225": 224, "0226": 223, "0227": 226, "0228": 227,
        "0229": 228, "0230": 229, "0231": 225, "0232": 235, "0233": 230, "0234": 231,
        "0235": 233, "0236": 244, "0237": 236, "0238": 237, "0239": 238, "0240": 240,
        "0241": 241, "0242": 120, "0243": 243, "0244": 232, "0245": 239, "0246": 234,
        "0247": 248, "0248": 245, "0249": 246, "0250": 247, "0251": 249, "0252": 253,
        "0253": 250, "0254": 251, "0255": 252, "0256": 254, "0257": 258, "0258": 256,
        "0259": 257, "0260": 259, "0261": 260, "0262": 242, "0263": 261, "0264": 263,
        "0265": 264, "0266": 265, "0267": 266, "0268": 262, "0269": 267, "0270": 268,
        "0271": 269, "0272": 270, "0273": 274, "0274": 276, "0275": 278, "0276": 279,
        "0277": 280, "0278": 281, "0279": 275, "0280": 277, "0281": 282, "0282": 283,
        "0283": 272, "0284": 271, "0285": 273, "0286": 284, "0287": 51, "0288": 298,
        "0289": 287, "0290": 289, "0291": 290, "0292": 291, "0293": 292, "0294": 294,
        "0295": 295, "0296": 304, "0297": 296, "0298": 293, "0299": 297, "0300": 285,
        "0301": 286, "0302": 288, "0303": 300, "0304": 299, "0305": 301, "0306": 302,
        "0307": 303, "0308": 305, "0309": 306, "0310": 307, "0311": 308, "0312": 101,
        "0313": 102, "0314": 309, "0315": 311, "0316": 144, "0317": 310, "0318": 312,
        "0319": 314, "0320": 315, "0321": 316, "0322": 317, "0323": 318, "0324": 319,
        "0325": 320, "0326": 321, "0327": 322, "0328": 325, "0329": 323, "0330": 324,
        "0331": 326, "0332": 327, "0333": 328, "0334": 331, "0335": 330, "0336": 332,
        "0337": 356, "0338": 334, "0339": 335, "0340": 336, "0341": 337, "0342": 359,
        "0343": 338, "0344": 329, "0345": 333, "0346": 341, "0347": 342, "0348": 343,
        "0349": 344, "0350": 345, "0351": 346, "0352": 339, "0353": 347, "0354": 348,
        "0355": 340, "0356": 349, "0357": 350, "0358": 351, "0359": 352, "0360": 353,
        "0361": 354, "0362": 355, "0363": 357, "0364": 360, "0365": 358, "0366": 361,
        "0367": 363, "0368": 364, "0369": 365, "0370": 366, "0371": 367, "0372": 368,
        "0373": 362, "0374": 369, "0375": 371, "0376": 370, "0377": 373, "0378": 376,
        "0379": 379, "0380": 378, "0381": 380, "0382": 382, "0383": 381, "0384": 383,
        "0385": 384, "0386": 385, "0387": 386, "0388": 387, "0389": 388, "0390": 389,
        "0391": 390, "0392": 391, "0393": 392, "0394": 393, "0395": 394, "0396": 395,
        "0397": 396, "0398": 398, "0399": 399,
    ]

    // MARK: rrIdShape (:2667)

    struct Shape { let shape: String; let n: Double; let label: String; let date: Double? }
    private static let shMonths = ["Farvardin", "Ordibehesht", "Khordad", "Tir", "Mordad", "Shahrivar", "Mehr", "Aban", "Azar", "Dey", "Bahman", "Esfand"]
    private static func re(_ p: String, _ o: NSRegularExpression.Options = []) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: o) }
    private static let dateNo = re(#"^(\d{4})-(\d{2})-(\d{2})[-_]no0*(\d+)$"#)
    private static let yearNo = [re(#"^t(1[234]\d\d)sh-(?:New-folder-[0-9a-f]+-)?0*(\d+)$"#, .caseInsensitive),
                                 re(#"^(?:sal1[234]\d\d-)?sal(1[234]\d\d)[.-]sh0*(\d+)$"#, .caseInsensitive),
                                 re(#"^(1[234]\d\d)-0*(\d+)$"#), re(#"^(1[234]\d\d)-(\d{3,4})-\d{1,2}$"#)]
    private static let shDate = re(#"^(1[234]\d\d)-(\d{1,2})-(\d{1,2})$"#)
    private static let noN = re(#"^no0*(\d+)$"#, .caseInsensitive)
    private static let bareN = re(#"^0*(\d+)$"#)
    private static let yearLike = re(#"^(1[89]|20)\d\d$"#)

    private static func groups(_ r: NSRegularExpression, _ s: String) -> [String]? {
        guard let m = r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } ?? "" }
    }
    private static func num(_ s: String) -> Double { Double(s) ?? 0 }

    static func shape(id: String, label: String) -> Shape? {
        if !label.isEmpty && label != id { return nil }
        if let m = groups(dateNo, id) {
            let d = utc(num(m[1]), num(m[2]) - 1, num(m[3]))
            return Shape(shape: "date-no", n: d + num(m[4]), label: "\(m[1])-\(m[2])-\(m[3]) · No. \(Int(num(m[4])))", date: d)
        }
        if let m = yearNo.lazy.compactMap({ groups($0, id) }).first {
            let y = num(m[1]), k = num(m[2])
            return Shape(shape: "sh-year-no", n: y * 100000 + k, label: "\(Int(y)) · No. \(Int(k))", date: utc(y + 621, 2, 21) + k * 1000)
        }
        if let m = groups(shDate, id), let mo = Int(m[2]), let d = Int(m[3]), (1...12).contains(mo), (1...31).contains(d) {
            let g = gregorian(jdn(Int(m[1])!, mo, d))
            return Shape(shape: "sh-date", n: num(m[1]) * 10000 + Double(mo * 100 + d),
                         label: "\(d) \(shMonths[mo - 1]) \(Int(m[1])!)", date: utc(Double(g.0), Double(g.1 - 1), Double(g.2)))
        }
        if let m = groups(noN, id) { return Shape(shape: "number", n: num(m[1]), label: "No. \(Int(num(m[1])))", date: nil) }
        if let m = groups(bareN, id), groups(yearLike, id) == nil { return Shape(shape: "number", n: num(m[1]), label: id, date: nil) }
        return nil
    }

    // MARK: rrIssueDate (:9332)

    private static let monthDate = re(#"(?:^|[^0-9])(\d{4})-(0[1-9]|1[0-2])(?:-(0[1-9]|[12]\d|3[01]))?(?![0-9])"#)
    private static let solarYear = re(#"(?:^|[^0-9])(1[2-4]\d{2})\s*(?:sh|s\.h\.|هـ ?ش)(?:(?<=[A-Za-z0-9_])(?![A-Za-z0-9_])|(?<![A-Za-z0-9_])(?=[A-Za-z0-9_]))"#, .caseInsensitive)
    private static let monthName = re(#"(?:^|[^a-z])(?:(\d{1,2})[\s_-]+)?(jan|feb|mar|apr|may|mei|jun|jul|aug|agu|sep|oct|okt|nov|dec|des)[a-z]*\.?(?:[\s,_-]+(\d{1,2})(?![0-9]))?[\s,_-]+((?:1[89]|20)\d{2})(?![0-9])"#, .caseInsensitive)
    private static let onlyDigits = re(#"^\d{1,5}$"#)
    private static let issueNumber = re(#"(?:(?:(?<=[A-Za-z0-9_])(?![A-Za-z0-9_])|(?<![A-Za-z0-9_])(?=[A-Za-z0-9_]))nos?\.?|(?:(?<=[A-Za-z0-9_])(?![A-Za-z0-9_])|(?<![A-Za-z0-9_])(?=[A-Za-z0-9_]))issue|(?:(?<=[A-Za-z0-9_])(?![A-Za-z0-9_])|(?<![A-Za-z0-9_])(?=[A-Za-z0-9_]))number|#|_no|-no)\s*0*\d{1,5}"#, .caseInsensitive)
    private static let bareYear = re(#"(?:(?<=[A-Za-z0-9_])(?![A-Za-z0-9_])|(?<![A-Za-z0-9_])(?=[A-Za-z0-9_]))(1[2-9]\d{2}|20\d{2})(?:(?<=[A-Za-z0-9_])(?![A-Za-z0-9_])|(?<![A-Za-z0-9_])(?=[A-Za-z0-9_]))"#)
    private static let months = ["jan": 0, "feb": 1, "mar": 2, "apr": 3, "may": 4, "mei": 4, "jun": 5, "jul": 6,
                                 "aug": 7, "agu": 7, "sep": 8, "oct": 9, "okt": 9, "nov": 10, "dec": 11, "des": 11]
    static let yearLo = 1830.0
    static var yearHi: Double { Double(Calendar(identifier: .gregorian).dateComponents(in: TimeZone(identifier: "UTC")!, from: Date()).year! + 1) }
    private static func jalali(_ y: Double) -> Bool { y >= 1200 && y <= 1500 }

    static func date(id: String, label: String) -> Double? {
        let hay = id + " " + label
        if let m = groups(monthDate, hay) {
            let y = num(m[1]), mo = num(m[2]), d = m[3].isEmpty ? 15 : num(m[3])
            if jalali(y) {
                let g = gregorian(jdn(Int(y), Int(mo), Int(d)))
                return utc(Double(g.0), Double(g.1 - 1), Double(g.2))
            }
            if y >= yearLo && y <= yearHi { return utc(y, mo - 1, d) }
        }
        if let m = groups(solarYear, hay) { return utc(num(m[1]) + 621, 6, 1) }
        if let m = groups(monthName, hay), let mo = months[m[2].lowercased()] {
            let y = num(m[4]), day = num(!m[3].isEmpty ? m[3] : !m[1].isEmpty ? m[1] : "15")
            if y >= yearLo && y <= yearHi && day >= 1 && day <= 31 { return utc(y, Double(mo), day) }
        }
        let trim = { (s: String) in s.trimmingCharacters(in: .whitespacesAndNewlines) }
        let bare = (groups(onlyDigits, trim(id)) != nil ? "" : id + " ") + (groups(onlyDigits, trim(label)) != nil ? "" : label)
        let cleaned = issueNumber.stringByReplacingMatches(in: bare, range: NSRange(bare.startIndex..., in: bare), withTemplate: " ")
        guard let m = groups(bareYear, cleaned) else { return nil }
        let y = num(m[1])
        if jalali(y) { return utc(y + 621, 6, 1) }
        return y >= yearLo && y <= yearHi ? utc(y, 6, 1) : nil
    }

    // MARK: Calendars (:9297)

    /// Date.UTC(y, m0, d) in milliseconds; a day past the month's end rolls over, as in JavaScript.
    static func utc(_ y: Double, _ m0: Double, _ d: Double) -> Double {
        let yy = Int(y) + Int(m0) / 12, mm = Int(m0) % 12 + 1
        let a = (14 - mm) / 12, yr = yy + 4800 - a, mo = mm + 12 * a - 3
        let jdnFirst = 1 + (153 * mo + 2) / 5 + 365 * yr + yr / 4 - yr / 100 + yr / 400 - 32045
        return Double(jdnFirst - 2440588 + Int(d) - 1) * 86_400_000
    }
    static func jdn(_ jy: Int, _ jm: Int, _ jd: Int) -> Int {
        let epbase = jy - (jy >= 0 ? 474 : 473), epyear = 474 + epbase % 2820
        return jd + (jm <= 7 ? (jm - 1) * 31 : (jm - 1) * 30 + 6) + (epyear * 682 - 110) / 2816 + (epyear - 1) * 365
            + epbase / 2820 * 1029983 + 1948320
    }
    static func gregorian(_ jdn: Int) -> (Int, Int, Int) {
        let j = jdn + 32044, g = j / 146097, dg = j % 146097
        let c = (dg / 36524 + 1) * 3 / 4, dc = dg - c * 36524
        let b = dc / 1461, db = dc % 1461
        let a = (db / 365 + 1) * 3 / 4, da = db - a * 365
        let y = g * 400 + c * 100 + b * 4 + a, m = (da * 5 + 308) / 153 - 2, d = da - (m + 4) * 153 / 5 + 122
        return (y - 4800 + (m + 2) / 12, (m + 2) % 12 + 1, d + 1)
    }
}

// MARK: - Where a page lives

enum RRPath {
    /// The DHEINK issue actually carries the same id as its collection (RR_SELF_ID_ISSUE).
    static func issueID(_ id: String, slug: String) -> String {
        id == slug && slug != "dheink" ? "" : id
    }

    /// Four-digit page ids: the University of Pennsylvania consignment was ingested with `-p0001` (:335).
    static let pad4: Set<String> = [
        "naujawano-mein-jinsi-khauf-aur-iska-tadaruk-karwan-e-adab-pu",
        "urdu-afsane-mein-jins-ki-riwayat-poorab-academy",
    ]

    /// Collections whose objects sit under another folder (RR_STORAGE_FOLDER :1070). An endpoint is where a file IS.
    static let storageFolder: [String: String] = {
        var map: [String: String] = [:]
        for slug in ["akhbar-e-jahan", "chitrali", "devta", "dhanak", "family", "film-asia", "hum-nashin",
                     "international-film", "mujahid", "palak", "roman", "rubi", "sadiyon-ka-beta", "shama",
                     "shatir", "shikari", "show-business", "starlight", "tiger", "tv-times", "ujala", "waheed-murad"] {
            map["oak-" + slug] = "oak-digests"
        }
        map["shama-delhi"] = "shama-periodical"
        map["oak-shama-delhi"] = "oak-digests"
        map["tehran-international-film-festival-1975"] = "cinema-star-4th-edition-tehran-international-film-festival-december-4-1975"
        map["al-fukaha-hilal"] = "nawadir-hilal"
        map["molla-nasredin-tabriz"] = "molla-nasredin"
        return map
    }()

    /// Titles whose first page is not their cover (RR_COVER_PAGE :1459). The scans are untouched; this picks the card's page.
    static let coverPages: [String: Int] = [
        "badee-jantri-kanpur-1899": 2, "badee-jantri-kanpur-1904": 4, "khursheed-e-aalam-jantri-1936": 2,
        "mashhoor-e-aalam-jantri-1923": 3, "taqweem-e-yak-sad-wa-do-sala": 2,
        "tilism-e-hoshruba": 2, "deewan-rekhti": 2,
        "dewaan-e-jan-sahib": 6, "tarikh-i-rikhti": 5, "tazkirah-rekhti": 2,
        "ajaib-al-makhluqat-qazvini": 2,
        "asrar-i-qasimi-matn-kamil": 2, "naqsh-i-sulaymani-kamil": 2,
        "tilism-i-iskandar-1": 3, "majmua-khatti-66": 3, "mujarrabat-al-dayrabi": 5,
        "ziya-al-absar": 2,
        "peykar": 2, "majmua-aqlam-ghariba": 2, "dorushayi-az-maktab-eslam": 2,
        "forugh-e-elm": 2, "maaref": 2, "peyk-e-cinema": 2,
        "moslemin": 4, "majmua-tilism-iskandar": 5, "jami-al-daawat-kabir": 6, "khawass-al-hayawan": 4,
    ]

    private static func pad(_ slug: String, _ page: Int, extra: Set<String>) -> String {
        let width = (pad4.contains(slug) || extra.contains(slug)) ? 4 : 3
        let text = String(page)
        return String(repeating: "0", count: max(0, width - text.count)) + text
    }

    /// issueEp (:1095): `<folder>/<stem>-pNNN`. `extra` holds the slugs a four-digit retry has proved.
    static func endpoint(_ issue: RRIssue, page: Int, extra: Set<String> = []) -> String {
        let slug = issue.slug
        // Later issues in a refiled collection may use their own folder.
        if let folder = storageFolder[slug], issue.id == folder || issue.id.hasPrefix(folder + "-") {
            return "\(folder)/\(issue.id)-p\(pad(slug, page, extra: extra))"
        }
        let id = issueID(issue.id, slug: slug)
        let stem = id.isEmpty ? "\(slug)-p\(pad(slug, page, extra: extra))" : "\(slug)-\(id)-p\(pad(slug, page, extra: extra))"
        return "\(slug)/\(stem)"
    }

    /// signedUrl()'s retry (:126): a three-digit page that is not found may be a four-digit object.
    static func fourDigitTwin(of endpoint: String) -> (slug: String, path: String)? {
        guard let slash = endpoint.firstIndex(of: "/") else { return nil }
        let slug = String(endpoint[..<slash])
        let leaf = endpoint[endpoint.index(after: slash)...]
        guard !pad4.contains(slug), leaf.count > 4 else { return nil }
        let digits = leaf.suffix(3)
        let stem = leaf.dropLast(3)
        guard digits.allSatisfy(\.isNumber), stem.hasSuffix("-p") else { return nil }
        return (slug, "\(slug)/\(stem)0\(digits)")
    }

    /// The stem every page of an issue shares: its page-1 endpoint without the `-p001` (rrLoadPageMap :3458).
    static func issuePrefix(_ issue: RRIssue, extra: Set<String> = []) -> String {
        let first = endpoint(issue, page: 1, extra: extra)
        guard let range = first.range(of: #"-p0*1$"#, options: .regularExpression) else { return first }
        return String(first[..<range.lowerBound])
    }

    /// The first page the card of a title shows: its declared cover page for the first issue, else page 1.
    static func coverEndpoint(_ title: RRTitle, extra: Set<String> = []) -> String? {
        guard let first = title.issues.first else { return nil }
        return endpoint(first, page: title.coverPage, extra: extra)
    }

    /// An issue's own cover in the title view: the title's cover page for the first issue, page 1 for the rest (:6676).
    static func issueCoverEndpoint(_ title: RRTitle, _ issue: RRIssue, extra: Set<String> = []) -> String {
        endpoint(issue, page: issue.index == 0 ? title.coverPage : 1, extra: extra)
    }

    /// A page past the free preview, to ask what an anonymous visitor may read: three, or one past a declared
    /// cover. `skipping` asks for a later page, for the title whose page 3 is not on the shelf (a page taken
    /// off it answers 404 before any gate is consulted). A title with no issue long enough has none, and its
    /// access line is left out rather than guessed.
    static func probeEndpoint(_ title: RRTitle, skipping: Int = 0, extra: Set<String> = []) -> String? {
        let page = max(title.coverPage, 2) + 1 + skipping
        guard let issue = title.issues.first(where: { $0.pages >= page }) else { return nil }
        return endpoint(issue, page: page, extra: extra)
    }
}

// MARK: - The page server's answers

/// What reading-room-page said about one page. The function is the gate: its status and body are
/// the decision, and nothing here second-guesses them (supabase/functions/reading-room-page/index.ts, decide()).
struct RRPageAnswer: Equatable, Sendable {
    let status: Int
    let url: URL?
    let gated: Bool
    let accountRequired: Bool
    let rightsPending: Bool
    let outsideScope: Bool
    let annualRequired: Bool
    let closed: Bool
    /// Seconds the signed URL lives, as the server set it: shorter near a reading window's close.
    let ttl: Int?

    /// How long this answer may be reused before the server is asked again: an allowed page for
    /// eight minutes or its own URL's life less ten seconds, whichever is shorter; a rights hold for
    /// eight minutes; a gate for one minute, so a pass bought elsewhere opens the page soon. Any
    /// other answer (a fault, a rate limit, a missing page) is not reused at all.
    /// How long a page this answer allowed may stay on screen before the reader asks again. Unlike
    /// `reuseFor` it is never nil for an allowed page: a grant of ten seconds or less is not reused,
    /// and is still rechecked, at half its life.
    var renewAfter: TimeInterval {
        let life = TimeInterval(ttl ?? 480)
        // The floor only stops a zero or negative life asking in a tight loop; it must stay under
        // half of a one-second grant, or that grant is rechecked only once it has run out.
        return life > 10 ? min(480, life - 10) : max(0.25, life / 2)
    }

    var reuseFor: TimeInterval? {
        switch status {
        case 200:
            let life = min(480, ttl.map { TimeInterval($0 - 10) } ?? 480)
            return life > 0 ? life : nil
        case 451: return 480
        case 401, 403: return 60
        default: return nil
        }
    }

    /// A signed URL must name Supabase storage on the project's own host; any other address is not an answer.
    static func isProjectURL(_ url: URL) -> Bool {
        // The project's own host, whichever way it is reached: a signed address names the project, and
        // SupabaseRoute moves it onto the proxy when that is the way in.
        url.scheme == "https" && url.host == SupabaseRoute.host
    }

    init(status: Int, object: [String: Any]) {
        self.status = status
        if let text = object["url"] as? String, let url = URL(string: text), Self.isProjectURL(url) {
            self.url = url
        } else {
            url = nil
        }
        gated = object["gated"] as? Bool ?? false
        accountRequired = object["accountRequired"] as? Bool ?? false
        rightsPending = object["rightsPending"] as? Bool ?? false
        outsideScope = object["outsideScope"] as? Bool ?? false
        annualRequired = object["annualRequired"] as? Bool ?? false
        closed = (object["error"] as? String) == "reading_room_closed"
        ttl = object["ttl"] as? Int
    }

    /// A single-path answer: the HTTP status and the body.
    static func parse(status: Int, body: Data) -> RRPageAnswer {
        RRPageAnswer(status: status, object: (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:])
    }

    /// A batch answer: one entry per path, each with its own status (`{"results": {path: {status, ...}}}`).
    static func parseBatch(_ body: Data) -> [String: RRPageAnswer] {
        guard let root = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let results = root["results"] as? [String: Any] else { return [:] }
        var out: [String: RRPageAnswer] = [:]
        for (path, value) in results {
            guard let entry = value as? [String: Any], let status = entry["status"] as? Int else { continue }
            out[path] = RRPageAnswer(status: status, object: entry)
        }
        return out
    }
}

/// How a title is offered to an anonymous visitor (magCard :2385-2416).
enum RRAccess: Equatable, Sendable {
    case open
    case accountOpen
    case members
    case rightsPending

    /// The access line on a card, in the shelf's own words.
    var tag: String {
        switch self {
        case .open: return "Free \u{2014} read in full"
        case .accountOpen: return "Free \u{2014} sign in to read"
        case .members: return "Members"
        case .rightsPending: return "Rights pending"
        }
    }

    /// The anonymous answer for a page past the preview. Nil where the function gave no verdict (a page
    /// that does not exist, a fault): no line is better than a guessed one.
    static func classify(_ answer: RRPageAnswer?) -> RRAccess? {
        guard let answer else { return nil }
        switch answer.status {
        // A 200 with no usable page address is not "free to read": the reader would call it unavailable (2026-12-11).
        case 200: return answer.url == nil ? nil : .open
        case 451: return .rightsPending
        case 401: return answer.accountRequired ? .accountOpen : .members
        case 403: return .members
        default: return nil
        }
    }
}

/// What the reader does with one page's answer.
enum RRPageOutcome: Equatable, Sendable {
    case page(URL)
    /// A free title that wants an account (401 with accountRequired).
    case signIn
    /// A paid title, and the viewer does not hold the pass (401 or 403, gated).
    case members
    /// Rights pending: the site returns 451 and shows no page.
    case rights
    /// A residency reading window is closed.
    case closed
    /// The scan is not in the archive (404).
    case missing
    /// A fault on the server's side, worth a second try.
    case unavailable

    static func decide(_ answer: RRPageAnswer) -> RRPageOutcome {
        if answer.status == 451 || answer.rightsPending { return .rights }
        if answer.status == 200, let url = answer.url { return .page(url) }
        if answer.status == 401 && answer.accountRequired { return .signIn }
        if answer.closed { return .closed }
        if answer.status == 401 || answer.status == 403 || answer.gated { return .members }
        if answer.status == 404 { return .missing }
        return .unavailable
    }
}

// MARK: - Requests

/// Which held covers to let go so the decoded pictures fit `budget`, oldest first. A cover on
/// screen is never let go, so a long scroll cannot blank the row the viewer is looking at.
enum RRCoverBudget {
    /// `held` is oldest first; the answer is indexes into it.
    static func letGo(_ held: [(bytes: Int, onScreen: Bool)], budget: Int) -> [Int] {
        var total = held.reduce(0) { $0 + $1.bytes }
        var drop: [Int] = []
        for (index, item) in held.enumerated() where total > budget && !item.onScreen {
            total -= item.bytes
            drop.append(index)
        }
        return drop
    }
}

enum RRAPI {
    static var pageFunction: URL { KJConfig.supabase.appendingPathComponent("functions/v1/reading-room-page") }
    static let feedPage = 1000

    private static func request(_ pathAndQuery: String, method: String = "GET", token: String? = nil, body: Data? = nil) -> URLRequest {
        var request = URLRequest(url: SupabaseRoute.url(pathAndQuery)!)
        request.httpMethod = method
        request.httpBody = body
        request.setValue(KJConfig.anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(token ?? KJConfig.anonKey)", forHTTPHeaderField: "Authorization")
        request.setValue(KJConfig.userAgent, forHTTPHeaderField: "User-Agent")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        return request
    }

    /// One page of the shelf feed, ordered by collection_slug. The order is what makes paging correct,
    /// and a feed of exactly `feedPage` rows has not ended (FLAG-026, :1851-1946).
    static func catalogueRequest(offset: Int) -> URLRequest {
        request("/rest/v1/rpc/reading_room_catalogue?order=collection_slug.asc&limit=\(feedPage)&offset=\(offset)",
                method: "POST", body: Data("{}".utf8))
    }

    /// The collections held back for rights: cover only, every other page 451 (rrLoadRightsPending :1655).
    static func rightsRequest() -> URLRequest {
        request("/rest/v1/digital_archive_collections?select=collection_slug&rights_pending=eq.true&order=collection_slug.asc")
    }

    /// Custodian lines, as the title view's Provenance control reads them (rrLoadProvenance :1608).
    static func provenanceRequest(offset: Int) -> URLRequest {
        request("/rest/v1/digital_archive_collections?select=collection_slug,provenance_source,source_upstream,collection_tags"
                + "&or=(provenance_source.not.is.null,source_upstream.not.is.null,collection_tags.not.is.null)"
                + "&order=collection_slug.asc&limit=\(feedPage)&offset=\(offset)")
    }

    /// The live page numbers of an issue (rr_issue_pages, :3461): numbers only, hide and visibility applied by the database.
    static func pageNumbersRequest(prefix: String) -> URLRequest {
        let body = (try? JSONSerialization.data(withJSONObject: ["prefix": prefix])) ?? Data("{}".utf8)
        return request("/rest/v1/rpc/rr_issue_pages", method: "POST", body: body)
    }

    /// The pages of a collection that carry a content warning: the rows the site's reader reads (:7822),
    /// narrowed to the one state that warns (public_warning), visible pages only.
    static func sensitiveRequest(collection: String) -> URLRequest {
        request("/rest/v1/digital_archive?select=resource_endpoint,sensitive_flags"
                + "&collection_slug=eq.\(KJURL.encodeQueryValue(collection))&hide=eq.false&visibility_state=eq.public_warning")
    }

    /// One page: the viewer's token when signed in, the public key otherwise (:101-112).
    static func pageRequest(path: String, size: String, accessToken: String?) -> URLRequest {
        let body = (try? JSONSerialization.data(withJSONObject: ["path": path, "size": size])) ?? Data("{}".utf8)
        return pageCall(body: body, token: accessToken)
    }

    /// Up to 64 pages in one call, each answered on its own (the batch form, v37).
    static let batchLimit = 64
    static func batchRequest(paths: [String], size: String, accessToken: String?) -> URLRequest {
        let body = (try? JSONSerialization.data(withJSONObject: ["paths": Array(paths.prefix(batchLimit)), "size": size])) ?? Data("{}".utf8)
        return pageCall(body: body, token: accessToken)
    }

    private static func pageCall(body: Data, token: String?) -> URLRequest {
        var call = request("/functions/v1/reading-room-page", method: "POST", token: token, body: body)
        call.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return call
    }

    static func pageNumbers(from data: Data) -> [Int]? {
        try? JSONDecoder().decode([Int].self, from: data)
    }

    static func titles(fromFeed data: Data) -> [RRCollection]? {
        (try? JSONDecoder().decode([RRLossy<RRCollection>].self, from: data))?.compactMap(\.value)
    }

    static func slugs(fromRights data: Data) -> Set<String>? {
        struct Row: Decodable { let collection_slug: String }
        return (try? JSONDecoder().decode([RRLossy<Row>].self, from: data)).map { Set($0.compactMap { $0.value?.collection_slug }) }
    }
}

// MARK: - Provenance

struct RRProvenanceRow: Decodable, Equatable, Sendable {
    let collection_slug: String
    let provenance_source: String?
    let source_upstream: String?
    var collection_tags: [String]? = nil
}

/// The order of titles on a shelf, as the site ranks both shelves (owner, 2026-09-17: "the most
/// rare and khajistan scanned items should be on top", "the stamped ones always in bottom of the
/// lists"; reading-room-app.js rrRankKey :3104): tagged `rare` by the owner, then digitised by
/// Khajistan, then the rest, then a card whose cover is a library's stamp, slip or a blank board.
/// Each run keeps the order it had.
enum RRRank {
    /// RR_STAMPED (:1586), the site's hand-kept list.
    static let stamped: Set<String> = [
        "dar-al-islam", "dar-al-salam", "moslemin", "peykar",
        "majmua-tilism-iskandar", "majmua-aqlam-ghariba",
        "asrar-i-qasimi-khatti", "niru-ye-havayi-artesh-shahanshahi",
        "kandahar-majalla", "al-jihad-peshawar", "subh-i-ummid",
        "tilism-e-hoshruba",
        "majma-al-daawat-121", "majma-al-daawat-129", "hamidiye-1059", "jami-al-daawat-kabir",
        "dorushayi-az-maktab-eslam", "forugh-e-elm", "maaref", "peyk-e-cinema",
        "raml-awfaq-ghariba", "raml-khatti", "masjed-e-azam", "khawass-al-hayawan", "sharh-dua-qaritha",
    ]

    /// 0 rare, 1 Khajistan scan, 2 the rest, 3 stamped. Stamped is the card's own slug, and
    /// outranks everything; rare and Khajistan are the best of the title's members.
    static func key(_ title: RRTitle, provenance: [String: RRProvenanceRow]) -> Int {
        if stamped.contains(title.slug) { return 3 }
        let rows = (title.memberSlugs.isEmpty ? [title.slug] : title.memberSlugs).compactMap { provenance[$0] }
        if rows.contains(where: { ($0.collection_tags ?? []).contains { $0.lowercased() == "rare" } }) { return 0 }
        if rows.contains(where: RRProvenance.isKhajistanScan) { return 1 }
        return 2
    }

    static func ranked(_ titles: [RRTitle], provenance: [String: RRProvenanceRow]) -> [RRTitle] {
        titles.enumerated()
            .sorted { (key($0.element, provenance: provenance), $0.offset) < (key($1.element, provenance: provenance), $1.offset) }
            .map(\.element)
    }

    static func ranked(_ tabs: [RRTab], provenance: [String: RRProvenanceRow]) -> [RRTab] {
        tabs.map { tab in
            RRTab(id: tab.id, name: tab.name, native: tab.native, depth: tab.depth,
                  rows: tab.rows.map { RRRow(id: $0.id, name: $0.name, titles: ranked($0.titles, provenance: provenance)) })
        }
    }
}

enum RRProvenance {
    static func rows(from data: Data) -> [RRProvenanceRow]? {
        (try? JSONDecoder().decode([RRLossy<RRProvenanceRow>].self, from: data))?.compactMap(\.value)
    }

    /// rrIsKhajistanScan (:1605): digitised by Khajistan. A title received from upstream is not.
    static func isKhajistanScan(_ row: RRProvenanceRow) -> Bool {
        (row.source_upstream ?? "").isEmpty && (row.provenance_source ?? "").range(of: "khajistan", options: .caseInsensitive) != nil
    }
}

// MARK: - Page numbers

enum RRPageMap {
    /// What the display positions of an issue stand for. A feed of live page numbers that is exactly 1...N
    /// changes nothing; any other (a page taken off the shelf leaves a hole) makes position i show stored
    /// page nums[i-1], and the issue's page count becomes the count of live pages (rrLoadPageMap :3455).
    static func resolve(_ numbers: [Int]?, declared: Int) -> (pages: Int, map: [Int]?) {
        guard let numbers, !numbers.isEmpty else { return (declared, nil) }
        if numbers.count == declared && numbers.last == numbers.count { return (declared, nil) }
        return (numbers.count, numbers)
    }

    static func stored(_ position: Int, map: [Int]?) -> Int {
        guard let map, !map.isEmpty else { return position }
        return map[min(max(1, position), map.count) - 1]
    }
}

// MARK: - A content warning

enum RRSensitive {
    private static let labels: [String: String] = [
        "blood": "blood", "dead_body": "a dead body", "war_casualty": "war casualties",
        "graphic_violence": "graphic violence", "possible_violence": "possible violence",
        "injury": "injury", "humiliation": "humiliation", "hate_symbol": "a hate symbol",
        "nudity": "nudity", "minor": "a minor", "child": "a child", "weapon": "a weapon",
    ]

    private struct Row: Decodable {
        let resource_endpoint: String
        let sensitive_flags: [String]?
    }

    /// The warned pages of a collection: endpoint to flags. A page with no flags is not warned (:7843).
    static func flags(from data: Data) -> [String: [String]] {
        var out: [String: [String]] = [:]
        for row in ((try? JSONDecoder().decode([RRLossy<Row>].self, from: data)) ?? []).compactMap(\.value) {
            let flags = (row.sensitive_flags ?? []).filter { !$0.isEmpty }
            if !flags.isEmpty { out[row.resource_endpoint] = flags }
        }
        return out
    }

    /// rrSensPhrase (:7851): plain, factual, in the order given, each named once.
    static func phrase(_ flags: [String]) -> String {
        var seen = Set<String>()
        var named: [String] = []
        for flag in flags {
            let text = labels[flag] ?? flag.replacingOccurrences(of: "_", with: " ")
            if seen.insert(text).inserted { named.append(text) }
        }
        if named.isEmpty { return "material some readers will not want to see unannounced" }
        if named.count == 1 { return named[0] }
        return named.dropLast().joined(separator: ", ") + " and " + named[named.count - 1]
    }

    static func sentence(_ flags: [String]) -> String { "This page shows \(phrase(flags))." }
}

// MARK: - Shelves

struct RRModuleDef: Decodable, Equatable, Sendable {
    let key: String
    let name: String
    let native: String?
}

struct RRShelfDef: Decodable, Equatable, Sendable {
    let key: String
    let name: String
}

/// data/rr-modules.json: the language a collection is filed under and the shelf inside it. Assignment
/// only; every count is totalled from the titles.
struct RRModuleIndex: Decodable, Equatable, Sendable {
    struct Assignment: Decodable, Equatable, Sendable {
        let module: String?
        let shelf: String?
    }

    let modules: [RRModuleDef]
    let shelves: [RRShelfDef]
    let assign: [String: Assignment]

    static func parse(_ data: Data) -> RRModuleIndex? {
        guard let index = try? JSONDecoder().decode(RRModuleIndex.self, from: data), !index.modules.isEmpty else { return nil }
        return index
    }
}

struct RRRow: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let titles: [RRTitle]
}

struct RRTab: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let native: String?
    /// "N titles · M issues · P pages · K cover-only, pending rights" (rrDepthLine :2576).
    let depth: String
    let rows: [RRRow]
}

enum RRShelves {
    /// A title with no module is Unfiled (RR_UNFILED :2503).
    static let unfiledKey = "unfiled"

    static func isRights(_ title: RRTitle, rights: Set<String>) -> Bool { rights.contains(title.slug) }

    /// The room's own three figures, rights-held titles left out of them and named beside (:2576).
    static func depthLine(_ titles: [RRTitle], rights: Set<String>) -> String {
        let held = titles.filter { isRights($0, rights: rights) }
        let readable = titles.filter { !isRights($0, rights: rights) }
        let issues = readable.reduce(0) { $0 + $1.issues.count }
        let pages = readable.reduce(0) { $0 + $1.pageTotal }
        var parts = ["\(readable.count.formatted()) title\(readable.count == 1 ? "" : "s")",
                     "\(issues.formatted()) issue\(issues == 1 ? "" : "s")"]
        if pages > 0 { parts.append("\(pages.formatted()) pages") }
        var line = parts.joined(separator: " \u{00B7} ")
        if !held.isEmpty { line += " \u{00B7} \(held.count.formatted()) cover-only, pending rights" }
        return line
    }

    /// renderModuleIndex (:2622): a tab per language that holds titles, a row per shelf in the index's own
    /// order (the romance shelf is not offered, as on the site), Unfiled last. Without the index the room
    /// is one tab of every title, in a row per region.
    static func tabs(titles: [RRTitle], index: RRModuleIndex?, rights: Set<String>) -> [RRTab] {
        guard let index else {
            let all = [RRTab(id: "all", name: "All titles", native: nil, depth: depthLine(titles, rights: rights),
                             rows: regionRows(titles))]
            return titles.isEmpty ? [] : all
        }
        let shelfOrder = index.shelves.map(\.key) + [unfiledKey]
        let shelfName = { (key: String) -> String in
            if key == unfiledKey { return "Unfiled" }
            if let def = index.shelves.first(where: { $0.key == key }) { return def.name }
            return key.split(whereSeparator: { "-_".contains($0) }).map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
        }
        var tabs: [RRTab] = []
        for module in index.modules {
            // The romance shelf is not offered, so its titles are not counted or tabbed either (2026-12-11).
            let own = titles.filter { index.assign[$0.slug]?.module == module.key && index.assign[$0.slug]?.shelf != "romance" }
            guard !own.isEmpty else { continue }
            tabs.append(RRTab(id: module.key, name: module.name, native: module.native,
                              depth: depthLine(own, rights: rights),
                              rows: shelfRows(own, index: index, order: shelfOrder, name: shelfName)))
        }
        let known = Set(index.modules.map(\.key))
        let loose = titles.filter { title in
            guard let module = index.assign[title.slug]?.module else { return true }
            return !known.contains(module)
        }
        if !loose.isEmpty {
            tabs.append(RRTab(id: unfiledKey, name: "Unfiled", native: nil, depth: depthLine(loose, rights: rights),
                              rows: [RRRow(id: unfiledKey, name: "Unfiled", titles: loose)]))
        }
        return tabs
    }

    private static func shelfRows(_ titles: [RRTitle], index: RRModuleIndex, order: [String], name: (String) -> String) -> [RRRow] {
        var byShelf: [String: [RRTitle]] = [:]
        var firstSeen: [String] = []
        for title in titles {
            let key = index.assign[title.slug]?.shelf ?? unfiledKey
            if byShelf[key] == nil { firstSeen.append(key) }
            byShelf[key, default: []].append(title)
        }
        let position = { (key: String) -> Int in (order.firstIndex(of: key).map { $0 + 1 }) ?? 99 }
        return firstSeen.filter { $0 != "romance" }
            .enumerated().sorted { a, b in
                let pa = position(a.element), pb = position(b.element)
                return pa == pb ? a.offset < b.offset : pa < pb
            }
            .map { RRRow(id: $0.element, name: name($0.element), titles: byShelf[$0.element] ?? []) }
    }

    private static func regionRows(_ titles: [RRTitle]) -> [RRRow] {
        var byRegion: [String: [RRTitle]] = [:]
        for title in titles { byRegion[RRRegions.umbrella[title.region] ?? "other", default: []].append(title) }
        return (RRRegions.order + ["other"]).compactMap { key in
            guard let list = byRegion[key], !list.isEmpty else { return nil }
            return RRRow(id: key, name: RRRegions.display[key] ?? "Other", titles: list)
        }
    }
}

// MARK: - Reading direction

/// Which way an issue's pages run (rrRtlFor in reading-room-app.js). The region decides for a
/// title, and an issue named in `byIssue` overrides it, because one title can hold issues that run
/// both ways (Molla Nasredin: a Latin-script reprint, and three volumes photographed from the
/// Arabic-script originals).
enum RRDirection {
    static let rightToLeftRegions: Set<String> = [
        "arabia", "british-india", "egypt", "indus", "iran", "khorasan", "levant", "mesopotamia", "persia",
    ]

    /// The title's default (left to right when `ltr`) and the issue slugs that run the other way.
    static let byIssue: [String: (ltr: Bool, except: Set<String>)] = [
        "molla-nasraddin": (true, [
            "molla-nasraddin-3-molla-nasredin-1906-1-39",
            "molla-nasraddin-3-molla-nasredin-1907-1-49",
            "molla-nasraddin-3-molla-nasredin-1908-1-52",
        ]),
    ]

    static func isRightToLeft(_ title: RRTitle, _ issue: RRIssue?) -> Bool {
        let issueSlug = issue?.slug ?? ""
        if let key = byIssue.keys.sorted().first(where: { title.slug == $0 || title.slug.hasPrefix($0 + "-") || issueSlug.hasPrefix($0 + "-") }),
           let rule = byIssue[key] {
            return rule.ltr == rule.except.contains(issueSlug)
        }
        return rightToLeftRegions.contains(title.region)
    }
}

// MARK: - The site's own words

enum RRWords {
    static let heading = "Reading Room"
    static let lede = "Magazines, books and printed matter from the Middle World, page by page."

    /// The gate the site draws for a paid title (:8180): the preview read, what the issue runs to, who can open it.
    /// The gate on a members' title. Membership is not sold on the TV (owner, 2026-10-06: "dont
    /// allow people to get reading room subscription on the apple tv app, make them go to our site
    /// for that"): the gate names the address once, in its sentence, and no price is
    /// quoted here. There is no code to scan: the QR codes came out on 2026-10-06.
    static func membersGate(titleName: String, issueLabel: String, pages: Int) -> (heading: String, text: String) {
        let issue = (issueLabel.isEmpty || issueLabel.lowercased().hasPrefix("unknown")) ? "" : " (\(issueLabel))"
        return ("Membership required",
                "You've read the free preview \u{2014} the first 2 pages of \u{201C}\(titleName)\u{201D}\(issue). The full issue runs \(pages) pages and is open to members. "
                + "Membership is taken on khajistan.com.")
    }

    /// The gate for a free title that wants an account (:8170).
    static func accountGate(titleName: String, issueLabel: String, pages: Int) -> (heading: String, text: String) {
        let issue = (issueLabel.isEmpty || issueLabel.lowercased().hasPrefix("unknown")) ? "" : " (\(issueLabel))"
        return ("Free to read \u{2014} sign in to continue",
                "You've seen the cover of \u{201C}\(titleName)\u{201D}\(issue). All \(pages) pages are free \u{2014} a Khajistan account is all it takes. No Pass, no payment.")
    }

    static let signInDoor = "Sign in \u{2014} free"

    static let residencyHeading = "Residency reading hours"
    static let residencyText = "Full Reading Room access is included from 9 am to 8 pm New York time each day during your residency. Free previews remain available. Reading only; downloads are unavailable."

    /// A page the server cannot find (:8236): said only where the reader is entitled to it.
    static func missingPage(_ page: Int) -> String { "Page \(page) unavailable \u{2014} not yet in the archive" }

    /// The banner on a rights-held title (:6650-6665).
    static let rightsHeading = "Preserved \u{00B7} not published"
    static func rightsBody(issueCount: Int, khajistanScanned: Bool) -> String {
        let issues = issueCount > 1 ? "all \(issueCount) issues" : "the one issue"
        let held = khajistanScanned
            ? "Khajistan has digitised and preserved \(issues) of this title."
            : "\(issues.prefix(1).uppercased() + issues.dropFirst()) of this title \(issueCount > 1 ? "are" : "is") preserved."
        return held + " Covers are shown for identification; the pages are not available to read \u{2014} including to members \u{2014} until rights for this material are cleared."
    }
    static let researchersAsk = "Researchers may request supervised access"

    /// The line under a rights-held title's name: "N issues · M pages preserved, cover only" (:6624).
    static func depth(issues: Int, pages: Int, held: Bool) -> String {
        var line = "\(issues.formatted()) issue\(issues == 1 ? "" : "s")"
        if pages > 0 { line += " \u{00B7} \(pages.formatted()) pages" }
        return line + (held ? " preserved, cover only" : "")
    }
}

// MARK: - The site's addresses

enum RRSite {
    static func modulesURL(origin: URL) -> URL {
        origin.appendingPathComponent("data/rr-modules.json")
    }
}

/// Page scans kept on disk: unreadable until the device is first unlocked after a restart, and
/// never in a backup. RRPageDisk (Services/ReadingStore.swift) writes through this.
enum RRPrivateFiles {
    static let writeOptions: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]

    /// Makes `folder` and marks it excluded from backup, so nothing written inside is backed up.
    @discardableResult
    static func prepare(_ folder: URL) -> URL {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var marked = folder
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try? marked.setResourceValues(values)
        return folder
    }

    /// Writes with `writeOptions`; if the system purged the folder while the app ran, makes and
    /// marks it again and writes once more.
    static func write(_ data: Data, to file: URL) {
        if (try? data.write(to: file, options: writeOptions)) != nil { return }
        prepare(file.deletingLastPathComponent())
        try? data.write(to: file, options: writeOptions)
    }
}

/// A shelf load belongs to one preview credential context. Returning to an earlier password
/// still creates a new generation, so an older request cannot publish into a newer shelf.
struct RRShelfLoadContext {
    private(set) var generation = 0
    private var credential: String??

    var isInitialized: Bool { credential != nil }

    mutating func invalidate(_ value: String?) {
        credential = .some(value)
        generation += 1
    }

    mutating func update(_ value: String?) -> Bool {
        guard credential != .some(value) else { return false }
        invalidate(value)
        return true
    }

    func accepts(_ ticket: Int, credential value: String?) -> Bool {
        generation == ticket && credential == .some(value)
    }
}
