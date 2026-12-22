import BarkVisorCore
import JWTKit
import Vapor

/// What a browser needs before it can take a setup step.
enum SetupAccess: String, Content {
    /// Nothing: it is signed in, or it runs on this Device before anyone was added.
    case open
    /// The one-time code that `barkvisor sign-in-code` prints.
    case code
    /// A session. The first person was added already, so their passkey works, and so does a code.
    case signin

    static func evaluate(_ request: Request, keys: JWTKeyCollection) async throws -> SetupAccess {
        let frontDoorOK = await AuthBypass.frontDoorOK(request)
        if frontDoorOK, AuthBypass.allows(request) { return .open }
        if await hasAdminSession(request, keys: keys) { return .open }
        let hasAdmin = try await request.db.read { try User.hasProvisionedAdmin($0) }
        if hasAdmin { return .signin }
        let isLocal = !AuthBypass.isProxied(request)
            && AuthFrontDoorGuard.isLoopbackPeer(AuthBypass.peerIP(request))
        return frontDoorOK && isLocal ? .open : .code
    }

    private static func hasAdminSession(_ request: Request, keys: JWTKeyCollection) async -> Bool {
        guard let token = request.headers.bearerAuthorization?.token else { return false }
        do {
            let payload = try await keys.verify(token, as: UserPayload.self)
            try AuthBypass.validateSyntheticSubject(payload.sub.value, request: request)
            let role = try await JWTAuthMiddleware.resolveRole(
                userId: payload.sub.value,
                sessionFallback: payload.role,
                request: request,
            )
            return UserRolePolicy.parseStored(role) == .admin
        } catch {
            return false
        }
    }
}

/// Keeps setup steps to people who can run a command on this Device or have signed in.
struct SetupGateMiddleware: AsyncMiddleware {
    let keys: JWTKeyCollection

    func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
        switch try await SetupAccess.evaluate(request, keys: keys) {
        case .open:
            return try await next.respond(to: request)
        case .code:
            throw Abort(
                .forbidden,
                reason: "Setup from another computer needs a code. "
                    + "Run `barkvisor sign-in-code` on this Device to get one.",
            )
        case .signin:
            throw Abort(.forbidden, reason: "Sign in to go on with setup.")
        }
    }
}
