import Foundation
import MacDroidCore

/// Persisted loopback discovery descriptor (`<stateRoot>/control.json`, mode `0600`).
public struct ControlEndpointRecord: Codable, Equatable, Sendable {
    public let host: String
    public let port: Int
    public let token: String
    public let pid: Int32
    public let startedAt: Date

    public init(host: String, port: Int, token: String, pid: Int32, startedAt: Date = Date()) {
        self.host = host
        self.port = port
        self.token = token
        self.pid = pid
        self.startedAt = startedAt
    }

    public static func fileURL(in stateDirectory: URL) -> URL {
        stateDirectory.appending(path: "control.json")
    }

    public static func load(from stateDirectory: URL) -> ControlEndpointRecord? {
        let url = fileURL(in: stateDirectory)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(ControlEndpointRecord.self, from: data)
    }

    public func save(to stateDirectory: URL) throws {
        try FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
        let url = Self.fileURL(in: stateDirectory)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        try data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path(percentEncoded: false))
    }

    public static func remove(from stateDirectory: URL) {
        try? FileManager.default.removeItem(at: fileURL(in: stateDirectory))
    }
}

public struct RelayControlRequest: Codable, Equatable, Sendable {
    public let command: RelayCommand
    public init(command: RelayCommand) { self.command = command }
}

public struct RelayControlHealth: Codable, Equatable, Sendable {
    public let ok: Bool
    public let version: String
    public init(ok: Bool, version: String) {
        self.ok = ok
        self.version = version
    }
}

public struct RelayEventSummary: Codable, Equatable, Sendable {
    public let id: String
    public let deviceId: String
    public let deviceName: String
    public let platform: DevicePlatform
    public let timestamp: Date
    public let kind: String
    public let detail: String

    public static func from(_ event: RelayEvent) -> RelayEventSummary {
        let (kindName, detail): (String, String) = switch event.kind {
        case .pairingWindowOpened(let w): ("pairingWindowOpened", w.code)
        case .pairingWindowClosed: ("pairingWindowClosed", "")
        case .devicePaired(let d): ("devicePaired", d.name)
        case .deviceForgotten: ("deviceForgotten", "")
        case .connectionChanged(let connected, _): ("connectionChanged", connected ? "connected" : "disconnected")
        case .batteryUpdated(let level, let charging): ("batteryUpdated", "\(level)% charging=\(charging)")
        case .notificationShow(let posted, let banner): ("notificationShow", "\(posted.appName): \(posted.title) (banner=\(banner))")
        case .notificationRemoved(let keys): ("notificationRemoved", keys.joined(separator: ","))
        case .notificationProblem(let msg): ("notificationProblem", msg)
        case .transferReceived(let rec): ("transferReceived", rec.name)
        case .transferFailed(let rec): ("transferFailed", rec.name)
        case .clipboardReceived(let item): ("clipboardReceived", item.kind.rawValue)
        case .callStateChanged(let state): ("callStateChanged", "calls=\(state.calls.count)")
        case .ringStateChanged(let ringing): ("ringStateChanged", ringing ? "ringing" : "stopped")
        case .mediaStateChanged(let media): ("mediaStateChanged", media.title ?? (media.active ? "active" : "idle"))
        case .linkOpened(let url): ("linkOpened", url.absoluteString)
        case .mirrorStateChanged(let state): ("mirrorStateChanged", "\(state.phase)")
        case .photoThumbnailReady(let photoId, _): ("photoThumbnailReady", photoId)
        case .cameraCaptureUpdated(let session): ("cameraCaptureUpdated", "\(session.requestId): \(session.state.rawValue)")
        case .wallpaperUpdated(let wp, _): ("wallpaperUpdated", "\(wp.width)x\(wp.height) \(wp.primaryHex)")
        case .sftpStatusUpdated(let sftp): ("sftpStatusUpdated", sftp.enabled ? "\(sftp.host):\(sftp.port)" : "disabled")
        case .webcamStateUpdated(let cam): ("webcamStateUpdated", cam.active ? "active" : "stopped")
        case .adbStatusUpdated(let adb): ("adbStatusUpdated", adb.wirelessDebugEnabled ? "enabled" : "disabled")
        case .error(let msg): ("error", msg)
        }
        return RelayEventSummary(
            id: event.id.uuidString.lowercased(),
            deviceId: event.deviceId,
            deviceName: event.deviceName,
            platform: event.platform,
            timestamp: event.timestamp,
            kind: kindName,
            detail: detail
        )
    }
}

public struct TransferSummaryDTO: Codable, Equatable, Sendable {
    public let active: [TransferRecord]
    public let history: [TransferRecord]
}

public struct NotificationItemDTO: Codable, Equatable, Sendable {
    public let key: String
    public let packageName: String
    public let appName: String
    public let title: String
    public let text: String
    public let canReply: Bool
    public let actionsCount: Int
}

public struct NotificationSummaryDTO: Codable, Equatable, Sendable {
    public let connected: Bool
    public let count: Int
    public let items: [NotificationItemDTO]
    public let apps: [PhoneApp]
}

public struct ClipboardSummaryDTO: Codable, Equatable, Sendable {
    public let connected: Bool
    public let sendToPhone: Bool
    public let receiveFromPhone: Bool
    public let capacity: Int
    public let items: [ClipboardItem]
    public let note: String?
}

public struct CallItemDTO: Codable, Equatable, Sendable {
    public let callId: String
    public let name: String?
    public let number: String?
    public let phase: String
}

public struct CallSummaryDTO: Codable, Equatable, Sendable {
    public let connected: Bool
    public let supported: Bool
    public let calls: [CallItemDTO]
    public let notice: String?
}

public struct ExtrasSummaryDTO: Codable, Equatable, Sendable {
    public let connected: Bool
    public let ringing: Bool
    public let supportsRing: Bool
    public let supportsLinks: Bool
    public let supportsMedia: Bool
    public let media: MediaState
}

public struct MirrorSummaryDTO: Codable, Equatable, Sendable {
    public let connected: Bool
    public let supported: Bool
    public let isActive: Bool
    public let controlAvailable: Bool
    public let phase: String
    public let sessionId: String?
}

public struct PhotosSummaryDTO: Codable, Equatable, Sendable {
    public let connected: Bool
    public let supported: Bool
    public let albumId: String
    public let kind: PhotoKindFilter
    public let albums: [PhotoAlbum]
    public let items: [PhotoItem]
    public let hasMore: Bool
}

public enum RelayControlResultPayload: Codable, Equatable, Sendable {
    case ok
    case hostStatus(HostStatusSnapshot)
    case pairingOpened(PairingWindowInfo)
    case devices([DeviceSnapshot])
    case device(DeviceSnapshot)
    case queuedTransfers([String: [String]])
    case transfers([String: TransferSummaryDTO])
    case notifications([String: NotificationSummaryDTO])
    case appIcon(RelayAppIconSnapshot?)
    case appIcons(deviceId: String, icons: [RelayAppIconSnapshot])
    case clipboard([String: ClipboardSummaryDTO])
    case clipboardImageSent([String: Bool])
    case calls([String: CallSummaryDTO])
    case dialResults([String: String])
    case extras([String: ExtrasSummaryDTO])
    case linkResults([String: String])
    case mirrorState(deviceId: String, state: MirrorSummaryDTO)
    case mirrorStarted(deviceId: String, started: Bool)
    case mirrorInputSent(Bool)
    case photos(deviceId: String, state: PhotosSummaryDTO)
    case photoFile(deviceId: String, photoId: String, path: String)
    case extensionsState([String: DeviceExtensionsSnapshot])
    case captureStarted([String: RelayCaptureSession])
    case message(String)

    public static func from(_ result: RelayCommandResult) -> RelayControlResultPayload {
        switch result {
        case .ok:
            return .ok
        case .hostStatus(let status):
            return .hostStatus(status)
        case .pairingOpened(let info):
            return .pairingOpened(info)
        case .devices(let list):
            return .devices(list)
        case .device(let item):
            return .device(item)
        case .queuedTransfers(let map):
            return .queuedTransfers(map)
        case .transfers(let map):
            return .transfers(map.mapValues { TransferSummaryDTO(active: $0.active, history: $0.history) })
        case .notifications(let map):
            return .notifications(map.mapValues { state in
                let items = state.groups.flatMap(\.entries).map { entry in
                    NotificationItemDTO(
                        key: entry.posted.key,
                        packageName: entry.posted.packageName,
                        appName: entry.posted.appName,
                        title: entry.posted.title,
                        text: entry.posted.text,
                        canReply: entry.posted.canReply,
                        actionsCount: entry.posted.actions.count
                    )
                }
                return NotificationSummaryDTO(connected: state.connected, count: state.count, items: items, apps: state.apps)
            })
        case .appIcon(let icon):
            return .appIcon(icon)
        case .appIcons(let deviceId, let icons):
            return .appIcons(deviceId: deviceId, icons: icons)
        case .clipboard(let map):
            return .clipboard(map.mapValues {
                ClipboardSummaryDTO(
                    connected: $0.connected,
                    sendToPhone: $0.sendToPhone,
                    receiveFromPhone: $0.receiveFromPhone,
                    capacity: $0.capacity,
                    items: $0.items,
                    note: $0.note
                )
            })
        case .clipboardImageSent(let map):
            return .clipboardImageSent(map)
        case .calls(let map):
            return .calls(map.mapValues { state in
                let callItems = state.calls.map {
                    CallItemDTO(callId: $0.callId, name: $0.name, number: $0.number, phase: "\($0.phase)")
                }
                return CallSummaryDTO(connected: state.connected, supported: state.supported, calls: callItems, notice: state.notice)
            })
        case .dialResults(let map):
            return .dialResults(map.mapValues { "\($0)" })
        case .extras(let map):
            return .extras(map.mapValues {
                ExtrasSummaryDTO(
                    connected: $0.connected,
                    ringing: $0.ringing,
                    supportsRing: $0.supportsRing,
                    supportsLinks: $0.supportsLinks,
                    supportsMedia: $0.supportsMedia,
                    media: $0.media
                )
            })
        case .linkResults(let map):
            return .linkResults(map.mapValues { "\($0)" })
        case .mirrorState(let deviceId, let state):
            return .mirrorState(deviceId: deviceId, state: MirrorSummaryDTO(
                connected: state.connected,
                supported: state.supported,
                isActive: state.isActive,
                controlAvailable: state.controlAvailable,
                phase: "\(state.phase)",
                sessionId: state.sessionId
            ))
        case .mirrorStarted(let deviceId, let started):
            return .mirrorStarted(deviceId: deviceId, started: started)
        case .mirrorInputSent(let sent):
            return .mirrorInputSent(sent)
        case .photos(let deviceId, let state):
            return .photos(deviceId: deviceId, state: PhotosSummaryDTO(
                connected: state.connected,
                supported: state.supported,
                albumId: state.albumId,
                kind: state.kind,
                albums: state.albums,
                items: state.items,
                hasMore: state.hasMore
            ))
        case .photoFile(let deviceId, let photoId, let path):
            return .photoFile(deviceId: deviceId, photoId: photoId, path: path)
        case .extensionsState(let map):
            return .extensionsState(map)
        case .captureStarted(let map):
            return .captureStarted(map)
        case .message(let text):
            return .message(text)
        }
    }
}

public struct RelayControlResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let result: RelayControlResultPayload?
    public let error: String?

    public init(ok: Bool, result: RelayControlResultPayload? = nil, error: String? = nil) {
        self.ok = ok
        self.result = result
        self.error = error
    }
}
