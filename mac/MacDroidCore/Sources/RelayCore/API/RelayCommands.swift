import Foundation
import MacDroidCore

public enum RelayError: Error, Equatable, Sendable, LocalizedError {
    case deviceNotFound(String)
    case noTargetDevices
    case transportUnavailable(String)
    case invalidInput(String)
    case unsupportedCapability(deviceId: String, capability: DeviceCapability)

    public var errorDescription: String? {
        switch self {
        case .deviceNotFound(let id):
            return "No paired device matching '\(id)'."
        case .noTargetDevices:
            return "No target devices resolved for command."
        case .transportUnavailable(let detail):
            return "Transport unavailable: \(detail)"
        case .invalidInput(let detail):
            return "Invalid input: \(detail)"
        case .unsupportedCapability(let deviceId, let capability):
            return "Device '\(deviceId)' does not support '\(capability.rawValue)'."
        }
    }
}

/// Inbound Layer 1 commands exposed uniformly to Archipelago SDUI/Dock/Live Events, CLI, Finder, and Raycast.
public enum RelayCommand: Codable, Equatable, Sendable {
    case openPairingWindow
    case closePairingWindow
    case listDevices
    case setDefaultDevice(deviceId: String)
    case renameDevice(deviceId: String, alias: String?)
    case updateDevicePolicy(deviceId: String, policy: DevicePolicy)
    case forgetDevice(deviceId: String)

    case sendFiles(target: DeviceTarget, paths: [String])
    case listTransfers(target: DeviceTarget)
    case cancelTransfer(deviceId: String, transferId: String)
    case retryTransfer(deviceId: String, transferId: String)

    case listNotifications(target: DeviceTarget)
    case replyNotification(deviceId: String, key: String, text: String)
    case triggerNotificationAction(deviceId: String, key: String, actionIndex: Int)
    case dismissNotification(deviceId: String, key: String)
    case muteNotificationApp(deviceId: String, packageName: String, muted: Bool)

    case sendClipboardText(target: DeviceTarget, text: String)
    case listClipboardHistory(target: DeviceTarget)
    case clearClipboardHistory(target: DeviceTarget)

    case listCalls(target: DeviceTarget)
    case callAction(deviceId: String, callId: String, action: CallActionKind)
    case dial(target: DeviceTarget, number: String)

    case ring(target: DeviceTarget, start: Bool)
    case mediaCommand(target: DeviceTarget, command: MediaCommandKind, positionMs: Int64?)
    case openLink(target: DeviceTarget, url: String)

    case startMirror(deviceId: String, maxSize: Int, fps: Int, audio: Bool)
    case stopMirror(deviceId: String)
    case listPhotoAlbums(deviceId: String)
    case queryPhotos(deviceId: String, albumId: String, kind: PhotoKindFilter)
}

/// Typed Layer 1 response returned by `RelayEngine.execute(_:)`.
public enum RelayCommandResult: Equatable, Sendable {
    case ok
    case pairingOpened(code: String, expiresAt: Date)
    case devices([DeviceSnapshot])
    case device(DeviceSnapshot)
    case queuedTransfers([String: [String]])
    case transfers([String: TransferSnapshot])
    case notifications([String: PhoneNotificationsState])
    case clipboard([String: ClipboardState])
    case calls([String: CallsState])
    case dialResults([String: DialResult])
    case linkResults([String: LinkSendResult])
    case mirrorStarted(deviceId: String, started: Bool)
    case photos(deviceId: String, state: PhotosState)
}
