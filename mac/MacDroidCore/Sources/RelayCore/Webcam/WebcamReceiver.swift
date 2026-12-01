import CoreVideo
import Foundation
import MacDroidCore
import NIOConcurrencyHelpers

/// Statistics snapshot for an active phone-as-webcam H.264 stream.
public struct WebcamReceiverStats: Codable, Equatable, Sendable {
    public var active: Bool
    public var width: Int
    public var height: Int
    public var fps: Int
    public var framesReceived: UInt64
    public var latestCaptureMicros: Int64
    public var latestFramePath: String?

    public init(
        active: Bool = false,
        width: Int = 1280,
        height: Int = 720,
        fps: Int = 30,
        framesReceived: UInt64 = 0,
        latestCaptureMicros: Int64 = 0,
        latestFramePath: String? = nil
    ) {
        self.active = active
        self.width = width
        self.height = height
        self.fps = fps
        self.framesReceived = framesReceived
        self.latestCaptureMicros = latestCaptureMicros
        self.latestFramePath = latestFramePath
    }
}

/// Receives encoded H.264 video frames from Android `WebcamService` and publishes them
/// to a shared local ring file (`webcam-frame.bin`) readable by `RelayCameraExtension`.
public final class WebcamReceiver: @unchecked Sendable {
    private let stateDirectory: URL
    private let statsBox: NIOLockedValueBox<WebcamReceiverStats>
    private let frameFileURL: URL

    public init(stateDirectory: URL) {
        self.stateDirectory = stateDirectory
        self.frameFileURL = stateDirectory.appending(path: "webcam-frame.bin")
        self.statsBox = NIOLockedValueBox(WebcamReceiverStats(latestFramePath: frameFileURL.path(percentEncoded: false)))
    }

    public func currentStats() -> WebcamReceiverStats {
        statsBox.withLockedValue { $0 }
    }

    public func beginStream(width: Int, height: Int, fps: Int) {
        statsBox.withLockedValue { stats in
            stats.active = true
            stats.width = width
            stats.height = height
            stats.fps = fps
        }
    }

    public func endStream() {
        statsBox.withLockedValue { stats in
            stats.active = false
        }
    }

    /// Ingests one `MirrorFrame` binary packet from the phone camera stream.
    public func ingest(frame: MirrorFrame) {
        let headerAndPayload = frame.encoded()
        try? FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
        try? headerAndPayload.write(to: frameFileURL, options: .atomic)
        statsBox.withLockedValue { stats in
            stats.active = true
            stats.framesReceived &+= 1
            stats.latestCaptureMicros = frame.captureMicros
        }
    }
}
