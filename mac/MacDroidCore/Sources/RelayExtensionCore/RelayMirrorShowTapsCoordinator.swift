import Foundation
import RelayCore

/// Abstraction for reading/writing Android's `show_touches` developer setting so tests can verify restore semantics.
public protocol RelayShowTapsBackend: Sendable {
    func getShowTouches() async -> Bool?
    func setShowTouches(_ enabled: Bool) async -> Bool
}

/// Live ADB-backed implementation delegating to `RelayPhoneBridgeClient`.
public struct RelayPhoneBridgeShowTapsBackend: RelayShowTapsBackend {
    private let bridge: RelayPhoneBridgeClient

    public init(bridge: RelayPhoneBridgeClient) {
        self.bridge = bridge
    }

    public func getShowTouches() async -> Bool? {
        await bridge.getAndroidShowTouches()
    }

    public func setShowTouches(_ enabled: Bool) async -> Bool {
        await bridge.setAndroidShowTouches(enabled)
    }
}

/// Manages temporary activation of Android's "Show taps" indicator during a mirror session
/// and non-destructively restores the phone's prior `show_touches` value when mirroring stops.
public actor RelayMirrorShowTapsCoordinator {
    private let backend: any RelayShowTapsBackend
    private var originalValue: Bool?
    private var didSnapshotOriginal = false
    private var didModify = false
    public private(set) var currentEnabled = false

    public init(backend: any RelayShowTapsBackend) {
        self.backend = backend
    }

    @discardableResult
    public func beginSession(desiredEnabled: Bool) async -> Bool {
        if !didSnapshotOriginal {
            originalValue = await backend.getShowTouches()
            didSnapshotOriginal = true
        }
        guard desiredEnabled else {
            currentEnabled = (originalValue == true)
            return true
        }
        if originalValue == true {
            currentEnabled = true
            return true
        }
        let applied = await backend.setShowTouches(true)
        if applied {
            didModify = true
            currentEnabled = true
        } else {
            currentEnabled = (originalValue == true)
        }
        return applied
    }

    @discardableResult
    public func setEnabled(_ enabled: Bool) async -> Bool {
        if !didSnapshotOriginal {
            originalValue = await backend.getShowTouches()
            didSnapshotOriginal = true
        }
        let applied = await backend.setShowTouches(enabled)
        if applied {
            didModify = true
            currentEnabled = enabled
        }
        return applied
    }

    public func endSession() async {
        defer {
            originalValue = nil
            didSnapshotOriginal = false
            didModify = false
            currentEnabled = false
        }
        guard didModify else { return }
        _ = await backend.setShowTouches(originalValue ?? false)
    }
}
