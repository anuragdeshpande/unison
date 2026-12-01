import Foundation
import MacDroidCore
import RelayCore

extension RelayDockWidgetBuilder {
    static func buildTabBody(snapshot: RelayDockWidgetSnapshot, device: DeviceSnapshot) -> [String: Any] {
        let children: [[String: Any]]
        switch snapshot.activeTab {
        case .phone:
            children = buildPhoneTab(snapshot: snapshot, device: device)
        case .notifications:
            children = buildNotificationsTab(snapshot: snapshot, device: device)
        case .clipboard:
            children = buildClipboardTab(snapshot: snapshot, device: device)
        case .files:
            children = buildFilesTab(snapshot: snapshot, device: device)
        case .photos:
            children = buildPhotosTab(snapshot: snapshot, device: device)
        }

        return [
            "type": "container",
            "id": "relay_dock_tab_content_\(snapshot.activeTab.rawValue)",
            "axis": "vertical",
            "alignment": "leading",
            "spacing": 8.0,
            "children": children,
        ]
    }

    private static func buildPhoneTab(snapshot: RelayDockWidgetSnapshot, device: DeviceSnapshot) -> [[String: Any]] {
        let mirrorPhaseString: String
        let mirrorStatusMsg: String?
        if let phase = snapshot.activeMirror?.phase {
            switch phase {
            case .starting:
                mirrorPhaseString = "starting"
                mirrorStatusMsg = "Tap \"Start now\" on \(device.displayName) to share its screen."
            case .streaming:
                mirrorPhaseString = "streaming"
                mirrorStatusMsg = "Live 1:1 floating window active"
            case .idle, .stopped:
                mirrorPhaseString = "idle"
                mirrorStatusMsg = nil
            }
        } else {
            mirrorPhaseString = device.isMirroring ? "streaming" : "idle"
            mirrorStatusMsg = device.isMirroring ? "Live 1:1 floating window active" : nil
        }

        var controlPayload: [String: Any] = [
            "device_name": device.displayName,
            "is_connected": device.connected,
            "is_mirroring": device.isMirroring || mirrorPhaseString == "streaming",
            "mirror_phase": mirrorPhaseString,
            "is_ringing": device.isRinging,
            "mirror_action_id": "relay.dock.mirror.\(device.id)",
            "focus_mirror_action_id": "relay.dock.mirror.focus.\(device.id)",
            "ring_action_id": "relay.dock.ring.\(device.id)",
            "dial_action_id": "relay.dock.dial.\(device.id)",
            "screenshot_action_id": "relay.dock.screenshot.\(device.id)",
            "capture_photo_action_id": "relay.dock.capture.\(device.id)",
        ]
        if let mirrorStatusMsg {
            controlPayload["mirror_status_message"] = mirrorStatusMsg
        }
        if let composite = snapshot.compositedMockupPath, !composite.isEmpty {
            controlPayload["mockup_image_path"] = composite
        }

        var nodes: [[String: Any]] = [
            [
                "type": "phone_control_center",
                "id": "relay_dock_control_center_\(device.id)",
                "payload": controlPayload,
            ],
        ]

        if let calls = snapshot.callsState, let call = calls.calls.first {
            let label = call.name ?? call.number ?? "Active Call"
            var callButtons: [[String: Any]] = []
            if call.phase == .ringing {
                callButtons.append(["id": "relay_dock_call_ans", "title": "Answer", "icon": "phone.fill", "action_id": "relay.dock.call.answer.\(device.id).\(call.callId)", "style": "prominent"])
                callButtons.append(["id": "relay_dock_call_dec", "title": "Decline", "icon": "phone.down.fill", "action_id": "relay.dock.call.decline.\(device.id).\(call.callId)", "style": "destructive"])
            } else {
                callButtons.append(["id": "relay_dock_call_end", "title": "Hang Up", "icon": "phone.down.fill", "action_id": "relay.dock.call.hangup.\(device.id).\(call.callId)", "style": "destructive"])
            }
            nodes.append([
                "type": "metric_row",
                "id": "relay_dock_active_call_row",
                "label": label,
                "value_text": call.phase.rawValue.capitalized,
                "icon": "phone.badge.waveform.fill",
                "tone": call.phase == .ringing ? "warning" : "success",
                "trailing_nodes": [[String: Any]](),
            ])
            nodes.append([
                "type": "button_group",
                "id": "relay_dock_call_btns",
                "buttons": callButtons,
                "spacing": 8.0,
                "alignment": "leading",
            ])
        }

        if let extras = snapshot.activeExtras, extras.media.active, extras.media.playing == true {
            let durationSec = max(0.0, Double(extras.media.durationMs ?? 0) / 1000.0)
            let elapsedSec = max(0.0, Double(extras.media.positionMs ?? 0) / 1000.0)
            let rawTitle = extras.media.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let mediaSpeed = extras.media.speed ?? 1.0
            let mediaPayload: [String: Any] = [
                "title": rawTitle.isEmpty ? "Playing on \(device.displayName)" : rawTitle,
                "artist": extras.media.artist ?? "",
                "source_app_name": extras.media.appName ?? "",
                "source_bundle_id": extras.media.packageName ?? "",
                "is_playing": true,
                "is_live_stream": durationSec <= 0,
                "duration": durationSec,
                "elapsed_time": elapsedSec,
                "playback_rate": mediaSpeed > 0 ? mediaSpeed : 1.0,
                "supports_seek": extras.media.canSeek ?? false,
                "supports_queue": false,
                "supports_playlists": false,
                "supports_like": false,
                "supports_dislike": false,
                "supports_mute": false,
                "supports_shuffle": false,
                "supports_repeat": false,
                "supports_volume": false,
                "compact_mode": true,
                "action_prefix": "relay.dock.media.\(device.id)",
            ]
            nodes.append([
                "type": "media_player",
                "id": "relay_dock_native_media_\(device.id)",
                "payload": mediaPayload,
            ])
        }

        return nodes
    }

    private static func buildNotificationsTab(snapshot: RelayDockWidgetSnapshot, device: DeviceSnapshot) -> [[String: Any]] {
        guard !snapshot.notifications.isEmpty else {
            return [[
                "type": "callout",
                "id": "relay_dock_notif_empty",
                "message": "No active notifications from \(device.displayName).",
                "icon": "bell.slash",
                "tone": "neutral",
            ]]
        }
        var nodes: [[String: Any]] = snapshot.notifications.prefix(5).map { posted in
            let iconPath = snapshot.notificationIconPaths[posted.key]
            var row: [String: Any] = [
                "type": "list_row",
                "id": "relay_dock_notif_\(posted.key)",
                "title": posted.title.isEmpty ? posted.appName : posted.title,
                "subtitle": posted.text.isEmpty ? posted.appName : "\(posted.appName) · \(posted.text)",
                "leading": iconPath.map { path in
                    [[
                        "type": "image",
                        "id": "relay_dock_notif_icon_\(posted.key)",
                        "source": ["kind": "file", "url": path],
                        "width": 24.0,
                        "height": 24.0,
                        "corner_radius": 6.0,
                    ]]
                } ?? [[String: Any]](),
                "trailing": [[
                    "type": "button",
                    "id": "relay_dock_notif_dismiss_\(posted.key)",
                    "title": "Clear",
                    "action_id": "relay.dock.notif.dismiss.\(device.id).\(posted.key)",
                    "style": "secondary",
                ]],
            ]
            if iconPath == nil {
                row["icon"] = "bell.badge"
            }
            return row
        }
        nodes.append([
            "type": "button",
            "id": "relay_dock_notif_clear_all",
            "title": "Clear All Notifications",
            "icon": "trash",
            "action_id": "relay.dock.notif.clear.\(device.id)",
            "style": "secondary",
        ])
        return nodes
    }

    private static func buildClipboardTab(snapshot: RelayDockWidgetSnapshot, device: DeviceSnapshot) -> [[String: Any]] {
        var nodes: [[String: Any]] = [[
            "type": "form",
            "id": "relay_dock_clip_form_\(device.id)",
            "submit_action_id": "relay.dock.clipboard.\(device.id)",
            "submit_button_title": "Send to Phone",
            "fields": [[
                "type": "textField",
                "id": "text",
                "label": "Clipboard",
                "placeholder": "Send text or URL to \(device.displayName)…",
                "is_secure": false,
                "is_required": true,
            ]],
        ]]

        if snapshot.clipboardItems.isEmpty {
            nodes.append([
                "type": "callout",
                "id": "relay_dock_clip_empty",
                "message": "Clipboard history is empty.",
                "icon": "doc.on.clipboard",
                "tone": "neutral",
            ])
        } else {
            for item in snapshot.clipboardItems.prefix(4) {
                let preview = item.text ?? (item.kind == .image ? "Image clip" : "Link clip")
                nodes.append([
                    "type": "list_row",
                    "id": "relay_dock_clip_\(item.id)",
                    "title": preview,
                    "subtitle": item.direction == .fromPhone ? "From phone" : "From Mac",
                    "icon": "doc.on.doc",
                    "leading": [[String: Any]](),
                    "trailing": [[
                        "type": "button",
                        "id": "relay_dock_clip_copy_\(item.id)",
                        "title": "Copy",
                        "action_id": "relay.dock.clip.copy.\(device.id).\(item.id)",
                        "style": "secondary",
                    ]],
                ])
            }
        }
        return nodes
    }

    private static func buildFilesTab(snapshot: RelayDockWidgetSnapshot, device: DeviceSnapshot) -> [[String: Any]] {
        switch snapshot.activeFilesSubTab {
        case .folders:
            return buildFilesFoldersSubTab(snapshot: snapshot, device: device)
        case .transfers:
            return buildFilesTransfersSubTab(snapshot: snapshot, device: device)
        }
    }

    private static func buildFilesFoldersSubTab(snapshot: RelayDockWidgetSnapshot, device: DeviceSnapshot) -> [[String: Any]] {
        let sftp = snapshot.extensionsState?.sftp
        let sftpEnabled = (sftp?.enabled == true)
        let sftpReadOnly = sftp?.readOnly ?? true

        let phoneEntries: [[String: Any]] = snapshot.sftpEntries.prefix(200).map { entry in
            let encodedPath = encodeSftpActionPath(entry.path)
            let actionId = entry.isDirectory
                ? "relay.dock.sftp.cd.\(device.id).\(encodedPath)"
                : "relay.dock.sftp.get.\(device.id).\(encodedPath)"
            let ext = URL(fileURLWithPath: entry.name).pathExtension.lowercased()
            let kind = entry.isDirectory ? "Folder" : (ext.isEmpty ? "File" : ext.uppercased())
            var dict: [String: Any] = [
                "id": "sftp_\(encodedPath)",
                "name": entry.name,
                "path": entry.path,
                "is_directory": entry.isDirectory,
                "size_bytes": entry.size,
                "kind": kind,
                "action_id": actionId,
            ]
            if !entry.isDirectory {
                dict["copy_action_id"] = "relay.dock.sftp.copy.\(device.id).\(encodedPath)"
                dict["copy_tooltip"] = "Copy to Mac"
                if !sftpReadOnly {
                    dict["move_action_id"] = "relay.dock.sftp.move.\(device.id).\(encodedPath)"
                    dict["move_tooltip"] = "Move to Mac"
                }
            }
            return dict
        }

        var phonePane: [String: Any] = [
            "id": "phone",
            "title": "Phone",
            "icon": "smartphone",
            "current_path": snapshot.sftpCurrentPath,
            "root_label": sftp?.rootLabel ?? "Phone Storage",
            "can_go_back": snapshot.sftpCurrentPath != "/",
            "back_action_id": "relay.dock.sftp.up.\(device.id)",
            "refresh_action_id": "relay.dock.sftp.refresh.\(device.id)",
            "is_loading": snapshot.sftpLoading,
            "empty_message": "Folder is empty.",
            "entries": phoneEntries,
        ]
        if !sftpEnabled {
            phonePane["error_message"] = "SFTP is off. Tap SFTP in the phone header to browse \(device.displayName)."
        } else if let err = snapshot.sftpError, !err.isEmpty {
            phonePane["error_message"] = err
        }

        let macEntries: [[String: Any]] = snapshot.macEntries.prefix(200).map { entry in
            let encoded = encodeSftpActionPath(entry.path)
            let actionId = entry.isDirectory
                ? "relay.dock.macfile.cd.\(encoded)"
                : "relay.dock.macfile.copy.\(device.id).\(encoded)"
            let ext = URL(fileURLWithPath: entry.name).pathExtension.lowercased()
            let kind = entry.isDirectory ? "Folder" : (ext.isEmpty ? "File" : ext.uppercased())
            var dict: [String: Any] = [
                "id": "mac_\(encoded)",
                "name": entry.name,
                "path": entry.path,
                "is_directory": entry.isDirectory,
                "size_bytes": entry.size,
                "kind": kind,
                "action_id": actionId,
            ]
            if !entry.isDirectory {
                dict["copy_action_id"] = "relay.dock.macfile.copy.\(device.id).\(encoded)"
                dict["copy_tooltip"] = "Copy to Phone"
                dict["move_action_id"] = "relay.dock.macfile.move.\(device.id).\(encoded)"
                dict["move_tooltip"] = "Move to Phone"
            }
            return dict
        }

        var macPane: [String: Any] = [
            "id": "mac",
            "title": "Mac",
            "icon": "laptopcomputer",
            "current_path": snapshot.macCurrentPath,
            "root_label": snapshot.macRootLabel,
            "can_go_back": snapshot.macCanGoBack,
            "back_action_id": "relay.dock.macfile.up",
            "refresh_action_id": "relay.dock.macfile.refresh",
            "is_loading": snapshot.macLoading,
            "empty_message": "Folder is empty.",
            "entries": macEntries,
        ]
        if let err = snapshot.macError, !err.isEmpty {
            macPane["error_message"] = err
        }

        var payload: [String: Any] = [
            "current_path": snapshot.sftpCurrentPath,
            "root_label": sftp?.rootLabel ?? "Phone Storage",
            "can_go_back": snapshot.sftpCurrentPath != "/",
            "back_action_id": "relay.dock.sftp.up.\(device.id)",
            "refresh_action_id": "relay.dock.sftp.refresh.\(device.id)",
            "is_loading": snapshot.sftpLoading,
            "empty_message": "Folder is empty.",
            "default_view_mode": snapshot.sftpViewMode.rawValue,
            "default_columns": 3,
            "entries": phoneEntries,
            "panes": [phonePane, macPane],
        ]
        if let err = snapshot.sftpError, !err.isEmpty {
            payload["error_message"] = err
        }

        return [[
            "type": "file_browser",
            "id": "relay_dock_sftp_browser_\(device.id)",
            "payload": payload,
        ]]
    }

    private static func buildFilesTransfersSubTab(snapshot: RelayDockWidgetSnapshot, device: DeviceSnapshot) -> [[String: Any]] {
        var nodes: [[String: Any]] = [[
            "type": "button_group",
            "id": "relay_dock_files_btns",
            "buttons": [
                [
                    "id": "relay_dock_files_send",
                    "title": "Send File…",
                    "icon": "paperplane",
                    "action_id": "relay.dock.send.\(device.id)",
                    "style": "prominent",
                ],
                [
                    "id": "relay_dock_files_capture",
                    "title": "Capture Photo",
                    "icon": "camera.viewfinder",
                    "action_id": "relay.dock.capture.\(device.id)",
                    "style": "secondary",
                ],
            ],
            "spacing": 8.0,
            "alignment": "leading",
        ]]

        if snapshot.recentTransfers.isEmpty {
            nodes.append([
                "type": "callout",
                "id": "relay_dock_files_empty",
                "message": "No recent file transfers.",
                "icon": "tray",
                "tone": "neutral",
            ])
        } else {
            let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "webp", "gif", "tiff"]
            for rec in snapshot.recentTransfers.prefix(6) {
                let formattedSize = ByteCountFormatter.string(fromByteCount: rec.size, countStyle: .file)
                let savedPath = rec.savedURL?.path(percentEncoded: false)
                let fileExists = savedPath.map { FileManager.default.fileExists(atPath: $0) } ?? false
                let ext = URL(fileURLWithPath: rec.name).pathExtension.lowercased()
                let isImage = rec.mime.lowercased().hasPrefix("image/") || imageExtensions.contains(ext)

                var row: [String: Any] = [
                    "type": "list_row",
                    "id": "relay_dock_xfer_\(rec.id)",
                    "title": rec.name,
                    "subtitle": "\(rec.direction == .toPhone ? "Sent" : "Received") · \(formattedSize)",
                    "trailing": [[String: Any]](),
                ]
                if fileExists, let savedPath {
                    row["action_id"] = "relay.dock.transfer.open.\(encodeSftpActionPath(savedPath))"
                }
                if fileExists, isImage, let savedPath {
                    row["leading"] = [[
                        "type": "image",
                        "id": "relay_dock_xfer_thumb_\(rec.id)",
                        "source": ["kind": "file", "name": rec.name, "url": savedPath],
                        "width": 32.0,
                        "height": 32.0,
                        "corner_radius": 6.0,
                    ]]
                } else {
                    row["icon"] = rec.mime.lowercased().hasPrefix("video/")
                        ? "film"
                        : (rec.direction == .toPhone ? "arrow.up.doc" : "arrow.down.doc")
                    row["leading"] = [[String: Any]]()
                }
                nodes.append(row)
            }
        }
        return nodes
    }

    static func encodeSftpActionPath(_ path: String) -> String {
        Data(path.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decodeSftpActionPath(_ token: String) -> String? {
        var b64 = token
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = b64.count % 4
        if rem > 0 { b64 += String(repeating: "=", count: 4 - rem) }
        guard let data = Data(base64Encoded: b64) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func buildPhotosTab(snapshot: RelayDockWidgetSnapshot, device: DeviceSnapshot) -> [[String: Any]] {
        var nodes: [[String: Any]] = []

        if !snapshot.photoTiles.isEmpty {
            nodes.append([
                "type": "photo_grid",
                "id": "relay_dock_photos_grid_\(device.id)",
                "columns": 3,
                "spacing": 6.0,
                "tile_height": 74.0,
                "items": snapshot.photoTiles.map { tile in
                    var dict: [String: Any] = [
                        "id": tile.id,
                        "thumbnail_path": tile.thumbnailPath,
                        "title": tile.name,
                        "action_id": "relay.dock.photo.open.\(device.id).\(tile.id)",
                        "download_action_id": "relay.dock.photo.download.\(device.id).\(tile.id)",
                    ]
                    if let dragPath = tile.dragFilePath {
                        dict["drag_file_path"] = dragPath
                    }
                    return dict
                },
            ])
            nodes.append([
                "type": "text",
                "id": "relay_dock_photos_hint",
                "content": "Showing \(snapshot.photoTiles.count) of \(snapshot.photosCount) · Click to preview · Drag to copy",
                "style": "caption",
                "bold": false,
            ])
        } else if snapshot.photosAccessDenied {
            nodes.append([
                "type": "callout",
                "id": "relay_dock_photos_denied",
                "message": "Allow Photos permission in Archipelago on \(device.displayName) to browse photos here.",
                "icon": "lock.shield",
                "tone": "warning",
            ])
        } else if snapshot.photosLoading {
            nodes.append([
                "type": "progress",
                "id": "relay_dock_photos_loading",
                "label": "Loading photos from \(device.displayName)…",
                "tone": "accent",
            ])
        } else {
            let subtitle = snapshot.photosCount > 0
                ? "\(snapshot.photosCount) photos indexed — loading thumbnails…"
                : (device.connected
                    ? "No photos loaded yet. Tap Refresh to sync photos from \(device.displayName)."
                    : "Connect \(device.displayName) to load and drag photos.")
            nodes.append([
                "type": "callout",
                "id": "relay_dock_photos_info",
                "message": subtitle,
                "icon": "photo.stack",
                "tone": "neutral",
            ])
        }

        var photoButtons: [[String: Any]] = [
            [
                "id": "relay_dock_photos_refresh",
                "title": "Refresh Photos",
                "icon": "arrow.clockwise",
                "action_id": "relay.dock.photos.refresh.\(device.id)",
                "style": "icon_only",
                "tooltip": "Refresh Photos",
            ],
            [
                "id": "relay_dock_photos_capture",
                "title": "Snap",
                "icon": "camera",
                "action_id": "relay.dock.capture.\(device.id)",
                "style": "secondary",
            ],
        ]
        if snapshot.photosHasMore {
            photoButtons.append([
                "id": "relay_dock_photos_more",
                "title": "Load More",
                "icon": "plus.circle",
                "action_id": "relay.dock.photos.more.\(device.id)",
                "style": "secondary",
            ])
        }
        nodes.append([
            "type": "button_group",
            "id": "relay_dock_photos_btns",
            "buttons": photoButtons,
            "spacing": 8.0,
            "alignment": "leading",
        ])
        return nodes
    }
}
