import AppKit
import CoreGraphics
import MacDroidCore
import RelayCore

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
        let studioBar: RelayMirrorStudioBar
        let toastBanner = RelayMirrorStudioToast()
        let hoverTooltip = RelayMirrorHoverTooltip()
        let cameraCapture = RelayMirrorCameraCapture()
        let cameraOverlayView = RelayMirrorCameraOverlayView(frame: .zero)
        let cameraBox: RelayMirrorRecordingCameraBox

        var isMuted: Bool
        var isRecording = false
        var isCameraOverlayOn = false
        var isShowTapsOn = false
        var recordingStartDate: Date?
        var recordingTimer: Timer?
        var activeRecorder: RelayMirrorRecorder?
        var destinationFolder: URL
        var showTapsCoordinator: RelayMirrorShowTapsCoordinator?
        var onRecordingSaved: (@Sendable (URL, Int64) -> Void)?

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
            showTapsCoordinator: RelayMirrorShowTapsCoordinator?,
            onCommand: @escaping (MirrorInputCommand) -> Void,
            onToggleMute: @escaping (Bool) -> Void,
            onRecordingSaved: (@Sendable (URL, Int64) -> Void)?,
            onUserClose: @escaping () -> Void,
            onRemoteStopped: @escaping () -> Void
        ) {
            self.deviceId = deviceId
            self.modelName = modelName
            self.platform = platform
            self.renderer = renderer
            self.showTapsCoordinator = showTapsCoordinator
            self.onRecordingSaved = onRecordingSaved
            self.isMuted = !policy.mirrorAudio
            self.isShowTapsOn = policy.mirrorShowTaps && platform == .android
            self.destinationFolder = (policy.receiveFolderPath?.isEmpty == false)
                ? URL(fileURLWithPath: policy.receiveFolderPath!, isDirectory: true)
                : URL(fileURLWithPath: NSHomeDirectory() + "/Downloads", isDirectory: true)
            self.cameraBox = RelayMirrorRecordingCameraBox(capture: cameraCapture)
            self.onUserClose = onUserClose
            self.onRemoteStopped = onRemoteStopped
            self.canvas = RelayMirrorCanvasView(displayLayer: renderer.layer)
            self.statusOverlay = NSTextField(labelWithString: "Tap Start on \(displayName)…")

            var barRef: RelayMirrorStudioBar?
            weak var weakSelf: SessionWindow?
            self.studioBar = RelayMirrorStudioBar(
                isMuted: !policy.mirrorAudio,
                supportsShowTaps: platform == .android,
                onBack: { onCommand(.key(.back)) },
                onHome: { onCommand(.key(.home)) },
                onRecents: { onCommand(.key(.recents)) },
                onToggleRecord: { weakSelf?.toggleRecording() },
                onToggleCamera: { weakSelf?.toggleCameraOverlay() },
                onToggleShowTaps: { weakSelf?.toggleShowTaps() },
                onToggleMute: {
                    guard let s = weakSelf else { return }
                    s.isMuted.toggle()
                    barRef?.setMuted(s.isMuted)
                    onToggleMute(s.isMuted)
                }
            )
            barRef = self.studioBar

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
            weakSelf = self

            window.title = displayName
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            window.backgroundColor = NSColor(white: 0.06, alpha: 1.0)
            window.level = policy.mirrorKeepOnTop ? .floating : .normal
            window.isReleasedWhenClosed = false
            window.delegate = self

            canvas.onInput = onCommand
            setupContent(winSize: winSize)
            window.center()

            if platform == .android {
                studioBar.setShowTapsActive(isShowTapsOn)
                Task { [weak self] in
                    let applied = await self?.showTapsCoordinator?.beginSession(desiredEnabled: policy.mirrorShowTaps) ?? false
                    await MainActor.run {
                        guard let self else { return }
                        if policy.mirrorShowTaps {
                            self.isShowTapsOn = applied
                            self.studioBar.setShowTapsActive(applied)
                        }
                    }
                }
            }
        }

        private func setupContent(winSize: CGSize) {
            let root = NSView(frame: NSRect(origin: .zero, size: winSize))
            canvas.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(canvas)

            statusOverlay.font = .systemFont(ofSize: 12.5, weight: .medium)
            statusOverlay.textColor = NSColor.white.withAlphaComponent(0.82)
            statusOverlay.alignment = .center
            statusOverlay.lineBreakMode = .byWordWrapping
            statusOverlay.translatesAutoresizingMaskIntoConstraints = false
            canvas.addSubview(statusOverlay)

            toastBanner.translatesAutoresizingMaskIntoConstraints = false
            canvas.addSubview(toastBanner)

            cameraOverlayView.isHidden = true
            cameraOverlayView.boundsProvider = { [weak self] in
                guard let self else { return .zero }
                return InputMapper.pictureRect(in: self.canvas.bounds.size, picture: self.effectivePictureSize)
            }
            cameraOverlayView.onLayoutChange = { [weak self] nextLayout in
                self?.cameraBox.setLayout(nextLayout)
            }
            canvas.addSubview(cameraOverlayView)
            canvas.onLayoutBoundsChange = { [weak self] in
                guard let self, self.isCameraOverlayOn else { return }
                self.cameraOverlayView.reposition()
            }
            canvas.onMagnify = { [weak self] magnification in
                guard let self, self.isCameraOverlayOn else { return }
                self.cameraOverlayView.applyMagnification(magnification)
            }

            studioBar.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(studioBar)
            root.addSubview(hoverTooltip)
            studioBar.onButtonHoverChanged = { [weak self, weak root] button, text in
                guard let self, let root else { return }
                if let text, !text.isEmpty {
                    self.hoverTooltip.show(text: text, anchoredAbove: button, in: root)
                } else {
                    self.hoverTooltip.hide()
                }
            }

            NSLayoutConstraint.activate([
                canvas.topAnchor.constraint(equalTo: root.topAnchor),
                canvas.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                canvas.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                canvas.bottomAnchor.constraint(equalTo: studioBar.topAnchor),

                statusOverlay.centerXAnchor.constraint(equalTo: canvas.centerXAnchor),
                statusOverlay.centerYAnchor.constraint(equalTo: canvas.centerYAnchor),
                statusOverlay.widthAnchor.constraint(lessThanOrEqualTo: canvas.widthAnchor, constant: -24),

                toastBanner.topAnchor.constraint(equalTo: canvas.topAnchor, constant: 28),
                toastBanner.centerXAnchor.constraint(equalTo: canvas.centerXAnchor),
                toastBanner.widthAnchor.constraint(lessThanOrEqualTo: canvas.widthAnchor, constant: -20),

                studioBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                studioBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                studioBar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            ])
            window.contentView = root
        }

        private var effectivePictureSize: CGSize {
            canvas.pictureSize.width > 0 ? canvas.pictureSize : aspect
        }

        private func toggleRecording() {
            if isRecording {
                stopActiveRecording(announce: true)
                return
            }
            let recorder = RelayMirrorRecorder(
                destinationFolder: destinationFolder,
                cameraProvider: { [cameraBox] in cameraBox.snapshot() }
            )
            activeRecorder = recorder
            isRecording = true
            recordingStartDate = Date()
            studioBar.setRecording(true, elapsedSeconds: 0)
            renderer.setRecorder(recorder)

            recordingTimer?.invalidate()
            recordingTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.isRecording, let start = self.recordingStartDate else { return }
                    self.studioBar.setRecording(true, elapsedSeconds: Int(Date().timeIntervalSince(start)))
                }
            }
            toastBanner.show("Recording started…", duration: 1.6)
        }

        private func stopActiveRecording(announce: Bool) {
            guard isRecording, let recorder = activeRecorder else { return }
            isRecording = false
            activeRecorder = nil
            recordingTimer?.invalidate()
            recordingTimer = nil
            recordingStartDate = nil
            renderer.setRecorder(nil)
            studioBar.setRecording(false)

            let savedCallback = onRecordingSaved
            let showToast = announce
            Task { [weak self] in
                do {
                    if let result = try await recorder.stop() {
                        savedCallback?(result.fileURL, result.byteCount)
                        if showToast {
                            await MainActor.run {
                                self?.toastBanner.show("Saved \(result.fileURL.lastPathComponent)", duration: 3.0)
                            }
                        }
                    } else if showToast {
                        await MainActor.run {
                            self?.toastBanner.show("No video frames captured yet.", duration: 2.2)
                        }
                    }
                } catch {
                    await MainActor.run {
                        self?.toastBanner.show("Recording error: \(error.localizedDescription)", duration: 3.0)
                    }
                }
            }
        }

        private func toggleCameraOverlay() {
            if isCameraOverlayOn {
                isCameraOverlayOn = false
                cameraBox.setEnabled(false)
                cameraOverlayView.isHidden = true
                cameraOverlayView.attachPreviewLayer(nil)
                cameraCapture.stop()
                studioBar.setCameraActive(false)
                return
            }

            Task { [weak self] in
                guard let self else { return }
                let result = await self.cameraCapture.start()
                await MainActor.run {
                    guard result.ok, let layer = self.cameraCapture.makePreviewLayer() else {
                        self.toastBanner.show(result.error ?? "Front camera unavailable.", duration: 3.2)
                        return
                    }
                    self.isCameraOverlayOn = true
                    self.cameraBox.setLayout(self.cameraOverlayView.layoutState)
                    self.cameraBox.setEnabled(true)
                    self.cameraOverlayView.attachPreviewLayer(layer)
                    self.cameraOverlayView.reposition()
                    self.cameraOverlayView.isHidden = false
                    self.studioBar.setCameraActive(true)
                    self.toastBanner.show("Drag to move · Pinch to resize", duration: 2.4)
                }
            }
        }

        private func toggleShowTaps() {
            guard platform == .android, let coordinator = showTapsCoordinator else { return }
            let target = !isShowTapsOn
            Task { [weak self] in
                let applied = await coordinator.setEnabled(target)
                await MainActor.run {
                    guard let self else { return }
                    if applied {
                        self.isShowTapsOn = target
                        self.studioBar.setShowTapsActive(target)
                        self.toastBanner.show(target ? "Show taps enabled on phone" : "Show taps disabled", duration: 1.8)
                    } else {
                        self.toastBanner.show("Connect ADB / Wireless Debugging to toggle Show taps", duration: 3.0)
                    }
                }
            }
        }

        func cleanupStudioResources() {
            stopActiveRecording(announce: false)
            if isCameraOverlayOn {
                isCameraOverlayOn = false
                cameraBox.setEnabled(false)
                cameraOverlayView.isHidden = true
                cameraOverlayView.attachPreviewLayer(nil)
                cameraCapture.stop()
                studioBar.setCameraActive(false)
            }
            if let coordinator = showTapsCoordinator {
                Task { await coordinator.endSession() }
            }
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
                if isCameraOverlayOn {
                    cameraOverlayView.reposition()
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
                cleanupStudioResources()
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
            cleanupStudioResources()
            stateTask?.cancel()
            stateTask = nil
            renderer.stop()
            onRemoteStopped = nil
            let closeHandler = onUserClose
            onUserClose = nil
            closeHandler?()
        }
    }

    private var windowsByDevice: [String: SessionWindow] = [:]

    func openMirror(
        deviceId: String,
        engine: RelayEngine,
        policy: DevicePolicy,
        onRecordingSaved: (@Sendable (URL, Int64) -> Void)? = nil
    ) async {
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

        let phoneBridge = await entity.extensions
        let showTaps = RelayMirrorShowTapsCoordinator(backend: RelayPhoneBridgeShowTapsBackend(bridge: phoneBridge))
        let sessionWin = SessionWindow(
            deviceId: deviceId,
            displayName: record.displayName,
            modelName: record.model,
            platform: record.platform,
            policy: policy,
            renderer: renderer,
            showTapsCoordinator: showTaps,
            onCommand: { cmd in
                Task { _ = try? await engine.execute(.sendMirrorInput(deviceId: deviceId, input: cmd)) }
            },
            onToggleMute: { muted in
                renderer.setMuted(muted)
            },
            onRecordingSaved: onRecordingSaved,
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
        existing.cleanupStudioResources()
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
