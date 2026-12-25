import Foundation
import Observation

// Live chat, against the website's own rooms (archive/chat.html, scripts/kj-chat.js;
// supabase/migrations/20260907_chat_rooms.sql). Foundation only: the Apple TV and the phone both
// link this file and draw their own screens. The database decides who may read and post; this
// file asks, and says what it answered in the site's words.

/// A room, as `chat_rooms` holds it.
struct ChatRoom: Decodable, Identifiable, Hashable, Sendable {
    let slug: String
    let label: String
    let kind: String
    let region: String?
    let country: String?
    let category: String?
    let adult: Bool?
    let description: String?
    let status: String
    let slow_mode_seconds: Int?
    var id: String { slug }
}

/// A line in a room, as `chat_messages` holds it.
struct ChatMessage: Decodable, Identifiable, Hashable, Sendable {
    let id: Int64
    let room_slug: String
    let author_id: String?
    let author_handle: String?
    let body: String
    let kind: String
    let created_at: String
    let hidden_at: String?
    let removed_at: String?
    let expires_at: String?
    /// What a media line points at, as kj-chat.js send() writes it: `gif:<file>`, `pnv:<key>`.
    var asset_ref: String? = nil

    /// "a closed account" when the author has gone, as the site prints it (kj-chat.js :446).
    var who: String { author_handle ?? "a closed account" }

    /// Shown unless the desk has hidden or removed it, or its room's clock has cleared it.
    func isVisible(now: Date = Date()) -> Bool {
        guard hidden_at == nil, removed_at == nil else { return false }
        if let expires_at, let at = ChatClock.date(expires_at), at <= now { return false }
        return true
    }
}

/// The picture a line carries, drawn as kj-chat.js renderBody draws it in the room: a GIF from
/// the site's `video-gifs` bucket, or an object from Pics/Vids looked up by its key in
/// `pnv_media_mv`. Stickers, voice memos and receiver channels stay text in the apps.
enum ChatMedia: Hashable, Sendable {
    case gif(URL)
    case archive(key: String)

    static func of(_ line: ChatMessage) -> ChatMedia? {
        guard let ref = line.asset_ref else { return nil }
        switch line.kind {
        case "gif":
            // The site's own picker accepts only this shape of name (kj-chat.js archivePicker).
            guard ref.hasPrefix("gif:") else { return nil }
            let name = String(ref.dropFirst(4))
            guard name.range(of: "^[A-Za-z0-9_-][A-Za-z0-9._-]*\\.gif$", options: [.regularExpression, .caseInsensitive]) != nil,
                  let url = SupabaseRoute.url("/storage/v1/object/public/video-gifs/" + name)
            else { return nil }
            return .gif(url)
        case "pnv":
            guard ref.hasPrefix("pnv:") else { return nil }
            let key = String(ref.dropFirst(4))
            guard !key.isEmpty, key.count <= 200, key.unicodeScalars.allSatisfy({ $0.value > 32 && $0.value != 127 })
            else { return nil }
            return .archive(key: key)
        default:
            return nil
        }
    }

    /// A browser plays a GIF frame delay of 10 ms or less at 100 ms, and the site's GIFs are
    /// written with 10 ms delays, so read as written they would play ten times too fast.
    static func gifDelay(_ seconds: Double?) -> Double {
        guard let seconds, seconds.isFinite, seconds > 0.011 else { return 0.1 }
        return seconds
    }
}

/// A moderation change to a line already on screen (`chat_message_state`).
struct ChatLineState: Decodable, Sendable {
    let message_id: Int64
    let state: String
    let at: String
}

/// What a poll's moderation changes do, oldest first. A restore whose line cannot be fetched
/// waits: it is not marked applied, the window does not move past it, and later changes to the
/// same line wait behind it, so an older restore never lands after a newer hide. Changes to other
/// lines still apply, so one failed fetch does not keep a hidden line on screen (CodeRabbit, 2026-12-16).
enum ChatModeration {
    enum Step: Equatable { case restore(Int64, [ChatMessage]), hide(Int64) }

    static func plan(_ ordered: [ChatLineState], applied: Set<String>, since: Date,
                     fetch: (Int64) async -> [ChatMessage]?) async -> (steps: [Step], applied: Set<String>, since: Date) {
        var steps: [Step] = [], done = Set<String>(), waiting = Set<Int64>()
        var since = since, stuck = false
        for change in ordered {
            let key = "\(change.message_id)|\(change.at)"
            guard !applied.contains(key), !done.contains(key), !waiting.contains(change.message_id) else { continue }
            if change.state == "visible" {
                // Restored by the desk: fetch it again, as the house rules promise it comes back.
                guard let rows = await fetch(change.message_id) else {
                    waiting.insert(change.message_id); stuck = true; continue
                }
                steps.append(.restore(change.message_id, rows))
            } else {
                steps.append(.hide(change.message_id))
            }
            done.insert(key)
            if !stuck, let at = ChatClock.date(change.at), at > since { since = at }
        }
        return (steps, done, since)
    }
}

enum ChatClock {
    private static let withFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let plain = ISO8601DateFormatter()

    static func date(_ text: String) -> Date? { withFraction.date(from: text) ?? plain.date(from: text) }
    static func text(_ date: Date) -> String { withFraction.string(from: date) }
}

// MARK: - The site's rules and words

enum ChatRules {
    /// The house rules, in the site's words (kj-chat.js RULES), as they stand from 2026-10-25.
    static let houseRules = [
        "You need an account, and you need to be 16 or older.",
        "Four things are not allowed, and they are the only four: sexual material involving children; threats, and targeting a person so a room can find them; someone else\u{2019}s private material; attacking a person for what they are.",
        "Arguing, swearing, bad jokes, politics, filth and mess are not on the list.",
        "A reported line is hidden at once and a person reads it. If it was fine it comes back.",
        "What you write clears in 48 hours and is gone from the archive. Delete any of it sooner whenever you like.",
    ]

    /// Rooms an app offers: approved, and never a Partners (18+) room, which the apps leave out.
    static func offered(_ rooms: [ChatRoom]) -> [ChatRoom] {
        rooms.filter { $0.status == "approved" && $0.category != "partners" && $0.adult != true }
    }

    /// The main rooms, first everywhere (owner, 2026-10-29). The region rooms are hidden.
    static let mainRooms = ["t4t", "m4m", "w4w"]

    /// One list (kj-chat.js buildTree): T4T, M4M and W4W, then every other room the app offers,
    /// in the order it was made.
    static func grouped(_ rooms: [ChatRoom]) -> [(title: String, rooms: [ChatRoom])] {
        let shown = offered(rooms)
        let main = mainRooms.compactMap { slug in shown.first { $0.slug == slug } }
        let list = main + shown.filter { !mainRooms.contains($0.slug) }
        return list.isEmpty ? [] : [("Khajistan", list)]
    }

    /// What a refused post means, in the site's words (kj-chat.js explain()).
    static func explain(status: Int, body: Data) -> String {
        let text = String(decoding: body, as: UTF8.self)
        if status == 401, text.contains("JWT") || text.contains("token") {
            return "Your sign-in has run out. Sign in again under \(KJConfig.signInDoor)."
        }
        if text.contains("row-level security") || status == 401 || status == 403 {
            return "The room refused that. Booted, banned, slow mode, or the room is not open to you."
        }
        return "That did not send."
    }

    /// A line as it may be sent: trimmed, 1 to 2,000 characters (the table's own check).
    static func cleaned(_ body: String) -> String? {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return (1...2000).contains(trimmed.unicodeScalars.count) ? trimmed : nil
    }

    static func isSlug(_ text: String) -> Bool {
        text.range(of: "^[a-z0-9][a-z0-9-]{1,58}$", options: .regularExpression) != nil
    }

    static func isUserId(_ text: String) -> Bool {
        text.range(of: "^[0-9a-fA-F-]{36}$", options: .regularExpression) != nil
    }

    // MARK: Ignore, on this device only, as the site's (kj-chat-ignore)

    static let ignoreKey = "kj.chat.ignore"
    static func ignored(_ defaults: UserDefaults = .standard) -> Set<String> {
        Set(defaults.stringArray(forKey: ignoreKey) ?? [])
    }
    static func setIgnored(_ handle: String, _ on: Bool, _ defaults: UserDefaults = .standard) {
        var all = ignored(defaults)
        if on { all.insert(handle) } else { all.remove(handle) }
        defaults.set(all.sorted(), forKey: ignoreKey)
    }
}

// MARK: - Requests

enum ChatAPI {
    static let historyLimit = 60

    static func roomsRequest(token: String?) -> URLRequest {
        request("/rest/v1/chat_rooms?select=slug,label,kind,region,country,category,adult,description,status,slow_mode_seconds&status=eq.approved&order=created_at.asc", token: token)
    }

    /// The newest lines, or those older than `before` (the room's paging cursor). Newest first;
    /// the caller reverses them.
    static func historyRequest(room: String, before: Int64?, token: String?) -> URLRequest? {
        guard ChatRules.isSlug(room) else { return nil }
        let cursor = before.map { "&id=lt.\($0)" } ?? ""
        return request("/rest/v1/chat_messages?select=\(columns)&room_slug=eq.\(room)\(cursor)&order=id.desc&limit=\(historyLimit)", token: token)
    }

    /// Lines after `after`, oldest first.
    static func newerRequest(room: String, after: Int64, token: String?) -> URLRequest? {
        guard ChatRules.isSlug(room) else { return nil }
        return request("/rest/v1/chat_messages?select=\(columns)&room_slug=eq.\(room)&id=gt.\(after)&order=id.asc&limit=200", token: token)
    }

    /// Moderation changes in a room since `since`.
    static func statesRequest(room: String, since: Date, token: String?) -> URLRequest? {
        guard ChatRules.isSlug(room) else { return nil }
        let at = ChatClock.text(since).addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        return request("/rest/v1/chat_message_state?select=message_id,state,at&room_slug=eq.\(room)&at=gt.\(at)", token: token)
    }

    /// One line by id: a line the desk restored comes back through this.
    static func lineRequest(id: Int64, token: String?) -> URLRequest {
        request("/rest/v1/chat_messages?select=\(columns)&id=eq.\(id)", token: token)
    }

    static func postRequest(room: String, body: String, userId: String, handle: String, token: String) -> URLRequest? {
        guard ChatRules.isSlug(room), ChatRules.isUserId(userId), let line = ChatRules.cleaned(body) else { return nil }
        let row: [String: Any] = ["room_slug": room, "author_id": userId, "author_handle": handle, "body": line, "kind": "text"]
        return write("/rest/v1/chat_messages", method: "POST", row: row, token: token)
    }

    static func reportRequest(messageId: Int64, userId: String, token: String) -> URLRequest? {
        guard ChatRules.isUserId(userId) else { return nil }
        return write("/rest/v1/chat_reports", method: "POST", row: ["message_id": messageId, "reporter_id": userId], token: token)
    }

    static func deleteRequest(messageId: Int64, token: String) -> URLRequest {
        var call = request("/rest/v1/chat_messages?id=eq.\(messageId)&select=id", token: token)
        call.httpMethod = "DELETE"
        // The deleted row comes back: an RLS refusal deletes nothing and answers 200 with [].
        call.setValue("return=representation", forHTTPHeaderField: "Prefer")
        return call
    }

    /// The account's chat handle (`profiles.username`).
    static func handleRequest(userId: String, token: String) -> URLRequest? {
        guard ChatRules.isUserId(userId) else { return nil }
        return request("/rest/v1/profiles?select=username&id=eq.\(userId)", token: token)
    }

    /// The account itself, for the 16+ acknowledgement in its metadata (`min_age_ack`).
    static func userRequest(token: String) -> URLRequest {
        request("/auth/v1/user", token: token)
    }

    /// Records the 16+ acknowledgement on the account, as the site's room door does.
    static func ageAckRequest(token: String) -> URLRequest {
        var call = request("/auth/v1/user", token: token)
        call.httpMethod = "PUT"
        call.httpBody = try? JSONSerialization.data(withJSONObject: ["data": ["min_age_ack": 16]])
        call.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return call
    }

    static func claimHandleRequest(want: String, token: String) -> URLRequest? {
        guard want.range(of: "^[a-z0-9_]{3,20}$", options: .regularExpression) != nil else { return nil }
        return write("/rest/v1/rpc/chat_claim_handle", method: "POST", row: ["want": want], token: token)
    }

    private static let columns = "id,room_slug,author_id,author_handle,body,kind,asset_ref,created_at,hidden_at,removed_at,expires_at"

    private static func write(_ path: String, method: String, row: [String: Any], token: String) -> URLRequest? {
        guard let body = try? JSONSerialization.data(withJSONObject: row) else { return nil }
        var call = request(path, token: token)
        call.httpMethod = method
        call.httpBody = body
        call.setValue("application/json", forHTTPHeaderField: "Content-Type")
        call.setValue("return=minimal", forHTTPHeaderField: "Prefer")
        return call
    }

    private static func request(_ pathAndQuery: String, token: String?) -> URLRequest {
        var call = URLRequest(url: SupabaseRoute.url(pathAndQuery)!)
        call.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        call.timeoutInterval = 15
        call.setValue(KJConfig.anonKey, forHTTPHeaderField: "apikey")
        call.setValue("Bearer \(token ?? KJConfig.anonKey)", forHTTPHeaderField: "Authorization")
        call.setValue(KJConfig.userAgent, forHTTPHeaderField: "User-Agent")
        return call
    }
}

// MARK: - A room, live

/// One room's lines, kept current. Reads need no account; posting and reporting need one. Asks
/// for new lines and moderation changes every three seconds between `start()` and `stop()`.
/// Observable, so any number of views read `lines` and a view that comes back finds them there.
/// ponytail: polling; a Supabase Realtime socket can replace `poll()` without changing `lines`.
@MainActor @Observable
final class ChatFeed {
    let room: ChatRoom
    /// The room's visible lines, oldest first.
    private(set) var lines: [ChatMessage] = []
    private(set) var isLoadingOlder = false
    /// Every line the room still holds has been read; there is nothing older to ask for.
    private(set) var reachedStart = false
    /// Why the room could not be read, in plain words; nil while it reads.
    private(set) var error: String?

    /// The account's token and id, or nil signed out. Each app passes its own sign-in store's.
    @ObservationIgnored private let account: () async -> (token: String, userId: String)?
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private var all: [Int64: ChatMessage] = [:]
    @ObservationIgnored private var newest: Int64 = 0
    @ObservationIgnored private var oldest: Int64?
    /// The last moment moderation changes were read, as the server's own `at` reported it.
    @ObservationIgnored private var statesSince = Date().addingTimeInterval(-60)
    /// The first page of history has been read; until then a poll asks for it again.
    @ObservationIgnored private var loaded = false {
        didSet { hasLoaded = loaded }
    }
    /// The first page has arrived: before it, an empty room is still loading, not empty.
    private(set) var hasLoaded = false
    /// Moderation changes already applied (id and time), so the overlap does not apply one twice.
    @ObservationIgnored private var applied: Set<String> = []
    /// Lines the desk hid, or this account reported or deleted: a history or poll answer that was
    /// already on the wire must not put one back (CodeRabbit, 2026-12-11). A restore clears it.
    @ObservationIgnored private var gone: Set<Int64> = []
    /// Counts what was applied to `gone`: a report, a delete, or a poll's moderation changes. A poll
    /// that sees it move while its own answer was on the way drops that answer: a restore read
    /// before a report must not put the line back. The next poll reads both, in their order.
    @ObservationIgnored private var changes = 0
    @ObservationIgnored private var pollTask: Task<Void, Never>?

    var hasOlder: Bool { !reachedStart }

    /// `config` is a test's own; the apps leave it out.
    init(room: ChatRoom, config: URLSessionConfiguration = .ephemeral, account: @escaping () async -> (token: String, userId: String)?) {
        self.room = room
        self.account = account
        config.timeoutIntervalForRequest = 15
        session = URLSession(configuration: config.answeringFromFixtures())
    }

    /// The newest lines, then a check every three seconds until `stop()`. Safe to call again.
    func start() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            if self?.all.isEmpty == true { await self?.loadOlder() }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                await self?.poll()
            }
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
    }

    /// Sixty lines older than the oldest on screen.
    func loadOlder() async {
        guard !reachedStart, !isLoadingOlder else { return }
        isLoadingOlder = true
        defer { isLoadingOlder = false }
        let token = await account()?.token
        guard let request = ChatAPI.historyRequest(room: room.slug, before: oldest, token: token),
              let rows: [ChatMessage] = await fetch(request) else {
            error = "The room did not answer."
            return
        }
        error = nil
        if rows.count < ChatAPI.historyLimit { reachedStart = true }
        for row in rows where !gone.contains(row.id) { all[row.id] = row }
        loaded = true
        // The cursor is the oldest line FETCHED, not the oldest still held: a reported or deleted
        // line leaves `all` and must not move the page back over lines already read.
        if let least = rows.map(\.id).min() { oldest = min(oldest ?? least, least) }
        newest = max(newest, all.keys.max() ?? 0)
        publish()
    }

    private func poll() async {
        // A room whose first page never arrived asks for it again, never for "everything after
        // 0", which is the room's oldest lines.
        guard loaded else { await loadOlder(); return }
        let token = await account()?.token
        if let request = ChatAPI.newerRequest(room: room.slug, after: newest, token: token) {
            if let rows: [ChatMessage] = await fetch(request) {
                for row in rows where !gone.contains(row.id) { all[row.id] = row }
                newest = max(newest, rows.map(\.id).max() ?? newest)
                error = nil
            } else {
                error = "The room is not answering. Lines may be missing until it does."
            }
        }
        // Moderation since the last read that worked, with a minute's overlap for clocks; the
        // window moves only when the read succeeds, so a dropped request loses nothing.
        let began = changes
        if let request = ChatAPI.statesRequest(room: room.slug, since: statesSince.addingTimeInterval(-60), token: token),
           let states: [ChatLineState] = await fetch(request) {
            // Oldest change first: the answer has no order, and a restore listed before the hide
            // it followed would otherwise leave the line gone (CodeRabbit, 2026-12-11).
            let ordered = states.enumerated().sorted {
                let a = ChatClock.date($0.element.at) ?? .distantPast, b = ChatClock.date($1.element.at) ?? .distantPast
                return (a, $0.offset) < (b, $1.offset)
            }.map(\.element)
            let plan = await ChatModeration.plan(ordered, applied: applied, since: statesSince) { id in
                await self.fetch(ChatAPI.lineRequest(id: id, token: token))
            }
            if changes == began {
                for step in plan.steps {
                    switch step {
                    case let .restore(id, rows):
                        gone.remove(id)
                        for row in rows { all[row.id] = row }
                    case let .hide(id):
                        gone.insert(id)
                        all[id] = nil
                    }
                }
                applied.formUnion(plan.applied)
                if plan.since > statesSince { statesSince = plan.since }
                changes += 1
            }
        }
        publish()
    }

    /// Sends a line. Nil when it was taken; otherwise the reason, in the site's words.
    func send(_ body: String, handle: String) async -> String? {
        guard let me = await account() else { return "Sign in under \(KJConfig.signInDoor) to write in a room." }
        guard let request = ChatAPI.postRequest(room: room.slug, body: body, userId: me.userId, handle: handle, token: me.token) else {
            return "A line is 1 to 2,000 characters."
        }
        guard let (data, response) = try? await session.data(for: request) else { return "That did not send." }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 201 || status == 204 {
            await poll()
            return nil
        }
        return ChatRules.explain(status: status, body: data)
    }

    /// Reports a line to the desk; the server hides it at once.
    func report(_ line: ChatMessage) async -> String {
        guard let me = await account(), let request = ChatAPI.reportRequest(messageId: line.id, userId: me.userId, token: me.token) else {
            return "Sign in under \(KJConfig.signInDoor) to report a line."
        }
        guard let (data, response) = try? await session.data(for: request) else { return "That did not reach the desk." }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 201 || status == 204 {
            hide(line)
            return "Reported. It is with the desk."
        }
        if String(decoding: data, as: UTF8.self).contains("23505") { return "You already reported that." }
        return ChatRules.explain(status: status, body: data)
    }

    /// Deletes one of the account's own text lines.
    func delete(_ line: ChatMessage) async -> Bool {
        guard line.kind == "text", let me = await account(), line.author_id == me.userId else { return false }
        guard let (data, response) = try? await session.data(for: ChatAPI.deleteRequest(messageId: line.id, token: me.token)),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let deleted = try? JSONDecoder().decode([[String: Int64]].self, from: data), !deleted.isEmpty else { return false }
        hide(line)
        return true
    }

    /// Takes a line this account reported or deleted off the screen.
    private func hide(_ line: ChatMessage) {
        gone.insert(line.id)
        all[line.id] = nil
        changes += 1
        publish()
    }

    private func publish() {
        let now = Date()
        let next = all.values.filter { $0.isVisible(now: now) }.sorted { $0.id < $1.id }
        // Every poll publishes; only a change is assigned, so a quiet room does not redraw its list.
        if next != lines { lines = next }
    }

    private func fetch<T: Decodable>(_ request: URLRequest) async -> T? {
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}
