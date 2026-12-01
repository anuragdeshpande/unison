import Foundation
import MacDroidCore
import RelayCore

/// Displayable photo thumbnail tile for Relay's Dock Widget Photos tab.
public struct RelayDockPhotoTile: Equatable, Sendable {
    public let id: String
    public let name: String
    public let thumbnailPath: String
    public let dragFilePath: String?

    public init(id: String, name: String, thumbnailPath: String, dragFilePath: String? = nil) {
        self.id = id
        self.name = name
        self.thumbnailPath = thumbnailPath
        self.dragFilePath = dragFilePath
    }
}

/// Snapshot inputs for building Relay's redesigned 3-state Dock Widget (`At Rest`, `Hover`, `Vertical Expanded`).
public struct RelayDockWidgetSnapshot: Equatable, Sendable {
    public let isEnabled: Bool
    public let devices: [DeviceSnapshot]
    public let selectedDeviceId: String?
    public let activeTab: RelayDockTab
    public let mockupRepoBaseURL: String?
    public let compositedMockupPath: String?
    public let activeExtras: PhoneExtrasState?
    public let activeMirror: MirrorState?
    public let notifications: [NotificationPosted]
    public let clipboardItems: [ClipboardItem]
    public let recentTransfers: [TransferRecord]
    public let callsState: CallsState?
    public let photosCount: Int
    public let photosLoading: Bool
    public let photosAccessDenied: Bool
    public let photosHasMore: Bool
    public let photoTiles: [RelayDockPhotoTile]
    public let extensionsState: DeviceExtensionsSnapshot?
    public let statusMessage: String?

    public init(
        isEnabled: Bool,
        devices: [DeviceSnapshot],
        selectedDeviceId: String?,
        activeTab: RelayDockTab = .phone,
        mockupRepoBaseURL: String? = nil,
        compositedMockupPath: String? = nil,
        activeExtras: PhoneExtrasState? = nil,
        activeMirror: MirrorState? = nil,
        notifications: [NotificationPosted] = [],
        clipboardItems: [ClipboardItem] = [],
        recentTransfers: [TransferRecord] = [],
        callsState: CallsState? = nil,
        photosCount: Int = 0,
        photosLoading: Bool = false,
        photosAccessDenied: Bool = false,
        photosHasMore: Bool = false,
        photoTiles: [RelayDockPhotoTile] = [],
        extensionsState: DeviceExtensionsSnapshot? = nil,
        statusMessage: String? = nil
    ) {
        self.isEnabled = isEnabled
        self.devices = devices
        self.selectedDeviceId = selectedDeviceId
        self.activeTab = activeTab
        self.mockupRepoBaseURL = mockupRepoBaseURL
        self.compositedMockupPath = compositedMockupPath
        self.activeExtras = activeExtras
        self.activeMirror = activeMirror
        self.notifications = notifications
        self.clipboardItems = clipboardItems
        self.recentTransfers = recentTransfers
        self.callsState = callsState
        self.photosCount = photosCount
        self.photosLoading = photosLoading
        self.photosAccessDenied = photosAccessDenied
        self.photosHasMore = photosHasMore
        self.photoTiles = photoTiles
        self.extensionsState = extensionsState
        self.statusMessage = statusMessage
    }

    public var activeDevice: DeviceSnapshot? {
        if let selectedDeviceId, let matched = devices.first(where: { $0.id == selectedDeviceId }) {
            return matched
        }
        return devices.first(where: \.isDefault) ?? devices.first
    }
}

/// Pure builder producing Archipelago's redesigned `set_dock_widget` JSON specification:
/// - **At Rest**: monochrome phone symbol + status/battery label
/// - **Horizontal Hover**: active phone + connection state + live battery
/// - **Vertical Expanded**: top-center multi-phone selector OR real external phone mockup,
///   per-tab action/content area, and bottom `AdaptiveSegmentedPillBar` navigation (`compact_labels: true`).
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
        guard let active = snapshot.activeDevice else {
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
                        "source": ["kind": "system_symbol", "name": "iphone.slash"],
                    ],
                    [
                        "type": "text",
                        "id": "relay_dock_square_label",
                        "content": "Pair",
                        "style": "caption",
                        "bold": true,
                    ],
                ],
            ]
        }

        if let compositePath = snapshot.compositedMockupPath, !compositePath.isEmpty {
            return [
                "type": "image",
                "id": "relay_dock_square_mockup_\(active.id)",
                "source": ["kind": "file", "name": "mockup", "url": compositePath],
                "width": 22.0,
                "height": 44.0,
                "corner_radius": 4.0,
            ]
        }

        let connected = snapshot.devices.filter(\.connected)
        let iconName = connected.isEmpty ? "iphone.and.arrow.left.and.arrow.right" : "iphone.radiowaves.left.and.right"
        let heroLabel: String
        if connected.isEmpty {
            heroLabel = "Idle"
        } else if connected.count > 1 {
            heroLabel = "\(connected.count) live"
        } else if let battery = active.battery {
            heroLabel = "\(battery)%"
        } else {
            heroLabel = "Live"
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

    // MARK: - State 2: Horizontal Hover (Phone, State & Battery)

    private static func buildHoverExpanded(_ snapshot: RelayDockWidgetSnapshot) -> [String: Any] {
        guard let device = snapshot.activeDevice else {
            return [
                "type": "container",
                "id": "relay_dock_hover",
                "axis": "horizontal",
                "alignment": "center",
                "spacing": 8.0,
                "children": [
                    [
                        "type": "image",
                        "id": "relay_dock_hover_icon",
                        "source": ["kind": "system_symbol", "name": "iphone.slash"],
                        "width": 20.0,
                        "height": 20.0,
                    ],
                    [
                        "type": "container",
                        "id": "relay_dock_hover_text",
                        "axis": "vertical",
                        "alignment": "leading",
                        "spacing": 2.0,
                        "children": [
                            ["type": "text", "id": "relay_dock_hover_title", "content": "Relay", "style": "body", "bold": true],
                            ["type": "text", "id": "relay_dock_hover_sub", "content": "No phones paired yet", "style": "secondary", "bold": false],
                        ],
                    ],
                    ["type": "spacer", "id": "relay_dock_hover_sp", "min_length": 4.0],
                    [
                        "type": "button",
                        "id": "relay_dock_hover_pair",
                        "title": "Pair",
                        "icon": "qrcode",
                        "action_id": "relay.pairing.open",
                        "style": "prominent",
                    ],
                ],
            ]
        }

        let icon = device.platform == .ios ? "iphone" : "smartphone"
        let stateText: String = {
            if device.isMirroring { return "Mirroring" }
            if device.isRinging { return "Ringing" }
            return device.connected ? "Connected" : "Offline"
        }()

        let batteryLabel: String
        let batteryIcon: String
        let batteryTone: String
        if let battery = device.battery {
            let charging = (device.charging == true)
            batteryLabel = charging ? "\(battery)% ⚡" : "\(battery)%"
            batteryIcon = charging ? "battery.100percent.bolt" : (battery <= 20 ? "battery.25percent" : "battery.75percent")
            batteryTone = charging ? "success" : (battery <= 20 ? "warning" : "accent")
        } else {
            batteryLabel = device.connected ? "Live" : "Offline"
            batteryIcon = device.connected ? "wifi" : "wifi.slash"
            batteryTone = device.connected ? "success" : "neutral"
        }

        return [
            "type": "container",
            "id": "relay_dock_hover",
            "axis": "horizontal",
            "alignment": "center",
            "spacing": 8.0,
            "children": [
                [
                    "type": "image",
                    "id": "relay_dock_hover_phone_icon",
                    "source": ["kind": "system_symbol", "name": icon],
                    "width": 20.0,
                    "height": 20.0,
                ],
                [
                    "type": "container",
                    "id": "relay_dock_hover_meta",
                    "axis": "vertical",
                    "alignment": "leading",
                    "spacing": 2.0,
                    "children": [
                        ["type": "text", "id": "relay_dock_hover_name", "content": device.displayName, "style": "body", "bold": true],
                        ["type": "text", "id": "relay_dock_hover_state", "content": stateText, "style": "secondary", "bold": false],
                    ],
                ],
                ["type": "spacer", "id": "relay_dock_hover_sp", "min_length": 4.0],
                [
                    "type": "badge",
                    "id": "relay_dock_hover_battery",
                    "label": batteryLabel,
                    "icon": batteryIcon,
                    "tone": batteryTone,
                ],
            ],
        ]
    }

    // MARK: - State 3: Vertical Expanded (Top Center Mockup/Selector + Tab Content + Bottom Pill Bar)

    private static func buildVerticalExpanded(_ snapshot: RelayDockWidgetSnapshot) -> [String: Any] {
        guard let device = snapshot.activeDevice else {
            return [
                "type": "container",
                "id": "relay_dock_vertical_empty",
                "axis": "vertical",
                "alignment": "center",
                "spacing": 12.0,
                "children": [
                    ["type": "spacer", "id": "relay_empty_top", "min_length": 12.0],
                    [
                        "type": "image",
                        "id": "relay_empty_icon",
                        "source": ["kind": "system_symbol", "name": "iphone.and.arrow.left.and.arrow.right"],
                        "width": 44.0,
                        "height": 44.0,
                    ],
                    ["type": "text", "id": "relay_empty_title", "content": "Pair a Phone with Relay", "style": "headline", "bold": true],
                    ["type": "text", "id": "relay_empty_sub", "content": "Open Settings or click Pair New Phone to scan the QR code.", "style": "secondary", "bold": false],
                    [
                        "type": "button",
                        "id": "relay_empty_pair_btn",
                        "title": "Pair New Phone",
                        "icon": "qrcode",
                        "action_id": "relay.pairing.open",
                        "style": "prominent",
                    ],
                    ["type": "spacer", "id": "relay_empty_bottom", "min_length": 12.0],
                ],
            ]
        }

        var children: [[String: Any]] = [
            buildTopCenterHeader(snapshot: snapshot, activeDevice: device),
            ["type": "divider", "id": "relay_dock_top_div", "style": "centered_partial"],
        ]

        if let notice = snapshot.statusMessage, !notice.isEmpty {
            children.append([
                "type": "callout",
                "id": "relay_dock_notice",
                "message": notice,
                "icon": "checkmark.circle",
                "tone": "accent",
            ])
        }

        children.append([
            "type": "scroll_container",
            "id": "relay_dock_tab_scroll",
            "max_height": 236.0,
            "children": [buildTabBody(snapshot: snapshot, device: device)],
        ])

        children.append(["type": "spacer", "id": "relay_dock_bottom_spacer", "min_length": 4.0])
        children.append(["type": "divider", "id": "relay_dock_bottom_div", "style": "centered_partial"])
        children.append(buildBottomNavigationBar(activeTab: snapshot.activeTab))

        return [
            "type": "container",
            "id": "relay_dock_vertical_root",
            "axis": "vertical",
            "alignment": "center",
            "spacing": 8.0,
            "children": children,
        ]
    }

    private static func buildTopCenterHeader(snapshot: RelayDockWidgetSnapshot, activeDevice: DeviceSnapshot) -> [String: Any] {
        if snapshot.devices.count > 1 {
            let statusLine = deviceStatusSubtitle(activeDevice)
            return [
                "type": "container",
                "id": "relay_dock_top_center_multi",
                "axis": "vertical",
                "alignment": "center",
                "spacing": 4.0,
                "children": [
                    [
                        "type": "segmented_control",
                        "id": "relay_dock_switcher",
                        "selected_id": activeDevice.id,
                        "options": snapshot.devices.map { dev in
                            [
                                "id": dev.id,
                                "label": dev.displayName,
                                "icon": dev.platform == .ios ? "iphone" : "smartphone",
                            ]
                        },
                        "action_id": "relay.dock.select_device",
                        "compact_labels": true,
                    ],
                    [
                        "type": "text",
                        "id": "relay_dock_multi_status",
                        "content": statusLine,
                        "style": "caption",
                        "bold": false,
                    ],
                ],
            ]
        }

        let mockup = DeviceMockupCatalog.resolve(
            model: activeDevice.model,
            platform: activeDevice.platform,
            repoBaseURL: snapshot.mockupRepoBaseURL
        )

        let mockupSource: [String: Any]
        if let compositePath = snapshot.compositedMockupPath, !compositePath.isEmpty {
            mockupSource = ["kind": "file", "name": "mockup", "url": compositePath]
        } else {
            mockupSource = mockup.preferredSourceDictionary
        }

        return [
            "type": "container",
            "id": "relay_dock_top_center_single",
            "axis": "vertical",
            "alignment": "center",
            "spacing": 4.0,
            "children": [
                [
                    "type": "image",
                    "id": "relay_dock_phone_mockup",
                    "source": mockupSource,
                    "width": 44.0,
                    "height": 88.0,
                    "corner_radius": 8.0,
                ],
                [
                    "type": "text",
                    "id": "relay_dock_single_name",
                    "content": activeDevice.displayName,
                    "style": "body",
                    "bold": true,
                ],
                [
                    "type": "text",
                    "id": "relay_dock_single_meta",
                    "content": deviceStatusSubtitle(activeDevice),
                    "style": "caption",
                    "bold": false,
                ],
            ],
        ]
    }

    private static func buildBottomNavigationBar(activeTab: RelayDockTab) -> [String: Any] {
        [
            "type": "segmented_control",
            "id": "relay_dock_bottom_nav",
            "selected_id": activeTab.rawValue,
            "options": RelayDockTab.allCases.map { tab in
                [
                    "id": tab.rawValue,
                    "label": tab.title,
                    "icon": tab.iconName,
                ]
            },
            "action_id": "relay.dock.tab",
            "compact_labels": true,
        ]
    }

    private static func deviceStatusSubtitle(_ device: DeviceSnapshot) -> String {
        var parts: [String] = []
        parts.append(device.connected ? "Connected" : "Offline")
        if let battery = device.battery {
            parts.append(device.charging == true ? "\(battery)% Charging" : "\(battery)%")
        }
        if !device.model.isEmpty {
            parts.append(device.model)
        }
        return parts.joined(separator: " · ")
    }
}
