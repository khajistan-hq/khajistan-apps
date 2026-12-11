// Actual AuthStore and AuthAPI; in-memory keychain and suspended HTTP boundary only.
import Foundation

enum SupabaseRoute {
    static let base = URL(string: "https://auth-test.invalid")!
    static func url(_ path: String) -> URL? { URL(string: base.absoluteString + path) }
}
@MainActor enum Keychain {
    static var values: [String: Data] = [:]
    static func read(_ account: String) -> Data? { values[account] }
    static func write(_ data: Data, account: String, shared: Bool = false) throws { values[account] = data }
    static func delete(_ account: String) { values.removeValue(forKey: account) }
}
@MainActor final class URLSession {
    static var pending: [(URLRequest, CheckedContinuation<(Data, URLResponse), Error>)] = []
    static var hasFactor = false
    static var logouts: [String] = []
    init(configuration: URLSessionConfiguration) {}
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        if request.url!.path.hasSuffix("logout") {
            Self.logouts.append(request.value(forHTTPHeaderField:"Authorization") ?? "")
            return (Data("{}".utf8),HTTPURLResponse(url:request.url!,statusCode:200,httpVersion:nil,headerFields:nil)!)
        }
        // Answer setup requests at once so each race suspends only the response under test.
        if request.httpMethod == "GET" && request.url!.path.hasSuffix("/auth/v1/user") {
            let body = Self.hasFactor ? #"{"factors":[{"id":"factor-a","factor_type":"totp","status":"verified"}]}"# : #"{"factors":[]}"#
            return (Data(body.utf8),HTTPURLResponse(url:request.url!,statusCode:200,httpVersion:nil,headerFields:nil)!)
        }
        if request.url!.path.hasSuffix("/challenge") {
            return (Data(#"{"id":"challenge-a"}"#.utf8),HTTPURLResponse(url:request.url!,statusCode:200,httpVersion:nil,headerFields:nil)!)
        }
        return try await withCheckedThrowingContinuation { Self.pending.append((request,$0)) }
    }
    static func release(_ user: String, code: Int = 200) {
        let (request, waiter) = pending.removeFirst()
        let object: [String: Any] = ["access_token":"token-"+user,"refresh_token":"refresh-"+user,"expires_in":3600,"user":["id":user,"email":user+"@example.invalid"]]
        waiter.resume(returning:(try! JSONSerialization.data(withJSONObject:object),HTTPURLResponse(url:request.url!,statusCode:code,httpVersion:nil,headerFields:nil)!))
    }
}
struct Failure: Error { let message: String }
@MainActor func check(_ condition: @autoclosure () -> Bool, _ text: String) throws {
    if !condition() { throw Failure(message:text) }
}
// 2026-12-11: bounded for every count, so a regression that never sends the second request fails by name.
@MainActor func waitRequest(count: Int = 1, _ scenario: String = "") async throws {
    for _ in 0..<100 {
        if URLSession.pending.count >= count { return }
        try await Task.sleep(for:.milliseconds(5))
    }
    throw Failure(message:"Missing synthetic auth request \(count) (have \(URLSession.pending.count)) \(scenario)")
}
@MainActor func store(expiresAt: Date = .distantPast) throws -> AuthStore {
    // A request a sign-out sent in the background must not be answered by the next scenario.
    for (_, waiter) in URLSession.pending { waiter.resume(throwing: CancellationError()) }
    URLSession.pending = []; URLSession.logouts = []
    let old=Session(accessToken:"old",refreshToken:"old-refresh",expiresAt:expiresAt,email:"a@example.invalid",userId:"a")
    Keychain.values=["session":try JSONEncoder().encode(old)]
    return AuthStore()
}
@main struct AuthSessionHarness {
    @MainActor static func main() async throws {
        // A stale refresh must neither resurrect a signed-out account nor persist a token.
        for code in [200,401] {
            let auth=try store(); var changes=0
            let observer=auth.observeAccess { changes += 1 }
            let task=Task { try? await auth.validAccessToken() }
            try await waitRequest();await auth.signOut()
            try check(changes == 1 && auth.session == nil,"signout synchronous observer")
            URLSession.release("a",code:code)
            let result=await task.value
            try check(result == nil && auth.session == nil && Keychain.read("session") == nil,"stale refresh after logout")
            auth.removeAccessObserver(observer)
        }
        // A new login wins over an older refresh even when the older request later fails.
        for code in [200,401] {
            let auth=try store()
            let refresh=Task { try? await auth.validAccessToken() };try await waitRequest()
            let login=Task { try? await auth.signIn(email:"b@example.invalid",password:"fixture") }
            try await waitRequest(count: 2, "login over refresh")
            // Resolve login first, then the obsolete refresh.
            URLSession.pending.swapAt(0,1);URLSession.release("b");await login.value
            URLSession.release("a",code:code);let result=await refresh.value
            try check(auth.session?.userId == "b" && result == nil,"stale refresh cannot overwrite or clear new account")
        }
        // A login response after logout cannot sign the viewer back in.
        let auth=try store()
        let login=Task { try? await auth.signIn(email:"b@example.invalid",password:"fixture") };try await waitRequest()
        await auth.signOut();URLSession.release("b");await login.value
        try check(auth.session == nil,"stale login after signout")
        // A normal same-account refresh retains caption access generation.
        let normal=try store();let generation=normal.accessGeneration
        let refresh=Task { try? await normal.validAccessToken() };try await waitRequest();URLSession.release("a")
        let token=await refresh.value
        try check(token == "token-a" && normal.accessGeneration == generation,"same-account refresh preserves lifecycle")
        let same=try store();var invalidated=0
        _ = same.observeAccess { invalidated += 1 }
        let sameLogin=Task { try? await same.signIn(email:"a@example.invalid",password:"fixture") }
        try await waitRequest();URLSession.release("a");await sameLogin.value
        try check(invalidated == 1,"explicit same-account login invalidates old captions")
        // A refused refresh keeps the preview password; a chosen sign-out clears it (shared TV).
        let shared=try store();shared.setPreviewPassword("preview-fixture")
        var ended=0;_ = shared.observeAccess { ended += 1 }
        let refused=Task { try? await shared.validAccessToken() };try await waitRequest()
        URLSession.release("a",code:401);_ = await refused.value
        try check(shared.session == nil && shared.previewPassword == "preview-fixture","a refused refresh keeps the preview password")
        // The apps drop the Reading Room pages from the access observer: a session that ends must reach it.
        try check(ended == 1,"a refused refresh reports the session ended")
        await shared.signOut()
        try check(shared.previewPassword == nil && Keychain.read("preview") == nil,"sign-out clears the preview password")
        // A delayed MFA response must not undo logout or a newer login, including the same user.
        URLSession.hasFactor = true
        for replacement in ["logout", "a", "b", "none"] {
            let mfa = try store()
            let login = Task { try await mfa.signIn(email:"a@example.invalid",password:"fixture") }
            try await waitRequest(); URLSession.release("a"); try await login.value
            try check(mfa.pendingFactorId == "factor-a", "MFA factor is armed")
            let verification = Task { () -> Bool in
                do { try await mfa.verifyCode("123456"); return true } catch { return false }
            }
            try await waitRequest()
            try check(URLSession.pending.first?.0.url?.path.hasSuffix("/verify") == true, "MFA verification is suspended")
            if replacement == "logout" { await mfa.signOut() }
            else if replacement != "none" {
                let newer = Task { try await mfa.signIn(email:replacement+"@example.invalid",password:"fixture") }
                try await waitRequest(count: 2, "newer MFA sign-in")
                URLSession.pending.swapAt(0,1); URLSession.release(replacement); try await newer.value
            }
            let saved = Keychain.read("session")
            URLSession.release("a")
            let succeeded = await verification.value
            if replacement == "none" {
                try check(succeeded && mfa.session?.userId == "a" && mfa.pendingFactorId == nil, "current MFA succeeds")
            } else {
                try check(!succeeded && Keychain.read("session") == saved, "stale MFA cannot persist a session")
                try check(mfa.session?.userId == (replacement == "logout" ? nil : replacement), "stale MFA cannot replace current account")
                try check(mfa.pendingFactorId == (replacement == "logout" ? nil : "factor-a"), "stale MFA cannot clear a newer factor")
            }
        }
        let preview = try store()
        var observed: [String?] = []
        preview.onPreviewPasswordChange = { observed.append(preview.previewPassword) }
        preview.setPreviewPassword("fixture-preview-one")
        preview.setPreviewPassword("fixture-preview-one")
        preview.setPreviewPassword("fixture-preview-two")
        preview.clearPreviewPassword()
        preview.clearPreviewPassword()
        try check(observed == ["fixture-preview-one", "fixture-preview-two", nil, nil],
                  "preview callbacks see updated state; unchanged save is quiet and every Clear invalidates")
        // Sign-out tells the server with a token it accepts: a current one as it is, an expired one
        // refreshed first (the server refuses a logout with an expired token, and the session would
        // live on there). The refreshed session is never kept on the device.
        do {
            let current=try store(expiresAt:Date().addingTimeInterval(3600))
            var ended=0;_ = current.observeAccess { ended += 1 }
            await current.signOut()
            try check(ended == 1,"sign-out reports the session ended")
            for _ in 0..<100 where URLSession.logouts.isEmpty { try await Task.sleep(for:.milliseconds(5)) }
            try check(URLSession.logouts == ["Bearer old"] && URLSession.pending.isEmpty,"current token signs out as it is")
            let expired=try store()
            await expired.signOut()
            try check(expired.session == nil && Keychain.read("session") == nil,"expired signout clears at once")
            try await waitRequest()
            try check(URLSession.pending[0].0.url!.query == "grant_type=refresh_token" && URLSession.logouts.isEmpty,"expired signout refreshes before logout")
            URLSession.release("a")
            for _ in 0..<100 where URLSession.logouts.isEmpty { try await Task.sleep(for:.milliseconds(5)) }
            try check(URLSession.logouts == ["Bearer token-a"],"expired signout logs out with the refreshed token")
            try check(expired.session == nil && Keychain.read("session") == nil,"refreshed session is never kept")
        }
        // Signing in again while the old sign-out is still telling the server: whichever answer
        // comes back first, the new account stays signed in and only the old session is logged out.
        for signInFirst in [true,false] {
            let racing=try store()
            await racing.signOut()
            try await waitRequest()
            let login=Task { try? await racing.signIn(email:"b@example.invalid",password:"fixture") }
            try await waitRequest(count: 2, "sign-in during sign-out")
            if signInFirst { URLSession.pending.swapAt(0,1);URLSession.release("b");await login.value;URLSession.release("a") }
            else { URLSession.release("a");URLSession.release("b");await login.value }
            for _ in 0..<100 where URLSession.logouts.isEmpty { try await Task.sleep(for:.milliseconds(5)) }
            let kept=Keychain.read("session").flatMap { try? JSONDecoder().decode(Session.self,from:$0) }
            try check(racing.session?.userId == "b" && kept?.userId == "b","a late sign-out cannot replace a new sign-in")
            try check(URLSession.logouts == ["Bearer token-a"],"a late sign-out logs out the old session only")
        }
        print("PASS sixteen actual AuthStore scenarios; no external network")
    }
}
