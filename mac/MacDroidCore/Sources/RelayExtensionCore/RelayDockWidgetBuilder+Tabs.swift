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

        let stateButtons = stateToggleButtonDescriptors(snapshot: snapshot, device: device, iconOnly: false)
        if !stateButtons.isEmpty {
            nodes.append([
                "type": "button_group",
                "id": "relay_dock_state_buttons",
                "buttons": stateButtons,
                "spacing": 8.0,
                "alignment": "leading",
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

        guard let sftp, sftp.enabled else {
            nodes.append([
                "type": "callout",
                "id": "relay_dock_sftp_disabled_hint",
                "message": "SFTP is off. Click the SFTP icon beside your phone header to connect and browse folders on \(device.displayName).",
                "icon": "folder.badge.questionmark",
                "tone": "neutral",
            ])
            return nodes
        }

        nodes.append([
            "type": "text_input",
            "id": "relay_dock_sftp_search",
            "text": snapshot.sftpSearchQuery,
            "placeholder": "Search folders & files…",
            "multiline": false,
            "min_lines": 1,
            "action_id": "relay.dock.sftp.search",
            "trigger_on_change": true,
            "is_disabled": false,
        ])

        var toolbarButtons: [[String: Any]] = []
        if snapshot.sftpCurrentPath != "/" {
            toolbarButtons.append([
                "id": "relay_dock_sftp_up",
                "title": "Parent Folder",
                "icon": "arrow.up.left",
                "action_id": "relay.dock.sftp.up.\(device.id)",
                "style": "icon_only",
                "tooltip": "Parent Folder",
            ])
        }
        toolbarButtons.append([
            "id": "relay_dock_sftp_refresh",
            "title": "Refresh Folder",
            "icon": "arrow.clockwise",
            "action_id": "relay.dock.sftp.refresh.\(device.id)",
            "style": "icon_only",
            "tooltip": "Refresh Folder",
        ])
        toolbarButtons.append([
            "id": "relay_dock_sftp_view_toggle",
            "title": snapshot.sftpViewMode == .list ? "Grid View" : "List View",
            "icon": snapshot.sftpViewMode == .list ? "square.grid.2x2" : "list.bullet",
            "action_id": "relay.dock.sftp.view_toggle",
            "style": "icon_only",
            "tooltip": snapshot.sftpViewMode == .list ? "Switch to Grid View" : "Switch to List View",
        ])
        toolbarButtons.append([
            "id": "relay_dock_sftp_sort_dir",
            "title": snapshot.sftpSortAscending ? "Ascending" : "Descending",
            "icon": snapshot.sftpSortAscending ? "arrow.up" : "arrow.down",
            "action_id": "relay.dock.sftp.sort_dir",
            "style": "icon_only",
            "tooltip": snapshot.sftpSortAscending ? "Sort Ascending (click to reverse)" : "Sort Descending (click to reverse)",
        ])
        toolbarButtons.append([
            "id": "relay_dock_sftp_folders_first",
            "title": "Folders First",
            "icon": "folder.badge.gearshape",
            "action_id": "relay.dock.sftp.folders_first",
            "style": "icon_only",
            "tone": snapshot.sftpFoldersFirst ? "accent" : "neutral",
            "tooltip": snapshot.sftpFoldersFirst ? "Folders Sorted First (On)" : "Folders Mixed with Files (Off)",
        ])

        nodes.append([
            "type": "button_group",
            "id": "relay_dock_sftp_toolbar",
            "buttons": toolbarButtons,
            "spacing": 6.0,
            "alignment": "leading",
        ])

        nodes.append([
            "type": "picker",
            "id": "relay_dock_sftp_sort",
            "label": "Sort",
            "selected_id": snapshot.sftpSortField.rawValue,
            "options": RelayFilesSortField.allCases.map { field in
                ["id": field.rawValue, "label": field.title]
            },
            "picker_style": "menu",
            "action_id": "relay.dock.sftp.sort",
            "is_disabled": false,
        ])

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

        let visibleEntries = RelayFilesFilter.apply(
            entries: snapshot.sftpEntries,
            query: snapshot.sftpSearchQuery,
            sortField: snapshot.sftpSortField,
            ascending: snapshot.sftpSortAscending,
            foldersFirst: snapshot.sftpFoldersFirst
        )

        if visibleEntries.isEmpty {
            nodes.append([
                "type": "callout",
                "id": "relay_dock_sftp_empty",
                "message": snapshot.sftpSearchQuery.isEmpty ? "Folder is empty." : "No matching folders or files.",
                "icon": "folder",
                "tone": "neutral",
            ])
            return nodes
        }

        if snapshot.sftpViewMode == .grid {
            let capped = Array(visibleEntries.prefix(30))
            var idx = 0
            while idx < capped.count {
                let slice = capped[idx..<min(idx + 2, capped.count)]
                let rowButtons: [[String: Any]] = slice.map { entry in
                    let encodedPath = encodeSftpActionPath(entry.path)
                    let actionId = entry.isDirectory
                        ? "relay.dock.sftp.cd.\(device.id).\(encodedPath)"
                        : "relay.dock.sftp.get.\(device.id).\(encodedPath)"
                    return [
                        "id": "relay_dock_sftp_grid_\(encodedPath)",
                        "title": entry.name,
                        "icon": entry.isDirectory ? "folder.fill" : "doc",
                        "action_id": actionId,
                        "style": "secondary",
                        "tooltip": entry.isDirectory ? "Open \(entry.name)" : "Download \(entry.name) (\(entry.size) B)",
                    ]
                }
                nodes.append([
                    "type": "button_group",
                    "id": "relay_dock_sftp_grid_row_\(idx)",
                    "buttons": rowButtons,
                    "spacing": 8.0,
                    "alignment": "leading",
                ])
                idx += 2
            }
        } else {
            for entry in visibleEntries.prefix(30) {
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
                        "icon": entry.isDirectory ? "chevron.right" : "arrow.down.circle",
                        "action_id": actionId,
                        "style": "icon_only",
                        "tooltip": entry.isDirectory ? "Open \(entry.name)" : "Download \(entry.name)",
                    ]],
                ])
            }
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
