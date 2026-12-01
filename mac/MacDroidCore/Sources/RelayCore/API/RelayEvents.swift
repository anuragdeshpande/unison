import Foundation
import MacDroidCore

/// Outbound device-tagged event emitted from Layer 2 (`DeviceEntity` / `DeviceRegistry`) to Layer 1 consumers.
public struct RelayEvent: Equatable, Sendable, Identifiable {
    public let id: UUID
    public let deviceId: String
    public let deviceName: String
    public let platform: DevicePlatform
    public let timestamp: Date
    public let kind: RelayEventKind

    public init(
        id: UUID = UUID(),
        deviceId: String,
        deviceName: String,
        platform: DevicePlatform,
        timestamp: Date = Date(),
        kind: RelayEventKind
    ) {
        self.id = id
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.platform = platform
        self.timestamp = timestamp
        self.kind = kind
    }
}

public enum RelayEventKind: Equatable, Sendable {
    case pairingWindowOpened(PairingWindow)
    case pairingWindowClosed
    case devicePaired(DeviceRecord)
    case deviceForgotten
    case connectionChanged(connected: Bool, capabilities: Set<DeviceCapability>)
    case batteryUpdated(level: Int, charging: Bool)
    case notificationShow(NotificationPosted, banner: Bool)
    case notificationRemoved(keys: [String])
    case notificationProblem(String)
    case transferReceived(TransferRecord)
    case transferFailed(TransferRecord)
    case clipboardReceived(ClipboardItem)
    case callStateChanged(CallsState)
    case ringStateChanged(ringing: Bool)
    case mediaStateChanged(MediaState)
    case linkOpened(URL)
    case mirrorStateChanged(MirrorState)
    case photoThumbnailReady(photoId: String, url: URL)
    case cameraCaptureUpdated(RelayCaptureSession)
    case wallpaperUpdated(WallpaperUpdated, imagePath: String?)
    case sftpStatusUpdated(SftpStatus)
    case webcamStateUpdated(WebcamState)
    case adbStatusUpdated(AdbStatus)
    case error(String)
}
