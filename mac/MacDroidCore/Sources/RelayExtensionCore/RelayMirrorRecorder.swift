@preconcurrency import AVFoundation
import CoreGraphics
import CoreImage
@preconcurrency import CoreMedia
import CoreVideo
import Foundation
import MacDroidCore
@preconcurrency import VideoToolbox

/// Result metadata emitted once a mirror session MP4 recording finishes writing and moves to its destination folder.
public struct RelayMirrorRecordingResult: Equatable, Sendable {
    public let fileURL: URL
    public let byteCount: Int64
    public let durationSeconds: Double
    public let frameCount: Int

    public init(fileURL: URL, byteCount: Int64, durationSeconds: Double, frameCount: Int) {
        self.fileURL = fileURL
        self.byteCount = byteCount
        self.durationSeconds = durationSeconds
        self.frameCount = frameCount
    }
}

/// GPU-backed CoreImage compositor that burns a circular mirrored Mac front-camera bubble into recorded phone frames.
public final class RelayMirrorFrameCompositor: @unchecked Sendable {
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let lock = NSLock()
    private var cachedAssetsByDiameter: [Int: (mask: CIImage, ring: CIImage)] = [:]

    public init() {}

    public func composite(
        phoneBuffer: CVPixelBuffer,
        cameraBuffer: CVPixelBuffer?,
        layout: RelayMirrorCameraOverlayLayout,
        tapIndicator: RelayMirrorTapIndicatorState? = nil,
        outputPool: CVPixelBufferPool?
    ) -> CVPixelBuffer? {
        guard cameraBuffer != nil || tapIndicator != nil else { return phoneBuffer }
        let phoneW = CVPixelBufferGetWidth(phoneBuffer)
        let phoneH = CVPixelBufferGetHeight(phoneBuffer)
        guard phoneW > 0, phoneH > 0 else { return phoneBuffer }
        let videoSize = CGSize(width: phoneW, height: phoneH)
        var composited = CIImage(cvPixelBuffer: phoneBuffer)

        if let tapIndicator, let dot = tapBadge(for: tapIndicator, videoSize: videoSize) {
            composited = dot.composited(over: composited)
        }
        if let cameraBuffer, let badge = cameraBadge(for: cameraBuffer, layout: layout, videoSize: videoSize) {
            composited = badge.composited(over: composited)
        }
        composited = composited.cropped(to: CGRect(origin: .zero, size: videoSize))
        guard let targetBuffer = makeOutputPixelBuffer(width: phoneW, height: phoneH, pool: outputPool) else {
            return nil
        }
        context.render(composited, to: targetBuffer, bounds: CGRect(origin: .zero, size: videoSize), colorSpace: CGColorSpaceCreateDeviceRGB())
        return targetBuffer
    }

    private func cameraBadge(
        for cameraBuffer: CVPixelBuffer,
        layout: RelayMirrorCameraOverlayLayout,
        videoSize: CGSize
    ) -> CIImage? {
        let camW = CGFloat(CVPixelBufferGetWidth(cameraBuffer))
        let camH = CGFloat(CVPixelBufferGetHeight(cameraBuffer))
        guard camW > 0, camH > 0 else { return nil }
        let ciRect = layout.coreImageRect(for: videoSize)
        let diameter = max(16, Int(ciRect.width.rounded()))
        let dFloat = CGFloat(diameter)
        let assets = overlayAssets(forDiameter: diameter)
        let side = min(camW, camH)
        let cropOriginX = (camW - side) * 0.5
        let cropOriginY = (camH - side) * 0.5
        let scale = dFloat / side
        let camCI = CIImage(cvPixelBuffer: cameraBuffer)
            .cropped(to: CGRect(x: cropOriginX, y: cropOriginY, width: side, height: side))
            .transformed(by: CGAffineTransform(translationX: -cropOriginX, y: -cropOriginY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .transformed(by: CGAffineTransform(translationX: dFloat, y: 0).scaledBy(x: -1, y: 1))
            .cropped(to: CGRect(x: 0, y: 0, width: dFloat, height: dFloat))
        let maskedCam: CIImage
        if let filter = CIFilter(name: "CIBlendWithMask") {
            filter.setValue(camCI, forKey: kCIInputImageKey)
            filter.setValue(CIImage.clear.cropped(to: CGRect(x: 0, y: 0, width: dFloat, height: dFloat)), forKey: kCIInputBackgroundImageKey)
            filter.setValue(assets.mask, forKey: kCIInputMaskImageKey)
            maskedCam = (filter.outputImage ?? camCI).cropped(to: CGRect(x: 0, y: 0, width: dFloat, height: dFloat))
        } else {
            maskedCam = camCI
        }
        return assets.ring.composited(over: maskedCam)
            .transformed(by: CGAffineTransform(translationX: ciRect.minX.rounded(), y: ciRect.minY.rounded()))
    }

    private func overlayAssets(forDiameter diameter: Int) -> (mask: CIImage, ring: CIImage) {
        if let cached = lock.withLock({ cachedAssetsByDiameter[diameter] }) {
            return cached
        }
        let size = CGSize(width: diameter, height: diameter)
        let maskImage = renderCircleCIImage(diameter: diameter, fallback: CIImage.white.cropped(to: CGRect(origin: .zero, size: size))) { ctx, rect in
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fillEllipse(in: rect.insetBy(dx: 0.5, dy: 0.5))
        }
        let ringImage = renderCircleCIImage(diameter: diameter, fallback: CIImage.clear.cropped(to: CGRect(origin: .zero, size: size))) { ctx, rect in
            let lineW = max(2.0, CGFloat(diameter) * 0.025)
            ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.92))
            ctx.setLineWidth(lineW)
            ctx.strokeEllipse(in: rect.insetBy(dx: lineW * 0.5 + 0.5, dy: lineW * 0.5 + 0.5))
        }
        let pair = (mask: maskImage, ring: ringImage)
        lock.withLock {
            if cachedAssetsByDiameter.count >= 24 { cachedAssetsByDiameter.removeAll(keepingCapacity: true) }
            cachedAssetsByDiameter[diameter] = pair
        }
        return pair
    }

    private func renderCircleCIImage(diameter: Int, fallback: CIImage, draw: (CGContext, CGRect) -> Void) -> CIImage {
        let size = CGSize(width: diameter, height: diameter)
        guard let ctx = CGContext(
            data: nil, width: diameter, height: diameter, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return fallback
        }
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        let rect = CGRect(origin: .zero, size: size)
        ctx.clear(rect)
        draw(ctx, rect)
        return ctx.makeImage().map { CIImage(cgImage: $0) } ?? fallback
    }

    private func makeOutputPixelBuffer(width: Int, height: Int, pool: CVPixelBufferPool?) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        if let pool {
            let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
            if status == kCVReturnSuccess, let buffer {
                return buffer
            }
        }
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:],
        ]
        CVPixelBufferCreate(
            kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &buffer
        )
        return buffer
    }
}

/// Records the live phone mirror H.264 + 48 kHz PCM stream with an optional draggable Mac camera PiP overlay into an `.mp4` file.
public final class RelayMirrorRecorder: @unchecked Sendable {
    public typealias CameraSnapshotProvider = @Sendable () -> (buffer: CVPixelBuffer, layout: RelayMirrorCameraOverlayLayout)?
    public typealias TapIndicatorProvider = @Sendable () -> RelayMirrorTapIndicatorState?

    private let destinationFolder: URL
    private let stagingURL: URL
    private let cameraProvider: CameraSnapshotProvider
    private let tapIndicatorProvider: TapIndicatorProvider
    private let compositor = RelayMirrorFrameCompositor()
    private let writerQueue = DispatchQueue(label: "com.archipelago.relay.mirror.recorder", qos: .userInitiated)

    private var decompressionSession: VTDecompressionSession?
    private var currentFormat: CMVideoFormatDescription?
    private var sawInitialKeyFrame = false

    private var assetWriter: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var pixelAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var audioInput: AVAssetWriterInput?
    private var sessionStarted = false
    private var startUptime: TimeInterval?
    private var lastVideoPTS = CMTime.zero
    private var lastAudioPTS = CMTime.zero
    private var frameCount = 0
    private var isStopped = false

    private var pcmFormatDesc: CMAudioFormatDescription?

    public init(
        destinationFolder: URL,
        cameraProvider: @escaping CameraSnapshotProvider = { nil },
        tapIndicatorProvider: @escaping TapIndicatorProvider = { nil }
    ) {
        self.destinationFolder = destinationFolder
        self.stagingURL = FileManager.default.temporaryDirectory
            .appending(path: "relay-mirror-rec-\(UUID().uuidString.lowercased()).mp4")
        self.cameraProvider = cameraProvider
        self.tapIndicatorProvider = tapIndicatorProvider
    }

    deinit {
        if let decompressionSession {
            VTDecompressionSessionInvalidate(decompressionSession)
        }
    }

    func appendH264Sample(_ sampleBuffer: CMSampleBuffer, format: CMVideoFormatDescription, isKeyFrame: Bool) {
        let sampleBox = UncheckedBox(sampleBuffer)
        let formatBox = UncheckedBox(format)
        writerQueue.async { [self] in
            guard !isStopped else { return }
            if !sawInitialKeyFrame {
                guard isKeyFrame else { return }
                sawInitialKeyFrame = true
            }
            guard ensureDecompressor(for: formatBox.value), let session = decompressionSession else { return }
            let box = DecodedBufferBox()
            let status = VTDecompressionSessionDecodeFrame(
                session, sampleBuffer: sampleBox.value, flags: [], infoFlagsOut: nil
            ) { status, _, imageBuffer, _, _ in
                if status == noErr, let imageBuffer {
                    box.buffer = imageBuffer
                }
            }
            if status == noErr, let decoded = box.buffer {
                let pts = currentMediaPTS(timescale: 600, minAfter: &lastVideoPTS)
                appendPixelBufferOnQueue(decoded, presentationTime: pts)
            }
        }
    }

    /// Appends a raw BGRA frame directly (used both by decoded mirror frames and deterministic unit tests).
    public func appendDecodedPixelBuffer(_ pixelBuffer: CVPixelBuffer, presentationTime: CMTime) {
        writerQueue.sync {
            guard !isStopped else { return }
            appendPixelBufferOnQueue(pixelBuffer, presentationTime: presentationTime)
        }
    }

    /// Appends 48 kHz 2-channel signed 16-bit interleaved PCM phone audio into the MP4's AAC track.
    public func appendPhoneAudioPCM(_ pcm: Data, presentationTime: CMTime? = nil) {
        guard !pcm.isEmpty else { return }
        writerQueue.async { [self] in
            guard !isStopped else { return }
            appendAudioOnQueue(pcm, explicitPTS: presentationTime)
        }
    }

    public func stop() async throws -> RelayMirrorRecordingResult? {
        let stopState: (
            writer: AVAssetWriter?,
            vInput: AVAssetWriterInput?,
            aInput: AVAssetWriterInput?,
            started: Bool,
            frames: Int,
            duration: Double
        ) = writerQueue.sync {
            isStopped = true
            if let decompressionSession {
                VTDecompressionSessionWaitForAsynchronousFrames(decompressionSession)
                VTDecompressionSessionInvalidate(decompressionSession)
                self.decompressionSession = nil
            }
            currentFormat = nil
            let dur = sessionStarted ? max(0.0, CMTimeGetSeconds(lastVideoPTS)) : 0.0
            return (assetWriter, videoInput, audioInput, sessionStarted, frameCount, dur)
        }

        let fm = FileManager.default
        guard stopState.started, stopState.frames > 0, let writer = stopState.writer else {
            try? fm.removeItem(at: stagingURL)
            return nil
        }

        stopState.vInput?.markAsFinished()
        stopState.aInput?.markAsFinished()
        await writer.finishWriting()

        guard writer.status == .completed else {
            let err = writer.error ?? NSError(domain: "RelayMirrorRecorder", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "Failed to finalize mirror recording.",
            ])
            try? fm.removeItem(at: stagingURL)
            throw err
        }

        try? fm.createDirectory(at: destinationFolder, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let baseName = "Phone-Recording-\(formatter.string(from: Date())).mp4"
        let finalName = FileNaming.unique(baseName) { candidate in
            fm.fileExists(atPath: destinationFolder.appending(path: candidate).path(percentEncoded: false))
        }
        let destURL = destinationFolder.appending(path: finalName)
        if fm.fileExists(atPath: destURL.path(percentEncoded: false)) {
            try? fm.removeItem(at: destURL)
        }
        do {
            try fm.moveItem(at: stagingURL, to: destURL)
        } catch {
            try fm.copyItem(at: stagingURL, to: destURL)
            try? fm.removeItem(at: stagingURL)
        }
        let attrs = try? fm.attributesOfItem(atPath: destURL.path(percentEncoded: false))
        let byteCount = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        return RelayMirrorRecordingResult(
            fileURL: destURL,
            byteCount: byteCount,
            durationSeconds: stopState.duration,
            frameCount: stopState.frames
        )
    }

    private func ensureDecompressor(for format: CMVideoFormatDescription) -> Bool {
        if decompressionSession != nil, let currentFormat, CMFormatDescriptionEqual(currentFormat, otherFormatDescription: format) {
            return true
        }
        if let existing = decompressionSession {
            VTDecompressionSessionInvalidate(existing)
            decompressionSession = nil
        }
        let attrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: Int(kCVPixelFormatType_32BGRA),
            kCVPixelBufferIOSurfacePropertiesKey: [:],
        ]
        var session: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: format,
            decoderSpecification: nil,
            imageBufferAttributes: attrs as CFDictionary,
            outputCallback: nil,
            decompressionSessionOut: &session
        )
        guard status == noErr, let session else { return false }
        decompressionSession = session
        currentFormat = format
        return true
    }

    private func ensureWriter(width: Int, height: Int, startTime: CMTime) -> Bool {
        if assetWriter != nil { return true }
        let evenW = max(2, width & ~1)
        let evenH = max(2, height & ~1)
        try? FileManager.default.removeItem(at: stagingURL)
        guard let writer = try? AVAssetWriter(outputURL: stagingURL, fileType: .mp4) else {
            return false
        }

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: evenW,
            AVVideoHeightKey: evenH,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 6_000_000,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ],
        ]
        let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        vInput.expectsMediaDataInRealTime = true
        let poolAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
            kCVPixelBufferWidthKey as String: evenW,
            kCVPixelBufferHeightKey as String: evenH,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: vInput, sourcePixelBufferAttributes: poolAttrs)
        guard writer.canAdd(vInput) else { return false }
        writer.add(vInput)

        let audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 128_000,
        ]
        let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
        aInput.expectsMediaDataInRealTime = true
        if writer.canAdd(aInput) {
            writer.add(aInput)
            self.audioInput = aInput
        }

        guard writer.startWriting() else { return false }
        writer.startSession(atSourceTime: startTime)
        assetWriter = writer
        videoInput = vInput
        pixelAdaptor = adaptor
        sessionStarted = true
        return true
    }

    private func appendPixelBufferOnQueue(_ pixelBuffer: CVPixelBuffer, presentationTime: CMTime) {
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard ensureWriter(width: width, height: height, startTime: presentationTime),
              let vInput = videoInput,
              let adaptor = pixelAdaptor,
              vInput.isReadyForMoreMediaData else {
            return
        }
        let camSnap = cameraProvider()
        guard let outputBuffer = compositor.composite(
            phoneBuffer: pixelBuffer,
            cameraBuffer: camSnap?.buffer,
            layout: camSnap?.layout ?? RelayMirrorCameraOverlayLayout(),
            tapIndicator: tapIndicatorProvider(),
            outputPool: adaptor.pixelBufferPool
        ) else {
            return
        }
        if adaptor.append(outputBuffer, withPresentationTime: presentationTime) {
            frameCount += 1
            lastVideoPTS = presentationTime
        }
    }

    private func appendAudioOnQueue(_ pcm: Data, explicitPTS: CMTime?) {
        guard sessionStarted, let aInput = audioInput, aInput.isReadyForMoreMediaData else { return }
        let frameCountPCM = pcm.count / 4
        guard frameCountPCM > 0 else { return }
        guard let desc = ensureAudioFormatDescription() else { return }

        var block: CMBlockBuffer?
        let createStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: pcm.count,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: pcm.count, flags: 0, blockBufferOut: &block
        )
        guard createStatus == kCMBlockBufferNoErr, let block else { return }
        let copyStatus = pcm.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return kCMBlockBufferBadOffsetParameterErr }
            return CMBlockBufferReplaceDataBytes(with: base, blockBuffer: block, offsetIntoDestination: 0, dataLength: pcm.count)
        }
        guard copyStatus == kCMBlockBufferNoErr else { return }

        let pts = explicitPTS ?? currentMediaPTS(timescale: 48_000, minAfter: &lastAudioPTS)
        var sampleBuffer: CMSampleBuffer?
        let sbStatus = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: desc,
            sampleCount: frameCountPCM, presentationTimeStamp: pts, packetDescriptions: nil,
            sampleBufferOut: &sampleBuffer
        )
        if sbStatus == noErr, let sampleBuffer {
            _ = aInput.append(sampleBuffer)
        }
    }

    private func ensureAudioFormatDescription() -> CMAudioFormatDescription? {
        if let pcmFormatDesc { return pcmFormatDesc }
        var asbd = AudioStreamBasicDescription(
            mSampleRate: 48_000,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 16,
            mReserved: 0
        )
        var desc: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil,
            magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &desc
        )
        pcmFormatDesc = desc
        return desc
    }

    private func currentMediaPTS(timescale: CMTimeScale, minAfter prev: inout CMTime) -> CMTime {
        let now = ProcessInfo.processInfo.systemUptime
        if startUptime == nil { startUptime = now }
        let elapsed = max(0.0, now - (startUptime ?? now))
        var pts = CMTime(seconds: elapsed, preferredTimescale: timescale)
        if prev.isValid && pts <= prev {
            pts = CMTimeAdd(prev, CMTime(value: 1, timescale: timescale))
        }
        prev = pts
        return pts
    }

    private final class DecodedBufferBox: @unchecked Sendable {
        var buffer: CVPixelBuffer?
    }

    private final class UncheckedBox<T>: @unchecked Sendable {
        let value: T
        init(_ value: T) { self.value = value }
    }
}
