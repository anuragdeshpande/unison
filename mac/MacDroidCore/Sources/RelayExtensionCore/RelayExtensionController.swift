import AppKit
import Foundation
import MacDroidCore
import RelayCore

/// Coordinator bridging Archipelago's bidirectional JSON IPC stream to Layer 1 `RelayEngine`
/// and optional `RelayControlServer`.
public actor RelayExtensionController {
    public let engine: RelayEngine
    public let settingsStore: RelayExtensionSettingsStore
    public let writer: RelayIPCWriter
    let stateRoot: URL
    let startControlServer: Bool
    let copyToPasteboard: @Sendable (String) -> Void
    let openFileURL: @Sendable (URL) -> Void
    let revealFileURL: @Sendable (URL) -> Void
    let auxiliaryLauncher: any RelayAuxiliarySurfaceLauncher
    let finderServicesDirectory: URL
    let relayBinaryPath: String

    private var controlServer: RelayControlServer?
    private var networkEnabled: Bool
    private var engineRunning = false
    var eventStreamTask: Task<Void, Never>?
    var liveActivityTokens: [String: RelayLiveActivityAction] = [:]
    var tokenCounter: UInt64 = 0
    var notificationActivityIdsByKey: [String: String] = [:]
    var activeCallActivityIdsByDevice: [String: Set<String>] = [:]
    var lowBatteryAlertedDevices: Set<String> = []
    var permissionWarning: String?
    var settingsStatusNotice: String?
    var dockStatusNotice: String?
    var activeDockTab: RelayDockTab = .phone
    var activeFilesSubTab: RelayFilesSubTab = .folders
    var dockPhotoVisibleLimit: Int = 18
    var photoObserverTasks: [String: Task<Void, Never>] = [:]
    var photoPrefetchedIds: Set<String> = []
    var photoEventPublishTask: Task<Void, Never>?
    var photoCacheExpiryTask: Task<Void, Never>?
    var sftpCurrentPath: String = "/"
    var sftpEntries: [SftpRemoteEntry] = []
    var sftpLoading: Bool = false
    var sftpError: String?
    var sftpSearchQuery: String = ""
    var sftpViewMode: RelayFilesViewMode = .list
    var sftpSortField: RelayFilesSortField = .name
    var sftpSortAscending: Bool = true
    var sftpFoldersFirst: Bool = true
    var macCurrentPath: String = NSHomeDirectory() + "/Downloads"
    var macEntries: [RelayMacFileEntry] = []
    var macLoading: Bool = false
    var macError: String?
    var lastPublishedDockSpecHash: String?
    var didPublishDockFrameInCurrentEvent = false
    var autoOpenedCapturePaths: Set<String> = []
    var recentScreenshotTransfers: [TransferRecord] = []

    public init(
        engine: RelayEngine,
        stateRoot: URL,
        writer: RelayIPCWriter = RelayIPCWriter(),
        networkEnabled: Bool = true,
        startControlServer: Bool = true,
        copyToPasteboard: @escaping @Sendable (String) -> Void = { text in
            if ProcessInfo.processInfo.environment["RELAY_DISABLE_PASTEBOARD"] == "1" {
                return
            }
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(text, forType: .string)
        },
        openFileURL: @escaping @Sendable (URL) -> Void = { url in
            guard ProcessInfo.processInfo.environment["RELAY_DISABLE_WORKSPACE"] != "1" else { return }
            NSWorkspace.shared.open(url)
        },
        revealFileURL: @escaping @Sendable (URL) -> Void = { url in
            guard ProcessInfo.processInfo.environment["RELAY_DISABLE_WORKSPACE"] != "1" else { return }
            NSWorkspace.shared.activateFileViewerSelecting([url])
        },
        auxiliaryLauncher: any RelayAuxiliarySurfaceLauncher = NoopRelayAuxiliarySurfaceLauncher(),
        finderServicesDirectory: URL = RelayFinderQuickActionInstaller.defaultServicesDirectory(),
        relayBinaryPath: String = "/usr/local/bin/relay"
    ) {
        self.engine = engine
        self.stateRoot = stateRoot
        self.settingsStore = RelayExtensionSettingsStore(stateRoot: stateRoot)
        self.writer = writer
        self.networkEnabled = networkEnabled
        self.startControlServer = startControlServer
        self.copyToPasteboard = copyToPasteboard
        self.openFileURL = openFileURL
        self.revealFileURL = revealFileURL
        self.auxiliaryLauncher = auxiliaryLauncher
        self.finderServicesDirectory = finderServicesDirectory
        self.relayBinaryPath = relayBinaryPath
    }

    public func start() async throws {
        try writer.sendHandshake()
        if settingsStore.current.isEnabled {
            try await startRuntimeServices()
        }
        try await publishSettingsPane()
        try await publishDockWidget()
    }

    public func stop() async {
        await stopRuntimeServices()
    }

    public func setEnabled(_ enabled: Bool) async throws {
        settingsStore.update { $0.isEnabled = enabled }
        if enabled {
            permissionWarning = nil
            try await startRuntimeServices()
        } else {
            await stopRuntimeServices()
        }
        try await publishDockWidget()
    }

    public func currentSnapshot() async -> RelaySettingsSnapshot {
        let persistent = settingsStore.current
        let hostResult = try? await engine.execute(.getHostStatus)
        let hostStatus: HostStatusSnapshot
        if case .hostStatus(let status) = hostResult {
            hostStatus = status
        } else {
            hostStatus = HostStatusSnapshot(
                macName: Host.current().localizedName ?? "Mac",
                fingerprint: "",
                formattedFingerprint: "",
                endpoints: [],
                activePairing: nil
            )
        }

        let devices = await engine.currentSnapshots()
        let targetId = resolvedTargetId(from: persistent, devices: devices)

        var activePolicy = persistent.defaultPolicy
        var mutedApps: [PhoneApp] = []
        var clipboardCount = 0

        if let targetId, let entity = await engine.registry.entity(id: targetId) {
            let record = await entity.record
            activePolicy = record.policy
            let notifState = await entity.notifications.state
            mutedApps = notifState.apps
            let clipState = await entity.clipboard.state
            clipboardCount = clipState.items.count
        }

        return RelaySettingsSnapshot(
            isEnabled: persistent.isEnabled,
            hostStatus: hostStatus,
            devices: devices,
            selectedDeviceId: targetId,
            activePolicy: activePolicy,
            mutedApps: mutedApps,
            clipboardItemCount: clipboardCount,
            finderQuickActionInstalled: RelayFinderQuickActionInstaller.isInstalled(in: finderServicesDirectory),
            finderCaptureQuickActionInstalled: RelayFinderCaptureQuickActionInstaller.isInstalled(in: finderServicesDirectory),
            photoCacheTTLMinutes: persistent.photoCacheTTLMinutes,
            autoOpenCapturedMedia: persistent.autoOpenCapturedMedia,
            macSharedFolders: persistent.macSharedFolders,
            permissionWarning: permissionWarning,
            statusNotice: settingsStatusNotice
        )
    }

    public func publishSettingsPane() async throws {
        let snapshot = await currentSnapshot()
        let tree = RelaySettingsPaneBuilder.buildSettingsPane(from: snapshot)
        try writer.sendEvent(method: "set_settings_pane", payload: tree)
    }

    public func handleFrame(_ frame: RelayIPCFrame) async throws {
        switch frame.kind {
        case "handshake", "heartbeat":
            try writer.sendHeartbeatAck(nonce: frame.nonce)

        case "event":
            let payload = frame.payloadDictionary() ?? [:]
            let eventName = (payload["name"] as? String) ?? frame.method ?? ""
            let actionId = (payload["action_id"] as? String)
                ?? (payload["control_id"] as? String)
                ?? (payload["form_id"] as? String)
                ?? (payload["button_id"] as? String)
                ?? ""
            try await handleEvent(name: eventName, actionId: actionId, payload: payload)

        case "action", "request":
            let reqId = frame.requestID ?? ""
            let method = frame.method ?? ""
            try await handleRequest(requestID: reqId, method: method, frame: frame)

        default:
            try writer.sendError(requestID: frame.requestID, message: "unsupported-kind", nonce: frame.nonce)
        }
    }

    func startRuntimeServices() async throws {
        startLiveEventObservation()
        if !engineRunning {
            _ = try await engine.start()
            engineRunning = true
        }
        _ = try? await engine.execute(.setMacSharedFolders(folders: settingsStore.current.macSharedFolders))
        if startControlServer && controlServer == nil {
            let server = RelayControlServer(engine: engine, stateDirectory: stateRoot)
            _ = try await server.start()
            controlServer = server
        }
    }

    func stopRuntimeServices() async {
        stopLiveEventObservation()
        photoEventPublishTask?.cancel()
        photoEventPublishTask = nil
        photoCacheExpiryTask?.cancel()
        photoCacheExpiryTask = nil
        for task in photoObserverTasks.values { task.cancel() }
        photoObserverTasks.removeAll()
        photoPrefetchedIds.removeAll()
        if let server = controlServer {
            await server.stop()
            controlServer = nil
        }
        if engineRunning {
            await engine.stop()
            engineRunning = false
        }
    }

    func resolvedTargetId(
        from persistent: RelayExtensionPersistentSettings,
        devices: [DeviceSnapshot]
    ) -> String? {
        if let selected = persistent.selectedDeviceId,
           devices.contains(where: { $0.id == selected }) {
            return selected
        }
        return devices.first(where: \.isDefault)?.id ?? devices.first?.id
    }
}
