import Foundation

#if canImport(CoreMediaIO)
@preconcurrency import CoreMediaIO
@preconcurrency import CoreVideo

/// CoreMediaIO Virtual Camera Extension bridge exposing Relay's active phone camera stream
/// (`com.archipelago.relay.camera`) as a system-wide macOS video input for Zoom, Meet, FaceTime, and browsers.
///
/// NOTE: Activating a macOS `CMIOExtension` in `/Applications/` requires signing with an Apple Developer Team ID
/// and the `com.apple.developer.system-extension.install` entitlement via an embedded `.systemextension` bundle.
public final class RelayCameraExtensionBridge: NSObject, @unchecked Sendable {
    public static let extensionBundleIdentifier = "com.archipelago.relay.camera-extension"
    public static let deviceLocalizedName = "Relay Phone Camera"

    public let sharedFrameURL: URL
    public let width: Int32
    public let height: Int32
    public let fps: Int

    public init(sharedFrameURL: URL, width: Int32 = 1280, height: Int32 = 720, fps: Int = 30) {
        self.sharedFrameURL = sharedFrameURL
        self.width = width
        self.height = height
        self.fps = fps
        super.init()
    }

    /// Describes the virtual camera capabilities and provisioning status for diagnostics / CLI inspection.
    public var capabilityDescriptor: [String: String] {
        [
            "bundleIdentifier": Self.extensionBundleIdentifier,
            "cameraName": Self.deviceLocalizedName,
            "resolution": "\(width)x\(height)",
            "fps": "\(fps)",
            "sharedFramePath": sharedFrameURL.path(percentEncoded: false),
            "activationRequirement": "Signed macOS System Extension (.systemextension) with CoreMediaIO entitlement",
        ]
    }
}
#endif
