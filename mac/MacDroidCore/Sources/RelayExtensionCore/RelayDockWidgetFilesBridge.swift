import AppKit
import Foundation
import MacDroidCore
import RelayCore

extension RelayExtensionController {
    var macRootBasePath: String {
        if let firstShare = settingsStore.current.macSharedFolders.first {
            return firstShare.path
        }
        return NSHomeDirectory() + "/Downloads"
    }

    var macCanGoBackComputed: Bool {
        let current = URL(fileURLWithPath: macCurrentPath, isDirectory: true).standardizedFileURL.path(percentEncoded: false)
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).standardizedFileURL.path(percentEncoded: false)
        return current != "/" && current != home
    }

    func refreshMacDirectoryIfActive() async {
        guard activeDockTab == .files, activeFilesSubTab == .folders else { return }
        await loadMacDirectory(path: macCurrentPath)
    }

    func loadMacDirectory(path: String) async {
        macLoading = true
        macError = nil
        let targetURL = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        var isDir: ObjCBool = false
        let fm = FileManager.default
        let resolvedURL: URL
        if fm.fileExists(atPath: targetURL.path(percentEncoded: false), isDirectory: &isDir), isDir.boolValue {
            resolvedURL = targetURL
        } else {
            resolvedURL = URL(fileURLWithPath: macRootBasePath, isDirectory: true).standardizedFileURL
        }

        do {
            let urls = try fm.contentsOfDirectory(
                at: resolvedURL,
                includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            )
            let mapped: [RelayMacFileEntry] = urls.compactMap { url in
                let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
                let dir = vals?.isDirectory ?? false
                let size = dir ? Int64(0) : Int64(vals?.fileSize ?? 0)
                return RelayMacFileEntry(
                    name: url.lastPathComponent,
                    path: url.path(percentEncoded: false),
                    isDirectory: dir,
                    size: size
                )
            }.sorted { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
            macCurrentPath = resolvedURL.path(percentEncoded: false)
            macEntries = mapped
            macError = nil
        } catch {
            macError = error.localizedDescription
        }
        macLoading = false
        try? await publishDockWidget()
    }

    func transferSftpFileToMac(deviceId: String, remotePath: String, move: Bool) async {
        guard let entity = await engine.registry.entity(id: deviceId) else { return }
        guard let sftp = await entity.extensions.currentState.sftp, sftp.enabled else {
            dockStatusNotice = "Phone SFTP server is off."
            try? await publishDockWidget()
            return
        }
        let destRoot = URL(fileURLWithPath: macCurrentPath, isDirectory: true)
        do {
            let localURL = try await RelaySftpClient.downloadFile(
                host: sftp.host,
                port: sftp.port,
                remotePath: remotePath,
                to: destRoot
            )
            if move {
                try await RelaySftpClient.removeFile(host: sftp.host, port: sftp.port, remotePath: remotePath)
                await loadSftpDirectory(deviceId: deviceId, path: sftpCurrentPath)
                dockStatusNotice = "Moved \(localURL.lastPathComponent) to \(destRoot.lastPathComponent)."
            } else {
                dockStatusNotice = "Copied \(localURL.lastPathComponent) to \(destRoot.lastPathComponent)."
            }
            await loadMacDirectory(path: macCurrentPath)
        } catch {
            dockStatusNotice = "\(move ? "Move" : "Copy") failed: \(error.localizedDescription)"
            try? await publishDockWidget()
        }
    }

    func transferMacFileToPhone(deviceId: String, localPath: String, move: Bool) async {
        let localURL = URL(fileURLWithPath: localPath)
        guard FileManager.default.fileExists(atPath: localURL.path(percentEncoded: false)) else {
            dockStatusNotice = "Source file not found."
            try? await publishDockWidget()
            return
        }
        guard let entity = await engine.registry.entity(id: deviceId) else { return }
        if let sftp = await entity.extensions.currentState.sftp, sftp.enabled, !sftp.readOnly {
            do {
                _ = try await RelaySftpClient.uploadFile(
                    host: sftp.host,
                    port: sftp.port,
                    localURL: localURL,
                    remoteDirectory: sftpCurrentPath
                )
                if move {
                    try? FileManager.default.removeItem(at: localURL)
                    await loadMacDirectory(path: macCurrentPath)
                    dockStatusNotice = "Moved \(localURL.lastPathComponent) to phone."
                } else {
                    dockStatusNotice = "Copied \(localURL.lastPathComponent) to phone."
                }
                await loadSftpDirectory(deviceId: deviceId, path: sftpCurrentPath)
                return
            } catch {
                dockStatusNotice = "SFTP \(move ? "move" : "copy") failed: \(error.localizedDescription)"
                try? await publishDockWidget()
                return
            }
        }

        _ = try? await engine.execute(.sendFiles(target: .device(deviceId), paths: [localURL.path(percentEncoded: false)]))
        if move {
            dockStatusNotice = "Sent \(localURL.lastPathComponent) to phone (enable writable SFTP for delete-after-move)."
        } else {
            dockStatusNotice = "Sent \(localURL.lastPathComponent) to phone."
        }
        try? await publishDockWidget()
    }

    func grabPhoneScreenshot(deviceId: String) async {
        guard let entity = await engine.registry.entity(id: deviceId) else { return }
        let policy = await entity.record.policy
        let destRoot = (policy.receiveFolderPath?.isEmpty == false)
            ? URL(fileURLWithPath: policy.receiveFolderPath!, isDirectory: true)
            : URL(fileURLWithPath: NSHomeDirectory() + "/Downloads", isDirectory: true)
        let result = await entity.extensions.capturePhoneScreenshot(to: destRoot)
        if let pngData = result.pngData,
           ProcessInfo.processInfo.environment["RELAY_DISABLE_PASTEBOARD"] != "1" {
            await MainActor.run {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setData(pngData, forType: .png)
            }
        }
        if let savedPath = result.savedPath {
            let savedURL = URL(fileURLWithPath: savedPath)
            let attrsSize = (try? FileManager.default.attributesOfItem(atPath: savedPath)[.size] as? NSNumber)?.int64Value
            let byteCount = attrsSize ?? Int64(result.pngData?.count ?? 0)
            await recordCapturedMediaFile(url: savedURL, byteCount: byteCount, mime: "image/png", statusMessage: result.message)
        } else {
            dockStatusNotice = result.message
        }
        await loadMacDirectory(path: macCurrentPath)
        try? await publishDockWidget(force: true)
    }

    /// Surfaces saved phone screenshots and mirror recordings in Files -> Transfers and honors Auto-Open.
    public func recordCapturedMediaFile(
        url savedURL: URL,
        byteCount: Int64,
        mime: String,
        statusMessage: String? = nil
    ) async {
        let savedPath = savedURL.path(percentEncoded: false)
        let prefix = mime.hasPrefix("video/") ? "rec-" : "scr-"
        let now = Date()
        let record = TransferRecord(
            id: "\(prefix)\(UUID().uuidString.lowercased())",
            direction: .fromPhone,
            name: savedURL.lastPathComponent,
            size: byteCount,
            mime: mime,
            phase: .done,
            bytesDone: byteCount,
            folder: savedURL.deletingLastPathComponent(),
            savedURL: savedURL,
            createdAt: now,
            updatedAt: now,
            purpose: .cameraCapture
        )
        recentScreenshotTransfers.insert(record, at: 0)
        if recentScreenshotTransfers.count > 10 {
            recentScreenshotTransfers = Array(recentScreenshotTransfers.prefix(10))
        }
        if settingsStore.current.autoOpenCapturedMedia,
           autoOpenedCapturePaths.insert(savedPath).inserted {
            openFileURL(savedURL)
        }
        if let statusMessage {
            dockStatusNotice = statusMessage
        } else {
            dockStatusNotice = "Saved \(savedURL.lastPathComponent)."
        }
        await loadMacDirectory(path: macCurrentPath)
        try? await publishDockWidget(force: true)
    }

    func openDockTransferFile(encodedPath: String) async {
        guard let path = RelayDockWidgetBuilder.decodeSftpActionPath(encodedPath) else { return }
        guard FileManager.default.fileExists(atPath: path) else {
            dockStatusNotice = "Saved file is no longer available on disk."
            return
        }
        openFileURL(URL(fileURLWithPath: path))
    }
}
