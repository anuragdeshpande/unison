import CryptoKit
import Foundation
import MacDroidCore
import RelayCore

extension RelayExtensionController {
    public func publishDockWidget(force: Bool = false) async throws {
        guard settingsStore.current.isEnabled else {
            lastPublishedDockSpecHash = nil
            try writer.sendEvent(method: "clear_dock_widget", payload: [String: Any]())
            didPublishDockFrameInCurrentEvent = true
            return
        }

        let persistent = settingsStore.current
        let devices = await engine.currentSnapshots()
        let targetId = resolvedTargetId(from: persistent, devices: devices)

        var activeExtras: PhoneExtrasState?
        var activeMirror: MirrorState?
        var notifications: [NotificationPosted] = []
        var notificationIconPaths: [String: String] = [:]
        var clipboardItems: [ClipboardItem] = []
        var recentTransfers: [TransferRecord] = []
        var callsState: CallsState?
        var photosCount = 0
        var photosLoading = false
        var photosAccessDenied = false
        var photosHasMore = false
        var photoTiles: [RelayDockPhotoTile] = []
        var extState: DeviceExtensionsSnapshot?
        var compositedMockupPath: String?

        if let targetId, let entity = await engine.registry.entity(id: targetId) {
            let record = await entity.record
            let mockup = DeviceMockupCatalog.resolve(
                model: record.model,
                platform: record.platform,
                repoBaseURL: persistent.mockupRepoBaseURL
            )
            DeviceMockupCatalog.prefetchInBackground(
                model: record.model,
                platform: record.platform,
                repoBaseURL: persistent.mockupRepoBaseURL,
                onDownloaded: { [weak self] in
                    Task { try? await self?.publishDockWidget() }
                }
            )
            activeExtras = await entity.extras.state
            activeMirror = await entity.mirror.state
            notifications = await entity.notifications.state.groups.flatMap(\.entries).map(\.posted)
            for posted in notifications {
                if let resolved = await entity.resolveAppIcon(packageName: posted.packageName, iconHash: posted.iconHash) {
                    notificationIconPaths[posted.key] = resolved.filePath
                }
            }
            clipboardItems = await entity.clipboard.state.items
            let transferSnap = await entity.transfers.snapshot
            var mergedById: [String: TransferRecord] = [:]
            for rec in recentScreenshotTransfers + transferSnap.active + transferSnap.history {
                mergedById[rec.id] = rec
            }
            recentTransfers = mergedById.values.sorted { $0.updatedAt > $1.updatedAt }
            callsState = await entity.calls.state
            extState = await entity.extensions.currentState

            compositedMockupPath = PhoneMockupCompositor.composite(
                deviceId: record.id,
                slug: mockup.slug,
                mockupLocalPath: mockup.localCachedPath,
                wallpaperImagePath: extState?.wallpaperImagePath,
                primaryHex: extState?.wallpaper?.primaryHex,
                secondaryHex: extState?.wallpaper?.secondaryHex
            )

            await ensurePhotoObservationStarted(for: entity)
            let photosSnap = await collectDockPhotoState(for: entity)
            photosCount = photosSnap.count
            photosLoading = photosSnap.loading
            photosAccessDenied = photosSnap.accessDenied
            photosHasMore = photosSnap.hasMore
            photoTiles = photosSnap.tiles
        }

        let spec = RelayDockWidgetBuilder.buildSpec(from: RelayDockWidgetSnapshot(
            isEnabled: persistent.isEnabled,
            devices: devices,
            selectedDeviceId: targetId,
            activeTab: activeDockTab,
            mockupRepoBaseURL: persistent.mockupRepoBaseURL,
            compositedMockupPath: compositedMockupPath,
            activeExtras: activeExtras,
            activeMirror: activeMirror,
            notifications: notifications,
            notificationIconPaths: notificationIconPaths,
            clipboardItems: clipboardItems,
            recentTransfers: recentTransfers,
            callsState: callsState,
            photosCount: photosCount,
            photosLoading: photosLoading,
            photosAccessDenied: photosAccessDenied,
            photosHasMore: photosHasMore,
            photoTiles: photoTiles,
            extensionsState: extState,
            activeFilesSubTab: activeFilesSubTab,
            sftpCurrentPath: sftpCurrentPath,
            sftpEntries: sftpEntries,
            sftpLoading: sftpLoading,
            sftpError: sftpError,
            sftpSearchQuery: sftpSearchQuery,
            sftpViewMode: sftpViewMode,
            sftpSortField: sftpSortField,
            sftpSortAscending: sftpSortAscending,
            sftpFoldersFirst: sftpFoldersFirst,
            macCurrentPath: macCurrentPath,
            macRootLabel: URL(fileURLWithPath: macCurrentPath).lastPathComponent,
            macCanGoBack: macCanGoBackComputed,
            macEntries: macEntries,
            macLoading: macLoading,
            macError: macError,
            statusMessage: dockStatusNotice
        ))
        if let encoded = try? JSONSerialization.data(withJSONObject: spec, options: [.sortedKeys]) {
            let digest = SHA256.hash(data: encoded).map { String(format: "%02x", $0) }.joined()
            if !force && digest == lastPublishedDockSpecHash {
                return
            }
            lastPublishedDockSpecHash = digest
        }
        try writer.sendEvent(method: "set_dock_widget", payload: spec)
        didPublishDockFrameInCurrentEvent = true
    }

    func refreshDockWidgetIfNeeded(for eventKind: RelayEventKind) {
        switch eventKind {
        case .devicePaired, .deviceForgotten, .connectionChanged,
             .batteryUpdated, .pairingWindowOpened, .pairingWindowClosed:
            Task {
                try? await self.publishSettingsPane()
                try? await self.publishDockWidget()
            }
        case .sftpStatusUpdated:
            Task {
                await self.refreshSftpDirectoryIfActive()
                try? await self.publishDockWidget()
            }
        case .mirrorStateChanged(let state):
            switch state.phase {
            case .idle, .starting, .streaming:
                dockStatusNotice = nil
            case .stopped(let reason):
                switch reason {
                case .user, .mac, .ended:
                    dockStatusNotice = nil
                case .declined:
                    dockStatusNotice = "Screen share declined on phone."
                case .consentTimeout:
                    dockStatusNotice = "Screen share permission timed out."
                case .noPermission:
                    dockStatusNotice = "Screen capture permission denied on phone."
                case .error:
                    dockStatusNotice = "Screen mirroring error occurred."
                case .disconnected:
                    dockStatusNotice = "Phone disconnected during mirroring."
                }
            }
            Task { try? await self.publishDockWidget(force: true) }
        case .transferReceived, .transferFailed, .cameraCaptureUpdated:
            Task { try? await self.publishDockWidget() }
        case .ringStateChanged, .mediaStateChanged,
             .wallpaperUpdated, .webcamStateUpdated,
             .adbStatusUpdated, .notificationShow, .notificationRemoved,
             .clipboardReceived, .callStateChanged:
            Task { try? await self.publishDockWidget() }
        default:
            break
        }
    }

    @discardableResult
    func handleDockValueChanged(actionId: String, value: Any?) async throws -> Bool {
        if actionId == "relay.dock.select_device" {
            if let id = (value as? String), !id.isEmpty {
                settingsStore.update { $0.selectedDeviceId = id }
                dockPhotoVisibleLimit = Self.initialPhotoBatchSize
                sftpCurrentPath = "/"
                sftpEntries = []
                sftpError = nil
                dockStatusNotice = nil
                try await publishDockWidget()
                try await publishSettingsPane()
                await refreshSftpDirectoryIfActive()
            }
            return true
        }
        if actionId == "relay.dock.tab" {
            if let raw = (value as? String), let tab = RelayDockTab(rawValue: raw) {
                activeDockTab = tab
                dockStatusNotice = nil
                try await publishDockWidget()
                if tab == .photos {
                    Task { await self.triggerPhotosWarmupForActiveDevice() }
                } else if tab == .files && activeFilesSubTab == .folders {
                    Task {
                        await self.refreshSftpDirectoryIfActive()
                        await self.refreshMacDirectoryIfActive()
                    }
                }
            }
            return true
        }
        if actionId == "relay.dock.files.subtab" {
            if let raw = (value as? String), let sub = RelayFilesSubTab(rawValue: raw) {
                activeFilesSubTab = sub
                dockStatusNotice = nil
                try await publishDockWidget()
                if sub == .folders {
                    Task {
                        await self.refreshSftpDirectoryIfActive()
                        await self.refreshMacDirectoryIfActive()
                    }
                }
            }
            return true
        }
        if actionId == "relay.dock.sftp.search" {
            sftpSearchQuery = (value as? String) ?? ""
            try await publishDockWidget()
            return true
        }
        if actionId == "relay.dock.sftp.sort" {
            if let raw = (value as? String), let field = RelayFilesSortField(rawValue: raw) {
                sftpSortField = field
                try await publishDockWidget()
            }
            return true
        }
        if actionId.hasPrefix("relay.dock.media.") && actionId.hasSuffix(".seek") {
            let trimmed = String(actionId.dropFirst("relay.dock.media.".count).dropLast(".seek".count))
            if !trimmed.isEmpty, let seconds = (value as? Double) ?? (value as? NSNumber)?.doubleValue {
                let ms = Int64(max(0, seconds) * 1000.0)
                _ = try? await engine.execute(.mediaCommand(target: .device(trimmed), command: .seek, positionMs: ms))
                try await publishDockWidget()
            }
            return true
        }
        return false
    }

    @discardableResult
    func handleDockButtonClicked(actionId: String) async throws -> Bool {
        if actionId.hasPrefix("relay.dock.mirror.focus.") {
            let deviceId = String(actionId.dropFirst("relay.dock.mirror.focus.".count))
            guard let entity = await engine.registry.entity(id: deviceId) else { return true }
            let policy = await entity.record.policy
            _ = await auxiliaryLauncher.open(.mirror(deviceId: deviceId, policy: policy))
            return true
        }

        if actionId.hasPrefix("relay.dock.mirror.") {
            let deviceId = String(actionId.dropFirst("relay.dock.mirror.".count))
            guard let entity = await engine.registry.entity(id: deviceId) else { return true }
            let mirrorState = await entity.mirror.state
            let record = await entity.record
            if mirrorState.isActive {
                _ = try? await engine.execute(.stopMirror(deviceId: deviceId))
                await auxiliaryLauncher.closeMirror(deviceId: deviceId)
                dockStatusNotice = nil
            } else {
                // Attach the video/audio sink and state observer before starting so SPS/PPS frames never race;
                // the floating window remains hidden until MirrorPhase transitions to .streaming.
                _ = await auxiliaryLauncher.open(.mirror(deviceId: deviceId, policy: record.policy))
                _ = try? await engine.execute(.startMirror(
                    deviceId: deviceId,
                    maxSize: record.policy.mirrorQuality,
                    fps: record.policy.mirrorFPS,
                    audio: record.policy.mirrorAudio
                ))
                dockStatusNotice = nil
            }
            try await publishDockWidget(force: true)
            return true
        }

        if actionId.hasPrefix("relay.dock.ring.") {
            let deviceId = String(actionId.dropFirst("relay.dock.ring.".count))
            guard let entity = await engine.registry.entity(id: deviceId) else { return true }
            let isRinging = await entity.extras.state.ringing
            _ = try? await engine.execute(.ring(target: .device(deviceId), start: !isRinging))
            dockStatusNotice = isRinging ? "Ring stopped." : "Ringing phone."
            try await publishDockWidget()
            return true
        }

        if actionId.hasPrefix("relay.dock.capture.") {
            let deviceId = String(actionId.dropFirst("relay.dock.capture.".count))
            let downloads = NSHomeDirectory() + "/Downloads"
            _ = try? await engine.execute(.capturePhoto(target: .device(deviceId), destinationFolder: downloads, lens: .back))
            dockStatusNotice = "Requested photo capture on phone."
            try await publishDockWidget()
            return true
        }

        if actionId.hasPrefix("relay.dock.screenshot.") {
            let deviceId = String(actionId.dropFirst("relay.dock.screenshot.".count))
            dockStatusNotice = "Capturing screenshot…"
            try await publishDockWidget(force: true)
            Task { await self.grabPhoneScreenshot(deviceId: deviceId) }
            return true
        }

        if actionId == "relay.dock.sftp.view_toggle" {
            sftpViewMode = (sftpViewMode == .list) ? .grid : .list
            try await publishDockWidget()
            return true
        }

        if actionId == "relay.dock.sftp.sort_dir" {
            sftpSortAscending.toggle()
            try await publishDockWidget()
            return true
        }

        if actionId == "relay.dock.sftp.folders_first" {
            sftpFoldersFirst.toggle()
            try await publishDockWidget()
            return true
        }

        if actionId.hasPrefix("relay.dock.sftp.") {
            let rest = String(actionId.dropFirst("relay.dock.sftp.".count))
            let parts = rest.split(separator: ".", maxSplits: 2).map(String.init)
            guard parts.count >= 2 else { return true }
            let verb = parts[0]
            let deviceId = parts[1]
            switch verb {
            case "on", "off":
                let enable = (verb == "on")
                _ = try? await engine.execute(.setSftpEnabled(target: .device(deviceId), enable: enable))
                if !enable {
                    sftpEntries = []
                    sftpCurrentPath = "/"
                    sftpError = nil
                }
                dockStatusNotice = enable ? "Requested phone SFTP start." : "Requested phone SFTP stop."
                try await publishDockWidget()
            case "refresh":
                await loadSftpDirectory(deviceId: deviceId, path: sftpCurrentPath)
            case "up":
                let parent = RelaySftpClient.parentRemotePath(sftpCurrentPath)
                await loadSftpDirectory(deviceId: deviceId, path: parent)
            case "cd":
                if parts.count == 3, let targetPath = RelayDockWidgetBuilder.decodeSftpActionPath(parts[2]) {
                    await loadSftpDirectory(deviceId: deviceId, path: targetPath)
                }
            case "get":
                if parts.count == 3, let targetPath = RelayDockWidgetBuilder.decodeSftpActionPath(parts[2]) {
                    await pullSftpFile(deviceId: deviceId, remotePath: targetPath)
                }
            case "copy":
                if parts.count == 3, let targetPath = RelayDockWidgetBuilder.decodeSftpActionPath(parts[2]) {
                    await transferSftpFileToMac(deviceId: deviceId, remotePath: targetPath, move: false)
                }
            case "move":
                if parts.count == 3, let targetPath = RelayDockWidgetBuilder.decodeSftpActionPath(parts[2]) {
                    await transferSftpFileToMac(deviceId: deviceId, remotePath: targetPath, move: true)
                }
            default:
                break
            }
            return true
        }

        if actionId == "relay.dock.macfile.refresh" {
            await loadMacDirectory(path: macCurrentPath)
            return true
        }
        if actionId == "relay.dock.macfile.up" {
            let parent = URL(fileURLWithPath: macCurrentPath, isDirectory: true).deletingLastPathComponent().path(percentEncoded: false)
            await loadMacDirectory(path: parent)
            return true
        }
        if actionId.hasPrefix("relay.dock.macfile.cd.") {
            let token = String(actionId.dropFirst("relay.dock.macfile.cd.".count))
            if let targetPath = RelayDockWidgetBuilder.decodeSftpActionPath(token) {
                await loadMacDirectory(path: targetPath)
            }
            return true
        }
        if actionId.hasPrefix("relay.dock.macfile.copy.") || actionId.hasPrefix("relay.dock.macfile.move.") {
            let isMove = actionId.hasPrefix("relay.dock.macfile.move.")
            let prefix = isMove ? "relay.dock.macfile.move." : "relay.dock.macfile.copy."
            let parts = String(actionId.dropFirst(prefix.count)).split(separator: ".", maxSplits: 1).map(String.init)
            if parts.count == 2, let localPath = RelayDockWidgetBuilder.decodeSftpActionPath(parts[1]) {
                await transferMacFileToPhone(deviceId: parts[0], localPath: localPath, move: isMove)
            }
            return true
        }

        if actionId.hasPrefix("relay.dock.adb.") {
            let deviceId = String(actionId.dropFirst("relay.dock.adb.".count))
            if let entity = await engine.registry.entity(id: deviceId),
               let adb = await entity.extensions.currentState.adb,
               adb.wirelessDebugEnabled, adb.ip != nil, adb.connectPort != nil {
                _ = try? await engine.execute(.pairAdb(deviceId: deviceId, ip: nil, pairingPort: nil, code: nil, connectPort: nil))
                dockStatusNotice = "Connecting ADB to \(adb.ip ?? ""):\(adb.connectPort ?? 5555)…"
            } else {
                _ = try? await engine.execute(.openAdbSetup(target: .device(deviceId)))
                dockStatusNotice = "Opened Wireless Debugging setup on phone."
            }
            try await publishDockWidget()
            return true
        }

        if actionId.hasPrefix("relay.dock.transfer.open.") {
            let token = String(actionId.dropFirst("relay.dock.transfer.open.".count))
            await openDockTransferFile(encodedPath: token)
            try await publishDockWidget()
            return true
        }

        if actionId.hasPrefix("relay.dock.send.") {
            let deviceId = String(actionId.dropFirst("relay.dock.send.".count))
            _ = await auxiliaryLauncher.open(.sendFilePicker(deviceId: deviceId))
            dockStatusNotice = "File picker opened."
            try await publishDockWidget()
            return true
        }

        if actionId.hasPrefix("relay.dock.photos.refresh.") {
            let deviceId = String(actionId.dropFirst("relay.dock.photos.refresh.".count))
            dockStatusNotice = nil
            try await publishDockWidget()
            if let entity = await engine.registry.entity(id: deviceId) {
                let limit = dockPhotoVisibleLimit
                Task {
                    await self.ensurePhotoObservationStarted(for: entity)
                    await entity.photos.forceReload()
                    let items = await entity.photos.state.items
                    if !items.isEmpty {
                        await entity.photos.requestThumbnails(Array(items.prefix(limit).map(\.id)))
                    }
                    try? await self.publishDockWidget()
                }
            }
            return true
        }

        if actionId.hasPrefix("relay.dock.photos.more.") {
            let deviceId = String(actionId.dropFirst("relay.dock.photos.more.".count))
            await loadMoreDockPhotos(deviceId: deviceId)
            return true
        }

        if actionId.hasPrefix("relay.dock.photo.download.") {
            let rest = String(actionId.dropFirst("relay.dock.photo.download.".count))
            let parts = rest.split(separator: ".", maxSplits: 1).map(String.init)
            if parts.count == 2 {
                await downloadDockPhoto(deviceId: parts[0], photoId: parts[1])
                try await publishDockWidget()
            }
            return true
        }

        if actionId.hasPrefix("relay.dock.photo.open.") {
            let rest = String(actionId.dropFirst("relay.dock.photo.open.".count))
            let parts = rest.split(separator: ".", maxSplits: 1).map(String.init)
            if parts.count == 2 {
                await openDockPhotoPreview(deviceId: parts[0], photoId: parts[1])
                try await publishDockWidget()
            }
            return true
        }

        if actionId.hasPrefix("relay.dock.photos.") {
            activeDockTab = .photos
            dockStatusNotice = nil
            try await publishDockWidget()
            Task { await self.triggerPhotosWarmupForActiveDevice() }
            return true
        }

        if actionId.hasPrefix("relay.dock.notif.clear.") {
            let deviceId = String(actionId.dropFirst("relay.dock.notif.clear.".count))
            _ = try? await engine.execute(.clearAllNotifications(target: .device(deviceId)))
            dockStatusNotice = "Cleared notifications."
            try await publishDockWidget()
            return true
        }

        if actionId.hasPrefix("relay.dock.notif.dismiss.") {
            let rest = String(actionId.dropFirst("relay.dock.notif.dismiss.".count))
            let parts = rest.split(separator: ".", maxSplits: 1).map(String.init)
            if parts.count == 2 {
                _ = try? await engine.execute(.dismissNotification(deviceId: parts[0], key: parts[1]))
                try await publishDockWidget()
            }
            return true
        }

        if actionId.hasPrefix("relay.dock.clip.copy.") {
            let rest = String(actionId.dropFirst("relay.dock.clip.copy.".count))
            let parts = rest.split(separator: ".", maxSplits: 1).map(String.init)
            if parts.count == 2 {
                _ = try? await engine.execute(.copyClipboardItem(deviceId: parts[0], itemId: parts[1]))
                dockStatusNotice = "Copied to Mac clipboard."
                try await publishDockWidget()
            }
            return true
        }

        if actionId.hasPrefix("relay.dock.media.") {
            let rest = String(actionId.dropFirst("relay.dock.media.".count))
            let parts = rest.split(separator: ".", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { return true }
            // Support both legacy "cmd.deviceId" and SDUIMediaPlayerView's "<deviceId>.<suffix>" actionPrefix convention.
            let knownLegacy = Set(["previous", "next", "toggle"])
            let deviceId: String
            let cmdName: String
            if knownLegacy.contains(parts[0]) {
                cmdName = parts[0]
                deviceId = parts[1]
            } else {
                deviceId = parts[0]
                cmdName = parts[1]
            }
            let kind: MediaCommandKind?
            switch cmdName {
            case "previous", "previous_track": kind = .previous
            case "next", "next_track": kind = .next
            case "toggle", "toggle_play_pause":
                let entity = await engine.registry.entity(id: deviceId)
                let playing = await entity?.extras.state.media.playing ?? false
                kind = playing ? .pause : .play
            default: kind = nil
            }
            if let kind {
                _ = try? await engine.execute(.mediaCommand(target: .device(deviceId), command: kind, positionMs: nil))
                try await publishDockWidget()
            }
            return true
        }

        if actionId.hasPrefix("relay.dock.call.") {
            let rest = String(actionId.dropFirst("relay.dock.call.".count))
            let parts = rest.split(separator: ".", maxSplits: 2).map(String.init)
            if parts.count == 3 {
                let kind: CallActionKind? = switch parts[0] {
                case "answer": .answer
                case "decline": .decline
                case "hangup": .hangUp
                default: nil
                }
                if let kind {
                    _ = try? await engine.execute(.callAction(deviceId: parts[1], callId: parts[2], action: kind))
                    try await publishDockWidget()
                }
            }
            return true
        }

        return false
    }

    @discardableResult
    func handleDockFormSubmitted(actionId: String, values: [String: Any]) async throws -> Bool {
        if actionId.hasPrefix("relay.dock.clipboard.") {
            let deviceId = String(actionId.dropFirst("relay.dock.clipboard.".count))
            let text = (values["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return true }
            _ = try? await engine.execute(.sendClipboardText(target: .device(deviceId), text: text))
            dockStatusNotice = "Sent to clipboard."
            try await publishDockWidget()
            return true
        }

        if actionId.hasPrefix("relay.dock.dial.") {
            let deviceId = String(actionId.dropFirst("relay.dock.dial.".count))
            let number = (values["number"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !number.isEmpty else { return true }
            _ = try? await engine.execute(.dial(target: .device(deviceId), number: number))
            dockStatusNotice = "Dialing \(number)."
            try await publishDockWidget()
            return true
        }

        return false
    }

    func refreshSftpDirectoryIfActive() async {
        guard activeDockTab == .files, activeFilesSubTab == .folders else { return }
        let devices = await engine.currentSnapshots()
        guard let targetId = resolvedTargetId(from: settingsStore.current, devices: devices),
              let entity = await engine.registry.entity(id: targetId) else { return }
        let ext = await entity.extensions.currentState
        guard ext.sftp?.enabled == true else { return }
        await loadSftpDirectory(deviceId: targetId, path: sftpCurrentPath)
    }

    func loadSftpDirectory(deviceId: String, path: String) async {
        guard let entity = await engine.registry.entity(id: deviceId) else { return }
        guard let sftp = await entity.extensions.currentState.sftp, sftp.enabled else {
            sftpError = "Phone SFTP server is off."
            sftpLoading = false
            try? await publishDockWidget()
            return
        }
        let normalized = RelaySftpClient.normalizeRemotePath(path)
        sftpLoading = true
        sftpError = nil
        try? await publishDockWidget()

        do {
            let listed = try await RelaySftpClient.listDirectory(host: sftp.host, port: sftp.port, path: normalized)
            sftpCurrentPath = normalized
            sftpEntries = listed
            sftpError = nil
        } catch {
            sftpError = error.localizedDescription
        }
        sftpLoading = false
        try? await publishDockWidget()
    }

    func pullSftpFile(deviceId: String, remotePath: String) async {
        guard let entity = await engine.registry.entity(id: deviceId) else { return }
        guard let sftp = await entity.extensions.currentState.sftp, sftp.enabled else {
            dockStatusNotice = "Phone SFTP server is off."
            try? await publishDockWidget()
            return
        }
        let policy = await entity.record.policy
        let destRoot = (policy.receiveFolderPath?.isEmpty == false)
            ? URL(fileURLWithPath: policy.receiveFolderPath!, isDirectory: true)
            : URL(fileURLWithPath: NSHomeDirectory() + "/Downloads", isDirectory: true)
        do {
            let localURL = try await RelaySftpClient.downloadFile(
                host: sftp.host,
                port: sftp.port,
                remotePath: remotePath,
                to: destRoot
            )
            dockStatusNotice = "Saved \(localURL.lastPathComponent) to \(destRoot.lastPathComponent)."
        } catch {
            dockStatusNotice = "SFTP download failed: \(error.localizedDescription)"
        }
        try? await publishDockWidget()
    }
}
