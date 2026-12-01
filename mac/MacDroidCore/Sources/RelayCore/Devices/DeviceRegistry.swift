import Foundation
import MacDroidCore

/// Multi-device registry (Layer 2) owning all paired `DeviceRecord`s, pairing windows,
/// isolated `DeviceEntity` actors, and TLS fingerprint routing for Layer 3 adapters.
public actor DeviceRegistry: MultiDeviceServerRouter {
    private let store: any DeviceStore
    private let macName: String
    private let appVersion: String
    private let stateRoot: URL
    private let windowDuration: TimeInterval
    private let now: @Sendable () -> Date
    private let sourceAccess: any SourceAccess
    private let applyClipboard: @Sendable (ClipboardContent) async -> Int
    private let onEvent: @Sendable (RelayEvent) -> Void
    private let onStateChange: @Sendable () -> Void

    private var records: [DeviceRecord] = []
    private var entities: [String: DeviceEntity] = [:]
    private var fingerprintToDeviceId: [String: String] = [:]
    private var defaultDeviceId: String?
    private var window: PairingWindow?

    public init(
        store: any DeviceStore,
        macName: String,
        appVersion: String,
        stateRoot: URL,
        windowDuration: TimeInterval = 120,
        now: @escaping @Sendable () -> Date = { Date() },
        sourceAccess: any SourceAccess = PlainSourceAccess(),
        applyClipboard: @escaping @Sendable (ClipboardContent) async -> Int = { _ in 0 },
        onEvent: @escaping @Sendable (RelayEvent) -> Void = { _ in },
        onStateChange: @escaping @Sendable () -> Void = {}
    ) {
        self.store = store
        self.macName = macName
        self.appVersion = appVersion
        self.stateRoot = stateRoot
        self.windowDuration = windowDuration
        self.now = now
        self.sourceAccess = sourceAccess
        self.applyClipboard = applyClipboard
        self.onEvent = onEvent
        self.onStateChange = onStateChange

        let loaded = store.loadDevices()
        self.records = loaded
        let savedDefault = store.loadDefaultDeviceId()
        if let savedDefault, loaded.contains(where: { $0.id == savedDefault }) {
            self.defaultDeviceId = savedDefault
        } else {
            self.defaultDeviceId = loaded.first?.id
        }
    }

    /// Initializes and attaches `DeviceEntity` actors for all persisted paired phones.
    public func startAll() async {
        for record in records where entities[record.id] == nil {
            await createAndStartEntity(for: record)
        }
    }

    public func openPairingWindow() -> PairingWindow {
        let opened = PairingWindow(
            code: PairingManager.makeCode(),
            expiresAt: now().addingTimeInterval(windowDuration)
        )
        window = opened
        onEvent(
            RelayEvent(
                deviceId: "registry",
                deviceName: macName,
                platform: .unknown,
                kind: .pairingWindowOpened(opened)
            )
        )
        return opened
    }

    public func closePairingWindow() {
        guard window != nil else { return }
        window = nil
        onEvent(
            RelayEvent(
                deviceId: "registry",
                deviceName: macName,
                platform: .unknown,
                kind: .pairingWindowClosed
            )
        )
    }

    public func currentPairingWindow() -> PairingWindow? {
        guard let window else { return nil }
        if now() >= window.expiresAt {
            closePairingWindow()
            return nil
        }
        return window
    }

    // MARK: MultiDeviceServerRouter

    public func acceptsHandshake(fingerprint: String) async -> Bool {
        await isTrusted(fingerprint: fingerprint) || currentPairingWindow() != nil
    }

    public func isTrusted(fingerprint: String) async -> Bool {
        fingerprintToDeviceId[fingerprint] != nil
            || records.contains(where: { $0.fingerprint == fingerprint })
    }

    public func completePairing(
        code: String,
        fingerprint: String,
        deviceName: String,
        model: String
    ) async throws -> PairedDevice {
        guard let activeWindow = currentPairingWindow() else { throw PairingError.windowClosed }
        guard Self.constantTimeEquals(code, activeWindow.code) else { throw PairingError.codeMismatch }

        let pairedTimestamp = now()
        let savedRecord: DeviceRecord
        if let idx = records.firstIndex(where: { $0.fingerprint == fingerprint }) {
            records[idx].name = deviceName
            records[idx].model = model
            records[idx].platform = DevicePlatform.infer(fromModel: model)
            records[idx].pairedAt = pairedTimestamp
            savedRecord = records[idx]
            if let existingEntity = entities[savedRecord.id] {
                await existingEntity.updateRecord(savedRecord)
            } else {
                await createAndStartEntity(for: savedRecord)
            }
        } else {
            let newRecord = DeviceRecord(
                fingerprint: fingerprint,
                name: deviceName,
                model: model,
                platform: DevicePlatform.infer(fromModel: model),
                pairedAt: pairedTimestamp
            )
            records.append(newRecord)
            savedRecord = newRecord
            if defaultDeviceId == nil {
                defaultDeviceId = newRecord.id
                store.saveDefaultDeviceId(defaultDeviceId)
            }
            await createAndStartEntity(for: newRecord)
        }

        store.saveDevices(records)
        closePairingWindow()
        onEvent(
            RelayEvent(
                deviceId: savedRecord.id,
                deviceName: savedRecord.displayName,
                platform: savedRecord.platform,
                kind: .devicePaired(savedRecord)
            )
        )
        onStateChange()

        return PairedDevice(
            fingerprint: savedRecord.fingerprint,
            name: savedRecord.name,
            model: savedRecord.model,
            pairedAt: savedRecord.pairedAt
        )
    }

    public func connectionHub(for fingerprint: String) async -> ConnectionHub? {
        guard let deviceId = fingerprintToDeviceId[fingerprint]
            ?? records.first(where: { $0.fingerprint == fingerprint })?.id else {
            return nil
        }
        return entities[deviceId]?.hub
    }

    public func transferManager(for fingerprint: String) async -> TransferManager? {
        guard let deviceId = fingerprintToDeviceId[fingerprint] else { return nil }
        return entities[deviceId]?.transfers
    }

    public func mirrorSession(for fingerprint: String) async -> MirrorSession? {
        guard let deviceId = fingerprintToDeviceId[fingerprint] else { return nil }
        return entities[deviceId]?.mirror
    }

    // MARK: Multi-Device Management & Targeting

    public func allDevices() -> [DeviceRecord] {
        records
    }

    public func device(id: String) -> DeviceRecord? {
        records.first(where: { $0.id == id })
    }

    public func device(forFingerprint fingerprint: String) -> DeviceRecord? {
        records.first(where: { $0.fingerprint == fingerprint })
    }

    public func currentDefaultDeviceId() -> String? {
        defaultDeviceId
    }

    public func setDefaultDevice(id: String) throws {
        guard records.contains(where: { $0.id == id }) else {
            throw RelayError.deviceNotFound(id)
        }
        defaultDeviceId = id
        store.saveDefaultDeviceId(id)
        onStateChange()
    }

    public func renameDevice(id: String, alias: String?) async throws -> DeviceRecord {
        guard let idx = records.firstIndex(where: { $0.id == id }) else {
            throw RelayError.deviceNotFound(id)
        }
        let cleaned = alias?.trimmingCharacters(in: .whitespacesAndNewlines)
        records[idx].alias = (cleaned?.isEmpty == false) ? cleaned : nil
        let updated = records[idx]
        store.saveDevices(records)
        await entities[id]?.updateRecord(updated)
        return updated
    }

    public func updatePolicy(id: String, policy: DevicePolicy) async throws -> DeviceRecord {
        guard let idx = records.firstIndex(where: { $0.id == id }) else {
            throw RelayError.deviceNotFound(id)
        }
        records[idx].policy = policy
        let updated = records[idx]
        store.saveDevices(records)
        await entities[id]?.updateRecord(updated)
        return updated
    }

    public func forgetDevice(id: String) async throws {
        guard let idx = records.firstIndex(where: { $0.id == id }) else {
            throw RelayError.deviceNotFound(id)
        }
        let removed = records.remove(at: idx)
        fingerprintToDeviceId.removeValue(forKey: removed.fingerprint)
        if let entity = entities.removeValue(forKey: id) {
            await entity.shutdown()
        }
        if defaultDeviceId == id {
            defaultDeviceId = records.first?.id
            store.saveDefaultDeviceId(defaultDeviceId)
        }
        store.saveDevices(records)
        onEvent(
            RelayEvent(
                deviceId: removed.id,
                deviceName: removed.displayName,
                platform: removed.platform,
                kind: .deviceForgotten
            )
        )
        onStateChange()
    }

    public func entity(id: String) -> DeviceEntity? {
        entities[id]
    }

    public func resolve(target: DeviceTarget) async -> [DeviceEntity] {
        switch target {
        case .device(let id):
            return entities[id].map { [$0] } ?? []
        case .named(let query):
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !trimmed.isEmpty else { return [] }
            let matched = records.filter {
                $0.id.lowercased() == trimmed
                    || $0.name.lowercased() == trimmed
                    || ($0.alias?.lowercased() == trimmed)
            }
            return matched.compactMap { entities[$0.id] }
        case .default:
            if let defaultDeviceId, let entity = entities[defaultDeviceId] {
                return [entity]
            }
            for record in records {
                if let entity = entities[record.id],
                   case .connected = await entity.hub.status {
                    return [entity]
                }
            }
            if let firstId = records.first?.id, let firstEntity = entities[firstId] {
                return [firstEntity]
            }
            return []
        case .all:
            return records.compactMap { entities[$0.id] }
        case .matching(let capability):
            var matched: [DeviceEntity] = []
            for record in records {
                if let entity = entities[record.id], await entity.supports(capability) {
                    matched.append(entity)
                }
            }
            return matched
        }
    }

    public func snapshots() async -> [DeviceSnapshot] {
        var result: [DeviceSnapshot] = []
        for record in records {
            if let entity = entities[record.id] {
                result.append(await entity.snapshot(isDefault: record.id == defaultDeviceId))
            }
        }
        return result
    }

    public func shutdown() async {
        let allEntities = Array(entities.values)
        entities.removeAll()
        for entity in allEntities {
            await entity.shutdown()
        }
    }

    private func createAndStartEntity(for record: DeviceRecord) async {
        let entity = DeviceEntity(
            record: record,
            macName: macName,
            appVersion: appVersion,
            stateRoot: stateRoot,
            sourceAccess: sourceAccess,
            applyClipboard: applyClipboard,
            onEvent: onEvent,
            onStateChange: onStateChange
        )
        entities[record.id] = entity
        fingerprintToDeviceId[record.fingerprint] = record.id
        await entity.start()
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
