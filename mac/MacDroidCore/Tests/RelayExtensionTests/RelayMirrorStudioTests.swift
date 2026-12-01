@preconcurrency import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import MacDroidCore
import NIOConcurrencyHelpers
@testable import RelayCore
@testable import RelayExtensionCore
import XCTest

final class RelayMirrorStudioTests: XCTestCase {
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
            .appending(path: "relay-mirror-studio-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirs.append(dir)
        return dir
    }

    private func makeSolidBGRABuffer(width: Int, height: Int, r: UInt8, g: UInt8, b: UInt8) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:],
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &buffer
        )
        XCTAssertEqual(status, kCVReturnSuccess)
        let px = try XCTUnwrap(buffer)
        CVPixelBufferLockBaseAddress(px, [])
        defer { CVPixelBufferUnlockBaseAddress(px, []) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(px)).assumingMemoryBound(to: UInt8.self)
        let bpr = CVPixelBufferGetBytesPerRow(px)
        for y in 0..<height {
            let row = base + y * bpr
            for x in 0..<width {
                let p = x * 4
                row[p + 0] = b
                row[p + 1] = g
                row[p + 2] = r
                row[p + 3] = 255
            }
        }
        return px
    }

    func testCameraOverlayLayoutClampingCoordinateMappingAndSizeCycle() {
        let picRect = CGRect(x: 20, y: 0, width: 320, height: 640)
        var layout = RelayMirrorCameraOverlayLayout()

        // Default bottom-right placement stays cleanly inside pictureRect
        let initialFrame = layout.frame(in: picRect)
        XCTAssertTrue(picRect.contains(initialFrame))
        XCTAssertEqual(initialFrame.width, initialFrame.height, accuracy: 0.01)

        // Dragging past top-left outside edge clamps cleanly inside pictureRect
        layout = layout.moved(to: CGPoint(x: -50, y: -50), in: picRect)
        let clampedTopLeft = layout.frame(in: picRect)
        XCTAssertGreaterThanOrEqual(clampedTopLeft.minX, picRect.minX + 7.9)
        XCTAssertGreaterThanOrEqual(clampedTopLeft.minY, picRect.minY + 7.9)

        // CoreImage coordinates flip Y: top-left bubble maps to top of CoreImage canvas (`maxY == videoH - inset`)
        let ciRect = layout.coreImageRect(for: CGSize(width: 720, height: 1440), inset: 18)
        XCTAssertGreaterThan(ciRect.midY, 1000.0)
        XCTAssertLessThan(ciRect.midX, 300.0)

        // Cycling size presets wraps around 0.18 -> 0.24 -> 0.32 -> 0.18
        let s1 = RelayMirrorCameraOverlayLayout(sizeFraction: 0.24).cycledSize()
        XCTAssertEqual(s1.sizeFraction, 0.32, accuracy: 0.001)
        let s2 = s1.cycledSize()
        XCTAssertEqual(s2.sizeFraction, 0.18, accuracy: 0.001)
    }

    func testRecorderCompositesCameraOverlayIntoValidPlayableMP4WithAudio() async throws {
        let destDir = try makeTempDir()
        let phoneBuffer = try makeSolidBGRABuffer(width: 360, height: 640, r: 15, g: 25, b: 190)
        let camBuffer = try makeSolidBGRABuffer(width: 160, height: 160, r: 240, g: 40, b: 30)
        let overlayLayout = RelayMirrorCameraOverlayLayout(normalizedCenterX: 0.25, normalizedCenterY: 0.20, sizeFraction: 0.30)

        final class PixelBox: @unchecked Sendable {
            let buffer: CVPixelBuffer
            init(_ buffer: CVPixelBuffer) { self.buffer = buffer }
        }
        let camBox = PixelBox(camBuffer)
        let camProvider: RelayMirrorRecorder.CameraSnapshotProvider = {
            (buffer: camBox.buffer, layout: overlayLayout)
        }
        let recorder = RelayMirrorRecorder(destinationFolder: destDir, cameraProvider: camProvider)

        // Append 12 frames (400ms @ 30fps) + matching 48kHz stereo PCM audio
        let pcm = Data(repeating: 0x08, count: 48_000 / 10 * 4)
        for i in 0..<12 {
            let pts = CMTime(value: Int64(i), timescale: 30)
            recorder.appendDecodedPixelBuffer(phoneBuffer, presentationTime: pts)
            if i % 3 == 0 {
                recorder.appendPhoneAudioPCM(pcm, presentationTime: CMTime(seconds: Double(i) / 30.0, preferredTimescale: 48_000))
            }
        }

        let resultOpt = try await recorder.stop()
        let result = try XCTUnwrap(resultOpt)
        XCTAssertEqual(result.frameCount, 12)
        XCTAssertEqual(result.fileURL.deletingLastPathComponent().standardizedFileURL, destDir.standardizedFileURL)
        XCTAssertTrue(result.fileURL.lastPathComponent.hasPrefix("Phone-Recording-"))
        XCTAssertTrue(result.fileURL.pathExtension == "mp4")
        XCTAssertGreaterThan(result.byteCount, 1024)

        // Verify zero temp files remain in destination directory
        let dirContents = try FileManager.default.contentsOfDirectory(atPath: destDir.path)
        XCTAssertEqual(dirContents, [result.fileURL.lastPathComponent])

        // Verify AVURLAsset contains both playable H.264 video and AAC audio tracks
        let asset = AVURLAsset(url: result.fileURL)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(videoTracks.count, 1)
        XCTAssertEqual(audioTracks.count, 1)
        let duration = try await asset.load(.duration)
        XCTAssertGreaterThan(CMTimeGetSeconds(duration), 0.25)

        // Extract first frame and confirm composited red camera bubble sits inside top-left region while bottom-right remains blue
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        let cgImage = try await generator.image(at: CMTime(value: 2, timescale: 30)).image
        let rep = NSBitmapImageRep(cgImage: cgImage)
        let bubbleCenterX = Int(CGFloat(cgImage.width) * 0.25)
        let bubbleCenterY = Int(CGFloat(cgImage.height) * 0.20)
        let bubblePixel = try XCTUnwrap(rep.colorAt(x: bubbleCenterX, y: bubbleCenterY)?.usingColorSpace(.deviceRGB))
        let bgPixel = try XCTUnwrap(rep.colorAt(x: cgImage.width - 20, y: cgImage.height - 20)?.usingColorSpace(.deviceRGB))

        XCTAssertGreaterThan(bubblePixel.redComponent, 0.70, "Expected red front-camera PiP pixel inside composited MP4 bubble")
        XCTAssertGreaterThan(bgPixel.blueComponent, 0.50, "Expected blue phone screen pixel outside camera PiP bubble")
    }

    func testShowTapsCoordinatorSnapshotsEnablesTogglesAndRestoresOriginalState() async {
        final class FakeShowTapsBackend: RelayShowTapsBackend, @unchecked Sendable {
            private let box = NIOLockedValueBox<(current: Bool, history: [Bool])>((false, []))
            init(initial: Bool) { box.withLockedValue { $0.current = initial } }
            func getShowTouches() async -> Bool? { box.withLockedValue { $0.current } }
            func setShowTouches(_ enabled: Bool) async -> Bool {
                box.withLockedValue {
                    $0.current = enabled
                    $0.history.append(enabled)
                }
                return true
            }
            var current: Bool { box.withLockedValue { $0.current } }
            var writes: [Bool] { box.withLockedValue { $0.history } }
        }

        // 1. Phone starts with Show Taps = false -> setting enabled turns it on -> ending session restores false
        let backend = FakeShowTapsBackend(initial: false)
        let coordinator = RelayMirrorShowTapsCoordinator(backend: backend)
        let started = await coordinator.beginSession(desiredEnabled: true)
        XCTAssertTrue(started)
        XCTAssertTrue(backend.current)
        await coordinator.endSession()
        XCTAssertFalse(backend.current)
        XCTAssertEqual(backend.writes, [true, false])

        // 2. If user manually toggles Show Taps during an optional session, ending still restores original `true`
        let alreadyOnBackend = FakeShowTapsBackend(initial: true)
        let coordinator2 = RelayMirrorShowTapsCoordinator(backend: alreadyOnBackend)
        _ = await coordinator2.beginSession(desiredEnabled: false)
        XCTAssertTrue(alreadyOnBackend.current)
        _ = await coordinator2.setEnabled(false)
        XCTAssertFalse(alreadyOnBackend.current)
        await coordinator2.endSession()
        XCTAssertTrue(alreadyOnBackend.current, "Ending mirror session must restore phone's original show_touches=true state")
    }

    func testDevicePolicyMirrorShowTapsBackwardCompatibleDecodeAndSDUIToggle() throws {
        // Legacy persisted JSON without `mirrorShowTaps` must default to false cleanly
        let legacyJSON = """
        {"askEachTime":false,"clipboardHistoryCapacity":20,"clipboardReceiveEnabled":true,"clipboardSendEnabled":true,"incomingCallsEnabled":true,"mirrorAudio":true,"mirrorFPS":60,"mirrorKeepOnTop":false,"mirrorQuality":1920,"mirrorShowLatency":true,"mirrorVolumeLevel":1,"notificationsEnabled":true}
        """
        let decoded = try JSONDecoder().decode(DevicePolicy.self, from: Data(legacyJSON.utf8))
        XCTAssertFalse(decoded.mirrorShowTaps)

        var enabledPolicy = decoded
        enabledPolicy.mirrorShowTaps = true
        let snap = RelaySettingsSnapshot(
            isEnabled: true,
            hostStatus: HostStatusSnapshot(macName: "Mac", fingerprint: "fp", formattedFingerprint: "FP", endpoints: [], activePairing: nil),
            devices: [],
            selectedDeviceId: nil,
            activePolicy: enabledPolicy,
            mutedApps: [],
            clipboardItemCount: 0
        )
        let tree = RelaySettingsPaneBuilder.buildSettingsPane(from: snap)
        let treeJSON = String(data: try JSONSerialization.data(withJSONObject: tree), encoding: .utf8) ?? ""
        XCTAssertTrue(treeJSON.contains("relay.mirror.show_taps"))
        XCTAssertTrue(treeJSON.contains("Show Taps on Phone While Mirroring"))
    }

    @MainActor
    func testStudioBarDynamicHoverTitlesAndTooltipClamping() {
        let bar = RelayMirrorStudioBar(
            isMuted: false,
            supportsShowTaps: true,
            onBack: {},
            onHome: {},
            onRecents: {},
            onToggleRecord: {},
            onToggleCamera: {},
            onToggleShowTaps: {},
            onToggleMute: {}
        )

        XCTAssertEqual(bar.backButton.hoverTitle, "Back")
        XCTAssertEqual(bar.homeButton.hoverTitle, "Home")
        XCTAssertEqual(bar.recentsButton.hoverTitle, "Recents")
        XCTAssertEqual(bar.recordButton.hoverTitle, "Record Mirror Video")
        XCTAssertEqual(bar.cameraButton.hoverTitle, "Front Camera Overlay")
        XCTAssertEqual(bar.showTapsButton.hoverTitle, "Show Taps on Phone")
        XCTAssertEqual(bar.muteButton.hoverTitle, "Mute Phone Audio")

        bar.setRecording(true, elapsedSeconds: 5)
        XCTAssertEqual(bar.recordButton.hoverTitle, "Stop Recording")
        bar.setCameraActive(true)
        XCTAssertEqual(bar.cameraButton.hoverTitle, "Hide Front Camera")
        bar.setShowTapsActive(true)
        XCTAssertEqual(bar.showTapsButton.hoverTitle, "Hide Taps on Phone")
        bar.setMuted(true)
        XCTAssertEqual(bar.muteButton.hoverTitle, "Unmute Phone Audio")

        // Edge buttons must clamp horizontally inside the Mirror window container
        let leftClamped = RelayMirrorHoverTooltip.clampedOriginX(buttonMidX: 12, tooltipWidth: 110, containerWidth: 320)
        XCTAssertEqual(leftClamped, 8.0, accuracy: 0.01)
        let rightClamped = RelayMirrorHoverTooltip.clampedOriginX(buttonMidX: 308, tooltipWidth: 130, containerWidth: 320)
        XCTAssertEqual(rightClamped, 182.0, accuracy: 0.01)
    }

    @MainActor
    func testCameraOverlayPinchResizeClampingAndCircularNoWindowDrag() {
        let picRect = CGRect(x: 0, y: 0, width: 320, height: 640)
        let overlay = RelayMirrorCameraOverlayView(frame: .zero)
        overlay.boundsProvider = { picRect }
        let fakeSession = AVCaptureSession()
        let previewLayer = AVCaptureVideoPreviewLayer(session: fakeSession)
        overlay.attachPreviewLayer(previewLayer)

        XCTAssertFalse(overlay.mouseDownCanMoveWindow, "Dragging camera overlay must never drag the mirror window")

        // Enlarge near edge via pinch -> grows sizeFraction and stays inside pictureRect
        overlay.layoutState = RelayMirrorCameraOverlayLayout(normalizedCenterX: 0.95, normalizedCenterY: 0.95, sizeFraction: 0.24)
        overlay.applyMagnification(0.50)
        XCTAssertEqual(overlay.layoutState.sizeFraction, 0.36, accuracy: 0.001)
        XCTAssertTrue(picRect.contains(overlay.frame))

        // Pinch bounds clamp cleanly to maxSizeFraction and minSizeFraction
        overlay.applyMagnification(2.0)
        XCTAssertEqual(overlay.layoutState.sizeFraction, RelayMirrorCameraOverlayLayout.maxSizeFraction, accuracy: 0.001)
        overlay.applyMagnification(-0.95)
        overlay.applyMagnification(-0.95)
        XCTAssertEqual(overlay.layoutState.sizeFraction, RelayMirrorCameraOverlayLayout.minSizeFraction, accuracy: 0.001)

        // Both overlay host layer & previewLayer must carry circular radius + masksToBounds + shape mask
        overlay.reposition()
        XCTAssertEqual(overlay.layer?.cornerRadius ?? -1, overlay.bounds.width * 0.5, accuracy: 0.1)
        XCTAssertTrue(overlay.layer?.masksToBounds ?? false)
        XCTAssertEqual(previewLayer.cornerRadius, overlay.bounds.width * 0.5, accuracy: 0.1)
        XCTAssertTrue(previewLayer.masksToBounds)
        XCTAssertNotNil(previewLayer.mask)
    }

    func testMirroredClickTapIndicatorStateAndCompositedRecording() throws {
        // 1. State box emits active indicator only when enabled and fades smoothly after release
        let box = RelayMirrorTapStateBox()
        box.pointerDown(atNormalized: CGPoint(x: 0.5, y: 0.5))
        XCTAssertNil(box.currentIndicator(now: 100.0), "Disabled Show Taps must emit nil")

        box.setEnabled(true)
        box.pointerDown(atNormalized: CGPoint(x: 0.30, y: 0.70))
        let pressed = try XCTUnwrap(box.currentIndicator(now: 100.0))
        XCTAssertEqual(pressed.alpha, 1.0, accuracy: 0.001)
        XCTAssertEqual(pressed.scale, 1.0, accuracy: 0.001)

        box.pointerUp(atUptime: 100.0)
        let fading = try XCTUnwrap(box.currentIndicator(now: 100.11))
        XCTAssertGreaterThan(fading.alpha, 0.3)
        XCTAssertLessThan(fading.alpha, 0.7)
        XCTAssertGreaterThan(fading.scale, 1.1)
        XCTAssertNil(box.currentIndicator(now: 100.30), "Expired fade must stop emitting indicator")

        // 2. Compositor burns bright white tap dot at CoreImage Y-flipped normalized coordinate
        let darkPhone = try makeSolidBGRABuffer(width: 360, height: 640, r: 10, g: 12, b: 18)
        let compositor = RelayMirrorFrameCompositor()

        let untouched = try XCTUnwrap(compositor.composite(
            phoneBuffer: darkPhone, cameraBuffer: nil, layout: RelayMirrorCameraOverlayLayout(), tapIndicator: nil, outputPool: nil
        ))
        XCTAssertTrue(untouched === darkPhone, "Zero-copy fast path expected when both camera and tap are inactive")

        let composited = try XCTUnwrap(compositor.composite(
            phoneBuffer: darkPhone,
            cameraBuffer: nil,
            layout: RelayMirrorCameraOverlayLayout(),
            tapIndicator: RelayMirrorTapIndicatorState(normalizedX: 0.25, normalizedY: 0.25, alpha: 1.0, scale: 1.0),
            outputPool: nil
        ))
        let ciImage = CIImage(cvPixelBuffer: composited)
        let context = CIContext()
        let cg = try XCTUnwrap(context.createCGImage(ciImage, from: ciImage.extent))
        let rep = NSBitmapImageRep(cgImage: cg)
        let tapPixel = try XCTUnwrap(rep.colorAt(x: Int(360 * 0.25), y: Int(640 * 0.25))?.usingColorSpace(.deviceRGB))
        let cornerPixel = try XCTUnwrap(rep.colorAt(x: 340, y: 620)?.usingColorSpace(.deviceRGB))
        XCTAssertGreaterThan(tapPixel.redComponent, 0.45, "Expected bright tap indicator over dark phone frame")
        XCTAssertLessThan(cornerPixel.redComponent, 0.15, "Unclicked corner must remain dark")
    }
}
