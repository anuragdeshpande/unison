import AppKit
import Foundation
import MacDroidCore

/// Bridges `NSPasteboard.general` to `RelayEngine` for bidirectional clipboard sync
/// with echo prevention via `PasteboardChangeTracker`.
@MainActor
public final class RelayPasteboardBridge {
    private let disabled: Bool
    private var tracker: PasteboardChangeTracker
    private var pollTask: Task<Void, Never>?

    public init(disabled: Bool = ProcessInfo.processInfo.environment["RELAY_DISABLE_PASTEBOARD"] == "1") {
        self.disabled = disabled
        self.tracker = PasteboardChangeTracker(current: disabled ? 0 : NSPasteboard.general.changeCount)
    }

    /// Writes received phone clipboard content onto `NSPasteboard.general` and returns the resulting
    /// `changeCount` so echo prevention ignores this write.
    public func apply(_ content: ClipboardContent) -> Int {
        guard !disabled else { return 0 }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        switch content {
        case .text(let text):
            pasteboard.setString(text, forType: .string)
        case .image(let png):
            pasteboard.setData(png, forType: .png)
        }
        let count = pasteboard.changeCount
        tracker.wrote(count)
        return count
    }

    /// Starts polling `NSPasteboard.general` every 500ms for local Mac clipboard changes.
    public func startPolling(onChange: @escaping @Sendable (ClipboardContent, Int) -> Void) {
        guard !disabled, pollTask == nil else { return }
        tracker = PasteboardChangeTracker(current: NSPasteboard.general.changeCount)
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, let self else { break }
                self.pollOnce(onChange: onChange)
            }
        }
    }

    public func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    private func pollOnce(onChange: @escaping @Sendable (ClipboardContent, Int) -> Void) {
        let pasteboard = NSPasteboard.general
        let count = pasteboard.changeCount
        guard tracker.isNewChange(count) else { return }
        switch ClipboardRules.kind(of: (pasteboard.types ?? []).map(\.rawValue)) {
        case .ignored:
            return
        case .text:
            if let text = pasteboard.string(forType: .string) ?? pasteboard.string(forType: .URL) {
                onChange(.text(text), count)
            }
        case .image:
            if let png = pasteboard.data(forType: .png) {
                onChange(.image(png), count)
            } else if let tiff = pasteboard.data(forType: .tiff) {
                Task.detached(priority: .userInitiated) {
                    guard let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
                        return
                    }
                    onChange(.image(png), count)
                }
            }
        }
    }
}
