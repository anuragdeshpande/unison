# Relay UI → Exposed API & Archipelago Surface 1:1 Parity Matrix

> **Audit Scope:** Every file, view, sheet, popover, panel, notification, service, and setting in `mac/MacDroid/` (54 Swift files) mapped to Layer 1 `RelayCore` APIs and Archipelago surfaces (`SurfaceSDK` / SDUI v2 / Live System Events / 3-State Dock Widgets / Auxiliary Native Windows).

---

## Summary of Findings

1. **Legacy Menu-Bar Shell Stripped**: `MacDroidApp`, `AppDelegate`, `MenuBarLabel`, `MenuBarPopover`, `MainWindow`, `MainWindowLayoutRepair`, `DockPolicy`, `StatusItemDropTarget`, `PopoverTile`, `PopoverDropDelegate`, `BatteryRing`, `SidebarSection`, and `ComingSoonView` are superseded by the headless `RelayEngine` + Archipelago's host surfaces.
2. **Host SDUI Gap Discovered & Closed**:
   - **Pairing QR Code (`QRCode` / `QRCodeImage`)**: `ExtensionSDUIImageSource` already declared `data_url`, but `SDUIImageView` in `SurfaceUI/Settings/SDUI/SDUIDisplayViews.swift` lacked `data_url` base64 image decoding. Closed by implementing `SDUIImageView.decodeDataURL(_:)` and headless `QRCodeRenderer` in `RelayCore`.
3. **1:1 API Gaps Discovered & Closed in `RelayCore`**:
   - Added `getHostStatus` (Mac name, SHA-256 fingerprint + formatted display string, active endpoints, active pairing window URI + QR data URL).
   - Enriched `openPairingWindow` to return `PairingWindowInfo` (`code`, `displayCode`, `expiresAt`, `inviteURI`, `qrDataURL`, `fingerprint`, `formattedFingerprint`).
   - Added `clearAllNotifications`, `copyClipboardItem`, `resendClipboardItem`, `sendClipboardImage`, `broadcastLocalClipboard`, `clearCallNotice`, `getExtrasState`, `getMirrorState`, `sendMirrorInput` (pointer/scroll/key/text/keyframe), `loadMorePhotos`, `requestPhotoThumbnails`, and `fetchPhoto`.
   - Added `mirrorKeepOnTop`, `mirrorShowLatency`, and `mirrorVolumeLevel` to `DevicePolicy`.

---

## Complete 1:1 Parity Matrix

| Legacy File(s) | Legacy UI Element / Behavior | Layer 1 `RelayCore` API | Target Archipelago / System Surface | Status |
|---|---|---|---|---|
| `MacDroidApp`, `AppDelegate`, `MainWindow`, `MainWindowLayoutRepair`, `DockPolicy`, `SidebarSection` | App lifecycle, window chrome, sidebar tabs, Dock visibility | Headless `RelayEngine.start()` / `stop()` | Out-of-process `SurfaceSDK` Extension inside Archipelago | **Mapped** |
| `MenuBarLabel`, `MenuBarPopover`, `BatteryRing`, `PopoverTile`, `PopoverDropDelegate`, `StatusItemDropTarget` | Menu-bar icon drop target, battery ring, quick-action tiles, active device summary | `listDevices`, `sendFiles`, `ring`, `startMirror`, `openLink`, `RelayEvent` | **3-State Dock Widget** (`At Rest`, `Hover`, `Vertical Expanded`) + Island drop/progress | **Mapped** |
| `PhoneView`, `PairingView`, `PairedDeviceView`, `QRCode`, `QRCodeImage` | Pair-a-Phone QR code, 120s countdown, manual code, forget/re-pair, device info, battery | `openPairingWindow` (`PairingWindowInfo` + QR `data_url`), `closePairingWindow`, `listDevices`, `setDefaultDevice`, `renameDevice`, `forgetDevice` | **SDUI v2 Settings** (`extension_header` + Pairing/Devices section + `SDUIImageView` `data_url`) + CLI | **Parity Closed** |
| `SecuritySettingsView` | Mac SHA-256 fingerprint display & Copy button | `getHostStatus` (`fingerprint`, `formattedFingerprint`) | **SDUI v2 Settings** (Security / Host Fingerprint row + Copy action) + CLI | **Parity Closed** |
| `GeneralSettingsView` | Launch at login, Dock policy, Save folder + Ask-each-time, Notifications toggle, Muted Apps, Clipboard toggles/history size/clear, Mirror quality/FPS/audio/latency, Incoming calls toggle, `tel:` handler info | `updateDevicePolicy` (`DevicePolicy`), `muteNotificationApp`, `clearClipboardHistory` | **SDUI v2 Settings** (Archipelago manages launch/Dock; all Relay settings migrated into SDUI v2) | **Parity Closed** |
| `AboutView` | Version, Unison link, Support link | Extension manifest + `ExtensionCreditsMetadata` | Host **Credits** card (`https://github.com/Venu005/unison`, `Venu005`, MIT/AGPL-3.0) + **Attributions** sub-panel above Uninstall | **Mapped (Ticket 1)** |
| `FilesView`, `TransferRow`, `FilesSettings`, `DroppedFiles`, `ReceivedNotifier`, `SecurityScopedSourceAccess` | Send files, cancel/retry, progress/rate, save folder, Open / Show in Finder | `sendFiles`, `listTransfers`, `cancelTransfer`, `retryTransfer`, `updateDevicePolicy` | **Live System Events** (progress + completion actions), **Dock Widget**, **Finder Integration**, **CLI** | **Mapped** |
| `NotificationsView`, `NotificationCard`, `MutedAppsSheet`, `NotificationRouter`, `PhoneNotifier` | Mirrored notifications, inline reply, app action buttons, dismiss, clear all, mute/unmute apps | `listNotifications`, `replyNotification`, `triggerNotificationAction`, `dismissNotification`, `clearAllNotifications`, `muteNotificationApp` | **Live System Events** (device-tagged cards + inline reply/actions/mute) + **SDUI v2 Muted Apps subpage** + **CLI** | **Parity Closed** |
| `ClipboardView`, `ClipboardNotifier`, `PasteboardWatcher` | Auto Mac→Phone sync, Phone→Mac toast, history (10/20/50), Copy, Re-send, Clear, image clipboard | `broadcastLocalClipboard`, `sendClipboardText`, `sendClipboardImage`, `listClipboardHistory`, `copyClipboardItem`, `resendClipboardItem`, `clearClipboardHistory` | **Live System Event** toast + **Dock Widget** quick clipboard + **SDUI v2 Settings** + **CLI** | **Parity Closed** |
| `CallPanelView`, `CallPanelController`, `DialerView`, `DialerWindowController` | Floating ringing/active call panel (Answer/Decline/Hang up), 3s error notices, Dialer pad, `tel:` links | `listCalls`, `callAction`, `dial`, `clearCallNotice` | **Live System Event** call card + **Dock Widget** / thin auxiliary **Dialer** window + **CLI** | **Parity Closed** |
| `MirrorContentView`, `MirrorWindowController`, `MirrorRenderer`, `MirrorAudioPlayer`, `MirrorInputView` | H.264 mirror window, Keep on top, latency readout, Back/Home/Recents/Volume/Lock, pointer/scroll/keyboard/IME | `startMirror`, `stopMirror`, `getMirrorState`, `sendMirrorInput` (pointer/scroll/key/text/keyframe), `DevicePolicy` mirror options | Thin auxiliary native **Screen Mirror** window triggered from **Dock Widget / CLI / Raycast** | **Parity Closed** |
| `PhotosView`, `PhotoCell` | Albums, photo/video filter, pagination, thumbnails, Quick Look fetch, Save to Mac, drag-out | `listPhotoAlbums`, `queryPhotos`, `loadMorePhotos`, `requestPhotoThumbnails`, `fetchPhoto` | Thin auxiliary **Photos Browser** window / **CLI** | **Parity Closed** |
| `NowPlayingCard`, `ServicesProvider` | Phone media playback/seek/art, Ring Phone, "Open on Phone" macOS Service | `getExtrasState`, `ring`, `mediaCommand`, `openLink` | **Dock Widget** + **Live Activity** + **Finder/Services** + **Raycast** + **CLI** | **Parity Closed** |
| `AppIconView`, `BannerView`, `DownscaledImageView`, `StatusDot`, `OSLogHandler` | Shared UI helpers & OSLog routing | `RelayEvent`, `DeviceSnapshot`, `RelayParityCatalog` | Native Archipelago Liquid Glass components (`SurfaceUI`) | **Mapped** |
