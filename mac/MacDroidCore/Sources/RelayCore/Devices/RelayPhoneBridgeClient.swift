import CoreGraphics
import Foundation
import ImageIO
import MacDroidCore
import UniformTypeIdentifiers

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

    public func syncLiveWallpaperViaAdb() async -> (synced: Bool, message: String) {
        guard let adbBin = Self.resolveAdbBinary() else {
            await refreshWallpaper()
            return (false, "ADB binary not found on Mac. Tap Capture Live Wallpaper in Archipelago on your phone.")
        }

        let devicesOut = await Self.runAdb(binary: adbBin, arguments: ["devices"])
        let hasConnectedTarget = devicesOut
            .split(whereSeparator: \.isNewline)
            .dropFirst()
            .contains { line in
                let parts = line.split(whereSeparator: \.isWhitespace)
                return parts.count >= 2 && parts[1] == "device"
            }

        if !hasConnectedTarget, let host = adb?.ip, !host.isEmpty {
            let port = adb?.connectPort ?? 5555
            _ = await Self.runAdb(binary: adbBin, arguments: ["connect", "\(host):\(port)"])
        }

        let recheck = await Self.runAdb(binary: adbBin, arguments: ["devices"])
        let connectedSerial = recheck
            .split(whereSeparator: \.isNewline)
            .dropFirst()
            .compactMap { line -> String? in
                let parts = line.split(whereSeparator: \.isWhitespace)
                guard parts.count >= 2, parts[1] == "device" else { return nil }
                return String(parts[0])
            }
            .first

        guard let serial = connectedSerial else {
            await refreshWallpaper()
            return (false, "ADB is not connected yet. Pair Wireless Debugging first or tap Capture Live Wallpaper on your phone.")
        }

        let windowState = await Self.runAdb(binary: adbBin, arguments: ["-s", serial, "shell", "dumpsys", "window"])
        if windowState.contains("mShowingLockscreen=true")
            || windowState.contains("isStatusBarKeyguard=true")
            || windowState.contains("mDreamingLockscreen=true") {
            return (false, "Unlock your phone screen first, then click Sync Live Wallpaper again (or tap Capture Live Wallpaper in Archipelago on your phone).")
        }

        _ = await Self.runAdb(binary: adbBin, arguments: [
            "-s", serial, "shell", "am", "start",
            "-n", "com.archipelago.app/dev.macdroid.app.platform.wallpaper.WallpaperCaptureActivity",
            "--ez", "adb_capture", "true",
        ])
        try? await Task.sleep(for: .milliseconds(700))
        let pngData = await Self.runAdbData(binary: adbBin, arguments: ["-s", serial, "exec-out", "screencap", "-p"])
        _ = await Self.runAdb(binary: adbBin, arguments: [
            "-s", serial, "shell", "am", "start",
            "-n", "com.archipelago.app/dev.macdroid.app.platform.wallpaper.WallpaperCaptureActivity",
            "--ez", "dismiss", "true",
        ])

        guard !pngData.isEmpty, let savedPath = persistDownscaledWallpaperData(pngData) else {
            await refreshWallpaper()
            return (false, "Screencap returned empty image. Tap Capture Live Wallpaper on your phone.")
        }

        wallpaperImagePath = savedPath
        let updated = WallpaperUpdated(
            sha256: "\(Date().timeIntervalSince1970)",
            width: 360,
            height: 760,
            mime: "image/jpeg",
            base64Data: nil,
            primaryHex: wallpaper?.primaryHex ?? "#1E222A",
            secondaryHex: wallpaper?.secondaryHex,
            tertiaryHex: wallpaper?.tertiaryHex
        )
        wallpaper = updated
        onExtensionEvent(.wallpaperUpdated(updated, imagePath: savedPath))
        onStateChange()
        return (true, "Synced live wallpaper from connected phone via ADB.")
    }

    private func resolveConnectedAdbTarget() async -> (adbBin: String, serial: String)? {
        guard let adbBin = Self.resolveAdbBinary() else {
            return nil
        }
        let devicesOut = await Self.runAdb(binary: adbBin, arguments: ["devices"])
        var serial = devicesOut
            .split(whereSeparator: \.isNewline)
            .dropFirst()
            .compactMap { line -> String? in
                let parts = line.split(whereSeparator: \.isWhitespace)
                guard parts.count >= 2, parts[1] == "device" else { return nil }
                return String(parts[0])
            }
            .first

        if serial == nil, let host = adb?.ip, !host.isEmpty {
            let port = adb?.connectPort ?? 5555
            _ = await Self.runAdb(binary: adbBin, arguments: ["connect", "\(host):\(port)"])
            let recheck = await Self.runAdb(binary: adbBin, arguments: ["devices"])
            serial = recheck
                .split(whereSeparator: \.isNewline)
                .dropFirst()
                .compactMap { line -> String? in
                    let parts = line.split(whereSeparator: \.isWhitespace)
                    guard parts.count >= 2, parts[1] == "device" else { return nil }
                    return String(parts[0])
                }
                .first
        }

        guard let connectedSerial = serial else { return nil }
        return (adbBin, connectedSerial)
    }

    /// Reads Android's system "Show taps" developer indicator (`settings get system show_touches`).
    public func getAndroidShowTouches() async -> Bool? {
        guard let target = await resolveConnectedAdbTarget() else { return nil }
        let out = await Self.runAdb(
            binary: target.adbBin,
            arguments: ["-s", target.serial, "shell", "settings", "get", "system", "show_touches"]
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        if out == "1" { return true }
        if out == "0" { return false }
        return nil
    }

    /// Updates Android's system "Show taps" developer indicator (`settings put system show_touches`).
    public func setAndroidShowTouches(_ enabled: Bool) async -> Bool {
        guard let target = await resolveConnectedAdbTarget() else { return false }
        let value = enabled ? "1" : "0"
        _ = await Self.runAdb(
            binary: target.adbBin,
            arguments: ["-s", target.serial, "shell", "settings", "put", "system", "show_touches", value]
        )
        return (await getAndroidShowTouches()) == enabled
    }

    public func capturePhoneScreenshot(to destinationFolder: URL) async -> (savedPath: String?, pngData: Data?, message: String) {
        guard Self.resolveAdbBinary() != nil else {
            return (nil, nil, "ADB unavailable on Mac. Enable Wireless Debugging to grab screenshots.")
        }
        guard let target = await resolveConnectedAdbTarget() else {
            return (nil, nil, "Connect ADB / Wireless Debugging first to grab a phone screenshot.")
        }

        let pngData = await Self.runAdbData(binary: target.adbBin, arguments: ["-s", target.serial, "exec-out", "screencap", "-p"])
        let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        guard pngData.count > 64, pngData.starts(with: pngSignature) else {
            return (nil, nil, "Screenshot did not return a valid PNG image from device.")
        }
        let fm = FileManager.default
        try? fm.createDirectory(at: destinationFolder, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let baseName = "Phone-Screenshot-\(formatter.string(from: Date())).png"
        let fileName = FileNaming.unique(baseName) { candidate in
            fm.fileExists(atPath: destinationFolder.appending(path: candidate).path(percentEncoded: false))
        }
        let destURL = destinationFolder.appending(path: fileName)
        let stagingURL = fm.temporaryDirectory.appending(path: "relay-screencap-\(UUID().uuidString.lowercased()).png")
        do {
            // Write to system temp first, then move into destinationFolder so Foundation's `.atomic`
            // never drops `.sb-*` / `.dat.nosync*` staging files inside `~/Downloads`.
            try pngData.write(to: stagingURL)
            if fm.fileExists(atPath: destURL.path(percentEncoded: false)) {
                try? fm.removeItem(at: destURL)
            }
            do {
                try fm.moveItem(at: stagingURL, to: destURL)
            } catch {
                try fm.copyItem(at: stagingURL, to: destURL)
                try? fm.removeItem(at: stagingURL)
            }
            return (destURL.path(percentEncoded: false), pngData, "Saved \(fileName) to \(destinationFolder.lastPathComponent).")
        } catch {
            try? fm.removeItem(at: stagingURL)
            return (nil, nil, "Failed saving screenshot: \(error.localizedDescription)")
        }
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

    private func persistDownscaledWallpaperData(_ rawData: Data) -> String? {
        guard let source = CGImageSourceCreateWithData(rawData as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        let maxW = 360.0
        let maxH = 760.0
        let scale = min(maxW / Double(cgImage.width), maxH / Double(cgImage.height), 1.0)
        let targetW = max(1, Int((Double(cgImage.width) * scale).rounded()))
        let targetH = max(1, Int((Double(cgImage.height) * scale).rounded()))
        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: targetW,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: targetW * 4,
            space: srgb,
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        guard let scaled = ctx.makeImage() else { return nil }

        let target = stateDirectory.appending(path: "wallpaper.jpg")
        try? FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
        guard let dest = CGImageDestinationCreateWithURL(
            target as CFURL,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.88]
        CGImageDestinationAddImage(dest, scaled, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return target.path(percentEncoded: false)
    }

    private static func runAdb(binary: String, arguments: [String]) async -> String {
        let data = await runAdbData(binary: binary, arguments: arguments)
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private final class ResumeOnceBox: @unchecked Sendable {
        private let lock = NSLock()
        private var finished = false
        private let continuation: CheckedContinuation<Data, Never>
        init(_ continuation: CheckedContinuation<Data, Never>) { self.continuation = continuation }
        func finish(with data: Data) {
            lock.lock()
            let shouldResume = !finished
            if shouldResume { finished = true }
            lock.unlock()
            if shouldResume { continuation.resume(returning: data) }
        }
    }

    private static func runAdbData(binary: String, arguments: [String]) async -> Data {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: binary)
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            let box = ResumeOnceBox(continuation)
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 10.0) {
                if process.isRunning { process.terminate() }
                box.finish(with: Data())
            }
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try process.run()
                    // Drain stdout BEFORE waitUntilExit so outputs > 64 KB (e.g. screencap PNG) never fill the pipe buffer and deadlock.
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    box.finish(with: data)
                } catch {
                    box.finish(with: Data())
                }
            }
        }
    }
}
