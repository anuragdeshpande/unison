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
        var nodes: [[String: Any]] = [
            [
                "type": "button_group",
                "id": "relay_dock_phone_actions",
                "buttons": [
                    [
                        "id": "relay_dock_act_mirror",
                        "title": device.isMirroring ? "Stop Mirror" : "Mirror",
                        "icon": "rectangle.inset.filled.and.person.filled",
                        "action_id": "relay.dock.mirror.\(device.id)",
                        "style": "prominent",
                    ],
                    [
                        "id": "relay_dock_act_ring",
                        "title": device.isRinging ? "Stop Ring" : "Ring",
                        "icon": "bell.and.waves.left.and.right",
                        "action_id": "relay.dock.ring.\(device.id)",
                        "style": "secondary",
                    ],
                    [
                        "id": "relay_dock_act_capture",
                        "title": "Snap",
                        "icon": "camera.viewfinder",
                        "action_id": "relay.dock.capture.\(device.id)",
                        "style": "secondary",
                    ],
                ],
                "spacing": 8.0,
                "alignment": "leading",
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

        nodes.append([
            "type": "form",
            "id": "relay_dock_dial_form_\(device.id)",
            "submit_action_id": "relay.dock.dial.\(device.id)",
            "submit_button_title": "Call",
            "fields": [[
                "type": "textField",
                "id": "number",
                "label": "Call Number",
                "placeholder": "Phone number…",
                "is_secure": false,
                "is_required": true,
            ]],
        ])

        if let adb = snapshot.extensionsState?.adb {
            nodes.append([
                "type": "metric_row",
                "id": "relay_dock_adb_row",
                "label": "Wireless Debugging",
                "value_text": adb.wirelessDebugEnabled ? (adb.ip.map { "\($0):\(adb.connectPort ?? 5555)" } ?? "Enabled") : "Setup",
                "icon": "wrench.and.screwdriver",
                "tone": adb.wirelessDebugEnabled ? "success" : "neutral",
                "trailing_nodes": [[
                    "type": "button",
                    "id": "relay_dock_adb_setup",
                    "title": adb.wirelessDebugEnabled ? "Connect" : "Guide",
                    "action_id": "relay.dock.adb.\(device.id)",
                    "style": "secondary",
                ]],
            ])
        }

        if let extras = snapshot.activeExtras, extras.supportsMedia || extras.media.active {
            let track = [extras.media.title, extras.media.artist].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            nodes.append([
                "type": "metric_row",
                "id": "relay_dock_media_row",
                "label": track.isEmpty ? "Phone Media" : track,
                "value_text": (extras.media.playing == true) ? "Playing" : "Paused",
                "icon": "music.note",
                "trailing_nodes": [[String: Any]](),
            ])
            nodes.append([
                "type": "button_group",
                "id": "relay_dock_media_btns",
                "buttons": [
                    ["id": "relay_media_prev", "title": "Prev", "icon": "backward.fill", "action_id": "relay.dock.media.previous.\(device.id)", "style": "secondary"],
                    ["id": "relay_media_toggle", "title": (extras.media.playing == true) ? "Pause" : "Play", "icon": "playpause.fill", "action_id": "relay.dock.media.toggle.\(device.id)", "style": "secondary"],
                    ["id": "relay_media_next", "title": "Next", "icon": "forward.fill", "action_id": "relay.dock.media.next.\(device.id)", "style": "secondary"],
                ],
                "spacing": 8.0,
                "alignment": "leading",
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
            [
                "type": "list_row",
                "id": "relay_dock_notif_\(posted.key)",
                "title": posted.title.isEmpty ? posted.appName : posted.title,
                "subtitle": posted.text.isEmpty ? posted.appName : "\(posted.appName) · \(posted.text)",
                "icon": "bell.badge",
                "leading": [[String: Any]](),
                "trailing": [[
                    "type": "button",
                    "id": "relay_dock_notif_dismiss_\(posted.key)",
                    "title": "Clear",
                    "action_id": "relay.dock.notif.dismiss.\(device.id).\(posted.key)",
                    "style": "secondary",
                ]],
            ]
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
        var nodes: [[String: Any]] = []
        let sftp = snapshot.extensionsState?.sftp

        if let sftp {
            var trailing: [[String: Any]] = [[
                "type": "button",
                "id": "relay_dock_sftp_toggle",
                "title": sftp.enabled ? "Stop" : "Start",
                "action_id": "relay.dock.sftp.\(sftp.enabled ? "off" : "on").\(device.id)",
                "style": sftp.enabled ? "secondary" : "prominent",
            ]]
            if sftp.enabled {
                trailing.append([
                    "type": "button",
                    "id": "relay_dock_sftp_refresh",
                    "title": "Refresh",
                    "icon": "arrow.clockwise",
                    "action_id": "relay.dock.sftp.refresh.\(device.id)",
                    "style": "secondary",
                ])
            }
            nodes.append([
                "type": "metric_row",
                "id": "relay_dock_sftp_row",
                "label": "Phone SFTP",
                "value_text": sftp.enabled ? "\(sftp.host):\(sftp.port)" : "Off (\(sftp.rootLabel))",
                "icon": "server.rack",
                "tone": sftp.enabled ? "success" : "neutral",
                "trailing_nodes": trailing,
            ])
        }

        guard let sftp, sftp.enabled else {
            nodes.append([
                "type": "callout",
                "id": "relay_dock_sftp_disabled_hint",
                "message": "Start the phone SFTP server to browse folders on \(device.displayName).",
                "icon": "folder.badge.questionmark",
                "tone": "neutral",
            ])
            return nodes
        }

        var pathButtons: [[String: Any]] = []
        if snapshot.sftpCurrentPath != "/" {
            pathButtons.append([
                "id": "relay_dock_sftp_up",
                "title": "Up",
                "icon": "arrow.up.left",
                "action_id": "relay.dock.sftp.up.\(device.id)",
                "style": "secondary",
            ])
        }
        if !pathButtons.isEmpty {
            nodes.append([
                "type": "button_group",
                "id": "relay_dock_sftp_nav_btns",
                "buttons": pathButtons,
                "spacing": 8.0,
                "alignment": "leading",
            ])
        }

        nodes.append([
            "type": "text",
            "id": "relay_dock_sftp_cwd",
            "content": "Path: \(snapshot.sftpCurrentPath)",
            "style": "caption",
            "bold": true,
        ])

        if snapshot.sftpLoading {
            nodes.append([
                "type": "progress",
                "id": "relay_dock_sftp_loading",
                "label": "Browsing \(snapshot.sftpCurrentPath)…",
                "tone": "accent",
            ])
            return nodes
        }

        if let err = snapshot.sftpError, !err.isEmpty {
            nodes.append([
                "type": "callout",
                "id": "relay_dock_sftp_error",
                "message": err,
                "icon": "exclamationmark.triangle",
                "tone": "warning",
            ])
            return nodes
        }

        if snapshot.sftpEntries.isEmpty {
            nodes.append([
                "type": "callout",
                "id": "relay_dock_sftp_empty",
                "message": "Folder is empty. Tap Refresh to reload.",
                "icon": "folder",
                "tone": "neutral",
            ])
            return nodes
        }

        for entry in snapshot.sftpEntries.prefix(30) {
            let encodedPath = encodeSftpActionPath(entry.path)
            let actionId = entry.isDirectory
                ? "relay.dock.sftp.cd.\(device.id).\(encodedPath)"
                : "relay.dock.sftp.get.\(device.id).\(encodedPath)"
            nodes.append([
                "type": "list_row",
                "id": "relay_dock_sftp_entry_\(encodedPath)",
                "title": entry.name,
                "subtitle": entry.isDirectory ? "Folder" : "\(entry.size) B",
                "icon": entry.isDirectory ? "folder.fill" : "doc",
                "leading": [[String: Any]](),
                "trailing": [[
                    "type": "button",
                    "id": "relay_dock_sftp_act_\(encodedPath)",
                    "title": entry.isDirectory ? "Open" : "Get",
                    "action_id": actionId,
                    "style": "secondary",
                ]],
            ])
        }

        return nodes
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
            for rec in snapshot.recentTransfers.prefix(6) {
                nodes.append([
                    "type": "list_row",
                    "id": "relay_dock_xfer_\(rec.id)",
                    "title": rec.name,
                    "subtitle": "\(rec.direction == .toPhone ? "Sent" : "Received") · \(rec.size) B",
                    "icon": rec.direction == .toPhone ? "arrow.up.doc" : "arrow.down.doc",
                    "leading": [[String: Any]](),
                    "trailing": [[String: Any]](),
                ])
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
                "title": "Refresh",
                "icon": "arrow.clockwise",
                "action_id": "relay.dock.photos.refresh.\(device.id)",
                "style": "secondary",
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
