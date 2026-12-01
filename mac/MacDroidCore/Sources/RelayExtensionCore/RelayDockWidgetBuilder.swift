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
    public let notificationIconPaths: [String: String]
    public let clipboardItems: [ClipboardItem]
    public let recentTransfers: [TransferRecord]
    public let callsState: CallsState?
    public let photosCount: Int
    public let photosLoading: Bool
    public let photosAccessDenied: Bool
    public let photosHasMore: Bool
    public let photoTiles: [RelayDockPhotoTile]
    public let extensionsState: DeviceExtensionsSnapshot?
    public let activeFilesSubTab: RelayFilesSubTab
    public let sftpCurrentPath: String
    public let sftpEntries: [SftpRemoteEntry]
    public let sftpLoading: Bool
    public let sftpError: String?
    public let sftpSearchQuery: String
    public let sftpViewMode: RelayFilesViewMode
    public let sftpSortField: RelayFilesSortField
    public let sftpSortAscending: Bool
    public let sftpFoldersFirst: Bool
    public let macCurrentPath: String
    public let macRootLabel: String
    public let macCanGoBack: Bool
    public let macEntries: [RelayMacFileEntry]
    public let macLoading: Bool
    public let macError: String?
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
        notificationIconPaths: [String: String] = [:],
        clipboardItems: [ClipboardItem] = [],
        recentTransfers: [TransferRecord] = [],
        callsState: CallsState? = nil,
        photosCount: Int = 0,
        photosLoading: Bool = false,
        photosAccessDenied: Bool = false,
        photosHasMore: Bool = false,
        photoTiles: [RelayDockPhotoTile] = [],
        extensionsState: DeviceExtensionsSnapshot? = nil,
        activeFilesSubTab: RelayFilesSubTab = .folders,
        sftpCurrentPath: String = "/",
        sftpEntries: [SftpRemoteEntry] = [],
        sftpLoading: Bool = false,
        sftpError: String? = nil,
        sftpSearchQuery: String = "",
        sftpViewMode: RelayFilesViewMode = .list,
        sftpSortField: RelayFilesSortField = .name,
        sftpSortAscending: Bool = true,
        sftpFoldersFirst: Bool = true,
        macCurrentPath: String = NSHomeDirectory() + "/Downloads",
        macRootLabel: String = "Mac",
        macCanGoBack: Bool = false,
        macEntries: [RelayMacFileEntry] = [],
        macLoading: Bool = false,
        macError: String? = nil,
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
        self.notificationIconPaths = notificationIconPaths
        self.clipboardItems = clipboardItems
        self.recentTransfers = recentTransfers
        self.callsState = callsState
        self.photosCount = photosCount
        self.photosLoading = photosLoading
        self.photosAccessDenied = photosAccessDenied
        self.photosHasMore = photosHasMore
        self.photoTiles = photoTiles
        self.extensionsState = extensionsState
        self.activeFilesSubTab = activeFilesSubTab
        self.sftpCurrentPath = sftpCurrentPath
        self.sftpEntries = sftpEntries
        self.sftpLoading = sftpLoading
        self.sftpError = sftpError
        self.sftpSearchQuery = sftpSearchQuery
        self.sftpViewMode = sftpViewMode
        self.sftpSortField = sftpSortField
        self.sftpSortAscending = sftpSortAscending
        self.sftpFoldersFirst = sftpFoldersFirst
        self.macCurrentPath = macCurrentPath
        self.macRootLabel = macRootLabel
        self.macCanGoBack = macCanGoBack
        self.macEntries = macEntries
        self.macLoading = macLoading
        self.macError = macError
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

        let hoverMockupSource: [String: Any]
        if let compositePath = snapshot.compositedMockupPath, !compositePath.isEmpty {
            hoverMockupSource = ["kind": "file", "name": "mockup", "url": compositePath]
        } else {
            let mockup = DeviceMockupCatalog.resolve(
                model: device.model,
                platform: device.platform,
                repoBaseURL: snapshot.mockupRepoBaseURL
            )
            hoverMockupSource = mockup.preferredSourceDictionary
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
                    "id": "relay_dock_hover_phone_mockup",
                    "source": hoverMockupSource,
                    "width": 22.0,
                    "height": 44.0,
                    "corner_radius": 4.0,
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

        var bodyNodes: [[String: Any]] = []

        if let notice = snapshot.statusMessage, !notice.isEmpty {
            bodyNodes.append([
                "type": "callout",
                "id": "relay_dock_notice",
                "message": notice,
                "icon": "checkmark.circle",
                "tone": "accent",
            ])
        }

        bodyNodes.append(buildTabBody(snapshot: snapshot, device: device))

        var layout: [String: Any] = [
            "type": "dock_surface_layout",
            "id": "relay_dock_surface_layout",
            "header": buildTopCenterHeader(snapshot: snapshot, activeDevice: device),
            "compact_header": buildCompactHeader(snapshot: snapshot, activeDevice: device),
            "body": bodyNodes,
            "navigation": buildBottomNavigationBar(activeTab: snapshot.activeTab),
            "default_header_condensed": (snapshot.activeTab != .phone) || device.isRinging,
        ]

        if snapshot.activeTab == .files {
            layout["sub_navigation"] = buildFilesSubNavigationBar(activeSubTab: snapshot.activeFilesSubTab)
        }

        if snapshot.activeTab == .photos, snapshot.photosHasMore {
            layout["load_more_action_id"] = "relay.dock.photos.more.\(device.id)"
        }

        return layout
    }

    private static func buildCompactHeader(snapshot: RelayDockWidgetSnapshot, activeDevice: DeviceSnapshot) -> [String: Any] {
        let mockup = DeviceMockupCatalog.resolve(
            model: activeDevice.model,
            platform: activeDevice.platform,
            repoBaseURL: snapshot.mockupRepoBaseURL
        )
        let thumbSource: [String: Any]
        if let compositePath = snapshot.compositedMockupPath, !compositePath.isEmpty {
            thumbSource = ["kind": "file", "name": "mockup", "url": compositePath]
        } else {
            thumbSource = mockup.preferredSourceDictionary
        }
        let statusTone = activeDevice.connected ? "success" : "neutral"
        let statusText: String = {
            if let battery = activeDevice.battery {
                return activeDevice.charging == true ? "\(battery)% ⚡" : "\(battery)%"
            }
            return activeDevice.connected ? "Live" : "Offline"
        }()

        return [
            "type": "container",
            "id": "relay_dock_compact_header",
            "axis": "horizontal",
            "alignment": "center",
            "spacing": 8.0,
            "children": [
                [
                    "type": "image",
                    "id": "relay_dock_compact_mockup",
                    "source": thumbSource,
                    "width": 16.0,
                    "height": 32.0,
                    "corner_radius": 3.0,
                ],
                [
                    "type": "text",
                    "id": "relay_dock_compact_name",
                    "content": activeDevice.displayName,
                    "style": "body",
                    "bold": true,
                ],
                ["type": "spacer", "id": "relay_dock_compact_sp", "min_length": 4.0],
                [
                    "type": "badge",
                    "id": "relay_dock_compact_badge",
                    "text": statusText,
                    "tone": statusTone,
                ],
            ],
        ]
    }

    private static func buildFilesSubNavigationBar(activeSubTab: RelayFilesSubTab) -> [String: Any] {
        [
            "type": "segmented_control",
            "id": "relay_dock_files_subnav",
            "selected_id": activeSubTab.rawValue,
            "options": RelayFilesSubTab.allCases.map { sub in
                [
                    "id": sub.rawValue,
                    "label": sub.title,
                    "icon": sub.iconName,
                ]
            },
            "action_id": "relay.dock.files.subtab",
            "compact_labels": false,
        ]
    }

    private static func buildTopCenterHeader(snapshot: RelayDockWidgetSnapshot, activeDevice: DeviceSnapshot) -> [String: Any] {
        let headerStatusBtns = stateToggleButtonDescriptors(snapshot: snapshot, device: activeDevice)

        if snapshot.devices.count > 1 {
            let statusLine = deviceStatusSubtitle(activeDevice)
            var multiChildren: [[String: Any]] = [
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
            ]
            if !headerStatusBtns.isEmpty {
                multiChildren.append([
                    "type": "button_group",
                    "id": "relay_dock_header_status_row",
                    "buttons": headerStatusBtns,
                    "spacing": 8.0,
                    "alignment": "center",
                ])
            }
            return [
                "type": "container",
                "id": "relay_dock_top_center_multi",
                "axis": "vertical",
                "alignment": "center",
                "spacing": 4.0,
                "children": multiChildren,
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

        let mockupImageNode: [String: Any] = [
            "type": "image",
            "id": "relay_dock_phone_mockup",
            "source": mockupSource,
            "width": 52.0,
            "height": 104.0,
            "corner_radius": 10.0,
        ]

        var singleChildren: [[String: Any]] = [
            mockupImageNode,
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
        ]
        if !headerStatusBtns.isEmpty {
            singleChildren.append([
                "type": "button_group",
                "id": "relay_dock_header_status_row",
                "buttons": headerStatusBtns,
                "spacing": 8.0,
                "alignment": "center",
            ])
        }

        return [
            "type": "container",
            "id": "relay_dock_top_center_single",
            "axis": "vertical",
            "alignment": "center",
            "spacing": 4.0,
            "children": singleChildren,
        ]
    }

    static func stateToggleButtonDescriptors(
        snapshot: RelayDockWidgetSnapshot,
        device: DeviceSnapshot
    ) -> [[String: Any]] {
        var buttons: [[String: Any]] = []
        if let sftp = snapshot.extensionsState?.sftp {
            let tip = sftp.enabled
                ? "SFTP Enabled · sftp://\(sftp.host):\(sftp.port) (\(sftp.rootLabel)) — Click to disconnect"
                : "SFTP Disabled — Click to enable (\(sftp.rootLabel))"
            buttons.append([
                "id": "relay_hdr_sftp_btn",
                "title": "SFTP",
                "icon": "server.rack",
                "action_id": "relay.dock.sftp.\(sftp.enabled ? "off" : "on").\(device.id)",
                "style": "plain",
                "tone": sftp.enabled ? "success" : "neutral",
                "tooltip": tip,
            ])
        }
        if let adb = snapshot.extensionsState?.adb {
            let endpoint = adb.ip.map { "\($0):\(adb.connectPort ?? 5555)" } ?? "Phone"
            let tip = adb.wirelessDebugEnabled
                ? "Wireless Debugging Enabled · \(endpoint) — Click to connect"
                : "Wireless Debugging Disabled — Click to open setup"
            buttons.append([
                "id": "relay_hdr_adb_btn",
                "title": "Wireless Debugging",
                "icon": "wrench.and.screwdriver",
                "action_id": "relay.dock.adb.\(device.id)",
                "style": "plain",
                "tone": adb.wirelessDebugEnabled ? "success" : "neutral",
                "tooltip": tip,
            ])
        }
        return buttons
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
