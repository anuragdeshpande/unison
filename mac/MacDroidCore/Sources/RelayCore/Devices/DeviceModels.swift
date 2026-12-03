import Foundation
import MacDroidCore

public enum DevicePlatform: String, Codable, Equatable, Hashable, Sendable {
    case android
    case ios
    case unknown

    public static func infer(fromModel model: String, app: String? = nil) -> DevicePlatform {
        let combined = "\(model) \(app ?? "")".lowercased()
        if combined.contains("iphone") || combined.contains("ipad") || combined.contains("ios") {
            return .ios
        }
        if !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .android
        }
        return .unknown
    }
}

public enum DeviceCapability: String, Codable, Hashable, CaseIterable, Sendable {
    case files
    case notifications
    case clipboard
    case calls
    case photos
    case mirror
    case remoteControl
    case ring
    case media
    case links
    case cameraCapture
    case wallpaper
    case sftp
    case webcam
    case wirelessDebug
    case macFiles

    public static func fromProtocolFeatures(_ features: [String]) -> Set<DeviceCapability> {
        var result: Set<DeviceCapability> = []
        for feature in features {
            switch feature {
            case Feature.files: result.insert(.files)
            case Feature.notifications: result.insert(.notifications)
            case Feature.clipboard: result.insert(.clipboard)
            case Feature.calls: result.insert(.calls)
            case Feature.photos: result.insert(.photos)
            case Feature.mirror: result.insert(.mirror)
            case Feature.control: result.insert(.remoteControl)
            case Feature.ring: result.insert(.ring)
            case Feature.media: result.insert(.media)
            case Feature.links: result.insert(.links)
            case Feature.cameraCapture: result.insert(.cameraCapture)
            case Feature.wallpaper: result.insert(.wallpaper)
            case Feature.sftp: result.insert(.sftp)
            case Feature.webcam: result.insert(.webcam)
            case Feature.wirelessDebug: result.insert(.wirelessDebug)
            case Feature.macFiles: result.insert(.macFiles)
            default: break
            }
        }
        return result
    }
}

/// Access mode for a Mac folder shared with paired phones.
/// Every newly shared folder defaults to `.readOnly` and can be toggled to `.writeOnly`.
public enum MacFolderAccessMode: String, Codable, Equatable, Sendable {
    case readOnly = "read_only"
    case writeOnly = "write_only"

    public var label: String {
        switch self {
        case .readOnly: return "Read-Only"
        case .writeOnly: return "Write-Only"
        }
    }
}

/// A Mac directory exposed to paired phones over Relay's mTLS protocol.
public struct MacSharedFolder: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var path: String
    public var displayName: String
    public var accessMode: MacFolderAccessMode

    public init(
        id: String = UUID().uuidString.lowercased(),
        path: String,
        displayName: String? = nil,
        accessMode: MacFolderAccessMode = .readOnly
    ) {
        self.id = id
        self.path = path
        let name = displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.displayName = (name?.isEmpty == false) ? name! : URL(fileURLWithPath: path).lastPathComponent
        self.accessMode = accessMode
    }
}

/// How incoming phone notifications are presented on Archipelago surfaces (Notch / Pill / Dynamic Island).
public enum NotificationPreviewMode: String, Codable, Equatable, CaseIterable, Sendable {
    case minimal
    case partial
    case full
}

/// Keyboard shortcut used to submit an inline notification reply.
public enum NotificationReplySendKey: String, Codable, Equatable, CaseIterable, Sendable {
    case returnKey = "return"
    case shiftReturn = "shift_return"
}

/// Per-device feature and routing policy owned independently by each `DeviceEntity`.
public struct DevicePolicy: Codable, Equatable, Sendable {
    public var receiveFolderPath: String?
    public var askEachTime: Bool
    public var notificationsEnabled: Bool
    public var notificationPreviewMode: NotificationPreviewMode
    public var notificationReplySendKey: NotificationReplySendKey
    public var showAppSourceInViaText: Bool
    public var clipboardSendEnabled: Bool
    public var clipboardReceiveEnabled: Bool
    public var clipboardHistoryCapacity: Int
    public var incomingCallsEnabled: Bool
    public var mirrorQuality: Int
    public var mirrorFPS: Int
    public var mirrorAudio: Bool
    public var mirrorKeepOnTop: Bool
    public var mirrorShowLatency: Bool
    public var mirrorShowTaps: Bool
    public var mirrorVolumeLevel: Float

    public init(
        receiveFolderPath: String? = nil,
        askEachTime: Bool = false,
        notificationsEnabled: Bool = true,
        notificationPreviewMode: NotificationPreviewMode = .partial,
        notificationReplySendKey: NotificationReplySendKey = .returnKey,
        showAppSourceInViaText: Bool = true,
        clipboardSendEnabled: Bool = true,
        clipboardReceiveEnabled: Bool = true,
        clipboardHistoryCapacity: Int = ClipboardHistory.defaultCapacity,
        incomingCallsEnabled: Bool = true,
        mirrorQuality: Int = MirrorOptions.sharp,
        mirrorFPS: Int = 60,
        mirrorAudio: Bool = true,
        mirrorKeepOnTop: Bool = false,
        mirrorShowLatency: Bool = true,
        mirrorShowTaps: Bool = false,
        mirrorVolumeLevel: Float = 1.0
    ) {
        self.receiveFolderPath = receiveFolderPath
        self.askEachTime = askEachTime
        self.notificationsEnabled = notificationsEnabled
        self.notificationPreviewMode = notificationPreviewMode
        self.notificationReplySendKey = notificationReplySendKey
        self.showAppSourceInViaText = showAppSourceInViaText
        self.clipboardSendEnabled = clipboardSendEnabled
        self.clipboardReceiveEnabled = clipboardReceiveEnabled
        self.clipboardHistoryCapacity = clipboardHistoryCapacity
        self.incomingCallsEnabled = incomingCallsEnabled
        self.mirrorQuality = mirrorQuality
        self.mirrorFPS = mirrorFPS
        self.mirrorAudio = mirrorAudio
        self.mirrorKeepOnTop = mirrorKeepOnTop
        self.mirrorShowLatency = mirrorShowLatency
        self.mirrorShowTaps = mirrorShowTaps
        self.mirrorVolumeLevel = mirrorVolumeLevel
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        receiveFolderPath = try c.decodeIfPresent(String.self, forKey: .receiveFolderPath)
        askEachTime = try c.decodeIfPresent(Bool.self, forKey: .askEachTime) ?? false
        notificationsEnabled = try c.decodeIfPresent(Bool.self, forKey: .notificationsEnabled) ?? true
        notificationPreviewMode = try c.decodeIfPresent(NotificationPreviewMode.self, forKey: .notificationPreviewMode) ?? .partial
        notificationReplySendKey = try c.decodeIfPresent(NotificationReplySendKey.self, forKey: .notificationReplySendKey) ?? .returnKey
        showAppSourceInViaText = try c.decodeIfPresent(Bool.self, forKey: .showAppSourceInViaText) ?? true
        clipboardSendEnabled = try c.decodeIfPresent(Bool.self, forKey: .clipboardSendEnabled) ?? true
        clipboardReceiveEnabled = try c.decodeIfPresent(Bool.self, forKey: .clipboardReceiveEnabled) ?? true
        clipboardHistoryCapacity = try c.decodeIfPresent(Int.self, forKey: .clipboardHistoryCapacity) ?? ClipboardHistory.defaultCapacity
        incomingCallsEnabled = try c.decodeIfPresent(Bool.self, forKey: .incomingCallsEnabled) ?? true
        mirrorQuality = try c.decodeIfPresent(Int.self, forKey: .mirrorQuality) ?? MirrorOptions.sharp
        mirrorFPS = try c.decodeIfPresent(Int.self, forKey: .mirrorFPS) ?? 60
        mirrorAudio = try c.decodeIfPresent(Bool.self, forKey: .mirrorAudio) ?? true
        mirrorKeepOnTop = try c.decodeIfPresent(Bool.self, forKey: .mirrorKeepOnTop) ?? false
        mirrorShowLatency = try c.decodeIfPresent(Bool.self, forKey: .mirrorShowLatency) ?? true
        mirrorShowTaps = try c.decodeIfPresent(Bool.self, forKey: .mirrorShowTaps) ?? false
        mirrorVolumeLevel = try c.decodeIfPresent(Float.self, forKey: .mirrorVolumeLevel) ?? 1.0
    }
}

/// Persistent identity and configuration record for one paired device.
public struct DeviceRecord: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var fingerprint: String
    public var name: String
    public var alias: String?
    public var model: String
    public var platform: DevicePlatform
    public var pairedAt: Date
    public var lastSeenAt: Date?
    public var policy: DevicePolicy

    public var displayName: String {
        if let alias, !alias.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return alias
        }
        return name
    }

    public init(
        id: String = UUID().uuidString.lowercased(),
        fingerprint: String,
        name: String,
        alias: String? = nil,
        model: String,
        platform: DevicePlatform? = nil,
        pairedAt: Date = Date(),
        lastSeenAt: Date? = nil,
        policy: DevicePolicy = DevicePolicy()
    ) {
        self.id = id
        self.fingerprint = fingerprint
        self.name = name
        self.alias = alias
        self.model = model
        self.platform = platform ?? DevicePlatform.infer(fromModel: model)
        self.pairedAt = pairedAt
        self.lastSeenAt = lastSeenAt
        self.policy = policy
    }
}

/// Target selector used by Layer 1 commands to address one, several, or capability-matched phones.
public enum DeviceTarget: Codable, Equatable, Sendable {
    case device(String)
    case named(String)
    case `default`
    case all
    case matching(DeviceCapability)
}

/// Point-in-time summary of a paired device's live state and capabilities.
public struct DeviceSnapshot: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let fingerprint: String
    public let name: String
    public let alias: String?
    public let displayName: String
    public let model: String
    public let platform: DevicePlatform
    public let isDefault: Bool
    public let connected: Bool
    public let battery: Int?
    public let charging: Bool?
    public let capabilities: Set<DeviceCapability>
    public let activeTransferCount: Int
    public let unreadNotificationCount: Int
    public let hasActiveCall: Bool
    public let isMirroring: Bool
    public let isRinging: Bool
    public let lastSeenAt: Date?

    public init(
        id: String,
        fingerprint: String,
        name: String,
        alias: String?,
        displayName: String,
        model: String,
        platform: DevicePlatform,
        isDefault: Bool,
        connected: Bool,
        battery: Int?,
        charging: Bool?,
        capabilities: Set<DeviceCapability>,
        activeTransferCount: Int,
        unreadNotificationCount: Int,
        hasActiveCall: Bool,
        isMirroring: Bool,
        isRinging: Bool,
        lastSeenAt: Date?
    ) {
        self.id = id
        self.fingerprint = fingerprint
        self.name = name
        self.alias = alias
        self.displayName = displayName
        self.model = model
        self.platform = platform
        self.isDefault = isDefault
        self.connected = connected
        self.battery = battery
        self.charging = charging
        self.capabilities = capabilities
        self.activeTransferCount = activeTransferCount
        self.unreadNotificationCount = unreadNotificationCount
        self.hasActiveCall = hasActiveCall
        self.isMirroring = isMirroring
        self.isRinging = isRinging
        self.lastSeenAt = lastSeenAt
    }
}
