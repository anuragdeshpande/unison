import Foundation

/// Canonical parity mapping entry linking a legacy Unison Mac UI domain to its headless API and Archipelago surface.
public struct RelayParityEntry: Codable, Equatable, Sendable {
    public let domain: String
    public let legacyFiles: [String]
    public let feature: String
    public let apiCommand: String
    public let archipelagoSurface: String

    public init(
        domain: String,
        legacyFiles: [String],
        feature: String,
        apiCommand: String,
        archipelagoSurface: String
    ) {
        self.domain = domain
        self.legacyFiles = legacyFiles
        self.feature = feature
        self.apiCommand = apiCommand
        self.archipelagoSurface = archipelagoSurface
    }
}

/// Authoritative machine-checkable 1:1 parity catalog used by automated tests to prevent regressions.
public enum RelayParityCatalog {
    public static let allEntries: [RelayParityEntry] = [
        RelayParityEntry(
            domain: "Pairing",
            legacyFiles: ["PhoneView.swift", "PairingView.swift", "PairedDeviceView.swift", "QRCode.swift", "QRCodeImage.swift"],
            feature: "QR pairing window, countdown, device list, default selection, rename, forget",
            apiCommand: "openPairingWindow / closePairingWindow / listDevices / setDefaultDevice / renameDevice / forgetDevice",
            archipelagoSurface: "SDUI v2 Settings (SDUIImageView data_url) + CLI"
        ),
        RelayParityEntry(
            domain: "Security",
            legacyFiles: ["SecuritySettingsView.swift"],
            feature: "Host SHA-256 fingerprint inspection & copy",
            apiCommand: "getHostStatus",
            archipelagoSurface: "SDUI v2 Settings + CLI"
        ),
        RelayParityEntry(
            domain: "Files",
            legacyFiles: ["FilesView.swift", "TransferRow.swift", "FilesSettings.swift", "DroppedFiles.swift", "ReceivedNotifier.swift", "SecurityScopedSourceAccess.swift"],
            feature: "Send files, transfer status, cancel/retry, save folder & ask-each-time policy",
            apiCommand: "sendFiles / listTransfers / cancelTransfer / retryTransfer / updateDevicePolicy",
            archipelagoSurface: "Live System Events + Dock Widget + Finder Integration + CLI"
        ),
        RelayParityEntry(
            domain: "Notifications",
            legacyFiles: ["NotificationsView.swift", "NotificationCard.swift", "MutedAppsSheet.swift", "NotificationRouter.swift", "PhoneNotifier.swift"],
            feature: "Mirrored notifications, reply, action buttons, dismiss, clear all, per-app mutes",
            apiCommand: "listNotifications / replyNotification / triggerNotificationAction / dismissNotification / clearAllNotifications / muteNotificationApp",
            archipelagoSurface: "Live System Events + SDUI v2 Muted Apps Subpage + CLI"
        ),
        RelayParityEntry(
            domain: "Clipboard",
            legacyFiles: ["ClipboardView.swift", "ClipboardNotifier.swift", "PasteboardWatcher.swift"],
            feature: "Auto Mac-to-phone sync, phone-to-Mac toast, history copy/re-send/clear, image clipboard",
            apiCommand: "broadcastLocalClipboard / sendClipboardText / sendClipboardImage / listClipboardHistory / copyClipboardItem / resendClipboardItem / clearClipboardHistory",
            archipelagoSurface: "Live System Event + Dock Widget + SDUI v2 Settings + CLI"
        ),
        RelayParityEntry(
            domain: "Calls",
            legacyFiles: ["CallPanelView.swift", "CallPanelController.swift", "DialerView.swift", "DialerWindowController.swift"],
            feature: "Incoming/active call controls, error notices, number pad dialer & tel: links",
            apiCommand: "listCalls / callAction / dial / clearCallNotice",
            archipelagoSurface: "Live System Event Call Card + Dock Widget / Auxiliary Dialer + CLI"
        ),
        RelayParityEntry(
            domain: "Mirror",
            legacyFiles: ["MirrorContentView.swift", "MirrorWindowController.swift", "MirrorRenderer.swift", "MirrorAudioPlayer.swift", "MirrorInputView.swift"],
            feature: "H.264 screen mirroring, audio, keep-on-top, latency, pointer/scroll/keyboard remote control",
            apiCommand: "startMirror / stopMirror / getMirrorState / sendMirrorInput",
            archipelagoSurface: "Auxiliary Native Mirror Window + Dock Widget + SDUI v2 Settings + CLI"
        ),
        RelayParityEntry(
            domain: "Photos",
            legacyFiles: ["PhotosView.swift", "PhotoCell.swift"],
            feature: "Albums, photo/video filter, pagination, thumbnails, Quick Look fetch, save original",
            apiCommand: "listPhotoAlbums / queryPhotos / loadMorePhotos / requestPhotoThumbnails / fetchPhoto",
            archipelagoSurface: "Auxiliary Photos Browser + CLI"
        ),
        RelayParityEntry(
            domain: "Extras",
            legacyFiles: ["NowPlayingCard.swift", "ServicesProvider.swift"],
            feature: "Ring my phone, media playback controls, open links on phone",
            apiCommand: "getExtrasState / ring / mediaCommand / openLink",
            archipelagoSurface: "Dock Widget + Live Activity + Services/Finder + Raycast + CLI"
        ),
        RelayParityEntry(
            domain: "Settings",
            legacyFiles: ["GeneralSettingsView.swift", "AboutView.swift"],
            feature: "Per-device & global feature settings + upstream Unison Credits & Attributions",
            apiCommand: "updateDevicePolicy + ExtensionCreditsMetadata",
            archipelagoSurface: "SDUI v2 Settings + Host Credits Card & Attributions Sub-Panel"
        ),
        RelayParityEntry(
            domain: "MenuBarShell",
            legacyFiles: ["MacDroidApp.swift", "AppDelegate.swift", "MenuBarLabel.swift", "MenuBarPopover.swift", "MainWindow.swift", "MainWindowLayoutRepair.swift", "DockPolicy.swift", "StatusItemDropTarget.swift", "PopoverTile.swift", "PopoverDropDelegate.swift", "BatteryRing.swift", "SidebarSection.swift"],
            feature: "Menu-bar shell & drop target superseded by headless extension + Archipelago surfaces",
            apiCommand: "RelayEngine.start / stop / currentSnapshots / events",
            archipelagoSurface: "3-State Dock Widget + Archipelago Island/Notch + SurfaceSDK"
        )
    ]
}
