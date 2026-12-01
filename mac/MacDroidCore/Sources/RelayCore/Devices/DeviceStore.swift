import Foundation
import MacDroidCore
import NIOConcurrencyHelpers

public protocol DeviceStore: Sendable {
    func loadDevices() -> [DeviceRecord]
    func saveDevices(_ devices: [DeviceRecord])
    func loadDefaultDeviceId() -> String?
    func saveDefaultDeviceId(_ id: String?)
}

/// Thread-safe in-memory store for unit and integration tests.
public final class InMemoryDeviceStore: DeviceStore {
    private struct State: Sendable {
        var devices: [DeviceRecord]
        var defaultDeviceId: String?
    }

    private let box: NIOLockedValueBox<State>

    public init(devices: [DeviceRecord] = [], defaultDeviceId: String? = nil) {
        self.box = NIOLockedValueBox(State(devices: devices, defaultDeviceId: defaultDeviceId))
    }

    public func loadDevices() -> [DeviceRecord] {
        box.withLockedValue { $0.devices }
    }

    public func saveDevices(_ devices: [DeviceRecord]) {
        box.withLockedValue { $0.devices = devices }
    }

    public func loadDefaultDeviceId() -> String? {
        box.withLockedValue { $0.defaultDeviceId }
    }

    public func saveDefaultDeviceId(_ id: String?) {
        box.withLockedValue { $0.defaultDeviceId = id }
    }
}

/// Persists multi-device records and default device selection into JSON inside `stateDirectory`.
public final class JSONDeviceStore: DeviceStore, @unchecked Sendable {
    private struct PersistedState: Codable {
        var devices: [DeviceRecord]
        var defaultDeviceId: String?
    }

    private let fileURL: URL
    private let lock = NSLock()

    public init(directory: URL, fileName: String = "devices.json") {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.fileURL = directory.appending(path: fileName)
    }

    public func loadDevices() -> [DeviceRecord] {
        lock.withLock { readLocked().devices }
    }

    public func saveDevices(_ devices: [DeviceRecord]) {
        lock.withLock {
            var state = readLocked()
            state.devices = devices
            writeLocked(state)
        }
    }

    public func loadDefaultDeviceId() -> String? {
        lock.withLock { readLocked().defaultDeviceId }
    }

    public func saveDefaultDeviceId(_ id: String?) {
        lock.withLock {
            var state = readLocked()
            state.defaultDeviceId = id
            writeLocked(state)
        }
    }

    /// Non-destructively imports a legacy Unison single-phone pairing if the multi-device store is empty.
    @discardableResult
    public func importLegacySingleDeviceIfNeeded(from legacyStore: any PairedDeviceStore) -> DeviceRecord? {
        lock.withLock {
            var state = readLocked()
            guard state.devices.isEmpty, let legacy = legacyStore.load() else { return nil }
            let imported = DeviceRecord(
                fingerprint: legacy.fingerprint,
                name: legacy.name,
                model: legacy.model,
                platform: .android,
                pairedAt: legacy.pairedAt
            )
            state.devices = [imported]
            state.defaultDeviceId = imported.id
            writeLocked(state)
            return imported
        }
    }

    private func readLocked() -> PersistedState {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(PersistedState.self, from: data) else {
            return PersistedState(devices: [], defaultDeviceId: nil)
        }
        return decoded
    }

    private func writeLocked(_ state: PersistedState) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(state) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
