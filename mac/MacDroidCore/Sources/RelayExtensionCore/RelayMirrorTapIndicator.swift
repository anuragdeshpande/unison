import AppKit
import CoreGraphics
import CoreImage
import Foundation
import MacDroidCore

/// Snapshot of an active or fading tap indicator on the mirrored phone screen (`0...1` top-left picture space).
public struct RelayMirrorTapIndicatorState: Equatable, Sendable {
    public static let diameterFraction: CGFloat = 0.065
    public static let fadeDuration: TimeInterval = 0.22

    public var normalizedX: CGFloat
    public var normalizedY: CGFloat
    public var alpha: CGFloat
    public var scale: CGFloat

    public init(normalizedX: CGFloat, normalizedY: CGFloat, alpha: CGFloat = 1.0, scale: CGFloat = 1.0) {
        self.normalizedX = min(max(normalizedX, 0.0), 1.0)
        self.normalizedY = min(max(normalizedY, 0.0), 1.0)
        self.alpha = min(max(alpha, 0.0), 1.0)
        self.scale = max(0.5, scale)
    }

    public func frame(in pictureRect: CGRect) -> CGRect {
        guard pictureRect.width > 0, pictureRect.height > 0 else { return .zero }
        let baseDiameter = min(max(18.0, min(pictureRect.width, pictureRect.height) * Self.diameterFraction), 44.0)
        let diameter = baseDiameter * scale
        let cx = pictureRect.minX + normalizedX * pictureRect.width
        let cy = pictureRect.minY + normalizedY * pictureRect.height
        return CGRect(x: cx - diameter * 0.5, y: cy - diameter * 0.5, width: diameter, height: diameter)
    }

    public func coreImageRect(for videoSize: CGSize) -> CGRect {
        guard videoSize.width > 0, videoSize.height > 0 else { return .zero }
        let topLeft = frame(in: CGRect(origin: .zero, size: videoSize))
        return CGRect(
            x: topLeft.minX,
            y: videoSize.height - topLeft.maxY,
            width: topLeft.width,
            height: topLeft.height
        )
    }
}

/// Thread-safe state tracking pointer presses/drags on the mirror canvas so MP4 recording captures Mac clicks cleanly.
public final class RelayMirrorTapStateBox: @unchecked Sendable {
    private let lock = NSLock()
    private var enabled = false
    private var isDown = false
    private var point = CGPoint.zero
    private var releasedAtUptime: TimeInterval?

    public init() {}

    public func setEnabled(_ on: Bool) {
        lock.withLock {
            enabled = on
            if !on {
                isDown = false
                releasedAtUptime = nil
            }
        }
    }

    public func pointerDown(atNormalized point: CGPoint) {
        lock.withLock {
            guard enabled else { return }
            self.point = point
            self.isDown = true
            self.releasedAtUptime = nil
        }
    }

    public func pointerMoved(toNormalized point: CGPoint) {
        lock.withLock {
            guard enabled, isDown else { return }
            self.point = point
        }
    }

    public func pointerUp(atUptime now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        lock.withLock {
            guard enabled, isDown else { return }
            self.isDown = false
            self.releasedAtUptime = now
        }
    }

    public func currentIndicator(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> RelayMirrorTapIndicatorState? {
        lock.withLock {
            guard enabled else { return nil }
            if isDown {
                return RelayMirrorTapIndicatorState(normalizedX: point.x, normalizedY: point.y, alpha: 1.0, scale: 1.0)
            }
            guard let releasedAtUptime else { return nil }
            let elapsed = max(0.0, now - releasedAtUptime)
            let progress = elapsed / RelayMirrorTapIndicatorState.fadeDuration
            guard progress < 1.0 else {
                self.releasedAtUptime = nil
                return nil
            }
            let alpha = 1.0 - progress
            let scale = 1.0 + 0.35 * progress
            return RelayMirrorTapIndicatorState(normalizedX: point.x, normalizedY: point.y, alpha: alpha, scale: scale)
        }
    }
}

/// Crisp Android-style circular touch ripple drawn on `RelayMirrorCanvasView` for Mac pointer clicks and drags.
@MainActor
final class RelayMirrorTapIndicatorLayer {
    let layer = CAShapeLayer()
    private var hideWorkItem: DispatchWorkItem?

    init() {
        layer.fillColor = NSColor.white.withAlphaComponent(0.55).cgColor
        layer.strokeColor = NSColor.white.withAlphaComponent(0.92).cgColor
        layer.lineWidth = 2.0
        layer.shadowColor = NSColor.black.cgColor
        layer.shadowOpacity = 0.42
        layer.shadowRadius = 4.0
        layer.shadowOffset = .zero
        layer.zPosition = 5
        layer.isHidden = true
    }

    func show(at normalizedPoint: CGPoint, in pictureRect: CGRect) {
        hideWorkItem?.cancel()
        hideWorkItem = nil
        let rect = RelayMirrorTapIndicatorState(normalizedX: normalizedPoint.x, normalizedY: normalizedPoint.y)
            .frame(in: pictureRect)
        guard !rect.isEmpty else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAllAnimations()
        layer.bounds = CGRect(origin: .zero, size: rect.size)
        layer.position = CGPoint(x: rect.midX, y: rect.midY)
        layer.path = CGPath(ellipseIn: layer.bounds.insetBy(dx: 1.0, dy: 1.0), transform: nil)
        layer.opacity = 1.0
        layer.transform = CATransform3DIdentity
        layer.isHidden = false
        CATransaction.commit()
    }

    func releaseAndFade() {
        guard !layer.isHidden else { return }
        hideWorkItem?.cancel()
        let dur = RelayMirrorTapIndicatorState.fadeDuration

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1.0
        fade.toValue = 0.0
        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 1.0
        scale.toValue = 1.35

        let group = CAAnimationGroup()
        group.animations = [fade, scale]
        group.duration = dur
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        group.fillMode = .forwards
        group.isRemovedOnCompletion = false
        layer.add(group, forKey: "tapFade")

        let item = DispatchWorkItem { [weak self] in
            self?.hideImmediately()
        }
        hideWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + dur, execute: item)
    }

    func hideImmediately() {
        hideWorkItem?.cancel()
        hideWorkItem = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAllAnimations()
        layer.isHidden = true
        CATransaction.commit()
    }
}

extension RelayMirrorFrameCompositor {
    private static let tapDotTemplateSize: CGFloat = 96.0

    private static let sharedTapDotCIImage: CIImage? = {
        let dim = Int(tapDotTemplateSize)
        let size = CGSize(width: dim, height: dim)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: dim, height: dim, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.clear(CGRect(origin: .zero, size: size))

        // Subtle dark outer halo + translucent white core + crisp white rim matching Android show_touches
        let outer = CGRect(origin: .zero, size: size).insetBy(dx: 3.0, dy: 3.0)
        ctx.setStrokeColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.32))
        ctx.setLineWidth(3.0)
        ctx.strokeEllipse(in: outer)

        let body = CGRect(origin: .zero, size: size).insetBy(dx: 5.5, dy: 5.5)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.58))
        ctx.fillEllipse(in: body)
        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.94))
        ctx.setLineWidth(5.0)
        ctx.strokeEllipse(in: body)

        guard let cg = ctx.makeImage() else { return nil }
        return CIImage(cgImage: cg)
    }()

    func tapBadge(for indicator: RelayMirrorTapIndicatorState, videoSize: CGSize) -> CIImage? {
        guard indicator.alpha > 0.01, let template = Self.sharedTapDotCIImage else { return nil }
        let ciRect = indicator.coreImageRect(for: videoSize)
        guard !ciRect.isEmpty else { return nil }

        let scaleX = ciRect.width / Self.tapDotTemplateSize
        let scaleY = ciRect.height / Self.tapDotTemplateSize
        var dot = template.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
        if indicator.alpha < 0.999, let filter = CIFilter(name: "CIColorMatrix") {
            filter.setValue(dot, forKey: kCIInputImageKey)
            filter.setValue(CIVector(x: 0, y: 0, z: 0, w: indicator.alpha), forKey: "inputAVector")
            if let faded = filter.outputImage {
                dot = faded
            }
        }
        return dot.transformed(by: CGAffineTransform(translationX: ciRect.minX.rounded(), y: ciRect.minY.rounded()))
    }
}
