import AppKit
import Foundation
import MacDroidCore
import RelayCore

extension RelayExtensionController {
    func startLiveEventObservation() {
        guard eventStreamTask == nil else { return }
        let stream = engine.events
        eventStreamTask = Task { [weak self] in
            for await event in stream {
                await self?.handleRelayEvent(event)
            }
        }
    }

    func stopLiveEventObservation() {
        eventStreamTask?.cancel()
        eventStreamTask = nil
    }

    func registerLiveAction(_ action: RelayLiveActivityAction, prefix: String) -> String {
        tokenCounter += 1
        let actionId = "\(prefix).\(tokenCounter)"
        liveActivityTokens[actionId] = action
        return actionId
    }

    func handleRelayEvent(_ event: RelayEvent) async {
        guard settingsStore.current.isEnabled else { return }
        refreshDockWidgetIfNeeded(for: event.kind)
        let pairedCount = await engine.currentSnapshots().count
        let multiDevice = pairedCount > 1
        let entity = await engine.registry.entity(id: event.deviceId)
        let policy = await entity?.record.policy ?? settingsStore.current.defaultPolicy

        switch event.kind {
        case .notificationShow(let posted, let banner):
            guard banner, policy.notificationsEnabled else { return }
            let activityId = RelayLiveActivityBuilder.notificationActivityId(deviceId: event.deviceId, key: posted.key)
            notificationActivityIdsByKey[compositeKey(event.deviceId, posted.key)] = activityId

            let replyToken = posted.canReply
                ? registerLiveAction(.replyNotification(deviceId: event.deviceId, key: posted.key, activityId: activityId), prefix: "relay.notif.reply")
                : nil
            let buttonTokens = posted.actions.prefix(3).map { action in
                registerLiveAction(.triggerNotificationAction(deviceId: event.deviceId, key: posted.key, actionIndex: action.index, activityId: activityId), prefix: "relay.notif.action")
            }
            let muteToken = registerLiveAction(.muteNotificationApp(deviceId: event.deviceId, packageName: posted.packageName, activityId: activityId), prefix: "relay.notif.mute")
            let dismissToken = registerLiveAction(.dismissNotification(deviceId: event.deviceId, key: posted.key, activityId: activityId), prefix: "relay.notif.dismiss")

            let appIconPath = await entity?.resolveAppIcon(
                packageName: posted.packageName,
                iconHash: posted.iconHash
            )?.filePath
            let senderAvatarPath: String?
            if let senderHash = posted.senderIconHash,
               let url = await entity?.notifications.iconURL(forHash: senderHash) {
                senderAvatarPath = url.path(percentEncoded: false)
            } else {
                senderAvatarPath = nil
            }
            let payload = RelayLiveActivityBuilder.notificationActivity(
                deviceId: event.deviceId,
                deviceName: event.deviceName,
                multiDevice: multiDevice,
                posted: posted,
                tokens: RelayNotificationActionTokens(
                    replyActionId: replyToken,
                    appButtonActionIds: buttonTokens,
                    muteActionId: muteToken,
                    dismissActionId: dismissToken
                ),
                previewMode: policy.notificationPreviewMode,
                replySendKey: policy.notificationReplySendKey,
                showAppSourceInViaText: policy.showAppSourceInViaText,
                appIconPath: appIconPath,
                senderAvatarPath: senderAvatarPath
            )
            try? writer.sendEvent(method: "set_live_activity", payload: payload)

        case .notificationRemoved(let keys):
            for key in keys {
                if let activityId = notificationActivityIdsByKey.removeValue(forKey: compositeKey(event.deviceId, key)) {
                    try? writer.sendEvent(method: "clear_live_activity", payload: ["id": activityId])
                }
            }

        case .callStateChanged(let state):
            await handleCallStateEvent(deviceId: event.deviceId, deviceName: event.deviceName, multiDevice: multiDevice, policy: policy, state: state)

        case .transferReceived(let record), .transferFailed(let record):
            if case .done = record.phase,
               record.purpose == .cameraCapture,
               let savedURL = record.savedURL,
               settingsStore.current.autoOpenCapturedMedia {
                let resolvedPath = savedURL.path(percentEncoded: false)
                if autoOpenedCapturePaths.insert(resolvedPath).inserted {
                    openFileURL(savedURL)
                }
            }
            let activityId = RelayLiveActivityBuilder.transferActivityId(deviceId: event.deviceId, transferId: record.id)
            let cancelToken = registerLiveAction(.cancelTransfer(deviceId: event.deviceId, transferId: record.id, activityId: activityId), prefix: "relay.transfer.cancel")
            let openToken = record.savedURL.map { registerLiveAction(.openFile(url: $0, activityId: activityId), prefix: "relay.transfer.open") }
            let revealToken = record.savedURL.map { registerLiveAction(.revealFile(url: $0, activityId: activityId), prefix: "relay.transfer.reveal") }
            let dismissToken = registerLiveAction(.dismissActivity(activityId: activityId), prefix: "relay.activity.dismiss")

            let payload = RelayLiveActivityBuilder.transferActivity(
                deviceId: event.deviceId,
                deviceName: event.deviceName,
                multiDevice: multiDevice,
                record: record,
                cancelActionId: cancelToken,
                openActionId: openToken,
                revealActionId: revealToken,
                dismissActionId: dismissToken
            )
            try? writer.sendEvent(method: "set_live_activity", payload: payload)

        case .ringStateChanged(let ringing):
            let activityId = RelayLiveActivityBuilder.ringActivityId(deviceId: event.deviceId)
            if ringing {
                let stopToken = registerLiveAction(.stopRing(deviceId: event.deviceId, activityId: activityId), prefix: "relay.ring.stop")
                let payload = RelayLiveActivityBuilder.ringActivity(deviceId: event.deviceId, deviceName: event.deviceName, stopActionId: stopToken)
                try? writer.sendEvent(method: "set_live_activity", payload: payload)
            } else {
                try? writer.sendEvent(method: "clear_live_activity", payload: ["id": activityId])
            }

        case .batteryUpdated(let level, let charging):
            if !charging && level <= 15 && !lowBatteryAlertedDevices.contains(event.deviceId) {
                lowBatteryAlertedDevices.insert(event.deviceId)
                let payload = RelayLiveActivityBuilder.batteryAlertActivity(deviceId: event.deviceId, deviceName: event.deviceName, level: level)
                try? writer.sendEvent(method: "set_live_activity", payload: payload)
            } else if charging || level > 20 {
                lowBatteryAlertedDevices.remove(event.deviceId)
            }

        case .connectionChanged(let connected, _):
            let payload = RelayLiveActivityBuilder.connectionActivity(deviceId: event.deviceId, deviceName: event.deviceName, connected: connected)
            try? writer.sendEvent(method: "set_live_activity", payload: payload)

        case .clipboardReceived(let item):
            guard policy.clipboardReceiveEnabled else { return }
            let preview = item.text ?? (item.kind == .image ? "Image received" : "Link received")
            let payload = RelayLiveActivityBuilder.clipboardActivity(deviceId: event.deviceId, deviceName: event.deviceName, multiDevice: multiDevice, preview: preview)
            try? writer.sendEvent(method: "set_live_activity", payload: payload)

        case .cameraCaptureUpdated(let session):
            if session.state == .completed,
               let savedPath = session.savedPath,
               settingsStore.current.autoOpenCapturedMedia,
               autoOpenedCapturePaths.insert(savedPath).inserted {
                openFileURL(URL(fileURLWithPath: savedPath))
            }
            let activityId = RelayLiveActivityBuilder.cameraCaptureActivityId(deviceId: event.deviceId, requestId: session.requestId)
            let cancelToken = registerLiveAction(
                .cancelCameraCapture(deviceId: event.deviceId, requestId: session.requestId, activityId: activityId),
                prefix: "relay.camera.cancel"
            )
            let revealToken = session.savedPath.map {
                registerLiveAction(.revealFile(url: URL(fileURLWithPath: $0), activityId: activityId), prefix: "relay.camera.reveal")
            }
            let dismissToken = registerLiveAction(.dismissActivity(activityId: activityId), prefix: "relay.activity.dismiss")
            let payload = RelayLiveActivityBuilder.cameraCaptureActivity(
                deviceId: event.deviceId,
                deviceName: event.deviceName,
                session: session,
                cancelActionId: cancelToken,
                revealActionId: revealToken,
                dismissActionId: dismissToken
            )
            try? writer.sendEvent(method: "set_live_activity", payload: payload)

        default:
            break
        }
    }

    private func handleCallStateEvent(
        deviceId: String,
        deviceName: String,
        multiDevice: Bool,
        policy: DevicePolicy,
        state: CallsState
    ) async {
        let previousIds = activeCallActivityIdsByDevice[deviceId] ?? []
        guard policy.incomingCallsEnabled else {
            for oldId in previousIds {
                try? writer.sendEvent(method: "clear_live_activity", payload: ["id": oldId])
            }
            activeCallActivityIdsByDevice[deviceId] = []
            return
        }

        let currentIds = Set(state.calls.map { RelayLiveActivityBuilder.callActivityId(deviceId: deviceId, callId: $0.callId) })
        for endedId in previousIds.subtracting(currentIds) {
            try? writer.sendEvent(method: "clear_live_activity", payload: ["id": endedId])
        }
        activeCallActivityIdsByDevice[deviceId] = currentIds

        let entity = await engine.registry.entity(id: deviceId)
        for call in state.calls {
            let answerToken = registerLiveAction(.callAction(deviceId: deviceId, callId: call.callId, action: .answer), prefix: "relay.call.answer")
            let declineToken = registerLiveAction(.callAction(deviceId: deviceId, callId: call.callId, action: .decline), prefix: "relay.call.decline")
            let hangUpToken = registerLiveAction(.callAction(deviceId: deviceId, callId: call.callId, action: .hangUp), prefix: "relay.call.hangup")
            let avatarPath: String?
            if let hash = call.avatarHash, let url = await entity?.calls.avatarURL(forHash: hash) {
                avatarPath = url.path(percentEncoded: false)
            } else {
                avatarPath = nil
            }
            let payload = RelayLiveActivityBuilder.callActivity(
                deviceId: deviceId,
                deviceName: deviceName,
                multiDevice: multiDevice,
                call: call,
                answerActionId: answerToken,
                declineActionId: declineToken,
                hangUpActionId: hangUpToken,
                showAppSourceInViaText: policy.showAppSourceInViaText,
                avatarFilePath: avatarPath
            )
            try? writer.sendEvent(method: "set_live_activity", payload: payload)
        }
    }

    @discardableResult
    func handleLiveActivityButton(actionId: String) async throws -> Bool {
        guard let action = liveActivityTokens[actionId] else { return false }
        switch action {
        case .triggerNotificationAction(let deviceId, let key, let index, let activityId):
            _ = try? await engine.execute(.triggerNotificationAction(deviceId: deviceId, key: key, actionIndex: index))
            clearActivity(id: activityId)
        case .muteNotificationApp(let deviceId, let pkg, let activityId):
            _ = try? await engine.execute(.muteNotificationApp(deviceId: deviceId, packageName: pkg, muted: true))
            clearActivity(id: activityId)
        case .dismissNotification(let deviceId, let key, let activityId):
            _ = try? await engine.execute(.dismissNotification(deviceId: deviceId, key: key))
            notificationActivityIdsByKey.removeValue(forKey: compositeKey(deviceId, key))
            clearActivity(id: activityId)
        case .callAction(let deviceId, let callId, let kind):
            _ = try? await engine.execute(.callAction(deviceId: deviceId, callId: callId, action: kind))
        case .cancelTransfer(let deviceId, let transferId, let activityId):
            _ = try? await engine.execute(.cancelTransfer(deviceId: deviceId, transferId: transferId))
            clearActivity(id: activityId)
        case .openFile(let url, let activityId):
            openFileURL(url)
            clearActivity(id: activityId)
        case .revealFile(let url, let activityId):
            revealFileURL(url)
            clearActivity(id: activityId)
        case .stopRing(let deviceId, let activityId):
            _ = try? await engine.execute(.ring(target: .device(deviceId), start: false))
            clearActivity(id: activityId)
        case .cancelCameraCapture(let deviceId, let requestId, let activityId):
            _ = try? await engine.execute(.cancelPhotoCapture(deviceId: deviceId, requestId: requestId))
            clearActivity(id: activityId)
        case .dismissActivity(let activityId):
            clearActivity(id: activityId)
        case .replyNotification:
            return false
        }
        return true
    }

    @discardableResult
    func handleLiveActivityForm(actionId: String, values: [String: Any]) async throws -> Bool {
        guard case .replyNotification(let deviceId, let key, let activityId) = liveActivityTokens[actionId] else {
            return false
        }
        let replyText = (values["reply_text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !replyText.isEmpty else { return true }
        _ = try? await engine.execute(.replyNotification(deviceId: deviceId, key: key, text: replyText))
        notificationActivityIdsByKey.removeValue(forKey: compositeKey(deviceId, key))
        clearActivity(id: activityId)
        return true
    }

    private func clearActivity(id: String) {
        try? writer.sendEvent(method: "clear_live_activity", payload: ["id": id])
    }

    private func compositeKey(_ deviceId: String, _ key: String) -> String {
        "\(deviceId)::\(key)"
    }

    func handleTestSimulatedEvent(payload: [String: Any]) async {
        let kind = payload["event_kind"] as? String ?? "notification"
        let deviceId = payload["device_id"] as? String ?? "sim-phone-1"
        let deviceName = payload["device_name"] as? String ?? "Pixel 9"

        switch kind {
        case "notification":
            let key = payload["key"] as? String ?? "k1"
            let actionTitles = (payload["actions"] as? [String])?.filter { !$0.isEmpty } ?? ["Mark Read"]
            let buttons = actionTitles.enumerated().map { NotificationButton(index: $0.offset, title: $0.element) }
            let canReply = (payload["can_reply"] as? Bool) ?? true
            let posted = NotificationPosted(
                key: key,
                packageName: payload["package"] as? String ?? "com.messaging.app",
                appName: payload["app_name"] as? String ?? "Messages",
                title: payload["title"] as? String ?? "Hello",
                text: payload["text"] as? String ?? "Meet at 5?",
                postedAt: 1_700_000_000_000,
                actions: buttons,
                canReply: canReply,
                iconHash: "",
                isUpdate: false
            )
            let activityId = RelayLiveActivityBuilder.notificationActivityId(deviceId: deviceId, key: posted.key)
            let buttonTokens = buttons.map { button in
                registerLiveAction(.triggerNotificationAction(deviceId: deviceId, key: posted.key, actionIndex: button.index, activityId: activityId), prefix: "relay.notif.action")
            }
            let tokens = RelayNotificationActionTokens(
                replyActionId: canReply ? registerLiveAction(.replyNotification(deviceId: deviceId, key: posted.key, activityId: activityId), prefix: "relay.notif.reply") : nil,
                appButtonActionIds: buttonTokens,
                muteActionId: registerLiveAction(.muteNotificationApp(deviceId: deviceId, packageName: posted.packageName, activityId: activityId), prefix: "relay.notif.mute"),
                dismissActionId: registerLiveAction(.dismissNotification(deviceId: deviceId, key: posted.key, activityId: activityId), prefix: "relay.notif.dismiss")
            )
            let entity = await engine.registry.entity(id: deviceId)
            let policy = await entity?.record.policy ?? settingsStore.current.defaultPolicy
            let rawMode = (payload["preview_mode"] as? String)?.lowercased()
            let previewMode = rawMode.flatMap(NotificationPreviewMode.init(rawValue:)) ?? policy.notificationPreviewMode
            let simIconPath: String?
            if let explicitPath = payload["icon_path"] as? String, !explicitPath.isEmpty {
                simIconPath = explicitPath
            } else {
                simIconPath = await entity?.resolveAppIcon(packageName: posted.packageName, iconHash: posted.iconHash)?.filePath
            }
            let activity = RelayLiveActivityBuilder.notificationActivity(
                deviceId: deviceId,
                deviceName: deviceName,
                multiDevice: (payload["multi_device"] as? Bool) ?? true,
                posted: posted,
                tokens: tokens,
                previewMode: previewMode,
                replySendKey: policy.notificationReplySendKey,
                showAppSourceInViaText: policy.showAppSourceInViaText,
                appIconPath: simIconPath
            )
            try? writer.sendEvent(method: "set_live_activity", payload: activity)

        case "call":
            let callId = payload["call_id"] as? String ?? "c1"
            let call = CallInfo(
                callId: callId,
                name: payload["caller"] as? String ?? "Alex",
                number: payload["number"] as? String ?? "+15550199",
                phase: (payload["phase"] as? String) == "active" ? .active : .ringing,
                since: nil
            )
            let avatarPath = (payload["avatar_path"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let activity = RelayLiveActivityBuilder.callActivity(
                deviceId: deviceId,
                deviceName: deviceName,
                multiDevice: (payload["multi_device"] as? Bool) ?? true,
                call: call,
                answerActionId: registerLiveAction(.callAction(deviceId: deviceId, callId: callId, action: .answer), prefix: "relay.call.answer"),
                declineActionId: registerLiveAction(.callAction(deviceId: deviceId, callId: callId, action: .decline), prefix: "relay.call.decline"),
                hangUpActionId: registerLiveAction(.callAction(deviceId: deviceId, callId: callId, action: .hangUp), prefix: "relay.call.hangup"),
                showAppSourceInViaText: settingsStore.current.defaultPolicy.showAppSourceInViaText,
                avatarFilePath: avatarPath
            )
            try? writer.sendEvent(method: "set_live_activity", payload: activity)

        case "clear":
            if let id = payload["id"] as? String, !id.isEmpty {
                clearActivity(id: id)
            }

        default:
            break
        }
    }
}
