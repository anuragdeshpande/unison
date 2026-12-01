import Foundation
import MacDroidCore
import RelayCore

/// Persistent extension-level settings synced alongside per-device `DevicePolicy` records.
public struct RelayExtensionPersistentSettings: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var selectedDeviceId: String?
    public var defaultPolicy: DevicePolicy

    public init(
        isEnabled: Bool = true,
        selectedDeviceId: String? = nil,
        defaultPolicy: DevicePolicy = DevicePolicy()
    ) {
        self.isEnabled = isEnabled
        self.selectedDeviceId = selectedDeviceId
        self.defaultPolicy = defaultPolicy
    }
}

/// Atomic JSON persistence store for `<stateRoot>/extension-settings.json`.
public final class RelayExtensionSettingsStore: @unchecked Sendable {
    private let fileURL: URL
    private let lock = NSLock()
    private var cached: RelayExtensionPersistentSettings

    public init(stateRoot: URL) {
        self.fileURL = stateRoot.appending(path: "extension-settings.json")
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode(RelayExtensionPersistentSettings.self, from: data) {
            self.cached = decoded
        } else {
            self.cached = RelayExtensionPersistentSettings()
        }
    }

    public var current: RelayExtensionPersistentSettings {
        lock.lock()
        defer { lock.unlock() }
        return cached
    }

    @discardableResult
    public func update(_ transform: (inout RelayExtensionPersistentSettings) -> Void) -> RelayExtensionPersistentSettings {
        lock.lock()
        transform(&cached)
        let snapshot = cached
        let url = fileURL
        lock.unlock()

        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(snapshot) {
            try? data.write(to: url, options: .atomic)
        }
        return snapshot
    }
}

/// Immutable point-in-time snapshot rendered by `RelaySettingsPaneBuilder`.
public struct RelaySettingsSnapshot: Equatable, Sendable {
    public let isEnabled: Bool
    public let hostStatus: HostStatusSnapshot
    public let devices: [DeviceSnapshot]
    public let selectedDeviceId: String?
    public let activePolicy: DevicePolicy
    public let mutedApps: [PhoneApp]
    public let clipboardItemCount: Int
    public let finderQuickActionInstalled: Bool
    public let permissionWarning: String?
    public let statusNotice: String?

    public init(
        isEnabled: Bool,
        hostStatus: HostStatusSnapshot,
        devices: [DeviceSnapshot],
        selectedDeviceId: String?,
        activePolicy: DevicePolicy,
        mutedApps: [PhoneApp],
        clipboardItemCount: Int,
        finderQuickActionInstalled: Bool = false,
        permissionWarning: String? = nil,
        statusNotice: String? = nil
    ) {
        self.isEnabled = isEnabled
        self.hostStatus = hostStatus
        self.devices = devices
        self.selectedDeviceId = selectedDeviceId
        self.activePolicy = activePolicy
        self.mutedApps = mutedApps
        self.clipboardItemCount = clipboardItemCount
        self.finderQuickActionInstalled = finderQuickActionInstalled
        self.permissionWarning = permissionWarning
        self.statusNotice = statusNotice
    }
}
