import Foundation
import MacDroidCore
import RelayCore

extension RelayExtensionController {
    public func publishDockWidget() async throws {
        guard settingsStore.current.isEnabled else {
            try writer.sendEvent(method: "clear_dock_widget", payload: [String: Any]())
            return
        }

        let persistent = settingsStore.current
        let devices = await engine.currentSnapshots()
        let targetId = resolvedTargetId(from: persistent, devices: devices)

        var activeExtras: PhoneExtrasState?
        var activeMirror: MirrorState?
        if let targetId, let entity = await engine.registry.entity(id: targetId) {
            activeExtras = await entity.extras.state
            activeMirror = await entity.mirror.state
        }

        let spec = RelayDockWidgetBuilder.buildSpec(from: RelayDockWidgetSnapshot(
            isEnabled: persistent.isEnabled,
            devices: devices,
            selectedDeviceId: targetId,
            activeExtras: activeExtras,
            activeMirror: activeMirror,
            statusMessage: statusNotice
        ))
        try writer.sendEvent(method: "set_dock_widget", payload: spec)
    }

    func refreshDockWidgetIfNeeded(for eventKind: RelayEventKind) {
        switch eventKind {
        case .devicePaired, .deviceForgotten, .connectionChanged,
             .batteryUpdated, .pairingWindowOpened, .pairingWindowClosed:
            Task {
                try? await self.publishSettingsPane()
                try? await self.publishDockWidget()
            }
        case .ringStateChanged, .mediaStateChanged, .mirrorStateChanged:
            Task { try? await self.publishDockWidget() }
        default:
            break
        }
    }

    @discardableResult
    func handleDockValueChanged(actionId: String, value: Any?) async throws -> Bool {
        guard actionId == "relay.dock.select_device" else { return false }
        if let id = (value as? String), !id.isEmpty {
            settingsStore.update { $0.selectedDeviceId = id }
            statusNotice = nil
            try await publishDockWidget()
            try await publishSettingsPane()
        }
        return true
    }

    @discardableResult
    func handleDockButtonClicked(actionId: String) async throws -> Bool {
        if actionId.hasPrefix("relay.dock.mirror.") {
            let deviceId = String(actionId.dropFirst("relay.dock.mirror.".count))
            guard let entity = await engine.registry.entity(id: deviceId) else { return true }
            let mirrorState = await entity.mirror.state
            if mirrorState.isActive {
                _ = try? await engine.execute(.stopMirror(deviceId: deviceId))
                await auxiliaryLauncher.closeMirror(deviceId: deviceId)
                statusNotice = "Screen mirroring stopped."
            } else {
                let policy = await entity.record.policy
                _ = try? await engine.execute(.startMirror(
                    deviceId: deviceId,
                    maxSize: policy.mirrorQuality,
                    fps: policy.mirrorFPS,
                    audio: policy.mirrorAudio
                ))
                _ = await auxiliaryLauncher.open(.mirror(deviceId: deviceId, policy: policy))
                statusNotice = "Mirroring started."
            }
            try await publishDockWidget()
            return true
        }

        if actionId.hasPrefix("relay.dock.ring.") {
            let deviceId = String(actionId.dropFirst("relay.dock.ring.".count))
            guard let entity = await engine.registry.entity(id: deviceId) else { return true }
            let isRinging = await entity.extras.state.ringing
            _ = try? await engine.execute(.ring(target: .device(deviceId), start: !isRinging))
            statusNotice = isRinging ? "Ring stopped." : "Ringing phone."
            try await publishDockWidget()
            return true
        }

        if actionId.hasPrefix("relay.dock.send.") {
            let deviceId = String(actionId.dropFirst("relay.dock.send.".count))
            _ = await auxiliaryLauncher.open(.sendFilePicker(deviceId: deviceId))
            statusNotice = "File picker opened."
            try await publishDockWidget()
            return true
        }

        if actionId.hasPrefix("relay.dock.photos.") {
            let deviceId = String(actionId.dropFirst("relay.dock.photos.".count))
            _ = await auxiliaryLauncher.open(.photos(deviceId: deviceId))
            statusNotice = "Photos opened."
            try await publishDockWidget()
            return true
        }

        if actionId.hasPrefix("relay.dock.media.") {
            let rest = String(actionId.dropFirst("relay.dock.media.".count))
            let parts = rest.split(separator: ".", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { return true }
            let cmdName = parts[0]
            let deviceId = parts[1]
            let kind: MediaCommandKind?
            switch cmdName {
            case "previous": kind = .previous
            case "next": kind = .next
            case "toggle":
                let entity = await engine.registry.entity(id: deviceId)
                let playing = await entity?.extras.state.media.playing ?? false
                kind = playing ? .pause : .play
            default: kind = nil
            }
            if let kind {
                _ = try? await engine.execute(.mediaCommand(target: .device(deviceId), command: kind, positionMs: nil))
                statusNotice = "Media \(kind.rawValue) sent."
                try await publishDockWidget()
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
            statusNotice = "Sent to clipboard."
            try await publishDockWidget()
            return true
        }

        if actionId.hasPrefix("relay.dock.dial.") {
            let deviceId = String(actionId.dropFirst("relay.dock.dial.".count))
            let number = (values["number"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !number.isEmpty else { return true }
            _ = try? await engine.execute(.dial(target: .device(deviceId), number: number))
            statusNotice = "Dialing \(number)."
            try await publishDockWidget()
            return true
        }

        return false
    }
}
