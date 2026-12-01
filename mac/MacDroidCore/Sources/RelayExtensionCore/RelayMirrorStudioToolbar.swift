import AppKit
import CoreVideo
import Foundation

/// Thread-safe bridge letting `RelayMirrorRecorder` read the latest Mac front-camera buffer and
/// live bubble layout off the main thread without actor hops.
final class RelayMirrorRecordingCameraBox: @unchecked Sendable {
    private let lock = NSLock()
    private var enabled = false
    private var layout = RelayMirrorCameraOverlayLayout()
    private let capture: RelayMirrorCameraCapture

    init(capture: RelayMirrorCameraCapture) {
        self.capture = capture
    }

    func setEnabled(_ on: Bool) {
        lock.withLock { enabled = on }
    }

    func setLayout(_ next: RelayMirrorCameraOverlayLayout) {
        lock.withLock { layout = next }
    }

    func snapshot() -> (buffer: CVPixelBuffer, layout: RelayMirrorCameraOverlayLayout)? {
        let state = lock.withLock { (enabled, layout) }
        guard state.0, let buffer = capture.latestPixelBuffer() else { return nil }
        return (buffer, state.1)
    }
}

/// Icon button with an `activeAlways` tracking area, subtle circular hover highlight, and dynamic tooltip text.
@MainActor
final class MirrorHoverIconButton: NSButton {
    var hoverTitle: String {
        didSet {
            toolTip = hoverTitle
            setAccessibilityLabel(hoverTitle)
            if isPointerInside {
                onHoverChanged?(self, hoverTitle)
            }
        }
    }
    var onHoverChanged: ((NSButton, String?) -> Void)?
    private(set) var isPointerInside = false
    private var hoverTrackingArea: NSTrackingArea?

    init(symbol: String, tip: String, action: @escaping () -> Void) {
        self.hoverTitle = tip
        super.init(frame: NSRect(x: 0, y: 0, width: 26, height: 26))
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)
        imagePosition = .imageOnly
        isBordered = false
        contentTintColor = .white
        toolTip = tip
        setAccessibilityLabel(tip)
        wantsLayer = true
        layer?.cornerRadius = 13
        layer?.masksToBounds = true

        let box = ClosureActionBox(action: action)
        target = box
        self.action = #selector(ClosureActionBox.invoke)
        objc_setAssociatedObject(self, &ClosureActionBox.key, box, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize { NSSize(width: 26, height: 26) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isPointerInside = true
        layer?.backgroundColor = NSColor.white.withAlphaComponent(0.14).cgColor
        onHoverChanged?(self, hoverTitle)
    }

    override func mouseExited(with event: NSEvent) {
        isPointerInside = false
        layer?.backgroundColor = nil
        onHoverChanged?(self, nil)
    }

    override func mouseDown(with event: NSEvent) {
        onHoverChanged?(self, nil)
        super.mouseDown(with: event)
    }

    private final class ClosureActionBox: NSObject {
        nonisolated(unsafe) static var key: UInt8 = 0
        let action: () -> Void
        init(action: @escaping () -> Void) { self.action = action }
        @objc func invoke() { action() }
    }
}

/// Bottom Liquid Glass HUD bar for `RelayMirrorWindowManager`: phone navigation + Record, Front-Camera PiP, Show Taps & Mute.
@MainActor
final class RelayMirrorStudioBar: NSVisualEffectView {
    let backButton: MirrorHoverIconButton
    let homeButton: MirrorHoverIconButton
    let recentsButton: MirrorHoverIconButton
    let recordButton: MirrorHoverIconButton
    let cameraButton: MirrorHoverIconButton
    let showTapsButton: MirrorHoverIconButton
    let muteButton: MirrorHoverIconButton
    private let timerLabel: NSTextField

    var onButtonHoverChanged: ((NSButton, String?) -> Void)?

    init(
        isMuted: Bool,
        supportsShowTaps: Bool,
        onBack: @escaping () -> Void,
        onHome: @escaping () -> Void,
        onRecents: @escaping () -> Void,
        onToggleRecord: @escaping () -> Void,
        onToggleCamera: @escaping () -> Void,
        onToggleShowTaps: @escaping () -> Void,
        onToggleMute: @escaping () -> Void
    ) {
        self.backButton = MirrorHoverIconButton(symbol: "chevron.left", tip: "Back", action: onBack)
        self.homeButton = MirrorHoverIconButton(symbol: "circle", tip: "Home", action: onHome)
        self.recentsButton = MirrorHoverIconButton(symbol: "square", tip: "Recents", action: onRecents)
        self.recordButton = MirrorHoverIconButton(symbol: "record.circle", tip: "Record Mirror Video", action: onToggleRecord)
        self.cameraButton = MirrorHoverIconButton(symbol: "person.crop.circle", tip: "Front Camera Overlay", action: onToggleCamera)
        self.showTapsButton = MirrorHoverIconButton(symbol: "hand.tap", tip: "Show Taps on Phone", action: onToggleShowTaps)
        self.muteButton = MirrorHoverIconButton(
            symbol: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
            tip: isMuted ? "Unmute Phone Audio" : "Mute Phone Audio",
            action: onToggleMute
        )
        self.timerLabel = NSTextField(labelWithString: "00:00")
        super.init(frame: .zero)

        material = .hudWindow
        blendingMode = .withinWindow
        state = .active

        timerLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        timerLabel.textColor = .systemRed
        timerLabel.isHidden = true
        showTapsButton.isHidden = !supportsShowTaps

        let buttons = [
            backButton, homeButton, recentsButton,
            recordButton, cameraButton, showTapsButton, muteButton,
        ]
        for btn in buttons {
            btn.onHoverChanged = { [weak self] sender, text in
                self?.onButtonHoverChanged?(sender, text)
            }
        }

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [
            backButton, homeButton, recentsButton,
            spacer,
            timerLabel, recordButton, cameraButton, showTapsButton, muteButton,
        ])
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.alignment = .centerY
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 36),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func setRecording(_ recording: Bool, elapsedSeconds: Int = 0) {
        let title = recording ? "Stop Recording" : "Record Mirror Video"
        recordButton.image = NSImage(
            systemSymbolName: recording ? "stop.circle.fill" : "record.circle",
            accessibilityDescription: title
        )
        recordButton.contentTintColor = recording ? .systemRed : .white
        recordButton.hoverTitle = title
        timerLabel.isHidden = !recording
        if recording {
            timerLabel.stringValue = String(format: "%02d:%02d", elapsedSeconds / 60, elapsedSeconds % 60)
        }
    }

    func setCameraActive(_ active: Bool) {
        let title = active ? "Hide Front Camera" : "Front Camera Overlay"
        cameraButton.image = NSImage(
            systemSymbolName: active ? "person.crop.circle.fill" : "person.crop.circle",
            accessibilityDescription: title
        )
        cameraButton.contentTintColor = active ? .systemBlue : .white
        cameraButton.hoverTitle = title
    }

    func setShowTapsActive(_ active: Bool) {
        let title = active ? "Hide Taps on Phone" : "Show Taps on Phone"
        showTapsButton.image = NSImage(
            systemSymbolName: active ? "hand.tap.fill" : "hand.tap",
            accessibilityDescription: title
        )
        showTapsButton.contentTintColor = active ? .systemBlue : .white
        showTapsButton.hoverTitle = title
    }

    func setMuted(_ muted: Bool) {
        let title = muted ? "Unmute Phone Audio" : "Mute Phone Audio"
        muteButton.image = NSImage(
            systemSymbolName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
            accessibilityDescription: title
        )
        muteButton.hoverTitle = title
    }
}

/// Crisp dark HUD tooltip pill anchored above the hovered Studio bar icon button.
@MainActor
final class RelayMirrorHoverTooltip: NSVisualEffectView {
    private let label = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = .hudWindow
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        layer?.borderWidth = 0.75
        layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
        isHidden = true

        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = .white
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
        ])
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    static func clampedOriginX(buttonMidX: CGFloat, tooltipWidth: CGFloat, containerWidth: CGFloat, margin: CGFloat = 8.0) -> CGFloat {
        let maxX = max(margin, containerWidth - tooltipWidth - margin)
        let idealX = buttonMidX - tooltipWidth * 0.5
        return min(max(idealX, margin), maxX)
    }

    func show(text: String, anchoredAbove button: NSButton, in container: NSView) {
        label.stringValue = text
        layoutSubtreeIfNeeded()
        let size = fittingSize
        let buttonRect = container.convert(button.bounds, from: button)
        let originX = Self.clampedOriginX(buttonMidX: buttonRect.midX, tooltipWidth: size.width, containerWidth: container.bounds.width)
        let originY = buttonRect.maxY + 6.0
        frame = NSRect(x: originX.rounded(), y: originY.rounded(), width: size.width.rounded(), height: size.height.rounded())
        isHidden = false
    }

    func hide() {
        isHidden = true
    }
}

/// Subtle auto-dismissing top status pill inside the mirror canvas for camera/recording/Show Taps feedback.
@MainActor
final class RelayMirrorStudioToast: NSVisualEffectView {
    private let label = NSTextField(labelWithString: "")
    private var dismissWorkItem: DispatchWorkItem?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = .hudWindow
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = true
        isHidden = true

        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = .white
        label.alignment = .center
        label.lineBreakMode = .byTruncatingMiddle
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func show(_ message: String, duration: TimeInterval = 2.6) {
        dismissWorkItem?.cancel()
        label.stringValue = message
        isHidden = false
        alphaValue = 1.0
        let item = DispatchWorkItem { [weak self] in
            self?.isHidden = true
        }
        dismissWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: item)
    }
}
