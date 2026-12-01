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
