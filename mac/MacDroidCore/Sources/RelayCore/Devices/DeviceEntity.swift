import Foundation
import MacDroidCore

/// Default receive-location provider resolving the configured folder (or isolated device inbox).
public struct PolicyReceiveLocationProvider: ReceiveLocationProvider {
    private let resolveFolder: @Sendable () async -> URL

    public init(resolveFolder: @escaping @Sendable () async -> URL) {
        self.resolveFolder = resolveFolder
    }

    public func saveLocation(for offer: IncomingOffer) async -> SaveLocation? {
        let folder = await resolveFolder()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return .folder(folder)
    }
}

/// Isolated per-phone actor (Layer 2) owning independent session, transfer, notification,
/// call, clipboard, photo, mirror, and extras engines for a single paired device.
public actor DeviceEntity {
    public nonisolated let id: String
    public private(set) var record: DeviceRecord
    public nonisolated let hub: ConnectionHub
    public let stateDirectory: URL

    public let transfers: TransferManager
    public let notifications: PhoneNotifications
    public let calls: CallCenter
    public let clipboard: ClipboardSync
    public let photos: PhotosClient
    public let mirror: MirrorSession
    public let extras: PhoneExtras
    public let extensions: RelayPhoneBridgeClient

    private let onEvent: @Sendable (RelayEvent) -> Void
    private let onStateChange: @Sendable () -> Void
    private var observationTasks: [Task<Void, Never>] = []
    private var attached = false
    private var lastBattery: (Int?, Bool?) = (nil, nil)
    private var lastConnected = false
    private var lastCapabilities: Set<DeviceCapability> = []

    public init(
        record: DeviceRecord,
        macName: String,
        appVersion: String,
        stateRoot: URL,
        sourceAccess: any SourceAccess = PlainSourceAccess(),
        receiveLocationProvider: (any ReceiveLocationProvider)? = nil,
        applyClipboard: @escaping @Sendable (ClipboardContent) async -> Int = { _ in 0 },
        onEvent: @escaping @Sendable (RelayEvent) -> Void,
        onStateChange: @escaping @Sendable () -> Void
    ) {
        self.id = record.id
        self.record = record
        let deviceDir = stateRoot
            .appending(path: "devices", directoryHint: .isDirectory)
            .appending(path: Self.safeDirectoryName(record.id), directoryHint: .isDirectory)
        self.stateDirectory = deviceDir
        try? FileManager.default.createDirectory(at: deviceDir, withIntermediateDirectories: true)

        let hub = ConnectionHub(macName: macName, appVersion: appVersion)
        self.hub = hub
        self.onEvent = onEvent
        self.onStateChange = onStateChange

        let sendClosure: @Sendable (Message) async throws -> Void = { message in
            try await hub.send(message)
        }

        let defaultDownloads = deviceDir.appending(path: "ReceivedFiles", directoryHint: .isDirectory)
        let customPath = record.policy.receiveFolderPath
        let location = receiveLocationProvider ?? PolicyReceiveLocationProvider {
            if let customPath, !customPath.isEmpty {
                return URL(fileURLWithPath: customPath, isDirectory: true)
            }
            return defaultDownloads
        }

        let transfersDir = deviceDir.appending(path: "Transfers", directoryHint: .isDirectory)
        let clipboardDir = deviceDir.appending(path: "Clipboard", directoryHint: .isDirectory)
        let photoCacheDir = deviceDir.appending(path: "PhotoCache", directoryHint: .isDirectory)
        let notifIconsDir = deviceDir.appending(path: "NotificationIcons", directoryHint: .isDirectory)
        let callAvatarsDir = deviceDir.appending(path: "CallAvatars", directoryHint: .isDirectory)
        let artIconsDir = deviceDir.appending(path: "MediaArt", directoryHint: .isDirectory)
        let photoThumbsDir = deviceDir.appending(path: "PhotoThumbs", directoryHint: .isDirectory)

        let transferManager = TransferManager(
            stateDirectory: transfersDir,
            location: location,
            sourceAccess: sourceAccess,
            clipboardDirectory: clipboardDir,
            photoCacheDirectory: photoCacheDir,
            photoSaveFolder: {
                if let customPath, !customPath.isEmpty {
                    return URL(fileURLWithPath: customPath, isDirectory: true)
                }
                return defaultDownloads
            },
            send: sendClosure
        )
        self.transfers = transferManager

        self.notifications = PhoneNotifications(
            icons: IconCache(directory: notifIconsDir),
            enabled: record.policy.notificationsEnabled,
            send: sendClosure
        )

        self.calls = CallCenter(
            avatars: IconCache(directory: callAvatarsDir),
            send: sendClosure,
            showIncoming: record.policy.incomingCallsEnabled
        )

        let clipboardHistory = ClipboardHistory(
            directory: clipboardDir,
            capacity: record.policy.clipboardHistoryCapacity
        )
        self.clipboard = ClipboardSync(
            history: clipboardHistory,
            sendToPhone: record.policy.clipboardSendEnabled,
            receiveFromPhone: record.policy.clipboardReceiveEnabled,
            send: sendClosure,
            sendImage: { url in await transferManager.sendClipboardImage(url) },
            apply: applyClipboard,
            cancelImages: { await transferManager.cancelClipboardTransfers() }
        )

        self.photos = PhotosClient(
            thumbnails: ThumbnailCache(directory: photoThumbsDir),
            transfers: .manager(transferManager),
            send: sendClosure
        )

        self.mirror = MirrorSession(send: sendClosure)
        self.extras = PhoneExtras(art: IconCache(directory: artIconsDir), send: sendClosure)
        let bridgeEmit: @Sendable (RelayEventKind) -> Void = { kind in
            onEvent(
                RelayEvent(
                    deviceId: record.id,
                    deviceName: record.displayName,
                    platform: record.platform,
                    kind: kind
                )
            )
        }
        self.extensions = RelayPhoneBridgeClient(
            deviceId: record.id,
            stateDirectory: deviceDir,
            transfers: transferManager,
            send: sendClosure,
            onExtensionEvent: bridgeEmit,
            onStateChange: onStateChange
        )
    }

    public func start() async {
        guard !attached else { return }
        attached = true
        await transfers.attach(to: hub)
        await notifications.attach(to: hub)
        await calls.attach(to: hub)
        await clipboard.attach(to: hub)
        await photos.attach(to: hub)
        await mirror.attach(to: hub)
        await extras.attach(to: hub)
        await extensions.attach(to: hub)
        startBridgingStreams()
    }

    public func updateRecord(_ updated: DeviceRecord) async {
        let policyChanged = updated.policy != record.policy
        record = updated
        if policyChanged {
            await applyPolicy(updated.policy)
        }
        onStateChange()
    }

    public func applyPolicy(_ policy: DevicePolicy) async {
        record.policy = policy
        await notifications.setEnabled(policy.notificationsEnabled)
        await clipboard.setSendToPhone(policy.clipboardSendEnabled)
        await clipboard.setReceiveFromPhone(policy.clipboardReceiveEnabled)
        await clipboard.setCapacity(policy.clipboardHistoryCapacity)
        await calls.setShowIncoming(policy.incomingCallsEnabled)
    }

    public func snapshot(isDefault: Bool) async -> DeviceSnapshot {
        let hubStatus = await hub.status
        let transferSnap = await transfers.snapshot
        let notifState = await notifications.state
        let callState = await calls.state
        let mirrorState = await mirror.state
        let extrasState = await extras.state

        let connected: Bool
        let battery: Int?
        let charging: Bool?
        let capabilities: Set<DeviceCapability>

        switch hubStatus {
        case .disconnected:
            connected = false
            battery = nil
            charging = nil
            capabilities = []
        case .connected(let peer):
            connected = true
            battery = peer.battery
            charging = peer.charging
            capabilities = DeviceCapability.fromProtocolFeatures(peer.features)
        }

        return DeviceSnapshot(
            id: record.id,
            fingerprint: record.fingerprint,
            name: record.name,
            alias: record.alias,
            displayName: record.displayName,
            model: record.model,
            platform: record.platform,
            isDefault: isDefault,
            connected: connected,
            battery: battery,
            charging: charging,
            capabilities: capabilities,
            activeTransferCount: transferSnap.active.count,
            unreadNotificationCount: notifState.count,
            hasActiveCall: !callState.calls.isEmpty,
            isMirroring: mirrorState.isActive,
            isRinging: extrasState.ringing,
            lastSeenAt: record.lastSeenAt
        )
    }

    public func supports(_ capability: DeviceCapability) async -> Bool {
        guard case .connected(let peer) = await hub.status else { return false }
        return DeviceCapability.fromProtocolFeatures(peer.features).contains(capability)
    }

    public func disconnect() async {
        await hub.disconnect()
    }

    public func shutdown() async {
        for task in observationTasks {
            task.cancel()
        }
        observationTasks.removeAll()
        await extensions.shutdown()
        await hub.disconnect()
    }

    private func startBridgingStreams() {
        let statusStream = hub.statusUpdates
        observationTasks.append(Task { [weak self] in
            for await status in statusStream {
                await self?.handleHubStatus(status)
            }
        })

        let notifEvents = notifications.events
        observationTasks.append(Task { [weak self] in
            for await event in notifEvents {
                await self?.handleNotificationEvent(event)
            }
        })

        let transferEvents = transfers.events
        observationTasks.append(Task { [weak self] in
            for await event in transferEvents {
                await self?.handleTransferEvent(event)
            }
        })

        let clipboardEvents = clipboard.events
        observationTasks.append(Task { [weak self] in
            for await event in clipboardEvents {
                if case .receivedFromPhone(let item) = event {
                    await self?.emit(.clipboardReceived(item))
                }
            }
        })

        let callStates = calls.states
        observationTasks.append(Task { [weak self] in
            for await state in callStates {
                await self?.emit(.callStateChanged(state))
            }
        })

        let extrasEvents = extras.events
        observationTasks.append(Task { [weak self] in
            for await event in extrasEvents {
                if case .openLink(let url) = event {
                    await self?.emit(.linkOpened(url))
                }
            }
        })

        let extrasStates = extras.states
        observationTasks.append(Task { [weak self] in
            var previousRinging = false
            var previousMedia = MediaState.idle
            for await state in extrasStates {
                if state.ringing != previousRinging {
                    previousRinging = state.ringing
                    await self?.emit(.ringStateChanged(ringing: state.ringing))
                }
                if state.media != previousMedia {
                    previousMedia = state.media
                    await self?.emit(.mediaStateChanged(state.media))
                }
            }
        })

        let mirrorStates = mirror.states
        observationTasks.append(Task { [weak self] in
            for await state in mirrorStates {
                await self?.emit(.mirrorStateChanged(state))
            }
        })
    }

    private func handleHubStatus(_ status: ConnectionStatus) {
        switch status {
        case .disconnected:
            if lastConnected {
                lastConnected = false
                lastCapabilities = []
                lastBattery = (nil, nil)
                emit(.connectionChanged(connected: false, capabilities: []))
            }
        case .connected(let peer):
            let caps = DeviceCapability.fromProtocolFeatures(peer.features)
            record.lastSeenAt = Date()
            if !lastConnected || caps != lastCapabilities {
                lastConnected = true
                lastCapabilities = caps
                emit(.connectionChanged(connected: true, capabilities: caps))
            }
            if let battery = peer.battery,
               (battery != lastBattery.0 || peer.charging != lastBattery.1) {
                lastBattery = (battery, peer.charging)
                emit(.batteryUpdated(level: battery, charging: peer.charging ?? false))
            }
        }
        onStateChange()
    }

    private func handleNotificationEvent(_ event: PhoneNotificationEvent) {
        switch event {
        case .show(let posted, let banner):
            emit(.notificationShow(posted, banner: banner))
        case .remove(let keys):
            emit(.notificationRemoved(keys: keys))
        case .problem(let message):
            emit(.notificationProblem(message))
        }
        onStateChange()
    }

    private func handleTransferEvent(_ event: TransferEvent) async {
        switch event {
        case .received(let record):
            emit(.transferReceived(record))
        case .clipboardImageReceived(let url):
            await clipboard.imageReceived(url)
        case .photoReceived(let transferId, let url):
            await photos.transferFinished(transferId: transferId, url: url)
        case .photoFailed(let transferId):
            await photos.transferFailed(transferId: transferId)
        }
        onStateChange()
    }

    public func resolveAppIcon(
        packageName: String? = nil,
        iconHash: String? = nil,
        includeDataURL: Bool = false
    ) async -> RelayAppIconSnapshot? {
        var resolvedHash: String?
        var resolvedURL: URL?
        if let iconHash, !iconHash.isEmpty, let url = await notifications.iconURL(forHash: iconHash) {
            resolvedHash = iconHash
            resolvedURL = url
        } else if let packageName, !packageName.isEmpty,
                  let hash = await notifications.iconHash(forPackage: packageName),
                  let url = await notifications.iconURL(forHash: hash) {
            resolvedHash = hash
            resolvedURL = url
        }
        guard let resolvedHash, let resolvedURL else { return nil }

        let state = await notifications.state
        let appName = packageName.flatMap { pkg in
            state.apps.first(where: { $0.packageName == pkg })?.appName
                ?? state.groups.first(where: { $0.packageName == pkg })?.appName
        }

        return RelayAppIconSnapshot(
            deviceId: id,
            packageName: packageName,
            appName: appName,
            iconHash: resolvedHash,
            filePath: resolvedURL.path(percentEncoded: false),
            dataURL: includeDataURL ? RelayAppIconSnapshot.loadDataURL(from: resolvedURL) : nil
        )
    }

    public func listAppIcons(includeDataURL: Bool = false) async -> [RelayAppIconSnapshot] {
        let entries = await notifications.cachedAppIcons()
        return entries.map { entry in
            RelayAppIconSnapshot(
                deviceId: id,
                packageName: entry.packageName,
                appName: entry.appName,
                iconHash: entry.iconHash,
                filePath: entry.url.path(percentEncoded: false),
                dataURL: includeDataURL ? RelayAppIconSnapshot.loadDataURL(from: entry.url) : nil
            )
        }
    }

    private func emit(_ kind: RelayEventKind) {
        onEvent(
            RelayEvent(
                deviceId: record.id,
                deviceName: record.displayName,
                platform: record.platform,
                kind: kind
            )
        )
    }

    private static func safeDirectoryName(_ id: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        return id.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }.map(String.init).joined()
    }
}
