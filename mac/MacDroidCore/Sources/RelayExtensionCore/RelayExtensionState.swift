import Foundation
import MacDroidCore
import RelayCore

/// Major tabs inside the redesigned vertical-expanded Relay Dock Widget.
public enum RelayDockTab: String, Codable, Equatable, CaseIterable, Sendable {
    case phone
    case notifications
    case clipboard
    case files
    case photos

    public var title: String {
        switch self {
        case .phone: return "Phone"
        case .notifications: return "Notifications"
        case .clipboard: return "Clipboard"
        case .files: return "Files"
        case .photos: return "Photos"
        }
    }

    public var iconName: String {
        switch self {
        case .phone: return "iphone"
        case .notifications: return "bell"
        case .clipboard: return "doc.on.clipboard"
        case .files: return "folder"
        case .photos: return "photo.on.rectangle"
        }
    }
}

/// Secondary sub-navigation tabs rendered above the centered separator inside the Files tab.
public enum RelayFilesSubTab: String, Codable, Equatable, CaseIterable, Sendable {
    case folders
    case transfers

    public var title: String {
        switch self {
        case .folders: return "Folders"
        case .transfers: return "Transfers"
        }
    }

    public var iconName: String {
        switch self {
        case .folders: return "folder.badge.gearshape"
        case .transfers: return "arrow.up.arrow.down.circle"
        }
    }
}

public enum RelayFilesViewMode: String, Codable, Equatable, CaseIterable, Sendable {
    case list
    case grid

    public var title: String {
        switch self {
        case .list: return "List"
        case .grid: return "Grid"
        }
    }

    public var iconName: String {
        switch self {
        case .list: return "list.bullet"
        case .grid: return "square.grid.2x2"
        }
    }
}

public struct RelayMacFileEntry: Equatable, Sendable {
    public let name: String
    public let path: String
    public let isDirectory: Bool
    public let size: Int64

    public init(name: String, path: String, isDirectory: Bool, size: Int64) {
        self.name = name
        self.path = path
        self.isDirectory = isDirectory
        self.size = size
    }
}

public enum RelayFilesSortField: String, Codable, Equatable, CaseIterable, Sendable {
    case name
    case size
    case kind

    public var title: String {
        switch self {
        case .name: return "Name"
        case .size: return "Size"
        case .kind: return "Kind"
        }
    }
}

public enum RelayFilesFilter {
    public static func apply(
        entries: [SftpRemoteEntry],
        query: String,
        sortField: RelayFilesSortField,
        ascending: Bool,
        foldersFirst: Bool
    ) -> [SftpRemoteEntry] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = needle.isEmpty
            ? entries
            : entries.filter { $0.name.localizedCaseInsensitiveContains(needle) }

        return filtered.sorted { lhs, rhs in
            if foldersFirst, lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory
            }
            let cmp: ComparisonResult
            switch sortField {
            case .name:
                cmp = lhs.name.localizedStandardCompare(rhs.name)
            case .size:
                if lhs.size == rhs.size {
                    cmp = lhs.name.localizedStandardCompare(rhs.name)
                } else {
                    cmp = lhs.size < rhs.size ? .orderedAscending : .orderedDescending
                }
            case .kind:
                let extL = lhs.isDirectory ? "" : URL(fileURLWithPath: lhs.name).pathExtension.lowercased()
                let extR = rhs.isDirectory ? "" : URL(fileURLWithPath: rhs.name).pathExtension.lowercased()
                if extL == extR {
                    cmp = lhs.name.localizedStandardCompare(rhs.name)
                } else {
                    cmp = extL.localizedStandardCompare(extR)
                }
            }
            return ascending ? (cmp != .orderedDescending) : (cmp == .orderedDescending)
        }
    }
}

/// Persistent extension-level settings synced alongside per-device `DevicePolicy` records.
public struct RelayExtensionPersistentSettings: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var selectedDeviceId: String?
    public var defaultPolicy: DevicePolicy
    public var mockupRepoBaseURL: String?
    public var photoCacheTTLMinutes: Int
    public var autoOpenCapturedMedia: Bool
    public var macSharedFolders: [MacSharedFolder]

    public init(
        isEnabled: Bool = true,
        selectedDeviceId: String? = nil,
        defaultPolicy: DevicePolicy = DevicePolicy(),
        mockupRepoBaseURL: String? = nil,
        photoCacheTTLMinutes: Int = 30,
        autoOpenCapturedMedia: Bool = true,
        macSharedFolders: [MacSharedFolder] = []
    ) {
        self.isEnabled = isEnabled
        self.selectedDeviceId = selectedDeviceId
        self.defaultPolicy = defaultPolicy
        self.mockupRepoBaseURL = mockupRepoBaseURL
        self.photoCacheTTLMinutes = max(5, min(240, photoCacheTTLMinutes))
        self.autoOpenCapturedMedia = autoOpenCapturedMedia
        self.macSharedFolders = macSharedFolders
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        selectedDeviceId = try c.decodeIfPresent(String.self, forKey: .selectedDeviceId)
        defaultPolicy = try c.decodeIfPresent(DevicePolicy.self, forKey: .defaultPolicy) ?? DevicePolicy()
        mockupRepoBaseURL = try c.decodeIfPresent(String.self, forKey: .mockupRepoBaseURL)
        let ttl = try c.decodeIfPresent(Int.self, forKey: .photoCacheTTLMinutes) ?? 30
        photoCacheTTLMinutes = max(5, min(240, ttl))
        autoOpenCapturedMedia = try c.decodeIfPresent(Bool.self, forKey: .autoOpenCapturedMedia) ?? true
        macSharedFolders = try c.decodeIfPresent([MacSharedFolder].self, forKey: .macSharedFolders) ?? []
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
    public let finderCaptureQuickActionInstalled: Bool
    public let photoCacheTTLMinutes: Int
    public let autoOpenCapturedMedia: Bool
    public let macSharedFolders: [MacSharedFolder]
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
        finderCaptureQuickActionInstalled: Bool = false,
        photoCacheTTLMinutes: Int = 30,
        autoOpenCapturedMedia: Bool = true,
        macSharedFolders: [MacSharedFolder] = [],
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
        self.finderCaptureQuickActionInstalled = finderCaptureQuickActionInstalled
        self.photoCacheTTLMinutes = photoCacheTTLMinutes
        self.autoOpenCapturedMedia = autoOpenCapturedMedia
        self.macSharedFolders = macSharedFolders
        self.permissionWarning = permissionWarning
        self.statusNotice = statusNotice
    }
}
