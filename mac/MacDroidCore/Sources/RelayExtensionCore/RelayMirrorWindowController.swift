import AppKit
import CoreGraphics
import MacDroidCore
import RelayCore

/// Computes true 1:1 physical screen-point dimensions so placing a phone against the Mac screen matches its size.
public enum RelayMirrorWindowSizing {
    /// Physical screen width in millimeters for common device classes.
    public static func estimatedPhysicalWidthMm(model: String, platform: DevicePlatform) -> CGFloat {
        let lower = model.lowercased()
        if lower.contains("duo") || lower.contains("fold") {
            return 130.0
        }
        if lower.contains("tab") || lower.contains("ipad") {
            return 175.0
        }
        if lower.contains("xl") || lower.contains("pro max") || lower.contains("ultra") || lower.contains("plus") {
            return 76.6
        }
        if lower.contains("mini") || lower.contains("se") {
            return 64.2
        }
        return platform == .ios ? 71.5 : 72.0
    }

    /// Calculates window content size matching physical millimeters using `CGDisplayScreenSize`, clamped to screen visible height.
    public static func physicalWindowSize(
        model: String,
        platform: DevicePlatform,
        aspect: CGSize,
        screenFrame: CGRect,
        screenPhysicalSizeMm: CGSize,
        chromeHeight: CGFloat = 34.0
    ) -> CGSize {
        let safeAspectW = max(1.0, aspect.width)
        let safeAspectH = max(1.0, aspect.height)
        let aspectRatio = safeAspectH / safeAspectW

        let pointsPerMm: CGFloat = (screenPhysicalSizeMm.width > 40.0 && screenFrame.width > 200.0)
            ? (screenFrame.width / screenPhysicalSizeMm.width)
            : 4.5

        let widthMm = estimatedPhysicalWidthMm(model: model, platform: platform)
        let physicalW = widthMm * pointsPerMm
        let maxW = max(240.0, screenFrame.width * 0.75)
        let maxH = max(320.0, screenFrame.height * 0.88 - chromeHeight)

        var contentW = min(max(220.0, physicalW), maxW)
        var contentH = (contentW * aspectRatio).rounded()
        if contentH > maxH {
            contentH = maxH
            contentW = (contentH / aspectRatio).rounded()
        }
        return CGSize(width: contentW.rounded(), height: (contentH + chromeHeight).rounded())
    }
}

/// Manages active native 1:1 floating mirror windows on the Mac desktop for `RelayExtension`.
@MainActor
public final class RelayMirrorWindowManager: NSObject, NSWindowDelegate {
    public static let shared = RelayMirrorWindowManager()

    @MainActor
    private final class SessionWindow: NSObject, NSWindowDelegate {
        let deviceId: String
        let modelName: String
        let platform: DevicePlatform
        let window: NSWindow
        let canvas: RelayMirrorCanvasView
        let renderer: RelayMirrorRenderer
        let statusOverlay: NSTextField
        let muteButton: NSButton
        var isMuted: Bool
        var aspect = CGSize(width: 9, height: 20)
        var stateTask: Task<Void, Never>?
        var onUserClose: (() -> Void)?
        var onRemoteStopped: (() -> Void)?
        private var sawActivePhase = false
        private var isCleaningUp = false

        init(
            deviceId: String,
            displayName: String,
            modelName: String,
            platform: DevicePlatform,
            policy: DevicePolicy,
            renderer: RelayMirrorRenderer,
            onCommand: @escaping (MirrorInputCommand) -> Void,
            onToggleMute: @escaping (Bool) -> Void,
            onUserClose: @escaping () -> Void,
            onRemoteStopped: @escaping () -> Void
        ) {
            self.deviceId = deviceId
            self.modelName = modelName
            self.platform = platform
            self.renderer = renderer
            self.isMuted = !policy.mirrorAudio
            self.onUserClose = onUserClose
            self.onRemoteStopped = onRemoteStopped
            self.canvas = RelayMirrorCanvasView(displayLayer: renderer.layer)
            self.statusOverlay = NSTextField(labelWithString: "Tap Start on \(displayName)…")
            self.muteButton = NSButton()

            let screen = NSScreen.main ?? NSScreen.screens.first
            let screenFrame = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
            let screenID = (screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
            let mmSize = CGDisplayScreenSize(screenID)
            let winSize = RelayMirrorWindowSizing.physicalWindowSize(
                model: modelName,
                platform: platform,
                aspect: aspect,
                screenFrame: screenFrame,
                screenPhysicalSizeMm: mmSize
            )

            self.window = NSWindow(
                contentRect: NSRect(origin: .zero, size: winSize),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            super.init()

            window.title = displayName
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            window.backgroundColor = NSColor(white: 0.06, alpha: 1.0)
            window.level = policy.mirrorKeepOnTop ? .floating : .normal
            window.isReleasedWhenClosed = false
            window.delegate = self

            canvas.onInput = onCommand
            setupContent(displayName: displayName, winSize: winSize, onCommand: onCommand, onToggleMute: onToggleMute)
            window.center()
        }

        private func setupContent(
            displayName: String,
            winSize: CGSize,
            onCommand: @escaping (MirrorInputCommand) -> Void,
            onToggleMute: @escaping (Bool) -> Void
        ) {
            let root = NSView(frame: NSRect(origin: .zero, size: winSize))
            canvas.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(canvas)

            statusOverlay.font = .systemFont(ofSize: 12.5, weight: .medium)
            statusOverlay.textColor = NSColor.white.withAlphaComponent(0.82)
            statusOverlay.alignment = .center
            statusOverlay.lineBreakMode = .byWordWrapping
            statusOverlay.translatesAutoresizingMaskIntoConstraints = false
            canvas.addSubview(statusOverlay)

            let bar = NSVisualEffectView()
            bar.material = .hudWindow
            bar.blendingMode = .withinWindow
            bar.state = .active
            bar.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(bar)

            let backBtn = Self.makeBarButton(symbol: "chevron.left", tip: "Back") { onCommand(.key(.back)) }
            let homeBtn = Self.makeBarButton(symbol: "circle", tip: "Home") { onCommand(.key(.home)) }
            let recentsBtn = Self.makeBarButton(symbol: "square", tip: "Recents") { onCommand(.key(.recents)) }

            muteButton.image = NSImage(systemSymbolName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill", accessibilityDescription: "Mute")
            muteButton.isBordered = false
            muteButton.contentTintColor = .white
            muteButton.target = self
            muteButton.action = #selector(muteClicked)
            muteButton.translatesAutoresizingMaskIntoConstraints = false
            self.toggleMuteHandler = onToggleMute

            let stack = NSStackView(views: [backBtn, homeBtn, recentsBtn, NSView(), muteButton])
            stack.orientation = NSUserInterfaceLayoutOrientation.horizontal
            stack.spacing = 14
            stack.alignment = NSLayoutConstraint.Attribute.centerY
            stack.translatesAutoresizingMaskIntoConstraints = false
            bar.addSubview(stack)

            NSLayoutConstraint.activate([
                canvas.topAnchor.constraint(equalTo: root.topAnchor),
                canvas.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                canvas.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                canvas.bottomAnchor.constraint(equalTo: bar.topAnchor),

                statusOverlay.centerXAnchor.constraint(equalTo: canvas.centerXAnchor),
                statusOverlay.centerYAnchor.constraint(equalTo: canvas.centerYAnchor),
                statusOverlay.widthAnchor.constraint(lessThanOrEqualTo: canvas.widthAnchor, constant: -24),

                bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                bar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
                bar.heightAnchor.constraint(equalToConstant: 34),

                stack.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 14),
                stack.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -14),
                stack.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            ])
            window.contentView = root
        }

        private var toggleMuteHandler: ((Bool) -> Void)?

        @objc private func muteClicked() {
            isMuted.toggle()
            muteButton.image = NSImage(systemSymbolName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill", accessibilityDescription: "Mute")
            toggleMuteHandler?(isMuted)
        }

        private static func makeBarButton(symbol: String, tip: String, action: @escaping () -> Void) -> NSButton {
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

        func updatePhase(_ state: MirrorState) {
            canvas.controlEnabled = state.controlAvailable
            switch state.phase {
            case .idle:
                statusOverlay.stringValue = "Mirror Idle"
                statusOverlay.isHidden = false
            case .starting:
                sawActivePhase = true
                statusOverlay.stringValue = "Tap \"Start now\" on your phone to stream…"
                statusOverlay.isHidden = false
            case .streaming(let width, let height, _):
                sawActivePhase = true
                statusOverlay.isHidden = true
                if width > 0 && height > 0 {
                    let nextAspect = CGSize(width: width, height: height)
                    canvas.pictureSize = nextAspect
                    if nextAspect != aspect {
                        aspect = nextAspect
                        resizePreservingPhysicalScale()
                    }
                } else {
                    resizePreservingPhysicalScale()
                }
                if !window.isVisible {
                    window.center()
                }
                window.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            case .stopped(let reason):
                // `MirrorSession.states` replays its latest state on subscription; ignore a prior
                // session's `.stopped` phase so opening the window before `.startMirror` never
                // tears down the newly started mirror session.
                guard sawActivePhase, !isCleaningUp else { return }
                isCleaningUp = true
                statusOverlay.stringValue = "Mirror stopped (\(reason))"
                statusOverlay.isHidden = false
                stateTask?.cancel()
                stateTask = nil
                renderer.stop()
                onUserClose = nil
                let remoteStop = onRemoteStopped
                onRemoteStopped = nil
                window.orderOut(nil)
                remoteStop?()
            }
        }

        private func resizePreservingPhysicalScale() {
            let screen = window.screen ?? NSScreen.main ?? NSScreen.screens.first
            let screenFrame = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
            let screenID = (screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
            let size = RelayMirrorWindowSizing.physicalWindowSize(
                model: modelName,
                platform: platform,
                aspect: aspect,
                screenFrame: screenFrame,
                screenPhysicalSizeMm: CGDisplayScreenSize(screenID)
            )
            var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: size))
            frame.origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
            window.setFrame(frame, display: true, animate: true)
        }

        func windowWillClose(_ notification: Notification) {
            guard !isCleaningUp else { return }
            isCleaningUp = true
            stateTask?.cancel()
            stateTask = nil
            renderer.stop()
            onRemoteStopped = nil
            let closeHandler = onUserClose
            onUserClose = nil
            closeHandler?()
        }
    }

    private final class ClosureActionBox: NSObject {
        nonisolated(unsafe) static var key: UInt8 = 0
        let action: () -> Void
        init(action: @escaping () -> Void) { self.action = action }
        @objc func invoke() { action() }
    }

    private var windowsByDevice: [String: SessionWindow] = [:]

    func openMirror(deviceId: String, engine: RelayEngine, policy: DevicePolicy) async {
        guard let entity = await engine.registry.entity(id: deviceId) else { return }
        if let existing = windowsByDevice[deviceId] {
            let currentState = await entity.mirror.state
            existing.updatePhase(currentState)
            return
        }
        let record = await entity.record
        let renderer = RelayMirrorRenderer(muted: !policy.mirrorAudio) {
            Task { _ = try? await engine.execute(.sendMirrorInput(deviceId: deviceId, input: .requestKeyframe)) }
        }
        await entity.mirror.setSink(renderer)

        let sessionWin = SessionWindow(
            deviceId: deviceId,
            displayName: record.displayName,
            modelName: record.model,
            platform: record.platform,
            policy: policy,
            renderer: renderer,
            onCommand: { cmd in
                Task { _ = try? await engine.execute(.sendMirrorInput(deviceId: deviceId, input: cmd)) }
            },
            onToggleMute: { muted in
                renderer.setMuted(muted)
            },
            onUserClose: { [weak self] in
                self?.windowsByDevice.removeValue(forKey: deviceId)
                Task {
                    await entity.mirror.setSink(nil)
                    _ = try? await engine.execute(.stopMirror(deviceId: deviceId))
                }
            },
            onRemoteStopped: { [weak self] in
                self?.windowsByDevice.removeValue(forKey: deviceId)
                Task {
                    await entity.mirror.setSink(nil)
                }
            }
        )
        windowsByDevice[deviceId] = sessionWin

        let initial = await entity.mirror.state
        sessionWin.updatePhase(initial)
        let stream = await entity.mirror.states
        sessionWin.stateTask = Task { @MainActor [weak sessionWin] in
            for await state in stream {
                sessionWin?.updatePhase(state)
            }
        }
    }

    func closeMirror(deviceId: String) {
        guard let existing = windowsByDevice.removeValue(forKey: deviceId) else { return }
        existing.onUserClose = nil
        existing.onRemoteStopped = nil
        existing.stateTask?.cancel()
        existing.stateTask = nil
        existing.renderer.stop()
        existing.window.close()
    }

    internal func activeMirrorWindow(for deviceId: String) -> NSWindow? {
        windowsByDevice[deviceId]?.window
    }

    internal func applyMirrorStateForTesting(deviceId: String, state: MirrorState) {
        windowsByDevice[deviceId]?.updatePhase(state)
    }
}

/// Live AppKit desktop launcher wiring floating 1:1 mirror windows and native `NSOpenPanel` pickers into `RelayExtension`.
public struct LiveRelayAuxiliarySurfaceLauncher: RelayAuxiliarySurfaceLauncher {
    private let engine: RelayEngine

    public init(engine: RelayEngine) {
        self.engine = engine
    }

    public func open(_ request: RelayAuxiliarySurfaceRequest) async -> Bool {
        switch request {
        case .mirror(let deviceId, let policy):
            await RelayMirrorWindowManager.shared.openMirror(deviceId: deviceId, engine: engine, policy: policy)
            return true
        case .photos:
            return true
        case .sendFilePicker(let deviceId):
            Task { @MainActor in
                let panel = NSOpenPanel()
                panel.canChooseFiles = true
                panel.canChooseDirectories = false
                panel.allowsMultipleSelection = true
                panel.prompt = "Send to Phone"
                NSApp.activate(ignoringOtherApps: true)
                let paths = panel.runModal() == .OK ? panel.urls.map(\.path) : []
                guard !paths.isEmpty else { return }
                Task.detached {
                    _ = try? await engine.execute(.sendFiles(target: .device(deviceId), paths: paths))
                }
            }
            return true
        }
    }

    public func closeMirror(deviceId: String) async {
        await RelayMirrorWindowManager.shared.closeMirror(deviceId: deviceId)
    }
}
