import Foundation
import Testing
@testable import Raft

struct HostAddressTests {
    private func normalized(_ input: String) -> String? {
        if case .success(let url) = HostAddress.normalize(input) { return url.absoluteString }
        return nil
    }

    private func problem(_ input: String) -> HostAddress.Problem? {
        if case .failure(let problem) = HostAddress.normalize(input) { return problem }
        return nil
    }

    @Test func addsHTTPSTrimsAndDropsTrailingSlash() {
        #expect(normalized("raft.acme.dev") == "https://raft.acme.dev")
        #expect(normalized("  https://raft.acme.dev/  ") == "https://raft.acme.dev")
        #expect(normalized("https://raft.acme.dev///") == "https://raft.acme.dev")
        #expect(normalized("HTTPS://Raft.Acme.DEV/Team/") == "https://raft.acme.dev/Team")
        #expect(normalized("raft.acme.dev:8443/raft") == "https://raft.acme.dev:8443/raft")
        #expect(normalized("http://localhost:3000") == "http://localhost:3000")
        #expect(normalized("https://raft.acme.dev/?x=1#y") == "https://raft.acme.dev")
    }

    @Test func emptyAndMalformedAreRefused() {
        #expect(problem("") == .empty)
        #expect(problem("   \n") == .empty)
        #expect(problem("ftp://raft.acme.dev") == .format)
        #expect(problem("mailto:me@acme.dev") == .format)
        #expect(problem("https:/raft.acme.dev") == .format)
        #expect(problem("https://") == .format)
        #expect(problem("raft acme.dev") == .format)
        #expect(problem("https://raft_acme.dev") == .format)
        #expect(problem("https://-raft.acme.dev") == .format)
        #expect(problem("https://raft..acme.dev") == .format)
        #expect(problem("https://user:pass@raft.acme.dev") == .format)
        #expect(problem("raft.acme.dev:abc") == .format)
        #expect(problem("https://raft.acme.dev:99999") == .format)
    }

    @Test func displayHostDropsSchemeAndPath() {
        #expect(HostAddress.displayHost(URL(string: "https://raft.acme.dev/x/y")!) == "raft.acme.dev")
        #expect(HostAddress.displayHost(URL(string: "https://raft.acme.dev:8443")!) == "raft.acme.dev:8443")
        #expect(HostAddress.displayHost(URL(string: "https://raft.acme.dev:443")!) == "raft.acme.dev")
        #expect(RaftEnvironment.production.webDisplayHost == "app.raft.build")
    }
}

struct CustomEnvironmentTests {
    @Test func apiBaseSocketAndWebFollowTheAddresses() {
        let env = RaftEnvironment.custom(web: URL(string: "https://raft.acme.dev")!, api: URL(string: "https://api.raft.acme.dev")!)
        #expect(env.kind == .custom)
        #expect(env.apiBaseURL.absoluteString == "https://api.raft.acme.dev/api/")
        #expect(env.apiURL(path: "auth/login").absoluteString == "https://api.raft.acme.dev/api/auth/login")
        #expect(env.socketBaseURL.absoluteString == "https://api.raft.acme.dev")
        // The same derivation as production: https origin → wss://<host>/socket.io/.
        #expect(RealtimeClient.socketURL(env.socketBaseURL).absoluteString == "wss://api.raft.acme.dev/socket.io/?EIO=4&transport=websocket")
        #expect(env.webDisplayHost == "raft.acme.dev")
    }

    @Test func anAddressEndingInAPIIsNotDoubled() {
        let env = RaftEnvironment.custom(web: URL(string: "https://acme.dev")!, api: URL(string: "https://acme.dev/api")!)
        #expect(env.apiBaseURL.absoluteString == "https://acme.dev/api/")
        #expect(env.socketBaseURL.absoluteString == "https://acme.dev")
        let ported = RaftEnvironment.custom(web: URL(string: "http://localhost:3000")!, api: URL(string: "http://localhost:4000")!)
        #expect(ported.apiBaseURL.absoluteString == "http://localhost:4000/api/")
        #expect(RealtimeClient.socketURL(ported.socketBaseURL).absoluteString == "ws://localhost:4000/socket.io/?EIO=4&transport=websocket")
    }

    @Test func customAPIAddressRoundTrips() {
        let api = URL(string: "https://api.raft.acme.dev")!
        let env = RaftEnvironment.custom(web: URL(string: "https://raft.acme.dev")!, api: api)
        #expect(AppModel.customAPIAddress(of: env) == api)
    }
}

struct HostStorageTests {
    private let acme = RaftEnvironment.custom(web: URL(string: "https://raft.acme.dev")!, api: URL(string: "https://api.raft.acme.dev")!)
    private let other = RaftEnvironment.custom(web: URL(string: "https://raft.other.dev")!, api: URL(string: "https://api.other.dev")!)

    @Test func sessionKeysArePerHost() {
        #expect(RaftEnvironment.production.sessionKey == "session.production", "the key official sessions were always saved under")
        #expect(RaftEnvironment.staging.sessionKey == "session.staging")
        #expect(acme.sessionKey == "session.custom.https://api.raft.acme.dev/api/")
        let keys: Set = [RaftEnvironment.production.sessionKey, RaftEnvironment.staging.sessionKey, acme.sessionKey, other.sessionKey]
        #expect(keys.count == 4)
    }

    @Test func eachHostKeepsItsOwnSession() throws {
        let secure = InMemorySecureStore()
        let vault = SessionVault(secure: secure)
        try vault.save(sampleSession(access: "official"), environment: .production)
        try vault.save(sampleSession(access: "acme"), environment: acme)
        #expect(vault.load(.production)?.tokens.accessToken == "official")
        #expect(vault.load(acme)?.tokens.accessToken == "acme")
        #expect(vault.load(other) == nil)
        vault.clear(acme)
        #expect(vault.load(acme) == nil)
        #expect(vault.load(.production)?.tokens.accessToken == "official", "signing out of a custom host keeps the official sign-in")
    }

    @Test func sessionManagerReadsAndClearsOnlyItsHost() async throws {
        let secure = InMemorySecureStore()
        let vault = SessionVault(secure: secure)
        try vault.save(sampleSession(access: "official"), environment: .production)
        let server = FakeServer(environment: acme)
        let custom = SessionManager(environment: acme, store: vault, refresher: HTTPTokenRefresher(transport: server.transport))
        #expect(await custom.current == nil)
        await custom.signOut()
        let official = SessionManager(environment: .production, store: vault, refresher: HTTPTokenRefresher(transport: FakeServer().transport))
        #expect(await official.current?.tokens.accessToken == "official")
    }

    @Test func hostChoiceIsSavedWithTheCustomAddresses() throws {
        let defaults = try #require(UserDefaults(suiteName: "raft-test-\(UUID().uuidString)"))
        let store = EnvironmentStore(defaults: defaults)
        #expect(store.host == .official)
        #expect(store.customAddresses == nil)
        store.useCustom(web: URL(string: "https://raft.acme.dev")!, api: URL(string: "https://api.raft.acme.dev")!)
        let reread = EnvironmentStore(defaults: defaults)
        #expect(reread.host == .custom)
        #expect(reread.current == acme)
        reread.useOfficial()
        #expect(EnvironmentStore(defaults: defaults).current == .production)
        #expect(EnvironmentStore(defaults: defaults).customAddresses?.web.absoluteString == "https://raft.acme.dev", "kept to prefill the sheet")
        // The debug switch changes what Official means and goes back to it.
        reread.useCustom(web: URL(string: "https://raft.acme.dev")!, api: URL(string: "https://api.raft.acme.dev")!)
        reread.set(.staging)
        #expect(EnvironmentStore(defaults: defaults).current == .staging)
        #expect(EnvironmentStore(defaults: defaults).official == .staging)
    }
}

struct HostProbeTests {
    private final class Script: @unchecked Sendable {
        let lock = NSLock()
        var answers: [String: Result<(Int, String), URLError>] = [:]
        var seen: [URLRequest] = []

        func fetch(_ request: URLRequest) async throws -> (Data, URLResponse) {
            let url = request.url!
            let answer: Result<(Int, String), URLError>? = lock.withLock {
                seen.append(request)
                return answers[url.absoluteString]
            }
            switch answer ?? .failure(URLError(.cannotFindHost)) {
            case .success(let (status, body)):
                return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
            case .failure(let error):
                throw error
            }
        }
    }

    private func probe(_ script: Script) -> HostProbe {
        HostProbe { try await script.fetch($0) }
    }

    private func run(_ script: Script, web: String = "raft.acme.dev", api: String = "api.raft.acme.dev") async -> Result<RaftEnvironment, HostCheckError> {
        do {
            return .success(try await probe(script).check(web: web, api: api, appInfo: testAppInfo))
        } catch let error as HostCheckError {
            return .failure(error)
        } catch {
            Issue.record("unexpected \(error)")
            return .failure(.notRaft)
        }
    }

    private let version = #"{"version":"1.39.1","sha":"55da221fc198a14004b952bee39e235c866ff0ea","builtAt":"2026-11-25T08:01:47Z","branch":"release/v1.39.1"}"#

    @Test func aRaftHostPassesWithItsEnvironment() async throws {
        let script = Script()
        script.answers["https://raft.acme.dev"] = .success((200, "<html></html>"))
        script.answers["https://api.raft.acme.dev/api/version"] = .success((200, version))
        let env = try await run(script).get()
        #expect(env.apiBaseURL.absoluteString == "https://api.raft.acme.dev/api/")
        #expect(env.webURL.absoluteString == "https://raft.acme.dev")
        let versionRequest = try #require(script.seen.first { $0.url?.path() == "/api/version" })
        #expect(versionRequest.httpMethod == "GET")
        #expect(versionRequest.value(forHTTPHeaderField: "Authorization") == nil, "signed out, no token")
    }

    @Test func fieldProblemsComeFirstInFieldOrder() async {
        let script = Script()
        #expect(await run(script, web: "", api: "") == .failure(.empty(.web)))
        #expect(await run(script, web: "ftp://x", api: "") == .failure(.format(.web)))
        #expect(await run(script, web: "raft.acme.dev", api: " ") == .failure(.empty(.api)))
        #expect(await run(script, web: "raft.acme.dev", api: "a b") == .failure(.format(.api)))
        #expect(script.seen.isEmpty, "nothing is sent for an empty or malformed address")
    }

    @Test func notRaftUnreachableAndInsecure() async {
        let html = Script()
        html.answers["https://example.com"] = .success((200, "<html></html>"))
        html.answers["https://example.com/api/version"] = .success((404, "<html>Not found</html>"))
        #expect(await run(html, web: "example.com", api: "example.com") == .failure(.notRaft))

        let otherJSON = Script()
        otherJSON.answers["https://raft.acme.dev"] = .success((200, ""))
        otherJSON.answers["https://api.raft.acme.dev/api/version"] = .success((200, #"{"status":"ok"}"#))
        #expect(await run(otherJSON) == .failure(.notRaft))

        let nowhere = Script()
        #expect(await run(nowhere, web: "nonexistent.invalid", api: "nonexistent.invalid") == .failure(.unreachable(.web)))

        let badCertificate = Script()
        badCertificate.answers["https://raft.acme.dev"] = .failure(URLError(.serverCertificateUntrusted))
        badCertificate.answers["https://api.raft.acme.dev/api/version"] = .success((200, version))
        #expect(await run(badCertificate) == .failure(.insecure(.web)))

        let apiDown = Script()
        apiDown.answers["https://raft.acme.dev"] = .success((200, ""))
        apiDown.answers["https://api.raft.acme.dev/api/version"] = .failure(URLError(.timedOut))
        #expect(await run(apiDown) == .failure(.unreachable(.api)))
    }

    @Test func versionAnswersThatCountAsRaft() {
        #expect(HostProbe.isRaftVersionAnswer(status: 200, body: Data(#"{"version":"1.21.54"}"#.utf8)))
        #expect(HostProbe.isRaftVersionAnswer(status: 200, body: Data(#"{"sha":"55da221fc198a14004b952bee39e235c866ff0ea"}"#.utf8)))
        #expect(HostProbe.isRaftVersionAnswer(status: 503, body: Data(#"{"code":"build_identity_unavailable"}"#.utf8)))
        #expect(!HostProbe.isRaftVersionAnswer(status: 503, body: Data(#"{"code":"other"}"#.utf8)))
        #expect(!HostProbe.isRaftVersionAnswer(status: 404, body: Data(#"{"version":"1.0.0"}"#.utf8)))
        #expect(!HostProbe.isRaftVersionAnswer(status: 200, body: Data(#"{"sha":"not-hex"}"#.utf8)))
        #expect(!HostProbe.isRaftVersionAnswer(status: 200, body: Data("<html></html>".utf8)))
    }

    @Test func cancellationIsNotAnError() {
        #expect(throws: CancellationError.self) { try HostProbe.classify(URLError(.cancelled), field: .web) }
        #expect((try? HostProbe.classify(URLError(.notConnectedToInternet), field: .web)) == .unreachable(.web))
        #expect((try? HostProbe.classify(URLError(.appTransportSecurityRequiresSecureConnection), field: .api)) == .insecure(.api))
    }
}
