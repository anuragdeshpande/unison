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

/// Pairing code, formatted manual entry, invite URI, and headless PNG data URL returned by `openPairingWindow`.
public struct PairingWindowInfo: Codable, Equatable, Sendable {
    public let code: String
    public let displayCode: String
    public let expiresAt: Date
    public let inviteURI: String?
    public let qrDataURL: String?
    public let fingerprint: String
    public let formattedFingerprint: String

    public init(
        code: String,
        displayCode: String,
        expiresAt: Date,
        inviteURI: String?,
        qrDataURL: String?,
        fingerprint: String,
        formattedFingerprint: String
    ) {
        self.code = code
        self.displayCode = displayCode
        self.expiresAt = expiresAt
        self.inviteURI = inviteURI
        self.qrDataURL = qrDataURL
        self.fingerprint = fingerprint
        self.formattedFingerprint = formattedFingerprint
    }
}

/// Host identity, network endpoints, and active pairing summary exposed by `getHostStatus`.
public struct HostStatusSnapshot: Codable, Equatable, Sendable {
    public let macName: String
    public let fingerprint: String
    public let formattedFingerprint: String
    public let endpoints: [TransportEndpointInfo]
    public let activePairing: PairingWindowInfo?

    public init(
        macName: String,
        fingerprint: String,
        formattedFingerprint: String,
        endpoints: [TransportEndpointInfo],
        activePairing: PairingWindowInfo?
    ) {
        self.macName = macName
        self.fingerprint = fingerprint
        self.formattedFingerprint = formattedFingerprint
        self.endpoints = endpoints
        self.activePairing = activePairing
    }
}

/// Remote control input actions supported during an active screen mirroring session.
public enum MirrorInputCommand: Codable, Equatable, Sendable {
    case pointer(action: PointerAction, x: Double, y: Double, t: Int64)
    case scroll(x: Double, y: Double, dx: Double, dy: Double)
    case key(InputKeyName)
    case text(String)
    case requestKeyframe
}

/// Inbound Layer 1 commands exposed uniformly to Archipelago SDUI/Dock/Live Events, CLI, Finder, and Raycast.
public enum RelayCommand: Codable, Equatable, Sendable {
    case getHostStatus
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
    case getAppIcon(deviceId: String, packageName: String?, iconHash: String?, includeDataURL: Bool)
    case listAppIcons(deviceId: String)
    case replyNotification(deviceId: String, key: String, text: String)
    case triggerNotificationAction(deviceId: String, key: String, actionIndex: Int)
    case dismissNotification(deviceId: String, key: String)
    case clearAllNotifications(target: DeviceTarget)
    case muteNotificationApp(deviceId: String, packageName: String, muted: Bool)

    case sendClipboardText(target: DeviceTarget, text: String)
    case sendClipboardImage(target: DeviceTarget, path: String)
    case listClipboardHistory(target: DeviceTarget)
    case copyClipboardItem(deviceId: String, itemId: String)
    case resendClipboardItem(deviceId: String, itemId: String)
    case clearClipboardHistory(target: DeviceTarget)

    case listCalls(target: DeviceTarget)
    case callAction(deviceId: String, callId: String, action: CallActionKind)
    case dial(target: DeviceTarget, number: String)
    case clearCallNotice(deviceId: String)

    case getExtrasState(target: DeviceTarget)
    case ring(target: DeviceTarget, start: Bool)
    case mediaCommand(target: DeviceTarget, command: MediaCommandKind, positionMs: Int64?)
    case openLink(target: DeviceTarget, url: String)

    case getMirrorState(deviceId: String)
    case startMirror(deviceId: String, maxSize: Int, fps: Int, audio: Bool)
    case stopMirror(deviceId: String)
    case sendMirrorInput(deviceId: String, input: MirrorInputCommand)

    case listPhotoAlbums(deviceId: String)
    case queryPhotos(deviceId: String, albumId: String, kind: PhotoKindFilter)
    case loadMorePhotos(deviceId: String)
    case requestPhotoThumbnails(deviceId: String, ids: [String])
    case fetchPhoto(deviceId: String, photoId: String, toCache: Bool)

    case capturePhoto(target: DeviceTarget, destinationFolder: String, lens: CameraLens?)
    case cancelPhotoCapture(deviceId: String, requestId: String)
    case getExtensionsState(target: DeviceTarget)
    case getWallpaper(target: DeviceTarget)
    case setSftpEnabled(target: DeviceTarget, enable: Bool)
    case startWebcam(deviceId: String, lens: CameraLens?, width: Int, height: Int, fps: Int)
    case stopWebcam(deviceId: String)
    case configureWebcam(deviceId: String, lens: CameraLens?, torch: Bool?)
    case refreshAdb(target: DeviceTarget)
    case openAdbSetup(target: DeviceTarget)
    case pairAdb(deviceId: String, ip: String?, pairingPort: Int?, code: String?, connectPort: Int?)
    case setMacSharedFolders(folders: [MacSharedFolder])
}

/// Typed Layer 1 response returned by `RelayEngine.execute(_:)`.
public enum RelayCommandResult: Equatable, Sendable {
    case ok
    case hostStatus(HostStatusSnapshot)
    case pairingOpened(PairingWindowInfo)
    case devices([DeviceSnapshot])
    case device(DeviceSnapshot)
    case queuedTransfers([String: [String]])
    case transfers([String: TransferSnapshot])
    case notifications([String: PhoneNotificationsState])
    case appIcon(RelayAppIconSnapshot?)
    case appIcons(deviceId: String, icons: [RelayAppIconSnapshot])
    case clipboard([String: ClipboardState])
    case clipboardImageSent([String: Bool])
    case calls([String: CallsState])
    case dialResults([String: DialResult])
    case extras([String: PhoneExtrasState])
    case linkResults([String: LinkSendResult])
    case mirrorState(deviceId: String, state: MirrorState)
    case mirrorStarted(deviceId: String, started: Bool)
    case mirrorInputSent(Bool)
    case photos(deviceId: String, state: PhotosState)
    case photoFile(deviceId: String, photoId: String, path: String)
    case extensionsState([String: DeviceExtensionsSnapshot])
    case captureStarted([String: RelayCaptureSession])
    case message(String)
}
