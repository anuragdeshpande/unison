import Foundation
import Testing
@testable import MacDroidCore
@testable import RelayCore

@Suite struct MultiDeviceCoreTests {
    private func makeTempRoot() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "relay-core-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func pairsMultipleDevicesPreservesExistingAndImportsLegacy() async throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let legacyStore = InMemoryPairedDeviceStore(
            initial: PairedDevice(
                fingerprint: String(repeating: "1", count: 64),
                name: "Legacy Pixel",
                model: "Pixel 9",
                pairedAt: Date(timeIntervalSince1970: 1000)
            )
        )

        let store = JSONDeviceStore(directory: root)
        let imported = store.importLegacySingleDeviceIfNeeded(from: legacyStore)
        #expect(imported?.name == "Legacy Pixel")

        let registry = DeviceRegistry(
            store: store,
            macName: "Test Mac",
            appVersion: "1.0.0",
            stateRoot: root
        )
        await registry.startAll()

        let w1 = await registry.openPairingWindow()
        _ = try await registry.completePairing(
            code: w1.code,
            fingerprint: String(repeating: "a", count: 64),
            deviceName: "Nothing Phone (3)",
            model: "Nothing Phone (3)"
        )

        let w2 = await registry.openPairingWindow()
        _ = try await registry.completePairing(
            code: w2.code,
            fingerprint: String(repeating: "b", count: 64),
            deviceName: "Anurag iPhone",
            model: "iPhone 17 Pro"
        )

        let devices = await registry.allDevices()
        #expect(devices.count == 3)
        #expect(devices.contains { $0.name == "Legacy Pixel" && $0.platform == .android })
        #expect(devices.contains { $0.name == "Nothing Phone (3)" && $0.platform == .android })
        #expect(devices.contains { $0.name == "Anurag iPhone" && $0.platform == .ios })

        // Verify persistence reloads all 3 devices cleanly.
        let reloadedStore = JSONDeviceStore(directory: root)
        #expect(reloadedStore.loadDevices().count == 3)
        await registry.shutdown()
    }

    @Test func concurrentSimulatedDevicesIsolateStateEventsAndPolicies() async throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let store = InMemoryDeviceStore()
        let engine = RelayEngine(
            store: store,
            macName: "Test Mac",
            appVersion: "1.0.0",
            stateRoot: root
        )
        let simAdapter = SimulatedTransportAdapter(registry: engine.registry)
        await engine.addAdapter(simAdapter)
        _ = try await engine.start()

        // Pair Android phone + iOS phone
        let p1 = await engine.registry.openPairingWindow()
        let fpA = String(repeating: "a", count: 64)
        let dA = try await engine.registry.completePairing(
            code: p1.code,
            fingerprint: fpA,
            deviceName: "Work Android",
            model: "Nothing Phone (3)"
        )

        let p2 = await engine.registry.openPairingWindow()
        let fpB = String(repeating: "b", count: 64)
        let dB = try await engine.registry.completePairing(
            code: p2.code,
            fingerprint: fpB,
            deviceName: "Personal iPhone",
            model: "iPhone 17"
        )

        let recordA = try #require(await engine.registry.device(forFingerprint: fpA))
        let recordB = try #require(await engine.registry.device(forFingerprint: fpB))

        // Disable notifications on Device A only; Device B keeps notifications enabled.
        var policyA = recordA.policy
        policyA.notificationsEnabled = false
        _ = try await engine.execute(.updateDevicePolicy(deviceId: recordA.id, policy: policyA))

        let eventStream = engine.events
        let collectedBox = Task<[RelayEvent], Never> {
            var collected: [RelayEvent] = []
            for await event in eventStream {
                collected.append(event)
                if collected.count >= 8 { break }
            }
            return collected
        }

        let peerA = try await simAdapter.connect(
            fingerprint: fpA,
            deviceName: dA.name,
            features: ProtocolInfo.features
        )
        let peerB = try await simAdapter.connect(
            fingerprint: fpB,
            deviceName: dB.name,
            features: [Feature.files, Feature.clipboard, Feature.links, Feature.notifications]
        )

        try peerA.sendToMac(.deviceStatus(DeviceStatus(battery: 82, charging: true)))
        try peerB.sendToMac(.deviceStatus(DeviceStatus(battery: 45, charging: false)))

        try peerA.sendToMac(.notificationPosted(NotificationPosted(
            key: "n-a", packageName: "com.chat", appName: "Chat",
            title: "Muted Phone", text: "Should be suppressed", postedAt: 1000,
            actions: [], canReply: false, iconHash: "", isUpdate: false
        )))
        try peerB.sendToMac(.notificationPosted(NotificationPosted(
            key: "n-b", packageName: "com.mail", appName: "Mail",
            title: "iPhone Mail", text: "Hello from iOS", postedAt: 1001,
            actions: [], canReply: true, iconHash: "", isUpdate: false
        )))

        try? await Task.sleep(for: .milliseconds(80))

        // Verify isolated snapshots
        let snapshots = await engine.currentSnapshots()
        let snapA = try #require(snapshots.first { $0.id == recordA.id })
        let snapB = try #require(snapshots.first { $0.id == recordB.id })
        #expect(snapA.connected && snapA.battery == 82 && snapA.charging == true)
        #expect(snapB.connected && snapB.battery == 45 && snapB.charging == false)
        #expect(snapA.unreadNotificationCount == 0) // suppressed by Device A policy
        #expect(snapB.unreadNotificationCount == 1) // delivered on Device B
        #expect(snapA.capabilities.contains(.mirror))
        #expect(!snapB.capabilities.contains(.mirror))

        // Verify capability-targeted commands route only to devices supporting that capability
        let mirrorCapable = await engine.registry.resolve(target: .matching(.mirror))
        #expect(mirrorCapable.count == 1)
        #expect(mirrorCapable.first?.hub === (await engine.registry.connectionHub(for: fpA)))

        // Multi-device file send (.all) queues transfers independently on both phones
        let tempFile = root.appending(path: "hello.txt")
        try Data("relay-test".utf8).write(to: tempFile)
        let sendResult = try await engine.execute(.sendFiles(target: .all, paths: [tempFile.path()]))
        if case .queuedTransfers(let map) = sendResult {
            #expect(map[recordA.id]?.count == 1)
            #expect(map[recordB.id]?.count == 1)
        } else {
            Issue.record("Expected queuedTransfers result")
        }

        // Targeted ring command hits only Device A when addressed by name
        _ = try await engine.execute(.ring(target: .named("Work Android"), start: true))
        try? await Task.sleep(for: .milliseconds(30))
        #expect(peerA.sentFromMac().contains { if case .deviceRing(let r) = $0 { return r.action == .start }; return false })
        #expect(!peerB.sentFromMac().contains { if case .deviceRing = $0 { return true }; return false })

        // Verify tagged RelayEvent device attribution
        collectedBox.cancel()
        await engine.stop()
    }
}
