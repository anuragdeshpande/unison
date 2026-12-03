import Foundation
import MacDroidCore
import RelayCore

extension RelayExtensionController {
    func handleEvent(name: String, actionId: String, payload: [String: Any]) async throws {
        if name == "permission_status_changed" || name == "host_permission_denied" {
            try await handlePermissionEvent(payload: payload)
            return
        }

        if name == "test_simulate_event" && ProcessInfo.processInfo.environment["RELAY_ALLOW_TEST_RPC"] == "1" {
            await handleTestSimulatedEvent(payload: payload)
            return
        }

        settingsStatusNotice = nil
        didPublishDockFrameInCurrentEvent = false

        switch name {
        case "value_changed":
            if try await handleDockValueChanged(actionId: actionId, value: payload["value"]) {
                if !didPublishDockFrameInCurrentEvent {
                    try await publishDockWidget(force: true)
                }
                return
            }
            try await applyValueChanged(actionId: actionId, value: payload["value"])
        case "button_clicked":
            if try await handleLiveActivityButton(actionId: actionId) {
                return
            }
            if try await handleDockButtonClicked(actionId: actionId) {
                if !didPublishDockFrameInCurrentEvent {
                    try await publishDockWidget(force: true)
                }
                return
            }
            try await applyButtonClicked(actionId: actionId)
        case "form_submitted":
            let values = payload["values"] as? [String: Any] ?? [:]
            if try await handleLiveActivityForm(actionId: actionId, values: values) {
                return
            }
            if try await handleDockFormSubmitted(actionId: actionId, values: values) {
                if !didPublishDockFrameInCurrentEvent {
                    try await publishDockWidget(force: true)
                }
                return
            }
            try await applyFormSubmitted(actionId: actionId, values: values)
        default:
            if !actionId.isEmpty {
                try await applyButtonClicked(actionId: actionId)
            } else {
                return
            }
        }

        try await publishSettingsPane()
        try await publishDockWidget()
    }

    func handleRequest(requestID: String, method: String, frame: RelayIPCFrame) async throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601

        switch method {
        case "getStatus":
            if case .hostStatus(let status) = try await engine.execute(.getHostStatus) {
                let data = try encoder.encode(status)
                try writer.sendResponse(requestID: requestID, payload: data, nonce: frame.nonce)
            }
        case "listDevices":
            let devices = await engine.currentSnapshots()
            let data = try encoder.encode(devices)
            try writer.sendResponse(requestID: requestID, payload: data, nonce: frame.nonce)
        case "openPairingWindow":
            if case .pairingOpened(let info) = try await engine.execute(.openPairingWindow) {
                try await publishSettingsPane()
                let data = try encoder.encode(info)
                try writer.sendResponse(requestID: requestID, payload: data, nonce: frame.nonce)
            }
        case "closePairingWindow":
            _ = try await engine.execute(.closePairingWindow)
            try await publishSettingsPane()
            try writer.sendResponse(requestID: requestID, payload: Data("{\"ok\":true}".utf8), nonce: frame.nonce)
        case "dispatchAction":
            let dict = frame.payloadDictionary() ?? [:]
            let targetAction = (dict["action_id"] as? String) ?? (dict["actionId"] as? String) ?? frame.payloadString() ?? ""
            if targetAction.isEmpty {
                try writer.sendError(requestID: requestID, message: "missing action_id", nonce: frame.nonce)
                return
            }
            if let value = dict["value"] {
                try await applyValueChanged(actionId: targetAction, value: value)
            } else {
                try await applyButtonClicked(actionId: targetAction)
            }
            try await publishSettingsPane()
            try writer.sendResponse(requestID: requestID, payload: Data("{\"ok\":true}".utf8), nonce: frame.nonce)
        default:
            if method.hasPrefix("relay.") {
                try await applyButtonClicked(actionId: method)
                try await publishSettingsPane()
                try writer.sendResponse(requestID: requestID, payload: Data("{\"ok\":true}".utf8), nonce: frame.nonce)
            } else {
                try writer.sendError(requestID: requestID, message: "unknown-method", nonce: frame.nonce)
            }
        }
    }

    private func handlePermissionEvent(payload: [String: Any]) async throws {
        let kind = (payload["permission"] as? String)
            ?? (payload["kind"] as? String)
            ?? ""
        let granted = (payload["granted"] as? Bool) ?? (payload["is_granted"] as? Bool) ?? false

        if kind == "local_network" && !granted {
            permissionWarning = "Local Network access is disabled. Grant Local Network permission in System Settings to connect with your phones over Wi-Fi."
            await stopRuntimeServices()
        } else if kind == "notifications" && !granted {
            permissionWarning = "Notifications permission is denied. Phone alert mirroring to macOS Notification Center is paused."
        } else if granted {
            permissionWarning = nil
            if settingsStore.current.isEnabled {
                try? await startRuntimeServices()
            }
        }
        try await publishSettingsPane()
    }

    private func applyValueChanged(actionId: String, value: Any?) async throws {
        if actionId == "relay.enabled" {
            let enabled = boolValue(value) ?? true
            try await setEnabled(enabled)
            return
        }

        if actionId == "relay.device.select" {
            if let id = stringValue(value), !id.isEmpty {
                settingsStore.update { $0.selectedDeviceId = id }
            }
            return
        }

        if actionId == "relay.files.finder_quick_action" {
            let enable = boolValue(value) ?? false
            if enable {
                _ = try? RelayFinderQuickActionInstaller.install(
                    relayBinaryPath: relayBinaryPath,
                    servicesDirectory: finderServicesDirectory,
                    stateDirectory: stateRoot
                )
                settingsStatusNotice = "Finder Send Quick Action installed."
            } else {
                try? RelayFinderQuickActionInstaller.uninstall(servicesDirectory: finderServicesDirectory)
                settingsStatusNotice = "Finder Send Quick Action removed."
            }
            return
        }

        if actionId == "relay.files.finder_capture_action" {
            let enable = boolValue(value) ?? false
            if enable {
                _ = try? RelayFinderCaptureQuickActionInstaller.install(
                    relayBinaryPath: relayBinaryPath,
                    servicesDirectory: finderServicesDirectory,
                    stateDirectory: stateRoot
                )
                settingsStatusNotice = "Finder Capture Photo Quick Action installed."
            } else {
                try? RelayFinderCaptureQuickActionInstaller.uninstall(servicesDirectory: finderServicesDirectory)
                settingsStatusNotice = "Finder Capture Photo Quick Action removed."
            }
            return
        }

        if actionId.hasPrefix("relay.device.rename.") {
            let deviceId = String(actionId.dropFirst("relay.device.rename.".count))
            let newName = stringValue(value)?.trimmingCharacters(in: .whitespacesAndNewlines)
            _ = try? await engine.execute(.renameDevice(deviceId: deviceId, alias: (newName?.isEmpty == false) ? newName : nil))
            return
        }

        if actionId == "relay.photos.cache_ttl" {
            if let ttl = intValue(value), ttl > 0 {
                settingsStore.update { $0.photoCacheTTLMinutes = ttl }
                touchPhotoCacheActivity()
                settingsStatusNotice = "Photo cache duration set to \(ttl)m."
            }
            return
        }

        if actionId == "relay.files.auto_open_captures" {
            let enable = boolValue(value) ?? true
            settingsStore.update { $0.autoOpenCapturedMedia = enable }
            settingsStatusNotice = enable
                ? "Phone captures and screenshots will open automatically after saving."
                : "Phone captures and screenshots will save silently to your receive folder."
            return
        }

        if actionId == "relay.mac_shares.add_read" {
            if let path = stringValue(value) {
                await addMacSharedFolder(path: path, mode: .readOnly)
            }
            return
        }

        if actionId == "relay.mac_shares.add_write" {
            if let path = stringValue(value) {
                await addMacSharedFolder(path: path, mode: .writeOnly)
            }
            return
        }

        try await mutateActivePolicy { policy in
            switch actionId {
            case "relay.files.receive_folder":
                let trimmed = stringValue(value)?.trimmingCharacters(in: .whitespacesAndNewlines)
                policy.receiveFolderPath = (trimmed?.isEmpty == false) ? trimmed : nil
            case "relay.files.ask_each_time":
                if let b = boolValue(value) { policy.askEachTime = b }
            case "relay.notifications.enabled":
                if let b = boolValue(value) { policy.notificationsEnabled = b }
            case "relay.notifications.preview_mode":
                if let raw = stringValue(value)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                   let mode = NotificationPreviewMode(rawValue: raw) {
                    policy.notificationPreviewMode = mode
                }
            case "relay.notifications.reply_send_key":
                if let raw = stringValue(value)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                   let sendKey = NotificationReplySendKey(rawValue: raw) {
                    policy.notificationReplySendKey = sendKey
                }
            case "relay.notifications.show_app_source":
                if let b = boolValue(value) { policy.showAppSourceInViaText = b }
            case "relay.clipboard.send":
                if let b = boolValue(value) { policy.clipboardSendEnabled = b }
            case "relay.clipboard.receive":
                if let b = boolValue(value) { policy.clipboardReceiveEnabled = b }
            case "relay.clipboard.history_size":
                if let cap = intValue(value), ClipboardHistory.capacities.contains(cap) {
                    policy.clipboardHistoryCapacity = cap
                }
            case "relay.mirror.quality":
                if let q = intValue(value) { policy.mirrorQuality = q }
            case "relay.mirror.fps":
                if let fps = intValue(value) { policy.mirrorFPS = fps }
            case "relay.mirror.audio":
                if let b = boolValue(value) { policy.mirrorAudio = b }
            case "relay.mirror.show_latency":
                if let b = boolValue(value) { policy.mirrorShowLatency = b }
            case "relay.mirror.keep_on_top":
                if let b = boolValue(value) { policy.mirrorKeepOnTop = b }
            case "relay.mirror.show_taps":
                if let b = boolValue(value) { policy.mirrorShowTaps = b }
            case "relay.calls.enabled":
                if let b = boolValue(value) { policy.incomingCallsEnabled = b }
            default:
                break
            }
        }
    }

    private func applyButtonClicked(actionId: String) async throws {
        if actionId == "relay.pairing.open" {
            _ = try await engine.execute(.openPairingWindow)
            return
        }
        if actionId == "relay.pairing.close" {
            _ = try await engine.execute(.closePairingWindow)
            return
        }
        if actionId == "relay.security.copy_fingerprint" {
            if case .hostStatus(let status) = try await engine.execute(.getHostStatus) {
                let text = status.formattedFingerprint.isEmpty ? status.fingerprint : status.formattedFingerprint
                if !text.isEmpty {
                    copyToPasteboard(text)
                    settingsStatusNotice = "Copied Mac fingerprint (\(text))."
                }
            }
            return
        }
        if actionId == "relay.clipboard.clear" {
            let target = try await resolvedTarget()
            if let target {
                _ = try? await engine.execute(.clearClipboardHistory(target: .device(target)))
            }
            settingsStatusNotice = "Clipboard history cleared."
            return
        }
        if actionId.hasPrefix("relay.device.default.") {
            let deviceId = String(actionId.dropFirst("relay.device.default.".count))
            _ = try? await engine.execute(.setDefaultDevice(deviceId: deviceId))
            settingsStore.update { $0.selectedDeviceId = deviceId }
            return
        }
        if actionId.hasPrefix("relay.device.ring.") {
            let deviceId = String(actionId.dropFirst("relay.device.ring.".count))
            _ = try? await engine.execute(.ring(target: .device(deviceId), start: true))
            settingsStatusNotice = "Ringing device."
            return
        }
        if actionId.hasPrefix("relay.wallpaper.sync_live.") {
            let deviceId = String(actionId.dropFirst("relay.wallpaper.sync_live.".count))
            if let entity = await engine.registry.entity(id: deviceId) {
                let result = await entity.extensions.syncLiveWallpaperViaAdb()
                settingsStatusNotice = result.message
            }
            return
        }
        if actionId.hasPrefix("relay.device.forget.") {
            let deviceId = String(actionId.dropFirst("relay.device.forget.".count))
            _ = try? await engine.execute(.forgetDevice(deviceId: deviceId))
            if settingsStore.current.selectedDeviceId == deviceId {
                settingsStore.update { $0.selectedDeviceId = nil }
            }
            return
        }
        if actionId.hasPrefix("relay.notifications.unmute.") {
            let pkg = String(actionId.dropFirst("relay.notifications.unmute.".count))
            if let target = try await resolvedTarget() {
                _ = try? await engine.execute(.muteNotificationApp(deviceId: target, packageName: pkg, muted: false))
            }
            return
        }
        if actionId == "relay.photos.cache_clear" {
            await clearPhotoCacheNow()
            settingsStatusNotice = "Photo cache cleared."
            return
        }
        if actionId.hasPrefix("relay.mac_shares.toggle.") {
            let shareId = String(actionId.dropFirst("relay.mac_shares.toggle.".count))
            await toggleMacSharedFolderMode(id: shareId)
            return
        }
        if actionId.hasPrefix("relay.mac_shares.remove.") {
            let shareId = String(actionId.dropFirst("relay.mac_shares.remove.".count))
            await removeMacSharedFolder(id: shareId)
            return
        }
    }

    private func applyFormSubmitted(actionId: String, values: [String: Any]) async throws {
        if actionId == "relay.notifications.mute_add" {
            let pkg = (values["package"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !pkg.isEmpty, let target = try await resolvedTarget() else { return }
            _ = try? await engine.execute(.muteNotificationApp(deviceId: target, packageName: pkg, muted: true))
            settingsStatusNotice = "Muted notifications from \(pkg)."
        }
    }

    private func mutateActivePolicy(_ update: (inout DevicePolicy) -> Void) async throws {
        let persistent = settingsStore.current
        let devices = await engine.currentSnapshots()
        let targetId = resolvedTargetId(from: persistent, devices: devices)

        var policy: DevicePolicy
        if let targetId, let entity = await engine.registry.entity(id: targetId) {
            policy = await entity.record.policy
        } else {
            policy = persistent.defaultPolicy
        }

        update(&policy)
        settingsStore.update { $0.defaultPolicy = policy }

        if let targetId {
            _ = try? await engine.execute(.updateDevicePolicy(deviceId: targetId, policy: policy))
        }
    }

    private func resolvedTarget() async throws -> String? {
        let devices = await engine.currentSnapshots()
        return resolvedTargetId(from: settingsStore.current, devices: devices)
    }

    private func addMacSharedFolder(path: String, mode: MacFolderAccessMode) async {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let normalized = URL(fileURLWithPath: trimmed).standardizedFileURL.path(percentEncoded: false)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: normalized, isDirectory: &isDir), isDir.boolValue else {
            settingsStatusNotice = "Selected path is not a folder."
            return
        }
        let name = URL(fileURLWithPath: normalized).lastPathComponent
        let updated = settingsStore.update { persistent in
            if let idx = persistent.macSharedFolders.firstIndex(where: { $0.path == normalized }) {
                let existing = persistent.macSharedFolders[idx]
                persistent.macSharedFolders[idx] = MacSharedFolder(
                    id: existing.id,
                    path: normalized,
                    displayName: existing.displayName,
                    accessMode: mode
                )
            } else {
                persistent.macSharedFolders.append(
                    MacSharedFolder(
                        id: UUID().uuidString.lowercased(),
                        path: normalized,
                        displayName: name.isEmpty ? "Folder" : name,
                        accessMode: mode
                    )
                )
            }
        }
        await syncMacSharedFolders(updated.macSharedFolders)
        settingsStatusNotice = "Shared '\(name)' as \(mode == .writeOnly ? "Write-Only" : "Read-Only")."
    }

    private func toggleMacSharedFolderMode(id: String) async {
        var toggledName: String?
        var newMode: MacFolderAccessMode?
        let updated = settingsStore.update { persistent in
            guard let idx = persistent.macSharedFolders.firstIndex(where: { $0.id == id }) else { return }
            let current = persistent.macSharedFolders[idx]
            let nextMode: MacFolderAccessMode = (current.accessMode == .readOnly) ? .writeOnly : .readOnly
            toggledName = current.displayName
            newMode = nextMode
            persistent.macSharedFolders[idx] = MacSharedFolder(
                id: current.id,
                path: current.path,
                displayName: current.displayName,
                accessMode: nextMode
            )
        }
        guard let toggledName, let newMode else { return }
        await syncMacSharedFolders(updated.macSharedFolders)
        settingsStatusNotice = "'\(toggledName)' is now \(newMode == .writeOnly ? "Write-Only" : "Read-Only")."
    }

    private func removeMacSharedFolder(id: String) async {
        var removedName: String?
        let updated = settingsStore.update { persistent in
            if let idx = persistent.macSharedFolders.firstIndex(where: { $0.id == id }) {
                removedName = persistent.macSharedFolders[idx].displayName
                persistent.macSharedFolders.remove(at: idx)
            }
        }
        guard let removedName else { return }
        await syncMacSharedFolders(updated.macSharedFolders)
        settingsStatusNotice = "Stopped sharing '\(removedName)'."
    }

    private func syncMacSharedFolders(_ folders: [MacSharedFolder]) async {
        _ = try? await engine.execute(.setMacSharedFolders(folders: folders))
    }

    private func boolValue(_ value: Any?) -> Bool? {
        if let b = value as? Bool { return b }
        if let n = value as? NSNumber { return n.boolValue }
        if let s = value as? String { return (s as NSString).boolValue }
        return nil
    }

    private func intValue(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let d = value as? Double { return Int(d) }
        if let s = value as? String { return Int(s) }
        return nil
    }

    private func stringValue(_ value: Any?) -> String? {
        if let s = value as? String { return s }
        if let n = value as? NSNumber { return n.stringValue }
        return nil
    }
}
