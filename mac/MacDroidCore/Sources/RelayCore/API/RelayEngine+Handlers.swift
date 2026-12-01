import Foundation
import MacDroidCore

extension RelayEngine {
    @discardableResult
    public func execute(_ command: RelayCommand) async throws -> RelayCommandResult {
        switch command {
        case .getHostStatus:
            let fp = resolvedFingerprint()
            let formatted = fp.isEmpty ? "" : Fingerprint.display(fp)
            let activeWindow = await registry.currentPairingWindow().map { makePairingWindowInfo($0) }
            return .hostStatus(
                HostStatusSnapshot(
                    macName: macName,
                    fingerprint: fp,
                    formattedFingerprint: formatted,
                    endpoints: endpoints,
                    activePairing: activeWindow
                )
            )

        case .openPairingWindow:
            let window = await registry.openPairingWindow()
            return .pairingOpened(makePairingWindowInfo(window))

        case .closePairingWindow:
            await registry.closePairingWindow()
            return .ok

        case .listDevices:
            return .devices(await registry.snapshots())

        case .setDefaultDevice(let deviceId):
            try await registry.setDefaultDevice(id: deviceId)
            await publishSnapshots()
            let entity = try await requireEntity(deviceId)
            return .device(await entity.snapshot(isDefault: true))

        case .renameDevice(let deviceId, let alias):
            _ = try await registry.renameDevice(id: deviceId, alias: alias)
            return try await deviceSnapshotResult(deviceId: deviceId)

        case .updateDevicePolicy(let deviceId, let policy):
            _ = try await registry.updatePolicy(id: deviceId, policy: policy)
            return try await deviceSnapshotResult(deviceId: deviceId)

        case .forgetDevice(let deviceId):
            await disconnectAdapters(deviceId: deviceId)
            try await registry.forgetDevice(id: deviceId)
            await publishSnapshots()
            return .ok

        case .sendFiles, .listTransfers, .cancelTransfer, .retryTransfer:
            return try await executeTransferCommand(command)

        case .listNotifications, .getAppIcon, .listAppIcons, .replyNotification, .triggerNotificationAction,
             .dismissNotification, .clearAllNotifications, .muteNotificationApp:
            return try await executeNotificationCommand(command)

        case .sendClipboardText, .sendClipboardImage, .listClipboardHistory,
             .copyClipboardItem, .resendClipboardItem, .clearClipboardHistory:
            return try await executeClipboardCommand(command)

        case .listCalls, .callAction, .dial, .clearCallNotice,
             .getExtrasState, .ring, .mediaCommand, .openLink:
            return try await executeCommunicationAndExtrasCommand(command)

        case .getMirrorState, .startMirror, .stopMirror, .sendMirrorInput,
             .listPhotoAlbums, .queryPhotos, .loadMorePhotos, .requestPhotoThumbnails, .fetchPhoto:
            return try await executeMediaSurfaceCommand(command)

        case .capturePhoto, .cancelPhotoCapture, .getExtensionsState, .getWallpaper,
             .setSftpEnabled, .startWebcam, .stopWebcam, .configureWebcam,
             .refreshAdb, .openAdbSetup, .pairAdb, .setMacSharedFolders:
            return try await executeV2ExtensionCommand(command)
        }
    }

    private func deviceSnapshotResult(deviceId: String) async throws -> RelayCommandResult {
        await publishSnapshots()
        let defaultId = await registry.currentDefaultDeviceId()
        let entity = try await requireEntity(deviceId)
        return .device(await entity.snapshot(isDefault: deviceId == defaultId))
    }

    private func executeTransferCommand(_ command: RelayCommand) async throws -> RelayCommandResult {
        switch command {
        case .sendFiles(let target, let paths):
            let entities = try await requireTargets(target)
            let urls = paths.map { URL(fileURLWithPath: $0) }
            var result: [String: [String]] = [:]
            for entity in entities {
                result[entity.id] = await entity.transfers.send(files: urls)
            }
            await publishSnapshots()
            return .queuedTransfers(result)

        case .listTransfers(let target):
            let entities = try await requireTargets(target)
            var result: [String: TransferSnapshot] = [:]
            for entity in entities {
                result[entity.id] = await entity.transfers.snapshot
            }
            return .transfers(result)

        case .cancelTransfer(let deviceId, let transferId):
            let entity = try await requireEntity(deviceId)
            await entity.transfers.cancel(id: transferId)
            await publishSnapshots()
            return .ok

        case .retryTransfer(let deviceId, let transferId):
            let entity = try await requireEntity(deviceId)
            await entity.transfers.retry(id: transferId)
            await publishSnapshots()
            return .ok

        default:
            throw RelayError.invalidInput("Unsupported transfer command")
        }
    }

    private func executeNotificationCommand(_ command: RelayCommand) async throws -> RelayCommandResult {
        switch command {
        case .listNotifications(let target):
            let entities = try await requireTargets(target)
            var result: [String: PhoneNotificationsState] = [:]
            for entity in entities {
                result[entity.id] = await entity.notifications.state
            }
            return .notifications(result)

        case .getAppIcon(let deviceId, let packageName, let iconHash, let includeDataURL):
            let entity = try await requireEntity(deviceId)
            return .appIcon(await entity.resolveAppIcon(packageName: packageName, iconHash: iconHash, includeDataURL: includeDataURL))

        case .listAppIcons(let deviceId):
            let entity = try await requireEntity(deviceId)
            return .appIcons(deviceId: deviceId, icons: await entity.listAppIcons())

        case .replyNotification(let deviceId, let key, let text):
            let entity = try await requireEntity(deviceId)
            await entity.notifications.reply(key: key, text: text)
            return .ok

        case .triggerNotificationAction(let deviceId, let key, let actionIndex):
            let entity = try await requireEntity(deviceId)
            await entity.notifications.perform(key: key, actionIndex: actionIndex)
            return .ok

        case .dismissNotification(let deviceId, let key):
            let entity = try await requireEntity(deviceId)
            await entity.notifications.dismiss(key: key)
            await publishSnapshots()
            return .ok

        case .clearAllNotifications(let target):
            let entities = try await requireTargets(target)
            for entity in entities {
                await entity.notifications.clearAll()
            }
            await publishSnapshots()
            return .ok

        case .muteNotificationApp(let deviceId, let packageName, let muted):
            let entity = try await requireEntity(deviceId)
            await entity.notifications.setMuted(packageName: packageName, muted: muted)
            return .ok

        default:
            throw RelayError.invalidInput("Unsupported notification command")
        }
    }

    private func executeClipboardCommand(_ command: RelayCommand) async throws -> RelayCommandResult {
        switch command {
        case .sendClipboardText(let target, let text):
            let entities = try await requireTargets(target)
            for entity in entities {
                try? await entity.hub.send(.clipboardSet(ClipboardSet(itemId: UUID().uuidString.lowercased(), text: text)))
            }
            return .ok

        case .sendClipboardImage(let target, let path):
            let entities = try await requireTargets(target)
            let url = URL(fileURLWithPath: path)
            var results: [String: Bool] = [:]
            for entity in entities {
                results[entity.id] = await entity.transfers.sendClipboardImage(url)
            }
            return .clipboardImageSent(results)

        case .listClipboardHistory(let target):
            let entities = try await requireTargets(target)
            var result: [String: ClipboardState] = [:]
            for entity in entities {
                result[entity.id] = await entity.clipboard.state
            }
            return .clipboard(result)

        case .copyClipboardItem(let deviceId, let itemId):
            let entity = try await requireEntity(deviceId)
            await entity.clipboard.copyToMac(id: itemId)
            return .ok

        case .resendClipboardItem(let deviceId, let itemId):
            let entity = try await requireEntity(deviceId)
            await entity.clipboard.sendToPhone(id: itemId)
            return .ok

        case .clearClipboardHistory(let target):
            let entities = try await requireTargets(target)
            for entity in entities {
                await entity.clipboard.clearHistory()
            }
            return .ok

        default:
            throw RelayError.invalidInput("Unsupported clipboard command")
        }
    }

    private func executeCommunicationAndExtrasCommand(_ command: RelayCommand) async throws -> RelayCommandResult {
        switch command {
        case .listCalls(let target):
            let entities = try await requireTargets(target)
            var result: [String: CallsState] = [:]
            for entity in entities {
                result[entity.id] = await entity.calls.state
            }
            return .calls(result)

        case .callAction(let deviceId, let callId, let action):
            let entity = try await requireEntity(deviceId)
            switch action {
            case .answer: await entity.calls.answer(callId: callId)
            case .decline: await entity.calls.decline(callId: callId)
            case .hangUp: await entity.calls.hangUp(callId: callId)
            }
            return .ok

        case .dial(let target, let number):
            let entities = try await requireTargets(target)
            var results: [String: DialResult] = [:]
            for entity in entities {
                results[entity.id] = await entity.calls.dial(number)
            }
            return .dialResults(results)

        case .clearCallNotice(let deviceId):
            let entity = try await requireEntity(deviceId)
            await entity.calls.clearNotice()
            return .ok

        case .getExtrasState(let target):
            let entities = try await requireTargets(target)
            var result: [String: PhoneExtrasState] = [:]
            for entity in entities {
                result[entity.id] = await entity.extras.state
            }
            return .extras(result)

        case .ring(let target, let start):
            let entities = try await requireTargets(target)
            for entity in entities {
                if start { await entity.extras.ring() } else { await entity.extras.stopRing() }
            }
            return .ok

        case .mediaCommand(let target, let cmd, let positionMs):
            let entities = try await requireTargets(target)
            for entity in entities {
                await entity.extras.command(cmd, positionMs: positionMs)
            }
            return .ok

        case .openLink(let target, let url):
            let entities = try await requireTargets(target)
            var results: [String: LinkSendResult] = [:]
            for entity in entities {
                results[entity.id] = await entity.extras.sendLink(in: url)
            }
            return .linkResults(results)

        default:
            throw RelayError.invalidInput("Unsupported communication command")
        }
    }

    private func executeMediaSurfaceCommand(_ command: RelayCommand) async throws -> RelayCommandResult {
        switch command {
        case .getMirrorState(let deviceId):
            let entity = try await requireEntity(deviceId)
            return .mirrorState(deviceId: deviceId, state: await entity.mirror.state)

        case .startMirror(let deviceId, let maxSize, let fps, let audio):
            let entity = try await requireEntity(deviceId)
            let started = await entity.mirror.start(MirrorOptions(maxSize: maxSize, fps: fps, audio: audio))
            await publishSnapshots()
            return .mirrorStarted(deviceId: deviceId, started: started)

        case .stopMirror(let deviceId):
            let entity = try await requireEntity(deviceId)
            await entity.mirror.stop()
            await publishSnapshots()
            return .ok

        case .sendMirrorInput(let deviceId, let input):
            let entity = try await requireEntity(deviceId)
            let sent: Bool
            switch input {
            case .pointer(let action, let x, let y, let t):
                sent = await entity.mirror.sendInput(.inputPointer(InputPointer(action: action, x: x, y: y, t: t)))
            case .scroll(let x, let y, let dx, let dy):
                sent = await entity.mirror.sendInput(.inputScroll(InputScroll(x: x, y: y, dx: dx, dy: dy)))
            case .key(let keyName):
                sent = await entity.mirror.sendInput(.inputKey(InputKey(key: keyName)))
            case .text(let value):
                sent = await entity.mirror.sendInput(.inputText(InputText(text: InputText.capped(value))))
            case .requestKeyframe:
                await entity.mirror.requestKeyFrame()
                sent = true
            }
            return .mirrorInputSent(sent)

        case .listPhotoAlbums(let deviceId):
            let entity = try await requireEntity(deviceId)
            await entity.photos.select(album: "all")
            return .photos(deviceId: deviceId, state: await entity.photos.state)

        case .queryPhotos(let deviceId, let albumId, let kind):
            let entity = try await requireEntity(deviceId)
            await entity.photos.select(album: albumId)
            await entity.photos.setKind(kind)
            return .photos(deviceId: deviceId, state: await entity.photos.state)

        case .loadMorePhotos(let deviceId):
            let entity = try await requireEntity(deviceId)
            await entity.photos.loadMore()
            return .photos(deviceId: deviceId, state: await entity.photos.state)

        case .requestPhotoThumbnails(let deviceId, let ids):
            let entity = try await requireEntity(deviceId)
            await entity.photos.requestThumbnails(ids)
            return .ok

        case .fetchPhoto(let deviceId, let photoId, let toCache):
            let entity = try await requireEntity(deviceId)
            switch await entity.photos.fetchFile(photoId, toCache: toCache) {
            case .success(let url):
                return .photoFile(deviceId: deviceId, photoId: photoId, path: url.path(percentEncoded: false))
            case .failure(let error):
                throw RelayError.invalidInput("Photo fetch failed: \(error)")
            }

        default:
            throw RelayError.invalidInput("Unsupported media surface command")
        }
    }
}
