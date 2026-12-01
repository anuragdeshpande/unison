import Foundation
import MacDroidCore
import RelayCore

/// Snapshot inputs for building Relay's 3-state Dock Widget (`At Rest`, `Hover`, `Vertical Expanded`).
public struct RelayDockWidgetSnapshot: Equatable, Sendable {
    public let isEnabled: Bool
    public let devices: [DeviceSnapshot]
    public let selectedDeviceId: String?
    public let activeExtras: PhoneExtrasState?
    public let activeMirror: MirrorState?
    public let statusMessage: String?

    public init(
        isEnabled: Bool,
        devices: [DeviceSnapshot],
        selectedDeviceId: String?,
        activeExtras: PhoneExtrasState? = nil,
        activeMirror: MirrorState? = nil,
        statusMessage: String? = nil
    ) {
        self.isEnabled = isEnabled
        self.devices = devices
        self.selectedDeviceId = selectedDeviceId
        self.activeExtras = activeExtras
        self.activeMirror = activeMirror
        self.statusMessage = statusMessage
    }

    public var activeDevice: DeviceSnapshot? {
        if let selectedDeviceId, let matched = devices.first(where: { $0.id == selectedDeviceId }) {
            return matched
        }
        return devices.first(where: \.isDefault) ?? devices.first
    }
}

/// Pure builder producing Archipelago's `set_dock_widget` JSON specification
/// following the 4px/8px spatial scale and minimal monochrome/single-hero rules.
public enum RelayDockWidgetBuilder {
    public static let widgetId = "relay.dock.main"

    public static func buildSpec(from snapshot: RelayDockWidgetSnapshot) -> [String: Any] {
        [
            "id": widgetId,
            "title": "Relay",
            "preview_width": 320.0,
            "expanded_width": 344.0,
            "expanded_height": 440.0,
            "allows_vertical_expansion": true,
            "is_loading": false,
            "default_square": buildAtRestSquare(snapshot),
            "hover_expanded": buildHoverExpanded(snapshot),
            "vertical_expanded": buildVerticalExpanded(snapshot),
        ]
    }

    // MARK: - State 1: At Rest (Square)

    private static func buildAtRestSquare(_ snapshot: RelayDockWidgetSnapshot) -> [String: Any] {
        let connected = snapshot.devices.filter(\.connected)
        let active = snapshot.activeDevice

        let iconName: String
        let heroLabel: String
        if snapshot.devices.isEmpty {
            iconName = "iphone.slash"
            heroLabel = "Pair"
        } else if connected.isEmpty {
            iconName = "iphone.and.arrow.left.and.arrow.right"
            heroLabel = "Idle"
        } else {
            iconName = "iphone.radiowaves.left.and.right"
            if connected.count > 1 {
                heroLabel = "\(connected.count) live"
            } else if let battery = active?.battery {
                heroLabel = "\(battery)%"
            } else {
                heroLabel = "Live"
            }
        }

        return [
            "type": "container",
            "id": "relay_dock_square",
            "axis": "vertical",
            "alignment": "center",
            "spacing": 4.0,
            "children": [
                [
                    "type": "image",
                    "id": "relay_dock_square_icon",
                    "source": ["kind": "system_symbol", "name": iconName],
                ],
                [
                    "type": "text",
                    "id": "relay_dock_square_label",
                    "content": heroLabel,
                    "style": "caption",
                    "bold": true,
                ],
            ],
        ]
    }

    // MARK: - State 2: Horizontal Hover

    private static func buildHoverExpanded(_ snapshot: RelayDockWidgetSnapshot) -> [String: Any] {
        guard let device = snapshot.activeDevice else {
            return [
                "type": "container",
                "id": "relay_dock_hover",
                "axis": "vertical",
                "alignment": "leading",
                "spacing": 8.0,
                "children": [
                    [
                        "type": "text",
                        "id": "relay_dock_hover_empty",
                        "content": "No phones paired yet",
                        "style": "secondary",
                        "bold": false,
                    ],
                    [
                        "type": "button",
                        "id": "relay_dock_hover_pair",
                        "title": "Pair Phone",
                        "icon": "qrcode",
                        "action_id": "relay.pairing.open",
                        "style": "prominent",
                    ],
                ],
            ]
        }

        let mirrorTitle = device.isMirroring ? "Stop Mirror" : "Mirror"
        let ringTitle = device.isRinging ? "Stop Ring" : "Ring"

        return [
            "type": "container",
            "id": "relay_dock_hover",
            "axis": "vertical",
            "alignment": "leading",
            "spacing": 8.0,
            "children": [
                deviceSummaryRow(id: "relay_dock_hover_device", device: device, totalConnected: snapshot.devices.filter(\.connected).count),
                ["type": "divider", "id": "relay_dock_hover_div", "style": "centered_partial"],
                [
                    "type": "button_group",
                    "id": "relay_dock_hover_actions",
                    "buttons": [
                        [
                            "id": "relay_dock_hover_mirror",
                            "title": mirrorTitle,
                            "icon": "rectangle.inset.filled.and.person.filled",
                            "action_id": "relay.dock.mirror.\(device.id)",
                            "style": "prominent",
                        ],
                        [
                            "id": "relay_dock_hover_ring",
                            "title": ringTitle,
                            "icon": "bell.and.waves.left.and.right",
                            "action_id": "relay.dock.ring.\(device.id)",
                            "style": "secondary",
                        ],
                        [
                            "id": "relay_dock_hover_send",
                            "title": "Send",
                            "icon": "paperplane",
                            "action_id": "relay.dock.send.\(device.id)",
                            "style": "secondary",
                        ],
                    ],
                    "spacing": 8.0,
                    "alignment": "leading",
                ],
            ],
        ]
    }

    // MARK: - State 3: Vertical Expanded

    private static func buildVerticalExpanded(_ snapshot: RelayDockWidgetSnapshot) -> [String: Any] {
        guard let device = snapshot.activeDevice else {
            return buildHoverExpanded(snapshot)
        }

        var children: [[String: Any]] = []

        if snapshot.devices.count > 1 {
            children.append([
                "type": "segmented_control",
                "id": "relay_dock_switcher",
                "label": "Active Phone",
                "selected_id": device.id,
                "options": snapshot.devices.map { dev in
                    ["id": dev.id, "label": dev.displayName]
                },
                "action_id": "relay.dock.select_device",
                "compact_labels": true,
            ])
        }

        children.append(deviceSummaryRow(
            id: "relay_dock_exp_device",
            device: device,
            totalConnected: snapshot.devices.filter(\.connected).count
        ))

        if let notice = snapshot.statusMessage, !notice.isEmpty {
            children.append([
                "type": "callout",
                "id": "relay_dock_notice",
                "message": notice,
                "icon": "checkmark.circle",
                "tone": "accent",
            ])
        }

        children.append(["type": "divider", "id": "relay_dock_exp_div1", "style": "centered_partial"])
        children.append([
            "type": "button_group",
            "id": "relay_dock_exp_primary",
            "buttons": [
                [
                    "id": "relay_dock_exp_mirror",
                    "title": device.isMirroring ? "Stop Mirror" : "Mirror",
                    "icon": "rectangle.inset.filled.and.person.filled",
                    "action_id": "relay.dock.mirror.\(device.id)",
                    "style": "prominent",
                ],
                [
                    "id": "relay_dock_exp_ring",
                    "title": device.isRinging ? "Stop Ring" : "Ring Phone",
                    "icon": "bell.and.waves.left.and.right",
                    "action_id": "relay.dock.ring.\(device.id)",
                    "style": "secondary",
                ],
                [
                    "id": "relay_dock_exp_send",
                    "title": "Send File",
                    "icon": "paperplane",
                    "action_id": "relay.dock.send.\(device.id)",
                    "style": "secondary",
                ],
                [
                    "id": "relay_dock_exp_photos",
                    "title": "Photos",
                    "icon": "photo.on.rectangle",
                    "action_id": "relay.dock.photos.\(device.id)",
                    "style": "secondary",
                ],
            ],
            "spacing": 8.0,
            "alignment": "leading",
        ])

        if let extras = snapshot.activeExtras, extras.supportsMedia || extras.media.active {
            let track = [extras.media.title, extras.media.artist].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            children.append(["type": "divider", "id": "relay_dock_exp_div2", "style": "centered_partial"])
            children.append([
                "type": "metric_row",
                "id": "relay_dock_media_row",
                "label": track.isEmpty ? "Phone Media" : track,
                "value_text": (extras.media.playing == true) ? "Playing" : "Paused",
                "icon": "music.note",
                "trailing_nodes": [[String: Any]](),
            ])
            children.append([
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

        children.append(["type": "divider", "id": "relay_dock_exp_div3", "style": "centered_partial"])
        children.append([
            "type": "form",
            "id": "relay_dock_clip_form_\(device.id)",
            "submit_action_id": "relay.dock.clipboard.\(device.id)",
            "submit_button_title": "Send Clipboard",
            "fields": [[
                "type": "textField",
                "id": "text",
                "label": "Clipboard",
                "placeholder": "Text or URL for \(device.displayName)…",
                "is_secure": false,
                "is_required": true,
            ]],
        ])
        children.append([
            "type": "form",
            "id": "relay_dock_dial_form_\(device.id)",
            "submit_action_id": "relay.dock.dial.\(device.id)",
            "submit_button_title": "Dial",
            "fields": [[
                "type": "textField",
                "id": "number",
                "label": "Dialer",
                "placeholder": "Phone number…",
                "is_secure": false,
                "is_required": true,
            ]],
        ])

        return [
            "type": "scroll_container",
            "id": "relay_dock_vertical_scroll",
            "max_height": 420.0,
            "children": [[
                "type": "container",
                "id": "relay_dock_vertical_root",
                "axis": "vertical",
                "alignment": "leading",
                "spacing": 8.0,
                "children": children,
            ]],
        ]
    }

    private static func deviceSummaryRow(id: String, device: DeviceSnapshot, totalConnected: Int) -> [String: Any] {
        let statusText: String
        if let battery = device.battery {
            statusText = device.connected ? "\(battery)%" : "Offline · \(battery)%"
        } else {
            statusText = device.connected ? "Connected" : "Offline"
        }
        let icon = device.platform == .ios ? "iphone" : "smartphone"
        return [
            "type": "metric_row",
            "id": id,
            "label": device.displayName,
            "value_text": totalConnected > 1 ? "\(statusText) (\(totalConnected) online)" : statusText,
            "icon": icon,
            "tone": device.connected ? "success" : "neutral",
            "trailing_nodes": [[String: Any]](),
        ]
    }
}
