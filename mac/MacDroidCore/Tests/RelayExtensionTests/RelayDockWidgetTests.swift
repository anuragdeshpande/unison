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

        let specJSON = String(data: try JSONSerialization.data(withJSONObject: spec, options: [.withoutEscapingSlashes]), encoding: .utf8) ?? ""
        XCTAssertTrue(specJSON.contains("relay_dock_square_mockup_phone-b"))
        XCTAssertTrue(specJSON.contains("relay_dock_hover_phone_mockup"))
        XCTAssertTrue(specJSON.contains("\"dock_surface_layout\""))
        XCTAssertTrue(specJSON.contains("\"phone_control_center\""))
        XCTAssertFalse(specJSON.contains("\"scroll_container\""))
        XCTAssertTrue(specJSON.contains("\"media_player\""))
        XCTAssertTrue(specJSON.contains("Nightcall"))

        // Trigger Mirror, Ring, Media, Clipboard, Photos on phone-b — must NEVER leak into Settings statusNotice
        for action in ["relay.dock.mirror.phone-b", "relay.dock.ring.phone-b", "relay.dock.media.phone-b.next_track", "relay.dock.photos.phone-b"] {
            let data = try JSONSerialization.data(withJSONObject: ["name": "button_clicked", "action_id": action])
            try await controller.handleFrame(RelayIPCFrame(kind: "event", method: "button_clicked", payloadData: data))
        }
        let settingsSnap = await controller.currentSnapshot()
        XCTAssertNil(settingsSnap.statusNotice)
        let latestDockFrames = try capture.popAll().filter { ($0["method"] as? String) == "set_dock_widget" }
        let photosPayloadJSON = String(data: try JSONSerialization.data(withJSONObject: latestDockFrames.last?["payload"] ?? [:]), encoding: .utf8) ?? ""
        XCTAssertFalse(photosPayloadJSON.contains("Photos opened."))
        XCTAssertFalse(photosPayloadJSON.contains("\"Gallery\""))
        XCTAssertTrue(photosPayloadJSON.contains("\"default_header_condensed\":true"))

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

    func testAtRestPhoneMockupWallpaperCompositePhotosGridAndPixelsignCredit() throws {
        // 1. DeviceMockupCatalog points to latest jamesjingyi/mockup-device-frames paths & modern platform fallbacks
        let cacheDir = try makeTempDir()
        XCTAssertTrue(DeviceMockupCatalog.resolve(model: "Pixel 11 Pro XL", platform: .android, cacheDirectory: cacheDir).remoteURL.hasSuffix("Pixel%209%20Pro%20XL%20Obsidian.png"))
        XCTAssertTrue(DeviceMockupCatalog.resolve(model: "Nothing Phone (3)", platform: .android, cacheDirectory: cacheDir).remoteURL.hasSuffix("Pixel%209%20Pro%20XL%20Obsidian.png"))
        XCTAssertTrue(DeviceMockupCatalog.resolve(model: "Pixel 9 Pro", platform: .android, cacheDirectory: cacheDir).remoteURL.hasSuffix("Pixel%209%20Pro%20-%20Obsidian.png"))
        XCTAssertTrue(DeviceMockupCatalog.resolve(model: "Surface Duo 2", platform: .android, cacheDirectory: cacheDir).remoteURL.hasSuffix("iPhone%20Duo%20-%20Star%20White%20-%20Outer%20Screen.png"))
        XCTAssertTrue(DeviceMockupCatalog.resolve(model: "iPhone 18 Pro Max", platform: .ios, cacheDirectory: cacheDir).remoteURL.hasSuffix("18%20Pro%20Max%20-%20Black.png"))
        XCTAssertTrue(DeviceMockupCatalog.resolve(model: "iPhone 17 Pro", platform: .ios, cacheDirectory: cacheDir).remoteURL.hasSuffix("17%20Pro%20-%20Deep%20Blue.png"))
        XCTAssertTrue(DeviceMockupCatalog.resolve(model: "iPhone 16 Pro Max", platform: .ios, cacheDirectory: cacheDir).remoteURL.hasSuffix("16%20Pro%20Max%20-%20Black%20Titanium.png"))
        XCTAssertTrue(DeviceMockupCatalog.resolve(model: "iPhone Air", platform: .ios, cacheDirectory: cacheDir).remoteURL.hasSuffix("Air%20-%20Space%20Black.png"))
        XCTAssertTrue(DeviceMockupCatalog.resolve(model: "iPhone", platform: .ios, cacheDirectory: cacheDir).remoteURL.hasSuffix("18%20Pro%20-%20Black.png"))
        XCTAssertTrue(DeviceMockupCatalog.resolve(model: "Galaxy Tab S11 Ultra", platform: .android, cacheDirectory: cacheDir).remoteURL.hasSuffix("Samsung%20Galaxy%20Tab%20S11%20Ultra.png"))

        // 2. PhoneMockupCompositor renders a valid PNG with live wallpaper/gradient inside the mockup frame
        let wpURL = cacheDir.appending(path: "wallpaper.png")
        let img = NSImage(size: NSSize(width: 40, height: 80), flipped: false) { rect in
            NSColor.systemTeal.setFill()
            rect.fill()
            return true
        }
        let wpData = try XCTUnwrap(img.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) })
        try wpData.write(to: wpURL)

        let compositedPath = try XCTUnwrap(PhoneMockupCompositor.composite(
            deviceId: "pixel-11",
            slug: "pixel-black",
            mockupLocalPath: nil,
            wallpaperImagePath: wpURL.path(percentEncoded: false),
            primaryHex: "#38BDF8",
            secondaryHex: "#0F172A",
            cacheDirectory: cacheDir
        ))
        XCTAssertTrue(FileManager.default.fileExists(atPath: compositedPath))
        XCTAssertNotNil(NSImage(contentsOfFile: compositedPath))

        // 3. Builder uses composited mockup at rest & photo_grid with drag paths on Photos tab
        let thumbURL = cacheDir.appending(path: "thumb1.jpg")
        try wpData.write(to: thumbURL)
        let dragURL = cacheDir.appending(path: "IMG_001.jpg")
        try wpData.write(to: dragURL)

        let device = DeviceSnapshot(
            id: "pixel-11",
            fingerprint: "fp-pixel",
            name: "Pixel 11 Pro XL",
            alias: nil,
            displayName: "Pixel 11 Pro XL",
            model: "Pixel 11 Pro XL",
            platform: .android,
            isDefault: true,
            connected: true,
            battery: 91,
            charging: false,
            capabilities: [.photos, .clipboard, .notifications],
            activeTransferCount: 0,
            unreadNotificationCount: 0,
            hasActiveCall: false,
            isMirroring: false,
            isRinging: false,
            lastSeenAt: nil
        )
        let snapshot = RelayDockWidgetSnapshot(
            isEnabled: true,
            devices: [device],
            selectedDeviceId: "pixel-11",
            activeTab: .photos,
            compositedMockupPath: compositedPath,
            photosCount: 1,
            photoTiles: [
                RelayDockPhotoTile(
                    id: "p1",
                    name: "IMG_001.jpg",
                    thumbnailPath: thumbURL.path(percentEncoded: false),
                    dragFilePath: dragURL.path(percentEncoded: false)
                )
            ]
        )
        let spec = RelayDockWidgetBuilder.buildSpec(from: snapshot)
        let atRest = try XCTUnwrap(spec["default_square"] as? [String: Any])
        XCTAssertEqual(atRest["type"] as? String, "image")
        XCTAssertEqual((atRest["source"] as? [String: Any])?["url"] as? String, compositedPath)

        let specJSON = String(data: try JSONSerialization.data(withJSONObject: spec, options: [.withoutEscapingSlashes]), encoding: .utf8) ?? ""
        XCTAssertTrue(specJSON.contains("\"photo_grid\""))
        XCTAssertTrue(specJSON.contains("relay.dock.photo.open.pixel-11.p1"))
        XCTAssertTrue(specJSON.contains("relay.dock.photo.download.pixel-11.p1"))
        XCTAssertTrue(specJSON.contains(dragURL.path(percentEncoded: false)))

        // 4. Modern mockup repo credit included in Relay extension metadata & Load More photo button renders when photosHasMore
        XCTAssertTrue(RelayExtensionMetadata.credits.attributions.contains { $0["url"] == "https://github.com/jamesjingyi/mockup-device-frames" })

        var pagedSnapshot = snapshot
        pagedSnapshot = RelayDockWidgetSnapshot(
            isEnabled: true,
            devices: [device],
            selectedDeviceId: "pixel-11",
            activeTab: .photos,
            compositedMockupPath: compositedPath,
            photosCount: 90,
            photosHasMore: true,
            photoTiles: snapshot.photoTiles
        )
        let pagedSpec = RelayDockWidgetBuilder.buildSpec(from: pagedSnapshot)
        let pagedJSON = String(data: try JSONSerialization.data(withJSONObject: pagedSpec, options: [.withoutEscapingSlashes]), encoding: .utf8) ?? ""
        XCTAssertTrue(pagedJSON.contains("relay.dock.photos.more.pixel-11"))
        XCTAssertTrue(pagedJSON.contains("Showing 1 of 90"))

        // 5. Files tab emits sub_navigation (Folders / Transfers) & bright HiDPI v3 composite lifts dark wallpaper luminance
        let filesSnap = RelayDockWidgetSnapshot(
            isEnabled: true,
            devices: [device],
            selectedDeviceId: "pixel-11",
            activeTab: .files,
            compositedMockupPath: compositedPath,
            activeFilesSubTab: .folders,
            sftpCurrentPath: "/DCIM",
            sftpEntries: [SftpRemoteEntry(name: "Camera", path: "/DCIM/Camera", isDirectory: true, size: 0)]
        )
        let filesSpec = RelayDockWidgetBuilder.buildSpec(from: filesSnap)
        let verticalFiles = try XCTUnwrap(filesSpec["vertical_expanded"] as? [String: Any])
        XCTAssertEqual(verticalFiles["type"] as? String, "dock_surface_layout")
        let subNav = try XCTUnwrap(verticalFiles["sub_navigation"] as? [String: Any])
        XCTAssertEqual(subNav["action_id"] as? String, "relay.dock.files.subtab")
        let filesJSON = String(data: try JSONSerialization.data(withJSONObject: filesSpec, options: [.withoutEscapingSlashes]), encoding: .utf8) ?? ""
        XCTAssertTrue(filesJSON.contains("\"folders\""))
        XCTAssertTrue(filesJSON.contains("\"transfers\""))
        XCTAssertTrue(filesJSON.contains("relay_dock_hover_phone_mockup"))

        let darkWallpaper = NSImage(size: NSSize(width: 80, height: 160), flipped: false) { _ in
            NSColor(srgbRed: 0.12, green: 0.14, blue: 0.18, alpha: 1.0).setFill()
            NSRect(x: 0, y: 0, width: 80, height: 160).fill()
            return true
        }
        guard let darkCG = darkWallpaper.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return XCTFail("Expected CGImage")
        }
        let brightened = PhoneMockupCompositor.brightenForActiveDisplay(darkCG)
        let rep = NSBitmapImageRep(cgImage: brightened)
        let centerColor = try XCTUnwrap(rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2))
        let luma = (Double(centerColor.redComponent) + Double(centerColor.greenComponent) + Double(centerColor.blueComponent)) / 3.0
        XCTAssertGreaterThan(luma, 0.15)
        XCTAssertLessThan(luma, 0.40)

        // 6. 3rd-line uniform SFTP & Wireless Debugging header status buttons + Finder-style file_browser node
        let entries = [
            SftpRemoteEntry(name: "zeta.png", path: "/DCIM/zeta.png", isDirectory: false, size: 120),
            SftpRemoteEntry(name: "Camera", path: "/DCIM/Camera", isDirectory: true, size: 0),
            SftpRemoteEntry(name: "alpha.jpg", path: "/DCIM/alpha.jpg", isDirectory: false, size: 540),
        ]
        let bySizeAsc = RelayFilesFilter.apply(entries: entries, query: "", sortField: .size, ascending: true, foldersFirst: true)
        XCTAssertEqual(bySizeAsc.map(\.name), ["Camera", "zeta.png", "alpha.jpg"])
        let filtered = RelayFilesFilter.apply(entries: entries, query: "cam", sortField: .name, ascending: true, foldersFirst: true)
        XCTAssertEqual(filtered.map(\.name), ["Camera"])

        let sftpSnap = SftpStatus(enabled: true, host: "192.168.1.50", port: 2222, username: "relay", rootLabel: "Downloads", readOnly: false)
        let adbSnap = AdbStatus(developerOptionsEnabled: true, wirelessDebugEnabled: false, ip: "192.168.1.50", connectPort: nil, pairingPort: nil)
        let extSnapshot = DeviceExtensionsSnapshot(sftp: sftpSnap, adb: adbSnap)

        let phoneTabSpec = RelayDockWidgetBuilder.buildSpec(from: RelayDockWidgetSnapshot(
            isEnabled: true,
            devices: [device],
            selectedDeviceId: "pixel-11",
            activeTab: .phone,
            extensionsState: extSnapshot
        ))
        let phoneTabJSON = String(data: try JSONSerialization.data(withJSONObject: phoneTabSpec, options: [.withoutEscapingSlashes]), encoding: .utf8) ?? ""
        XCTAssertTrue(phoneTabJSON.contains("relay_dock_header_status_row"))
        XCTAssertTrue(phoneTabJSON.contains("\"SFTP\""))
        XCTAssertTrue(phoneTabJSON.contains("sftp://192.168.1.50:2222"))
        XCTAssertTrue(phoneTabJSON.contains("\"Wireless Debugging\""))
        XCTAssertFalse(phoneTabJSON.contains("relay_dock_state_buttons"))

        let gridFilesSpec = RelayDockWidgetBuilder.buildSpec(from: RelayDockWidgetSnapshot(
            isEnabled: true,
            devices: [device],
            selectedDeviceId: "pixel-11",
            activeTab: .files,
            extensionsState: extSnapshot,
            activeFilesSubTab: .folders,
            sftpCurrentPath: "/DCIM",
            sftpEntries: entries,
            sftpSearchQuery: "",
            sftpViewMode: .grid,
            sftpSortField: .kind,
            sftpSortAscending: true,
            sftpFoldersFirst: true
        ))
        let gridFilesJSON = String(data: try JSONSerialization.data(withJSONObject: gridFilesSpec, options: [.withoutEscapingSlashes]), encoding: .utf8) ?? ""
        XCTAssertTrue(gridFilesJSON.contains("relay_dock_header_status_row"))
        XCTAssertFalse(gridFilesJSON.contains("relay_dock_header_phone_with_states"))
        XCTAssertTrue(gridFilesJSON.contains("\"default_header_condensed\":true"))
        XCTAssertTrue(gridFilesJSON.contains("\"file_browser\""))
        XCTAssertTrue(gridFilesJSON.contains("\"panes\""))
        XCTAssertTrue(gridFilesJSON.contains("\"default_columns\":3"))
        XCTAssertTrue(gridFilesJSON.contains("\"can_go_back\":true"))
        XCTAssertTrue(gridFilesJSON.contains("relay.dock.sftp.cd.pixel-11."))
        XCTAssertTrue(gridFilesJSON.contains("relay.dock.sftp.copy.pixel-11."))
        XCTAssertTrue(gridFilesJSON.contains("relay.dock.sftp.move.pixel-11."))

        // 7. Home omits media player when stopped/paused, includes mirror_phase, and physical mirror sizing preserves 1:1 scale
        XCTAssertFalse(phoneTabJSON.contains("\"media_player\""))
        XCTAssertTrue(phoneTabJSON.contains("relay.dock.screenshot.pixel-11"))
        XCTAssertFalse(phoneTabJSON.contains("\"default_header_condensed\":true"))
        XCTAssertTrue(phoneTabJSON.contains("\"mirror_phase\":\"idle\""))

        var mirrorStartingState = MirrorState()
        mirrorStartingState.phase = .starting(waitingForTap: true)
        let startingPhoneSpec = RelayDockWidgetBuilder.buildSpec(from: RelayDockWidgetSnapshot(
            isEnabled: true,
            devices: [device],
            selectedDeviceId: "pixel-11",
            activeTab: .phone,
            activeMirror: mirrorStartingState,
            extensionsState: extSnapshot
        ))
        let startingJSON = String(data: try JSONSerialization.data(withJSONObject: startingPhoneSpec, options: [.withoutEscapingSlashes]), encoding: .utf8) ?? ""
        XCTAssertTrue(startingJSON.contains("\"mirror_phase\":\"starting\""))
        XCTAssertTrue(startingJSON.contains("Waiting") || startingJSON.contains("Start now"))

        let physicalXL = RelayMirrorWindowSizing.physicalWindowSize(
            model: "Pixel 11 Pro XL",
            platform: .android,
            aspect: CGSize(width: 1344, height: 2992),
            screenFrame: CGRect(x: 0, y: 0, width: 1728, height: 1080),
            screenPhysicalSizeMm: CGSize(width: 344, height: 222)
        )
        XCTAssertGreaterThan(physicalXL.width, 360)
        XCTAssertLessThan(physicalXL.width, 410)
        XCTAssertLessThanOrEqual(physicalXL.height, 1080 * 0.88 + 1)
    }

    func testLiveNonHeadlessRelayExtensionMainActorNeverDeadlocksOnMirrorAndTabs() async throws {
        // Locate built RelayExtension binary adjacent to the test bundle (Debug/Release/out).
        let bundleDir = Bundle(for: RelayDockWidgetTests.self).bundleURL.deletingLastPathComponent()
        let pkgRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let candidates = [
            bundleDir.appending(path: "RelayExtension"),
            pkgRoot.appending(path: ".build/out/Products/Debug/RelayExtension"),
            pkgRoot.appending(path: ".build/debug/RelayExtension"),
        ]
        guard let binaryURL = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else {
            return XCTFail("Expected RelayExtension binary near \(bundleDir.path)")
        }

        let stateDir = try makeTempDir()
        let device = DeviceRecord(id: "dev-live-1", fingerprint: "fp-live", name: "Pixel 11 Pro XL", model: "Pixel 11 Pro XL")
        let seededStore = JSONDeviceStore(directory: stateDir)
        seededStore.saveDevices([device])
        seededStore.saveDefaultDeviceId(device.id)

        let proc = Process()
        proc.executableURL = binaryURL
        var env = ProcessInfo.processInfo.environment
        env["RELAY_STATE_DIR"] = stateDir.path(percentEncoded: false)
        env["RELAY_DISABLE_NETWORK"] = "1"
        env["RELAY_RUN_APPKIT_LOOP"] = "1"
        env["RELAY_DISABLE_PASTEBOARD"] = "1"
        env["RELAY_DISABLE_WORKSPACE"] = "1"
        proc.environment = env

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError = FileHandle.nullDevice

        try proc.run()
        defer {
            try? stdinPipe.fileHandleForWriting.close()
            if proc.isRunning { proc.terminate() }
            proc.waitUntilExit()
        }

        func writeIPCFrame(_ obj: [String: Any]) throws {
            let body = try JSONSerialization.data(withJSONObject: obj)
            var lenBE = UInt32(body.count).bigEndian
            var packet = Data(bytes: &lenBE, count: 4)
            packet.append(body)
            try stdinPipe.fileHandleForWriting.write(contentsOf: packet)
        }

        var pendingBuffer = Data()

        func drainFrame(matching: @Sendable ([String: Any]) -> Bool) -> [String: Any]? {
            while pendingBuffer.count >= 4 {
                let start = pendingBuffer.startIndex
                let len = Int(pendingBuffer[start..<(start + 4)].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian })
                guard len >= 0, pendingBuffer.count >= 4 + len else { break }
                let bodyStart = start + 4
                let body = Data(pendingBuffer[bodyStart..<(bodyStart + len)])
                pendingBuffer = Data(pendingBuffer[(bodyStart + len)...])
                if let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any], matching(json) {
                    return json
                }
            }
            return nil
        }

        func readFrames(matching: @Sendable ([String: Any]) -> Bool, timeout: TimeInterval = 4.0) async throws -> [String: Any]? {
            let deadline = Date().addingTimeInterval(timeout)
            if let hit = drainFrame(matching: matching) { return hit }
            while Date() < deadline {
                let fd = stdoutPipe.fileHandleForReading.fileDescriptor
                var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let ready = poll(&pfd, 1, 50)
                if ready > 0 {
                    let chunk = stdoutPipe.fileHandleForReading.availableData
                    if chunk.isEmpty { break }
                    pendingBuffer.append(chunk)
                    if let hit = drainFrame(matching: matching) { return hit }
                } else {
                    try await Task.sleep(for: .milliseconds(25))
                }
            }
            return nil
        }

        // 1. Wait for startup register_extension handshake over real NSApplication.shared.run() loop
        let handshake = try await readFrames { ($0["method"] as? String) == "register_extension" }
        XCTAssertNotNil(handshake, "Non-headless RelayExtension must complete handshake")

        // 2. Trigger Mirror (calls @MainActor RelayMirrorWindowManager.shared.openMirror)
        try writeIPCFrame([
            "kind": "event",
            "method": "button_clicked",
            "payload": ["name": "button_clicked", "action_id": "relay.dock.mirror.dev-live-1"],
        ])

        // 3. Prove MainActor / IPC never deadlocked: heartbeat + tab switch across all tabs succeed immediately
        try writeIPCFrame([
            "kind": "heartbeat",
            "nonce": "nonheadless-mirror-hb",
            "payload": [String: Any](),
        ])
        let hbAck = try await readFrames { ($0["kind"] as? String) == "heartbeatAck" && ($0["nonce"] as? String) == "nonheadless-mirror-hb" }
        XCTAssertNotNil(hbAck, "Heartbeat after clicking Mirror must ACK without MainActor deadlock")

        for tab in ["notifications", "files", "photos", "phone"] {
            try writeIPCFrame([
                "kind": "event",
                "method": "value_changed",
                "payload": [
                    "name": "value_changed",
                    "control_id": "relay_dock_nav",
                    "action_id": "relay.dock.tab",
                    "value": tab,
                ],
            ])
            let updated = try await readFrames { frame in
                guard (frame["method"] as? String) == "set_dock_widget",
                      let data = try? JSONSerialization.data(withJSONObject: frame),
                      let text = String(data: data, encoding: .utf8) else { return false }
                return text.contains("relay_dock_tab_content_\(tab)")
            }
            XCTAssertNotNil(updated, "Switching to tab '\(tab)' after clicking Mirror must emit set_dock_widget without hanging")
        }
    }

    @MainActor
    func testMirrorWindowManagerStaysHiddenWhileStartingAndOpensAt1to1OnStreaming() async throws {
        _ = NSApplication.shared
        let stateDir = try makeTempDir()
        let device = DeviceRecord(id: "dev-win-1", fingerprint: "fp-win", name: "Pixel 11 Pro XL", model: "Pixel 11 Pro XL")
        let identity = try Identity.generate(commonName: "Win Test Mac")
        let engine = RelayEngine(
            store: InMemoryDeviceStore(devices: [device], defaultDeviceId: device.id),
            macName: "Win Test Mac",
            appVersion: "0.1.0",
            stateRoot: stateDir,
            hostFingerprint: identity.fingerprint
        )
        _ = try await engine.start()

        var starting = MirrorState()
        starting.phase = .starting(waitingForTap: true)
        await RelayMirrorWindowManager.shared.openMirror(deviceId: device.id, engine: engine, policy: device.policy)
        RelayMirrorWindowManager.shared.applyMirrorStateForTesting(deviceId: device.id, state: starting)

        let hiddenWin = try XCTUnwrap(RelayMirrorWindowManager.shared.activeMirrorWindow(for: device.id))
        XCTAssertFalse(hiddenWin.isVisible, "Mirror window must remain hidden while waiting for phone permission")

        var streaming = MirrorState()
        streaming.phase = .streaming(width: 1344, height: 2992, rotation: 0)
        streaming.control = true
        RelayMirrorWindowManager.shared.applyMirrorStateForTesting(deviceId: device.id, state: streaming)

        XCTAssertTrue(hiddenWin.isVisible, "Mirror window must reveal cleanly once MirrorPhase becomes .streaming")
        XCTAssertGreaterThan(hiddenWin.frame.width, 200)
        XCTAssertGreaterThan(hiddenWin.frame.height, 400)

        var stopped = MirrorState()
        stopped.phase = .stopped(.user)
        RelayMirrorWindowManager.shared.applyMirrorStateForTesting(deviceId: device.id, state: stopped)
        XCTAssertFalse(hiddenWin.isVisible, "Mirror window must hide when session stops")
        RelayMirrorWindowManager.shared.closeMirror(deviceId: device.id)
        XCTAssertNil(RelayMirrorWindowManager.shared.activeMirrorWindow(for: device.id))
        await engine.stop()
    }

    @MainActor
    func testMirrorStaleStoppedStateDoesNotKillRestartedMirrorSessionAndClearsBanner() async throws {
        _ = NSApplication.shared
        let stateDir = try makeTempDir()
        let device = DeviceRecord(id: "dev-restart-1", fingerprint: "fp-restart", name: "Pixel 11 Pro XL", model: "Pixel 11 Pro XL")
        let identity = try Identity.generate(commonName: "Restart Test Mac")
        let engine = RelayEngine(
            store: InMemoryDeviceStore(devices: [device], defaultDeviceId: device.id),
            macName: "Restart Test Mac",
            appVersion: "0.1.0",
            stateRoot: stateDir,
            hostFingerprint: identity.fingerprint
        )
        let sim = SimulatedTransportAdapter(registry: engine.registry)
        await engine.addAdapter(sim)

        let capture = makeFrameCapture()
        let controller = RelayExtensionController(
            engine: engine,
            stateRoot: stateDir,
            writer: capture.writer,
            networkEnabled: true,
            startControlServer: false,
            copyToPasteboard: { _ in },
            auxiliaryLauncher: LiveRelayAuxiliarySurfaceLauncher(engine: engine)
        )
        try await controller.start()
        let peer = try await sim.connect(fingerprint: "fp-restart", deviceName: "Pixel 11 Pro XL")
        try peer.sendToMac(.hello(Hello(
            app: "Relay",
            device: "Pixel 11 Pro XL",
            features: [Feature.mirror, Feature.control]
        )))
        try await Task.sleep(for: .milliseconds(60))

        // Session 1: start -> declined -> stopped(.declined) left in MirrorSession
        try await controller.handleFrame(RelayIPCFrame(
            kind: "event",
            method: "button_clicked",
            payloadData: try JSONSerialization.data(withJSONObject: ["name": "button_clicked", "action_id": "relay.dock.mirror.\(device.id)"])
        ))
        let entityOrNil = await engine.registry.entity(id: device.id)
        let entity = try XCTUnwrap(entityOrNil)
        let mirrorState1 = await entity.mirror.state
        let sessionId1 = try XCTUnwrap(mirrorState1.sessionId)
        try peer.sendToMac(.mirrorState(MirrorStateUpdate(sessionId: sessionId1, state: .stopped, reason: .denied)))
        try await Task.sleep(for: .milliseconds(80))
        _ = try capture.popAll()

        // Session 2: opening mirror while previous `.stopped` is replayed must NOT send `.mirrorStop`!
        let beforeCount = peer.sentFromMac().count
        try await controller.handleFrame(RelayIPCFrame(
            kind: "event",
            method: "button_clicked",
            payloadData: try JSONSerialization.data(withJSONObject: ["name": "button_clicked", "action_id": "relay.dock.mirror.\(device.id)"])
        ))
        try await Task.sleep(for: .milliseconds(120))
        let phaseAfterRestart = await entity.mirror.state.phase
        XCTAssertEqual(phaseAfterRestart, .starting(waitingForTap: true), "Restarted mirror must stay in .starting rather than immediately reverting")
        let newlySent = Array(peer.sentFromMac().dropFirst(beforeCount))
        XCTAssertTrue(newlySent.contains(where: { if case .mirrorStart = $0 { return true } else { return false } }))
        XCTAssertFalse(newlySent.contains(where: { if case .mirrorStop = $0 { return true } else { return false } }))

        let frames = try capture.popAll().filter { ($0["method"] as? String) == "set_dock_widget" }
        let json = String(data: try JSONSerialization.data(withJSONObject: frames.last ?? [:]), encoding: .utf8) ?? ""
        XCTAssertTrue(json.contains("\"mirror_phase\":\"starting\""))
        XCTAssertFalse(json.contains("Waiting for screen share permission"))

        RelayMirrorWindowManager.shared.closeMirror(deviceId: device.id)
        await controller.stop()
    }

    func testAutoOpenCapturesSettingAndTransferRowFormattingWithThumbnail() async throws {
        let stateDir = try makeTempDir()
        let downloadsDir = try makeTempDir()
        let imgFile = downloadsDir.appending(path: "Relay_Photo_20261201_120626.jpg")
        try Data(repeating: 0xFF, count: 1_297_350).write(to: imgFile)

        let device = DeviceRecord(id: "dev-cap-1", fingerprint: "fp-cap", name: "Pixel 11 Pro XL", model: "Pixel 11 Pro XL")
        let identity = try Identity.generate(commonName: "Capture Test Mac")
        let engine = RelayEngine(
            store: InMemoryDeviceStore(devices: [device], defaultDeviceId: device.id),
            macName: "Capture Test Mac",
            appVersion: "0.1.0",
            stateRoot: stateDir,
            hostFingerprint: identity.fingerprint
        )
        let capture = makeFrameCapture()
        let openedBox = NIOLockedValueBox<[URL]>([])
        let controller = RelayExtensionController(
            engine: engine,
            stateRoot: stateDir,
            writer: capture.writer,
            networkEnabled: false,
            startControlServer: false,
            copyToPasteboard: { _ in },
            openFileURL: { url in openedBox.withLockedValue { $0.append(url) } }
        )
        try await controller.start()

        // Default autoOpenCapturedMedia == true
        let initialSnap = await controller.currentSnapshot()
        XCTAssertTrue(initialSnap.autoOpenCapturedMedia)

        await controller.handleRelayEvent(RelayEvent(
            deviceId: device.id,
            deviceName: device.displayName,
            platform: .android,
            kind: .cameraCaptureUpdated(RelayCaptureSession(
                requestId: "req-1",
                deviceId: device.id,
                destinationFolder: downloadsDir.path,
                state: .completed,
                savedPath: imgFile.path
            ))
        ))
        let openedAfterAuto = openedBox.withLockedValue { $0 }
        XCTAssertEqual(openedAfterAuto.map(\.path), [imgFile.path])

        // Turn off auto-open setting -> future capture must NOT auto-open
        try await controller.handleFrame(RelayIPCFrame(
            kind: "event",
            method: "value_changed",
            payloadData: try JSONSerialization.data(withJSONObject: [
                "name": "value_changed",
                "action_id": "relay.files.auto_open_captures",
                "value": false,
            ])
        ))
        let updatedSnap = await controller.currentSnapshot()
        XCTAssertFalse(updatedSnap.autoOpenCapturedMedia)

        let imgFile2 = downloadsDir.appending(path: "Relay_Photo_20261201_120700.jpg")
        try Data(repeating: 0xAA, count: 1024).write(to: imgFile2)
        await controller.handleRelayEvent(RelayEvent(
            deviceId: device.id,
            deviceName: device.displayName,
            platform: .android,
            kind: .cameraCaptureUpdated(RelayCaptureSession(
                requestId: "req-2",
                deviceId: device.id,
                destinationFolder: downloadsDir.path,
                state: .completed,
                savedPath: imgFile2.path
            ))
        ))
        XCTAssertEqual(openedBox.withLockedValue { $0 }.count, 1, "Auto-open off must not open new captures")

        // Verify Files -> Transfers row uses human-readable size, thumbnail preview, & opens on click
        let rec = TransferRecord(
            id: "xfer-thumb-1",
            direction: .fromPhone,
            name: imgFile.lastPathComponent,
            size: 1_297_350,
            mime: "image/jpeg",
            phase: .done,
            bytesDone: 1_297_350,
            folder: downloadsDir,
            savedURL: imgFile,
            createdAt: Date(),
            updatedAt: Date(),
            purpose: .cameraCapture
        )
        let devSnap = DeviceSnapshot(
            id: device.id,
            fingerprint: device.fingerprint,
            name: device.name,
            alias: nil,
            displayName: device.displayName,
            model: device.model,
            platform: device.platform,
            isDefault: true,
            connected: true,
            battery: 90,
            charging: false,
            capabilities: [.files],
            activeTransferCount: 0,
            unreadNotificationCount: 0,
            hasActiveCall: false,
            isMirroring: false,
            isRinging: false,
            lastSeenAt: nil
        )
        let dockSpec = RelayDockWidgetBuilder.buildSpec(from: RelayDockWidgetSnapshot(
            isEnabled: true,
            devices: [devSnap],
            selectedDeviceId: device.id,
            activeTab: .files,
            recentTransfers: [rec],
            activeFilesSubTab: .transfers
        ))
        let dockJSON = String(data: try JSONSerialization.data(withJSONObject: dockSpec, options: [.withoutEscapingSlashes]), encoding: .utf8) ?? ""
        XCTAssertFalse(dockJSON.contains("1297350 B"), "Must format bytes into human-readable size")
        XCTAssertTrue(dockJSON.contains("MB") || dockJSON.contains("KB"))
        XCTAssertTrue(dockJSON.contains("relay_dock_xfer_thumb_xfer-thumb-1"))
        XCTAssertTrue(dockJSON.contains(imgFile.path))

        let encodedToken = RelayDockWidgetBuilder.encodeSftpActionPath(imgFile.path)
        try await controller.handleFrame(RelayIPCFrame(
            kind: "event",
            method: "button_clicked",
            payloadData: try JSONSerialization.data(withJSONObject: [
                "name": "button_clicked",
                "action_id": "relay.dock.transfer.open.\(encodedToken)",
            ])
        ))
        XCTAssertEqual(openedBox.withLockedValue { $0 }.last?.path, imgFile.path)

        await controller.stop()
    }
}
