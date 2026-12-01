import AppKit
import AVFoundation
import MacDroidCore
import RelayCore

/// Hardware-accelerated H.264 video & 48 kHz PCM audio renderer implementing `MirrorFrameSink`.
final class RelayMirrorRenderer: MirrorFrameSink, @unchecked Sendable {
    let layer = AVSampleBufferDisplayLayer()
    private let renderer: AVSampleBufferVideoRenderer
    private let videoQueue = DispatchQueue(label: "com.archipelago.relay.mirror.video", qos: .userInteractive)
    private let audioQueue = DispatchQueue(label: "com.archipelago.relay.mirror.audio", qos: .userInteractive)
    private let audioEngine = AVAudioEngine()
    private let audioNode = AVAudioPlayerNode()
    private let audioFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: false)!
    private var jitter = AudioJitter()
    private var bufferedFrames = 0
    private var epoch = 0
    private var isMuted = true

    private let lock = NSLock()
    private var waiting = 0
    private var format: CMVideoFormatDescription?
    private var backlog = VideoBacklog()
    private var activeRecorder: RelayMirrorRecorder?
    private let requestKeyFrame: @Sendable () -> Void

    @MainActor
    init(muted: Bool = false, requestKeyFrame: @escaping @Sendable () -> Void) {
        self.requestKeyFrame = requestKeyFrame
        self.isMuted = muted
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = CGColor.black
        renderer = layer.sampleBufferRenderer
        audioEngine.attach(audioNode)
        audioEngine.connect(audioNode, to: audioEngine.mainMixerNode, format: audioFormat)
        if !muted {
            try? audioEngine.start()
        }
    }

    func setMuted(_ muted: Bool) {
        audioQueue.async { [self] in
            isMuted = muted
            epoch += 1
            jitter = AudioJitter()
            bufferedFrames = 0
            if muted {
                audioNode.stop()
                audioEngine.stop()
            } else {
                try? audioEngine.start()
            }
        }
    }

    func setRecorder(_ recorder: RelayMirrorRecorder?) {
        videoQueue.async { [self] in
            lock.withLock { activeRecorder = recorder }
            if recorder != nil && format != nil {
                requestKeyFrame()
            }
        }
    }

    func stop() {
        lock.withLock { activeRecorder = nil }
        videoQueue.async { [self] in
            format = nil
            backlog = VideoBacklog()
            renderer.flush(removingDisplayedImage: true, completionHandler: nil)
        }
        audioQueue.async { [self] in
            epoch += 1
            audioNode.stop()
            audioEngine.stop()
        }
    }

    func deliver(_ frame: MirrorFrame) {
        switch frame.type {
        case .audio:
            playAudio(frame.payload)
        case .config, .video:
            lock.withLock { waiting += 1 }
            videoQueue.async { [self] in
                let behind = lock.withLock {
                    waiting -= 1
                    return waiting
                }
                renderVideo(frame, waiting: behind)
            }
        }
    }

    private func renderVideo(_ frame: MirrorFrame, waiting: Int) {
        if frame.type == .config {
            guard let sets = H264.parameterSets(in: frame.payload),
                  let next = try? H264.formatDescription(sps: sets.sps, pps: sets.pps) else {
                return
            }
            format = next
            backlog.resync()
            return
        }
        guard let format else { return }
        switch backlog.admit(keyFrame: frame.keyFrame, waiting: waiting) {
        case .drop:
            return
        case .dropAndRequestKeyFrame:
            requestKeyFrame()
            return
        case .show:
            break
        }
        if renderer.status == .failed {
            renderer.flush()
            backlog.resync()
            requestKeyFrame()
            return
        }
        guard let sample = try? H264.sampleBuffer(accessUnit: frame.payload, format: format) else { return }
        if let recorder = lock.withLock({ activeRecorder }) {
            recorder.appendH264Sample(sample, format: format, isKeyFrame: frame.keyFrame)
        }
        renderer.enqueue(sample)
    }

    private func playAudio(_ pcm: Data) {
        if let recorder = lock.withLock({ activeRecorder }) {
            recorder.appendPhoneAudioPCM(pcm)
        }
        audioQueue.async { [self] in
            guard !isMuted, audioEngine.isRunning else { return }
            let frames = pcm.count / 4
            guard frames > 0 else { return }
            let decision = jitter.decide(bufferedMillis: Double(bufferedFrames) / 48.0, chunkMillis: Double(frames) / 48.0)
            guard case .schedule(let startPlayback) = decision else { return }
            if !jitter.playing && audioNode.isPlaying { audioNode.pause() }
            guard let buffer = AVAudioPCMBuffer(pcmFormat: audioFormat, frameCapacity: AVAudioFrameCount(frames)) else { return }
            buffer.frameLength = AVAudioFrameCount(frames)
            pcm.withUnsafeBytes { raw in
                let samples = raw.bindMemory(to: Int16.self)
                let left = buffer.floatChannelData![0]
                let right = buffer.floatChannelData![1]
                for i in 0..<frames {
                    left[i] = Float(Int16(littleEndian: samples[2 * i])) / 32_768.0
                    right[i] = Float(Int16(littleEndian: samples[2 * i + 1])) / 32_768.0
                }
            }
            bufferedFrames += frames
            let scheduledIn = epoch
            audioNode.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                guard let self else { return }
                audioQueue.async {
                    if self.epoch == scheduledIn { self.bufferedFrames -= frames }
                }
            }
            if startPlayback { audioNode.play() }
        }
    }
}

/// Captures mouse & keyboard input over the mirrored display layer and forwards normalized `MirrorInputCommand`s.
@MainActor
final class RelayMirrorCanvasView: NSView {
    let displayLayer: AVSampleBufferDisplayLayer
    var pictureSize: CGSize = .zero
    var controlEnabled = false
    var showTapsEnabled = false {
        didSet {
            if !showTapsEnabled {
                tapIndicatorLayer.hideImmediately()
            }
        }
    }
    var onInput: (MirrorInputCommand) -> Void = { _ in }
    var onTapIndicatorEvent: ((PointerAction, CGPoint) -> Void)?
    var onLayoutBoundsChange: (() -> Void)?
    var onMagnify: ((CGFloat) -> Void)?
    private let tapIndicatorLayer = RelayMirrorTapIndicatorLayer()
    private var throttle = MoveThrottle()
    private var isDragging = false

    init(displayLayer: AVSampleBufferDisplayLayer) {
        self.displayLayer = displayLayer
        super.init(frame: .zero)
        wantsLayer = true
        layer = CALayer()
        layer?.backgroundColor = NSColor.black.cgColor
        displayLayer.frame = bounds
        displayLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        layer?.addSublayer(displayLayer)
        layer?.addSublayer(tapIndicatorLayer.layer)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { !controlEnabled }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func magnify(with event: NSEvent) {
        onMagnify?(event.magnification)
    }

    override func layout() {
        super.layout()
        displayLayer.frame = bounds
        onLayoutBoundsChange?()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        sendPointer(.down, event)
    }

    override func mouseDragged(with event: NSEvent) { sendPointer(.move, event) }
    override func mouseUp(with event: NSEvent) { sendPointer(.up, event) }
    override func rightMouseDown(with event: NSEvent) {
        if controlEnabled { onInput(.key(.back)) }
    }

    override func scrollWheel(with event: NSEvent) {
        guard controlEnabled,
              let cmd = RelayMirrorInputBridge.scrollCommand(
                  at: convert(event.locationInWindow, from: nil),
                  deltaX: event.scrollingDeltaX,
                  deltaY: event.scrollingDeltaY,
                  precise: event.hasPreciseScrollingDeltas,
                  viewSize: bounds.size,
                  pictureSize: pictureSize
              ) else { return }
        onInput(cmd)
    }

    override func keyDown(with event: NSEvent) {
        guard controlEnabled else {
            super.keyDown(with: event)
            return
        }
        let isCmd = event.modifierFlags.contains(.command)
        if let cmd = RelayMirrorInputBridge.keyCommand(keyCode: event.keyCode, characters: event.characters, command: isCmd) {
            onInput(cmd)
        } else {
            super.keyDown(with: event)
        }
    }

    private func sendPointer(_ action: PointerAction, _ event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let activePictureSize = pictureSize.width > 0 ? pictureSize : bounds.size
        if showTapsEnabled {
            updateTapIndicator(action: action, point: pt, activePictureSize: activePictureSize)
        }

        guard controlEnabled else { return }
        let ms = Int64(event.timestamp * 1000)
        if action == .move {
            guard isDragging, throttle.allows(atMillis: ms) else { return }
        }
        guard let cmd = RelayMirrorInputBridge.pointerCommand(at: pt, viewSize: bounds.size, pictureSize: pictureSize, action: action, timestampMs: ms) else {
            if isDragging && action != .down {
                isDragging = false
                onInput(.pointer(action: .cancel, x: 0, y: 0, t: ms))
            }
            return
        }
        if action == .down { isDragging = true }
        if action == .up || action == .cancel { isDragging = false }
        onInput(cmd)
    }

    private func updateTapIndicator(action: PointerAction, point: CGPoint, activePictureSize: CGSize) {
        let picRect = InputMapper.pictureRect(in: bounds.size, picture: activePictureSize)
        switch action {
        case .down, .move:
            if let frac = InputMapper.fraction(of: point, in: bounds.size, picture: activePictureSize) {
                tapIndicatorLayer.show(at: frac, in: picRect)
                onTapIndicatorEvent?(action, frac)
            } else {
                tapIndicatorLayer.releaseAndFade()
                onTapIndicatorEvent?(.up, .zero)
            }
        case .up, .cancel:
            tapIndicatorLayer.releaseAndFade()
            onTapIndicatorEvent?(action, .zero)
        }
    }
}
