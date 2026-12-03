import Foundation
import MacDroidCore
import RelayCore

extension RelaySettingsPaneBuilder {
    static func buildSecuritySection(_ snapshot: RelaySettingsSnapshot) -> [String: Any] {
        let fp = snapshot.hostStatus.formattedFingerprint
        let displayFP = fp.isEmpty ? "Unavailable (no identity)" : fp
        return [
            "type": "section",
            "id": "section_relay_security",
            "title": "Security",
            "children": [
                [
                    "type": "metric_row",
                    "id": "relay_host_fingerprint",
                    "label": "Mac Fingerprint (\(snapshot.hostStatus.macName))",
                    "value_text": displayFP,
                    "icon": "lock.shield",
                    "trailing_nodes": [
                        [
                            "type": "button",
                            "id": "relay_copy_fp_btn",
                            "title": "Copy",
                            "icon": "doc.on.doc",
                            "action_id": "relay.security.copy_fingerprint",
                            "style": "secondary",
                        ],
                    ],
                ],
            ],
        ]
    }

    static func buildFilesSection(_ snapshot: RelaySettingsSnapshot) -> [String: Any] {
        let policy = snapshot.activePolicy
        var folderNode: [String: Any] = [
            "type": "file_picker",
            "id": "relay_files_folder",
            "label": "Save Received Files To",
            "subtitle": "Folder where incoming files from your phone(s) are written",
            "placeholder": "~/Downloads",
            "action_id": "relay.files.receive_folder",
            "allowed_extensions": [String](),
            "select_directories": true,
        ]
        if let path = policy.receiveFolderPath, !path.isEmpty {
            folderNode["path"] = path
        }

        var children: [[String: Any]] = [
            folderNode,
            [
                "type": "toggle",
                "id": "relay_files_ask",
                "label": "Ask Where to Save Each Time",
                "is_on": policy.askEachTime,
                "action_id": "relay.files.ask_each_time",
            ],
            [
                "type": "toggle",
                "id": "relay_files_auto_open_captures",
                "label": "Auto-Open Captures & Screenshots",
                "subtitle": "Automatically open phone camera captures and screenshots after saving (turn off to save silently)",
                "is_on": snapshot.autoOpenCapturedMedia,
                "action_id": "relay.files.auto_open_captures",
            ],
            [
                "type": "toggle",
                "id": "relay_files_finder_action",
                "label": "Finder Quick Action (Send to Phone)",
                "subtitle": "Install 'Send to Phone with Relay' into Finder's Quick Actions menu",
                "is_on": snapshot.finderQuickActionInstalled,
                "action_id": "relay.files.finder_quick_action",
            ],
            [
                "type": "toggle",
                "id": "relay_files_finder_capture_action",
                "label": "Finder Quick Action (Capture Photo from Phone)",
                "subtitle": "Install 'Capture Photo from Phone with Relay' into Finder to snap photos directly into any folder",
                "is_on": snapshot.finderCaptureQuickActionInstalled,
                "action_id": "relay.files.finder_capture_action",
            ],
            [
                "type": "segmented_control",
                "id": "relay_photos_cache_ttl",
                "label": "Photo Cache Duration",
                "selected_id": "\(snapshot.photoCacheTTLMinutes)",
                "options": [
                    ["id": "15", "label": "15m"],
                    ["id": "30", "label": "30m"],
                    ["id": "60", "label": "60m"],
                    ["id": "120", "label": "120m"],
                ],
                "action_id": "relay.photos.cache_ttl",
            ],
            [
                "type": "button",
                "id": "relay_photos_cache_clear",
                "title": "Clear Photo Cache Now",
                "icon": "trash",
                "action_id": "relay.photos.cache_clear",
                "style": "secondary",
            ],
            ["type": "divider", "id": "relay_mac_shares_div", "style": "centered_partial"],
            [
                "type": "file_picker",
                "id": "relay_mac_shares_add_read",
                "label": "Share Folder with Phone (Read-Only)",
                "subtitle": "Default safe access — phone can browse & pull files",
                "placeholder": "Choose a folder to share Read-Only…",
                "action_id": "relay.mac_shares.add_read",
                "allowed_extensions": [String](),
                "select_directories": true,
            ],
            [
                "type": "file_picker",
                "id": "relay_mac_shares_add_write",
                "label": "Share Folder with Phone (Write-Only)",
                "subtitle": "Phone can upload items into this folder",
                "placeholder": "Choose a folder to share Write-Only…",
                "action_id": "relay.mac_shares.add_write",
                "allowed_extensions": [String](),
                "select_directories": true,
            ],
        ]

        if snapshot.macSharedFolders.isEmpty {
            children.append([
                "type": "callout",
                "id": "relay_mac_shares_empty",
                "message": "No Mac folders are shared with your phone yet.",
                "icon": "folder.badge.person.crop",
                "tone": "neutral",
            ])
        } else {
            for share in snapshot.macSharedFolders {
                let isWrite = (share.accessMode == .writeOnly)
                children.append([
                    "type": "list_row",
                    "id": "relay_mac_share_\(share.id)",
                    "title": share.displayName,
                    "subtitle": share.path,
                    "icon": "folder.fill",
                    "badge_text": isWrite ? "Write-Only" : "Read-Only",
                    "tint_color": isWrite ? "#FF9F0A" : "#0A84FF",
                    "leading": [[String: Any]](),
                    "trailing": [
                        [
                            "type": "button",
                            "id": "relay_mac_share_toggle_\(share.id)",
                            "title": isWrite ? "Set Read-Only" : "Set Write-Only",
                            "action_id": "relay.mac_shares.toggle.\(share.id)",
                            "style": "secondary",
                        ],
                        [
                            "type": "button",
                            "id": "relay_mac_share_remove_\(share.id)",
                            "title": "Remove",
                            "icon": "trash",
                            "action_id": "relay.mac_shares.remove.\(share.id)",
                            "style": "destructive",
                        ],
                    ],
                ])
            }
        }

        return [
            "type": "section",
            "id": "section_relay_files",
            "title": "Files",
            "children": children,
        ]
    }

    static func buildNotificationsSection(_ snapshot: RelaySettingsSnapshot) -> [String: Any] {
        let policy = snapshot.activePolicy
        let muted = snapshot.mutedApps.filter(\.muted)
        var destNodes: [[String: Any]] = []
        if muted.isEmpty {
            destNodes.append([
                "type": "callout",
                "id": "relay_no_muted_apps",
                "message": "No muted apps on this device.",
                "icon": "bell",
                "tone": "neutral",
            ])
        } else {
            for app in muted {
                destNodes.append([
                    "type": "list_row",
                    "id": "relay_muted_\(app.packageName)",
                    "title": app.appName.isEmpty ? app.packageName : app.appName,
                    "subtitle": app.packageName,
                    "icon": "bell.slash",
                    "leading": [[String: Any]](),
                    "trailing": [
                        [
                            "type": "button",
                            "id": "relay_unmute_\(app.packageName)",
                            "title": "Unmute",
                            "action_id": "relay.notifications.unmute.\(app.packageName)",
                            "style": "secondary",
                        ],
                    ],
                ])
            }
        }
        destNodes.append([
            "type": "form",
            "id": "relay_mute_form",
            "submit_action_id": "relay.notifications.mute_add",
            "submit_button_title": "Mute App",
            "fields": [
                [
                    "type": "textField",
                    "id": "package",
                    "label": "App Package ID",
                    "placeholder": "com.example.app",
                    "is_secure": false,
                    "is_required": true,
                ],
            ],
        ])

        return [
            "type": "section",
            "id": "section_relay_notifications",
            "title": "Notifications",
            "children": [
                [
                    "type": "toggle",
                    "id": "relay_notif_enabled",
                    "label": "Show Phone Notifications",
                    "subtitle": "Forward mirrored phone alerts into Archipelago live system events",
                    "is_on": policy.notificationsEnabled,
                    "action_id": "relay.notifications.enabled",
                ],
                [
                    "type": "segmented_control",
                    "id": "relay_notif_preview_mode",
                    "label": "Surface Preview",
                    "subtitle": "Choose how incoming phone notifications appear in Archipelago",
                    "info_text": "Minimal shows the notification only in the wings (hover to preview). Partial expands a compact card with preview text and action buttons. Full expands the full message with inline reply and action buttons.",
                    "selected_id": policy.notificationPreviewMode.rawValue,
                    "options": [
                        ["id": NotificationPreviewMode.minimal.rawValue, "label": "Minimal"],
                        ["id": NotificationPreviewMode.partial.rawValue, "label": "Partial"],
                        ["id": NotificationPreviewMode.full.rawValue, "label": "Full"],
                    ],
                    "action_id": "relay.notifications.preview_mode",
                ],
                [
                    "type": "segmented_control",
                    "id": "relay_notif_reply_send_key",
                    "label": "Send Inline Reply",
                    "subtitle": "Choose whether Return or Shift + Return sends an inline notification reply",
                    "selected_id": policy.notificationReplySendKey.rawValue,
                    "options": [
                        ["id": NotificationReplySendKey.returnKey.rawValue, "label": "Return"],
                        ["id": NotificationReplySendKey.shiftReturn.rawValue, "label": "Shift + Return"],
                    ],
                    "action_id": "relay.notifications.reply_send_key",
                ],
                [
                    "type": "toggle",
                    "id": "relay_notif_show_app_source",
                    "label": "Show App Source (\"via App\")",
                    "subtitle": "Append \"via <App>\" to mirrored calls and notifications (e.g. Smily via WhatsApp)",
                    "is_on": policy.showAppSourceInViaText,
                    "action_id": "relay.notifications.show_app_source",
                ],
                [
                    "type": "navigation_link",
                    "id": "relay_nav_muted_apps",
                    "title": "Muted Apps",
                    "subtitle": muted.isEmpty ? "None muted" : "\(muted.count) app(s) muted",
                    "icon": "bell.slash",
                    "destination_title": "Muted Apps",
                    "destination_nodes": destNodes,
                ],
            ],
        ]
    }

    static func buildClipboardSection(_ snapshot: RelaySettingsSnapshot) -> [String: Any] {
        let policy = snapshot.activePolicy
        return [
            "type": "section",
            "id": "section_relay_clipboard",
            "title": "Clipboard",
            "children": [
                [
                    "type": "toggle",
                    "id": "relay_clip_send",
                    "label": "Send Mac Clipboard to Phone",
                    "is_on": policy.clipboardSendEnabled,
                    "action_id": "relay.clipboard.send",
                ],
                [
                    "type": "toggle",
                    "id": "relay_clip_recv",
                    "label": "Receive Phone Clipboard on Mac",
                    "is_on": policy.clipboardReceiveEnabled,
                    "action_id": "relay.clipboard.receive",
                ],
                [
                    "type": "segmented_control",
                    "id": "relay_clip_history",
                    "label": "History Capacity",
                    "selected_id": "\(policy.clipboardHistoryCapacity)",
                    "options": ClipboardHistory.capacities.map { cap in
                        ["id": "\(cap)", "label": "\(cap)"]
                    },
                    "action_id": "relay.clipboard.history_size",
                ],
                [
                    "type": "button",
                    "id": "relay_clip_clear",
                    "title": "Clear Clipboard History (\(snapshot.clipboardItemCount))",
                    "icon": "trash",
                    "action_id": "relay.clipboard.clear",
                    "style": "secondary",
                ],
            ],
        ]
    }

    static func buildMirroringSection(_ snapshot: RelaySettingsSnapshot) -> [String: Any] {
        let policy = snapshot.activePolicy
        return [
            "type": "section",
            "id": "section_relay_mirror",
            "title": "Screen Mirroring",
            "children": [
                [
                    "type": "segmented_control",
                    "id": "relay_mirror_quality",
                    "label": "Stream Quality",
                    "selected_id": "\(policy.mirrorQuality)",
                    "options": [
                        ["id": "\(MirrorOptions.sharp)", "label": "Sharp"],
                        ["id": "\(MirrorOptions.balanced)", "label": "Balanced"],
                    ],
                    "action_id": "relay.mirror.quality",
                ],
                [
                    "type": "segmented_control",
                    "id": "relay_mirror_fps",
                    "label": "Frame Rate",
                    "selected_id": "\(policy.mirrorFPS)",
                    "options": [
                        ["id": "60", "label": "60 fps"],
                        ["id": "30", "label": "30 fps"],
                    ],
                    "action_id": "relay.mirror.fps",
                ],
                [
                    "type": "toggle",
                    "id": "relay_mirror_audio",
                    "label": "Forward Phone Audio",
                    "is_on": policy.mirrorAudio,
                    "action_id": "relay.mirror.audio",
                ],
                [
                    "type": "toggle",
                    "id": "relay_mirror_latency",
                    "label": "Show Latency Readout",
                    "is_on": policy.mirrorShowLatency,
                    "action_id": "relay.mirror.show_latency",
                ],
                [
                    "type": "toggle",
                    "id": "relay_mirror_top",
                    "label": "Keep Mirror Window on Top",
                    "is_on": policy.mirrorKeepOnTop,
                    "action_id": "relay.mirror.keep_on_top",
                ],
                [
                    "type": "toggle",
                    "id": "relay_mirror_show_taps",
                    "label": "Show Taps on Phone While Mirroring",
                    "subtitle": "Temporarily enable Android's 'Show taps' touch indicator over ADB while mirroring and restore it when mirroring ends",
                    "is_on": policy.mirrorShowTaps,
                    "action_id": "relay.mirror.show_taps",
                ],
            ],
        ]
    }

    static func buildCallsSection(_ snapshot: RelaySettingsSnapshot) -> [String: Any] {
        [
            "type": "section",
            "id": "section_relay_calls",
            "title": "Calls",
            "children": [
                [
                    "type": "toggle",
                    "id": "relay_calls_enabled",
                    "label": "Show Incoming Calls",
                    "subtitle": "Surface ringing and active phone calls with Answer and Decline controls",
                    "is_on": snapshot.activePolicy.incomingCallsEnabled,
                    "action_id": "relay.calls.enabled",
                ],
            ],
        ]
    }
}
