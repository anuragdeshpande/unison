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

/// Bottom Liquid Glass HUD bar for `RelayMirrorWindowManager`: phone navigation + Record, Front-Camera PiP, Show Taps & Mute.
@MainActor
final class RelayMirrorStudioBar: NSVisualEffectView {
    private final class ClosureActionBox: NSObject {
        nonisolated(unsafe) static var key: UInt8 = 0
        let action: () -> Void
        init(action: @escaping () -> Void) { self.action = action }
        @objc func invoke() { action() }
    }

    private let recordButton: NSButton
    private let cameraButton: NSButton
    private let showTapsButton: NSButton
    private let muteButton: NSButton
    private let timerLabel: NSTextField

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
        self.recordButton = Self.makeIconButton(symbol: "record.circle", tip: "Record Mirror Video", action: onToggleRecord)
        self.cameraButton = Self.makeIconButton(symbol: "person.crop.circle", tip: "Toggle Front Camera Overlay", action: onToggleCamera)
        self.showTapsButton = Self.makeIconButton(symbol: "hand.tap", tip: "Show Taps on Phone", action: onToggleShowTaps)
        self.muteButton = Self.makeIconButton(
            symbol: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
            tip: "Mute Phone Audio",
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

        let backBtn = Self.makeIconButton(symbol: "chevron.left", tip: "Back", action: onBack)
        let homeBtn = Self.makeIconButton(symbol: "circle", tip: "Home", action: onHome)
        let recentsBtn = Self.makeIconButton(symbol: "square", tip: "Recents", action: onRecents)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [
            backBtn, homeBtn, recentsBtn,
            spacer,
            timerLabel, recordButton, cameraButton, showTapsButton, muteButton,
        ])
        stack.orientation = .horizontal
        stack.spacing = 12
        stack.alignment = .centerY
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 36),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func setRecording(_ recording: Bool, elapsedSeconds: Int = 0) {
        recordButton.image = NSImage(
            systemSymbolName: recording ? "stop.circle.fill" : "record.circle",
            accessibilityDescription: recording ? "Stop Recording" : "Record Mirror Video"
        )
        recordButton.contentTintColor = recording ? .systemRed : .white
        recordButton.toolTip = recording ? "Stop Recording" : "Record Mirror Video"
        timerLabel.isHidden = !recording
        if recording {
            let mins = elapsedSeconds / 60
            let secs = elapsedSeconds % 60
            timerLabel.stringValue = String(format: "%02d:%02d", mins, secs)
        }
    }

    func setCameraActive(_ active: Bool) {
        cameraButton.image = NSImage(
            systemSymbolName: active ? "person.crop.circle.fill" : "person.crop.circle",
            accessibilityDescription: "Toggle Front Camera Overlay"
        )
        cameraButton.contentTintColor = active ? .systemBlue : .white
    }

    func setShowTapsActive(_ active: Bool) {
        showTapsButton.image = NSImage(
            systemSymbolName: active ? "hand.tap.fill" : "hand.tap",
            accessibilityDescription: "Show Taps on Phone"
        )
        showTapsButton.contentTintColor = active ? .systemBlue : .white
    }

    func setMuted(_ muted: Bool) {
        muteButton.image = NSImage(
            systemSymbolName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
            accessibilityDescription: "Mute Phone Audio"
        )
    }

    private static func makeIconButton(symbol: String, tip: String, action: @escaping () -> Void) -> NSButton {
        let box = ClosureActionBox(action: action)
        let btn = NSButton()
        btn.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)
        btn.isBordered = false
        btn.contentTintColor = .white
        btn.toolTip = tip
        btn.target = box
        btn.action = #selector(ClosureActionBox.invoke)
        objc_setAssociatedObject(btn, &ClosureActionBox.key, box, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return btn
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
