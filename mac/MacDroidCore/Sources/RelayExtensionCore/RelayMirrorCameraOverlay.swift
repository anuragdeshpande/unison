import AppKit
@preconcurrency import AVFoundation
import CoreGraphics
import Foundation

/// Normalized geometry for the draggable front-camera Picture-in-Picture overlay inside the mirror picture rect.
/// Normalized coordinates are top-left relative to the rendered phone picture (`0...1`), matching flipped AppKit views
/// and mapping 1:1 into CoreImage bottom-left pixel coordinates during MP4 recording compositing.
public struct RelayMirrorCameraOverlayLayout: Equatable, Sendable {
    public static let sizePresets: [CGFloat] = [0.18, 0.24, 0.32]
    public static let minSizeFraction: CGFloat = 0.12
    public static let maxSizeFraction: CGFloat = 0.55

    public var normalizedCenterX: CGFloat
    public var normalizedCenterY: CGFloat
    public var sizeFraction: CGFloat

    public init(
        normalizedCenterX: CGFloat = 0.80,
        normalizedCenterY: CGFloat = 0.84,
        sizeFraction: CGFloat = 0.24
    ) {
        self.normalizedCenterX = min(max(normalizedCenterX, 0.0), 1.0)
        self.normalizedCenterY = min(max(normalizedCenterY, 0.0), 1.0)
        self.sizeFraction = min(max(sizeFraction, Self.minSizeFraction), Self.maxSizeFraction)
    }

    /// Cycles through preset PiP bubble diameters (`18%`, `24%`, `32%` of short edge).
    public func cycledSize() -> Self {
        let currentIndex = Self.sizePresets.enumerated().min(by: {
            abs($0.element - sizeFraction) < abs($1.element - sizeFraction)
        })?.offset ?? 1
        let nextFraction = Self.sizePresets[(currentIndex + 1) % Self.sizePresets.count]
        return RelayMirrorCameraOverlayLayout(
            normalizedCenterX: normalizedCenterX,
            normalizedCenterY: normalizedCenterY,
            sizeFraction: nextFraction
        )
    }

    /// Scales the PiP bubble continuously from trackpad pinch (`NSEvent.magnification`) while keeping it inside `pictureRect`.
    public func scaled(by magnification: CGFloat, in pictureRect: CGRect, inset: CGFloat = 8.0) -> Self {
        let factor = max(0.25, 1.0 + magnification)
        let nextFraction = min(max(sizeFraction * factor, Self.minSizeFraction), Self.maxSizeFraction)
        let resized = RelayMirrorCameraOverlayLayout(
            normalizedCenterX: normalizedCenterX,
            normalizedCenterY: normalizedCenterY,
            sizeFraction: nextFraction
        )
        guard !pictureRect.isEmpty else { return resized }
        let clamped = resized.frame(in: pictureRect, inset: inset)
        return RelayMirrorCameraOverlayLayout(
            normalizedCenterX: (clamped.midX - pictureRect.minX) / pictureRect.width,
            normalizedCenterY: (clamped.midY - pictureRect.minY) / pictureRect.height,
            sizeFraction: nextFraction
        )
    }

    /// Computes a clamped top-left circular frame inside `pictureRect`.
    public func frame(in pictureRect: CGRect, inset: CGFloat = 8.0) -> CGRect {
        guard pictureRect.width > 0, pictureRect.height > 0 else { return .zero }
        let shortEdge = min(pictureRect.width, pictureRect.height)
        let maxDiameter = max(24.0, shortEdge - inset * 2.0)
        let minDiameter = min(48.0, maxDiameter)
        let diameter = min(max(minDiameter, shortEdge * sizeFraction), maxDiameter)
        let radius = diameter * 0.5

        let effectiveInsetX = min(inset, max(0.0, pictureRect.width * 0.5 - radius))
        let effectiveInsetY = min(inset, max(0.0, pictureRect.height * 0.5 - radius))

        let minCX = pictureRect.minX + effectiveInsetX + radius
        let maxCX = pictureRect.maxX - effectiveInsetX - radius
        let rawCX = pictureRect.minX + normalizedCenterX * pictureRect.width
        let cx = (minCX <= maxCX) ? min(max(rawCX, minCX), maxCX) : pictureRect.midX

        let minCY = pictureRect.minY + effectiveInsetY + radius
        let maxCY = pictureRect.maxY - effectiveInsetY - radius
        let rawCY = pictureRect.minY + normalizedCenterY * pictureRect.height
        let cy = (minCY <= maxCY) ? min(max(rawCY, minCY), maxCY) : pictureRect.midY

        return CGRect(x: cx - radius, y: cy - radius, width: diameter, height: diameter)
    }

    /// Returns a layout updated for a dragged center point in top-left canvas coordinates.
    public func moved(to canvasPoint: CGPoint, in pictureRect: CGRect, inset: CGFloat = 8.0) -> Self {
        guard pictureRect.width > 0, pictureRect.height > 0 else { return self }
        let tentative = RelayMirrorCameraOverlayLayout(
            normalizedCenterX: (canvasPoint.x - pictureRect.minX) / pictureRect.width,
            normalizedCenterY: (canvasPoint.y - pictureRect.minY) / pictureRect.height,
            sizeFraction: sizeFraction
        )
        let clamped = tentative.frame(in: pictureRect, inset: inset)
        return RelayMirrorCameraOverlayLayout(
            normalizedCenterX: (clamped.midX - pictureRect.minX) / pictureRect.width,
            normalizedCenterY: (clamped.midY - pictureRect.minY) / pictureRect.height,
            sizeFraction: sizeFraction
        )
    }

    /// Converts the overlay position into CoreImage bottom-left pixel coordinates for `videoSize`.
    public func coreImageRect(for videoSize: CGSize, inset: CGFloat? = nil) -> CGRect {
        guard videoSize.width > 0, videoSize.height > 0 else { return .zero }
        let resolvedInset = inset ?? max(8.0, min(videoSize.width, videoSize.height) * 0.025)
        let topLeftRect = frame(in: CGRect(origin: .zero, size: videoSize), inset: resolvedInset)
        return CGRect(
            x: topLeftRect.minX,
            y: videoSize.height - topLeftRect.maxY,
            width: topLeftRect.width,
            height: topLeftRect.height
        )
    }
}

/// Captures the Mac's front camera (`AVCaptureSession`) for live PiP preview and composited MP4 recording.
final class RelayMirrorCameraCapture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let sessionQueue = DispatchQueue(label: "com.archipelago.relay.mirror.camera.session")
    private let sampleQueue = DispatchQueue(label: "com.archipelago.relay.mirror.camera.samples", qos: .userInteractive)
    private let lock = NSLock()
    private var latestBuffer: CVPixelBuffer?
    private var session: AVCaptureSession?
    private var running = false

    func start() async -> (ok: Bool, error: String?) {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        if status == .denied || status == .restricted {
            return (false, "Allow Camera access for Archipelago in System Settings > Privacy & Security.")
        }
        if status == .notDetermined {
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            if !granted {
                return (false, "Camera access was declined.")
            }
        }

        return await withCheckedContinuation { continuation in
            sessionQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: (false, "Camera controller deallocated."))
                    return
                }
                if self.running, self.session != nil {
                    continuation.resume(returning: (true, nil))
                    return
                }
                guard let device = Self.preferredFrontCamera() else {
                    continuation.resume(returning: (false, "No front or built-in Mac camera detected."))
                    return
                }

                let captureSession = AVCaptureSession()
                captureSession.beginConfiguration()
                if captureSession.canSetSessionPreset(.medium) {
                    captureSession.sessionPreset = .medium
                }
                do {
                    let input = try AVCaptureDeviceInput(device: device)
                    guard captureSession.canAddInput(input) else {
                        captureSession.commitConfiguration()
                        continuation.resume(returning: (false, "Could not attach Mac front camera input."))
                        return
                    }
                    captureSession.addInput(input)
                } catch {
                    captureSession.commitConfiguration()
                    continuation.resume(returning: (false, "Camera input error: \(error.localizedDescription)"))
                    return
                }

                let output = AVCaptureVideoDataOutput()
                output.alwaysDiscardsLateVideoFrames = true
                output.videoSettings = [
                    kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
                ]
                output.setSampleBufferDelegate(self, queue: self.sampleQueue)
                guard captureSession.canAddOutput(output) else {
                    captureSession.commitConfiguration()
                    continuation.resume(returning: (false, "Could not attach Mac camera frame output."))
                    return
                }
                captureSession.addOutput(output)
                captureSession.commitConfiguration()

                captureSession.startRunning()
                self.lock.withLock { self.session = captureSession }
                self.running = true
                continuation.resume(returning: (true, nil))
            }
        }
    }

    @MainActor
    func makePreviewLayer() -> AVCaptureVideoPreviewLayer? {
        guard let activeSession = lock.withLock({ session }) else { return nil }
        return Self.makePreviewLayer(for: activeSession)
    }

    func stop() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let existing = self.lock.withLock {
                let s = self.session
                self.session = nil
                self.latestBuffer = nil
                return s
            }
            existing?.stopRunning()
            self.running = false
        }
    }

    func latestPixelBuffer() -> CVPixelBuffer? {
        lock.withLock { latestBuffer }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lock.withLock { latestBuffer = pixelBuffer }
    }

    private static func preferredFrontCamera() -> AVCaptureDevice? {
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
            ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .unspecified)
            ?? AVCaptureDevice.default(for: .video)
    }

    @MainActor
    private static func makePreviewLayer(for session: AVCaptureSession) -> AVCaptureVideoPreviewLayer {
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        layer.masksToBounds = true
        layer.cornerCurve = .circular
        if let conn = layer.connection, conn.isVideoMirroringSupported {
            conn.automaticallyAdjustsVideoMirroring = false
            conn.isVideoMirrored = true
        }
        return layer
    }
}

/// Interactive circular front-camera bubble rendered above the mirror canvas.
/// Intercepts pointer and pinch events locally so dragging never moves the window or taps the phone.
@MainActor
final class RelayMirrorCameraOverlayView: NSView {
    var layoutState = RelayMirrorCameraOverlayLayout()
    var onLayoutChange: (RelayMirrorCameraOverlayLayout) -> Void = { _ in }
    var boundsProvider: () -> CGRect = { .zero }

    private(set) var previewLayer: AVCaptureVideoPreviewLayer?
    private let previewMaskLayer = CAShapeLayer()
    private let borderRingLayer = CAShapeLayer()
    private var dragGrabOffset = CGPoint.zero
    private var isDragging = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        let root = CALayer()
        root.masksToBounds = true
        root.cornerCurve = .circular
        root.backgroundColor = NSColor.black.withAlphaComponent(0.85).cgColor
        layer = root

        borderRingLayer.fillColor = NSColor.clear.cgColor
        borderRingLayer.strokeColor = NSColor.white.withAlphaComponent(0.88).cgColor
        borderRingLayer.lineWidth = 2.0
        borderRingLayer.zPosition = 10
        root.addSublayer(borderRingLayer)

        toolTip = "Drag to move · Pinch to resize · Double-click to cycle size"
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func attachPreviewLayer(_ preview: AVCaptureVideoPreviewLayer?) {
        previewLayer?.mask = nil
        previewLayer?.removeFromSuperlayer()
        previewLayer = preview
        if let preview {
            preview.masksToBounds = true
            preview.cornerCurve = .circular
            preview.mask = previewMaskLayer
            layer?.insertSublayer(preview, below: borderRingLayer)
            if let conn = preview.connection, conn.isVideoMirroringSupported {
                conn.automaticallyAdjustsVideoMirroring = false
                conn.isVideoMirrored = true
            }
        }
        syncCircularGeometry()
    }

    override func layout() {
        super.layout()
        syncCircularGeometry()
    }

    func reposition() {
        let picRect = boundsProvider()
        guard !picRect.isEmpty else { return }
        frame = layoutState.frame(in: picRect)
        syncCircularGeometry()
    }

    private func syncCircularGeometry() {
        let rect = bounds
        let radius = rect.width * 0.5
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.cornerRadius = radius
        layer?.cornerCurve = .circular
        layer?.masksToBounds = true

        if let previewLayer {
            previewLayer.bounds = rect
            previewLayer.position = CGPoint(x: rect.midX, y: rect.midY)
            previewLayer.cornerRadius = radius
            previewLayer.cornerCurve = .circular
            previewLayer.masksToBounds = true
            previewMaskLayer.frame = rect
            previewMaskLayer.path = CGPath(ellipseIn: rect, transform: nil)
            if previewLayer.mask !== previewMaskLayer {
                previewLayer.mask = previewMaskLayer
            }
        }

        borderRingLayer.frame = rect
        borderRingLayer.path = CGPath(ellipseIn: rect.insetBy(dx: 1.0, dy: 1.0), transform: nil)
        CATransaction.commit()
    }

    func applyMagnification(_ magnification: CGFloat) {
        let picRect = boundsProvider()
        guard !picRect.isEmpty else { return }
        layoutState = layoutState.scaled(by: magnification, in: picRect)
        reposition()
        onLayoutChange(layoutState)
    }

    override func magnify(with event: NSEvent) {
        applyMagnification(event.magnification)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount >= 2 {
            let picRect = boundsProvider()
            layoutState = layoutState.cycledSize()
            reposition()
            if !picRect.isEmpty {
                layoutState = layoutState.moved(to: CGPoint(x: frame.midX, y: frame.midY), in: picRect)
                reposition()
            }
            onLayoutChange(layoutState)
            return
        }
        guard let container = superview else { return }
        let pt = container.convert(event.locationInWindow, from: nil)
        dragGrabOffset = CGPoint(x: frame.midX - pt.x, y: frame.midY - pt.y)
        isDragging = true
        borderRingLayer.strokeColor = NSColor.white.cgColor
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging, let container = superview else { return }
        let picRect = boundsProvider()
        guard !picRect.isEmpty else { return }
        let pt = container.convert(event.locationInWindow, from: nil)
        let targetCenter = CGPoint(x: pt.x + dragGrabOffset.x, y: pt.y + dragGrabOffset.y)
        layoutState = layoutState.moved(to: targetCenter, in: picRect)
        reposition()
        onLayoutChange(layoutState)
    }

    override func mouseUp(with event: NSEvent) {
        isDragging = false
        borderRingLayer.strokeColor = NSColor.white.withAlphaComponent(0.88).cgColor
    }
}
