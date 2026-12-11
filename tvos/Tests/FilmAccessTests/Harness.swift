// The production FilmStore.requestFullFilm; only the account and the HTTP boundary are replaced.
import Foundation

@MainActor final class AuthStore {
    var accessGeneration = 0
    func validAccessToken() async throws -> String { "token-a" }
}
final class RefuseRedirects: NSObject {}
@MainActor final class Network {
    static var pending: [CheckedContinuation<(Data, URLResponse), Error>] = []
    func data(for request: URLRequest, delegate: RefuseRedirects) async throws -> (Data, URLResponse) {
        try await withCheckedThrowingContinuation { Self.pending.append($0) }
    }
    /// vod-token grants the film.
    static func grant() {
        let url = URL(string: "https://film-test.invalid/functions/v1/vod-token")!
        pending.removeFirst().resume(returning: (Data(#"{"token":"signed-film-token","kind":"buy"}"#.utf8),
            HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!))
    }
}
@MainActor final class FilmStore {
    let auth = AuthStore()
    let urlSession = Network()
// PRODUCTION_METHOD
}

@main struct Harness {
    @MainActor static func asked(_ store: FilmStore, changeAccount: Bool) async -> FilmAccess {
        let film = try! JSONDecoder().decode(Film.self, from: Data(#"{"handle":"fixture-film"}"#.utf8))
        let request = Task { await store.requestFullFilm(film) }
        for _ in 0..<500 where Network.pending.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
        guard !Network.pending.isEmpty else { print("FAIL the film request reaches the suspended HTTP boundary"); exit(1) }
        if changeAccount { store.auth.accessGeneration += 1 }
        Network.grant()
        return await request.value
    }
    @MainActor static func check(_ yes: Bool, _ message: String) {
        guard yes else { print("FAIL \(message)"); exit(1) }
        print("PASS \(message)")
    }
    @MainActor static func main() async {
        let store = FilmStore()
        var granted = false
        if case .granted = await asked(store, changeAccount: false) { granted = true }
        check(granted, "the account that asked for a film is given its grant")
        check(await asked(store, changeAccount: true) == .refused(status: 401),
              "a film grant that lands after sign-out or an account change is refused")
    }
}
