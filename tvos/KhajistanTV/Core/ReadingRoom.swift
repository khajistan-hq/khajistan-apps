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

    /// What names the issue wherever the catalogue puts it in its title.
    var ref: String { slug + "|" + id }
    var key: String { "\(ref)|\(index)" }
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

    /// The issue a place kept on the device names, by `RRIssue.ref`, wherever the catalogue has
    /// moved it. Several can share one (an issue ingested whole has no id): then the position, and
    /// the label where one was kept, must both agree. One that cannot be told apart is no issue,
    /// never its neighbour (2026-12-11).
    func issue(ref: String, at index: Int, label: String? = nil) -> RRIssue? {
        let same = issues.filter { $0.ref == ref }
        guard same.count > 1 else { return same.first }
        let exact = same.filter { $0.index == index && (label == nil || $0.label == label) }
        return exact.count == 1 ? exact.first : nil
    }

    /// The same, from a kept `RRIssue.key`.
    func issue(key: String, label: String? = nil) -> RRIssue? {
        guard let cut = key.lastIndex(of: "|"), let index = Int(key[key.index(after: cut)...]) else { return nil }
        return issue(ref: String(key[..<cut]), at: index, label: label)
    }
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
        let name = prettyName(isEditionLanguage(splitTitle(title)?.label)
            ? trimmed(title)
            : trimmed(title.components(separatedBy: "(")[0]))
        var issues: [RRIssue] = []
        /// The id the catalogue lists each issue under. An issue served from its own collection's
        /// copy has an empty storage id; without this one its table could not place it.
        var listedIDs: [String] = []
        for member in members {
            let c = member.collection
            let rows = c.issues ?? []
            for row in rows {
                let rawId = row.id ?? ""
                let label: String
                if let fixed = issueLabels[c.collection_slug + "/" + rawId] {
                    label = fixed
                } else if c.collection_slug == "tehran-international-film-festival-1975" {
                    label = "4 December 1975"
                } else if c.collection_slug == "zhvandun" {
                    label = zhvandunLabel(rawId)
                } else if let override = member.label, !override.isEmpty, rows.count == 1 {
                    label = override
                } else if let own = row.label, !own.isEmpty, own != c.collection_slug {
                    // A title whose pages live in another collection's folder carries that folder's stem in
                    // every id (`nawadir-hilal-1930-11-26`); show the issue. Like JavaScript's String.replace,
                    // only the first occurrence goes, and with no folder the site looks for "^@".
                    let stem = RRPath.storageFolder[c.collection_slug].map { $0 + "-" } ?? "^@"
                    label = own.range(of: stem).map { own.replacingCharacters(in: $0, with: "") } ?? own
                } else if let override = member.label, !override.isEmpty {
                    label = override
                } else {
                    label = rawId.isEmpty ? "Issue" : rawId
                }
                let storedID = RRPath.issueID(rawId, slug: c.collection_slug)
                listedIDs.append(storedID)
                issues.append(RRIssue(
                    slug: row.childSlug ?? c.collection_slug,
                    id: row.childSlug != nil ? "" : storedID,
                    label: label, pages: max(row.pages, 0), index: issues.count))
            }
        }
        let region = (head.collection_region ?? "").isEmpty ? "unknown" : head.collection_region!
        let memberSlugs = members.map { $0.collection.collection_slug }
        return RRTitle(slug: cardSlug, name: name, native: native, region: region,
                       memberSlugs: memberSlugs, issues: RRIssueOrder.ordered(issues, listedIDs: listedIDs, memberSlugs: memberSlugs))
    }

    /// RR_ISSUE_LABELS (:3306): labels set by hand, keyed by collection slug and the stored issue id.
    static let issueLabels = ["zaibunnisa/1962-02-back-cover-page": "February 1962 · Back cover only", "diyejust-digest/diyejust": "1986-06"]
    private static let afghanMonths = ["Hamal", "Saur", "Jawza", "Saratan", "Asad", "Sunbula", "Mizan", "Aqrab", "Qaws", "Jadi", "Dalw", "Hut"]
    private static let shortMonths = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    private static let zhvandunId = rx(#"^(1[34][0-9]{2})-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])$"#)
    /// zhvLabel (:402): Zhvandun is dated in the Afghan solar months, with the Gregorian day beside it.
    static func zhvandunLabel(_ id: String) -> String {
        guard let m = zhvandunId.firstMatch(in: id, range: NSRange(location: 0, length: (id as NSString).length)) else { return id.isEmpty ? "Issue" : id }
        let part = { (k: Int) in Int((id as NSString).substring(with: m.range(at: k)))! }
        let g = RRIssueOrder.gregorian(RRIssueOrder.jdn(part(1), part(2), part(3)))
        return "\(part(3)) \(afghanMonths[part(2) - 1]) \(part(1)) · \(g.2) \(shortMonths[g.1 - 1]) \(g.0)"
    }

    /// rrPrettyName (:2724): a title stored like a file name ("Bachon-Ka-Digest", "Rose_al-Youssef") is shown as
    /// words. A hyphen stays where the spelling needs it: the izafe and its kin, the Arabic article, -nama, and
    /// Spider-Man. A title that already has spaces is left alone. Display only; grouping still uses the stored title.
    static func prettyName(_ name: String) -> String {
        let ns = name as NSString
        guard let m = prettyHead.firstMatch(in: name, range: NSRange(location: 0, length: ns.length)) else { return name }
        let latin = jsTrim(ns.substring(with: m.range(at: 1))), rest = ns.substring(with: m.range(at: 2))
        let has = { (r: NSRegularExpression, s: String) in r.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil }
        if latin.isEmpty || (has(prettySpace, latin) && !latin.contains("_")) || !has(prettyJoin, latin) { return name }
        let parts = latin.split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init)
        guard var out = parts.first else { return name }  // only "-" and "_": the site throws a TypeError here
        for k in 1..<parts.count {
            let prev = parts[k - 1], cur = parts[k]
            let join = has(izafe, cur) || has(izafe, prev) || has(article, prev) || has(nama, cur)
            out += join ? "-" + (has(eoi, cur) ? cur.lowercased() : cur) : " " + cur
        }
        for (r, to) in nameFixes {
            out = r.stringByReplacingMatches(in: out, range: NSRange(location: 0, length: (out as NSString).length), withTemplate: to)
        }
        let joined = out + (rest.isEmpty ? "" : " " + rest)
        return jsTrim(prettySpace.stringByReplacingMatches(in: joined, range: NSRange(location: 0, length: (joined as NSString).length), withTemplate: " "))
    }
    /// JavaScript's trim(), which also drops the byte-order mark.
    private static func jsTrim(_ s: String) -> String { s.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(["\u{FEFF}"])) }
    private static func rx(_ p: String, _ o: NSRegularExpression.Options = []) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: o) }
    private static let prettyHead = rx(#"^([^\x{0600}-\x{06FF}(]*)(.*)$"#)
    private static let prettySpace = rx(#"\s+"#)
    private static let prettyJoin = rx(#"[-_]"#)
    private static let izafe = rx(#"^(e|o|i|ul|ud|us|ush|ur|un|uz|ut)$"#, .caseInsensitive)
    private static let article = rx(#"^(al|el|wal|bil|fil|lil)$"#, .caseInsensitive)
    private static let nama = rx(#"^(nama|nameh)$"#, .caseInsensitive)
    private static let eoi = rx(#"^(e|o|i)$"#, .caseInsensitive)
    // RR_NAME_FIXES. JavaScript's \b is ASCII-only, so the boundaries are spelled out.
    private static let wb = #"(?:(?<=[A-Za-z0-9_])(?![A-Za-z0-9_])|(?<![A-Za-z0-9_])(?=[A-Za-z0-9_]))"#
    private static let nameFixes: [(NSRegularExpression, String)] = [
        (rx(wb + "Spider Man" + wb), "Spider-Man"), (rx(wb + "Yu Gi Oh" + wb), "Yu-Gi-Oh"), (rx(wb + "Tv" + wb), "TV"),
        (rx(wb + "vol ?([0-9]+)" + wb, .caseInsensitive), "Vol. $1"),
    ]
}

// MARK: - Issue order

/// JavaScript's \b is ASCII-only; the boundaries below spell that out so Persian letters behave as on the site.
/// The order the site shows a title's issues in (rrOrderIssues -> rrOrderByIdShape, :2697). A title with at
/// least 80% dated issues goes in date order, undated last; otherwise a title where 90% of the ids share one
/// file-name shape goes in that shape's order; otherwise the order it came with stays. The 35 titles with a
/// table of their own on the site use that table instead (below). Labels follow the site too: an id-shaped
/// issue takes its shape's label, and a table title takes the table's.
enum RRIssueOrder {
    /// `listedIDs` are the catalogue's own ids, where an issue's storage id is not the same.
    static func ordered(_ issues: [RRIssue], listedIDs: [String]? = nil, memberSlugs: [String]) -> [RRIssue] {
        let ids = listedIDs ?? issues.map(\.id)
        if let table = memberSlugs.lazy.compactMap({ tables[$0] }).first { return byTable(issues, ids, table) }
        let shapes = issues.indices.map { shape(id: ids[$0], label: issues[$0].label) }
        // The site renames an id-shaped issue whatever the title's size (:2700); only sorting needs three.
        let labels = issues.indices.map { shapes[$0]?.label ?? issues[$0].label }
        var rows = Array(issues.indices)
        guard issues.count >= 3 else { return reindexed(issues, rows, labels) }
        let n = Double(issues.count)
        let dates = issues.indices.map { i in shapes[i]?.date ?? date(id: ids[i], label: labels[i]) }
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
        return reindexed(issues, rows, labels)
    }

    private static func reindexed(_ issues: [RRIssue], _ rows: [Int], _ labels: [String]) -> [RRIssue] {
        rows.enumerated().map { position, i in
            RRIssue(slug: issues[i].slug, id: issues[i].id, label: labels[i], pages: issues[i].pages, index: position)
        }
    }

    // MARK: Titles with a table of their own (RR_ISSUE_ORDER, :2653)

    /// rrOrderIssues (:2740): the first member slug with a table decides. Issues it keys go first, by era and
    /// then number, under the table's label; the rest keep their order and label after them.
    struct Key { let era: Int; let n: Double; let label: String }
    typealias Table = (RRIssue) -> Key?

    static let tables: [String: Table] = {
        let listed = { (table: [String: (Double, String)]) -> Table in
            { i in table[i.id].map { Key(era: 0, n: $0.0, label: $0.1) } }
        }
        var t: [String: Table] = [
            "keyhan-bacheha": kayhanBacheha, "kayhan-salnameh": kayhanSalnameh, "devta": devta, "oak-handbooks": oakHandbook,
            "khandaniha": khandaniha, "tamasha": tamasha, "tintin-arabic": tintin, "tintin-arabic-early": tintin,
            "ketabha-ye-mah": listed(ketabhaYeMah), "chalangar": listed(chalangar), "nahid": listed(nahid),
            "ankabut": { i in
                if let v = ankabut[i.id] { return Key(era: 0, n: v.0, label: v.1) }
                return groups(digitsOnly, i.id) != nil ? Key(era: 0, n: num(i.id), label: "No. \(js(num(i.id)))") : nil
            },
        ]
        for s in ["oak-shikari", "oak-tiger", "oak-mujahid", "oak-shatir", "oak-sadiyon-ka-beta"] { t[s] = oakSerial }
        for s in ["oak-akhbar-e-jahan", "oak-chitrali", "oak-dhanak", "oak-digests", "oak-family", "oak-film-asia",
                  "oak-hum-nashin", "oak-international-film", "oak-palak", "oak-roman", "oak-rubi", "oak-shama",
                  "oak-shama-delhi", "oak-show-business", "oak-starlight", "oak-tv-times", "oak-ujala", "oak-waheed-murad"] { t[s] = oakMagazine }
        return t
    }()

    private static func byTable(_ issues: [RRIssue], _ ids: [String], _ table: Table) -> [RRIssue] {
        let keys = zip(issues, ids).map { i, id in
            table(RRIssue(slug: i.slug, id: id, label: i.label, pages: i.pages, index: i.index))
        }
        let rows = issues.indices.sorted { a, b in
            switch (keys[a], keys[b]) {
            case let (x?, y?): return x.era != y.era ? x.era < y.era : x.n != y.n ? x.n < y.n : a < b
            case (.some, nil): return true
            case (nil, .some): return false
            case (nil, nil): return a < b
            }
        }
        return reindexed(issues, rows, issues.indices.map { keys[$0]?.label ?? issues[$0].label })
    }

    /// A number as JavaScript prints it in a template string: 7, not 7.0.
    static func js(_ n: Double) -> String { n == n.rounded() && abs(n) < 1e15 ? String(Int64(n)) : String(n) }

    // The site's patterns use JavaScript's \d, which is ASCII only; [0-9] says the same to ICU.
    private static let digitsOnly = re(#"^[0-9]+$"#)
    private static let kbOurs = re(#"^kb-([0-9]{4})-([0-9]{2})-([0-9]{2})-n([0-9]+)$"#)
    private static let kbShayan = re(#"^(qabl|baad)-az-enqelab-([0-9]+)"#)
    private static let kbDate = [re(#"-([0-9]{2})([0-9]{2})(13[0-9]{2})-"#), re(#"-([0-9]{2})\.([0-9]{2})\.(13[0-9]{2})$"#)]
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
        if let m = groups(kbOurs, id) {
            return Key(era: num(m[1]) <= 1357 ? 0 : 1, n: num(m[4]), label: "No. \(m[4]) · \(m[1])-\(m[2])-\(m[3])")
        }
        guard let m = groups(kbShayan, id) else { return nil }
        let era = m[1] == "qabl" ? 0 : 1
        let rest = String(id.dropFirst(m[0].count))
        let d = groups(kbDate[0], rest) ?? groups(kbDate[1], rest)
        let tail = d.map { " · \($0[3])-\($0[2])-\($0[1])" } ?? (era == 1 ? " (new series)" : "")
        return Key(era: era, n: num(m[2]), label: "No. \(m[2])" + tail)
    }
    /// rrKayhanSalnamehIssue (:1334): the volume's years and their Gregorian span.
    private static func kayhanSalnameh(_ i: RRIssue) -> Key? {
        guard let m = groups(salnameh, i.id) else { return nil }
        let a = num(m[1]), b = m[2].isEmpty ? a : num(m[2])
        let years = m[2].isEmpty ? js(a) : "\(js(a))–\(js(b))"
        return Key(era: 0, n: a, label: "\(years) (\(js(a + 621))–\(js(b + 1 + 621).dropFirst(2)))")
    }
    /// rrDevtaIssue (:2052): Omar Ali Khan's catalogue numbers through their part table, our own by part.
    private static func devta(_ i: RRIssue) -> Key? {
        let n: Double?
        if let oak = groups(oakDigest, i.id) { n = devtaOakParts[oak[1]] }
        else { n = (groups(devtaOwn, i.id) ?? (i.id.isEmpty ? groups(devtaSlug, i.slug) : nil)).map { num($0[1]) } }
        return n.map { Key(era: 0, n: $0, label: "Part \(js($0))") }
    }
    /// rrOakSerialIssue (:2073)
    private static func oakSerial(_ i: RRIssue) -> Key? {
        let n: Double?
        if let oak = groups(oakDigest, i.id) { n = oakSerialParts[oak[1]] } else { n = groups(partId, i.id).map { num($0[1]) } }
        return n.map { Key(era: 0, n: $0, label: "Part \(js($0))") }
    }
    /// rrOakMagIssue (:2178): the printed date; an issue the table says prints none goes last by catalogue number.
    private static func oakMagazine(_ i: RRIssue) -> Key? {
        let oak = groups(oakMagId, i.id)
        let entry = oak.flatMap { oakMag[$0[1]] }
        let printed: String? = entry.map(\.0) ?? (groups(datedId, i.id) != nil ? i.id : nil)
        if entry == nil && printed == nil {
            return date(id: i.id, label: i.label).map { Key(era: 0, n: $0, label: i.label.isEmpty ? i.id : i.label) }
        }
        let label = entry?.1 ?? i.id
        guard let d = printed else { return Key(era: 1, n: num(oak![1]), label: label) }
        let p = d.split(separator: "-").map { num(String($0)) }
        let month = p.count > 1 && p[1] != 0 ? p[1] : 1, day = p.count > 2 && p[2] != 0 ? p[2] : 1
        return Key(era: 0, n: utc(p[0], month - 1, day), label: label)
    }
    /// rrOakHandbookIssue (:2599): A to Z by film.
    private static func oakHandbook(_ i: RRIssue) -> Key? {
        groups(handbookId, i.id).flatMap { oakHandbooks[$0[1]] }.map { Key(era: 0, n: $0.0, label: $0.1) }
    }
    /// rrTintinIssue (:2615): the volume year read off the covers, then the number; dated issues after.
    private static func tintin(_ i: RRIssue) -> Key? {
        let early = i.slug == "tintin-arabic-early"
        guard i.slug == "tintin-arabic" || early, let m = groups(tintinId, i.id) else {
            return date(id: i.id, label: i.label).map { Key(era: 1, n: $0, label: i.label.isEmpty ? i.id : i.label) }
        }
        guard let n = whole(m[1]) else { return nil }
        let year: Int?
        if m[2].isEmpty {
            year = early ? 1 : (n <= 33 ? 9 : 8)
        } else {
            let folder = early ? (n <= 24 ? [3, 2, 12, 13, 14, 15, 16] : n <= 26 ? [3, 2, 12, 13, 14, 15] : [3, 2])
                               : (n <= 33 ? [8, 5, 4, 7, 6] : [5, 4, 7, 6])
            year = whole(m[2]).flatMap { folder.indices.contains($0 - 1) ? folder[$0 - 1] : nil }
        }
        return year.map { Key(era: 0, n: Double($0) * 1000 + Double(n), label: "Year \($0) · No. \(n)") }
    }
    /// rrKhandanihaIssue (:2633): volume year, then number; in folders 2–14 file 1 is the next year's No. 1.
    private static func khandaniha(_ i: RRIssue) -> Key? {
        if i.id == "u828fa0" { return Key(era: 1, n: 0, label: "Essay on the magazine, by Farid Qasemi") }
        if let m = groups(khandSal, i.id) {
            return Key(era: 0, n: num(m[1]) * 1000 + num(m[2]), label: "Year \(js(num(m[1]))) · No. \(js(num(m[2])))")
        }
        guard let m = groups(khandFolder, i.id) else { return nil }
        let f = num(m[1]), nos = m[2].split(separator: "-").map { num(String($0)) }
        let y = nos.count == 1 && nos[0] == 1 && f >= 2 && f <= 14 ? f + 1 : f
        if f == 1 && nos[0] == 8 { return Key(era: 0, n: y * 1000 + 8, label: "Year 1 · Supplement") }
        let label = nos.count > 1 ? "Year \(js(y)) · Nos. \(js(nos[0]))–\(js(nos[nos.count - 1]))" : "Year \(js(y)) · No. \(js(nos[0]))"
        return Key(era: 0, n: y * 1000 + nos[0], label: label)
    }
    /// rrTamashaIssue (:2649): the running number, which does not restart with the year.
    private static func tamasha(_ i: RRIssue) -> Key? {
        groups(tamashaId, i.id).map { Key(era: 0, n: num($0[2]), label: "Year \(js(num($0[1]))) · No. \(js(num($0[2])))") }
    }

    // Generated from the site's own tables (reading-room-app.js at 0e2ec9b1b) by dump-tables.js.
    private static let ketabhaYeMah: [String: (Double, String)] = [
        "t1334sh-00001": (1, "Year 1 · No. 1 · undated"), "t1334sh-00002": (2, "Year 1 · No. 2 · undated"), "t1334sh-00003": (3, "Year 1 · No. 3 · Dey–Bahman 1334"),
        "t1334sh-00004": (4, "Year 1 · No. 4 · Esfand 1334"), "t1335sh-00005": (5, "Year 1 · No. 5 · Farvardin 1335"), "t1335sh-00006": (6, "Year 1 · No. 6 · Ordibehesht–Khordad 1335"),
        "t1335sh-00007": (7, "Year 1 · No. 7 · Summer and Mehr 1335"), "t1335sh-00008": (8, "Year 1 · No. 8 · Aban–Bahman 1335"), "t1336sh-00009": (9, "Year 1 · No. 9 · Farvardin 1336"),
        "t1336sh-00010": (10, "Year 1 · No. 10 · Dey 1336"), "t1336sh-00011": (11, "Year 1 · No. 11 · Esfand 1336"), "t1337sh-00012": (12, "Year 1 · No. 12 · Farvardin 1337"),
        "t1337sh-00001": (13, "Year 2 · No. 1 · Ordibehesht 1337"), "t1337sh-00002": (14, "Year 2 · No. 2 · Khordad 1337"), "t1337sh-00003": (15, "Year 2 · No. 3 · Tir 1337"),
        "t1337sh-00004": (16, "Year 2 · No. 4 · Mordad–Shahrivar 1337"), "t1337sh-00005": (17, "Year 2 · No. 5 · Mehr 1337"), "t1337sh-00006": (18, "Year 2 · No. 6 · Aban 1337"),
        "t1337sh-00007": (19, "Year 2 · No. 7 · Azar 1337"), "t1337sh-00008": (20, "Year 2 · No. 8 · Dey 1337"), "t1337sh-00009": (21, "Year 2 · No. 9 · Bahman 1337"),
        "t1337sh-00010": (22, "Year 2 · No. 10 · Esfand 1337"), "t1338sh-00001": (23, "Year 3 · No. 1 · Ordibehesht 1338"), "t1338sh-00002": (24, "Year 3 · No. 2 · Khordad 1338"),
        "t1338sh-00003": (25, "Year 3 · No. 3 · Tir 1338"), "t1338sh-00004": (26, "Year 3 · No. 4 · Mordad–Shahrivar 1338"), "t1338sh-00005": (27, "Year 3 · No. 5 · Mehr–Aban 1338"),
        "t1338sh-00006": (28, "Year 3 · No. 6 · Bahman 1338"), "t1339sh-00001-2": (29, "Year 4 · Nos. 1–2 · Farvardin–Ordibehesht 1339"), "t1339sh-00003": (30, "Year 4 · No. 3 · Khordad 1339"),
        "t1339sh-00004-5": (31, "Year 4 · Nos. 4–5 · Tir–Mordad 1339"), "t1339sh-00006-7": (32, "Year 4 · Nos. 6–7 · Shahrivar–Mehr 1339"), "t1339sh-00008-9": (33, "Year 4 · Nos. 8–9 · Aban–Azar 1339"),
        "t1339sh-00010-11-12": (34, "Year 4 · Nos. 10–12 · Dey–Esfand 1339"), "t1340sh-00001-2-3": (35, "Year 5 · Nos. 1–3 · Farvardin–Khordad 1345"),
    ]
    private static let chalangar: [String: (Double, String)] = [
        "Sal-01-c5058e-1": (1, "No. 1"), "Sal-01-c5058e-2": (2, "No. 2"), "Sal-01-c5058e-3": (3, "No. 3"),
        "Sal-01-c5058e-4-split": (4, "No. 4"), "Sal-01-c5058e-5-split": (5, "No. 5"), "Sal-01-c5058e-6-split": (6, "No. 6"),
        "Sal-01-c5058e-7-split": (7, "No. 7"), "Sal-01-c5058e-9-split": (9, "No. 9"), "Sal-01-c5058e-13-split": (13, "No. 13 («Ziyadeh»)"),
        "Sal-01-c5058e-14-split": (14, "No. 14"), "Sal-01-c5058e-15-split": (15, "No. 15"), "Sal-01-c5058e-16-split": (16, "No. 16"),
        "Sal-01-c5058e-17-split": (17, "No. 17"), "Sal-01-c5058e-18-split": (18, "No. 18"), "Sal-01-c5058e-19-split": (19, "No. 19"),
        "Sal-01-c5058e-21-split": (21, "No. 21"), "Sal-01-c5058e-22-split": (22, "No. 22"), "Sal-01-c5058e-23-split": (23, "No. 23"),
        "Sal-01-c5058e-26-split": (26, "No. 26"), "Sal-01-c5058e-27-split": (27, "No. 27"), "Sal-01-c5058e-28-split": (28, "No. 28"),
        "Sal-01-c5058e-30-split": (30, "No. 30"), "Sal-01-c5058e-33-split": (33, "No. 33"), "Sal-01-c5058e-34-split": (34, "No. 34"),
        "Sal-01-c5058e-35-split": (35, "No. 35"), "Sal-01-c5058e-37-split": (37, "No. 37"), "Sal-01-c5058e-38-split": (38, "No. 38"),
        "Sal-01-c5058e-39-split": (39, "No. 39"), "Sal-01-c5058e-40-split": (40, "No. 40"), "Sal-01-c5058e-43-split": (43, "No. 43"),
        "Sal-01-c5058e-45-split": (45, "No. 45"), "Sal-01-c5058e-46-split": (46, "No. 46"), "Sal-01-c5058e-47-split": (47, "No. 47"),
        "Sal-01-c5058e-48-split": (48, "No. 48"), "Sal-01-c5058e-49-split": (49, "No. 49 · 6 Mehr 1330"), "Sal-01-c5058e-54-split": (54, "No. 54 · 18 Mehr 1330"),
        "Sal-01-c5058e-55-split": (55, "No. 55 · 20 Mehr 1330"), "Sal-01-c5058e-56-fix": (56, "No. 56"), "Sal-01-c5058e-59-split": (59, "No. 59"),
        "Sal-01-c5058e-62-split": (62, "No. 62"), "Sal-01-c5058e-63-split": (63, "No. 63"), "Sal-01-c5058e-64-split": (64, "No. 64"),
        "Sal-01-c5058e-65-split": (65, "No. 65 · 13 Aban 1330"), "Sal-01-c5058e-66-split": (66, "No. 66"), "Sal-01-c5058e-67-split": (67, "No. 67"),
        "Sal-01-c5058e-68-split": (68, "No. 68"), "Sal-01-c5058e-72-split": (72, "No. 72"), "Sal-01-c5058e-74-split": (74, "No. 74"),
        "Sal-01-c5058e-78-split": (78, "No. 78"), "Sal-01-c5058e-79-split": (79, "No. 79"), "Sal-01-c5058e-80-split": (80, "No. 80"),
        "Sal-01-c5058e-81-split": (81, "No. 81 · 2 Dey 1330"), "Sal-01-c5058e-82-split": (82, "No. 82 · 5 Dey 1330"), "Sal-01-c5058e-83-split": (83, "No. 83 · 9 Dey 1330"),
        "Sal-01-c5058e-86-split": (86, "No. 86 · 19 Dey 1330"), "Sal-01-c5058e-88-split": (88, "No. 88 · 26 Dey 1330"), "Sal-01-c5058e-89-split": (89, "No. 89 · 30 Dey 1330"),
        "Sal-01-c5058e-90-split": (90, "No. 90 · 3 Bahman 1330"), "Sal-01-c5058e-92-split": (92, "No. 92 · 10 Bahman 1330"), "Sal-01-c5058e-93-split": (93, "No. 93 · 14 Bahman 1330"),
        "Sal-01-c5058e-95-split": (95, "No. 95 · 21 Bahman 1330"), "Sal-01-c5058e-98-split": (98, "No. 98 · 1 Esfand 1330"), "Sal-01-c5058e-101-split": (101, "No. 101 · 12 Esfand 1330"),
        "Sal-02-10c516-105-split": (105, "No. 105 · 26 Esfand 1330"), "Sal-01-c5058e-10-split": (106, "No. 106 · 29 Esfand 1330"), "Sal-02-10c516-107-split": (107, "No. 107 · 7 Farvardin 1331"),
        "Sal-02-10c516-109-split": (109, "No. 109 · 14 Farvardin 1331"), "Sal-02-10c516-111-split": (111, "No. 111 · 21 Farvardin 1331"), "Sal-02-10c516-112-split": (112, "No. 112 · 25 Farvardin 1331"),
        "Sal-02-10c516-113-split": (113, "No. 113 · 28 Farvardin 1331"), "Sal-02-10c516-114-split": (114, "No. 114 · 1 Ordibehesht 1331"), "Sal-02-10c516-115-split": (115, "No. 115 · Farvardin special"),
        "Sal-02-10c516-116-split": (116, "No. 116 · 8 Ordibehesht 1331"), "Sal-02-10c516-119-split": (119, "No. 119 · 18 Ordibehesht 1331"), "Sal-02-10c516-121-split": (121, "No. 121 · 25 Ordibehesht 1331"),
        "Sal-02-10c516-122-split": (123, "No. 123 · 29 Ordibehesht 1331"), "Sal-02-10c516-124-split": (124, "No. 124 · 5 Khordad 1331"), "Sal-02-10c516-125-split": (125, "No. 125"),
        "Sal-02-10c516-126-split": (126, "No. 126 · 12 Khordad 1331"), "Sal-02-10c516-127-split": (127, "No. 127 · 15 Khordad 1331"), "Sal-02-10c516-131-split": (131, "No. 131 · 29 Khordad 1331"),
        "Sal-02-10c516-133-split": (133, "No. 133 · 5 Tir 1331"), "Sal-02-10c516-134-split": (134, "No. 134 · 9 Tir 1331"), "Sal-02-10c516-137-split": (137, "No. 137 · 19 Tir 1331"),
        "Sal-02-10c516-138-split": (138, "No. 138 · 23 Tir 1331"), "Sal-02-10c516-139-split": (139, "No. 139 · 26 Tir 1331"), "Sal-02-10c516-140-split": (140, "No. 140 · 30 Tir 1331"),
        "Sal-02-10c516-141-split": (141, "No. 141 · 2 Mordad 1331"), "Sal-02-10c516-142-split": (142, "No. 142 · 6 Mordad 1331"), "Sal-02-10c516-143-split": (143, "No. 143 · 9 Mordad 1331"),
        "Sal-02-10c516-144-split": (144, "No. 144 · 13 Mordad 1331"), "Sal-02-10c516-145-split": (145, "No. 145 · 16 Mordad 1331"), "Sal-02-10c516-146-split": (146, "No. 146 · 20 Mordad 1331"),
        "Sal-02-10c516-147-split": (147, "No. 147 · 23 Mordad 1331"), "Sal-02-10c516-148-split": (148, "No. 148 · 27 Mordad 1331"), "Sal-02-10c516-150-split": (150, "No. 150 · 3 Shahrivar 1331"),
        "Sal-02-10c516-152-split": (151.5, "Special issue («Buteh-ye Zar»)"), "Sal-02-10c516-154-split": (154, "No. 154 · 17 Shahrivar 1331"), "Sal-02-10c516-155-split": (155, "No. 155 · 20 Shahrivar 1331"),
        "Sal-02-10c516-156-split": (156, "No. 156 · 24 Shahrivar 1331"), "Sal-02-10c516-157-fix": (157, "No. 157 · 27 Shahrivar 1331 (front page only)"), "Sal-02-10c516-158-split": (158, "No. 158 · 31 Shahrivar 1331"),
        "Sal-02-10c516-160-split": (160, "No. 160 · 6 Mehr 1331"), "Sal-02-10c516-161-split": (161, "No. 161 · 11 Mehr 1331"), "Sal-02-10c516-162-split": (162, "No. 162 · 14 Mehr 1331"),
        "Sal-02-10c516-164-split": (164, "No. 164 · 21 Mehr 1331"), "Sal-02-10c516-166-split": (166, "No. 166 · 28 Mehr 1331"), "Sal-02-10c516-167-split": (167, "No. 167 · 1 Aban 1331"),
        "Sal-02-10c516-168-split": (168, "No. 168 · 5 Aban 1331"), "Sal-02-10c516-186-split": (184.5, "Mantegh-e Emruz No. 12 · 8 Dey 1331"), "Sal-02-10c516-185-split": (185, "No. 185 · 25 Dey 1331"),
        "Sal-02-10c516-187-split": (187, "No. 187 · 29 Dey 1331"), "Sal-02-10c516-191-split": (191, "No. 191 · 16 Bahman 1331"), "Sal-02-10c516-192-split": (192, "No. 192"),
        "Sal-02-10c516-193-split": (193, "No. 193 · 23 Bahman 1331"), "Sal-02-10c516-197-split": (195, "Year 2, No. 93 · 8 Esfand 1331"), "Sal-03-f03d71-4-split": (1004, "Year 3, No. 4 · 14 Farvardin 1332"),
        "Sal-03-f03d71-5-split": (1005, "Year 3, No. 5 · 20 Farvardin 1332"),
    ]
    private static let nahid: [String: (Double, String)] = [
        "1300-ta-1305-issues-536c62-nahid-1-f547a0-1300-no-1-ace930": (1, "1300 · No. 1 (front page missing)"), "1300-ta-1305-issues-536c62-nahid-1-f547a0-1300-no-2-b20a02": (2, "Year 1 · No. 2 · 29 Farvardin 1300 (9 Shaban 1339 AH)"), "1300-ta-1305-issues-536c62-nahid-1-f547a0-1300-no-3-988c55": (3, "Year 1 · No. 3 · 6 Ordibehesht 1300 (17 Shaban 1339 AH)"),
        "1300-ta-1305-issues-536c62-nahid-1-f547a0-1300-no-4-f03650": (4, "Year 1 · No. 4 · 12 Ordibehesht 1300 (23 Shaban 1339 AH)"), "1300-ta-1305-issues-536c62-nahid-1-f547a0-1300-no-5-13184d": (5, "Year 1 · No. 5 · 20 Ordibehesht 1300 (2 Ramadan 1339 AH)"), "1300-ta-1305-issues-536c62-nahid-1-f547a0-1302-no-1-537722": (6, "Year 1 · No. 1 · 20 Farvardin 1032 (24 Shaban 1441 AH)"),
        "1300-ta-1305-issues-536c62-nahid-1-f547a0-1302-no-2-26f842": (7, "Year 1 · No. 2–7 · 28 Farvardin 1302 (30 Shaban 1441 AH)"), "1300-ta-1305-issues-536c62-nahid-1-f547a0-1302-no-3-0b88df": (8, "Year 1 · No. 3–8 · 5 Ordibehesht 1302 (8 Ramadan 1441 AH)"), "1300-ta-1305-issues-536c62-nahid-1-f547a0-1302-no-4-cee543": (9, "No. 4"),
        "1300-ta-1305-issues-536c62-nahid-1-f547a0-1302-no-5-dfcd5e": (10, "Year 1 · No. 5–10 · 25 Ordibehesht 1302 (28 Ramadan 1441 AH)"), "1300-ta-1305-issues-536c62-nahid-1-f547a0-1302-no-6-1fbdc1": (11, "Year 1 · No. 6–11 (5 Shawwal 1441 AH)"), "1300-ta-1305-issues-536c62-nahid-1-f547a0-1302-no-7-241057": (12, "Year 1 · No. 7–12 (12 Shawwal 1431 AH)"),
        "1300-ta-1305-issues-536c62-nahid-1-f547a0-1302-no-8-994817": (13, "Year 1 · No. 8–13 (19 Shawwal 1431 AH)"), "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-10-5c623f": (14, "Year 2 · No. 10–15 · 1 Tir 1303 (8 Dhu al-Qada 1341 AH)"), "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-11-7eab07": (15, "Year 2 · No. 11–16 · 8 Tir 1302 (15 Dhu al-Qada 1341 AH)"),
        "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-12-4be36d": (16, "Year 2 · No. 12–17 · 16 Tir 1302 (23 Dhu al-Qada AH)"), "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-13-ed84bc": (17, "Year 2 · No. 13–18 · 22 Tir 1302 (29 Dhu al-Qada 1341 AH)"), "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-14-c2aa35": (18, "Year 2 · No. 14–19 · 29 Tir 1302 (6 Dhu al-Hijja 1341 AH)"),
        "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-15-c3a704": (19, "Year 2 · No. 15–20 · 5 Mordad 1302 (13 Dhu al-Hijja 1341 AH)"), "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-16-c59e63": (20, "No. 16"), "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-17-d0e5a1": (21, "Year 2 · No. 17–22 · 19 Mordad 1302 (27 Dhu al-Hijja 1341 AH)"),
        "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-18-8a8f9b": (22, "Year 2 · No. 18–23 · 26 Mordad 1302 (Muharram 1341 AH)"), "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-19-4e28fd": (23, "Year 2 · No. 19–24 · 9 Shahrivar 1302 (19 Muharram 1342 AH)"), "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-20-929504": (24, "Year 2 · No. 20–25 · 16 Shahrivar 1302 (26 Muharram 1342 AH)"),
        "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-21-bfdc94": (25, "Year 2 · No. 21–26 · 23 Shahrivar 1302 (3 Safar 1342 AH)"), "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-22-e310a3": (26, "Year 2 · No. 22–27 · 30 Shahrivar 1302 (10 Safar 1342 AH)"), "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-23-776f4f": (27, "Year 2 · No. 23–28 · 6 Mehr 1302 (17 Safar 1342 AH)"),
        "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-24-798096": (28, "Year 2 · No. 24–29 · 13 Mehr 1302 (24 Safar 1342 AH)"), "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-25-7bae61": (29, "Year 2 · No. 25–30 · 17 Aban 1302 (1 Rabi al-Thani 1342 AH)"), "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-26-8d87a4": (30, "Year 2 · No. 26–31 · 25 Aban 1302 (8 Rabi al-Thani 1342 AH)"),
        "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-27-94b207": (31, "Year 2 · No. 27–32 · 2 Azar 1302 (15 Rabi al-Thani 1342 AH)"), "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-28-7df0d4": (32, "Year 2 · No. 28–33 · 9 Azar 1302 (22 Rabi al-Thani 1342 AH)"), "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-29-f2cf41": (33, "Year 2 · No. 29–34 · 16 Azar 1302 (29 Rabi al-Thani 1342 AH)"),
        "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-30-672d9a": (34, "Year 2 · No. 30–35 · 23 Azar 1302 (6 Jumada al-Ula 1342 AH)"), "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-31-dec274": (35, "Year 2 · No. 31–36 · 30 Azar 1302 (13 Jumada al-Ula 1342 AH)"), "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-32-0bdf46": (36, "Year 2 · No. 32–37 · 7 Dey 1302 (20 Jumada al-Ula 1342 AH)"),
        "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-33-3649f3": (37, "Year 2 · No. 33–38 · 14 Dey 1302 (27 Jumada al-Ula 1342 AH)"), "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-34-931286": (38, "Year 2 · No. 34–39 · 21 Dey 1302 (5 Jumada al-Thani 1342 AH)"), "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-35-5dc485": (39, "Year 2 · No. 35–39 · 28 Dey 1302 (12 Jumada al-Thani 1342 AH)"),
        "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-36-aed1e2": (40, "Year 2 · No. 36–40 · 6 Bahman 1302 (19 Jumada al-Thani 1342 AH)"), "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-37-c7377c": (41, "Year 2 · No. 37–41"), "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-38-5883e0": (42, "Year 2 · No. 38–42 · 13 Bahman 1302 (3 Rajab 1342 AH)"),
        "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-39-e7608b": (43, "Year 2 · No. 39–43 · 27 Bahman 1302 (10 Rajab 1342 AH)"), "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-40-8d3af1": (44, "Year 2 · No. 40–44 · 4 Esfand 1302 (17 Rajab 1342 AH)"), "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-41-5cc6ea": (45, "Year 2 · No. 41 · 11 Esfand 1302 (24 Rajab 1342 AH)"),
        "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-42-332a02": (46, "Year 2 · No. 42 · 18 Esfand 1302 (2 Shaban 1342 AH)"), "1300-ta-1305-issues-536c62-nahid-2-0afbdb-1302-no-43-f5efd6": (47, "Year 2 · No. 43 · 25 Esfand 1302 (9 Shaban 1342 AH)"), "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-1-e67606": (48, "Year 3 · No. 1 · 1 Farvardin 1302 (15 Shaban 1342 AH)"),
        "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-10-39f327": (49, "Year 3 · No. 10 · 14 Khordad 1303 (29 Shawwal 1342 AH)"), "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-11-20e9e5": (50, "Year 3 · No. 11 · 21 Khordad 1303 (5 Dhu al-Qada 1342 AH)"), "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-12-49c105": (51, "Year 3 · No. 12 · 27 Khordad 1303 (11 Dhu al-Qada 1342 AH)"),
        "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-13-0d55b0": (52, "Year 3 · No. 13 · 32 Khordad 1303 (17 Dhu al-Qada 1342 AH)"), "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-14-e99dc1": (53, "Year 3 · No. 14 · 4 Tir 1303 (21 Dhu al-Qada 1342 AH)"), "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-15-3b99f0": (54, "Year 3 · No. 15 · 7 Tir 1303 (24 Dhu al-Qada 1342 AH)"),
        "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-16-cb3615": (55, "Year 3 · No. 16 · 10 Tir 1303 (27 Dhu al-Qada 1342 AH)"), "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-17-c2da16": (56, "Year 3 · No. 17 · 14 Tir 1303 (Dhu al-Hijja 1342 AH)"), "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-18-593f6a": (57, "Year 3 · No. 18 · 17 Tir 1303 (5 Dhu al-Hijja 1342 AH)"),
        "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-19-dc1b86": (58, "Year 3 · No. 19 · 21 Tir 1303 (9 Dhu al-Hijja 1342 AH)"), "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-2-db7ea3": (59, "No. 2 · 12 Farvardin 1302 (26 Shaban 1342 AH)"), "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-20-3dd2e1": (60, "Year 3 · No. 20 · 29 Tir 1303 (17 Dhu al-Hijja 1342 AH)"),
        "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-21-5b874d": (61, "Year 3 · No. 21 · 4 Mordad 1303 (25 Dhu al-Hijja 1342 AH)"), "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-22-1aa70c": (62, "Year 3 · No. 22 · 7 Mordad 1303 (28 Dhu al-Hijja 1342 AH)"), "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-23-1a730f": (63, "Year 3 · No. 23 · 11 Mordad 1303 (30 Dhu al-Hijja 1342 AH)"),
        "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-24-6422f4": (64, "Year 3 · No. 24 · 14 Mordad 1303 (3 Muharram 1342 AH)"), "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-25-fefba4": (65, "Year 3 · No. 25 · 28 Mordad 1303 (17 Muharram 1342 AH)"), "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-26-376af2": (66, "Year 3 · No. 26 · 32 Mordad 1303 (21 Muharram 1342 AH)"),
        "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-27-dc477c": (67, "Year 3 · No. 27 · 3 Shahrivar 1303 (24 Muharram 1343 AH)"), "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-28-98b087": (68, "Year 3 · No. 28 · 7 Shahrivar 1303 (28 Muharram 1343 AH)"), "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-29-faeb94": (69, "Year 3 · No. 29 · 10 Shahrivar 1303 (2 Safar 1343 AH)"),
        "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-3-47aa4c": (70, "No. 3 · 19 Farvardin 1302 (3 Ramadan 1342 AH)"), "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-30-986e51": (71, "Year 3 · No. 30 · 17 Shahrivar 1303 (9 Safar 1343 AH)"), "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-31-afaea6": (72, "Year 3 · No. 31 · 21 Shahrivar 1303 (13 Safar 1343 AH)"),
        "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-32-6fdab3": (73, "Year 3 · No. 32 · 5 Mehr 1303 (27 Safar 1343 AH)"), "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-33-09c151": (74, "Year 3 · No. 33 · 12 Mehr 1303 (5 Rabi al-Awwal 1343 AH)"), "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-34-b5de86": (75, "Year 3 · No. 34 · 15 Mehr 1303 (8 Rabi al-Awwal 1343 AH)"),
        "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-35-5c9750": (76, "Year 3 · No. 35 · 19 Mehr 1303 (12 Rabi al-Awwal 1343 AH)"), "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-36-1c261d": (77, "Year 3 · No. 36 · 22 Mehr 1303 (15 Rabi al-Awwal 1343 AH)"), "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-37-68752d": (78, "Year 3 · No. 37 · 26 Mehr 1303 (19 Rabi al-Awwal 1343 AH)"),
        "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-38-ccac36": (79, "Year 3 · No. 38 · 29 Mehr 1303 (22 Rabi al-Awwal 1343 AH)"), "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-39-6a0f8f": (80, "Year 3 · No. 39 · 2 Aban 1303 (26 Rabi al-Awwal 1343 AH)"), "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-4-e9488a": (81, "No. 4 · 23 Farvardin 1302 (7 Ramadan 1342 AH)"),
        "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-40-33f925": (82, "Year 3 · No. 40 · 5 Aban 1303 (29 Rabi al-Awwal 1343 AH)"), "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-41-06f77c": (83, "Year 3 · No. 41 · 9 Aban 1303 (3 Rabi al-Thani 1343 AH)"), "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-42-c3959e": (84, "Year 3 · No. 42 · 12 Aban 1303 (6 Rabi al-Thani 1343 AH)"),
        "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-43-984c95": (85, "Year 3 · No. 43 · 16 Aban 1303 (10 Rabi al-Thani 1343 AH)"), "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-44-8cf3c3": (86, "Year 3 · No. 44 · 19 Aban 1303 (13 Rabi al-Thani 1343 AH)"), "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-45-736b40": (87, "Year 3 · No. 45 · 23 Aban 1303 (17 Rabi al-Thani 1343 AH)"),
        "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-46-f174d9": (88, "Year 3 · No. 46 · 27 Aban 1303 (20 Rabi al-Thani 1343 AH)"), "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-47-58efad": (89, "Year 3 · No. 47 · 31 Aban 1303 (24 Rabi al-Thani 1343 AH)"), "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-48-c5309e": (90, "Year 3 · No. 48 (27 Rabi al-Thani 1343 AH)"),
        "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-49-4f20ae": (91, "Year 3 · No. 49 · 7 Azar 1303 (2 Jumada al-Ula 1343 AH)"), "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-5-31efb4": (92, "No. 5 · 26 Farvardin 1302 (10 Ramadan 1342 AH)"), "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-50-7b8566": (93, "Year 3 · No. 50 · 10 Azar 1303 (5 Jumada al-Ula 1343 AH)"),
        "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-51-eb0295": (94, "Year 3 · No. 51 · 14 Azar 1303 (9 Jumada al-Ula 1343 AH)"), "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-6-8ab27b": (95, "Year 3 · No. 6 · 28 Ordibehesht 1302 (11 Shawwal 1342 AH)"), "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-7-57f335": (96, "Year 3 · No. 7 · 31 Ordibehesht 1302 (15 Shawwal 1342 AH)"),
        "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-8-ccbae3": (97, "Year 3 · No. 8 · 3 Khordad 1303 (19 Shawwal 1342 AH)"), "1300-ta-1305-issues-536c62-nahid-3-0bb469-1303-no-9-245636": (98, "Year 3 · No. 9 · 11 Khordad 1303 (29 Shawwal 1342 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-1-bd3de2": (99, "No. 1 · 14 Tir 1304 (13 Dhu al-Hijja 1343 AH)"),
        "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-10-8f2624": (100, "Year 1 · No. 10 · 24 Mordad 1304 (24 Muharram 1344 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-11-cb5486": (101, "Year 1 · No. 11 · 27 Mordad 1304 (27 Muharram 1344 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-12-fa4408": (102, "Year 1 · No. 12 · 31 Mordad 1304 (2 Safar 1344 AH)"),
        "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-13-26d335": (103, "Year 1 · No. 13 · 4 Shahrivar 1304 (5 Safar 1344 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-14-e99d43": (104, "Year 1 · No. 14 · 8 Shahrivar 1304 (9 Safar 1344 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-15-76e9ea": (105, "Year 1 · No. 15 · 10 Shahrivar 1304 (12 Safar 1344 AH)"),
        "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-16-8ea936": (106, "Year 1 · No. 16 · 14 Shahrivar 1304 (16 Safar 1344 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-17-4ad24e": (107, "No. 17 · 17 Shahrivar 1304 (19 Safar 1344 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-18-6d526d": (108, "Year 1 · No. 18 · 21 Shahrivar 1304 (23 Safar 1344 AH)"),
        "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-19-61a89f": (109, "Year 5 · No. 19 · 25 Shahrivar 1304 (26 Safar 1344 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-2-7014f3": (110, "Year 1 · No. 2 · 16 Tir 1304 (15 Dhu al-Hijja 1343 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-20-2ccc35": (111, "Year 5 · No. 20 · 29 Shahrivar 1304 (30 Safar 1344 AH)"),
        "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-21-e6b154": (112, "Year 5 · No. 21 · 31 Shahrivar 1304 (4 Rabi al-Awwal 1344 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-22-3618a0": (113, "Year 5 · No. 22 · 23 Aban 1304 (27 Rabi al-Thani 1344 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-23-9c9d7d": (114, "Year 5 · No. 23 · 26 Aban 1304 (30 Rabi al-Thani 1344 AH)"),
        "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-24-7d0e19": (115, "Year 5 · No. 24 · 30 Aban 1304 (4 Jumada al-Ula 1344 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-25-ae6273": (116, "Year 5 · No. 25 · 3 Azar 1304 (7 Jumada al-Ula 1344 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-26-8073dc": (117, "Year 5 · No. 26 · 7 Azar 1304 (11 Jumada al-Ula 1344 AH)"),
        "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-27-ae6a5e": (118, "Year 5 · No. 27 · 14 Azar 1304 (18 Jumada al-Ula 1344 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-28-d3ee98": (119, "Year 5 · No. 28 · 17 Azar 1304 (21 Jumada al-Ula 1344 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-29-dc2d82": (120, "Year 5 · No. 29 · 21 Azar 1304 (25 Jumada al-Ula 1344 AH)"),
        "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-3-56b86e": (121, "Year 1 · No. 3 · 20 Tir 1304 (19 Dhu al-Hijja 1343 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-30-ecd244": (122, "Year 5 · No. 30 · 24 Azar 1304 (28 Jumada al-Ula 1344 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-31-01e4e8": (123, "Year 5 · No. 31 · 28 Azar 1304 (3 Jumada al-Thani 1344 AH)"),
        "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-32-1c00e1": (124, "Year 5 · No. 32 · 1 Dey 1304 (6 Jumada al-Thani 1344 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-33-a88e49": (125, "Year 5 · No. 33 · 5 Dey 1304 (10 Jumada al-Thani 1344 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-34-c1e9f0": (126, "Year 5 · No. 34 · 8 Dey 1304 (13 Jumada al-Thani 1344 AH)"),
        "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-35-40fa08": (127, "Year 5 · No. 35 · 12 Dey 1304 (17 Jumada al-Thani 1344 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-36-15ba5d": (128, "Year 5 · No. 36 · 15 Dey 1304 (20 Jumada al-Thani 1344 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-37-df5c48": (129, "Year 5 · No. 37 · 19 Dey 1304 (24 Jumada al-Thani 1344 AH)"),
        "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-38-d45f93": (130, "Year 5 · No. 38 · Dey 1304 (27 Jumada al-Thani 1344 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-39-89c5fb": (131, "Year 5 · No. 39 · 26 Dey 1304 (1 Rajab 1344 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-4-663530": (132, "Year 1 · No. 4 · 23 Tir 1304 (22 Dhu al-Hijja 1343 AH)"),
        "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-40-dc1316": (133, "Year 5 · No. 40 · 3 Bahman 1304 (8 Rajab 1344 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-41-138975": (134, "Year 5 · No. 41 · 7 Bahman 1304 (11 Rajab 1344 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-42-a3443a": (135, "Year 5 · No. 42 · 10 Bahman 1304 (15 Rajab 1344 AH)"),
        "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-43-01d907": (136, "Year 5 · No. 43 · 13 Bahman 1304 (18 Rajab 1344 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-44-fdc334": (137, "Year 5 · No. 44 · 17 Bahman 1304 (22 Rajab 1344 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-45-a970d2": (138, "Year 5 · No. 45 · 20 Bahman 1304 (25 Rajab 1344 AH)"),
        "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-46-e3b0bf": (139, "Year 5 · No. 46 · 24 Bahman 1304 (29 Rajab 1344 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-47-2760e4": (140, "Year 5 · No. 47 · 27 Bahman 1304 (3 Shaban 1344 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-48-6fc0d8": (141, "Year 5 · No. 48 · 1 Esfand 1304 (7 Shaban 1344 AH)"),
        "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-49-93dcb5": (142, "Year 5 · No. 49 · 4 Esfand 1304 (10 Shaban 1344 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-5-6c3f99": (143, "Year 1 · No. 5 · 27 Tir 1304 (26 Dhu al-Hijja 1343 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-50-ea0caa": (144, "Year 5 · No. 50 · 8 Esfand 1304 (14 Shaban 1344 AH)"),
        "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-51-65402f": (145, "Year 5 · No. 51 · 11 Esfand 1304 (17 Shaban 1344 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-52-393032": (146, "Year 5 · No. 52 · 15 Esfand 1304 (21 Shaban 1344 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-53-ab9e6e": (147, "Year 5 · No. 53 · 22 Esfand 1304 (28 Shaban 1344 AH)"),
        "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-54-a08568": (148, "Year 5 · No. 54 · 29 Esfand 1304 (5 Ramadan 1344 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-55-6765a8": (149, "Year 5 · No. 55 · 9 Farvardin 1305 (15 Ramadan 1344 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-56-bf6eb4": (150, "No. 56 · 13 Farvardin (19 Ramadan AH)"),
        "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-58-570b05": (151, "No. 58 · 23 Farvardin (29 Ramadan AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-59-425cab": (152, "No. 59 · 30 Farvardin (7 Shawwal AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-6-fc66d4": (153, "Year 1 · No. 6 · 30 Tir 1304 (29 Dhu al-Hijja 1343 AH)"),
        "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-60-49fe73": (154, "Year 5 · No. 60 · 3 Ordibehesht 1305 (11 Shawwal 1344 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-61-47c24d": (155, "Year 5 · No. 61 · 10 Ordibehesht 1305 (18 Shawwal 1344 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-62-caf649": (156, "Year 5 · No. 62 · 13 Ordibehesht 1305 (21 Shawwal 1344 AH)"),
        "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-63-45526a": (157, "Year 5 · No. 63 · 17 Ordibehesht 1305 (25 Shawwal 1344 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-64-773486": (158, "Year 5 · No. 64 · 24 Ordibehesht 1305 (2 Dhu al-Qada 1344 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-65-0d6534": (159, "Year 5 · No. 65 · 27 Ordibehesht 1305 (5 Dhu al-Qada 1344 AH)"),
        "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-66-ea0926": (160, "Year 5 · No. 66 · 31 Ordibehesht 1305 (9 Dhu al-Qada 1344 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-67-d17a7e": (161, "Year 5 · No. 67 · 14 Khordad 1305 (23 Dhu al-Qada 1344 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-68-b72120": (162, "Year 5 · No. 68 · 21 Khordad 1305 (1 Dhu al-Hijja 1344 AH)"),
        "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-69-1b1644": (163, "Year 5 · No. 69 · 24 Khordad 1305 (4 Dhu al-Hijja 1344 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-7-652049": (164, "Year 1 · No. 7 · 3 Mordad 1304 (3 Muharram 1344 AH)"), "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-70-d745de": (165, "Year 5 · No. 70 · 28 Khordad 1305 (8 Dhu al-Hijja 1344 AH)"),
        "1300-ta-1305-issues-536c62-nahid-4---5-27a7c6-1304-05-no-8-a14294": (166, "Year 1 · No. 8 · 6 Mordad 1304 (6 Muharram 1344 AH)"), "t1305sh-d5882f-01-21660-split": (167, "21 Tir 1305 (2 Muharram 1345 AH)"), "t1305sh-d5882f-01-21661-split": (168, "25 Tir 1305 (6 Muharram 1345 AH)"),
        "t1305sh-d5882f-01-21663-split": (170, "No. 8 · 8 Mordad (20 Muharram 1345 AH)"), "t1305sh-d5882f-01-21664-split": (171, "Year 6 · No. 9 · 15 Mordad (27 Muharram 1345 AH)"), "t1305sh-d5882f-01-21665-split": (172, "Year 6 · No. 10 · 25 Mordad (8 Safar 1345 AH)"),
        "t1305sh-d5882f-01-21666-split": (173, "Year 6 · No. 11 · 29 Mordad (12 Safar 1345 AH)"), "t1305sh-d5882f-01-21667-split": (174, "Year 6 · No. 12 · 1 Shahrivar (15 Safar 1345 AH)"), "t1305sh-d5882f-01-21668-split": (175, "Year 6 · 8 Shahrivar (22 Safar 1345 AH)"),
        "t1305sh-d5882f-01-21669-split": (176, "Year 6 · No. 14 · 12 Shahrivar (26 Safar 1345 AH)"), "t1305sh-d5882f-01-21670-split": (177, "Year 6 · No. 15 · 19 Shahrivar (3 Rabi al-Awwal 1345 AH)"), "t1305sh-d5882f-01-21673-split": (180, "Year 6 · No. 18 · 9 Mehr (24 Rabi al-Awwal 1345 AH)"),
        "t1305sh-d5882f-01-21674-split": (181, "Year 6 · No. 19 · 12 Mehr (27 Rabi al-Awwal 1345 AH)"), "t1305sh-d5882f-01-21675-split": (182, "Year 6 · No. 20 · 16 Mehr (1 Rabi al-Thani 1345 AH)"), "t1305sh-d5882f-01-21676-split": (183, "Year 6 · No. 21 · 19 Mehr (4 Rabi al-Thani 1345 AH)"),
        "t1305sh-d5882f-01-21677-split": (184, "Year 6 · 23 Mehr (8 Rabi al-Thani 1345 AH)"), "t1305sh-d5882f-01-21678-split": (185, "Year 6 · No. 23 · 26 Mehr (11 Rabi al-Thani 1345 AH)"), "t1305sh-d5882f-01-21679-split": (186, "Year 6 · No. 24 · 30 Mehr (15 Rabi al-Thani 1345 AH)"),
        "t1305sh-d5882f-01-21680-split": (187, "No. 25 · 3 Aban (18 Rabi al-Thani 1345 AH)"), "t1305sh-d5882f-01-21684-split": (191, "Year 6 · No. 29 · 17 Aban (3 Jumada al-Ula 1345 AH)"), "t1305sh-d5882f-01-21685-split": (192, "Year 6 · No. 30 · 21 Aban (7 Jumada al-Ula 1345 AH)"),
        "t1305sh-d5882f-01-21686-split": (193, "Year 6 · No. 31 · 24 Aban (10 Jumada al-Ula 1345 AH)"), "t1305sh-d5882f-01-21687-split": (194, "Year 6 · No. 32 · 28 Aban (14 Jumada al-Ula 1345 AH)"), "t1305sh-d5882f-01-21688-split": (195, "Year 6 · No. 33 · 1 Azar (17 Jumada al-Ula 1345 AH)"),
        "t1305sh-d5882f-01-21689-split": (196, "Year 6 · No. 34 · 5 Azar (21 Jumada al-Ula 1345 AH)"), "t1305sh-d5882f-01-21690-split": (197, "Year 6 · No. 35 · 8 Azar (24 Jumada al-Ula 1345 AH)"), "t1305sh-d5882f-01-21691-split": (198, "Year 6 · No. 36 · 12 Azar (28 Jumada al-Ula 1345 AH)"),
        "t1305sh-d5882f-01-21692-split": (199, "Year 6 · No. 37 · 15 Azar (1 Jumada al-Thani 1345 AH)"), "t1305sh-d5882f-01-21693-split": (200, "Year 6 · No. 38 · 23 Azar (8 Jumada al-Thani 1345 AH)"), "t1305sh-d5882f-01-21694-split": (201, "Year 6 · No. 39 · 26 Azar 1035 (12 Jumada al-Thani AH)"),
        "t1305sh-d5882f-01-21695-split": (202, "Year 6 · No. 40 · 29 Azar 1035 (15 Jumada al-Thani AH)"), "t1305sh-d5882f-01-21696-split": (203, "Year 6 · No. 41 · 3 Dey 1035 (19 Jumada al-Thani AH)"), "t1305sh-d5882f-01-21697-split": (204, "Year 6 · No. 42 · 6 Dey 1035 (22 Jumada al-Thani AH)"),
        "t1305sh-d5882f-01-21698-split": (205, "Year 6 · No. 43 · 10 Dey 1305 (26 Jumada al-Thani 1345 AH)"), "t1305sh-d5882f-01-21699-split": (206, "Year 6 · No. 44 · 13 Dey 1305 (28 Jumada al-Thani 1345 AH)"), "t1305sh-d5882f-01-21700-split": (207, "Year 6 · No. 45 · 17 Dey 1305 (3 Rajab 1345 AH)"),
        "t1305sh-d5882f-01-21701-split": (208, "Year 6 · No. 46 · 20 Dey 1305 (6 Rajab 1345 AH)"), "t1305sh-d5882f-01-21702-split": (209, "Year 6 · No. 47 · 24 Dey 1305 (10 Rajab 1345 AH)"), "t1305sh-d5882f-01-21703-split": (210, "Year 6 · No. 48 · 1 Bahman 1305 (17 Rajab 1345 AH)"),
        "t1305sh-d5882f-01-21704-split": (211, "Year 6 · No. 48 · 4 Bahman 1305 (20 Rajab 1345 AH)"), "t1305sh-d5882f-01-21705-split": (212, "Year 6 · No. 50 · 8 Bahman 1305 (24 Rajab 1345 AH)"), "t1305sh-d5882f-01-21706-split": (213, "Year 6 · No. 51 · 11 Bahman 1305 (27 Rajab 1345 AH)"),
        "t1305sh-d5882f-01-21707-split": (214, "Year 6 · No. 52 · 15 Bahman 1305 (2 Shaban 1345 AH)"), "t1305sh-d5882f-01-21708-split": (215, "Year 6 · No. 53 · 18 Bahman 1305 (5 Shaban 1345 AH)"), "t1305sh-d5882f-01-21709-split": (216, "Year 6 · No. 54 · 22 Bahman 1305 (9 Shaban 1345 AH)"),
        "t1305sh-d5882f-01-21710-split": (217, "Year 6 · No. 55 · 25 Bahman 1305 (12 Shaban 1345 AH)"), "t1305sh-d5882f-01-21711-split": (218, "Year 6 · No. 56 · 29 Bahman 1305 (16 Shaban 1345 AH)"), "t1305sh-d5882f-01-21712-split": (219, "Year 6 · No. 57 · 2 Esfand 1305 (19 Shaban 1345 AH)"),
        "t1305sh-d5882f-01-21713-split": (220, "Year 6 · No. 58 · 6 Esfand 1305 (23 Shaban 1345 AH)"), "t1305sh-d5882f-01-21714-split": (221, "Year 6 · No. 59 · 9 Esfand 1305 (26 Shaban 1345 AH)"), "t1305sh-d5882f-01-21715-split": (222, "Year 6 · No. 60 · 13 Esfand 1305 (1 Ramadan 1345 AH)"),
        "t1305sh-d5882f-01-21716-split": (223, "Year 6 · No. 61 · 16 Esfand 1305 (3 Ramadan 1345 AH)"), "t1305sh-d5882f-01-21717-split": (224, "Year 6 · No. 26 · 20 Esfand 1305 (8 Ramadan 1345 AH)"), "t1305sh-d5882f-01-21718-split": (225, "Year 6 · No. 63 · 23 Esfand 1305 (11 Ramadan 1345 AH)"),
        "t1305sh-d5882f-01-21719-split": (226, "Year 6 · No. 63 · 27 Esfand 1305 (15 Ramadan 1345 AH)"), "t1305sh-d5882f-01-39395": (227, "Year 6 · No. 53 · 18 Bahman 1305 (5 Shaban 1345 AH)"), "t1306sh-00014-7-32-85f0b9": (228, "Year 7 · No. 32 · 2 Aban 1306 (28 Rabi al-Akhir 1346 AH)"),
        "t1306sh-00014-7-33-9cd325": (229, "Year 7 · No. 33 · 6 Aban 1306 (3 Jumada al-Ula 1346 AH)"), "t1306sh-00014-7-34-aceb5f": (230, "Year 7 · No. 34 · 9 Aban 1306 (6 Jumada al-Ula 1346 AH)"), "t1306sh-00014-7-35-cd1727": (231, "Year 7 · No. 35 · 13 Aban 1306 (9 Jumada al-Ula 1346 AH)"),
        "t1306sh-00014-7-36-fdc122": (232, "Year 7 · No. 36 · 16 Aban 1306 (13 Jumada al-Ula 1346 AH)"), "t1306sh-00014-7-37-5925af": (233, "Year 7 · No. 37 · 20 Aban 1306 (16 Jumada al-Ula 1346 AH)"), "t1306sh-00014-7-38-8ece51": (234, "Year 7 · No. 38 · 23 Aban 1306 (21 Jumada al-Ula 1346 AH)"),
        "t1306sh-00014-7-39-66a74c": (235, "Year 7 · No. 39 · 27 Aban 1306 (24 Jumada al-Ula 1346 AH)"), "t1306sh-00014-7-40-b29dc1": (236, "Year 7 · No. 40 · 30 Aban 1306 (27 Jumada al-Ula 1346 AH)"), "t1306sh-00014-7-41-547a3d": (237, "Year 7 · No. 41 · 4 Azar 1306 (1 Jumada al-Thani 1346 AH)"),
        "t1306sh-00014-7-42-e54903": (238, "Year 7 · No. 42 · 7 Azar 1306 (4 Jumada al-Thani 1346 AH)"), "t1306sh-00014-7-43-f54c63": (239, "Year 7 · No. 43 · 11 Azar 1306 (8 Jumada al-Thani 1346 AH)"), "t1306sh-00014-7-44-dc7ff0": (240, "Year 7 · No. 44 · 14 Azar 1306 (11 Jumada al-Thani 1346 AH)"),
        "t1306sh-00014-7-45-ea9550": (241, "Year 7 · No. 45 · 17 Azar 1306 (14 Jumada al-Thani 1346 AH)"), "t1306sh-00014-7-46-053eec": (242, "Year 7 · No. 46 · 21 Azar 1306 (18 Jumada al-Thani 1346 AH)"), "t1306sh-00014-7-47-9b338a": (243, "Year 7 · No. 47 · 28 Azar 1306 (25 Jumada al-Thani 1346 AH)"),
        "t1306sh-00014-7-48-7afc3d": (244, "Year 7 · No. 48 · 23 Dey 1306 (21 Rajab 1346 AH)"), "t1306sh-00014-7-49-7bf436": (245, "Year 7 · No. 49 · 26 Dey 1306 (23 Rajab 1346 AH)"), "t1306sh-00014-7-50-b611bc": (246, "Year 7 · No. 50 · 30 Dey 1306 (27 Rajab 1346 AH)"),
        "t1306sh-00014-7-51-97d585": (247, "Year 7 · No. 51 · 3 Bahman 1306 (30 Rajab 1346 AH)"), "t1306sh-00014-7-52-c40a0f": (248, "Year 7 · No. 52 · 7 Bahman 1306 (4 Shaban 1346 AH)"), "t1306sh-00014-7-53-3a9498": (249, "Year 7 · No. 53 · 12 Esfand 1306 (10 Ramadan 1346 AH)"),
        "t1306sh-00014-7-54-97e0f6": (250, "Year 7 · No. 54 · 15 Esfand 1306 (13 Ramadan 1346 AH)"), "t1306sh-00014-7-55-6c1d1f": (251, "Year 7 · No. 55 · 19 Esfand 1306 (17 Ramadan 1346 AH)"), "t1306sh-00014-7-56-5ba49a": (252, "Year 7 · 27 Esfand 1306 (24 Ramadan 1346 AH)"),
        "t1306sh-00014-7-57-005b2d": (253, "Year 7 · No. 57 · 29 Esfand 1306 (27 Ramadan 1346 AH)"), "t1306sh-00014-7-59-112aa4": (254, "Year 7 · No. 59 · 21 Farvardin 1307 (19 Shawwal 1346 AH)"), "t1306sh-00014-7-60-990a6b": (255, "Year 7 · No. 60 · 25 Farvardin 1307 (23 Shawwal 1346 AH)"),
        "t1306sh-00014-7-61-9d9958": (256, "Year 7 · No. 61 · 28 Farvardin 1307 (26 Shawwal 1346 AH)"), "t1306sh-00014-7-62-e33d5a": (257, "Year 7 · No. 63 · 4 Ordibehesht 1307 (3 Dhu al-Qada 1346 AH)"), "t1306sh-00014-7-63-7a2a94": (258, "Year 7 · No. 63 · 4 Ordibehesht 1307 (3 Dhu al-Qada 1346 AH)"),
        "t1307sh-00001": (259, "Year 8 · No. 1 · 2 Tir 1307 (4 Muharram 1346 AH)"), "t1307sh-00002": (260, "Year 8 · No. 2 · 12 Tir 1307 (15 Muharram 1347 AH)"), "t1307sh-00003": (261, "Year 8 · No. 3 · 16 Tir 1307 (19 Muharram 1347 AH)"),
        "t1307sh-00004": (262, "Year 8 · No. 4 · 6 Mordad 1307 (10 Safar 1347 AH)"), "t1307sh-00005": (263, "Year 8 · No. 5 · 9 Mordad 1307 (13 Safar 1347 AH)"), "t1307sh-00006": (264, "Year 8 · No. 6 · 13 Mordad 1307 (17 Safar 1347 AH)"),
        "t1307sh-00007": (265, "Year 8 · No. 7 · 20 Mordad 1307 (24 Safar 1347 AH)"), "t1307sh-00008": (266, "Year 8 · No. 8 · 23 Mordad 1307 (27 Safar 1347 AH)"), "t1307sh-00009": (267, "Year 8 · No. 9 · 30 Mordad 1307 (5 Rabi al-Awwal 1347 AH)"),
        "t1307sh-00010": (268, "Year 8 · 3 Shahrivar 1307 (9 Rabi al-Awwal 1347 AH)"), "t1307sh-00011": (269, "Year 8 · No. 11 · 6 Shahrivar 1307 (12 Rabi al-Awwal 1347 AH)"), "t1307sh-00012": (270, "Year 8 · No. 12 · 10 Shahrivar 1307 (16 Rabi al-Awwal 1347 AH)"),
        "t1307sh-00013": (271, "Year 8 · No. 13 · 13 Shahrivar 1307 (19 Rabi al-Awwal 1347 AH)"), "t1307sh-00014": (272, "Year 8 · No. 14 · 17 Shahrivar 1307 (23 Rabi al-Awwal 1347 AH)"), "t1307sh-00015": (273, "Year 8 · No. 15 · 20 Shahrivar 1307 (26 Rabi al-Awwal 1347 AH)"),
        "t1307sh-00016": (274, "Year 8 · No. 16 · 24 Shahrivar 1307 (30 Rabi al-Awwal 1347 AH)"), "t1307sh-00017": (275, "Year 8 · No. 17 · 27 Shahrivar 1307 (3 Rabi al-Thani 1347 AH)"), "t1307sh-00018": (276, "Year 8 · No. 18 · 31 Shahrivar 1307 (7 Rabi al-Thani 1347 AH)"),
        "t1307sh-00019": (277, "Year 8 · No. 19 · 3 Mehr 1307 (10 Rabi al-Thani 1347 AH)"), "t1307sh-00020": (278, "Year 8 · No. 20 · 7 Mehr 1307 (14 Rabi al-Thani 1347 AH)"), "t1307sh-00021": (279, "Year 8 · No. 21 · 10 Mehr 1307 (17 Rabi al-Thani 1347 AH)"),
        "t1307sh-00022": (280, "Year 8 · No. 22 · 14 Mehr 1307 (21 Rabi al-Thani 1347 AH)"), "t1307sh-00023": (281, "Year 8 · No. 23 · 17 Mehr 1307 (24 Rabi al-Thani 1347 AH)"), "t1307sh-00024": (282, "Year 8 · No. 24 · 21 Mehr 1307 (28 Rabi al-Thani 1347 AH)"),
        "t1307sh-00025": (283, "Year 8 · No. 25 · 24 Mehr 1307 (1 Jumada al-Ula 1347 AH)"), "t1307sh-00026": (284, "Year 8 · No. 26 · 28 Mehr 1307 (5 Jumada al-Ula 1347 AH)"), "t1307sh-00027": (285, "Year 8 · No. 27 · 1 Aban 1307 (7 Jumada al-Ula 1347 AH)"),
        "t1307sh-00079": (286, "Year 7 · No. 79 · 29 Khordad 1307 (30 Dhu al-Hijja 1346 AH)"), "t1307sh-8-30-2cba83": (287, "Year 8 · No. 30 · 12 Aban 1307 (16 Jumada al-Ula 1347 AH)"), "t1307sh-zamime10": (288, "No. 10 · 3 Shahrivar 1307 (9 Rabi al-Awwal 1347 AH)"),
        "t1312sh-00001": (289, "Year 10 · No. 1 · 19 Ordibehesht 1312 (14 Muharram 1352 AH)"), "t1312sh-00002": (290, "Year 10 · No. 2 · 23 Ordibehesht 1312 (18 Muharram 1352 AH)"), "t1312sh-00003": (291, "Year 10 · No. 3 · 26 Ordibehesht 1312 (21 Muharram 1352 AH)"),
        "t1312sh-00004": (292, "Year 10 · No. 4 · 30 Ordibehesht 1312 (25 Muharram 1352 AH)"), "t1312sh-00005-karname-815e33": (293, "31 Tir 1312 (28 Rabi al-Awwal 1352 AH)"), "t1320sh-00001": (294, "Year 1 · No. 1 (15 Dhu al-Hijja 1360 AH)"),
        "t1320sh-00001m": (295, "Year 1 · No. 1 (15 Dhu al-Hijja 1360 AH)"), "t1320sh-00002": (296, "Year 1 · No. 2 · 16 Dey 1320"), "t1320sh-00003": (297, "Year 1 · No. 3 · 20 Dey 1320"),
        "t1320sh-00004": (298, "Year 1 · No. 4 · 23 Dey 1320"), "t1320sh-00005": (299, "Year 1 · No. 5 · 27 Dey 1320"), "t1320sh-00006": (300, "Year 1 · No. 6 · 30 Dey 1320"),
        "t1320sh-00007": (301, "Year 1 · No. 7 · 4 Bahman 1320"), "t1320sh-00008": (302, "Year 1 · No. 8 · 11 Bahman 1320"), "t1320sh-00009": (303, "Year 1 · 14 Bahman 1320"),
        "t1320sh-00010": (304, "Year 1 · No. 10 · 18 Bahman 1320"), "t1320sh-00011": (305, "Year 1 · No. 11 · 21 Bahman 1320"), "t1320sh-00012": (306, "Year 1 · No. 12 · 25 Bahman 1320"),
        "t1320sh-00013": (307, "Year 1 · No. 13 · 28 Bahman 1320"), "t1320sh-00014": (308, "Year 1 · No. 14 · 2 Esfand 1320"), "t1320sh-00015": (309, "Year 1 · No. 15 · 5 Esfand 1320"),
        "t1320sh-00016": (310, "Year 1 · No. 16 · 9 Esfand 1320"), "t1320sh-00017": (311, "Year 1 · No. 17 · 12 Esfand 1320"), "t1320sh-00018": (312, "Year 1 · No. 18 · 16 Esfand 1320"),
        "t1320sh-00019": (313, "Year 1 · No. 19 · 19 Esfand 1320"), "t1320sh-00020": (314, "Year 1 · No. 20 · 23 Esfand 1320"), "t1321sh-00005": (319, "No. 5 · 14 Shahrivar 1321"),
        "t1321sh-00022": (321, "Year 1 · No. 22 · 8 Farvardin 1321"), "t1321sh-00023": (322, "Year 1 · No. 23 · 11 Farvardin 1321"), "t1321sh-00024": (323, "Year 1 · No. 24 · 18 Farvardin 1321"),
        "t1321sh-00026": (325, "Year 1 · No. 26 · 25 Farvardin 1321"), "t1321sh-00027": (326, "Year 1 · No. 27 · 29 Farvardin 1321"), "t1321sh-00028": (327, "Year 1 · No. 28 · 1 Ordibehesht 1321"),
        "t1321sh-00030": (329, "Year 1 · No. 30 · 8 Ordibehesht 1321"), "t1321sh-00031": (330, "Year 1 · No. 31 · 13 Ordibehesht 1321"), "t1321sh-00032": (331, "No. 32 · 15 Ordibehesht 1321"),
        "t1321sh-00033": (332, "No. 33 · 19 Ordibehesht 1321"), "t1321sh-00034": (333, "No. 34 · 22 Ordibehesht 1321"), "t1321sh-00035": (334, "No. 35 · 26 Ordibehesht 1321"),
        "t1321sh-00036": (335, "No. 36 · 29 Ordibehesht 1321"), "t1321sh-00037": (336, "No. 37 · 2 Khordad 1321"), "t1321sh-00038": (337, "No. 38 · 5 Khordad 1321"),
        "t1321sh-00039": (338, "No. 39 · 9 Khordad 1321"), "t1321sh-00040": (339, "No. 40 · 13 Khordad 1321"), "t1321sh-00041": (340, "No. 41 · 16 Khordad 1321"),
        "t1321sh-00042": (341, "No. 42 · 19 Khordad 1321"), "t1321sh-00043": (342, "No. 43 · 23 Khordad 1321"), "t1321sh-00044": (343, "No. 44 · 26 Khordad 1321"),
        "t1321sh-00045": (344, "No. 45 · 30 Khordad 1321"), "t1321sh-00046": (345, "No. 46 · 2 Tir 1321"), "t1321sh-00047": (346, "No. 47 · 6 Tir 1321"),
        "t1321sh-00048": (347, "No. 48 · 9 Tir 1321"), "t1321sh-00049": (348, "No. 49 · 13 Tir 1321"), "t1321sh-00050": (349, "No. 50 · 16 Tir 1321"),
        "t1321sh-00051": (350, "No. 51 · 20 Tir 1321"), "t1321sh-00052": (351, "No. 52 · 23 Tir 1321"), "t1321sh-00053": (352, "No. 53 · 27 Tir 1321"),
        "t1321sh-00054": (353, "No. 54 · 30 Tir 1321"), "t1321sh-00055": (354, "No. 55 · 3 Mordad 1321"), "t1321sh-00056": (355, "No. 56 · 7 Mordad 1321"),
        "t1321sh-00057": (356, "No. 57 · 10 Mordad 1321"), "t1321sh-00058": (357, "No. 58 · 13 Mordad 1321"), "t1321sh-00059": (358, "No. 59 · 17 Mordad 1321"),
        "t1321sh-00060": (359, "No. 60 · 27 Mordad 1321"), "t1321sh-00061": (360, "No. 61 · 31 Mordad 1321"), "t1321sh-00062": (361, "No. 62 · 3 Shahrivar 1321"),
        "t1321sh-00063": (362, "No. 63 · 7 Shahrivar 1321"), "t1321sh-00064": (363, "No. 64 · 10 Shahrivar 1321"), "t1321sh-00065": (364, "No. 65 · 2 Aban 1321"),
        "t1321sh-00066": (365, "No. 66 · 5 Aban 1321"), "t1321sh-00067": (366, "No. 67 · 9 Aban 1321"), "t1321sh-00069": (368, "No. 69 · 16 Aban 1321"),
        "t1321sh-00070": (369, "No. 70 · 19 Aban 1321"), "t1321sh-00071": (370, "No. 71 · 23 Aban 1321"), "t1321sh-00072": (371, "No. 72 · 26 Aban 1321"),
        "t1321sh-00073": (372, "No. 73 · 30 Aban 1321"), "t1321sh-00074": (373, "No. 74 · 3 Azar 1321"), "t1321sh-00075": (374, "No. 75 · 7 Azar 1321"),
        "t1321sh-00076": (375, "No. 76 · 10 Azar 1321"), "t1321sh-00077": (376, "No. 77 · 14 Azar 1321"), "t1321sh-00078": (377, "No. 78 · 17 Azar 1321"),
        "t1322sh-00058": (378, "Year 24 · No. 58 · 8 Azar"), "t1322sh-00059": (379, "Year 24 · No. 59 · 13 Azar"), "t1322sh-00060": (380, "Year 24 · No. 60 · 15 Azar"),
        "t1322sh-00061": (381, "Year 24 · No. 61 · 22 Azar"), "t1322sh-15-15215": (382, "Year 24 · No. 1 · 1 Farvardin"), "t1322sh-15-15216": (383, "Year 24 · No. 2 · 16 Farvardin"),
        "t1322sh-15-15217": (384, "Year 24 · No. 3 · 20 Farvardin"), "t1322sh-15-15218": (385, "Year 24 · No. 4 · 23 Farvardin"), "t1322sh-15-15219": (386, "Year 24 · No. 5 · 27 Farvardin"),
        "t1322sh-15-15220": (387, "Year 24 · No. 6 · 30 Farvardin"), "t1322sh-15-15222": (389, "Year 24 · No. 8 · 10 Ordibehesht"), "t1322sh-15-15223": (390, "Year 24 · No. 9 · 13 Ordibehesht"),
        "t1322sh-15-15224": (391, "Year 24 · No. 10 · 17 Ordibehesht"), "t1322sh-15-15225": (392, "Year 24 · No. 11 · 20 Ordibehesht"), "t1322sh-15-15226": (393, "Year 24 · No. 12 · 24 Ordibehesht"),
        "t1322sh-15-15227": (394, "Year 24 · No. 13 · 27 Ordibehesht"), "t1322sh-15-15228": (395, "Year 24 · No. 14 · 7 Khordad"), "t1322sh-15-15229": (396, "Year 24 · No. 15 · 10 Khordad"),
        "t1322sh-15-15230": (397, "Year 24 · No. 16 · 14 Khordad"), "t1322sh-15-15231": (398, "Year 24 · No. 17 · 17 Khordad"), "t1322sh-15-15232": (399, "Year 24 · No. 18 · 21 Khordad"),
        "t1322sh-15-15233": (400, "Year 24 · No. 19 · 24 Khordad"), "t1322sh-15-15234": (401, "Year 24 · No. 20 · 28 Khordad"), "t1322sh-15-15235": (402, "Year 24 · No. 21 · 31 Khordad"),
        "t1322sh-15-15236": (403, "Year 24 · No. 22 · 7 Tir"), "t1322sh-15-15237": (404, "Year 24 · No. 23 · 11 Tir"), "t1322sh-15-15238": (405, "Year 24 · No. 24 · 14 Tir"),
        "t1322sh-15-15239": (406, "Year 24 · No. 25 · 18 Tir"), "t1322sh-15-15240": (407, "Year 24 · No. 26 · 21 Tir"), "t1322sh-15-15241": (408, "Year 24 · No. 27 · 28 Tir"),
        "t1322sh-15-15242": (409, "Year 24 · No. 28 · 1 Mordad"), "t1322sh-15-15243": (410, "Year 24 · No. 29 · 4 Mordad"), "t1322sh-15-15244": (411, "Year 24 · No. 30 · 11 Mordad"),
        "t1322sh-15-15245": (412, "Year 24 · No. 31 · 15 Mordad"), "t1322sh-15-15246": (413, "Year 24 · No. 32 · 18 Mordad"), "t1322sh-15-15247": (414, "Year 24 · No. 33 · 22 Mordad"),
        "t1322sh-15-15248": (415, "Year 24 · No. 34 · 29 Mordad"), "t1322sh-15-15249": (416, "Year 24 · No. 35 · 1 Shahrivar"), "t1322sh-15-15250": (417, "Year 24 · No. 36 · 5 Shahrivar"),
        "t1322sh-15-15251": (418, "Year 24 · No. 37 · 8 Shahrivar"), "t1322sh-15-15252": (419, "Year 24 · No. 38 · 13 Shahrivar"), "t1322sh-15-15253": (420, "Year 24 · No. 39 · 15 Shahrivar"),
        "t1322sh-15-15254": (421, "Year 24 · No. 40 · 22 Shahrivar"), "t1322sh-15-15255": (422, "Year 24 · No. 41 · 2 Mehr"), "t1322sh-15-15256": (423, "Year 24 · No. 42 · 5 Mehr"),
        "t1322sh-15-15257": (424, "Year 24 · No. 43 · 9 Mehr"), "t1322sh-15-15258": (425, "Year 24 · No. 44 · 12 Mehr"), "t1322sh-15-15259": (426, "Year 24 · No. 45 · 16 Mehr"),
        "t1322sh-15-15260": (427, "Year 24 · No. 46 · 19 Mehr"), "t1322sh-15-15261": (428, "Year 24 · No. 47 · 23 Mehr"), "t1322sh-15-15262": (429, "Year 24 · No. 48 · 26 Mehr"),
        "t1322sh-15-15263": (430, "Year 24 · No. 49 · 30 Mehr"), "t1322sh-15-15264": (431, "Year 24 · No. 50 · 3 Aban"), "t1322sh-15-15265": (432, "Year 24 · No. 51 · 7 Aban"),
        "t1322sh-15-15266": (433, "Year 24 · No. 52 · 10 Aban"), "t1322sh-15-15267": (434, "Year 24 · No. 53 · 21 Aban"), "t1322sh-15-15268": (435, "Year 24 · No. 54 · 24 Aban"),
        "t1322sh-15-15269": (436, "Year 24 · No. 55 · 28 Aban"), "t1322sh-15-15270": (437, "Year 24 · No. 56 · 1 Azar"), "t1322sh-15-15271": (438, "Year 24 · No. 57 · 5 Azar"),
        "t1322sh-15-15272": (439, "Year 24 · No. 58 · 8 Azar"), "t1322sh-15-15273": (440, "Year 24 · No. 59 · 13 Azar"), "t1322sh-15-15274": (441, "Year 24 · No. 60 · 15 Azar"),
        "t1322sh-15-15275": (442, "Year 24 · No. 61 · 22 Azar"), "t1322sh-15-15276": (443, "Year 24 · No. 63 · 29 Azar"), "t1322sh-15-15277": (444, "Year 24 · No. 64 · 6 Dey"),
        "t1322sh-15-15278": (445, "Year 24 · No. 65 · 10 Dey"), "t1322sh-15-15279": (446, "Year 24 · No. 66 · 13 Dey"), "t1322sh-15-15280": (447, "Year 24 · No. 67 · 24 Dey"),
        "t1322sh-15-15281": (448, "Year 24 · No. 68 · 27 Dey"), "t1322sh-15-15282": (449, "Year 24 · No. 69 · 1 Bahman"), "t1322sh-15-15283": (450, "Year 24 · No. 71 · 8 Bahman"),
        "t1322sh-15-15284": (451, "Year 24 · No. 72 · 11 Bahman"), "t1322sh-15-15285": (452, "Year 24 · No. 73 · 15 Bahman"), "t1322sh-15-15286": (453, "Year 24 · No. 74 · 18 Bahman"),
        "t1322sh-15-15287": (454, "Year 24 · No. 75 · 22 Bahman"), "t1322sh-15-15288": (455, "Year 24 · No. 76 · 29 Bahman"), "t1322sh-15-15289": (456, "Year 24 · No. 77 · 6 Esfand"),
        "t1322sh-15-15290": (457, "Year 24 · No. 78 · 9 Esfand"), "t1322sh-15-15291": (458, "Year 24 · No. 88 · 13 Esfand"), "t1322sh-15-15292": (459, "Year 24 · No. 79 · 16 Esfand"),
        "t1322sh-15-15293": (460, "Year 24 · No. 80 · 20 Esfand"), "t1322sh-15-15294": (461, "Year 24 · No. 81 · 27 Esfand"), "t1323sh-00002": (462, "Year 25 · No. 2 · 12 Farvardin"),
        "t1323sh-00024": (463, "Year 25 · No. 24 · 28 Mordad"), "t1323sh-00027": (464, "25 Shahrivar"), "t1323sh-00039": (465, "No. 39 · 30 Dey"),
        "t1323sh-15-15295": (466, "Year 25 · No. 1 · 1 Farvardin"), "t1323sh-15-15296": (467, "Year 25 · No. 2 · 12 Farvardin"), "t1323sh-15-15297": (468, "Year 25 · No. 3 · 19 Farvardin"),
        "t1323sh-15-15298": (469, "Year 25 · No. 4 · 22 Farvardin"), "t1323sh-15-15299": (470, "Year 25 · No. 5 · 26 Farvardin"), "t1323sh-15-15300": (471, "Year 25 · No. 6 · 29 Farvardin"),
        "t1323sh-15-15301": (472, "Year 25 · No. 7 · 2 Ordibehesht"), "t1323sh-15-15302": (473, "Year 25 · No. 8 · 9 Ordibehesht"), "t1323sh-15-15303": (474, "Year 25 · No. 9 · 12 Ordibehesht"),
        "t1323sh-15-15304": (475, "Year 25 · No. 10 · 16 Ordibehesht"), "t1323sh-15-15305": (476, "Year 25 · No. 11 · 23 Ordibehesht"), "t1323sh-15-15306": (477, "Year 25 · No. 12 · 30 Ordibehesht"),
        "t1323sh-15-15307": (478, "Year 25 · No. 13 · 2 Khordad"), "t1323sh-15-15308": (479, "Year 25 · No. 14 · 6 Khordad"), "t1323sh-15-15309": (480, "No. 36 · 25 Azar"),
        "t1323sh-15-15310": (481, "No. 38 · 2 Dey"), "t1323sh-15-15311": (482, "No. 38 · 16 Dey"), "t1323sh-15-15312": (483, "No. 39 · 30 Dey"),
        "t1305sh-d5882f-01-21662-split": (169, "t1305sh-d5882f-01-21662-split"), "t1305sh-d5882f-01-21671-split": (178, "t1305sh-d5882f-01-21671-split"), "t1305sh-d5882f-01-21672-split": (179, "t1305sh-d5882f-01-21672-split"),
        "t1305sh-d5882f-01-21681-split": (188, "t1305sh-d5882f-01-21681-split"), "t1305sh-d5882f-01-21682-split": (189, "t1305sh-d5882f-01-21682-split"), "t1305sh-d5882f-01-21683-split": (190, "t1305sh-d5882f-01-21683-split"),
        "t1321sh-00001": (315, "t1321sh-00001"), "t1321sh-00002": (316, "t1321sh-00002"), "t1321sh-00003": (317, "t1321sh-00003"),
        "t1321sh-00004": (318, "t1321sh-00004"), "t1321sh-00021": (320, "t1321sh-00021"), "t1321sh-00025": (324, "t1321sh-00025"),
        "t1321sh-00029": (328, "t1321sh-00029"), "t1321sh-00068": (367, "t1321sh-00068"), "t1322sh-15-15221": (388, "t1322sh-15-15221"),
    ]
    private static let ankabut: [String: (Double, String)] = [
        "23": (23, "No. 23 (page 2 missing)"), "25": (25, "No. 25 (page 8 missing)"), "29": (29, "No. 29 (pages 3–6 missing)"),
        "31": (31, "No. 31 (pages 7–8 missing)"), "32": (32, "No. 32 (pages 7–8 missing)"), "33": (33, "No. 33 (pages 7–8 missing)"),
        "42": (42, "No. 42 (page 2 missing)"), "43-44": (43, "Nos. 43–44"), "u442603-s02-t1305sh-00002": (29.5, "No. 29 (second copy)"),
        "u442603-s02-t1305sh-00004": (31.5, "No. 31 (second copy, 6 of 8 pages)"), "u442603-ud17ae3-00005": (32.5, "No. 32 (second copy)"), "u442603-s02-t1305sh-00007": (34.5, "No. 34 (second copy)"),
        "u442603-s02-t1305sh-00008": (35.5, "No. 35 (second copy)"), "u442603-s02-t1305sh-00009": (36.5, "No. 36 (second copy)"), "u442603-s02-t1306sh-00010": (37.5, "No. 37 (second copy)"),
        "u442603-s02-t1306sh-00011": (38.5, "No. 38 (second copy)"), "u442603-s02-t1306sh-00012": (39.5, "No. 39 (second copy)"), "u442603-s02-t1306sh-00013": (40.5, "No. 40 (second copy)"),
        "u442603-s02-t1306sh-00014": (41.5, "No. 41 (second copy)"), "u442603-s02-t1306sh-00015": (42.5, "No. 42 (second copy)"), "u442603-s02-t1306sh-00016-17": (43.5, "Nos. 43–44 (second copy)"),
        "u442603-ud17ae3-3": (3.7, "No. 3 (one loose page)"), "u442603-ud17ae3-27": (27.7, "No. 27 (one loose page)"), "u442603-ud17ae3-31": (31.7, "No. 31 (one loose page)"),
    ]
    private static let devtaOakParts: [String: Double] = [
        "0013": 34, "0014": 46, "0015": 10,
        "0016": 11, "0017": 12, "0018": 13,
        "0019": 14, "0020": 15, "0021": 16,
        "0022": 18, "0023": 2, "0024": 20,
        "0025": 19, "0026": 21, "0027": 22,
        "0028": 24, "0029": 25, "0030": 26,
        "0031": 27, "0032": 28, "0033": 3,
        "0034": 30, "0035": 33, "0036": 35,
        "0037": 36, "0038": 37, "0039": 38,
        "0040": 39, "0041": 43, "0042": 44,
        "0043": 47, "0044": 5, "0045": 6,
        "0046": 7, "0047": 17, "0048": 8,
        "0049": 9, "0050": 32,
    ]
    private static let oakSerialParts: [String: Double] = [
        "0134": 4, "0137": 7, "0136": 8,
        "0138": 9, "0126": 10, "0127": 12,
        "0128": 13, "0129": 14, "0130": 15,
        "0131": 16, "0135": 17, "0125": 18,
        "0132": 19, "0133": 20, "0148": 2,
        "0149": 3, "0150": 4, "0151": 5,
        "0152": 6, "0153": 7, "0154": 8,
        "0155": 9, "0145": 10, "0146": 11,
        "0147": 12, "0085": 6, "0086": 7,
        "0087": 8, "0083": 10, "0084": 11,
        "0122": 1, "0123": 2, "0106": 3,
        "0107": 4, "0108": 5,
    ]
    private static let oakMag: [String: (String?, String)] = [
        "0001": (nil, "Aar Paar, song booklet"), "0002": ("1983-09", "1983-09"), "0003": ("2016-05-09", "2016-05-09"),
        "0004": ("2008-11-17", "2008-11-17"), "0005": ("1991-04-22", "1991-04-22"), "0006": ("2009-09-07", "2009-09-07"),
        "0007": ("1976-09", "Akhbar-e-Watan · 1976-09"), "0008": ("1993-06-14", "Waheedi Club Award Number · 1993-06-14"), "0009": (nil, "Champa Kali, novel"),
        "0010": ("1986", "Charles Sobhraj ki Sarguzasht · 1986"), "0011": (nil, "Undated, 51 pp"), "0012": (nil, "Undated, 81 pp"),
        "0051": ("1975-11", "1975-11"), "0052": ("1975-12", "1975-12"), "0053": ("1979-08", "1979-08 · Salnama"),
        "0054": ("1976-04", "1976-04"), "0055": ("1975-05", "1975-05 · Salnama"), "0056": ("1979-12", "1979-12"),
        "0057": ("1976-12", "1976-12"), "0058": ("1981-02", "1981-02"), "0059": ("2011-01-09", "2011-01-09"),
        "0060": ("2005-07-24", "2005-07-24"), "0061": ("1977-11-15", "1977-11-15"), "0062": ("1987-02", "1987-02"),
        "0063": ("1992-12", "Film Fair · 1992-12"), "0064": (nil, "Undated, 98 pp"), "0065": (nil, "Waheed Murad first barsi number"),
        "0066": (nil, "Waheed Murad number"), "0067": (nil, "Undated, 51 pp"), "0068": ("1978-07-16", "1978-07-16"),
        "0069": ("1978-06-15", "1978-06-15"), "0070": ("1978-10-16", "1978-10-16"), "0071": (nil, "Undated, 33 pp"),
        "0072": (nil, "Undated, 15 pp"), "0073": ("1978-01-01", "1978-01-01"), "0074": ("1979-01-01", "1979-01-01"),
        "0075": ("1990-08", "1990-08"), "0076": ("1992-02-14", "Jang Juma Magazine · 1992-02-14"), "0077": (nil, "Jila Watan, novel"),
        "0078": (nil, "Mafroor, novel"), "0079": ("1999-11", "Photo Album · 1999-11"), "0080": ("2005-06-25", "MAG The Weekly · 2005-06-25"),
        "0081": (nil, "Salasia, novel"), "0082": ("1984-08", "Musavvir · 1984-08"), "0088": ("2000-10", "Muskurahat · 2000-10"),
        "0089": ("1976-11", "Naqqash · 1976-11"), "0090": ("1982-02", "1982-02"), "0091": ("1980-02", "1980-02"),
        "0092": ("1979-11", "1979-11"), "0093": ("1975-08", "1975-08"), "0094": ("1979-05", "1979-05 · Salnama"),
        "0095": ("1980-01", "1980-01"), "0096": ("1980-08", "1980-08"), "0097": ("1986-12", "Rabita · 1986-12"),
        "0098": ("2002-01", "2002-01 · Anniversary number"), "0099": (nil, "Jang Friday Magazine"), "0100": ("1990-06", "1990-06"),
        "0101": ("1993-01", "1993-01"), "0102": (nil, "Vol. 42"), "0103": ("1979-05", "1979-05"),
        "0104": ("1980-03-17", "1980-03-17"), "0105": ("1979-07", "1979-07"), "0109": ("1989-11-20", "1989-11-20"),
        "0110": (nil, "Chitrali film edition, Vol. 9 No. 21"), "0111": (nil, "Screen Light Award Number"), "0112": ("1981-02-01", "Transport Service · 1981-02-01"),
        "0113": ("1991-02", "1991-02"), "0114": ("1993-07", "1993-07"), "0115": ("2003-08", "2003-08"),
        "0116": ("1992-02", "1992-02"), "0117": ("1991-07", "1991-07"), "0118": ("1991-04", "1991-04"),
        "0119": ("1960-09", "1960-09"), "0120": ("1979-12", "1979-12"), "0121": ("2003-02", "2003-02 · Eid number"),
        "0124": ("1993-12", "She · 1993-12"), "0139": ("1986-09", "1986-09"), "0140": ("1987-02", "1987-02"),
        "0141": ("2008", "Waheed Murad Souvenir · 2008"), "0142": ("1984-06", "1984-06"), "0143": ("1982-07", "1982-07"),
        "0144": ("2014-05-11", "Jang Sunday Magazine · 2014-05-11"), "0156": (nil, "Tarkash, Part 6"), "0157": ("1987-05", "TV Star · 1987-05"),
        "0158": ("1985-06", "1985-06"), "0159": ("1993-05", "1993-05 · Annual"), "0160": ("1982-06-04", "1982-06-04"),
        "0161": ("1984-01-13", "1984-01-13"), "0162": ("1982-07-30", "1982-07-30"), "0163": (nil, "Rangeen Photo Album"),
        "0164": (nil, "Silver Jubilee number"),
    ]
    private static let oakHandbooks: [String: (Double, String)] = [
        "0001": (3, "Aadmi"), "0002": (4, "Aag"), "0003": (6, "Aag aur Zindagi"),
        "0004": (7, "Aag Ka Darya"), "0005": (5, "Aag aur Aansoo"), "0006": (8, "Aah"),
        "0007": (9, "Aaina aur Zindagi"), "0008": (10, "Aaj Aur Kal"), "0009": (37, "An Data"),
        "0010": (38, "An Honi"), "0011": (12, "Aanchal"), "0012": (17, "Aar Paar"),
        "0013": (20, "Aas"), "0014": (21, "Aas"), "0015": (22, "Aas"),
        "0016": (23, "Aashqi"), "0017": (49, "Ashiyana"), "0018": (52, "Awara"),
        "0019": (24, "Aazmaish"), "0020": (1, "Aab-e-Hayat"), "0021": (25, "Abhi to Main Jawan Hoon"),
        "0022": (2, "Aabroo"), "0023": (26, "Abshar"), "0024": (27, "Achhay Mian"),
        "0025": (28, "Afsana"), "0026": (29, "Afshan"), "0027": (30, "Afshan"),
        "0028": (31, "Aik Chehra Do Roop"), "0029": (181, "Isaar"), "0030": (32, "Ajnabi"),
        "0031": (33, "Akbar Amar Anthony"), "0032": (35, "Albela"), "0033": (34, "Al-Hilal"),
        "0034": (36, "Ambar"), "0035": (11, "Aamna Samna"), "0036": (374, "Umrao Jaan Ada"),
        "0037": (39, "Andaleeb"), "0038": (41, "Andha Qanoon"), "0039": (40, "Andaleeb"),
        "0040": (43, "Anmol"), "0041": (44, "Anmol Ghari"), "0042": (45, "Anokhi"),
        "0043": (14, "Aansoo Bahaye Pattharon Ne"), "0044": (13, "Aansoo aur Sholay"), "0045": (15, "Aansoo Ban Gaye Moti"),
        "0046": (16, "Aap Ki Khatir"), "0047": (46, "Apne Huay Paraye"), "0048": (47, "April Fool"),
        "0049": (372, "Uf Yeh Biwiyan (1977)"), "0050": (375, "Uran Khatola"), "0051": (18, "Aar Ya Paar"),
        "0052": (19, "Aarzoo"), "0053": (48, "Ashiq"), "0054": (377, "Ustadon Ka Ustad"),
        "0055": (50, "Aulad"), "0056": (53, "Awara"), "0057": (182, "Isaar"),
        "0058": (54, "Baap Ka Gunah"), "0059": (60, "Badi Behan"), "0060": (76, "Bazi"),
        "0061": (58, "Babul"), "0062": (59, "Badalte Mausam"), "0063": (61, "Badmash Puttar"),
        "0064": (62, "Badnam"), "0065": (63, "Bahar"), "0066": (64, "Bahar"),
        "0067": (83, "Behram"), "0068": (65, "Bahar Phool Barsao"), "0069": (91, "Black Cat (1977)"),
        "0070": (67, "Bandagi"), "0071": (68, "Banno Rani"), "0072": (55, "Baap Ka Gunah"),
        "0073": (69, "Bara Bhai"), "0074": (71, "Barat"), "0075": (56, "Baarood"),
        "0076": (72, "Baray Mian Deewane"), "0077": (73, "Basaira"), "0078": (74, "Basant"),
        "0079": (75, "Bazaar"), "0080": (57, "Baazi"), "0081": (78, "Be-Misal"),
        "0082": (80, "Bedardi"), "0083": (81, "Begum Jan"), "0084": (82, "Behan Bhai"),
        "0085": (84, "Beimaan"), "0086": (85, "Beimaan"), "0087": (77, "Be-Iman"),
        "0088": (79, "Be-Misal"), "0089": (86, "Beqarar"), "0090": (70, "Barah Dari"),
        "0091": (87, "Beti"), "0092": (88, "Beti Beta"), "0093": (89, "Bhangra"),
        "0094": (66, "Baiju Bawra"), "0095": (90, "Bindiya Chamkegi"), "0096": (92, "C.I.D"),
        "0097": (93, "Chaar Din"), "0098": (94, "Chalo Maan Gaye"), "0099": (95, "Chand Suraj"),
        "0100": (96, "Chaudhvin Sadi"), "0101": (97, "Cheekh"), "0102": (99, "Chor Police"),
        "0103": (100, "Chori Chori"), "0104": (98, "Chhoti Begum"), "0105": (103, "Daag (1952)"),
        "0106": (105, "Daagh"), "0107": (104, "Daag"), "0108": (136, "Don"),
        "0109": (106, "Daagh"), "0110": (107, "Daman"), "0111": (108, "Daman"),
        "0112": (109, "Daman ki Aag"), "0113": (110, "Dard"), "0114": (111, "Dard-e-Dil"),
        "0115": (112, "Das Numbari"), "0116": (114, "Deedar"), "0117": (118, "Desh Premi"),
        "0118": (115, "Deewana"), "0119": (116, "Deewar"), "0120": (117, "Dekha Jaye Ga"),
        "0121": (119, "Desh Premi"), "0122": (121, "Dharam Veer"), "0123": (122, "Dharkan"),
        "0124": (123, "Dholak"), "0125": (124, "Dil Deewana"), "0126": (125, "Dil Diya Dard Liya"),
        "0127": (127, "Dil Ek Aaina"), "0128": (128, "Dil Ek Khilona"), "0129": (129, "Dil ka Shahr"),
        "0130": (130, "Dil Key Daag"), "0131": (131, "Dil Lagi"), "0132": (133, "Dil Ne Phir Yaad Kiya"),
        "0133": (134, "Dil Ne Phir Yaad Kiya"), "0134": (132, "Dil Nadan"), "0135": (126, "Dil Diya Dard Liya"),
        "0136": (135, "Disco 83 Naghmaat"), "0137": (137, "Doraha"), "0138": (113, "Daulat Aur Duniya"),
        "0139": (140, "Dulhan Rani"), "0140": (141, "Duniya Gol Hai"), "0141": (138, "Dost"),
        "0142": (139, "Dost"), "0143": (142, "Ehtejaj"), "0144": (143, "Ehtejaj"),
        "0145": (145, "Ek Thi Larki"), "0146": (42, "Anjaam"), "0147": (146, "Faqira"),
        "0148": (147, "Farz"), "0149": (148, "Fasana-e-Dil"), "0150": (149, "Faslay"),
        "0151": (222, "Kubra Ashiq"), "0152": (159, "Gumrah"), "0153": (160, "Gunman"),
        "0154": (150, "Ganga Jamna"), "0155": (155, "Gharnata"), "0156": (152, "Geet Sangeet"),
        "0157": (153, "Ghar Damad"), "0158": (156, "Goonj"), "0159": (154, "Gharana"),
        "0160": (158, "Gumnaam"), "0161": (157, "Goonj"), "0162": (151, "Ganwar"),
        "0163": (168, "Haye Yeh Shohar"), "0164": (164, "Haqeeqat"), "0165": (170, "Hill Station"),
        "0166": (171, "Honeymoon"), "0167": (163, "Hanste Aansoo"), "0168": (165, "Haqeeqat"),
        "0169": (166, "Haqeeqat"), "0170": (167, "Hatim Tai"), "0171": (162, "Hamraz"),
        "0172": (169, "Heer"), "0173": (161, "Haiwan"), "0174": (172, "Hum Kisi Se Kam Nahin"),
        "0175": (173, "Hum Log"), "0176": (174, "Hum Se Hai Zamana"), "0177": (175, "Inquilab"),
        "0178": (178, "Insaf ka Tarazu"), "0179": (177, "Insaf aur Qanoon"), "0180": (176, "Insaan"),
        "0181": (179, "Insaniyat"), "0182": (180, "Intikhab"), "0183": (183, "Ishq Hi Ishq"),
        "0184": (184, "Jaal"), "0185": (185, "Jaal"), "0186": (186, "Jaal"),
        "0187": (187, "Jaan Ki Bazi"), "0188": (188, "Jab Jab Phool Khile"), "0189": (189, "Jab Pyar Kisi Se Hota Hai"),
        "0190": (190, "Jahan Barf Girti Hai"), "0191": (191, "Jale na Kyon Parwana"), "0192": (192, "Jalte Deep"),
        "0193": (193, "Jamila"), "0194": (200, "Junglee"), "0195": (194, "Jani Dushman"),
        "0196": (255, "Mohabbat aur Dosti"), "0197": (195, "Jawani Ki Hawa"), "0198": (196, "Jeenay Ki Raah"),
        "0199": (199, "Jis Desh Men Ganga Behti Hai"), "0200": (197, "Jeeo aur Jeene Do"), "0201": (198, "Jeeo aur Jeene Do"),
        "0202": (201, "Justice Chaudhry"), "0203": (203, "Kabhi Kabhi"), "0204": (204, "Kala Dhanda Gore Log"),
        "0205": (205, "Kala Dhanda Gore Log"), "0206": (206, "Kalakar"), "0207": (207, "Kali Ghata"),
        "0208": (202, "Kaalia"), "0209": (208, "Kaloo"), "0210": (221, "Kranti"),
        "0211": (209, "Karate"), "0212": (397, "Zubeida"), "0213": (210, "Khamosh Nigahen"),
        "0214": (211, "Khan Dost"), "0215": (212, "Khandan"), "0216": (213, "Khareedar"),
        "0217": (214, "Khareedar"), "0218": (218, "Khwab aur Zindagi"), "0219": (313, "Rangeela"),
        "0220": (215, "Khirki"), "0221": (216, "Khoon Pasina"), "0222": (217, "Khuda aur Mohabbat"),
        "0223": (219, "Kiran aur Kali"), "0224": (220, "Kora Kaghaz"), "0225": (224, "Lagan"),
        "0226": (223, "La-Jawab"), "0227": (226, "Lakhon Mein Ek"), "0228": (227, "Lal Aandhi"),
        "0229": (228, "Lawaris"), "0230": (229, "Lawaris"), "0231": (225, "Laila Majnu"),
        "0232": (235, "Main Akela"), "0233": (230, "Maa Baap"), "0234": (231, "Maa Ke Aansoo"),
        "0235": (233, "Mahal"), "0236": (244, "Mehmaan"), "0237": (236, "Main Bani Dulhan (1974)"),
        "0238": (237, "Main Chup Rahungi"), "0239": (238, "Main Chup Rahungi"), "0240": (240, "Main Woh Nahin Hun"),
        "0241": (241, "Mastani Mehbooba"), "0242": (120, "Desh Premi"), "0243": (243, "Mazdoor"),
        "0244": (232, "Maazi Haal Mustaqbal"), "0245": (239, "Main Chup Rahungi"), "0246": (234, "Mahtab"),
        "0247": (248, "Milan"), "0248": (245, "Mera Kya Qasoor"), "0249": (246, "Mere Humsafar"),
        "0250": (247, "Mere Huzoor"), "0251": (249, "Mirza Ghalib"), "0252": (253, "Miyan Biwi Razi"),
        "0253": (250, "Miss Colombo"), "0254": (251, "Miss Hong Kong"), "0255": (252, "Miss Hong Kong"),
        "0256": (254, "Mohabbat"), "0257": (258, "Mom ki Gurya"), "0258": (256, "Mohabbat aur Mehngai"),
        "0259": (257, "Mohabbat Rang Laegi"), "0260": (259, "Mulaqaten"), "0261": (260, "Muqaddar Ka Sikandar"),
        "0262": (242, "Mausam Hai Ashiqana"), "0263": (261, "Naag aur Naagin"), "0264": (263, "Naaz (1969)"),
        "0265": (264, "Nadia"), "0266": (265, "Nagin"), "0267": (266, "Namak Halaal"),
        "0268": (262, "Naam Ke Nawab (1973)"), "0269": (267, "Nanha Farishta"), "0270": (268, "Naseeb"),
        "0271": (269, "Naseeb Apna Apna"), "0272": (270, "Nasheman (1976)"), "0273": (274, "Nawab Zadi"),
        "0274": (276, "Naya Rasta (1973)"), "0275": (278, "Nazar-e-Karam"), "0276": (279, "Neend Hamari Khwab Tumhare"),
        "0277": (280, "Neend Hamari Khwab Tumhare"), "0278": (281, "Nek Parveen"), "0279": (275, "Naya Andaz"),
        "0280": (277, "Naya Suraj (1977)"), "0281": (282, "Nikah"), "0282": (283, "Nilofar"),
        "0283": (272, "Naukar"), "0284": (271, "Naubahar"), "0285": (273, "Naukar"),
        "0286": (284, "Oonchay Mahal"), "0287": (51, "Avtaar"), "0288": (298, "Pazeb"),
        "0289": (287, "Painter Babu"), "0290": (289, "Papi Pet Ka Sawal"), "0291": (290, "Paraai Aag (1971)"),
        "0292": (291, "Paraai Beti"), "0293": (292, "Paras"), "0294": (294, "Parbat"),
        "0295": (295, "Pardes"), "0296": (304, "Prem Geet"), "0297": (296, "Parosi"),
        "0298": (293, "Parastish (1977)"), "0299": (297, "Parwarish"), "0300": (285, "Pahla War"),
        "0301": (286, "Pahli Jhalak"), "0302": (288, "Palki"), "0303": (300, "Phul Mere Gulshan Ka"),
        "0304": (299, "Phool aur Sholay"), "0305": (301, "Play Boy"), "0306": (302, "Pooja"),
        "0307": (303, "Poonum"), "0308": (305, "Pyar"), "0309": (306, "Pyar Hi Pyar"),
        "0310": (307, "Pyar Ka Wada"), "0311": (308, "Qaidi"), "0312": (101, "Coolie"),
        "0313": (102, "Coolie"), "0314": (309, "Qatil"), "0315": (311, "Ram Balram"),
        "0316": (144, "Ek Tha Raja"), "0317": (310, "Raja Rani"), "0318": (312, "Ram Balram"),
        "0319": (314, "Rangeela aur Munawar Zarif (1973)"), "0320": (315, "Resham"), "0321": (316, "Rim Jhim"),
        "0322": (317, "Rim Jhim"), "0323": (318, "Road to Swat"), "0324": (319, "Roop Behroop"),
        "0325": (320, "Roop Behroop"), "0326": (321, "Rootha Na Karo"), "0327": (322, "Sabaq"),
        "0328": (325, "Sachcha Jhoota"), "0329": (323, "Sachai"), "0330": (324, "Sachai (1976)"),
        "0331": (326, "Sachche Moti"), "0332": (327, "Sagai"), "0333": (328, "Saheli"),
        "0334": (331, "Sakhi Lutera"), "0335": (330, "Sajjan Piyara"), "0336": (332, "Salakhain"),
        "0337": (356, "Sindbad"), "0338": (334, "Sangdil (1982)"), "0339": (335, "Sangram"),
        "0340": (336, "Sansar"), "0341": (337, "Sarhad ki God Mein"), "0342": (359, "Surayya Bhopali"),
        "0343": (338, "Sassi"), "0344": (329, "Saiyan"), "0345": (333, "Sangam (1977)"),
        "0346": (341, "Shabana"), "0347": (342, "Shabana"), "0348": (343, "Shabistan"),
        "0349": (344, "Shahenshah"), "0350": (345, "Shahi Faqeer"), "0351": (346, "Shakti"),
        "0352": (339, "Shaam Savera"), "0353": (347, "Shama"), "0354": (348, "Shama Mohabbat"),
        "0355": (340, "Shaan"), "0356": (349, "Sharabi"), "0357": (350, "Shareek-e-Hayat"),
        "0358": (351, "Shart"), "0359": (352, "Sher Khan"), "0360": (353, "Shirin Farhad"),
        "0361": (354, "Shirin Farhad"), "0362": (355, "Silsila"), "0363": (357, "Sohni Kumharan"),
        "0364": (360, "Susral"), "0365": (358, "Sun Meri Laila"), "0366": (361, "Taj"),
        "0367": (363, "Tarana"), "0368": (364, "Tasveer"), "0369": (365, "Teen Batti Char Rasta"),
        "0370": (366, "Tera Gham Rahe Salamat"), "0371": (367, "Tere Mere Sapne"), "0372": (368, "Teri Surat Meri Ankhen"),
        "0373": (362, "Talaq"), "0374": (369, "Tipu Sultan"), "0375": (371, "Tumhi Ho Mehboob Mere"),
        "0376": (370, "Tum Salamat Raho"), "0377": (373, "Umang"), "0378": (376, "Uran Khatola"),
        "0379": (379, "Waada"), "0380": (378, "Vachan"), "0381": (380, "Waada"),
        "0382": (382, "Wehshi"), "0383": (381, "Watan"), "0384": (383, "Yaadein"),
        "0385": (384, "Yeh Zamana Aur Hai"), "0386": (385, "Zakhmi"), "0387": (386, "Zamane ko Dikhana"),
        "0388": (387, "Zameer"), "0389": (388, "Zanjeer"), "0390": (389, "Zarq Khan"),
        "0391": (390, "Zarurat"), "0392": (391, "Zeenat"), "0393": (392, "Zeenat"),
        "0394": (393, "Zindagi"), "0395": (394, "Zindagi Ek Safar Hai"), "0396": (395, "Zindagi Kitni Haseen Hai"),
        "0397": (396, "Zindagi ya Toofan"), "0398": (398, "Zubeida"), "0399": (399, "Zubeida"),
    ]

    // MARK: rrIdShape (:2667)

    struct Shape { let shape: String; let n: Double; let label: String; let date: Double? }
    private static let shMonths = ["Farvardin", "Ordibehesht", "Khordad", "Tir", "Mordad", "Shahrivar", "Mehr", "Aban", "Azar", "Dey", "Bahman", "Esfand"]
    private static func re(_ p: String, _ o: NSRegularExpression.Options = []) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: o) }
    private static let dateNo = re(#"^([0-9]{4})-([0-9]{2})-([0-9]{2})[-_]no0*([0-9]+)$"#)
    private static let yearNo = [re(#"^t(1[234][0-9][0-9])sh-(?:New-folder-[0-9a-f]+-)?0*([0-9]+)$"#, .caseInsensitive),
                                 re(#"^(?:sal1[234][0-9][0-9]-)?sal(1[234][0-9][0-9])[.-]sh0*([0-9]+)$"#, .caseInsensitive),
                                 re(#"^(1[234][0-9][0-9])-0*([0-9]+)$"#), re(#"^(1[234][0-9][0-9])-([0-9]{3,4})-[0-9]{1,2}$"#)]
    private static let shDate = re(#"^(1[234][0-9][0-9])-([0-9]{1,2})-([0-9]{1,2})$"#)
    private static let noN = re(#"^no0*([0-9]+)$"#, .caseInsensitive)
    private static let bareN = re(#"^0*([0-9]+)$"#)
    private static let yearLike = re(#"^(1[89]|20)[0-9][0-9]$"#)

    private static func groups(_ r: NSRegularExpression, _ s: String) -> [String]? {
        guard let m = r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } ?? "" }
    }
    private static func num(_ s: String) -> Double { Double(s) ?? 0 }
    /// A number out of an id, or nil where it is past Int's range: `Int(num(s))` trapped on
    /// "no9223372036854775808" and took the shelf with it.
    private static func whole(_ s: String) -> Int? { Int(s) }

    static func shape(id: String, label: String) -> Shape? {
        if !label.isEmpty && label != id { return nil }
        if let m = groups(dateNo, id), let no = whole(m[4]) {
            let d = utc(num(m[1]), num(m[2]) - 1, num(m[3]))
            return Shape(shape: "date-no", n: d + Double(no), label: "\(m[1])-\(m[2])-\(m[3]) · No. \(no)", date: d)
        }
        if let m = yearNo.lazy.compactMap({ groups($0, id) }).first, let year = whole(m[1]), let no = whole(m[2]) {
            let y = Double(year), k = Double(no)
            return Shape(shape: "sh-year-no", n: y * 100000 + k, label: "\(year) · No. \(no)", date: utc(y + 621, 2, 21) + k * 1000)
        }
        if let m = groups(shDate, id), let y = whole(m[1]), let mo = whole(m[2]), let d = whole(m[3]), (1...12).contains(mo), (1...31).contains(d) {
            let g = gregorian(jdn(y, mo, d))
            return Shape(shape: "sh-date", n: Double(y * 10000 + mo * 100 + d),
                         label: "\(d) \(shMonths[mo - 1]) \(y)", date: utc(Double(g.0), Double(g.1 - 1), Double(g.2)))
        }
        if let m = groups(noN, id), let no = whole(m[1]) { return Shape(shape: "number", n: Double(no), label: "No. \(no)", date: nil) }
        if let m = groups(bareN, id), groups(yearLike, id) == nil { return Shape(shape: "number", n: num(m[1]), label: id, date: nil) }
        return nil
    }

    // MARK: rrIssueDate (:9332)

    private static let monthDate = re(#"(?:^|[^0-9])([0-9]{4})-(0[1-9]|1[0-2])(?:-(0[1-9]|[12][0-9]|3[01]))?(?![0-9])"#)
    private static let solarYear = re(#"(?:^|[^0-9])(1[2-4][0-9]{2})\s*(?:sh|s\.h\.|هـ ?ش)(?:(?<=[A-Za-z0-9_])(?![A-Za-z0-9_])|(?<![A-Za-z0-9_])(?=[A-Za-z0-9_]))"#, .caseInsensitive)
    private static let monthName = re(#"(?:^|[^a-z])(?:([0-9]{1,2})[\s_-]+)?(jan|feb|mar|apr|may|mei|jun|jul|aug|agu|sep|oct|okt|nov|dec|des)[a-z]*\.?(?:[\s,_-]+([0-9]{1,2})(?![0-9]))?[\s,_-]+((?:1[89]|20)[0-9]{2})(?![0-9])"#, .caseInsensitive)
    private static let onlyDigits = re(#"^[0-9]{1,5}$"#)
    private static let issueNumber = re(#"(?:(?:(?<=[A-Za-z0-9_])(?![A-Za-z0-9_])|(?<![A-Za-z0-9_])(?=[A-Za-z0-9_]))nos?\.?|(?:(?<=[A-Za-z0-9_])(?![A-Za-z0-9_])|(?<![A-Za-z0-9_])(?=[A-Za-z0-9_]))issue|(?:(?<=[A-Za-z0-9_])(?![A-Za-z0-9_])|(?<![A-Za-z0-9_])(?=[A-Za-z0-9_]))number|#|_no|-no)\s*0*[0-9]{1,5}"#, .caseInsensitive)
    private static let bareYear = re(#"(?:(?<=[A-Za-z0-9_])(?![A-Za-z0-9_])|(?<![A-Za-z0-9_])(?=[A-Za-z0-9_]))(1[2-9][0-9]{2}|20[0-9]{2})(?:(?<=[A-Za-z0-9_])(?![A-Za-z0-9_])|(?<![A-Za-z0-9_])(?=[A-Za-z0-9_]))"#)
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
            let life = min(480, ttl.map { TimeInterval($0) - 10 } ?? 480)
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
