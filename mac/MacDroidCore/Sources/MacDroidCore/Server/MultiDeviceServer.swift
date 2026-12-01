import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTLS
import HummingbirdWebSocket
import Logging
import NIOCore
import NIOSSL

/// Routes incoming TLS sessions and HTTP requests to the matching `DeviceEntity` by pinned client fingerprint.
public protocol MultiDeviceServerRouter: Sendable {
    func acceptsHandshake(fingerprint: String) async -> Bool
    func isTrusted(fingerprint: String) async -> Bool
    func completePairing(code: String, fingerprint: String, deviceName: String, model: String) async throws -> PairedDevice
    func connectionHub(for fingerprint: String) async -> ConnectionHub?
    func transferManager(for fingerprint: String) async -> TransferManager?
    func mirrorSession(for fingerprint: String) async -> MirrorSession?
}

/// Rejects requests whose client certificate is not paired in the multi-device registry.
struct MultiDeviceTrustedPeerMiddleware: RouterMiddleware {
    typealias Context = MacDroidRequestContext
    let router: any MultiDeviceServerRouter

    func handle(_ request: Request, context: Context, next: (Request, Context) async throws -> Response) async throws -> Response {
        guard let fingerprint = try await context.peerFingerprint(),
              await self.router.isTrusted(fingerprint: fingerprint) else {
            throw HTTPError(.forbidden)
        }
        return try await next(request, context)
    }
}

/// Multi-device mTLS 1.3 HTTPS & WebSocket server routing N concurrent phones by pinned client certificate fingerprint.
public final class MultiDeviceMacDroidServer: Sendable {
    private let identity: Identity
    private let router: any MultiDeviceServerRouter
    private let macName: String
    private let configuration: ServerConfiguration
    private let logger = Logger(label: "dev.archipelago.relay.server")

    public init(
        identity: Identity,
        router: any MultiDeviceServerRouter,
        macName: String,
        configuration: ServerConfiguration = .init()
    ) {
        self.identity = identity
        self.router = router
        self.macName = macName
        self.configuration = configuration
    }

    /// Runs until the calling task is cancelled. `onRunning` receives the bound port.
    public func run(onRunning: @escaping @Sendable (Int) async -> Void = { _ in }) async throws {
        var tls = TLSConfiguration.makeServerConfiguration(
            certificateChain: [.certificate(try identity.nioCertificate())],
            privateKey: .privateKey(try identity.nioPrivateKey())
        )
        tls.minimumTLSVersion = .tlsv13
        tls.certificateVerification = .noHostnameVerification

        let peerRouter = self.router
        let app = Application(
            router: makeRouter(),
            server: try .tls(
                .http1WebSocketUpgrade(
                    configuration: .init(ws: .init(maxFrameSize: MirrorFrame.maxSize, autoPing: .enabled(timePeriod: .seconds(15))))
                ) { request, channel, _ in
                    guard let certificate = try await channel.nioSSL_peerCertificate().get() else { return .dontUpgrade }
                    let fingerprint = try Fingerprint.of(certificate)
                    guard await peerRouter.isTrusted(fingerprint: fingerprint) else { return .dontUpgrade }
                    switch request.path {
                    case "/v1/ws":
                        guard let hub = await peerRouter.connectionHub(for: fingerprint) else {
                            return .dontUpgrade
                        }
                        return .upgrade([:]) { inbound, outbound, _ in
                            let (stream, continuation) = AsyncThrowingStream.makeStream(of: String.self)
                            let session = Task {
                                await hub.run(transport: WebSocketTransport(outbound: outbound), incoming: stream, peerFingerprint: fingerprint)
                            }
                            do {
                                for try await message in inbound.messages(maxSize: MacDroidServer.maxMessageSize) {
                                    if case .text(let text) = message { continuation.yield(text) }
                                }
                                continuation.finish()
                            } catch {
                                continuation.finish(throwing: error)
                            }
                            await session.value
                        }
                    case "/v1/mirror":
                        guard let mirror = await peerRouter.mirrorSession(for: fingerprint),
                              let session = request.headerFields[MacDroidServer.sessionHeader],
                              await mirror.accepts(session: session) else {
                            return .dontUpgrade
                        }
                        return .upgrade([:]) { inbound, _, _ in
                            await MacDroidServer.receiveMirror(inbound.messages(maxSize: MirrorFrame.maxSize), session: session, mirror: mirror)
                        }
                    default:
                        return .dontUpgrade
                    }
                },
                configuration: TLSChannelConfiguration(
                    tlsConfiguration: tls,
                    customAsyncVerificationCallback: { certificates in
                        guard let leaf = certificates.first else { return .failed }
                        return await peerRouter.acceptsHandshake(fingerprint: try Fingerprint.of(leaf)) ? .certificateVerified : .failed
                    }
                )
            ),
            configuration: .init(address: .hostname(configuration.host, port: configuration.port)),
            onServerRunning: { channel in await onRunning(channel.localAddress?.port ?? 0) },
            logger: logger
        )
        try await app.runService(gracefulShutdownSignals: [])
    }

    private func makeRouter() -> Router<MacDroidRequestContext> {
        let httpRouter = Router(context: MacDroidRequestContext.self)
        let peerRouter = self.router
        let macName = self.macName

        httpRouter.post("/v1/pair") { request, context -> PairResponse in
            let body = try await request.decode(as: PairRequest.self, context: context)
            guard let fingerprint = try await context.peerFingerprint() else { throw HTTPError(.forbidden) }
            do {
                _ = try await peerRouter.completePairing(
                    code: body.code,
                    fingerprint: fingerprint,
                    deviceName: body.deviceName,
                    model: body.model
                )
            } catch is PairingError {
                throw HTTPError(.forbidden)
            }
            return PairResponse(macName: macName)
        }

        httpRouter.add(middleware: MultiDeviceTrustedPeerMiddleware(router: peerRouter))
        httpRouter.get("/v1/info") { _, _ -> ServerInfo in ServerInfo(macName: macName) }
        addMultiDeviceFileRoutes(to: httpRouter, peerRouter: peerRouter)
        return httpRouter
    }

    private func addMultiDeviceFileRoutes(to httpRouter: Router<MacDroidRequestContext>, peerRouter: any MultiDeviceServerRouter) {
        httpRouter.head("/v1/files/:id") { _, context -> Response in
            guard let fingerprint = try await context.peerFingerprint(),
                  let transfers = await peerRouter.transferManager(for: fingerprint) else {
                throw HTTPError(.notFound)
            }
            let id = try context.parameters.require("id")
            guard let offset = await transfers.uploadOffset(id: id) else { throw HTTPError(.notFound) }
            return Response(status: .ok, headers: [MacDroidServer.uploadOffsetField: String(offset)])
        }

        httpRouter.put("/v1/files/:id") { request, context -> Response in
            guard let fingerprint = try await context.peerFingerprint(),
                  let transfers = await peerRouter.transferManager(for: fingerprint) else {
                throw HTTPError(.notFound)
            }
            return try await MacDroidServer.receiveUpload(request, context: context, transfers: transfers)
        }

        httpRouter.get("/v1/files/:id") { request, context -> Response in
            guard let fingerprint = try await context.peerFingerprint(),
                  let transfers = await peerRouter.transferManager(for: fingerprint) else {
                throw HTTPError(.notFound)
            }
            return try await MacDroidServer.serveDownload(request, context: context, transfers: transfers)
        }
    }
}
