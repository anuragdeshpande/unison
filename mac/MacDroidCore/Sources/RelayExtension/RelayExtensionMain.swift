import AppKit
import Foundation
import MacDroidCore
import RelayCore
import RelayExtensionCore

@main
enum RelayExtensionMain {
    static func main() {
        let env = ProcessInfo.processInfo.environment
        let disableNetwork = env["RELAY_DISABLE_NETWORK"] == "1"
        let headless = (disableNetwork || env["RELAY_HEADLESS"] == "1") && env["RELAY_RUN_APPKIT_LOOP"] != "1"

        if headless {
            let done = DispatchSemaphore(value: 0)
            Task.detached(priority: .userInitiated) {
                let exitCode = await runExtensionLifecycle(headless: true, env: env)
                done.signal()
                if exitCode != 0 {
                    Foundation.exit(exitCode)
                }
            }
            done.wait()
            return
        }

        // Start AppKit OUTSIDE MainActor.run / DispatchQueue.main so @MainActor tasks
        // from detached IPC & WebSocket tasks drain normally on CFRunLoop ticks.
        _ = MainActor.assumeIsolated {
            NSApplication.shared.setActivationPolicy(.accessory)
        }
        Task.detached(priority: .userInitiated) {
            let exitCode = await runExtensionLifecycle(headless: false, env: env)
            DispatchQueue.main.async {
                if exitCode != 0 {
                    Foundation.exit(exitCode)
                }
                NSApplication.shared.terminate(nil)
            }
        }
        MainActor.assumeIsolated {
            NSApplication.shared.run()
        }
    }

    private static func runExtensionLifecycle(headless: Bool, env: [String: String]) async -> Int32 {
        let disableNetwork = env["RELAY_DISABLE_NETWORK"] == "1"
        let useEphemeralIdentity = env["RELAY_EPHEMERAL_IDENTITY"] == "1" || disableNetwork
        let stateRoot: URL = {
            if let override = env["RELAY_STATE_DIR"], !override.isEmpty {
                return URL(fileURLWithPath: override, isDirectory: true)
            }
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support", directoryHint: .isDirectory)
            return base
                .appending(path: "Archipelago", directoryHint: .isDirectory)
                .appending(path: "Extensions", directoryHint: .isDirectory)
                .appending(path: RelayExtensionMetadata.extensionId, directoryHint: .isDirectory)
        }()
        let macName = Host.current().localizedName ?? "Mac"

        do {
            try FileManager.default.createDirectory(at: stateRoot, withIntermediateDirectories: true)
            let identity: Identity = try {
                if useEphemeralIdentity {
                    return try Identity.generate(commonName: macName)
                }
                return try FileIdentityStore(directory: stateRoot).loadOrCreate(commonName: macName)
            }()

            let siblingRelay = Bundle.main.executableURL?
                .deletingLastPathComponent()
                .appending(path: "relay")
            let relayBinaryPath: String = {
                if let siblingRelay, FileManager.default.isExecutableFile(atPath: siblingRelay.path) {
                    return siblingRelay.path
                }
                return "/usr/local/bin/relay"
            }()

            let pasteboardBridge = await MainActor.run {
                RelayPasteboardBridge(
                    disabled: disableNetwork || env["RELAY_DISABLE_PASTEBOARD"] == "1"
                )
            }
            let store = JSONDeviceStore(directory: stateRoot)
            let engine = RelayEngine(
                store: store,
                macName: macName,
                appVersion: "0.1.0",
                stateRoot: stateRoot,
                hostFingerprint: identity.fingerprint,
                applyClipboard: { content in
                    await pasteboardBridge.apply(content)
                }
            )
            if !disableNetwork {
                await MainActor.run {
                    pasteboardBridge.startPolling { content, changeCount in
                        Task {
                            await engine.broadcastLocalClipboard(content, changeCount: changeCount)
                        }
                    }
                }
            }

            if !disableNetwork {
                let adapter = UnisonLanMtlsAdapter(
                    identity: identity,
                    router: engine.registry,
                    macName: macName
                )
                await engine.addAdapter(adapter)
            }

            let controllerHook = RecordingHook()
            let launcher: any RelayAuxiliarySurfaceLauncher = headless
                ? NoopRelayAuxiliarySurfaceLauncher()
                : LiveRelayAuxiliarySurfaceLauncher(engine: engine) { url, byteCount in
                    Task {
                        await controllerHook.controller?.recordCapturedMediaFile(
                            url: url,
                            byteCount: byteCount,
                            mime: "video/mp4"
                        )
                    }
                }

            let controller = RelayExtensionController(
                engine: engine,
                stateRoot: stateRoot,
                networkEnabled: !disableNetwork,
                startControlServer: !disableNetwork,
                auxiliaryLauncher: launcher,
                relayBinaryPath: relayBinaryPath
            )
            controllerHook.controller = controller

            try await controller.start()

            while let frame = try RelayIPCFraming.readFrame(from: .standardInput) {
                try await controller.handleFrame(frame)
            }
            await MainActor.run {
                pasteboardBridge.stopPolling()
            }
            await controller.stop()
            return 0
        } catch {
            fputs("[RelayExtension] fatal error: \(error)\n", stderr)
            return 1
        }
    }
}

private final class RecordingHook: @unchecked Sendable {
    var controller: RelayExtensionController?
}
