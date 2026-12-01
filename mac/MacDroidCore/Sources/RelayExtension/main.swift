import AppKit
import Foundation
import MacDroidCore
import RelayCore
import RelayExtensionCore

@main
enum RelayExtensionMain {
    static func main() async {
        let env = ProcessInfo.processInfo.environment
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
        let disableNetwork = env["RELAY_DISABLE_NETWORK"] == "1"
        let headless = disableNetwork || env["RELAY_HEADLESS"] == "1"
        let useEphemeralIdentity = env["RELAY_EPHEMERAL_IDENTITY"] == "1" || disableNetwork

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

            let store = JSONDeviceStore(directory: stateRoot)
            let engine = RelayEngine(
                store: store,
                macName: macName,
                appVersion: "0.1.0",
                stateRoot: stateRoot,
                hostFingerprint: identity.fingerprint
            )

            if !disableNetwork {
                let adapter = UnisonLanMtlsAdapter(
                    identity: identity,
                    router: engine.registry,
                    macName: macName
                )
                await engine.addAdapter(adapter)
            }

            let launcher: any RelayAuxiliarySurfaceLauncher = headless
                ? NoopRelayAuxiliarySurfaceLauncher()
                : LiveRelayAuxiliarySurfaceLauncher(engine: engine)

            let controller = RelayExtensionController(
                engine: engine,
                stateRoot: stateRoot,
                networkEnabled: !disableNetwork,
                startControlServer: !disableNetwork,
                auxiliaryLauncher: launcher,
                relayBinaryPath: relayBinaryPath
            )

            try await controller.start()

            if headless {
                while let frame = try RelayIPCFraming.readFrame(from: .standardInput) {
                    try await controller.handleFrame(frame)
                }
                await controller.stop()
            } else {
                await MainActor.run {
                    let app = NSApplication.shared
                    app.setActivationPolicy(.accessory)
                }
                Task.detached(priority: .userInitiated) {
                    do {
                        while let frame = try RelayIPCFraming.readFrame(from: .standardInput) {
                            try await controller.handleFrame(frame)
                        }
                        await controller.stop()
                        await MainActor.run { NSApp.terminate(nil) }
                    } catch {
                        fputs("[RelayExtension] ipc error: \(error)\n", stderr)
                        await controller.stop()
                        await MainActor.run { NSApp.terminate(nil) }
                    }
                }
                await MainActor.run {
                    NSApplication.shared.run()
                }
            }
        } catch {
            fputs("[RelayExtension] fatal error: \(error)\n", stderr)
            Foundation.exit(1)
        }
    }
}
