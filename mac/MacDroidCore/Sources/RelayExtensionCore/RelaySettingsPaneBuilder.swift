import Foundation
import MacDroidCore
import RelayCore

/// Builds the full declarative Settings SDUI v2 payload for Relay using Archipelago Core primitives.
public enum RelaySettingsPaneBuilder {
    public static func buildSettingsPane(from snapshot: RelaySettingsSnapshot) -> [String: Any] {
        var children: [[String: Any]] = [
            buildHeader(snapshot),
        ]
        if let warning = snapshot.permissionWarning, !warning.isEmpty {
            children.append([
                "type": "callout",
                "id": "relay_permission_callout",
                "title": "Permission Needed",
                "message": warning,
                "icon": "exclamationmark.triangle",
                "tone": "warning",
            ])
        }
        if let notice = snapshot.statusNotice, !notice.isEmpty {
            children.append([
                "type": "callout",
                "id": "relay_status_notice",
                "message": notice,
                "icon": "checkmark.circle",
                "tone": "accent",
            ])
        }

        children.append(contentsOf: [
            buildDevicesSection(snapshot),
            buildSecuritySection(snapshot),
            buildFilesSection(snapshot),
            buildNotificationsSection(snapshot),
            buildClipboardSection(snapshot),
            buildMirroringSection(snapshot),
            buildCallsSection(snapshot),
        ])

        return [
            "type": "container",
            "id": "relay_settings_root",
            "axis": "vertical",
            "alignment": "leading",
            "spacing": 12.0,
            "children": children,
        ]
    }

    private static func buildHeader(_ snapshot: RelaySettingsSnapshot) -> [String: Any] {
        let connectedCount = snapshot.devices.filter(\.connected).count
        let totalCount = snapshot.devices.count
        let subtitle: String
        if !snapshot.isEnabled {
            subtitle = "Paused · Multi-phone bridge disabled"
        } else if totalCount == 0 {
            subtitle = "Active · No phones paired yet"
        } else if connectedCount == 0 {
            subtitle = "Active · \(totalCount) paired, waiting on Wi-Fi"
        } else {
            subtitle = "\(connectedCount) of \(totalCount) phone(s) connected"
        }

        let tintColor = (snapshot.isEnabled && connectedCount > 0) ? "#34C759" : "#0A84FF"
        return [
            "type": "extension_header",
            "id": "relay_extension_header",
            "title": "Enable",
            "subtitle": subtitle,
            "icon_name": RelayExtensionMetadata.iconName,
            "tint_color": tintColor,
            "is_enabled": snapshot.isEnabled,
            "action_id": "relay.enabled",
            "required_permissions": RelayExtensionMetadata.permissions.map { perm in
                [
                    "kind": perm.systemPermission ?? perm.name,
                    "reason": perm.justification,
                ]
            },
        ]
    }

    private static func buildDevicesSection(_ snapshot: RelaySettingsSnapshot) -> [String: Any] {
        var children: [[String: Any]] = []

        if let pairing = snapshot.hostStatus.activePairing {
            if let qrDataURL = pairing.qrDataURL {
                children.append([
                    "type": "image",
                    "id": "relay_pairing_qr",
                    "source": [
                        "kind": "data_url",
                        "name": "qr",
                        "data_url": qrDataURL,
                    ],
                    "width": 180.0,
                    "height": 180.0,
                    "corner_radius": 12.0,
                ])
            }
            children.append([
                "type": "metric_row",
                "id": "relay_pairing_code",
                "label": "Manual Pairing Code",
                "value_text": pairing.displayCode,
                "icon": "number",
                "trailing_nodes": [[String: Any]](),
            ])
            children.append([
                "type": "button",
                "id": "relay_pairing_close",
                "title": "Close Pairing",
                "icon": "xmark",
                "action_id": "relay.pairing.close",
                "style": "secondary",
            ])
        } else {
            children.append([
                "type": "button",
                "id": "relay_pairing_open",
                "title": "Pair New Phone",
                "icon": "qrcode",
                "action_id": "relay.pairing.open",
                "style": "prominent",
            ])
        }

        if snapshot.devices.isEmpty {
            children.append([
                "type": "callout",
                "id": "relay_no_devices",
                "message": "No phones paired yet. Click Pair New Phone and scan the QR code with the Relay companion app.",
                "icon": "iphone.slash",
                "tone": "neutral",
            ])
        } else {
            let targetId = resolvedTargetId(snapshot)
            let pickerOptions: [[String: Any]] = snapshot.devices.map { dev in
                [
                    "id": dev.id,
                    "title": dev.isDefault ? "\(dev.displayName) (Default)" : dev.displayName,
                ]
            }
            children.append([
                "type": "picker",
                "id": "relay_device_picker",
                "label": "Active Settings Target",
                "selected_id": targetId,
                "options": pickerOptions,
                "picker_style": "menu",
                "action_id": "relay.device.select",
            ])

            for dev in snapshot.devices {
                children.append(buildDeviceDisclosure(dev, isExpanded: dev.id == targetId))
            }
        }

        return [
            "type": "section",
            "id": "section_relay_devices",
            "title": "Devices & Pairing",
            "children": children,
        ]
    }

    private static func buildDeviceDisclosure(_ device: DeviceSnapshot, isExpanded: Bool) -> [String: Any] {
        let batteryPart = device.battery.map { " · \($0)%" } ?? ""
        let connPart = device.connected ? "Connected" : "Offline"
        let subtitle = "\(device.platform.rawValue.capitalized) · \(connPart)\(batteryPart)"
        let icon = device.platform == .ios ? "iphone" : "smartphone"
        let badge = device.isDefault ? "Default" : (device.connected ? "Online" : "Offline")

        return [
            "type": "disclosure_group",
            "id": "relay_device_\(device.id)",
            "title": device.displayName,
            "subtitle": subtitle,
            "icon": icon,
            "badge_text": badge,
            "is_expanded": isExpanded,
            "children": [
                [
                    "type": "text_input",
                    "id": "relay_rename_\(device.id)",
                    "label": "Device Name",
                    "text": device.displayName,
                    "placeholder": device.name,
                    "multiline": false,
                    "min_lines": 1,
                    "action_id": "relay.device.rename.\(device.id)",
                    "trigger_on_change": false,
                ],
                [
                    "type": "button_group",
                    "id": "relay_device_actions_\(device.id)",
                    "buttons": [
                        [
                            "id": "btn_default_\(device.id)",
                            "title": "Set Default",
                            "icon": "star",
                            "action_id": "relay.device.default.\(device.id)",
                            "style": "secondary",
                            "is_disabled": device.isDefault,
                        ],
                        [
                            "id": "btn_ring_\(device.id)",
                            "title": "Ring Phone",
                            "icon": "bell.and.waves.left.and.right",
                            "action_id": "relay.device.ring.\(device.id)",
                            "style": "secondary",
                        ],
                        [
                            "id": "btn_wallpaper_\(device.id)",
                            "title": "Sync Live Wallpaper",
                            "icon": "photo.on.rectangle.angled",
                            "action_id": "relay.wallpaper.sync_live.\(device.id)",
                            "style": "secondary",
                        ],
                        [
                            "id": "btn_forget_\(device.id)",
                            "title": "Forget",
                            "icon": "trash",
                            "action_id": "relay.device.forget.\(device.id)",
                            "style": "destructive",
                        ],
                    ],
                    "spacing": 8.0,
                    "alignment": "leading",
                ],
            ],
        ]
    }

    static func resolvedTargetId(_ snapshot: RelaySettingsSnapshot) -> String {
        if let selected = snapshot.selectedDeviceId,
           snapshot.devices.contains(where: { $0.id == selected }) {
            return selected
        }
        return snapshot.devices.first(where: \.isDefault)?.id
            ?? snapshot.devices.first?.id
            ?? ""
    }
}
