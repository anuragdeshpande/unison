import Foundation
import MacDroidCore
import NIOConcurrencyHelpers

/// Layer 1 orchestrator wiring exposed commands & event streams (`RelayEvent`, `DeviceSnapshot`)
/// to Layer 2 (`DeviceRegistry` / `DeviceEntity`) and Layer 3 (`MobileTransportAdapter`s).
public actor RelayEngine {
    public nonisolated let registry: DeviceRegistry
    let macName: String
    var hostFingerprint: String
    private var adapters: [any MobileTransportAdapter]
    private let eventBroadcast = Broadcast<RelayEvent>(replayLatest: false)
    private let snapshotBroadcast = Broadcast<[DeviceSnapshot]>(replayLatest: true, initial: [])
    var endpoints: [TransportEndpointInfo] = []
    private var started = false

    public nonisolated var events: AsyncStream<RelayEvent> { eventBroadcast.stream() }
    public nonisolated var snapshots: AsyncStream<[DeviceSnapshot]> { snapshotBroadcast.stream() }

    public init(
        store: any DeviceStore,
        macName: String,
        appVersion: String,
        stateRoot: URL,
        hostFingerprint: String = "",
        sourceAccess: any SourceAccess = PlainSourceAccess(),
        applyClipboard: @escaping @Sendable (ClipboardContent) async -> Int = { _ in 0 },
        adapters: [any MobileTransportAdapter] = []
    ) {
        self.macName = macName
        self.hostFingerprint = hostFingerprint
        let eventBox = eventBroadcast
        let hookBox = NIOLockedValueBox<(@Sendable () -> Void)?>(nil)
        let registry = DeviceRegistry(
            store: store,
            macName: macName,
            appVersion: appVersion,
            stateRoot: stateRoot,
            sourceAccess: sourceAccess,
            applyClipboard: applyClipboard,
            onEvent: { event in
                eventBox.yield(event)
            },
            onStateChange: {
                hookBox.withLockedValue { $0 }?()
            }
        )
        self.registry = registry
        self.adapters = adapters

        hookBox.withLockedValue { hook in
            hook = { [weak self] in
                Task { await self?.publishSnapshots() }
            }
        }
    }

    public func addAdapter(_ adapter: any MobileTransportAdapter) {
        adapters.append(adapter)
    }

    @discardableResult
    public func start() async throws -> [TransportEndpointInfo] {
        guard !started else { return endpoints }
        started = true
        await registry.startAll()
        var startedEndpoints: [TransportEndpointInfo] = []
        for adapter in adapters {
            startedEndpoints.append(try await adapter.start())
        }
        endpoints = startedEndpoints
        if hostFingerprint.isEmpty, let fp = startedEndpoints.first(where: { !$0.fingerprint.isEmpty })?.fingerprint {
            hostFingerprint = fp
        }
        await publishSnapshots()
        return startedEndpoints
    }

    public func stop() async {
        guard started else { return }
        started = false
        for adapter in adapters {
            await adapter.stop()
        }
        await registry.shutdown()
        endpoints = []
        await publishSnapshots()
    }

    public func activeEndpoints() -> [TransportEndpointInfo] {
        endpoints
    }

    public func currentSnapshots() async -> [DeviceSnapshot] {
        await registry.snapshots()
    }

    public func publishSnapshots() async {
        let current = await registry.snapshots()
        snapshotBroadcast.yield(current)
    }

    /// Broadcasts a local Mac pasteboard change to all connected devices whose policy permits clipboard send.
    public func broadcastLocalClipboard(_ content: ClipboardContent, changeCount: Int) async {
        let allEntities = await registry.resolve(target: .all)
        for entity in allEntities {
            await entity.clipboard.localChange(content, changeCount: changeCount)
        }
    }

    func requireEntity(_ deviceId: String) async throws -> DeviceEntity {
        guard let entity = await registry.entity(id: deviceId) else {
            throw RelayError.deviceNotFound(deviceId)
        }
        return entity
    }

    func requireTargets(_ target: DeviceTarget) async throws -> [DeviceEntity] {
        let resolved = await registry.resolve(target: target)
        guard !resolved.isEmpty else {
            throw RelayError.noTargetDevices
        }
        return resolved
    }

    func disconnectAdapters(deviceId: String) async {
        for adapter in adapters {
            await adapter.disconnect(deviceId: deviceId)
        }
    }

    func resolvedFingerprint() -> String {
        if !hostFingerprint.isEmpty { return hostFingerprint }
        return endpoints.first?.fingerprint ?? ""
    }

    func makePairingWindowInfo(_ window: PairingWindow) -> PairingWindowInfo {
        let fp = resolvedFingerprint()
        let formatted = fp.isEmpty ? "" : Fingerprint.display(fp)
        let host = endpoints.first(where: { $0.kind == .lanMtlsV1 })?.host ?? LocalAddress.primaryIPv4() ?? "127.0.0.1"
        let port = endpoints.first(where: { $0.kind == .lanMtlsV1 })?.port ?? 0
        let invite = PairingInvite(host: host, port: port, fingerprint: fp, code: window.code, name: macName)
        let uri = (port > 0 || !fp.isEmpty) ? invite.uri : nil
        let qr = uri.flatMap { QRCodeRenderer.dataURL(for: $0) }
        return PairingWindowInfo(
            code: window.code,
            displayCode: invite.displayCode,
            expiresAt: window.expiresAt,
            inviteURI: uri,
            qrDataURL: qr,
            fingerprint: fp,
            formattedFingerprint: formatted
        )
    }
}
