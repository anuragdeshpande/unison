import Foundation
import Testing
@testable import MacDroidCore
@testable import RelayCore

@Suite struct RelayControlAndCLITests {
    @Test func cliParserCoversAllParitySubcommandsAndDeviceTargeting() throws {
        // Global targeting flags + parity domains
        #expect(try RelayCLIParser.parse(["status"]) == .command(
            command: .getHostStatus,
            stateDir: RelayCLIParser.defaultStateDirectory(),
            json: false
        ))

        if case .command(let cmd, _, let json) = try RelayCLIParser.parse(["--json", "pair", "open"]) {
            #expect(json == true)
            #expect(cmd == .openPairingWindow)
        } else {
            Issue.record("Expected pair open command")
        }

        if case .command(let cmd, _, _) = try RelayCLIParser.parse(["--all", "files", "send", "/tmp/a.txt", "/tmp/b.txt"]) {
            #expect(cmd == .sendFiles(target: .all, paths: ["/tmp/a.txt", "/tmp/b.txt"]))
        } else {
            Issue.record("Expected --all files send")
        }

        if case .command(let cmd, _, _) = try RelayCLIParser.parse(["--device", "Pixel 9", "ring", "start"]) {
            #expect(cmd == .ring(target: .named("Pixel 9"), start: true))
        } else {
            Issue.record("Expected --device ring start")
        }

        if case .command(let cmd, _, _) = try RelayCLIParser.parse(["notifications", "reply", "dev1", "k1", "Hello", "there"]) {
            #expect(cmd == .replyNotification(deviceId: "dev1", key: "k1", text: "Hello there"))
        } else {
            Issue.record("Expected notifications reply")
        }

        if case .command(let cmd, _, _) = try RelayCLIParser.parse(["clipboard", "send", "copied", "text"]) {
            #expect(cmd == .sendClipboardText(target: .default, text: "copied text"))
        } else {
            Issue.record("Expected clipboard send")
        }

        if case .command(let cmd, _, _) = try RelayCLIParser.parse(["calls", "dial", "+15551234567"]) {
            #expect(cmd == .dial(target: .default, number: "+15551234567"))
        } else {
            Issue.record("Expected calls dial")
        }

        if case .command(let cmd, _, _) = try RelayCLIParser.parse(["media", "seek", "42000"]) {
            #expect(cmd == .mediaCommand(target: .default, command: .seek, positionMs: 42000))
        } else {
            Issue.record("Expected media seek")
        }

        if case .command(let cmd, _, _) = try RelayCLIParser.parse(["link", "open", "https://example.com"]) {
            #expect(cmd == .openLink(target: .default, url: "https://example.com"))
        } else {
            Issue.record("Expected link open")
        }

        if case .command(let cmd, _, _) = try RelayCLIParser.parse(["mirror", "start", "dev1", "--max-size", "1280", "--fps", "30", "--no-audio"]) {
            #expect(cmd == .startMirror(deviceId: "dev1", maxSize: 1280, fps: 30, audio: false))
        } else {
            Issue.record("Expected mirror start")
        }

        if case .command(let cmd, _, _) = try RelayCLIParser.parse(["photos", "query", "dev1", "--album", "Camera", "--kind", "videos"]) {
            #expect(cmd == .queryPhotos(deviceId: "dev1", albumId: "Camera", kind: .videos))
        } else {
            Issue.record("Expected photos query")
        }

        if case .daemon(let port, let controlPort, _, let bonjour) = try RelayCLIParser.parse(["daemon", "--port", "9001", "--control-port", "9002", "--no-bonjour"]) {
            #expect(port == 9001 && controlPort == 9002 && !bonjour)
        } else {
            Issue.record("Expected daemon operation")
        }

        #expect(throws: RelayCLIError.self) {
            _ = try RelayCLIParser.parse(["unknown-subcommand"])
        }
    }

    @Test func localControlServerEnforcesBearerAuthAndExecutesFullMultiDeviceCLIFlow() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "relay-control-e2e-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let macFP = String(repeating: "c", count: 64)
        let engine = RelayEngine(
            store: InMemoryDeviceStore(),
            macName: "Control Test Mac",
            appVersion: "1.0.0",
            stateRoot: root,
            hostFingerprint: macFP
        )
        let sim = SimulatedTransportAdapter(registry: engine.registry)
        await engine.addAdapter(sim)
        _ = try await engine.start()

        // Pair & connect 2 simulated phones
        let wA = await engine.registry.openPairingWindow()
        let fpA = String(repeating: "a", count: 64)
        _ = try await engine.registry.completePairing(code: wA.code, fingerprint: fpA, deviceName: "Work Android", model: "Pixel 9")
        let recA = try #require(await engine.registry.device(forFingerprint: fpA))
        let peerA = try await sim.connect(fingerprint: fpA, deviceName: "Work Android", features: ProtocolInfo.features)

        let wB = await engine.registry.openPairingWindow()
        let fpB = String(repeating: "b", count: 64)
        _ = try await engine.registry.completePairing(code: wB.code, fingerprint: fpB, deviceName: "Personal iPhone", model: "iPhone 17")
        let recB = try #require(await engine.registry.device(forFingerprint: fpB))
        let peerB = try await sim.connect(fingerprint: fpB, deviceName: "Personal iPhone", features: [Feature.files, Feature.clipboard, Feature.links, Feature.notifications])

        let server = RelayControlServer(engine: engine, stateDirectory: root)
        let endpoint = try await server.start()

        // Verify control.json exists with 0600 permissions
        let controlFileURL = ControlEndpointRecord.fileURL(in: root)
        let attrs = try FileManager.default.attributesOfItem(atPath: controlFileURL.path(percentEncoded: false))
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)

        // Verify unauthorized request is rejected (401)
        let badClient = RelayControlClient(endpoint: ControlEndpointRecord(host: endpoint.host, port: endpoint.port, token: "wrong-token", pid: 1))
        await #expect(throws: RelayControlClientError.unauthorized) {
            _ = try await badClient.status()
        }

        // Load authorized client from stateDirectory (as `relay` CLI does)
        let client = try RelayControlClient.fromStateDirectory(root)
        let health = try await client.health()
        #expect(health.ok)

        // Execute parsed CLI commands end-to-end over HTTP JSON
        if case .command(let statusCmd, _, _) = try RelayCLIParser.parse(["status"]) {
            let res = try await client.execute(statusCmd)
            #expect(res.ok)
            if case .hostStatus(let hostStatus) = res.result {
                #expect(hostStatus.fingerprint == macFP)
            } else {
                Issue.record("Expected hostStatus result")
            }
        }

        if case .command(let pairCmd, _, _) = try RelayCLIParser.parse(["pair", "open"]) {
            let res = try await client.execute(pairCmd)
            #expect(res.ok)
            if case .pairingOpened(let info) = res.result {
                #expect(info.qrDataURL?.hasPrefix("data:image/png;base64,") == true)
            } else {
                Issue.record("Expected pairingOpened result")
            }
        }

        // Multi-device file send via CLI parser -> Control API
        let tempFile = root.appending(path: "report.pdf")
        try Data("pdf-bytes".utf8).write(to: tempFile)
        if case .command(let sendCmd, _, _) = try RelayCLIParser.parse(["--all", "files", "send", tempFile.path()]) {
            let res = try await client.execute(sendCmd)
            #expect(res.ok)
            if case .queuedTransfers(let map) = res.result {
                #expect(map[recA.id]?.count == 1)
                #expect(map[recB.id]?.count == 1)
            } else {
                Issue.record("Expected queuedTransfers")
            }
        }

        // Push a notification on Phone A, then list & reply via CLI Control API
        try peerA.sendToMac(.notificationPosted(NotificationPosted(
            key: "msg-1", packageName: "com.chat", appName: "Chat",
            title: "Alice", text: "Ping", postedAt: 500, actions: [], canReply: true, iconHash: "", isUpdate: false
        )))
        try? await Task.sleep(for: .milliseconds(40))

        if case .command(let listNotifCmd, _, _) = try RelayCLIParser.parse(["--device", "Work Android", "notifications", "list"]) {
            let res = try await client.execute(listNotifCmd)
            if case .notifications(let map) = res.result {
                #expect(map[recA.id]?.count == 1)
            } else {
                Issue.record("Expected notifications result")
            }
        }

        if case .command(let replyCmd, _, _) = try RelayCLIParser.parse(["notifications", "reply", recA.id, "msg-1", "Pong"]) {
            let res = try await client.execute(replyCmd)
            #expect(res.ok)
        }

        // Targeted ring on Phone A only
        if case .command(let ringCmd, _, _) = try RelayCLIParser.parse(["--device", "Work Android", "ring", "start"]) {
            let res = try await client.execute(ringCmd)
            #expect(res.ok)
        }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(peerA.sentFromMac().contains { if case .deviceRing(let r) = $0 { return r.action == .start }; return false })
        #expect(!peerB.sentFromMac().contains { if case .deviceRing = $0 { return true }; return false })

        // Verify recent events feed
        let recent = try await client.recentEvents()
        #expect(recent.contains { $0.kind == "notificationShow" && $0.deviceId == recA.id })

        await server.stop()
        #expect(!FileManager.default.fileExists(atPath: controlFileURL.path(percentEncoded: false)))
        await engine.stop()
    }
}
