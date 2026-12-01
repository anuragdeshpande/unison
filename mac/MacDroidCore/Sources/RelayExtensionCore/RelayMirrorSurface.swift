import AppKit
import CoreGraphics
import Foundation
import MacDroidCore
import RelayCore

/// Auxiliary desktop window requests triggered from Dock Widget, CLI, or live event actions.
public enum RelayAuxiliarySurfaceRequest: Equatable, Sendable {
    case mirror(deviceId: String, policy: DevicePolicy)
    case photos(deviceId: String)
    case sendFilePicker(deviceId: String)
}

/// Decoupled auxiliary native window launcher bridging `RelayEngine` without MenuBar/AppModel coupling.
public protocol RelayAuxiliarySurfaceLauncher: Sendable {
    func open(_ request: RelayAuxiliarySurfaceRequest) async -> Bool
    func closeMirror(deviceId: String) async
}

/// Headless no-op auxiliary surface launcher used during CI/CLI automation tests.
public struct NoopRelayAuxiliarySurfaceLauncher: RelayAuxiliarySurfaceLauncher {
    public init() {}
    public func open(_ request: RelayAuxiliarySurfaceRequest) async -> Bool { true }
    public func closeMirror(deviceId: String) async {}
}

/// Pure normalized input mapper delegating directly to `MacDroidCore`'s `InputMapper` & `MirrorKeys`
/// so headless tests and the native mirror window share one invariant math path.
public enum RelayMirrorInputBridge {
    public static func pointerCommand(
        at point: CGPoint,
        viewSize: CGSize,
        pictureSize: CGSize,
        action: PointerAction,
        timestampMs: Int64 = Int64(ProcessInfo.processInfo.systemUptime * 1000)
    ) -> MirrorInputCommand? {
        guard let frac = InputMapper.fraction(of: point, in: viewSize, picture: pictureSize) else {
            return nil
        }
        return .pointer(
            action: action,
            x: max(0.0, min(1.0, Double(frac.x))),
            y: max(0.0, min(1.0, Double(frac.y))),
            t: timestampMs
        )
    }

    public static func scrollCommand(
        at point: CGPoint,
        deltaX: CGFloat,
        deltaY: CGFloat,
        precise: Bool,
        viewSize: CGSize,
        pictureSize: CGSize
    ) -> MirrorInputCommand? {
        guard let frac = InputMapper.fraction(of: point, in: viewSize, picture: pictureSize) else {
            return nil
        }
        let delta = InputMapper.scroll(deltaX: deltaX, deltaY: deltaY, precise: precise, in: viewSize, picture: pictureSize)
        return .scroll(x: Double(frac.x), y: Double(frac.y), dx: delta.dx, dy: delta.dy)
    }

    public static func keyCommand(keyCode: UInt16, characters: String?, command: Bool) -> MirrorInputCommand? {
        guard let action = MirrorKeys.action(keyCode: keyCode, characters: characters, command: command) else {
            return nil
        }
        switch action {
        case .key(let name): return .key(name)
        case .text(let value): return .text(value)
        case .paste, .leaveFullScreen, .swallow: return nil
        }
    }
}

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
        chromeHeight: CGFloat = 36.0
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

    @MainActor
    static func makeMirrorWindow(displayName: String, model: String, platform: DevicePlatform, aspect: CGSize, policy: DevicePolicy) -> NSWindow {
        let screen = NSScreen.main ?? NSScreen.screens.first
        let screenFrame = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let screenID = (screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
        let winSize = physicalWindowSize(
            model: model, platform: platform, aspect: aspect,
            screenFrame: screenFrame, screenPhysicalSizeMm: CGDisplayScreenSize(screenID)
        )
        let win = NSWindow(
            contentRect: NSRect(origin: .zero, size: winSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = displayName
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.backgroundColor = NSColor(white: 0.06, alpha: 1.0)
        win.level = policy.mirrorKeepOnTop ? .floating : .normal
        win.isReleasedWhenClosed = false
        return win
    }
}

/// Live AppKit desktop launcher wiring floating 1:1 mirror windows and native `NSOpenPanel` pickers into `RelayExtension`.
public struct LiveRelayAuxiliarySurfaceLauncher: RelayAuxiliarySurfaceLauncher {
    private let engine: RelayEngine
    private let onRecordingSaved: (@Sendable (URL, Int64) -> Void)?

    public init(engine: RelayEngine, onRecordingSaved: (@Sendable (URL, Int64) -> Void)? = nil) {
        self.engine = engine
        self.onRecordingSaved = onRecordingSaved
    }

    public func open(_ request: RelayAuxiliarySurfaceRequest) async -> Bool {
        switch request {
        case .mirror(let deviceId, let policy):
            await RelayMirrorWindowManager.shared.openMirror(
                deviceId: deviceId,
                engine: engine,
                policy: policy,
                onRecordingSaved: onRecordingSaved
            )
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
