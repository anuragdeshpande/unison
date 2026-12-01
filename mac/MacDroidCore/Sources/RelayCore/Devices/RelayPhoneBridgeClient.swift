import Foundation
import MacDroidCore

/// Snapshot of an active or recently finished Finder remote photo capture request.
public struct RelayCaptureSession: Codable, Equatable, Identifiable, Sendable {
    public var id: String { requestId }
    public let requestId: String
    public let deviceId: String
    public let destinationFolder: String
    public var state: CameraCaptureState
    public var transferId: String?
    public var savedPath: String?
    public var message: String?

    public init(
        requestId: String,
        deviceId: String,
        destinationFolder: String,
        state: CameraCaptureState,
        transferId: String? = nil,
        savedPath: String? = nil,
        message: String? = nil
    ) {
        self.requestId = requestId
        self.deviceId = deviceId
        self.destinationFolder = destinationFolder
        self.state = state
        self.transferId = transferId
        self.savedPath = savedPath
        self.message = message
    }
}

/// Snapshot of per-device Relay v2 capabilities (Wallpaper, SFTP, Webcam, Wireless Debugging).
public struct DeviceExtensionsSnapshot: Codable, Equatable, Sendable {
    public var wallpaper: WallpaperUpdated?
    public var wallpaperImagePath: String?
    public var sftp: SftpStatus?
    public var webcam: WebcamState
    public var adb: AdbStatus?
    public var activeCapture: RelayCaptureSession?

    public init(
        wallpaper: WallpaperUpdated? = nil,
        wallpaperImagePath: String? = nil,
        sftp: SftpStatus? = nil,
        webcam: WebcamState = WebcamState(active: false),
        adb: AdbStatus? = nil,
        activeCapture: RelayCaptureSession? = nil
    ) {
        self.wallpaper = wallpaper
        self.wallpaperImagePath = wallpaperImagePath
        self.sftp = sftp
        self.webcam = webcam
        self.adb = adb
        self.activeCapture = activeCapture
    }
}

/// Per-device actor managing v2 phone extensions (Finder Camera Capture, Wallpaper, SFTP, Webcam, ADB).
public actor RelayPhoneBridgeClient {
    private let deviceId: String
    private let stateDirectory: URL
    private let transfers: TransferManager
    private let send: @Sendable (Message) async throws -> Void
    private let onExtensionEvent: @Sendable (RelayEventKind) -> Void
    private let onStateChange: @Sendable () -> Void

    private var wallpaper: WallpaperUpdated?
    private var wallpaperImagePath: String?
    private var sftp: SftpStatus?
    private var webcam = WebcamState(active: false)
    private var adb: AdbStatus?
    private var macSharedFolders: [MacSharedFolder] = []
    private var captures: [String: RelayCaptureSession] = [:]
    private var tasks: [Task<Void, Never>] = []

    public init(
        deviceId: String,
        stateDirectory: URL,
        transfers: TransferManager,
        send: @escaping @Sendable (Message) async throws -> Void,
        onExtensionEvent: @escaping @Sendable (RelayEventKind) -> Void,
        onStateChange: @escaping @Sendable () -> Void
    ) {
        self.deviceId = deviceId
        self.stateDirectory = stateDirectory
        self.transfers = transfers
        self.send = send
        self.onExtensionEvent = onExtensionEvent
        self.onStateChange = onStateChange
    }

    public func attach(to hub: ConnectionHub) {
        guard tasks.isEmpty else { return }
        let messages = hub.messages
        tasks.append(Task { [weak self] in
            for await message in messages {
                await self?.handle(message)
            }
        })
        let statuses = hub.statusUpdates
        tasks.append(Task { [weak self] in
            for await status in statuses {
                if case .connected = status {
                    await self?.pushMacSharedRoots()
                }
            }
        })
        let transferEvents = transfers.events
        tasks.append(Task { [weak self] in
            for await event in transferEvents {
                if case .received(let record) = event, record.purpose == .cameraCapture {
                    await self?.handleCapturedPhotoReceived(record)
                }
            }
        })
    }

    public func shutdown() {
        for task in tasks { task.cancel() }
        tasks.removeAll()
    }

    public var currentState: DeviceExtensionsSnapshot {
        let activeCapture = captures.values.sorted { $0.requestId > $1.requestId }.first
        return DeviceExtensionsSnapshot(
            wallpaper: wallpaper,
            wallpaperImagePath: wallpaperImagePath,
            sftp: sftp,
            webcam: webcam,
            adb: adb,
            activeCapture: activeCapture
        )
    }

    // MARK: - Outbound Mac -> Phone Actions

    public func requestCameraCapture(destinationFolder: String, lens: CameraLens? = .back) async throws -> RelayCaptureSession {
        let requestId = "cap-\(UUID().uuidString.lowercased())"
        let folderURL = URL(fileURLWithPath: destinationFolder, isDirectory: true)
        await transfers.expectCameraCapture(requestId: requestId, destinationFolder: folderURL)
        let session = RelayCaptureSession(
            requestId: requestId,
            deviceId: deviceId,
            destinationFolder: destinationFolder,
            state: .openingCamera,
            transferId: requestId,
            message: "Opening camera on phone…"
        )
        captures[requestId] = session
        onExtensionEvent(.cameraCaptureUpdated(session))
        onStateChange()
        try await send(.cameraCaptureRequest(CameraCaptureRequest(
            requestId: requestId,
            destinationHint: folderURL.lastPathComponent,
            lens: lens
        )))
        return session
    }

    public func cancelCameraCapture(requestId: String) async {
        await transfers.forgetCameraCapture(requestId: requestId)
        if var session = captures[requestId] {
            session.state = .cancelled
            session.message = "Cancelled"
            captures[requestId] = session
            onExtensionEvent(.cameraCaptureUpdated(session))
            onStateChange()
        }
        try? await send(.cameraCaptureCancel(CameraCaptureCancel(requestId: requestId)))
    }

    public func refreshWallpaper() async {
        try? await send(.wallpaperGet)
    }

    public func setSftpEnabled(_ enable: Bool) async {
        try? await send(.sftpControl(SftpControl(enable: enable)))
    }

    public func setMacSharedFolders(_ folders: [MacSharedFolder]) async {
        macSharedFolders = folders
        await pushMacSharedRoots()
    }

    public func pushMacSharedRoots() async {
        let roots = MacSharedFilesPolicy.protocolRoots(from: macSharedFolders)
        try? await send(.macFilesRootsList(MacSharedRoots(roots: roots)))
    }

    public func startWebcam(lens: CameraLens? = .back, width: Int = 1280, height: Int = 720, fps: Int = 30) async {
        try? await send(.webcamStart(WebcamStart(lens: lens, width: width, height: height, fps: fps)))
    }

    public func stopWebcam() async {
        try? await send(.webcamStop)
    }

    public func configureWebcam(lens: CameraLens? = nil, torch: Bool? = nil) async {
        try? await send(.webcamConfig(WebcamConfig(lens: lens, torch: torch)))
    }

    public func refreshAdbStatus() async {
        try? await send(.adbRefresh)
    }

    public func openAdbSetupOnPhone() async {
        try? await send(.adbOpenSetup)
    }

    public func pairAndConnectAdb(
        ip: String? = nil,
        pairingPort: Int? = nil,
        code: String? = nil,
        connectPort: Int? = nil,
        notifyPhone: Bool = true
    ) async -> String {
        let host = ip ?? adb?.ip ?? ""
        guard !host.isEmpty else { return "Phone Wi-Fi IP unavailable. Ensure phone is connected." }
        let adbBin = Self.resolveAdbBinary() ?? "adb"
        var outputs: [String] = []
        if let pairingPort, let code, !code.isEmpty {
            if notifyPhone {
                try? await send(.adbPairCode(AdbPairCode(ip: host, pairingPort: pairingPort, code: code)))
            }
            let pairOut = await Self.runAdb(binary: adbBin, arguments: ["pair", "\(host):\(pairingPort)", code])
            outputs.append("pair: \(pairOut)")
        }
        var targetConnectPort = connectPort ?? adb?.connectPort
        if targetConnectPort == nil {
            let mdnsOut = await Self.runAdb(binary: adbBin, arguments: ["mdns", "services"])
            targetConnectPort = Self.parseMdnsConnectPort(from: mdnsOut, host: host)
        }
        if let port = targetConnectPort {
            let connOut = await Self.runAdb(binary: adbBin, arguments: ["connect", "\(host):\(port)"])
            outputs.append("connect: \(connOut)")
        }
        return outputs.isEmpty ? "No pairing or connect port advertised yet." : outputs.joined(separator: " | ")
    }

    // MARK: - Inbound Phone -> Mac Handling

    private func handle(_ message: Message) async {
        switch message {
        case .cameraCaptureStatus(let body):
            var session = captures[body.requestId] ?? RelayCaptureSession(
                requestId: body.requestId,
                deviceId: deviceId,
                destinationFolder: stateDirectory.path(percentEncoded: false),
                state: body.state
            )
            session.state = body.state
            if let tid = body.transferId { session.transferId = tid }
            session.message = body.message
            captures[body.requestId] = session
            onExtensionEvent(.cameraCaptureUpdated(session))
            onStateChange()

        case .wallpaperUpdated(let body):
            wallpaper = body
            wallpaperImagePath = persistWallpaperImage(body)
            onExtensionEvent(.wallpaperUpdated(body, imagePath: wallpaperImagePath))
            onStateChange()

        case .sftpStatus(let body):
            sftp = body
            onExtensionEvent(.sftpStatusUpdated(body))
            onStateChange()

        case .webcamState(let body):
            webcam = body
            onExtensionEvent(.webcamStateUpdated(body))
            onStateChange()

        case .adbStatus(let body):
            adb = body
            onExtensionEvent(.adbStatusUpdated(body))
            onStateChange()

        case .adbPairCode(let body):
            _ = await pairAndConnectAdb(
                ip: body.ip,
                pairingPort: body.pairingPort,
                code: body.code,
                connectPort: adb?.connectPort,
                notifyPhone: false
            )
            await refreshAdbStatus()
            onStateChange()

        case .macFilesRootsGet:
            await pushMacSharedRoots()

        case .macFilesList(let req):
            let response = MacSharedFilesPolicy.listEntries(
                rootId: req.rootId,
                relativePath: req.path,
                folders: macSharedFolders
            )
            try? await send(.macFilesEntries(response))

        case .macFilesPull(let req):
            if let url = MacSharedFilesPolicy.resolvePullFileURL(
                rootId: req.rootId,
                relativePath: req.path,
                folders: macSharedFolders
            ) {
                _ = await transfers.send(files: [url])
            }

        case .macFilesUploadTarget(let target):
            let destURL = MacSharedFilesPolicy.resolveWriteTargetURL(
                rootId: target.rootId,
                relativePath: target.path,
                folders: macSharedFolders
            )
            await transfers.setPendingSharedUploadFolder(destURL)

        default:
            break
        }
    }

    private func handleCapturedPhotoReceived(_ record: TransferRecord) {
        let saved = record.savedURL?.path(percentEncoded: false)
        let key = captures.keys.first { captures[$0]?.transferId == record.id || $0 == record.id }
            ?? captures.keys.sorted(by: >).first
        if let key, var session = captures[key] {
            session.state = .completed
            session.savedPath = saved
            session.message = "Saved \(record.name)"
            captures[key] = session
            onExtensionEvent(.cameraCaptureUpdated(session))
            onStateChange()
        } else if let saved {
            let fallbackSession = RelayCaptureSession(
                requestId: record.id,
                deviceId: deviceId,
                destinationFolder: URL(fileURLWithPath: saved).deletingLastPathComponent().path(percentEncoded: false),
                state: .completed,
                transferId: record.id,
                savedPath: saved,
                message: "Saved \(record.name)"
            )
            captures[record.id] = fallbackSession
            onExtensionEvent(.cameraCaptureUpdated(fallbackSession))
            onStateChange()
        }
    }

    private func persistWallpaperImage(_ body: WallpaperUpdated) -> String? {
        guard let b64 = body.base64Data,
              let data = Data(base64Encoded: b64, options: .ignoreUnknownCharacters),
              !data.isEmpty else {
            return nil
        }
        let target = stateDirectory.appending(path: "wallpaper.jpg")
        try? FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
        do {
            try data.write(to: target, options: .atomic)
            return target.path(percentEncoded: false)
        } catch {
            return nil
        }
    }

    static func parseMdnsConnectPort(from output: String, host: String) -> Int? {
        for line in output.split(whereSeparator: \.isNewline) where line.contains("_adb-tls-connect._tcp") {
            let text = String(line)
            if !host.isEmpty && !text.contains(host) { continue }
            if let colonRange = text.range(of: ":", options: .backwards) {
                let tail = text[colonRange.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
                let digits = tail.prefix { $0.isNumber }
                if let port = Int(digits), port > 0 {
                    return port
                }
            }
        }
        return nil
    }

    private static func resolveAdbBinary() -> String? {
        let homeAdb = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Android/sdk/platform-tools/adb").path(percentEncoded: false)
        for path in ["/opt/homebrew/bin/adb", "/usr/local/bin/adb", homeAdb] {
            if FileManager.default.isExecutableFile(atPath: path) {
                return path
            }
        }
        return nil
    }

    private static func runAdb(binary: String, arguments: [String]) async -> String {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: binary)
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            process.terminationHandler = { _ in
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                continuation.resume(returning: text.isEmpty ? "exit \(process.terminationStatus)" : text)
            }
            do {
                try process.run()
            } catch {
                continuation.resume(returning: error.localizedDescription)
            }
        }
    }
}
