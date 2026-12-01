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
        default:
            if let data = try? JSONEncoder().encode(payload) {
                print(String(decoding: data, as: UTF8.self))
            }
        }
    }
}
