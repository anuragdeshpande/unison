import Foundation
import MacDroidCore
import NIOConcurrencyHelpers

/// In-memory `MessageTransport` capturing outbound messages sent to a simulated peer.
public final class SimulatedWireTransport: MessageTransport {
    private let sentBox = NIOLockedValueBox<[Message]>([])
    private let closedBox = NIOLockedValueBox<Bool>(false)
    private let onClose: @Sendable () -> Void

    public init(onClose: @escaping @Sendable () -> Void = {}) {
        self.onClose = onClose
    }

    public func send(_ text: String) async throws {
        guard !closedBox.withLockedValue({ $0 }) else { throw HubError.notConnected }
        let decoded = try MessageCodec.decode(text)
        sentBox.withLockedValue { $0.append(decoded) }
    }

    public func close() async {
        let alreadyClosed = closedBox.withLockedValue { closed in
            let prev = closed
            closed = true
            return prev
        }
        if !alreadyClosed {
            onClose()
        }
    }

    public func sentMessages() -> [Message] {
        sentBox.withLockedValue { $0 }
    }

    public var isClosed: Bool {
        closedBox.withLockedValue { $0 }
    }
}

/// Controllable handle representing one live simulated mobile device connected over Layer 3.
public final class SimulatedPhonePeer: Sendable {
    public let deviceId: String
    public let fingerprint: String
    public let transport: SimulatedWireTransport
    private let continuation: AsyncThrowingStream<String, any Error>.Continuation
    private let taskBox = NIOLockedValueBox<Task<Void, Never>?>(nil)

    init(
        deviceId: String,
        fingerprint: String,
        transport: SimulatedWireTransport,
        continuation: AsyncThrowingStream<String, any Error>.Continuation
    ) {
        self.deviceId = deviceId
        self.fingerprint = fingerprint
        self.transport = transport
        self.continuation = continuation
    }

    func setRunTask(_ task: Task<Void, Never>) {
        taskBox.withLockedValue { $0 = task }
    }

    public func sendToMac(_ message: Message) throws {
        let raw = try MessageCodec.encode(message)
        continuation.yield(raw)
    }

    public func sentFromMac() -> [Message] {
        transport.sentMessages()
    }

    public func disconnect() async {
        continuation.finish()
        let task = taskBox.withLockedValue { $0 }
        await task?.value
    }
}

/// Layer 3 simulated multi-device transport adapter for deterministic automated E2E tests.
public actor SimulatedTransportAdapter: MobileTransportAdapter {
    public nonisolated let id: String
    public nonisolated let kind: TransportKind = .simulated

    private let registry: DeviceRegistry
    private var peers: [String: SimulatedPhonePeer] = [:]
    private var running = false

    public init(id: String = "simulated", registry: DeviceRegistry) {
        self.id = id
        self.registry = registry
    }

    public func start() async throws -> TransportEndpointInfo {
        running = true
        return TransportEndpointInfo(
            kind: .simulated,
            host: "127.0.0.1",
            port: 0,
            serviceType: nil,
            fingerprint: String(repeating: "0", count: 64)
        )
    }

    public func stop() async {
        running = false
        let current = Array(peers.values)
        peers.removeAll()
        for peer in current {
            await peer.disconnect()
        }
    }

    public func disconnect(deviceId: String) async {
        guard let peer = peers.removeValue(forKey: deviceId) else { return }
        await peer.disconnect()
    }

    /// Connects a paired device (by fingerprint) into its isolated `DeviceEntity` `ConnectionHub`.
    public func connect(
        fingerprint: String,
        deviceName: String,
        appVersion: String = "Relay-Test/1.0",
        features: [String] = ProtocolInfo.features
    ) async throws -> SimulatedPhonePeer {
        guard running else { throw RelayError.transportUnavailable("SimulatedTransportAdapter is not started") }
        guard let hub = await registry.connectionHub(for: fingerprint),
              let device = await registry.device(forFingerprint: fingerprint) else {
            throw RelayError.deviceNotFound(fingerprint)
        }

        let (stream, continuation) = AsyncThrowingStream.makeStream(of: String.self)
        let transport = SimulatedWireTransport {
            continuation.finish()
        }
        let peer = SimulatedPhonePeer(
            deviceId: device.id,
            fingerprint: fingerprint,
            transport: transport,
            continuation: continuation
        )
        peers[device.id] = peer

        let runTask = Task {
            await hub.run(transport: transport, incoming: stream, peerFingerprint: fingerprint)
        }
        peer.setRunTask(runTask)

        // Wait briefly for the hub to send its initial hello before returning so tests don't race.
        for _ in 0..<40 {
            if !transport.sentMessages().isEmpty { break }
            try? await Task.sleep(for: .milliseconds(5))
        }

        try peer.sendToMac(.hello(Hello(app: appVersion, device: deviceName, features: features)))
        try? await Task.sleep(for: .milliseconds(15))
        return peer
    }
}
