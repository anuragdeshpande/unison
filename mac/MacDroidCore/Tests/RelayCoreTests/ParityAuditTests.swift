import Foundation
import Testing
@testable import MacDroidCore
@testable import RelayCore

@Suite struct ParityAuditTests {
    @Test func parityCatalogCoversAllLegacyDomainsWithZeroGaps() {
        let requiredDomains: Set<String> = [
            "Pairing", "Security", "Files", "Notifications",
            "Clipboard", "Calls", "Mirror", "Photos",
            "Extras", "Settings", "MenuBarShell"
        ]
        let coveredDomains = Set(RelayParityCatalog.allEntries.map(\.domain))
        #expect(requiredDomains.isSubset(of: coveredDomains))
        for entry in RelayParityCatalog.allEntries {
            #expect(!entry.legacyFiles.isEmpty)
            #expect(!entry.apiCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(!entry.archipelagoSurface.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    @Test func qrCodeRendererProducesValidBase64PNGDataURL() throws {
        let invite = PairingInvite(
            host: "192.168.1.42",
            port: 8443,
            fingerprint: String(repeating: "a", count: 64),
            code: "MZXW6YTBOI======",
            name: "Relay Mac"
        )
        let dataURL = try #require(QRCodeRenderer.dataURL(for: invite.uri))
        #expect(dataURL.hasPrefix("data:image/png;base64,"))
        let base64 = String(dataURL.dropFirst("data:image/png;base64,".count))
        let png = try #require(Data(base64Encoded: base64))
        // PNG magic header: 89 50 4E 47
        #expect(Array(png.prefix(4)) == [0x89, 0x50, 0x4E, 0x47])
    }

    @Test func headlessEngineCoversAllParityCommandsEndToEnd() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "relay-parity-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let fp = String(repeating: "f", count: 64)
        let macFP = String(repeating: "c", count: 64)
        let engine = RelayEngine(
            store: InMemoryDeviceStore(),
            macName: "Relay Mac",
            appVersion: "1.0.0",
            stateRoot: root,
            hostFingerprint: macFP
        )
        let sim = SimulatedTransportAdapter(registry: engine.registry)
        await engine.addAdapter(sim)
        _ = try await engine.start()

        // 1. Pairing window + QR data URL + Host Status
        let openRes = try await engine.execute(.openPairingWindow)
        guard case .pairingOpened(let info) = openRes else {
            Issue.record("Expected .pairingOpened")
            return
        }
        #expect(info.fingerprint == macFP)
        #expect(info.inviteURI?.hasPrefix("macdroid://pair?") == true)
        #expect(info.qrDataURL?.hasPrefix("data:image/png;base64,") == true)

        let hostStatusRes = try await engine.execute(.getHostStatus)
        guard case .hostStatus(let hostStatus) = hostStatusRes else {
            Issue.record("Expected .hostStatus")
            return
        }
        #expect(hostStatus.fingerprint == macFP)
        #expect(hostStatus.activePairing?.code == info.code)

        // Pair & connect simulated phone
        let paired = try await engine.registry.completePairing(
            code: info.code,
            fingerprint: fp,
            deviceName: "Pixel 9",
            model: "Pixel 9"
        )
        let record = try #require(await engine.registry.device(forFingerprint: fp))
        let peer = try await sim.connect(fingerprint: fp, deviceName: paired.name, features: ProtocolInfo.features)

        // 2. Notifications + clearAllNotifications
        try peer.sendToMac(.notificationPosted(NotificationPosted(
            key: "k1", packageName: "com.test", appName: "Test",
            title: "Hi", text: "Body", postedAt: 10, actions: [],
            canReply: true, iconHash: "", isUpdate: false
        )))
        var notificationArrived = false
        for _ in 0..<25 {
            if case .notifications(let map) = try await engine.execute(.listNotifications(target: .device(record.id))),
               (map[record.id]?.count ?? 0) > 0 {
                notificationArrived = true
                break
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(notificationArrived)
        _ = try await engine.execute(.clearAllNotifications(target: .device(record.id)))
        if case .notifications(let map) = try await engine.execute(.listNotifications(target: .device(record.id))) {
            #expect(map[record.id]?.count == 0)
        }

        // 3. Clipboard broadcast + copy + resend
        await engine.broadcastLocalClipboard(.text("hello-relay"), changeCount: 42)
        var clipboardItemId: String?
        for _ in 0..<25 {
            if case .clipboard(let clipMap) = try await engine.execute(.listClipboardHistory(target: .device(record.id))),
               let itemId = clipMap[record.id]?.items.first?.id {
                clipboardItemId = itemId
                break
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        if let itemId = clipboardItemId {
            _ = try await engine.execute(.copyClipboardItem(deviceId: record.id, itemId: itemId))
            _ = try await engine.execute(.resendClipboardItem(deviceId: record.id, itemId: itemId))
        } else {
            Issue.record("Expected clipboard item after broadcastLocalClipboard")
        }

        // 4. Extras + Calls + Mirror + Photos parity commands
        if case .extras(let extrasMap) = try await engine.execute(.getExtrasState(target: .device(record.id))) {
            #expect(extrasMap[record.id]?.connected == true)
        }
        _ = try await engine.execute(.clearCallNotice(deviceId: record.id))
        if case .mirrorState(_, let mState) = try await engine.execute(.getMirrorState(deviceId: record.id)) {
            #expect(mState.connected == true)
        }
        if case .mirrorInputSent(let sent) = try await engine.execute(.sendMirrorInput(deviceId: record.id, input: .requestKeyframe)) {
            #expect(sent == true)
        }
        _ = try await engine.execute(.loadMorePhotos(deviceId: record.id))
        _ = try await engine.execute(.requestPhotoThumbnails(deviceId: record.id, ids: ["101"]))

        await engine.stop()
    }
}
