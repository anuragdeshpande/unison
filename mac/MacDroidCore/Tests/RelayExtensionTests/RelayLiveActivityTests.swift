import Foundation
import MacDroidCore
import NIOConcurrencyHelpers
@testable import RelayCore
@testable import RelayExtensionCore
import XCTest

final class RelayLiveActivityTests: XCTestCase {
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
            .appending(path: "relay-live-test-\(UUID().uuidString)", directoryHint: .isDirectory)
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

    func testMultiPhoneNotificationCallBatteryAndRingLiveActivities() async throws {
        let stateRoot = try makeTempDir()
        let phoneA = DeviceRecord(id: "phone-a", fingerprint: "fp-a", name: "Pixel 9", model: "Pixel 9")
        let phoneB = DeviceRecord(id: "phone-b", fingerprint: "fp-b", name: "Galaxy S25", model: "Galaxy S25")
        let store = InMemoryDeviceStore(devices: [phoneA, phoneB], defaultDeviceId: "phone-a")
        let identity = try Identity.generate(commonName: "Relay Live Test")

        let engine = RelayEngine(
            store: store,
            macName: "Relay Live Test",
            appVersion: "0.1.0",
            stateRoot: stateRoot,
            hostFingerprint: identity.fingerprint
        )
        let sim = SimulatedTransportAdapter(registry: engine.registry)
        await engine.addAdapter(sim)

        let capture = makeFrameCapture()
        let openedURLs = NIOLockedValueBox<[URL]>([])
        let revealedURLs = NIOLockedValueBox<[URL]>([])

        let controller = RelayExtensionController(
            engine: engine,
            stateRoot: stateRoot,
            writer: capture.writer,
            networkEnabled: true,
            startControlServer: false,
            copyToPasteboard: { _ in },
            openFileURL: { url in openedURLs.withLockedValue { $0.append(url) } },
            revealFileURL: { url in revealedURLs.withLockedValue { $0.append(url) } }
        )

        try await controller.start()
        _ = try capture.popAll()

        let peerA = try await sim.connect(fingerprint: "fp-a", deviceName: "Pixel 9")
        let peerB = try await sim.connect(fingerprint: "fp-b", deviceName: "Galaxy S25")
        try await Task.sleep(for: .milliseconds(50))
        _ = try capture.popAll()

        // 1. Mirrored phone notification on Phone A with reply + button action + mute + dismiss
        try peerA.sendToMac(.notificationPosted(NotificationPosted(
            key: "0|com.whatsapp|42|null",
            packageName: "com.whatsapp",
            appName: "WhatsApp",
            title: "Sam",
            text: "Lunch at noon?",
            postedAt: 1_700_000_000_000,
            actions: [NotificationButton(index: 0, title: "Mark Read")],
            canReply: true,
            iconHash: "",
            isUpdate: false
        )))
        try await Task.sleep(for: .milliseconds(60))

        let notifFrames = try capture.popAll().filter { ($0["method"] as? String) == "set_live_activity" }
        let notifPayload = try XCTUnwrap(notifFrames.last?["payload"] as? [String: Any])
        let notifJSON = String(data: try JSONSerialization.data(withJSONObject: notifPayload), encoding: .utf8) ?? ""
        XCTAssertTrue(notifJSON.contains("Pixel 9"), "Expected multi-device disambiguation on notification")
        XCTAssertTrue(notifJSON.contains("centered_partial"), "Expected centered_partial hover separator")

        let activityId = try XCTUnwrap(notifPayload["id"] as? String)
        XCTAssertEqual(activityId, RelayLiveActivityBuilder.notificationActivityId(deviceId: "phone-a", key: "0|com.whatsapp|42|null"))

        // Find reply form token & submit reply back to Phone A (isolated from Phone B)
        let expanded = try XCTUnwrap(notifPayload["expanded"] as? [String: Any])
        let expChildren = try XCTUnwrap(expanded["children"] as? [[String: Any]])
        let replyForm = try XCTUnwrap(expChildren.first(where: { ($0["type"] as? String) == "form" }))
        let replyActionId = try XCTUnwrap(replyForm["submit_action_id"] as? String)

        let replyEvent = try JSONSerialization.data(withJSONObject: [
            "name": "form_submitted",
            "form_id": replyActionId,
            "action_id": replyActionId,
            "values": ["reply_text": "See you at 12!"],
        ])
        try await controller.handleFrame(RelayIPCFrame(kind: "event", method: "form_submitted", payloadData: replyEvent))
        try await Task.sleep(for: .milliseconds(40))

        XCTAssertTrue(peerA.sentFromMac().contains(where: {
            if case .notificationReply(let r) = $0 {
                return r.key == "0|com.whatsapp|42|null" && r.text == "See you at 12!"
            }
            return false
        }))
        XCTAssertFalse(peerB.sentFromMac().contains(where: {
            if case .notificationReply = $0 { return true }
            return false
        }))

        let clearAfterReply = try capture.popAll().filter { ($0["method"] as? String) == "clear_live_activity" }
        XCTAssertEqual((clearAfterReply.last?["payload"] as? [String: Any])?["id"] as? String, activityId)

        // 2. Ringing call on Phone B -> persistent call activity -> Answer callback -> Ended clears
        try peerB.sendToMac(.callState(CallState(callId: "call-99", state: .ringing, name: "Dana", number: "+15550100")))
        try await Task.sleep(for: .milliseconds(60))

        let callFrames = try capture.popAll().filter { ($0["method"] as? String) == "set_live_activity" }
        let callPayload = try XCTUnwrap(callFrames.last?["payload"] as? [String: Any])
        XCTAssertEqual(callPayload["is_persistent"] as? Bool, true)
        let callJSON = String(data: try JSONSerialization.data(withJSONObject: callPayload), encoding: .utf8) ?? ""
        XCTAssertTrue(callJSON.contains("Galaxy S25"))

        let callExpanded = try XCTUnwrap(callPayload["expanded"] as? [String: Any])
        let callChildren = try XCTUnwrap(callExpanded["children"] as? [[String: Any]])
        let btnGroup = try XCTUnwrap(callChildren.first(where: { ($0["type"] as? String) == "button_group" }))
        let buttons = try XCTUnwrap(btnGroup["buttons"] as? [[String: Any]])
        let answerActionId = try XCTUnwrap(buttons.first(where: { ($0["title"] as? String) == "Answer" })?["action_id"] as? String)

        let ansData = try JSONSerialization.data(withJSONObject: ["name": "button_clicked", "action_id": answerActionId])
        try await controller.handleFrame(RelayIPCFrame(kind: "event", method: "button_clicked", payloadData: ansData))
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertTrue(peerB.sentFromMac().contains(where: {
            if case .callAction(let act) = $0 {
                return act.callId == "call-99" && act.action == .answer
            }
            return false
        }))

        try peerB.sendToMac(.callState(CallState(callId: "call-99", state: .ended, name: "Dana", number: "+15550100")))
        try await Task.sleep(for: .milliseconds(50))
        let clearCall = try capture.popAll().filter { ($0["method"] as? String) == "clear_live_activity" }
        XCTAssertEqual(
            (clearCall.last?["payload"] as? [String: Any])?["id"] as? String,
            RelayLiveActivityBuilder.callActivityId(deviceId: "phone-b", callId: "call-99")
        )

        // 3. Low battery warning & Ring Phone persistence
        try peerA.sendToMac(.deviceStatus(DeviceStatus(battery: 12, charging: false)))
        try peerA.sendToMac(.ringState(RingState(ringing: true)))
        try await Task.sleep(for: .milliseconds(50))
        let extraFrames = try capture.popAll().filter { ($0["method"] as? String) == "set_live_activity" }
        let extraIds = extraFrames.compactMap { ($0["payload"] as? [String: Any])?["id"] as? String }
        XCTAssertTrue(extraIds.contains("relay.battery.phone-a"))
        XCTAssertTrue(extraIds.contains("relay.ring.phone-a"))

        // 4. Transfer received with Open & Show in Finder callbacks
        let savedFile = stateRoot.appending(path: "photo.jpg")
        try Data("img".utf8).write(to: savedFile)
        let now = Date()
        var rec = TransferRecord(
            id: "tx-1",
            direction: .fromPhone,
            name: "photo.jpg",
            size: 3,
            mime: "image/jpeg",
            phase: .done,
            bytesDone: 3,
            createdAt: now,
            updatedAt: now
        )
        rec.savedURL = savedFile
        await controller.handleRelayEvent(RelayEvent(
            deviceId: "phone-a",
            deviceName: "Pixel 9",
            platform: .android,
            kind: .transferReceived(rec)
        ))
        let txFrames = try capture.popAll().filter { ($0["method"] as? String) == "set_live_activity" }
        let txPayload = try XCTUnwrap(txFrames.last?["payload"] as? [String: Any])
        let txGroup = ((txPayload["expanded"] as? [String: Any])?["children"] as? [[String: Any]])?
            .first(where: { ($0["type"] as? String) == "button_group" })
        let txButtons = try XCTUnwrap(txGroup?["buttons"] as? [[String: Any]])
        let revealId = try XCTUnwrap(txButtons.first(where: { ($0["title"] as? String) == "Show in Finder" })?["action_id"] as? String)
        let revealData = try JSONSerialization.data(withJSONObject: ["name": "button_clicked", "action_id": revealId])
        try await controller.handleFrame(RelayIPCFrame(kind: "event", method: "button_clicked", payloadData: revealData))
        XCTAssertEqual(revealedURLs.withLockedValue { $0 }, [savedFile])

        await controller.stop()
    }

    func testNotificationPreviewModesSettingsPersistenceAndActionButtons() async throws {
        let stateRoot = try makeTempDir()
        // Verify backward-compatible DevicePolicy decode defaults to .partial
        let legacyPolicy = try JSONDecoder().decode(DevicePolicy.self, from: Data("{}".utf8))
        XCTAssertEqual(legacyPolicy.notificationPreviewMode, .partial)

        let phone = DeviceRecord(id: "phone-1", fingerprint: "fp-1", name: "Pixel 9", model: "Pixel 9")
        let store = InMemoryDeviceStore(devices: [phone], defaultDeviceId: "phone-1")
        let identity = try Identity.generate(commonName: "Relay Preview Test")
        let engine = RelayEngine(
            store: store,
            macName: "Relay Preview Test",
            appVersion: "0.1.0",
            stateRoot: stateRoot,
            hostFingerprint: identity.fingerprint
        )
        let sim = SimulatedTransportAdapter(registry: engine.registry)
        await engine.addAdapter(sim)

        let capture = makeFrameCapture()
        let controller = RelayExtensionController(
            engine: engine,
            stateRoot: stateRoot,
            writer: capture.writer,
            networkEnabled: true,
            startControlServer: false,
            copyToPasteboard: { _ in }
        )

        try await controller.start()
        let initialPane = try XCTUnwrap(
            try capture.popAll()
                .filter { ($0["method"] as? String) == "set_settings_pane" }
                .last?["payload"] as? [String: Any]
        )
        let paneJSON = String(data: try JSONSerialization.data(withJSONObject: initialPane), encoding: .utf8) ?? ""
        XCTAssertTrue(paneJSON.contains("relay_notif_preview_mode"))
        XCTAssertTrue(paneJSON.contains("relay.notifications.preview_mode"))
        XCTAssertTrue(paneJSON.contains("\"Minimal\"") && paneJSON.contains("\"Partial\"") && paneJSON.contains("\"Full\""))

        let peer = try await sim.connect(fingerprint: "fp-1", deviceName: "Pixel 9")
        try await Task.sleep(for: .milliseconds(40))
        _ = try capture.popAll()

        for (index, mode) in [NotificationPreviewMode.minimal, .partial, .full].enumerated() {
            let changeData = try JSONSerialization.data(withJSONObject: [
                "name": "value_changed",
                "control_id": "relay_notif_preview_mode",
                "action_id": "relay.notifications.preview_mode",
                "value": mode.rawValue,
            ])
            try await controller.handleFrame(RelayIPCFrame(kind: "event", method: "value_changed", payloadData: changeData))
            _ = try capture.popAll()

            try peer.sendToMac(.notificationPosted(NotificationPosted(
                key: "notif-\(index)",
                packageName: "com.chat.app",
                appName: "Messages",
                title: "Alex",
                text: "See you soon!",
                postedAt: 1_700_000_000_000 + Int64(index),
                actions: [
                    NotificationButton(index: 0, title: "Mark Read"),
                    NotificationButton(index: 1, title: "Archive"),
                ],
                canReply: true,
                iconHash: "",
                isUpdate: false
            )))
            try await Task.sleep(for: .milliseconds(50))

            let frames = try capture.popAll().filter { ($0["method"] as? String) == "set_live_activity" }
            let payload = try XCTUnwrap(frames.last?["payload"] as? [String: Any])
            XCTAssertEqual(payload["presentation_mode"] as? String, mode.rawValue)

            let expanded = try XCTUnwrap(payload["expanded"] as? [String: Any])
            let children = try XCTUnwrap(expanded["children"] as? [[String: Any]])
            let btnGroup = try XCTUnwrap(children.first(where: { ($0["type"] as? String) == "button_group" }))
            let buttons = try XCTUnwrap(btnGroup["buttons"] as? [[String: Any]])
            let titles = buttons.compactMap { $0["title"] as? String }
            XCTAssertEqual(titles, ["Mark Read", "Archive", "Mute", "Dismiss"])

            if mode == .full {
                let archiveId = try XCTUnwrap(buttons.first(where: { ($0["title"] as? String) == "Archive" })?["action_id"] as? String)
                let clickData = try JSONSerialization.data(withJSONObject: ["name": "button_clicked", "action_id": archiveId])
                try await controller.handleFrame(RelayIPCFrame(kind: "event", method: "button_clicked", payloadData: clickData))
                try await Task.sleep(for: .milliseconds(40))
                XCTAssertTrue(peer.sentFromMac().contains(where: {
                    if case .notificationAction(let act) = $0 {
                        return act.key == "notif-\(index)" && act.actionIndex == 1
                    }
                    return false
                }))
            }
        }

        let reloaded = RelayExtensionSettingsStore(stateRoot: stateRoot)
        XCTAssertEqual(reloaded.current.defaultPolicy.notificationPreviewMode, .full)

        await controller.stop()
    }

    func testStandardAppIconAPICachesResolvesAndWiresIntoNotificationsAndDock() async throws {
        let stateRoot = try makeTempDir()
        let phone = DeviceRecord(id: "phone-icon", fingerprint: "fp-icon", name: "Pixel 9", model: "Pixel 9")
        let store = InMemoryDeviceStore(devices: [phone], defaultDeviceId: "phone-icon")
        let identity = try Identity.generate(commonName: "Relay Icon Test")
        let engine = RelayEngine(
            store: store,
            macName: "Relay Icon Test",
            appVersion: "0.1.0",
            stateRoot: stateRoot,
            hostFingerprint: identity.fingerprint
        )
        let sim = SimulatedTransportAdapter(registry: engine.registry)
        await engine.addAdapter(sim)

        let capture = makeFrameCapture()
        let controller = RelayExtensionController(
            engine: engine,
            stateRoot: stateRoot,
            writer: capture.writer,
            networkEnabled: true,
            startControlServer: false,
            copyToPasteboard: { _ in }
        )

        try await controller.start()
        _ = try capture.popAll()

        let peer = try await sim.connect(fingerprint: "fp-icon", deviceName: "Pixel 9")
        try await Task.sleep(for: .milliseconds(40))
        _ = try capture.popAll()

        // 1x1 valid PNG base64
        let samplePNG = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
        let sampleHash = "0123456789abcdef"

        try peer.sendToMac(.notificationIcon(NotificationIcon(hash: sampleHash, png: samplePNG)))
        try peer.sendToMac(.notificationPosted(NotificationPosted(
            key: "notif-icon-1",
            packageName: "com.whatsapp",
            appName: "WhatsApp",
            title: "Sam",
            text: "Icon test",
            postedAt: 1_700_000_000_000,
            actions: [NotificationButton(index: 0, title: "Reply")],
            canReply: true,
            iconHash: sampleHash,
            isUpdate: false
        )))
        try await Task.sleep(for: .milliseconds(60))

        // Verify RelayEngine Layer 1 getAppIcon & listAppIcons standard API
        guard case .appIcon(let iconSnap) = try await engine.execute(.getAppIcon(
            deviceId: "phone-icon",
            packageName: "com.whatsapp",
            iconHash: nil,
            includeDataURL: true
        )), let resolvedIcon = iconSnap else {
            return XCTFail("Expected cached RelayAppIconSnapshot for com.whatsapp")
        }
        XCTAssertEqual(resolvedIcon.iconHash, sampleHash)
        XCTAssertTrue(FileManager.default.fileExists(atPath: resolvedIcon.filePath))
        XCTAssertEqual(resolvedIcon.dataURL, "data:image/png;base64,\(samplePNG)")

        guard case .appIcons(_, let listed) = try await engine.execute(.listAppIcons(deviceId: "phone-icon")) else {
            return XCTFail("Expected listAppIcons result")
        }
        XCTAssertEqual(listed.count, 1)
        XCTAssertEqual(listed.first?.packageName, "com.whatsapp")

        // Verify set_live_activity notification payload references cached file icon
        let notifFrames = try capture.popAll().filter { ($0["method"] as? String) == "set_live_activity" }
        let notifPayload = try XCTUnwrap(notifFrames.last?["payload"] as? [String: Any])
        let leading = try XCTUnwrap(notifPayload["leading"] as? [String: Any])
        let leadChildren = try XCTUnwrap(leading["children"] as? [[String: Any]])
        let imageNode = try XCTUnwrap(leadChildren.first(where: { ($0["type"] as? String) == "image" }))
        let source = try XCTUnwrap(imageNode["source"] as? [String: Any])
        XCTAssertEqual(source["kind"] as? String, "file")
        XCTAssertEqual(source["url"] as? String, resolvedIcon.filePath)

        // Verify Dock Widget Notifications tab renders app icon node
        let dockPosted = NotificationPosted(
            key: "notif-icon-1",
            packageName: "com.whatsapp",
            appName: "WhatsApp",
            title: "Sam",
            text: "Icon test",
            postedAt: 1_700_000_000_000,
            actions: [],
            canReply: false,
            iconHash: sampleHash,
            isUpdate: false
        )
        let deviceSnap = try await engine.currentSnapshots().first!
        let dockSpec = RelayDockWidgetBuilder.buildSpec(from: RelayDockWidgetSnapshot(
            isEnabled: true,
            devices: [deviceSnap],
            selectedDeviceId: deviceSnap.id,
            activeTab: .notifications,
            notifications: [dockPosted],
            notificationIconPaths: [dockPosted.key: resolvedIcon.filePath]
        ))
        let dockJSON = String(
            data: try JSONSerialization.data(withJSONObject: dockSpec, options: [.withoutEscapingSlashes]),
            encoding: .utf8
        ) ?? ""
        XCTAssertTrue(dockJSON.contains("relay_dock_notif_icon_"))
        XCTAssertTrue(dockJSON.contains(resolvedIcon.filePath))

        // Verify RelayCLIParser standard commands for apps & icon
        let appsOp = try RelayCLIParser.parse(["apps", "phone-icon"])
        guard case .command(.listAppIcons(deviceId: "phone-icon"), _, _) = appsOp else {
            return XCTFail("Expected listAppIcons CLI parse")
        }
        let iconOp = try RelayCLIParser.parse(["icon", "phone-icon", "com.whatsapp", "--data-url"])
        guard case .command(.getAppIcon(deviceId: "phone-icon", packageName: "com.whatsapp", iconHash: nil, includeDataURL: true), _, _) = iconOp else {
            return XCTFail("Expected getAppIcon CLI parse")
        }

        await controller.stop()
    }

    func testIncomingCallAndActiveCallSingleDevicePayloadsIncludeCallerTextAndActionButtons() throws {
        let ringingCall = CallInfo(callId: "c-ring", name: nil, number: "+15550199", phase: .ringing, since: nil)
        let ringingPayload = RelayLiveActivityBuilder.callActivity(
            deviceId: "dev-1",
            deviceName: "Pixel 11 Pro XL",
            multiDevice: false,
            call: ringingCall,
            answerActionId: "ans-1",
            declineActionId: "dec-1",
            hangUpActionId: "hup-1"
        )
        XCTAssertEqual(ringingPayload["presentation_mode"] as? String, "partial")
        let expanded = try XCTUnwrap(ringingPayload["expanded"] as? [String: Any])
        let children = try XCTUnwrap(expanded["children"] as? [[String: Any]])
        let headline = try XCTUnwrap(children.first(where: { ($0["id"] as? String)?.hasSuffix("_caller") == true }))
        XCTAssertEqual(headline["content"] as? String, "+15550199")
        XCTAssertEqual(headline["style"] as? String, "headline")
        let meta = try XCTUnwrap(children.first(where: { ($0["id"] as? String)?.hasSuffix("_meta") == true }))
        XCTAssertEqual(meta["content"] as? String, "Incoming Call · Pixel 11 Pro XL")
        let btnGroup = try XCTUnwrap(children.first(where: { ($0["type"] as? String) == "button_group" }))
        let buttons = try XCTUnwrap(btnGroup["buttons"] as? [[String: Any]])
        XCTAssertEqual(buttons.compactMap { $0["title"] as? String }, ["Answer", "Decline"])

        let whatsappCall = CallInfo(callId: "c-wa", name: "Smily", number: nil, phase: .ringing, since: nil, appName: "WhatsApp")
        let waViaTrue = RelayLiveActivityBuilder.callActivity(
            deviceId: "dev-1",
            deviceName: "Pixel 11 Pro XL",
            multiDevice: false,
            call: whatsappCall,
            answerActionId: "ans-wa",
            declineActionId: "dec-wa",
            hangUpActionId: "hup-wa",
            showAppSourceInViaText: true
        )
        let waTrueChildren = try XCTUnwrap((waViaTrue["expanded"] as? [String: Any])?["children"] as? [[String: Any]])
        let waTrueHeadline = try XCTUnwrap(waTrueChildren.first(where: { ($0["id"] as? String)?.hasSuffix("_caller") == true }))
        XCTAssertEqual(waTrueHeadline["content"] as? String, "Smily via WhatsApp")

        let waViaFalse = RelayLiveActivityBuilder.callActivity(
            deviceId: "dev-1",
            deviceName: "Pixel 11 Pro XL",
            multiDevice: false,
            call: whatsappCall,
            answerActionId: "ans-wa2",
            declineActionId: "dec-wa2",
            hangUpActionId: "hup-wa2",
            showAppSourceInViaText: false
        )
        let waFalseChildren = try XCTUnwrap((waViaFalse["expanded"] as? [String: Any])?["children"] as? [[String: Any]])
        let waFalseHeadline = try XCTUnwrap(waFalseChildren.first(where: { ($0["id"] as? String)?.hasSuffix("_caller") == true }))
        XCTAssertEqual(waFalseHeadline["content"] as? String, "Smily")

        let activeCall = CallInfo(callId: "c-act", name: "Alex", number: "+15550199", phase: .active, since: nil)
        let activePayload = RelayLiveActivityBuilder.callActivity(
            deviceId: "dev-1",
            deviceName: "Pixel 11 Pro XL",
            multiDevice: true,
            call: activeCall,
            answerActionId: "ans-2",
            declineActionId: "dec-2",
            hangUpActionId: "hup-2"
        )
        XCTAssertEqual(activePayload["presentation_mode"] as? String, "partial")
        let activeChildren = try XCTUnwrap((activePayload["expanded"] as? [String: Any])?["children"] as? [[String: Any]])
        let activeMeta = try XCTUnwrap(activeChildren.first(where: { ($0["id"] as? String)?.hasSuffix("_meta") == true }))
        XCTAssertEqual(activeMeta["content"] as? String, "Active Call · +15550199 · Pixel 11 Pro XL")
        let activeButtons = try XCTUnwrap(activeChildren.first(where: { ($0["type"] as? String) == "button_group" })?["buttons"] as? [[String: Any]])
        XCTAssertEqual(activeButtons.compactMap { $0["title"] as? String }, ["Hang Up"])

        let ringPayload = RelayLiveActivityBuilder.ringActivity(deviceId: "dev-1", deviceName: "Pixel 11 Pro XL", stopActionId: "stop-1")
        XCTAssertEqual(ringPayload["presentation_mode"] as? String, "partial")
        let ringChildren = try XCTUnwrap((ringPayload["expanded"] as? [String: Any])?["children"] as? [[String: Any]])
        XCTAssertTrue(ringChildren.contains(where: { ($0["style"] as? String) == "headline" && ($0["content"] as? String) == "Ringing Pixel 11 Pro XL" }))
    }

    func testNotificationActionPreservesOriginalAndroidActionIndex() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "relay-live-action-idx-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }

        let phone = DeviceRecord(id: "phone-idx", fingerprint: "fp-idx", name: "Pixel 9", model: "Pixel 9")
        let store = InMemoryDeviceStore(devices: [phone], defaultDeviceId: "phone-idx")
        let identity = try Identity.generate(commonName: "Relay Action Index Test")
        let engine = RelayEngine(store: store, macName: "Mac", appVersion: "0.1.0", stateRoot: dir, hostFingerprint: identity.fingerprint)
        let sim = SimulatedTransportAdapter(registry: engine.registry)
        await engine.addAdapter(sim)
        let capture = makeFrameCapture()
        let controller = RelayExtensionController(
            engine: engine,
            stateRoot: dir,
            writer: capture.writer,
            networkEnabled: true,
            startControlServer: false,
            copyToPasteboard: { _ in }
        )
        try await controller.start()
        _ = try capture.popAll()

        let peer = try await sim.connect(fingerprint: "fp-idx", deviceName: "Pixel 9")
        try await Task.sleep(for: .milliseconds(40))
        _ = try capture.popAll()

        // Android filters out reply action at index 0, so Delete arrives with original index 2.
        try peer.sendToMac(.notificationPosted(NotificationPosted(
            key: "mail-1",
            packageName: "com.google.android.gm",
            appName: "Gmail",
            title: "Receipt",
            text: "Your order shipped",
            postedAt: 1_700_000_000_000,
            actions: [NotificationButton(index: 2, title: "Delete")],
            canReply: true,
            iconHash: "",
            isUpdate: false
        )))
        try await Task.sleep(for: .milliseconds(60))

        let notifFrames = try capture.popAll().filter { ($0["method"] as? String) == "set_live_activity" }
        let payload = try XCTUnwrap(notifFrames.last?["payload"] as? [String: Any])
        let expanded = try XCTUnwrap(payload["expanded"] as? [String: Any])
        let children = try XCTUnwrap(expanded["children"] as? [[String: Any]])
        let btnGroup = try XCTUnwrap(children.first(where: { ($0["type"] as? String) == "button_group" }))
        let buttons = try XCTUnwrap(btnGroup["buttons"] as? [[String: Any]])
        let deleteBtn = try XCTUnwrap(buttons.first(where: { ($0["title"] as? String) == "Delete" }))
        let deleteActionId = try XCTUnwrap(deleteBtn["action_id"] as? String)

        let clickPayload = try JSONSerialization.data(withJSONObject: [
            "name": "button_clicked",
            "action_id": deleteActionId,
        ])
        try await controller.handleFrame(RelayIPCFrame(kind: "event", method: "button_clicked", payloadData: clickPayload))
        try await Task.sleep(for: .milliseconds(50))

        let sent = peer.sentFromMac()
        XCTAssertTrue(sent.contains { msg in
            if case .notificationAction(let req) = msg {
                return req.key == "mail-1" && req.actionIndex == 2
            }
            return false
        })

        await controller.stop()
    }

    func testCallerAvatarCachedAndEmittedInCallLiveActivityPayload() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "relay-live-caller-avatar-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }

        let phone = DeviceRecord(id: "phone-call", fingerprint: "fp-call", name: "Pixel 9", model: "Pixel 9")
        let store = InMemoryDeviceStore(devices: [phone], defaultDeviceId: "phone-call")
        let identity = try Identity.generate(commonName: "Relay Caller Avatar Test")
        let engine = RelayEngine(store: store, macName: "Mac", appVersion: "0.1.0", stateRoot: dir, hostFingerprint: identity.fingerprint)
        let sim = SimulatedTransportAdapter(registry: engine.registry)
        await engine.addAdapter(sim)
        let capture = makeFrameCapture()
        let controller = RelayExtensionController(
            engine: engine,
            stateRoot: dir,
            writer: capture.writer,
            networkEnabled: true,
            startControlServer: false,
            copyToPasteboard: { _ in }
        )
        try await controller.start()
        _ = try capture.popAll()

        let peer = try await sim.connect(fingerprint: "fp-call", deviceName: "Pixel 9")
        try await Task.sleep(for: .milliseconds(40))
        _ = try capture.popAll()

        let samplePNG = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
        let sampleHash = "0123456789abcdef"
        try peer.sendToMac(.callAvatar(CallAvatar(hash: sampleHash, png: samplePNG)))
        try peer.sendToMac(.callState(CallState(
            callId: "call-42",
            state: .ringing,
            name: "Taylor",
            number: "+15550199",
            avatarHash: sampleHash
        )))
        try await Task.sleep(for: .milliseconds(60))

        let callFrames = try capture.popAll().filter { ($0["method"] as? String) == "set_live_activity" }
        let payload = try XCTUnwrap(callFrames.last?["payload"] as? [String: Any])
        let expanded = try XCTUnwrap(payload["expanded"] as? [String: Any])
        let children = try XCTUnwrap(expanded["children"] as? [[String: Any]])
        let avatarNode = try XCTUnwrap(children.first(where: { ($0["id"] as? String)?.hasSuffix("_avatar") == true }))
        let source = try XCTUnwrap(avatarNode["source"] as? [String: Any])
        XCTAssertEqual(source["kind"] as? String, "file")
        let avatarPath = try XCTUnwrap(source["url"] as? String)
        XCTAssertTrue(FileManager.default.fileExists(atPath: avatarPath))

        await controller.stop()
    }
}
