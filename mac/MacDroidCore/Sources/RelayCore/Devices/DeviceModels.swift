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
            default: break
            }
        }
        return result
    }
}

/// Per-device feature and routing policy owned independently by each `DeviceEntity`.
public struct DevicePolicy: Codable, Equatable, Sendable {
    public var receiveFolderPath: String?
    public var askEachTime: Bool
    public var notificationsEnabled: Bool
    public var clipboardSendEnabled: Bool
    public var clipboardReceiveEnabled: Bool
    public var clipboardHistoryCapacity: Int
    public var incomingCallsEnabled: Bool
    public var mirrorQuality: Int
    public var mirrorFPS: Int
    public var mirrorAudio: Bool
    public var mirrorKeepOnTop: Bool
    public var mirrorShowLatency: Bool
    public var mirrorVolumeLevel: Float

    public init(
        receiveFolderPath: String? = nil,
        askEachTime: Bool = false,
        notificationsEnabled: Bool = true,
        clipboardSendEnabled: Bool = true,
        clipboardReceiveEnabled: Bool = true,
        clipboardHistoryCapacity: Int = ClipboardHistory.defaultCapacity,
        incomingCallsEnabled: Bool = true,
        mirrorQuality: Int = MirrorOptions.sharp,
        mirrorFPS: Int = 60,
        mirrorAudio: Bool = true,
        mirrorKeepOnTop: Bool = false,
        mirrorShowLatency: Bool = true,
        mirrorVolumeLevel: Float = 1.0
    ) {
        self.receiveFolderPath = receiveFolderPath
        self.askEachTime = askEachTime
        self.notificationsEnabled = notificationsEnabled
        self.clipboardSendEnabled = clipboardSendEnabled
        self.clipboardReceiveEnabled = clipboardReceiveEnabled
        self.clipboardHistoryCapacity = clipboardHistoryCapacity
        self.incomingCallsEnabled = incomingCallsEnabled
        self.mirrorQuality = mirrorQuality
        self.mirrorFPS = mirrorFPS
        self.mirrorAudio = mirrorAudio
        self.mirrorKeepOnTop = mirrorKeepOnTop
        self.mirrorShowLatency = mirrorShowLatency
        self.mirrorVolumeLevel = mirrorVolumeLevel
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
