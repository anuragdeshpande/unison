import Foundation
import MacDroidCore
import RelayCore

@main
enum RelayCLI {
    static func main() async {
        do {
            let op = try RelayCLIParser.parse(Array(CommandLine.arguments.dropFirst()))
            switch op {
            case .help:
                print(RelayCLIParser.helpText)
            case .daemon(let port, let controlPort, let stateDir, let advertiseBonjour):
                try await runDaemon(port: port, controlPort: controlPort, stateDir: stateDir, advertiseBonjour: advertiseBonjour)
            case .eventsRecent(let stateDir, let json):
                let client = try RelayControlClient.fromStateDirectory(stateDir)
                let events = try await client.recentEvents()
                if json {
                    try printJSON(events)
                } else {
                    for event in events {
                        print("[\(event.deviceName)] \(event.kind) \(event.detail)")
                    }
                }
            case .finderInstall(let binaryPath, let servicesDir, let stateDirOverride, let json):
                let dir = servicesDir ?? RelayFinderQuickActionInstaller.defaultServicesDirectory()
                let resolvedBinary = binaryPath ?? ProcessInfo.processInfo.arguments.first ?? "relay"
                let wfURL = try RelayFinderQuickActionInstaller.install(
                    relayBinaryPath: resolvedBinary,
                    servicesDirectory: dir,
                    stateDirectory: stateDirOverride
                )
                let capURL = try RelayFinderCaptureQuickActionInstaller.install(
                    relayBinaryPath: resolvedBinary,
                    servicesDirectory: dir,
                    stateDirectory: stateDirOverride
                )
                if json {
                    try printJSON(["installed": "true", "path": wfURL.path(percentEncoded: false), "capturePath": capURL.path(percentEncoded: false)])
                } else {
                    print("Installed Finder Quick Actions:\n  - \(wfURL.path(percentEncoded: false))\n  - \(capURL.path(percentEncoded: false))")
                }
            case .finderUninstall(let servicesDir, let json):
                let dir = servicesDir ?? RelayFinderQuickActionInstaller.defaultServicesDirectory()
                try RelayFinderQuickActionInstaller.uninstall(servicesDirectory: dir)
                try RelayFinderCaptureQuickActionInstaller.uninstall(servicesDirectory: dir)
                if json {
                    try printJSON(["installed": "false"])
                } else {
                    print("Removed Finder Quick Actions")
                }
            case .finderStatus(let servicesDir, let json):
                let dir = servicesDir ?? RelayFinderQuickActionInstaller.defaultServicesDirectory()
                let installed = RelayFinderQuickActionInstaller.isInstalled(in: dir)
                let captureInstalled = RelayFinderCaptureQuickActionInstaller.isInstalled(in: dir)
                let wfPath = RelayFinderQuickActionInstaller.workflowURL(in: dir).path(percentEncoded: false)
                let capPath = RelayFinderCaptureQuickActionInstaller.workflowURL(in: dir).path(percentEncoded: false)
                if json {
                    try printJSON([
                        "installed": installed ? "true" : "false",
                        "captureInstalled": captureInstalled ? "true" : "false",
                        "path": wfPath,
                        "capturePath": capPath,
                    ])
                } else {
                    print("Send to Phone: \(installed ? "Installed (\(wfPath))" : "Not installed")")
                    print("Capture Photo: \(captureInstalled ? "Installed (\(capPath))" : "Not installed")")
                }
            case .finderSend(let target, let paths, let stateDir, let json):
                let report = try RelayFinderSelection.prepare(paths: paths)
                let client = try RelayControlClient.fromStateDirectory(stateDir)
                let response = try await client.execute(.sendFiles(target: target, paths: report.files.map(\.path)))
                guard response.ok else {
                    fputs("Error: \(response.error ?? "Command failed")\n", stderr)
                    Foundation.exit(1)
                }
                var queued: [String: [String]] = [:]
                if case .queuedTransfers(let dict) = response.result {
                    queued = dict
                }
                let result = RelayFinderSendResult(
                    fileCount: report.files.count,
                    totalBytes: report.totalBytes,
                    queuedByDevice: queued,
                    skippedPaths: report.skippedPaths
                )
                if json {
                    try printJSON(result)
                } else {
                    print("Queued \(result.fileCount) file(s) (\(result.totalBytes) bytes) across \(result.queuedByDevice.count) phone(s).")
                }
            case .macSharesList(let stateDir, let json):
                let shares = RelayCLISettingsHelper.loadMacShares(in: stateDir)
                if json {
                    try printJSON(shares)
                } else if shares.isEmpty {
                    print("No Mac folders shared with phone.")
                } else {
                    for s in shares {
                        print("[\(s.accessMode.rawValue)] \(s.displayName) -> \(s.path) (\(s.id))")
                    }
                }
            case .macSharesAdd(let path, let mode, let stateDir, let json):
                let shares = try await RelayCLISettingsHelper.addMacShare(path: path, mode: mode, in: stateDir)
                if json { try printJSON(shares) } else { print("Shared '\(path)' (\(mode.rawValue)).") }
            case .macSharesSetMode(let idOrPath, let mode, let stateDir, let json):
                let shares = try await RelayCLISettingsHelper.setMacShareMode(idOrPath: idOrPath, mode: mode, in: stateDir)
                if json { try printJSON(shares) } else { print("Updated '\(idOrPath)' to \(mode.rawValue).") }
            case .macSharesRemove(let idOrPath, let stateDir, let json):
                let shares = try await RelayCLISettingsHelper.removeMacShare(idOrPath: idOrPath, in: stateDir)
                if json { try printJSON(shares) } else { print("Removed '\(idOrPath)'.") }
            case .photoCacheTTLGet(let stateDir, let json):
                let ttl = RelayCLISettingsHelper.getPhotoCacheTTL(in: stateDir)
                if json { try printJSON(["photoCacheTTLMinutes": ttl]) } else { print("\(ttl) minutes") }
            case .photoCacheTTLSet(let minutes, let stateDir, let json):
                try RelayCLISettingsHelper.setPhotoCacheTTL(minutes, in: stateDir)
                if json { try printJSON(["photoCacheTTLMinutes": minutes]) } else { print("Photo cache TTL set to \(minutes) minutes.") }
            case .command(let command, let stateDir, let json):
                let client = try RelayControlClient.fromStateDirectory(stateDir)
                let response = try await client.execute(command)
                if json {
                    try printJSON(response)
                } else if !response.ok {
                    fputs("Error: \(response.error ?? "Command failed")\n", stderr)
                    Foundation.exit(1)
                } else {
                    printHumanSummary(response)
                }
            }
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            Foundation.exit(1)
        }
    }

    private static func runDaemon(port: Int, controlPort: Int, stateDir: URL, advertiseBonjour: Bool) async throws {
        try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        let store = JSONDeviceStore(directory: stateDir)
        _ = store.importLegacySingleDeviceIfNeeded(from: UserDefaultsPairedDeviceStore())

        let macName = Host.current().localizedName ?? "Relay Mac"
        let identity = try KeychainIdentityStore(service: "dev.macdroid.identity").loadOrCreate(commonName: macName)
        let engine = RelayEngine(
            store: store,
            macName: macName,
            appVersion: "1.0.0",
            stateRoot: stateDir,
            hostFingerprint: identity.fingerprint
        )
        let lanAdapter = UnisonLanMtlsAdapter(
            identity: identity,
            router: engine.registry,
            macName: macName,
            configuration: ServerConfiguration(host: "0.0.0.0", port: port),
            advertiseBonjour: advertiseBonjour
        )
        await engine.addAdapter(lanAdapter)
        _ = try await engine.start()

        let controlServer = RelayControlServer(engine: engine, stateDirectory: stateDir, port: controlPort)
        let controlEndpoint = try await controlServer.start()
        print("Relay daemon listening (control=\(controlEndpoint.host):\(controlEndpoint.port))")

        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
        }
        await controlServer.stop()
        await engine.stop()
    }

    private static func printJSON<T: Encodable>(_ value: T) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(value)
        print(String(decoding: data, as: UTF8.self))
    }

    private static func printHumanSummary(_ response: RelayControlResponse) {
        guard let payload = response.result else {
            print("ok")
            return
        }
        switch payload {
        case .ok:
            print("ok")
        case .hostStatus(let status):
            print("Host: \(status.macName) (\(status.formattedFingerprint))")
            if let pairing = status.activePairing {
                print("Pairing code: \(pairing.displayCode)")
            }
        case .pairingOpened(let info):
            print("Pairing code: \(info.displayCode)")
            if let uri = info.inviteURI {
                print("URI: \(uri)")
            }
        case .devices(let list):
            if list.isEmpty {
                print("No paired devices.")
            } else {
                for d in list {
                    let mark = d.isDefault ? "*" : " "
                    let conn = d.connected ? "connected" : "offline"
                    let bat = d.battery.map { "\($0)%" } ?? "-"
                    print("\(mark) \(d.displayName) [\(d.id)] (\(d.platform.rawValue), \(conn), battery \(bat))")
                }
            }
        case .appIcon(let icon):
            if let icon {
                let name = icon.appName ?? icon.packageName ?? icon.iconHash
                print("\(name): \(icon.filePath) (hash=\(icon.iconHash))")
            } else {
                print("App icon not cached.")
            }
        case .appIcons(_, let icons):
            if icons.isEmpty {
                print("No cached app icons.")
            } else {
                for icon in icons {
                    let name = icon.appName ?? icon.packageName ?? icon.iconHash
                    print("\(name) [\(icon.packageName ?? icon.iconHash)] -> \(icon.filePath)")
                }
            }
        default:
            if let data = try? JSONEncoder().encode(payload) {
                print(String(decoding: data, as: UTF8.self))
            }
        }
    }
}
