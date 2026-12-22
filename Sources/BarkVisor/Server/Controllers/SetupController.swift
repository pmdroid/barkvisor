import BarkVisorCore
import Foundation
import GRDB
import JWTKit
import Vapor

/// Handles the web-based onboarding wizard. Every step but `status` goes through
/// `SetupGateMiddleware`. Mutating steps 404 after setup.
struct SetupController: RouteCollection {
    let setupMiddleware: SetupMiddleware
    let keys: JWTKeyCollection

    func boot(routes: any RoutesBuilder) throws {
        let open = routes.grouped("api", "setup")
        open.get("status", use: getStatus)
        let setup = open.grouped(SetupGateMiddleware(keys: keys))
        setup.post("admin", use: createAdmin)
        setup.post("passkeys", "register", "begin", use: passkeyRegisterBegin)
        setup.post("passkeys", "register", "finish", use: passkeyRegisterFinish)
        setup.get("interfaces", use: listInterfaces)
        setup.post("bridge", use: installBridge)
        setup.post("bridge", "skip", use: skipBridge)
        setup.post("repositories", "sync", use: syncRepositories)
        setup.get("repositories", "status", use: repositorySyncStatus)
        setup.get("library", use: getLibrary)
        setup.put("library", use: updateLibrary)
        setup.get("device-name", use: getDeviceName)
        setup.put("device-name", use: updateDeviceName)
        setup.get("browse", use: browseDirectory)
        setup.post("browse", "mkdir", use: createBrowseFolder)
        setup.get("secure-address", use: getSecureAddress)
        setup.post("secure-address", "tailscale", use: turnOnTailscale)
        setup.post("secure-address", "code", use: issueMoveCode)
        setup.post("complete", use: complete)
    }

    static let mutatingSetupPaths = [
        "/api/setup/admin",
        "/api/setup/passkeys/register/begin",
        "/api/setup/passkeys/register/finish",
        "/api/setup/library",
        "/api/setup/device-name",
        "/api/setup/complete",
    ]

    // MARK: - Status

    struct StatusResponse: Content {
        let complete: Bool
        /// Shared identity landed after a pairing join (admin exists). A receipt
        /// alone is not enough — applyTrust persists it before pin / identity.
        let joined: Bool
        let admin: Bool
        let authDisabled: Bool
        let authMode: String
        let proxied: Bool
        /// What this browser needs before it can take the next setup step.
        let access: SetupAccess
        /// Changes with every start. A browser compares it to tell that another address
        /// reaches this same server.
        let instance: String
        /// The saved address where passkeys work.
        let secureUrl: String?
    }

    static let instance = UUID().uuidString

    /// Resume join-ready only after identity is complete. A pairing receipt can
    /// exist after a failed applyTrust; finishSetup then has no admin and no Back.
    static func shouldReportJoined(hasReceipt: Bool, hasAdmin: Bool) -> Bool {
        hasReceipt && hasAdmin
    }

    static func isSetupFinished(
        middlewareComplete: Bool,
        joined: Bool,
        libraryChosen: Bool,
    ) -> Bool {
        middlewareComplete && (joined || libraryChosen)
    }

    @Sendable
    func getStatus(req: Request) async throws -> StatusResponse {
        let snapshot = try await req.db.read { db in
            try (
                hasAdmin: User.hasProvisionedAdmin(db),
                libraryChosen: LibrarySettings.hasExplicitDirectory(from: db),
                secureUrl: RemoteAccessSettings.loadSecureUrl(from: db),
            )
        }
        let joined = Self.shouldReportJoined(
            hasReceipt: PairingService.hasPairedReceipt(dataDir: Config.dataDir),
            hasAdmin: snapshot.hasAdmin,
        )
        let bypassed = AuthBypass.allows(req)
        return try await StatusResponse(
            complete: bypassed || Self.isSetupFinished(
                middlewareComplete: setupMiddleware.isSetupComplete,
                joined: joined,
                libraryChosen: snapshot.libraryChosen,
            ),
            joined: joined,
            admin: snapshot.hasAdmin,
            authDisabled: bypassed,
            authMode: Config.authMode.rawValue,
            proxied: AuthBypass.isProxied(req),
            access: SetupAccess.evaluate(req, keys: keys),
            instance: Self.instance,
            secureUrl: snapshot.secureUrl,
        )
    }

    // MARK: - Admin User

    struct AdminRequest: Content {
        let username: String
        let password: String
    }

    struct AdminResponse: Content {
        let success: Bool
        /// Setup asks for a session from here on.
        let token: String
    }

    @Sendable
    func createAdmin(req: Request) async throws -> AdminResponse {
        guard !setupMiddleware.isSetupComplete else {
            throw Abort(.notFound)
        }
        let body = try req.content.decode(AdminRequest.self)

        guard body.password.count >= 10 else {
            throw Abort(.badRequest, reason: "Password must be at least 10 characters")
        }
        guard !body.username.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw Abort(.badRequest, reason: "Username must not be empty")
        }

        let hash = try Bcrypt.hash(body.password)
        let admin = try await req.db.write { db in
            // Create user if not exists, or set password if empty
            if let existing = try User.filter(User.Columns.username == body.username).fetchOne(db) {
                guard existing.password.isEmpty else {
                    throw Abort(.conflict, reason: "Password already set for this user")
                }
                try Self.setPasswordIfEmpty(
                    username: body.username,
                    hash: hash,
                    db: db,
                )
                return existing
            } else {
                let existingCount = try User.fetchCount(db)
                let user = User(
                    id: UUID().uuidString,
                    username: body.username,
                    password: hash,
                    createdAt: iso8601.string(from: Date()),
                    role: UserRolePolicy.roleForNewUser(existingUserCount: existingCount).rawValue,
                )
                try user.insert(db)
                return user
            }
        }

        return try await AdminResponse(
            success: true,
            token: AuthService.signAccessToken(user: admin, keys: keys),
        )
    }

    @Sendable
    func passkeyRegisterBegin(req: Request) async throws -> Response {
        guard !setupMiddleware.isSetupComplete else {
            throw Abort(.notFound)
        }
        let body = (try? req.content.decode(PasskeyRegisterBeginRequest.self)) ?? PasskeyRegisterBeginRequest()
        let user = try await req.db.write { db in
            try User.ensureSetupAdmin(db)
        }
        let rp = try PasskeyService.relyingParty(
            hostHeader: req.headers[.host].first,
            originHeader: req.headers[.origin].first,
        )
        let begin = try await PasskeyService.beginRegister(
            user: user, name: body.name, rp: rp, db: req.db,
        )
        var headers = HTTPHeaders()
        headers.contentType = .json
        return try Response(status: .ok, headers: headers, body: .init(data: begin.responseBody()))
    }

    struct SetupPasskeyResponse: Content {
        let id: String
        let name: String
        let createdAt: String
        let credentialId: String
        /// Setup asks for a session from here on.
        let token: String
    }

    @Sendable
    func passkeyRegisterFinish(req: Request) async throws -> SetupPasskeyResponse {
        guard !setupMiddleware.isSetupComplete else {
            throw Abort(.notFound)
        }
        let raw = try await req.body.collect(upTo: 1 << 20)
        let data = Data(buffer: raw)
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let sessionId = obj["sessionId"] as? String,
              !sessionId.isEmpty,
              let credential = obj["credential"],
              JSONSerialization.isValidJSONObject(credential)
        else {
            throw BarkVisorError.badRequest("Invalid passkey credential")
        }
        let user = try await req.db.write { db in
            try User.ensureSetupAdmin(db)
        }
        let rp = try PasskeyService.relyingParty(
            hostHeader: req.headers[.host].first,
            originHeader: req.headers[.origin].first,
        )
        let credentialJSON = try JSONSerialization.data(withJSONObject: credential)
        let added = try await PasskeyService.finishRegister(
            sessionId: sessionId,
            credentialJSON: credentialJSON,
            name: obj["name"] as? String,
            userId: user.id,
            rp: rp,
            db: req.db,
        )
        return try await SetupPasskeyResponse(
            id: added.id,
            name: added.name,
            createdAt: added.createdAt,
            credentialId: added.credentialId,
            token: AuthService.signAccessToken(user: user, keys: keys),
        )
    }

    /// Empty-password row: set the hash only. Setup must not overwrite `role`
    /// (an inference user with no password must not become admin).
    static func setPasswordIfEmpty(username: String, hash: String, db: Database) throws {
        try db.execute(
            sql: """
            UPDATE users SET password = ?
            WHERE username = ? AND password = ''
            """,
            arguments: [hash, username],
        )
    }

    // MARK: - Network Interfaces & Bridge

    struct InterfaceResponse: Content {
        let name: String
        let displayName: String
        let ipAddress: String
        let bridgeStatus: String?
        let addresses: [HostInterfaceAddressDTO]
        let dhcpEnabled: Bool
        let gateway: String?
        let dns: [String]
        let managedByBarkvisor: Bool
        let operState: String?
        let carrier: Bool?
        let bridgeMaster: String?
    }

    @Sendable
    func listInterfaces(req: Request) async throws -> [InterfaceResponse] {
        if try await setupFinished(req: req) {
            throw Abort(.notFound)
        }
        let records = try await req.db.read { db in
            try BridgeRecord.fetchAll(db)
        }
        return HostInfoService.listInterfaceSnapshots(
            bridgeStatusByInterface: HostBridgeFactsService.statusByInterface(records: records),
        ).map {
            InterfaceResponse(
                name: $0.name,
                displayName: $0.displayName,
                ipAddress: $0.ipAddress,
                bridgeStatus: $0.bridgeStatus,
                addresses: $0.addresses.map {
                    HostInterfaceAddressDTO(
                        cidr: $0.cidr,
                        source: $0.source.rawValue,
                        primary: $0.primary,
                    )
                },
                dhcpEnabled: $0.dhcpEnabled,
                gateway: $0.gateway,
                dns: $0.dns,
                managedByBarkvisor: $0.managedByBarkvisor,
                operState: $0.operState,
                carrier: $0.carrier,
                bridgeMaster: $0.bridgeMaster,
            )
        }
    }

    struct BridgeRequest: Content {
        let interface: String
    }

    struct BridgeResponse: Content {
        let success: Bool
        let message: String?
    }

    @Sendable
    func installBridge(req: Request) async throws -> BridgeResponse {
        if try await setupFinished(req: req) {
            throw Abort(.notFound)
        }
        guard PlatformCapabilities.supportsManagedBridgeDaemon else {
            throw BarkVisorError.unsupportedFeature(.managedBridgeDaemon)
        }
        let body = try req.content.decode(BridgeRequest.self)
        do {
            try await PrivilegeService.shared.installBridge(interface: body.interface)
        } catch {
            let msg = error.localizedDescription
            // Bridge already configured is not an error during setup
            if !msg.contains("already exists") {
                return BridgeResponse(success: false, message: msg)
            }
        }

        // Sync bridge state into the DB immediately
        await BridgeSyncService.syncOnce(db: req.db)
        // Setup-only: swallow already-exists above; shared helper creates the network row.
        _ = try await NetworkService.ensureBridgedNetwork(for: body.interface, db: req.db)

        return BridgeResponse(success: true, message: nil)
    }

    @Sendable
    func skipBridge(req: Request) async throws -> BridgeResponse {
        if try await setupFinished(req: req) {
            throw Abort(.notFound)
        }
        return BridgeResponse(success: true, message: nil)
    }

    // MARK: - Repository Sync

    /// Tracks in-memory sync progress for the setup wizard
    private static let syncState = SyncProgressState()

    final class SyncProgressState: @unchecked Sendable {
        static let emptyListMessage = "BarkVisor could not load the list of systems. "
            + "Check that this Device can reach the internet, then try again."
        static let shippedListNote = "BarkVisor could not reach the online list, so it uses the one "
            + "it came with. It looks for a newer list every day."

        private let lock = NSLock()
        private var _syncing = false
        private var _message = ""
        private var _done = false
        private var _error: String?
        private var _imageCount = 0
        private var _templateCount = 0
        private var _note: String?

        var status: RepoSyncStatus {
            lock.withLock {
                RepoSyncStatus(
                    syncing: _syncing,
                    message: _message,
                    done: _done,
                    error: _error,
                    imageCount: _imageCount,
                    templateCount: _templateCount,
                    note: _note,
                )
            }
        }

        func start() {
            lock.withLock {
                _syncing = true
                _done = false
                _error = nil
                _note = nil
                _message = "Starting..."
            }
        }
        func update(message: String) {
            lock.withLock { _message = message }
        }
        /// An empty list is a failure: without images and Templates there is nothing to create.
        func finish(images: Int, templates: Int, usesShippedList: Bool) {
            lock.withLock {
                _syncing = false
                _done = true
                _imageCount = images
                _templateCount = templates
                if images == 0 || templates == 0 {
                    _error = Self.emptyListMessage
                } else if usesShippedList {
                    _note = Self.shippedListNote
                }
            }
        }
        func fail(_ error: String) {
            lock.withLock {
                _syncing = false
                _done = true
                _error = error
            }
        }
    }

    struct RepoSyncStatus: Content {
        let syncing: Bool
        let message: String
        let done: Bool
        let error: String?
        let imageCount: Int
        let templateCount: Int
        /// Something worth knowing about a sync that worked, in plain words.
        let note: String?
    }

    @Sendable
    func syncRepositories(req: Request) async throws -> RepoSyncStatus {
        if try await setupFinished(req: req) {
            throw Abort(.notFound)
        }

        let state = Self.syncState
        let currentStatus = state.status
        guard !currentStatus.syncing else {
            return currentStatus
        }

        state.start()

        // Run sync in background so the request returns immediately
        Task {
            do {
                let imageCount = try await Seeder.syncBuiltInRepositories { message in
                    state.update(message: message)
                }
                state.update(message: "Syncing templates...")
                let templateCount = try await Seeder.syncBuiltInTemplates { message in
                    state.update(message: message)
                }
                state.finish(
                    images: imageCount,
                    templates: templateCount,
                    usesShippedList: Seeder.usesShippedCatalog(),
                )
            } catch {
                state.fail(error.localizedDescription)
            }
        }

        return state.status
    }

    @Sendable
    func repositorySyncStatus(req: Request) async throws -> RepoSyncStatus {
        if try await setupFinished(req: req) {
            throw Abort(.notFound)
        }
        return Self.syncState.status
    }

    // MARK: - Complete

    struct CompleteRequest: Content {
        /// Finish where no passkey works. Signing in takes a one-time code until one is added.
        var withoutPasskey: Bool?
    }

    struct CompleteResponse: Content {
        let success: Bool
        let token: String?
    }

    @Sendable
    func complete(req: Request) async throws -> Response {
        if try await setupFinished(req: req) {
            throw Abort(.notFound)
        }

        let withoutPasskey = (try? req.content.decode(CompleteRequest.self))?.withoutPasskey == true
        let admin = try await req.db.write { db in
            let existing = try User.fetchProvisionedAdmin(db)
            guard existing != nil || withoutPasskey else {
                throw Abort(.badRequest, reason: "Add a passkey before completing setup")
            }
            guard try LibrarySettings.hasExplicitDirectory(from: db) else {
                throw Abort(.badRequest, reason: "Library folder must be chosen before completing setup")
            }
            if let existing { return existing }
            let user = try User.ensureSetupAdmin(db)
            try User.finishSetupWithoutPasskey(user, db: db)
            return user
        }

        // Generate a JWT so the frontend can auto-login
        let payload = UserPayload(
            sub: .init(value: admin.id),
            username: admin.username,
            exp: .init(value: Date().addingTimeInterval(2 * 60 * 60)),
            role: admin.userRole.rawValue,
        )
        let token = try await keys.sign(payload)

        setupMiddleware.markComplete()

        return try AppIngressSession.encodeComplete(
            CompleteResponse(success: true, token: token),
            on: req,
        )
    }

    @Sendable
    func getDeviceName(req: Request) async throws -> DeviceNameResponse {
        if try await setupFinished(req: req) {
            throw Abort(.notFound)
        }
        return try await DeviceNameController.load(req: req)
    }

    @Sendable
    func updateDeviceName(req: Request) async throws -> DeviceNameResponse {
        if try await setupFinished(req: req) {
            throw Abort(.notFound)
        }
        let body = try req.content.decode(DeviceNameRequest.self)
        return try await DeviceNameController.apply(req: req, displayName: body.displayName)
    }

    @Sendable
    func getSecureAddress(req: Request) async throws -> SecureAddressController.StatusResponse {
        if try await setupFinished(req: req) {
            throw Abort(.notFound)
        }
        return try await SecureAddressController.load(req: req)
    }

    @Sendable
    func turnOnTailscale(req: Request) async throws -> SecureAddressController.TailscaleResponse {
        if try await setupFinished(req: req) {
            throw Abort(.notFound)
        }
        return try await SecureAddressController.turnOnTailscale(req: req)
    }

    struct MoveCodeResponse: Content {
        let code: String
    }

    /// Carries the person over to their new address without a trip back to the Device.
    @Sendable
    func issueMoveCode(req: Request) async throws -> MoveCodeResponse {
        if try await setupFinished(req: req) {
            throw Abort(.notFound)
        }
        let user = try await req.db.write { db in
            try User.fetchProvisionedAdmin(db) ?? User.ensureSetupAdmin(db)
        }
        let code = try await SignInCodeService.issueMoveCode(userId: user.id, port: Config.port, db: req.db)
        return MoveCodeResponse(code: code)
    }

    @Sendable
    func getLibrary(req: Request) async throws -> LibrarySettingsResponse {
        if try await setupFinished(req: req) {
            throw Abort(.notFound)
        }
        return try await LibrarySettingsController.load(req: req)
    }

    @Sendable
    func updateLibrary(req: Request) async throws -> LibrarySettingsResponse {
        if try await setupFinished(req: req) {
            throw Abort(.notFound)
        }
        let body = try req.content.decode(LibrarySettingsRequest.self)
        return try await LibrarySettingsController.apply(
            req: req,
            body: LibrarySettingsRequest(
                imageDirectory: body.imageDirectory,
            ),
        )
    }

    @Sendable
    func browseDirectory(req: Request) async throws -> [BrowseEntry] {
        if try await setupFinished(req: req) {
            throw Abort(.notFound)
        }
        return try await SystemHostController.listDirectory(req: req)
    }

    @Sendable
    func createBrowseFolder(req: Request) async throws -> BrowseEntry {
        if try await setupFinished(req: req) {
            throw Abort(.notFound)
        }
        return try await SystemHostController.createDirectory(req: req)
    }

    private func setupFinished(req: Request) async throws -> Bool {
        let snapshot = try await req.db.read { db in
            try (
                hasAdmin: User.hasProvisionedAdmin(db),
                libraryChosen: LibrarySettings.hasExplicitDirectory(from: db),
            )
        }
        return Self.isSetupFinished(
            middlewareComplete: setupMiddleware.isSetupComplete,
            joined: Self.shouldReportJoined(
                hasReceipt: PairingService.hasPairedReceipt(dataDir: Config.dataDir),
                hasAdmin: snapshot.hasAdmin,
            ),
            libraryChosen: snapshot.libraryChosen,
        )
    }
}
