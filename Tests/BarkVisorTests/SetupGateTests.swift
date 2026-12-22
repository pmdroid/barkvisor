import Foundation
import GRDB
import JWTKit
import NIOCore
import Testing
import Vapor
@testable import BarkVisor
@testable import BarkVisorCore

@Suite("Setup gate (PAS-4308)")
struct SetupGateTests {
    private struct Fixture {
        let app: Application
        let keys: JWTKeyCollection
        let setup: SetupMiddleware
        var pool: DatabasePool {
            app.database.pool
        }

        func send(
            _ method: HTTPMethod = .GET,
            _ path: String,
            from peerIP: String,
            host: String = "localhost:7777",
            token: String? = nil,
            json: String? = nil,
            headers: [String: String] = [:],
        ) async throws -> Response {
            let request = try Request(
                application: app,
                method: method,
                url: URI(string: path),
                collectedBody: json.map { ByteBuffer(string: $0) },
                remoteAddress: SocketAddress(ipAddress: peerIP, port: 4_321),
                on: app.eventLoopGroup.next(),
            )
            request.headers.replaceOrAdd(name: .host, value: host)
            if let token { request.headers.bearerAuthorization = .init(token: token) }
            for (name, value) in headers {
                request.headers.replaceOrAdd(name: name, value: value)
            }
            if let json {
                request.headers.contentType = .json
            }
            return try await app.responder.respond(to: request).get()
        }

        func access(from peerIP: String, token: String? = nil) async throws -> SetupAccess {
            let response = try await send(.GET, "/api/setup/status", from: peerIP, token: token)
            #expect(response.status == .ok)
            return try response.content.decode(SetupController.StatusResponse.self).access
        }

        /// Every registered setup route but `status`, so a route added later is covered too.
        var gatedRoutes: [(method: HTTPMethod, path: String)] {
            app.routes.all
                .map { ($0.method, "/" + $0.path.map(\.description).joined(separator: "/")) }
                .filter { SetupMiddleware.isSetupAPIPath($0.1) && $0.1 != "/api/setup/status" }
        }
    }

    private func withFixture(_ body: (Fixture) async throws -> Void) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "setup-gate-\(UUID().uuidString)",
        )
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let database = try AppDatabase(path: dir.appendingPathComponent("test.sqlite").path)
        try database.migrate()
        var env = Environment(name: "testing", arguments: ["barkvisor-test"])
        env.commandInput = CommandInput(arguments: ["barkvisor-test"])
        let app = try await Application.make(env)
        app.logger.logLevel = .critical
        app.database = database
        let keys = JWTKeyCollection()
        await keys.add(hmac: .init(from: "setup-gate-test-secret"), digestAlgorithm: .sha256)
        let setup = SetupMiddleware(dbPool: database.pool)
        let limiter = RateLimitMiddleware(store: RateLimitStore(maxAttempts: 1_000, window: 60))
        app.middleware.use(StructuredErrorMiddleware())
        app.middleware.use(setup)
        do {
            try app.register(collection: SetupController(setupMiddleware: setup, keys: keys))
            try app.register(collection: AuthController(keys: keys, loginRateLimit: limiter))
            app.grouped(SetupOrJWTMiddleware(setup: setup, jwt: JWTAuthMiddleware(keys: keys)))
                .post("api", "pairing", "join") { _ in HTTPStatus.accepted }
            try await AuthModeTesting.withOverride(.secure) {
                try await body(Fixture(app: app, keys: keys, setup: setup))
            }
        } catch {
            try? await app.asyncShutdown()
            throw error
        }
        try? await app.asyncShutdown()
    }

    private func addPasskey(_ pool: DatabasePool) async throws -> User {
        try await pool.write { db in
            let user = try User.ensureSetupAdmin(db)
            try PasskeyCredential(
                id: "passkey-1",
                userId: user.id,
                credentialId: "credential-1",
                publicKey: Data([1]),
                signCount: 0,
                name: "Laptop",
                createdAt: "2026-01-01T00:00:00Z",
                lastUsedAt: nil,
            ).insert(db)
            return user
        }
    }

    @Test func `another computer needs a code for every step`() async throws {
        try await withFixture { fixture in
            #expect(fixture.gatedRoutes.count >= 18)
            for route in fixture.gatedRoutes {
                let response = try await fixture.send(route.method, route.path, from: "192.168.1.30")
                #expect(response.status == .forbidden, "\(route.method) \(route.path)")
            }
            #expect(try await fixture.access(from: "192.168.1.30") == .code)
            let users = try await fixture.pool.read { try User.fetchCount($0) }
            #expect(users == 0)
        }
    }

    @Test func `the Device itself needs no code before the first passkey`() async throws {
        try await withFixture { fixture in
            #expect(try await fixture.access(from: "127.0.0.1") == .open)
            let named = try await fixture.send(.GET, "/api/setup/device-name", from: "127.0.0.1")
            #expect(named.status == .ok)
        }
    }

    @Test func `a proxy or a strange name is not the Device itself`() async throws {
        try await withFixture { fixture in
            let proxied = try await fixture.send(
                .GET, "/api/setup/device-name", from: "127.0.0.1",
                headers: ["X-Forwarded-For": "192.168.1.30"],
            )
            #expect(proxied.status == .forbidden)
            let renamed = try await fixture.send(
                .GET, "/api/setup/device-name", from: "127.0.0.1", host: "evil.example",
            )
            #expect(renamed.status == .forbidden)
            let crossSite = try await fixture.send(
                .POST, "/api/setup/admin", from: "127.0.0.1",
                json: #"{"username":"admin","password":"long-enough-password"}"#,
                headers: ["Origin": "http://evil.example"],
            )
            #expect(crossSite.status == .forbidden)
        }
    }

    @Test func `after the first passkey every browser needs a session`() async throws {
        try await withFixture { fixture in
            let user = try await addPasskey(fixture.pool)
            for peer in ["127.0.0.1", "192.168.1.30"] {
                for route in fixture.gatedRoutes {
                    let response = try await fixture.send(route.method, route.path, from: peer)
                    #expect(response.status == .forbidden, "\(peer) \(route.method) \(route.path)")
                }
                #expect(try await fixture.access(from: peer) == .signin)
            }
            let token = try await AuthService.signAccessToken(user: user, keys: fixture.keys)
            #expect(try await fixture.access(from: "192.168.1.30", token: token) == .open)
            let named = try await fixture.send(
                .GET, "/api/setup/device-name", from: "192.168.1.30", token: token,
            )
            #expect(named.status == .ok)
        }
    }

    @Test func `only an admin session opens setup`() async throws {
        try await withFixture { fixture in
            _ = try await addPasskey(fixture.pool)
            let inference = User(
                id: "agent",
                username: "agent",
                password: "",
                createdAt: "2026-01-01T00:00:00Z",
                role: UserRole.inference.rawValue,
            )
            try await fixture.pool.write { try inference.insert($0) }
            let weak = try await AuthService.signAccessToken(user: inference, keys: fixture.keys)
            #expect(try await fixture.access(from: "192.168.1.30", token: weak) == .signin)
            #expect(try await fixture.access(from: "192.168.1.30", token: "nonsense") == .signin)
        }
    }

    @Test func `the printed code opens setup once`() async throws {
        try await withFixture { fixture in
            let issued = try await SignInCodeService.issue(
                db: fixture.pool, port: 7_777, joinedHome: false, interfaces: [],
            )
            #expect(!issued.setupFinished)
            let body = #"{"code":"\#(issued.code)"}"#
            let first = try await fixture.send(
                .POST, "/api/auth/login-offers/redeem", from: "192.168.1.30", json: body,
            )
            #expect(first.status == .ok)
            let token = try first.content.decode(LoginResponse.self).token
            #expect(try await fixture.access(from: "192.168.1.30", token: token) == .open)
            let second = try await fixture.send(
                .POST, "/api/auth/login-offers/redeem", from: "192.168.1.31", json: body,
            )
            #expect(second.status == .unauthorized)
            #expect(try await fixture.access(from: "192.168.1.31") == .code)
        }
    }

    @Test func `adding the first person hands out the session for the next steps`() async throws {
        try await withFixture { fixture in
            let created = try await fixture.send(
                .POST, "/api/setup/admin", from: "127.0.0.1",
                json: #"{"username":"admin","password":"long-enough-password"}"#,
            )
            #expect(created.status == .ok)
            let token = try created.content.decode(SetupController.AdminResponse.self).token
            let anonymous = try await fixture.send(.GET, "/api/setup/library", from: "127.0.0.1")
            #expect(anonymous.status == .forbidden)
            let signedIn = try await fixture.send(
                .GET, "/api/setup/library", from: "127.0.0.1", token: token,
            )
            #expect(signedIn.status == .ok)
        }
    }

    @Test func `setup can move to another address with a code of its own`() async throws {
        try await withFixture { fixture in
            fixture.app.tailscaleServe = TailscaleServe(port: 7_777, executable: nil)
            let shown = try await fixture.send(.GET, "/api/setup/secure-address", from: "127.0.0.1")
            #expect(shown.status == .ok)
            let choices = try shown.content.decode(SecureAddressController.StatusResponse.self)
            #expect(choices.secureUrl == nil && !choices.tailscale.installed)
            let refused = try await fixture.send(
                .POST, "/api/setup/secure-address/tailscale", from: "127.0.0.1",
            )
            #expect(refused.status == .badRequest)

            let moved = try await fixture.send(.POST, "/api/setup/secure-address/code", from: "127.0.0.1")
            let code = try moved.content.decode(SetupController.MoveCodeResponse.self).code
            let redeemed = try await fixture.send(
                .POST, "/api/auth/login-offers/redeem", from: "100.80.1.9", json: #"{"code":"\#(code)"}"#,
            )
            let token = try redeemed.content.decode(LoginResponse.self).token
            #expect(try await fixture.access(from: "100.80.1.9", token: token) == .open)
        }
    }

    @Test func `status names the server and the saved address`() async throws {
        try await withFixture { fixture in
            func status() async throws -> SetupController.StatusResponse {
                try await fixture.send(.GET, "/api/setup/status", from: "192.168.1.30")
                    .content.decode(SetupController.StatusResponse.self)
            }
            let before = try await status()
            #expect(before.secureUrl == nil)
            try await fixture.pool.write { db in
                try RemoteAccessSettings.rememberSecureUrl(origin: "https://bark.example.com", db: db)
            }
            let after = try await status()
            #expect(after.secureUrl == "https://bark.example.com")
            #expect(after.instance == before.instance && !after.instance.isEmpty)
        }
    }

    @Test func `setup finishes without a passkey only when asked to`() async throws {
        try await withFixture { fixture in
            let library = FileManager.default.temporaryDirectory.path
            try await fixture.pool.write { db in
                try AppSetting(key: LibrarySettings.imageDirectoryKey, value: library).save(db)
            }
            func complete(_ json: String?) async throws -> Response {
                try await fixture.send(.POST, "/api/setup/complete", from: "127.0.0.1", json: json)
            }
            #expect(try await complete(nil).status == .badRequest)
            #expect(try await complete(#"{"withoutPasskey":false}"#).status == .badRequest)
            #expect(try await fixture.pool.read { try !User.hasProvisionedAdmin($0) })

            let done = try await complete(#"{"withoutPasskey":true}"#)
            #expect(done.status == .ok)
            let token = try #require(done.content.decode(SetupController.CompleteResponse.self).token)
            #expect(try await fixture.access(from: "192.168.1.30", token: token) == .open)
            #expect(try await fixture.access(from: "127.0.0.1") == .signin)

            // A restart still knows that setup is finished.
            #expect(SetupMiddleware(dbPool: fixture.pool).isSetupComplete)
            let issued = try await SignInCodeService.issue(
                db: fixture.pool, port: 7_777, joinedHome: false, interfaces: [],
            )
            #expect(issued.setupFinished)
            let admin = try await fixture.pool.read { try User.fetchProvisionedAdmin($0) }
            #expect(admin?.username == "admin")
            #expect(try await complete(#"{"withoutPasskey":true}"#).status == .forbidden)
        }
    }

    @Test func `joining a Home goes through the same gate`() async throws {
        try await withFixture { fixture in
            let remote = try await fixture.send(.POST, "/api/pairing/join", from: "192.168.1.30")
            #expect(remote.status == .forbidden)
            let local = try await fixture.send(
                .POST, "/api/pairing/join", from: "127.0.0.1", host: "127.0.0.1:7777",
            )
            #expect(local.status == .accepted)
            _ = try await addPasskey(fixture.pool)
            let later = try await fixture.send(.POST, "/api/pairing/join", from: "127.0.0.1")
            #expect(later.status == .forbidden)
            fixture.setup.markComplete()
            let finished = try await fixture.send(.POST, "/api/pairing/join", from: "127.0.0.1")
            #expect(finished.status == .unauthorized)
        }
    }

    @Test func `sign-in answers during setup and the rest stays closed`() async throws {
        try await withFixture { fixture in
            let passkey = try await fixture.send(
                .POST, "/api/auth/passkeys/login/begin", from: "192.168.1.30", json: "{}",
            )
            #expect(passkey.status != .serviceUnavailable)
            let other = try await fixture.send(.GET, "/api/vms", from: "192.168.1.30")
            #expect(other.status == .serviceUnavailable)
            #expect(!SetupMiddleware.isSignInPath("/api/auth/login-offers"))
            #expect(!SetupMiddleware.isSignInPath("/api/auth/passkeys"))
        }
    }
}
