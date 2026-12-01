import Foundation
import MacDroidCore
import NIOConcurrencyHelpers
@testable import RelayCore
@testable import RelayExtensionCore
import XCTest

final class RelayExtensionTests: XCTestCase {
    private var tempDirs: [URL] = []

    override func tearDown() async throws {
        for dir in tempDirs {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDirs.removeAll()
        try await super.tearDown()
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "relay-ext-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirs.append(dir)
        return dir
    }

    private func makeFrameCapture() -> (writer: RelayIPCWriter, popAll: @Sendable () throws -> [[String: Any]]) {
        let buffer = NIOLockedValueBox(Data())
        let writer = RelayIPCWriter { chunk in
            buffer.withLockedValue { $0.append(chunk) }
        }
        let popAll: @Sendable () throws -> [[String: Any]] = {
            let raw = buffer.withLockedValue { data -> Data in
                let copy = data
                data = Data()
                return copy
            }
            var frames: [[String: Any]] = []
            var offset = raw.startIndex
            while offset + 4 <= raw.endIndex {
                let len = Int(raw[offset..<(offset + 4)].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian })
                offset += 4
                let body = raw[offset..<(offset + len)]
                offset += len
                if let obj = try JSONSerialization.jsonObject(with: Data(body)) as? [String: Any] {
                    frames.append(obj)
                }
            }
            return frames
        }
        return (writer, popAll)
    }

    func testHandshakeHeartbeatAndInitialSDUISettings() async throws {
        let stateRoot = try makeTempDir()
        let identity = try Identity.generate(commonName: "Relay Test Mac")
        let engine = RelayEngine(
            store: InMemoryDeviceStore(),
            macName: "Relay Test Mac",
            appVersion: "0.1.0",
            stateRoot: stateRoot,
            hostFingerprint: identity.fingerprint
        )
        let capture = makeFrameCapture()
        let controller = RelayExtensionController(
            engine: engine,
            stateRoot: stateRoot,
            writer: capture.writer,
            networkEnabled: false,
            startControlServer: false,
            copyToPasteboard: { _ in }
        )

        try await controller.start()
        let initial = try capture.popAll()
        XCTAssertEqual(initial.count, 3)
        XCTAssertEqual(initial[2]["method"] as? String, "set_dock_widget")

        // 1. Handshake
        let handshake = initial[0]
        XCTAssertEqual(handshake["kind"] as? String, "handshake")
        XCTAssertEqual(handshake["method"] as? String, "register_extension")
        let hPayload = try XCTUnwrap(handshake["payload"] as? [String: Any])
        XCTAssertEqual(hPayload["name"] as? String, "Relay")
        let surfaces = try XCTUnwrap(hPayload["surfaces"] as? [String])
        XCTAssertTrue(surfaces.contains("settings-pane"))
        XCTAssertTrue(surfaces.contains("live-activity"))
        XCTAssertTrue(surfaces.contains("dock-widget"))

        let credits = try XCTUnwrap(hPayload["credits"] as? [String: Any])
        let basedOn = try XCTUnwrap(credits["based_on"] as? [String: Any])
        XCTAssertEqual(basedOn["repository_url"] as? String, "https://github.com/Venu005/unison")
        XCTAssertEqual(basedOn["license"] as? String, "MIT")

        // 2. Initial SDUI settings pane
        let settingsFrame = initial[1]
        XCTAssertEqual(settingsFrame["method"] as? String, "set_settings_pane")
        let root = try XCTUnwrap(settingsFrame["payload"] as? [String: Any])
        let children = try XCTUnwrap(root["children"] as? [[String: Any]])
        let header = try XCTUnwrap(children.first)
        XCTAssertEqual(header["type"] as? String, "extension_header")
        XCTAssertEqual(header["title"] as? String, "Enable")
        let perms = try XCTUnwrap(header["required_permissions"] as? [[String: Any]])
        XCTAssertEqual(perms.map { $0["kind"] as? String }, ["local_network", "notifications"])

        let sectionIds = children.compactMap { $0["id"] as? String }
        for expected in [
            "section_relay_devices",
            "section_relay_security",
            "section_relay_files",
            "section_relay_notifications",
            "section_relay_clipboard",
            "section_relay_mirror",
            "section_relay_calls",
        ] {
            XCTAssertTrue(sectionIds.contains(expected), "Missing section \(expected)")
        }

        // 3. Heartbeat round-trip
        try await controller.handleFrame(RelayIPCFrame(kind: "heartbeat", nonce: "hb-99"))
        let ackFrames = try capture.popAll()
        XCTAssertEqual(ackFrames.first?["kind"] as? String, "heartbeatAck")
        XCTAssertEqual(ackFrames.first?["nonce"] as? String, "hb-99")

        await controller.stop()
    }

    func testMultiDeviceSDUIMutationsPersistAndTargetSelectedPhone() async throws {
        let stateRoot = try makeTempDir()
        let phoneA = DeviceRecord(id: "phone-a", fingerprint: "fp-a", name: "Pixel 9", model: "Pixel 9")
        let phoneB = DeviceRecord(id: "phone-b", fingerprint: "fp-b", name: "iPhone 16", model: "iPhone 16")
        let store = InMemoryDeviceStore(devices: [phoneA, phoneB], defaultDeviceId: "phone-a")
        let identity = try Identity.generate(commonName: "Relay Multi Mac")

        let engine = RelayEngine(
            store: store,
            macName: "Relay Multi Mac",
            appVersion: "0.1.0",
            stateRoot: stateRoot,
            hostFingerprint: identity.fingerprint
        )
        let capture = makeFrameCapture()
        let copiedBox = NIOLockedValueBox("")
        let controller = RelayExtensionController(
            engine: engine,
            stateRoot: stateRoot,
            writer: capture.writer,
            networkEnabled: false,
            startControlServer: false,
            copyToPasteboard: { text in copiedBox.withLockedValue { $0 = text } }
        )

        try await controller.start()
        _ = try capture.popAll()

        // Pair button opens QR code image
        let pairData = try JSONSerialization.data(withJSONObject: ["name": "button_clicked", "action_id": "relay.pairing.open"])
        try await controller.handleFrame(RelayIPCFrame(kind: "event", method: "button_clicked", payloadData: pairData))
        let pairPane = try XCTUnwrap(
            try capture.popAll()
                .filter { ($0["method"] as? String) == "set_settings_pane" }
                .last?["payload"] as? [String: Any]
        )
        let pairJSON = String(data: try JSONSerialization.data(withJSONObject: pairPane), encoding: .utf8) ?? ""
        XCTAssertTrue(pairJSON.contains("relay_pairing_qr"))
        XCTAssertTrue(pairJSON.contains("data:image\\/png;base64,") || pairJSON.contains("data:image/png;base64,"))

        // Select phone-b and toggle clipboardSendEnabled = false on phone-b ONLY
        let selectData = try JSONSerialization.data(withJSONObject: [
            "name": "value_changed", "control_id": "relay_device_picker", "action_id": "relay.device.select", "value": "phone-b",
        ])
        try await controller.handleFrame(RelayIPCFrame(kind: "event", method: "value_changed", payloadData: selectData))

        let toggleData = try JSONSerialization.data(withJSONObject: [
            "name": "value_changed", "control_id": "relay_clip_send", "action_id": "relay.clipboard.send", "value": false,
        ])
        try await controller.handleFrame(RelayIPCFrame(kind: "event", method: "value_changed", payloadData: toggleData))
        _ = try capture.popAll()

        let maybeEntityA = await engine.registry.entity(id: "phone-a")
        let maybeEntityB = await engine.registry.entity(id: "phone-b")
        let entityA = try XCTUnwrap(maybeEntityA)
        let entityB = try XCTUnwrap(maybeEntityB)
        let policyA = await entityA.record.policy
        let policyB = await entityB.record.policy
        XCTAssertTrue(policyA.clipboardSendEnabled)
        XCTAssertFalse(policyB.clipboardSendEnabled)

        // Verify persisted extension-settings.json on disk
        let reloadedStore = RelayExtensionSettingsStore(stateRoot: stateRoot)
        XCTAssertEqual(reloadedStore.current.selectedDeviceId, "phone-b")
        XCTAssertFalse(reloadedStore.current.defaultPolicy.clipboardSendEnabled)

        // Verify fingerprint copy
        let copyData = try JSONSerialization.data(withJSONObject: ["name": "button_clicked", "action_id": "relay.security.copy_fingerprint"])
        try await controller.handleFrame(RelayIPCFrame(kind: "event", method: "button_clicked", payloadData: copyData))
        XCTAssertEqual(copiedBox.withLockedValue { $0 }, Fingerprint.display(identity.fingerprint))

        // Verify permission-denied fallback notice renders cleanly
        let deniedData = try JSONSerialization.data(withJSONObject: [
            "name": "permission_status_changed", "permission": "local_network", "granted": false,
        ])
        try await controller.handleFrame(RelayIPCFrame(kind: "event", method: "permission_status_changed", payloadData: deniedData))
        let deniedPane = try XCTUnwrap(
            try capture.popAll()
                .filter { ($0["method"] as? String) == "set_settings_pane" }
                .last?["payload"] as? [String: Any]
        )
        let deniedChildren = try XCTUnwrap(deniedPane["children"] as? [[String: Any]])
        XCTAssertTrue(deniedChildren.contains(where: { ($0["id"] as? String) == "relay_permission_callout" }))

        await controller.stop()
    }

    func testFinderQuickActionSDUIToggleInstallsIntoIsolatedServicesDir() async throws {
        let stateRoot = try makeTempDir()
        let servicesDir = try makeTempDir()
        let identity = try Identity.generate(commonName: "Finder SDUI Test")
        let engine = RelayEngine(
            store: InMemoryDeviceStore(),
            macName: "Finder SDUI Test",
            appVersion: "0.1.0",
            stateRoot: stateRoot,
            hostFingerprint: identity.fingerprint
        )
        let capture = makeFrameCapture()
        let controller = RelayExtensionController(
            engine: engine,
            stateRoot: stateRoot,
            writer: capture.writer,
            networkEnabled: false,
            startControlServer: false,
            copyToPasteboard: { _ in },
            finderServicesDirectory: servicesDir,
            relayBinaryPath: "/usr/local/bin/relay"
        )

        try await controller.start()
        _ = try capture.popAll()

        let enableData = try JSONSerialization.data(withJSONObject: [
            "name": "value_changed", "control_id": "relay_files_finder_action", "action_id": "relay.files.finder_quick_action", "value": true,
        ])
        try await controller.handleFrame(RelayIPCFrame(kind: "event", method: "value_changed", payloadData: enableData))
        XCTAssertTrue(RelayFinderQuickActionInstaller.isInstalled(in: servicesDir))

        let disableData = try JSONSerialization.data(withJSONObject: [
            "name": "value_changed", "control_id": "relay_files_finder_action", "action_id": "relay.files.finder_quick_action", "value": false,
        ])
        try await controller.handleFrame(RelayIPCFrame(kind: "event", method: "value_changed", payloadData: disableData))
        XCTAssertFalse(RelayFinderQuickActionInstaller.isInstalled(in: servicesDir))

        await controller.stop()
    }

    func testFileIdentityStorePersistsStableIdentity() throws {
        let dir = try makeTempDir()
        let store = FileIdentityStore(directory: dir)
        let first = try store.loadOrCreate(commonName: "Relay File Identity")
        let second = try store.loadOrCreate(commonName: "Relay File Identity")
        XCTAssertEqual(first.fingerprint, second.fingerprint)
        XCTAssertEqual(first.certificateDER, second.certificateDER)
    }

    func testRedesignedDockWidgetMockupHoverAndAdaptiveSegmentedTabs() throws {
        let singlePhone = DeviceSnapshot(
            id: "pixel-9",
            fingerprint: "aa11",
            name: "Pixel 9 Pro",
            alias: nil,
            displayName: "Pixel 9 Pro",
            model: "Pixel 9",
            platform: .android,
            isDefault: true,
            connected: true,
            battery: 84,
            charging: true,
            capabilities: [.files, .notifications, .clipboard, .calls, .photos, .mirror, .ring],
            activeTransferCount: 0,
            unreadNotificationCount: 1,
            hasActiveCall: false,
            isMirroring: false,
            isRinging: false,
            lastSeenAt: nil
        )
        let secondPhone = DeviceSnapshot(
            id: "galaxy-s25",
            fingerprint: "bb22",
            name: "Galaxy S25",
            alias: nil,
            displayName: "Galaxy S25",
            model: "Samsung Galaxy S25",
            platform: .android,
            isDefault: false,
            connected: true,
            battery: 61,
            charging: false,
            capabilities: [.files, .notifications, .clipboard],
            activeTransferCount: 0,
            unreadNotificationCount: 0,
            hasActiveCall: false,
            isMirroring: false,
            isRinging: false,
            lastSeenAt: nil
        )

        // 1. External mockup catalog never points into bundle assets; uses configured or github raw repo URL
        let cacheDir = try makeTempDir()
        let mockup = DeviceMockupCatalog.resolve(
            model: "Pixel 9",
            platform: .android,
            repoBaseURL: "https://example.com/device-mockups",
            cacheDirectory: cacheDir
        )
        XCTAssertEqual(
            mockup.remoteURL,
            "https://example.com/device-mockups/Android%20Phone/Pixel%209%20Pro%20XL/Pixel%209%20Pro%20XL%20Obsidian.png"
        )
        XCTAssertNil(mockup.localCachedPath)

        // 2. Single-phone vertical expanded shows external mockup + bottom AdaptiveSegmentedPillBar tabs
        let singleSpec = RelayDockWidgetBuilder.buildSpec(from: RelayDockWidgetSnapshot(
            isEnabled: true,
            devices: [singlePhone],
            selectedDeviceId: singlePhone.id,
            activeTab: .notifications,
            mockupRepoBaseURL: "https://example.com/device-mockups"
        ))
        let singleJSON = String(data: try JSONSerialization.data(withJSONObject: singleSpec), encoding: .utf8) ?? ""
        XCTAssertTrue(singleJSON.contains("relay_dock_phone_mockup"))
        XCTAssertFalse(singleJSON.contains("relay_dock_switcher"))
        XCTAssertTrue(singleJSON.contains("relay_dock_hover_battery"))
        XCTAssertTrue(singleJSON.contains("84% ⚡"))
        XCTAssertTrue(singleJSON.contains("relay_dock_bottom_nav"))
        XCTAssertTrue(singleJSON.contains("\"compact_labels\":true"))
        for tab in RelayDockTab.allCases {
            XCTAssertTrue(singleJSON.contains("\"\(tab.rawValue)\""), "Missing Dock tab \(tab.rawValue)")
            XCTAssertTrue(singleJSON.contains("\"\(tab.title)\""), "Missing Dock tab title \(tab.title)")
        }

        // 3. Multi-phone vertical expanded renders top-center phone switcher + Files sub_navigation
        let multiSpec = RelayDockWidgetBuilder.buildSpec(from: RelayDockWidgetSnapshot(
            isEnabled: true,
            devices: [singlePhone, secondPhone],
            selectedDeviceId: secondPhone.id,
            activeTab: .files,
            activeFilesSubTab: .transfers
        ))
        let multiJSON = String(data: try JSONSerialization.data(withJSONObject: multiSpec), encoding: .utf8) ?? ""
        XCTAssertTrue(multiJSON.contains("relay_dock_switcher"))
        XCTAssertFalse(multiJSON.contains("relay_dock_phone_mockup"))
        XCTAssertTrue(multiJSON.contains("relay_dock_files_subnav"))
        XCTAssertTrue(multiJSON.contains("relay_dock_files_capture"))
    }

    func testFinderCaptureQuickActionAndGuidedLiveSystemEvent() throws {
        let servicesDir = try makeTempDir()
        XCTAssertFalse(RelayFinderCaptureQuickActionInstaller.isInstalled(in: servicesDir))
        let installedURL = try RelayFinderCaptureQuickActionInstaller.install(
            relayBinaryPath: "/usr/local/bin/relay",
            servicesDirectory: servicesDir
        )
        XCTAssertTrue(RelayFinderCaptureQuickActionInstaller.isInstalled(in: servicesDir))
        let wflowText = try String(contentsOf: installedURL.appending(path: "Contents/document.wflow"), encoding: .utf8)
        XCTAssertTrue(wflowText.contains("camera capture --dest"))

        try RelayFinderCaptureQuickActionInstaller.uninstall(servicesDirectory: servicesDir)
        XCTAssertFalse(RelayFinderCaptureQuickActionInstaller.isInstalled(in: servicesDir))

        let capturingSession = RelayCaptureSession(
            requestId: "cap-1",
            deviceId: "pixel-9",
            destinationFolder: "/Users/test/Desktop/Shots",
            state: .capturing
        )
        let activeEvent = RelayLiveActivityBuilder.cameraCaptureActivity(
            deviceId: "pixel-9",
            deviceName: "Pixel 9",
            session: capturingSession,
            cancelActionId: "relay.camera.cancel.1",
            revealActionId: nil,
            dismissActionId: "relay.activity.dismiss.1"
        )
        XCTAssertEqual(activeEvent["is_persistent"] as? Bool, true)
        let activeJSON = String(data: try JSONSerialization.data(withJSONObject: activeEvent), encoding: .utf8) ?? ""
        XCTAssertTrue(activeJSON.contains("Take Photo"))
        XCTAssertTrue(activeJSON.contains("Shots"))
        XCTAssertTrue(activeJSON.contains("Cancel Capture"))

        let completedSession = RelayCaptureSession(
            requestId: "cap-1",
            deviceId: "pixel-9",
            destinationFolder: "/Users/test/Desktop/Shots",
            state: .completed,
            savedPath: "/Users/test/Desktop/Shots/Relay_Photo_01.jpg"
        )
        let doneEvent = RelayLiveActivityBuilder.cameraCaptureActivity(
            deviceId: "pixel-9",
            deviceName: "Pixel 9",
            session: completedSession,
            cancelActionId: nil,
            revealActionId: "relay.camera.reveal.1",
            dismissActionId: "relay.activity.dismiss.1"
        )
        XCTAssertEqual(doneEvent["is_persistent"] as? Bool, false)
        let doneJSON = String(data: try JSONSerialization.data(withJSONObject: doneEvent), encoding: .utf8) ?? ""
        XCTAssertTrue(doneJSON.contains("Reveal in Finder"))
        XCTAssertTrue(doneJSON.contains("Relay_Photo_01.jpg"))
    }

    func testRelayV2CLIParserAndProtocolRoundTrip() throws {
        let captureOp = try RelayCLIParser.parse(["camera", "capture", "--dest", "/tmp/shots", "--lens", "front"])
        guard case .command(let cmd, _, _) = captureOp,
              case .capturePhoto(_, let dest, let lens) = cmd else {
            return XCTFail("Expected capturePhoto command")
        }
        XCTAssertEqual(dest, "/tmp/shots")
        XCTAssertEqual(lens, .front)

        let adbOp = try RelayCLIParser.parse(["adb", "pair", "pixel-9", "--code", "123456", "--port", "41235"])
        guard case .command(let adbCmd, _, _) = adbOp,
              case .pairAdb(let dev, _, let port, let code, _) = adbCmd else {
            return XCTFail("Expected pairAdb command")
        }
        XCTAssertEqual(dev, "pixel-9")
        XCTAssertEqual(port, 41235)
        XCTAssertEqual(code, "123456")

        let messages: [Message] = [
            .cameraCaptureRequest(CameraCaptureRequest(requestId: "r1", destinationHint: "Desktop", lens: .back)),
            .wallpaperUpdated(WallpaperUpdated(sha256: "abc", width: 200, height: 400, mime: "image/jpeg", primaryHex: "#1A2B3C")),
            .sftpStatus(SftpStatus(enabled: true, host: "192.168.1.50", port: 2222, username: "relay", rootLabel: "Downloads", readOnly: false)),
            .webcamState(WebcamState(active: true, lens: .back, width: 1280, height: 720, fps: 30)),
            .adbStatus(AdbStatus(developerOptionsEnabled: true, wirelessDebugEnabled: true, ip: "192.168.1.50", connectPort: 39481)),
        ]
        for msg in messages {
            let encoded = try MessageCodec.encode(msg)
            let decoded = try MessageCodec.decode(encoded)
            XCTAssertEqual(decoded, msg)
        }
    }
}
