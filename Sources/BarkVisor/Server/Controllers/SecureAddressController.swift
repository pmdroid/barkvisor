import BarkVisorCore
import Foundation
import GRDB
import Vapor

/// The address where passkeys work. Setup and Settings offer the same choices.
struct SecureAddressController: RouteCollection {
    struct StatusResponse: Content {
        /// The address the newest passkey was made at. Not set for `localhost`.
        let secureUrl: String?
        let port: Int
        let tailscale: TailscaleServe.State
    }

    /// Exactly one of the three is set.
    struct TailscaleResponse: Content {
        var url: String?
        /// Tailscale's own page to allow HTTPS. Ask again after opening it.
        var approveUrl: String?
        /// To run on the Device, when BarkVisor may not change Tailscale.
        var command: String?
    }

    func boot(routes: any RoutesBuilder) throws {
        let system = routes.grouped("api", "system", "secure-address")
        system.get(use: getStatus)
        system.post("tailscale", use: turnOnTailscale)
    }

    @Sendable
    func getStatus(req: Vapor.Request) async throws -> StatusResponse {
        _ = try req.requireUser
        return try await Self.load(req: req)
    }

    @Sendable
    func turnOnTailscale(req: Vapor.Request) async throws -> TailscaleResponse {
        _ = try req.requireUser
        return try await Self.turnOnTailscale(req: req)
    }

    static func load(req: Vapor.Request) async throws -> StatusResponse {
        let secureUrl = try await req.db.read { try RemoteAccessSettings.loadSecureUrl(from: $0) }
        let serve = req.application.tailscaleServe
        return try await StatusResponse(
            secureUrl: secureUrl,
            port: Config.port,
            tailscale: offRequestThread { serve.state() },
        )
    }

    static func turnOnTailscale(req: Vapor.Request) async throws -> TailscaleResponse {
        let serve = req.application.tailscaleServe
        let outcome = try await offRequestThread { try serve.turnOn() }
        switch outcome {
        case let .serving(url):
            AuditService.log(
                action: "system.secure_address.tailscale", resourceType: "device", resourceName: url,
                req: req,
            )
            return TailscaleResponse(url: url)
        case let .needsApproval(page):
            return TailscaleResponse(approveUrl: page)
        case let .needsCommand(command):
            return TailscaleResponse(command: command)
        }
    }

    /// Tailscale's command can take seconds.
    private static func offRequestThread<T: Sendable>(
        _ work: @escaping @Sendable () throws -> T,
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result(catching: work))
            }
        }
    }
}

private struct TailscaleServeKey: StorageKey {
    typealias Value = TailscaleServe
}

extension Vapor.Application {
    /// Tests put a fake here.
    var tailscaleServe: TailscaleServe {
        get { storage[TailscaleServeKey.self] ?? TailscaleServe(port: Config.port) }
        set { storage[TailscaleServeKey.self] = newValue }
    }
}
