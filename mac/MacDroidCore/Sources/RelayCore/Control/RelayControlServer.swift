import Foundation
import HTTPTypes
import Hummingbird
import Logging
import MacDroidCore
import NIOCore
import NIOConcurrencyHelpers

/// Rejects loopback HTTP requests without a valid `Authorization: Bearer <token>` header.
struct RelayControlBearerMiddleware<Context: RequestContext>: RouterMiddleware {
    let expectedToken: String

    func handle(
        _ request: Request,
        context: Context,
        next: (Request, Context) async throws -> Response
    ) async throws -> Response {
        guard let authHeader = request.headers[.authorization],
              authHeader.hasPrefix("Bearer ") else {
            throw HTTPError(.unauthorized)
        }
        let provided = String(authHeader.dropFirst("Bearer ".count))
        guard Self.constantTimeEquals(provided, expectedToken) else {
            throw HTTPError(.unauthorized)
        }
        return try await next(request, context)
    }

    private static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in a.indices { diff |= a[i] ^ b[i] }
        return diff == 0
    }
}

/// Authenticated loopback JSON control server powering the `relay` CLI, Finder integration, and Raycast.
public final class RelayControlServer: @unchecked Sendable {
    private let engine: RelayEngine
    private let stateDirectory: URL
    private let host: String
    private let port: Int
    private let token: String
    private let logger = Logger(label: "dev.archipelago.relay.control")

    private let recentEventsBox = NIOLockedValueBox<[RelayEventSummary]>([])
    private let serverTaskBox = NIOLockedValueBox<Task<Void, Never>?>(nil)
    private let eventTaskBox = NIOLockedValueBox<Task<Void, Never>?>(nil)
    private let endpointBox = NIOLockedValueBox<ControlEndpointRecord?>(nil)

    public init(
        engine: RelayEngine,
        stateDirectory: URL,
        host: String = "127.0.0.1",
        port: Int = 0,
        token: String = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    ) {
        self.engine = engine
        self.stateDirectory = stateDirectory
        self.host = host
        self.port = port
        self.token = token
    }

    @discardableResult
    public func start() async throws -> ControlEndpointRecord {
        if let existing = endpointBox.withLockedValue({ $0 }) {
            return existing
        }

        let events = engine.events
        let recentBox = recentEventsBox
        let collectorTask = Task {
            for await event in events {
                let summary = RelayEventSummary.from(event)
                recentBox.withLockedValue { buffer in
                    buffer.append(summary)
                    if buffer.count > 100 {
                        buffer.removeFirst(buffer.count - 100)
                    }
                }
            }
        }
        eventTaskBox.withLockedValue { $0 = collectorTask }

        let app = Application(
            router: buildRouter(),
            configuration: .init(address: .hostname(host, port: port)),
            logger: logger
        )

        let boundPort: Int = try await withCheckedThrowingContinuation { continuation in
            let resumed = NIOLockedValueBox(false)
            let appWithCallback = Application(
                router: buildRouter(),
                configuration: .init(address: .hostname(host, port: port)),
                onServerRunning: { channel in
                    let actualPort = channel.localAddress?.port ?? 0
                    let shouldResume = resumed.withLockedValue { flag -> Bool in
                        guard !flag else { return false }
                        flag = true
                        return true
                    }
                    if shouldResume {
                        continuation.resume(returning: actualPort)
                    }
                },
                logger: logger
            )
            _ = app
            let task = Task {
                do {
                    try await appWithCallback.runService(gracefulShutdownSignals: [])
                } catch {
                    let shouldResume = resumed.withLockedValue { flag -> Bool in
                        guard !flag else { return false }
                        flag = true
                        return true
                    }
                    if shouldResume {
                        continuation.resume(throwing: error)
                    }
                }
            }
            serverTaskBox.withLockedValue { $0 = task }
        }

        let record = ControlEndpointRecord(
            host: host,
            port: boundPort,
            token: token,
            pid: ProcessInfo.processInfo.processIdentifier
        )
        try record.save(to: stateDirectory)
        endpointBox.withLockedValue { $0 = record }
        return record
    }

    public func stop() async {
        eventTaskBox.withLockedValue { task in
            task?.cancel()
            task = nil
        }
        let serverTask = serverTaskBox.withLockedValue { task -> Task<Void, Never>? in
            let prev = task
            task = nil
            return prev
        }
        serverTask?.cancel()
        await serverTask?.value
        endpointBox.withLockedValue { $0 = nil }
        ControlEndpointRecord.remove(from: stateDirectory)
    }

    private func buildRouter() -> Router<BasicRequestContext> {
        let router = Router(context: BasicRequestContext.self)
        router.add(middleware: RelayControlBearerMiddleware(expectedToken: token))

        let engine = self.engine
        let recentBox = self.recentEventsBox

        router.get("/v1/health") { _, _ -> Response in
            try Self.jsonResponse(RelayControlHealth(ok: true, version: "1.0.0"))
        }

        router.get("/v1/status") { _, _ -> Response in
            let res = try await engine.execute(.getHostStatus)
            return try Self.jsonResponse(RelayControlResponse(ok: true, result: .from(res)))
        }

        router.get("/v1/devices") { _, _ -> Response in
            let res = try await engine.execute(.listDevices)
            return try Self.jsonResponse(RelayControlResponse(ok: true, result: .from(res)))
        }

        router.get("/v1/devices/:deviceId/app-icons") { _, context -> Response in
            let deviceId = context.parameters.get("deviceId") ?? ""
            do {
                let res = try await engine.execute(.listAppIcons(deviceId: deviceId))
                return try Self.jsonResponse(RelayControlResponse(ok: true, result: .from(res)))
            } catch {
                return try Self.jsonResponse(
                    RelayControlResponse(ok: false, error: error.localizedDescription),
                    status: .badRequest
                )
            }
        }

        router.get("/v1/devices/:deviceId/app-icon") { request, context -> Response in
            let deviceId = context.parameters.get("deviceId") ?? ""
            let queryItems = URLComponents(string: "http://localhost" + request.uri.string)?.queryItems ?? []
            let packageName = queryItems.first(where: { $0.name == "package" })?.value
            let iconHash = queryItems.first(where: { $0.name == "hash" })?.value
            let format = queryItems.first(where: { $0.name == "format" })?.value?.lowercased() ?? "json"
            let includeDataURL = queryItems.first(where: { $0.name == "data_url" })?.value == "true"

            do {
                let res = try await engine.execute(.getAppIcon(
                    deviceId: deviceId,
                    packageName: packageName,
                    iconHash: iconHash,
                    includeDataURL: includeDataURL && format != "png"
                ))
                guard case .appIcon(let iconSnapshot) = res, let icon = iconSnapshot else {
                    return try Self.jsonResponse(
                        RelayControlResponse(ok: false, error: "App icon not cached"),
                        status: .notFound
                    )
                }
                if format == "png",
                   let data = try? Data(contentsOf: URL(fileURLWithPath: icon.filePath)),
                   !data.isEmpty {
                    return Response(
                        status: .ok,
                        headers: [.contentType: "image/png"],
                        body: .init(byteBuffer: ByteBuffer(bytes: data))
                    )
                }
                return try Self.jsonResponse(RelayControlResponse(ok: true, result: .appIcon(icon)))
            } catch {
                return try Self.jsonResponse(
                    RelayControlResponse(ok: false, error: error.localizedDescription),
                    status: .badRequest
                )
            }
        }

        router.get("/v1/events/recent") { _, _ -> Response in
            let items = recentBox.withLockedValue { $0 }
            return try Self.jsonResponse(items)
        }

        router.post("/v1/command") { request, context -> Response in
            let bodyData = Data(buffer: try await request.body.collect(upTo: 1 << 20))
            let req = try JSONDecoder().decode(RelayControlRequest.self, from: bodyData)
            do {
                let res = try await engine.execute(req.command)
                return try Self.jsonResponse(RelayControlResponse(ok: true, result: .from(res)))
            } catch {
                return try Self.jsonResponse(
                    RelayControlResponse(ok: false, error: error.localizedDescription),
                    status: .badRequest
                )
            }
        }

        return router
    }

    private static func jsonResponse<T: Encodable>(_ value: T, status: HTTPResponse.Status = .ok) throws -> Response {
        let data = try JSONEncoder().encode(value)
        return Response(
            status: status,
            headers: [.contentType: "application/json"],
            body: .init(byteBuffer: ByteBuffer(bytes: data))
        )
    }
}
