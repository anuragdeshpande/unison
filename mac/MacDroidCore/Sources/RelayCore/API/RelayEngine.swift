import Foundation
import MacDroidCore
import NIOConcurrencyHelpers

/// Layer 1 orchestrator wiring exposed commands & event streams (`RelayEvent`, `DeviceSnapshot`)
/// to Layer 2 (`DeviceRegistry` / `DeviceEntity`) and Layer 3 (`MobileTransportAdapter`s).
public actor RelayEngine {
    public nonisolated let registry: DeviceRegistry
    private var adapters: [any MobileTransportAdapter]
    private let eventBroadcast = Broadcast<RelayEvent>(replayLatest: false)
    private let snapshotBroadcast = Broadcast<[DeviceSnapshot]>(replayLatest: true, initial: [])
    private var endpoints: [TransportEndpointInfo] = []
    private var started = false

    public nonisolated var events: AsyncStream<RelayEvent> { eventBroadcast.stream() }
    public nonisolated var snapshots: AsyncStream<[DeviceSnapshot]> { snapshotBroadcast.stream() }

    public init(
        store: any DeviceStore,
        macName: String,
        appVersion: String,
        stateRoot: URL,
        sourceAccess: any SourceAccess = PlainSourceAccess(),
        applyClipboard: @escaping @Sendable (ClipboardContent) async -> Int = { _ in 0 },
        adapters: [any MobileTransportAdapter] = []
    ) {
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

    @discardableResult
    public func execute(_ command: RelayCommand) async throws -> RelayCommandResult {
        switch command {
        case .openPairingWindow:
            let window = await registry.openPairingWindow()
            return .pairingOpened(code: window.code, expiresAt: window.expiresAt)

        case .closePairingWindow:
            await registry.closePairingWindow()
            return .ok

        case .listDevices:
            return .devices(await registry.snapshots())

        case .setDefaultDevice(let deviceId):
            try await registry.setDefaultDevice(id: deviceId)
            await publishSnapshots()
            guard let entity = await registry.entity(id: deviceId) else {
                throw RelayError.deviceNotFound(deviceId)
            }
            return .device(await entity.snapshot(isDefault: true))

        case .renameDevice(let deviceId, let alias):
            _ = try await registry.renameDevice(id: deviceId, alias: alias)
            await publishSnapshots()
            let defaultId = await registry.currentDefaultDeviceId()
            guard let entity = await registry.entity(id: deviceId) else {
                throw RelayError.deviceNotFound(deviceId)
            }
            return .device(await entity.snapshot(isDefault: deviceId == defaultId))

        case .updateDevicePolicy(let deviceId, let policy):
            _ = try await registry.updatePolicy(id: deviceId, policy: policy)
            await publishSnapshots()
            let defaultId = await registry.currentDefaultDeviceId()
            guard let entity = await registry.entity(id: deviceId) else {
                throw RelayError.deviceNotFound(deviceId)
            }
            return .device(await entity.snapshot(isDefault: deviceId == defaultId))

        case .forgetDevice(let deviceId):
            for adapter in adapters {
                await adapter.disconnect(deviceId: deviceId)
            }
            try await registry.forgetDevice(id: deviceId)
            await publishSnapshots()
            return .ok

        case .sendFiles(let target, let paths):
            let entities = try await requireTargets(target)
            let urls = paths.map { URL(fileURLWithPath: $0) }
            var result: [String: [String]] = [:]
            for entity in entities {
                let ids = await entity.transfers.send(files: urls)
                result[entity.id] = ids
            }
            await publishSnapshots()
            return .queuedTransfers(result)

        case .listTransfers(let target):
            let entities = try await requireTargets(target)
            var result: [String: TransferSnapshot] = [:]
            for entity in entities {
                result[entity.id] = await entity.transfers.snapshot
            }
            return .transfers(result)

        case .cancelTransfer(let deviceId, let transferId):
            let entity = try await requireEntity(deviceId)
            await entity.transfers.cancel(id: transferId)
            await publishSnapshots()
            return .ok

        case .retryTransfer(let deviceId, let transferId):
            let entity = try await requireEntity(deviceId)
            await entity.transfers.retry(id: transferId)
            await publishSnapshots()
            return .ok

        case .listNotifications(let target):
            let entities = try await requireTargets(target)
            var result: [String: PhoneNotificationsState] = [:]
            for entity in entities {
                result[entity.id] = await entity.notifications.state
            }
            return .notifications(result)

        case .replyNotification(let deviceId, let key, let text):
            let entity = try await requireEntity(deviceId)
            await entity.notifications.reply(key: key, text: text)
            return .ok

        case .triggerNotificationAction(let deviceId, let key, let actionIndex):
            let entity = try await requireEntity(deviceId)
            await entity.notifications.perform(key: key, actionIndex: actionIndex)
            return .ok

        case .dismissNotification(let deviceId, let key):
            let entity = try await requireEntity(deviceId)
            await entity.notifications.dismiss(key: key)
            await publishSnapshots()
            return .ok

        case .muteNotificationApp(let deviceId, let packageName, let muted):
            let entity = try await requireEntity(deviceId)
            await entity.notifications.setMuted(packageName: packageName, muted: muted)
            return .ok

        case .sendClipboardText(let target, let text):
            let entities = try await requireTargets(target)
            for entity in entities {
                try? await entity.hub.send(.clipboardSet(ClipboardSet(itemId: UUID().uuidString.lowercased(), text: text)))
            }
            return .ok

        case .listClipboardHistory(let target):
            let entities = try await requireTargets(target)
            var result: [String: ClipboardState] = [:]
            for entity in entities {
                result[entity.id] = await entity.clipboard.state
            }
            return .clipboard(result)

        case .clearClipboardHistory(let target):
            let entities = try await requireTargets(target)
            for entity in entities {
                await entity.clipboard.clearHistory()
            }
            return .ok

        case .listCalls(let target):
            let entities = try await requireTargets(target)
            var result: [String: CallsState] = [:]
            for entity in entities {
                result[entity.id] = await entity.calls.state
            }
            return .calls(result)

        case .callAction(let deviceId, let callId, let action):
            let entity = try await requireEntity(deviceId)
            switch action {
            case .answer: await entity.calls.answer(callId: callId)
            case .decline: await entity.calls.decline(callId: callId)
            case .hangUp: await entity.calls.hangUp(callId: callId)
            }
            return .ok

        case .dial(let target, let number):
            let entities = try await requireTargets(target)
            var results: [String: DialResult] = [:]
            for entity in entities {
                results[entity.id] = await entity.calls.dial(number)
            }
            return .dialResults(results)

        case .ring(let target, let start):
            let entities = try await requireTargets(target)
            for entity in entities {
                if start { await entity.extras.ring() } else { await entity.extras.stopRing() }
            }
            return .ok

        case .mediaCommand(let target, let command, let positionMs):
            let entities = try await requireTargets(target)
            for entity in entities {
                await entity.extras.command(command, positionMs: positionMs)
            }
            return .ok

        case .openLink(let target, let url):
            let entities = try await requireTargets(target)
            var results: [String: LinkSendResult] = [:]
            for entity in entities {
                results[entity.id] = await entity.extras.sendLink(in: url)
            }
            return .linkResults(results)

        case .startMirror(let deviceId, let maxSize, let fps, let audio):
            let entity = try await requireEntity(deviceId)
            let started = await entity.mirror.start(MirrorOptions(maxSize: maxSize, fps: fps, audio: audio))
            await publishSnapshots()
            return .mirrorStarted(deviceId: deviceId, started: started)

        case .stopMirror(let deviceId):
            let entity = try await requireEntity(deviceId)
            await entity.mirror.stop()
            await publishSnapshots()
            return .ok

        case .listPhotoAlbums(let deviceId):
            let entity = try await requireEntity(deviceId)
            await entity.photos.select(album: "all")
            return .photos(deviceId: deviceId, state: await entity.photos.state)

        case .queryPhotos(let deviceId, let albumId, let kind):
            let entity = try await requireEntity(deviceId)
            await entity.photos.select(album: albumId)
            await entity.photos.setKind(kind)
            return .photos(deviceId: deviceId, state: await entity.photos.state)
        }
    }

    private func requireEntity(_ deviceId: String) async throws -> DeviceEntity {
        guard let entity = await registry.entity(id: deviceId) else {
            throw RelayError.deviceNotFound(deviceId)
        }
        return entity
    }

    private func requireTargets(_ target: DeviceTarget) async throws -> [DeviceEntity] {
        let resolved = await registry.resolve(target: target)
        guard !resolved.isEmpty else {
            throw RelayError.noTargetDevices
        }
        return resolved
    }
}
