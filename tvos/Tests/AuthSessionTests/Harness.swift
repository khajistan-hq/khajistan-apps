// Actual AuthStore and AuthAPI; in-memory keychain and suspended HTTP boundary only.
import Foundation

enum SupabaseRoute {
    nonisolated(unsafe) static var base = URL(string: "https://auth-test.invalid")!
    /// What the route's own send was given, and the answers it hands back, in order.
    @MainActor static var sent: [URLRequest] = []
    @MainActor static var answers: [(Int, String)] = []
    @MainActor static func data(for request: URLRequest, session: URLSession) async throws -> (Data, URLResponse) {
        sent.append(request)
        let (code, body) = answers.isEmpty ? (404, "") : answers.removeFirst()
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
    }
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
    /// Set to hold the factor lookup's answer back until it is resumed.
    static var holdsUser = false
    static var user: CheckedContinuation<Void, Never>?
    static let shared = URLSession(configuration: .ephemeral)
    init(configuration: URLSessionConfiguration) {}
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        if request.url!.path.hasSuffix("logout") {
            Self.logouts.append(request.value(forHTTPHeaderField:"Authorization") ?? "")
            return (Data("{}".utf8),HTTPURLResponse(url:request.url!,statusCode:200,httpVersion:nil,headerFields:nil)!)
        }
        // Answer setup requests at once so each race suspends only the response under test.
        if request.httpMethod == "GET" && request.url!.path.hasSuffix("/auth/v1/user") {
            if Self.holdsUser { await withCheckedContinuation { Self.user = $0 } }
            let body = Self.hasFactor ? #"{"factors":[{"id":"factor-a","factor_type":"totp","status":"verified"}]}"# : #"{"factors":[]}"#
            return (Data(body.utf8),HTTPURLResponse(url:request.url!,statusCode:200,httpVersion:nil,headerFields:nil)!)
        }
        if request.url!.path.hasSuffix("/challenge") {
            return (Data(#"{"id":"challenge-a"}"#.utf8),HTTPURLResponse(url:request.url!,statusCode:200,httpVersion:nil,headerFields:nil)!)
        }
        return try await withCheckedThrowingContinuation { Self.pending.append((request,$0)) }
    }
    /// A code of 400 or more answers as the auth server refuses a refresh token.
    static func release(_ user: String, code: Int = 200, token: String? = nil) {
        if code >= 400 { return answer(code, #"{"code":400,"error_code":"refresh_token_not_found","msg":"Invalid Refresh Token: Refresh Token Not Found"}"#) }
        let (request, waiter) = pending.removeFirst()
        let object: [String: Any] = ["access_token":token ?? "token-"+user,"refresh_token":"refresh-"+user,"expires_in":3600,"user":["id":user,"email":user+"@example.invalid"]]
        waiter.resume(returning:(try! JSONSerialization.data(withJSONObject:object),HTTPURLResponse(url:request.url!,statusCode:code,httpVersion:nil,headerFields:nil)!))
    }
}
extension URLSession {
    static func answer(_ code: Int, _ body: String) {
        let (request, waiter) = pending.removeFirst()
        waiter.resume(returning:(Data(body.utf8),HTTPURLResponse(url:request.url!,statusCode:code,httpVersion:nil,headerFields:nil)!))
    }
}
/// The sign-in screens' own asking, lifted from the views by the script.
@MainActor struct ScreenModel { let auth: AuthStore }
#if AUTH_TVOS
@MainActor final class PhoneProbe {
    let model: ScreenModel
    var phase: Phase = .asking
    var gaveUp = false, done = false
    init(_ auth: AuthStore) { model = ScreenModel(auth: auth) }
    func usePassword(_ unavailable: Bool) { gaveUp = true }
    func signedIn() async { done = true }
    // PRODUCTION_PHONE_SIGN_IN
}
#else
@MainActor final class ApproveProbe {
    let model: ScreenModel
    var typed = "QRT4-MXZ7", note: String?, busy = false
    var phase: Phase = .entering
    init(_ auth: AuthStore) { model = ScreenModel(auth: auth) }
    // PRODUCTION_TV_APPROVE
}
#endif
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
        // Only the auth server's own refusal ends the session: a page or a gateway's answer does not.
        for (code, body) in [(200,"<html>Welcome to the hotel Wi-Fi</html>"),(200,"{}"),(403,"<html>Attention Required! | Cloudflare</html>"),
                             (404,"<html>Not found</html>"),(401,"Authentication required."),
                             (401,#"{"message":"Invalid API key","hint":"Double check your Supabase `anon` key."}"#),
                             (403,#"{"code":403,"message":"Forbidden"}"#),
                             (409,#"{"code":409,"error_code":"conflict","msg":"Too many concurrent token refresh requests"}"#),
                             (429,#"{"code":429,"error_code":"over_request_rate_limit","msg":"Request rate limit reached"}"#),(503,"")] {
            let kept=try store()
            let asked=Task { () -> Error? in do { _ = try await kept.validAccessToken(); return nil } catch { return error } }
            try await waitRequest();URLSession.answer(code,body)
            let error=await asked.value
            try check(kept.session?.userId == "a" && Keychain.read("session") != nil && error is AuthStoreError,"a \(code) that is not the auth server's refusal keeps the session: \(body.prefix(40))")
        }
        for body in [#"{"code":"refresh_token_not_found","message":"Invalid Refresh Token: Refresh Token Not Found"}"#,
                     #"{"code":400,"error_code":"validation_failed","msg":"Refresh token is not valid"}"#,
                     #"{"error":"invalid_grant","error_description":"Invalid Refresh Token: Already Used"}"#] {
            let out=try store()
            let asked=Task { () -> Error? in do { _ = try await out.validAccessToken(); return nil } catch { return error } }
            try await waitRequest();URLSession.answer(400,body)
            let error=await asked.value
            try check(out.session == nil && Keychain.read("session") == nil && error is AuthError,"the auth server's refusal signs out: \(body.prefix(60))")
        }
        // A factor lookup answered after the code was accepted does not ask for the code again.
        do {
            URLSession.hasFactor = true
            func jwt(_ aal: String) -> String { "h." + Data(#"{"aal":"\#(aal)"}"#.utf8).base64EncodedString().replacingOccurrences(of:"=",with:"") + ".s" }
            let late=try store()
            let login=Task { try await late.signIn(email:"a@example.invalid",password:"fixture") }
            try await waitRequest();URLSession.release("a",token:jwt("aal1"));try await login.value
            URLSession.holdsUser = true
            let lookup=Task { await late.rearmCode() }
            for _ in 0..<100 where URLSession.user == nil { try await Task.sleep(for:.milliseconds(5)) }
            let code=Task { try await late.verifyCode("123456") }
            try await waitRequest();URLSession.release("a",token:jwt("aal2"));try await code.value
            try check(late.session?.assurance == "aal2" && late.pendingFactorId == nil && URLSession.user != nil,"the code is accepted while a lookup is out")
            URLSession.holdsUser = false;URLSession.user?.resume();URLSession.user = nil;await lookup.value
            try check(late.pendingFactorId == nil,"a late factor lookup does not ask an aal2 session for a code")
            URLSession.hasFactor = false
        }
        // Signing in on a TV goes by the route in force now, with the route's own second try.
        SupabaseRoute.sent = []
        _ = TVSignIn.startRequest()
        let direct = SupabaseRoute.base
        SupabaseRoute.base = URL(string: "https://proxy-test.invalid/sb")!
        try check(TVSignIn.startRequest().url?.absoluteString == "https://proxy-test.invalid/sb/functions/v1/tv-sign-in","the TV sign-in follows a route that changed")
        SupabaseRoute.base = direct
        #if AUTH_TVOS
        do {
            let phone=PhoneProbe(try store(expiresAt:Date().addingTimeInterval(3600)))
            let device=String(repeating:"d",count:43)
            SupabaseRoute.answers = [(200,#"{"device_code":"\#(device)","user_code":"QRT4-MXZ7","verification_uri":"https://a.invalid","verification_uri_complete":"https://a.invalid?code=QRT4-MXZ7","interval":2,"expires_in":600}"#),
                                     (200,#"{"status":"expired"}"#)]
            let asking=Task { await phone.run() }
            for _ in 0..<2000 where SupabaseRoute.sent.count < 2 && URLSession.pending.isEmpty { try await Task.sleep(for:.milliseconds(5)) }
            try check(SupabaseRoute.sent.count == 2 && URLSession.pending.isEmpty,"the TV asks for its code and its approval on the route")
            await asking.value
            try check(phone.phase == .expired && !phone.gaveUp,"and reads both answers")
        }
        #else
        for step in ["peek","approve"] {
            func ask(_ probe: ApproveProbe) async { if step == "peek" { await probe.peek() } else { await probe.approve("QRT4MXZ7") } }
            // An expired token and a server fault, then no network: not a reason to sign in.
            for offline in [false,true] {
                let away=ApproveProbe(try store())
                let asking=Task { await ask(away) };try await waitRequest()
                if offline { URLSession.pending.removeFirst().1.resume(throwing:URLError(.notConnectedToInternet)) } else { URLSession.answer(503,"") }
                await asking.value
                try check(away.note == "No connection. Try again." && away.model.auth.session != nil,"\(step): a failed refresh says there is no connection (said: \(away.note ?? "nothing"))")
            }
            let refusedHere=ApproveProbe(try store())
            let asking=Task { await ask(refusedHere) };try await waitRequest();URLSession.release("a",code:400);await asking.value
            try check(refusedHere.note == "Sign in on this phone first.","\(step): a refused session asks for a sign-in")
            SupabaseRoute.sent = [];SupabaseRoute.answers = [(200,#"{"device_label":"Apple TV","created_at":"2026-12-25T00:00:00Z","expires_at":"2026-12-25T00:10:00Z","same_network":true}"#)]
            let here=ApproveProbe(try store(expiresAt:Date().addingTimeInterval(3600)))
            let sending=Task { await ask(here) }
            for _ in 0..<2000 where SupabaseRoute.sent.isEmpty && URLSession.pending.isEmpty { try await Task.sleep(for:.milliseconds(5)) }
            try check(SupabaseRoute.sent.count == 1 && URLSession.pending.isEmpty,"\(step): the phone asks on the route")
            await sending.value
            try check(here.note == nil && here.phase != .entering,"\(step): and reads the answer")
        }
        #endif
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
        print("PASS actual AuthStore and TV sign-in scenarios; no external network")
    }
}
