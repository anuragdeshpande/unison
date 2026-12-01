import AppKit
import Foundation
import MacDroidCore
import NIOConcurrencyHelpers
@testable import RelayCore
@testable import RelayExtensionCore
import XCTest

final class RelayDockWidgetTests: XCTestCase {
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
            .appending(path: "relay-dock-test-\(UUID().uuidString)", directoryHint: .isDirectory)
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

    private actor RecordingLauncher: RelayAuxiliarySurfaceLauncher {
        var openedRequests: [RelayAuxiliarySurfaceRequest] = []
        var closedMirrorIds: [String] = []

        func open(_ request: RelayAuxiliarySurfaceRequest) async -> Bool {
            openedRequests.append(request)
            return true
        }

        func closeMirror(deviceId: String) async {
            closedMirrorIds.append(deviceId)
        }
    }

    func testThreeStateDockWidgetDeviceSwitchingActionsAndClearOnDisable() async throws {
        let stateRoot = try makeTempDir()
        let phoneA = DeviceRecord(id: "phone-a", fingerprint: "fp-a", name: "Pixel 9", model: "Pixel 9")
        let phoneB = DeviceRecord(id: "phone-b", fingerprint: "fp-b", name: "iPhone 16", model: "iPhone 16", platform: .ios)
        let store = InMemoryDeviceStore(devices: [phoneA, phoneB], defaultDeviceId: "phone-a")
        let identity = try Identity.generate(commonName: "Relay Dock Test")

        let engine = RelayEngine(
            store: store,
            macName: "Relay Dock Test",
            appVersion: "0.1.0",
            stateRoot: stateRoot,
            hostFingerprint: identity.fingerprint
        )
        let sim = SimulatedTransportAdapter(registry: engine.registry)
        await engine.addAdapter(sim)

        let capture = makeFrameCapture()
        let launcher = RecordingLauncher()
        let controller = RelayExtensionController(
            engine: engine,
            stateRoot: stateRoot,
            writer: capture.writer,
            networkEnabled: true,
            startControlServer: false,
            copyToPasteboard: { _ in },
            auxiliaryLauncher: launcher
        )

        try await controller.start()
        _ = try capture.popAll()

        let peerA = try await sim.connect(fingerprint: "fp-a", deviceName: "Pixel 9")
        let peerB = try await sim.connect(fingerprint: "fp-b", deviceName: "iPhone 16")
        try peerB.sendToMac(.deviceStatus(DeviceStatus(battery: 88, charging: false)))
        try peerB.sendToMac(.mediaState(MediaState(
            active: true,
            packageName: "com.spotify",
            appName: "Spotify",
            title: "Nightcall",
            artist: "Kavinsky",
            durationMs: 258_000,
            positionMs: 12_000,
            positionAt: 1_700_000_000_000,
            playing: true,
            canPrevious: true,
            canNext: true,
            canSeek: true,
            speed: 1.0,
            artHash: ""
        )))
        try await Task.sleep(for: .milliseconds(70))
        _ = try capture.popAll()

        // Switch Dock Widget active phone to phone-b -> verify 3-state spec renders media + battery + switcher
        let switchData = try JSONSerialization.data(withJSONObject: [
            "name": "value_changed", "control_id": "relay_dock_switcher", "action_id": "relay.dock.select_device", "value": "phone-b",
        ])
        try await controller.handleFrame(RelayIPCFrame(kind: "event", method: "value_changed", payloadData: switchData))
        let dockFrames = try capture.popAll().filter { ($0["method"] as? String) == "set_dock_widget" }
        let spec = try XCTUnwrap(dockFrames.last?["payload"] as? [String: Any])
        XCTAssertEqual(spec["id"] as? String, RelayDockWidgetBuilder.widgetId)
        XCTAssertEqual(spec["allows_vertical_expansion"] as? Bool, true)
        XCTAssertNotNil(spec["default_square"])
        XCTAssertNotNil(spec["hover_expanded"])
        XCTAssertNotNil(spec["vertical_expanded"])

        let specJSON = String(data: try JSONSerialization.data(withJSONObject: spec), encoding: .utf8) ?? ""
        XCTAssertTrue(specJSON.contains("2 live"))
        XCTAssertTrue(specJSON.contains("Nightcall"))
        XCTAssertTrue(specJSON.contains("centered_partial"))

        // Trigger Mirror, Ring, Media, Clipboard & Dialer on phone-b
        for action in ["relay.dock.mirror.phone-b", "relay.dock.ring.phone-b", "relay.dock.media.next.phone-b"] {
            let data = try JSONSerialization.data(withJSONObject: ["name": "button_clicked", "action_id": action])
            try await controller.handleFrame(RelayIPCFrame(kind: "event", method: "button_clicked", payloadData: data))
        }
        let clipForm = try JSONSerialization.data(withJSONObject: [
            "name": "form_submitted", "form_id": "relay.dock.clipboard.phone-b", "action_id": "relay.dock.clipboard.phone-b", "values": ["text": "hello phone-b"],
        ])
        try await controller.handleFrame(RelayIPCFrame(kind: "event", method: "form_submitted", payloadData: clipForm))

        let opened = await launcher.openedRequests
        XCTAssertEqual(opened.count, 1)
        XCTAssertTrue(peerB.sentFromMac().contains(where: { if case .deviceRing(let r) = $0 { return r.action == .start } else { return false } }))
        XCTAssertTrue(peerB.sentFromMac().contains(where: { if case .mediaCommand(let c) = $0 { return c.command == .next } else { return false } }))
        XCTAssertTrue(peerB.sentFromMac().contains(where: { if case .clipboardSet(let c) = $0 { return c.text == "hello phone-b" } else { return false } }))
        XCTAssertFalse(peerA.sentFromMac().contains(where: { if case .clipboardSet = $0 { return true } else { return false } }))

        // Toggling Relay disabled emits clear_dock_widget
        let disableData = try JSONSerialization.data(withJSONObject: [
            "name": "value_changed", "control_id": "relay_extension_header", "action_id": "relay.enabled", "value": false,
        ])
        try await controller.handleFrame(RelayIPCFrame(kind: "event", method: "value_changed", payloadData: disableData))
        let allAfterDisable = try capture.popAll()
        XCTAssertTrue(allAfterDisable.contains(where: { ($0["method"] as? String) == "clear_dock_widget" }))

        await controller.stop()
    }

    func testMirrorInputBridgeClampingAndSFSymbolsAvailability() {
        let centerTap = RelayMirrorInputBridge.pointerCommand(
            at: CGPoint(x: 180, y: 400),
            viewSize: CGSize(width: 360, height: 800),
            pictureSize: CGSize(width: 1080, height: 2400),
            action: .down,
            timestampMs: 1234
        )
        XCTAssertEqual(centerTap, .pointer(action: .down, x: 0.5, y: 0.5, t: 1234))

        // Letterbox black bar clicks must be ignored
        let outsideTap = RelayMirrorInputBridge.pointerCommand(
            at: CGPoint(x: 5, y: 400),
            viewSize: CGSize(width: 400, height: 400),
            pictureSize: CGSize(width: 900, height: 1800),
            action: .down
        )
        XCTAssertNil(outsideTap)

        XCTAssertEqual(RelayMirrorInputBridge.keyCommand(keyCode: 53, characters: nil, command: false), .key(.back))
        XCTAssertEqual(RelayMirrorInputBridge.keyCommand(keyCode: 0, characters: "a", command: false), .text("a"))

        // Visual polish check: all Relay SF Symbols exist natively on macOS
        let requiredSymbols = [
            "iphone.and.arrow.left.and.arrow.right",
            "iphone.radiowaves.left.and.right",
            "iphone.slash",
            "bell.badge.fill",
            "phone.arrow.down.left.fill",
            "rectangle.inset.filled.and.person.filled",
            "paperplane",
            "photo.on.rectangle",
            "backward.fill",
            "playpause.fill",
            "forward.fill",
        ]
        for symbol in requiredSymbols {
            XCTAssertNotNil(NSImage(systemSymbolName: symbol, accessibilityDescription: nil), "Missing SF Symbol: \(symbol)")
        }
    }
}
