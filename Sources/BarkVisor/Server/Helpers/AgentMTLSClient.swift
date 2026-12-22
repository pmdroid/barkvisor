import AsyncHTTPClient
import BarkVisorCore
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL

/// AsyncThrowingStream whose producer Task is cancelled when the consumer
/// drops the stream (client disconnect, `break`, or Task cancel).
enum CancellableProxyStream {
    static func make(
        _ work: @escaping @Sendable (AsyncThrowingStream<Data, Error>.Continuation) async -> Void,
    ) -> AsyncThrowingStream<Data, Error> {
        let (stream, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
        let task = Task {
            await work(continuation)
        }
        continuation.onTermination = { @Sendable _ in
            task.cancel()
        }
        return stream
    }
}

/// mTLS HTTP client for member proxy (PAS-34).
///
/// Uses NIO sockets (not Network.framework) so client certificates work
/// on macOS and Linux. Hostname verification is off because Device certs
/// carry a `barkvisor://device` SAN, not a DNS name; the Home CA is the
/// trust root. A failed call must not touch local SQLite / QEMU.
///
/// Event loops and TLS-backed HTTP clients are process-scoped (same idea
/// as `LocalHostProxyClientCache`) so concurrent dashboard proxies do
/// not spawn a NIO thread pool per request.
public struct AgentMTLSClient: HomeDeviceProxyClient {
    public var material: HomeCertificateMaterial
    public var presentationCertificatePEM: String
    public var trustCertificatePEMs: [String]
    public var timeoutSeconds: Int64

    public init(
        material: HomeCertificateMaterial,
        presentationCertificatePEM: String? = nil,
        trustCertificatePEMs: [String] = [],
        timeoutSeconds: Int64 = HomeDeviceProxy.hopTimeoutSeconds,
    ) {
        self.material = material
        self.presentationCertificatePEM = presentationCertificatePEM ?? material.deviceCertificatePEM
        self.trustCertificatePEMs = trustCertificatePEMs.isEmpty
            ? [material.caCertificatePEM]
            : trustCertificatePEMs
        self.timeoutSeconds = timeoutSeconds
    }

    public func send(_ request: HomeDeviceProxyRequest) async throws -> HomeDeviceProxyResponse {
        let client = try AgentMTLSRuntime.shared.client(
            for: material,
            presentationCertificatePEM: presentationCertificatePEM,
            trustCertificatePEMs: trustCertificatePEMs,
            timeoutSeconds: timeoutSeconds,
        )
        do {
            return try await execute(request, on: client)
        } catch let error as HomeDeviceProxyError {
            throw error
        } catch {
            throw HomeDeviceProxyError.classify(error)
        }
    }

    public func sendClosingConnect(_ request: HomeDeviceProxyRequest) async throws -> HomeDeviceProxyResponse {
        let http: HTTPClient
        do {
            http = try AgentMTLSRuntime.shared.ephemeralClient(
                for: material,
                presentationCertificatePEM: presentationCertificatePEM,
                trustCertificatePEMs: trustCertificatePEMs,
                timeoutSeconds: timeoutSeconds,
            )
        } catch {
            throw HomeDeviceProxyError.classify(error)
        }
        do {
            let response = try await executeClosing(request, on: http)
            Task { try? await http.shutdown() }
            return response
        } catch let error as HomeDeviceProxyError {
            Task { try? await http.shutdown() }
            throw error
        } catch {
            Task { try? await http.shutdown() }
            throw HomeDeviceProxyError.classify(error)
        }
    }

    public func stream(_ request: HomeDeviceProxyRequest) -> AsyncThrowingStream<Data, Error> {
        CancellableProxyStream.make { continuation in
            do {
                try Task.checkCancellation()
                let client = try AgentMTLSRuntime.shared.client(
                    for: material,
                    presentationCertificatePEM: presentationCertificatePEM,
                    trustCertificatePEMs: trustCertificatePEMs,
                    timeoutSeconds: timeoutSeconds,
                )
                let response = try await executeHeaders(request, on: client)
                try Task.checkCancellation()
                let status = Int(response.status.code)
                if !(200 ..< 300).contains(status) {
                    let buffer = try await collectProxyBody(response.body, maxBytes: 65_536)
                    let reason = String(buffer: buffer)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    continuation.finish(
                        throwing: BarkVisorError.badGateway(
                            reason.isEmpty ? "HTTP \(status)" : reason,
                        ),
                    )
                    return
                }
                for try await part in response.body {
                    try Task.checkCancellation()
                    continuation.yield(Data(part.readableBytesView))
                }
                continuation.finish()
            } catch is CancellationError {
                continuation.finish()
            } catch {
                continuation.finish(throwing: HomeDeviceProxyError.classify(error))
            }
        }
    }

    private func execute(
        _ request: HomeDeviceProxyRequest,
        on client: HTTPClient,
    ) async throws -> HomeDeviceProxyResponse {
        let response = try await executeHeaders(request, on: client)
        let buffer = try await collectProxyBody(response.body, maxBytes: HomeDeviceProxy.maxBodyBytes)
        let headers = response.headers.map { ($0.name, $0.value) }
        return HomeDeviceProxyResponse(
            status: Int(response.status.code),
            headers: headers,
            body: Data(buffer.readableBytesView),
        )
    }

    private func executeHeaders(
        _ request: HomeDeviceProxyRequest,
        on client: HTTPClient,
    ) async throws -> HTTPClientResponse {
        var outbound = HTTPClientRequest(url: request.url.absoluteString)
        outbound.method = HTTPMethod(rawValue: request.method.uppercased())
        for (name, value) in request.headers {
            outbound.headers.replaceOrAdd(name: name, value: value)
        }
        if let body = request.body {
            outbound.body = .bytes(body)
        }
        do {
            return try await client.execute(outbound, timeout: .seconds(timeoutSeconds))
        } catch {
            throw HomeDeviceProxyError.classify(error)
        }
    }

    private func executeClosing(
        _ request: HomeDeviceProxyRequest,
        on client: HTTPClient,
    ) async throws -> HomeDeviceProxyResponse {
        var outbound = HTTPClientRequest(url: request.url.absoluteString)
        outbound.method = HTTPMethod(rawValue: request.method.uppercased())
        for (name, value) in request.headers {
            outbound.headers.replaceOrAdd(name: name, value: value)
        }
        if let body = request.body {
            outbound.body = .bytes(body)
        }
        let response: HTTPClientResponse
        do {
            response = try await ProbeConnect.execute(
                request: outbound,
                client: client,
                timeout: .seconds(timeoutSeconds),
            )
        } catch {
            throw HomeDeviceProxyError.classify(error)
        }
        let buffer = try await collectProxyBody(response.body, maxBytes: HomeDeviceProxy.maxBodyBytes)
        let headers = response.headers.map { ($0.name, $0.value) }
        return HomeDeviceProxyResponse(
            status: Int(response.status.code),
            headers: headers,
            body: Data(buffer.readableBytesView),
        )
    }
}

enum ProbeConnect {
    static func execute(
        request: HTTPClientRequest,
        client: HTTPClient,
        timeout: TimeAmount,
    ) async throws -> HTTPClientResponse {
        let http = client
        let operation: @Sendable () async throws -> HTTPClientResponse = {
            try await http.execute(request, timeout: timeout)
        }
        let onCancel: @Sendable () -> Void = {
            http.shutdown(queue: DispatchQueue.global()) { _ in }
        }
        return try await withTaskCancellationHandler(operation: operation, onCancel: onCancel)
    }
}

/// Process-wide NIO + HTTPClient cache. Clients are never shut down; the
/// daemon owns them for its lifetime, matching `LocalHostProxyHTTP`.
private final class AgentMTLSRuntime: @unchecked Sendable {
    static let shared = AgentMTLSRuntime()
    /// NIO sockets (not Network.framework) so `certificateChain` works on macOS.
    private let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    private let lock = NSLock()
    private var clients: [Key: HTTPClient] = [:]

    /// The certificates themselves, so a renewed one never reuses a connection that
    /// still presents the one it replaced.
    private struct Key: Hashable {
        var presentationCertificatePEM: String
        var trustCertificatePEMs: [String]
        var deviceFingerprint: String
        var timeoutSeconds: Int64
        var readTimeoutSeconds: Int64
    }

    func client(
        for material: HomeCertificateMaterial,
        presentationCertificatePEM: String,
        trustCertificatePEMs: [String],
        timeoutSeconds: Int64,
        readTimeoutSeconds: Int64? = nil,
    ) throws -> HTTPClient {
        let readTimeout = readTimeoutSeconds ?? timeoutSeconds
        let key = Key(
            presentationCertificatePEM: presentationCertificatePEM,
            trustCertificatePEMs: trustCertificatePEMs,
            deviceFingerprint: material.deviceFingerprint,
            timeoutSeconds: timeoutSeconds,
            readTimeoutSeconds: readTimeout,
        )
        lock.lock()
        defer { lock.unlock() }
        if let existing = clients[key] {
            return existing
        }
        let created = try makeClient(
            material: material,
            presentationCertificatePEM: presentationCertificatePEM,
            trustCertificatePEMs: trustCertificatePEMs,
            timeoutSeconds: timeoutSeconds,
            readTimeoutSeconds: readTimeout,
        )
        clients[key] = created
        return created
    }

    func ephemeralClient(
        for material: HomeCertificateMaterial,
        presentationCertificatePEM: String,
        trustCertificatePEMs: [String],
        timeoutSeconds: Int64,
    ) throws -> HTTPClient {
        try makeClient(
            material: material,
            presentationCertificatePEM: presentationCertificatePEM,
            trustCertificatePEMs: trustCertificatePEMs,
            timeoutSeconds: timeoutSeconds,
            readTimeoutSeconds: timeoutSeconds,
        )
    }

    private func makeClient(
        material: HomeCertificateMaterial,
        presentationCertificatePEM: String,
        trustCertificatePEMs: [String],
        timeoutSeconds: Int64,
        readTimeoutSeconds: Int64,
    ) throws -> HTTPClient {
        let roots = try trustCertificatePEMs.map { pem in
            try NIOSSLCertificate(bytes: Array(pem.utf8), format: .pem)
        }
        let cert = try NIOSSLCertificate(
            bytes: Array(presentationCertificatePEM.utf8),
            format: .pem,
        )
        let key = try NIOSSLPrivateKey(bytes: Array(material.deviceKeyPEM.utf8), format: .pem)

        var tls = TLSConfiguration.makeClientConfiguration()
        tls.certificateVerification = .noHostnameVerification
        tls.trustRoots = .certificates(roots)
        tls.certificateChain = [.certificate(cert)]
        tls.privateKey = .privateKey(key)
        tls.minimumTLSVersion = .tlsv12

        var config = HTTPClient.Configuration()
        config.tlsConfiguration = tls
        config.redirectConfiguration = .disallow
        config.timeout = HTTPClient.Configuration.Timeout(
            connect: .seconds(timeoutSeconds),
            read: .seconds(readTimeoutSeconds),
        )
        return HTTPClient(eventLoopGroupProvider: .shared(group), configuration: config)
    }
}

/// One `AgentMTLSClient` for the certificates on disk so controllers do not rebuild
/// TLS material on every member proxy. A renewed certificate gets a new one.
enum HomeDevicesMTLS {
    static func client(dataDir: URL, hostId: String) throws -> AgentMTLSClient {
        try HomeDevicesMTLSCache.shared.client(dataDir: dataDir, hostId: hostId)
    }
}

private final class HomeDevicesMTLSCache: @unchecked Sendable {
    static let shared = HomeDevicesMTLSCache()
    private let lock = NSLock()
    private var cached: (key: Key, client: AgentMTLSClient)?

    private struct Key: Equatable {
        var dataDir: String
        var hostId: String
        var issuedCertificatePEM: String?
        var deviceCertificate: Data?
        var caCertificate: Data?

        init(dataDir: URL, hostId: String, receipt: PairingPeerReceipt?) {
            let agent = HomeCAService.agentDirectory(in: dataDir)
            self.dataDir = dataDir.path
            self.hostId = hostId
            self.issuedCertificatePEM = receipt?.issuedCertificatePEM
            self.deviceCertificate = try? Data(
                contentsOf: agent.appendingPathComponent(HomeCAService.deviceCertificateFileName),
            )
            self.caCertificate = try? Data(
                contentsOf: agent.appendingPathComponent(HomeCAService.caCertificateFileName),
            )
        }
    }

    func client(dataDir: URL, hostId: String) throws -> AgentMTLSClient {
        let receipt = try PairingService.loadReceipt(dataDir: dataDir)
        let current = Key(dataDir: dataDir, hostId: hostId, receipt: receipt)
        lock.lock()
        if let cached, cached.key == current {
            let client = cached.client
            lock.unlock()
            return client
        }
        lock.unlock()
        let material = try HomeCAService.loadOrCreate(dataDir: dataDir, hostId: hostId)
        let presented = try AgentPlaneCertificates.presentationCertificatePEM(
            material: material,
            receipt: receipt,
        )
        let trusts = AgentPlaneCertificates.trustCertificatePEMs(
            material: material,
            receipt: receipt,
        )
        let created = AgentMTLSClient(
            material: material,
            presentationCertificatePEM: presented,
            trustCertificatePEMs: trusts,
        )
        // Loading may have created or renewed the files.
        var key = current
        key.deviceCertificate = Data(material.deviceCertificatePEM.utf8)
        key.caCertificate = Data(material.caCertificatePEM.utf8)
        lock.lock()
        self.cached = (key, created)
        lock.unlock()
        return created
    }
}

/// Loopback HTTP client for self-proxy and the agent-plane local forward.
public struct LocalHostProxyClient: HomeDeviceProxyClient {
    public var timeout: TimeInterval
    public var maxBodyBytes: Int

    public init(
        timeout: TimeInterval = 30,
        maxBodyBytes: Int = HomeDeviceProxy.maxBodyBytes,
    ) {
        self.timeout = timeout
        self.maxBodyBytes = maxBodyBytes
    }

    public func send(_ request: HomeDeviceProxyRequest) async throws -> HomeDeviceProxyResponse {
        try await send(request, timeout: nil)
    }

    public func send(
        _ request: HomeDeviceProxyRequest,
        timeout override: TimeInterval?,
    ) async throws -> HomeDeviceProxyResponse {
        var outbound = HTTPClientRequest(url: request.url.absoluteString)
        outbound.method = HTTPMethod(rawValue: request.method.uppercased())
        for (name, value) in request.headers {
            outbound.headers.replaceOrAdd(name: name, value: value)
        }
        if let body = request.body {
            outbound.body = .bytes(body)
        }
        let seconds = Int64(max(1, (override ?? timeout).rounded(.up)))
        let response: HTTPClientResponse
        do {
            response = try await LocalHostProxyHTTP.client(requestTimeout: seconds).execute(
                outbound,
                timeout: .seconds(seconds),
            )
        } catch {
            throw HomeDeviceProxyError.classify(error)
        }
        let buffer = try await collectProxyBody(response.body, maxBytes: maxBodyBytes)
        let headers = response.headers.map { ($0.name, $0.value) }
        return HomeDeviceProxyResponse(
            status: Int(response.status.code),
            headers: headers,
            body: Data(buffer.readableBytesView),
        )
    }
}

/// Process-wide plaintext loopback client. Never shut down; same lifetime
/// as `AgentMTLSRuntime`. Redirects are off so a 3xx cannot escape loopback.
/// Generation requests (cold model load, slow first token) far exceed the
/// control-plane default, so clients are cached per request timeout with the
/// read timeout raised to match — mirroring `AgentMTLSRuntime`.
private enum LocalHostProxyHTTP {
    static let connectTimeoutSeconds: Int64 = 10

    static func client(requestTimeout: Int64) -> HTTPClient {
        LocalHostProxyClientCache.shared.client(requestTimeout: requestTimeout)
    }
}

private final class LocalHostProxyClientCache: @unchecked Sendable {
    static let shared = LocalHostProxyClientCache()
    private let lock = NSLock()
    private var clients: [Int64: HTTPClient] = [:]

    func client(requestTimeout: Int64) -> HTTPClient {
        lock.lock()
        if let existing = clients[requestTimeout] {
            lock.unlock()
            return existing
        }
        lock.unlock()
        var config = HTTPClient.Configuration()
        config.redirectConfiguration = .disallow
        config.timeout = HTTPClient.Configuration.Timeout(
            connect: .seconds(LocalHostProxyHTTP.connectTimeoutSeconds),
            read: .seconds(requestTimeout),
        )
        let created = HTTPClient(
            eventLoopGroupProvider: .shared(LocalHostProxyHTTPGroup.shared),
            configuration: config,
        )
        lock.lock()
        if let existing = clients[requestTimeout] {
            lock.unlock()
            Task {
                try? await created.shutdown()
            }
            return existing
        }
        clients[requestTimeout] = created
        lock.unlock()
        return created
    }
}

private enum LocalHostProxyHTTPGroup {
    static let shared = MultiThreadedEventLoopGroup(numberOfThreads: 1)
}

private func collectProxyBody(
    _ body: HTTPClientResponse.Body,
    maxBytes: Int,
) async throws -> ByteBuffer {
    do {
        return try await body.collect(upTo: maxBytes)
    } catch is NIOTooManyBytesError {
        throw HomeDeviceProxyError.responseTooLarge
    } catch let error as HomeDeviceProxyError {
        throw error
    } catch {
        throw HomeDeviceProxyError.classify(error)
    }
}
