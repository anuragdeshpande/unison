import Foundation
import MacDroidCore
import RelayCore

extension RelayLiveActivityBuilder {
    public static func transferActivity(
        deviceId: String,
        deviceName: String,
        multiDevice: Bool,
        record: TransferRecord,
        cancelActionId: String?,
        openActionId: String?,
        revealActionId: String?,
        dismissActionId: String
    ) -> [String: Any] {
        let activityId = transferActivityId(deviceId: deviceId, transferId: record.id)
        let isInbound = record.direction == .fromPhone
        let compactIcon = isInbound ? "arrow.down.doc.fill" : "arrow.up.doc.fill"
        let displayFile = truncated(record.name, limit: 28)
        let leadText = multiDevice ? "\(displayFile) · \(deviceName)" : displayFile

        let isFinished: Bool = switch record.phase {
        case .done, .failed, .cancelled: true
        default: false
        }

        var detailChildren: [[String: Any]] = [
            ["type": "divider", "id": "\(activityId)_div", "style": "centered_partial"],
        ]

        if !isFinished {
            detailChildren.append([
                "type": "progress",
                "id": "\(activityId)_progress",
                "label": record.name,
                "value": Double(record.bytesDone),
                "total": Double(max(Int64(1), record.size)),
                "subtitle": multiDevice ? deviceName : "",
                "tone": "accent",
            ])
            if let cancelActionId {
                detailChildren.append([
                    "type": "button",
                    "id": "\(activityId)_cancel",
                    "title": "Cancel",
                    "icon": "xmark",
                    "action_id": cancelActionId,
                    "style": "plain",
                ])
            }
        } else {
            var buttons: [[String: Any]] = []
            if case .done = record.phase {
                if let openActionId {
                    buttons.append([
                        "id": "\(activityId)_open",
                        "title": "Open",
                        "icon": "arrow.up.forward.app",
                        "action_id": openActionId,
                        "style": "prominent",
                    ])
                }
                if let revealActionId {
                    buttons.append([
                        "id": "\(activityId)_reveal",
                        "title": "Show in Finder",
                        "icon": "folder",
                        "action_id": revealActionId,
                        "style": "secondary",
                    ])
                }
            }
            buttons.append([
                "id": "\(activityId)_dismiss",
                "title": "Dismiss",
                "icon": "xmark",
                "action_id": dismissActionId,
                "style": "plain",
            ])
            detailChildren.append([
                "type": "button_group",
                "id": "\(activityId)_buttons",
                "buttons": buttons,
                "spacing": 8.0,
                "alignment": "leading",
            ])
        }

        let trailingNode: [String: Any]
        switch record.phase {
        case .done:
            trailingNode = ["type": "badge", "id": "\(activityId)_done", "label": isInbound ? "Received" : "Sent", "tone": "success"]
        case .failed:
            trailingNode = ["type": "badge", "id": "\(activityId)_fail", "label": "Failed", "tone": "destructive"]
        case .cancelled:
            trailingNode = ["type": "badge", "id": "\(activityId)_cancel_badge", "label": "Cancelled", "tone": "destructive"]
        default:
            let pct = record.size > 0 ? Int((Double(record.bytesDone) / Double(record.size)) * 100.0) : 0
            trailingNode = compactText(id: "\(activityId)_pct", text: "\(max(0, min(100, pct)))%")
        }

        return [
            "id": activityId,
            "is_persistent": !isFinished,
            "duration_seconds": isFinished ? 4.5 : 86_400.0,
            "leading": compactPair(id: "\(activityId)_lead", icon: compactIcon, text: leadText),
            "trailing": trailingNode,
            "expanded": verticalStack(id: "\(activityId)_exp", children: detailChildren),
        ]
    }

    public static func ringActivity(deviceId: String, deviceName: String, stopActionId: String) -> [String: Any] {
        let activityId = ringActivityId(deviceId: deviceId)
        return [
            "id": activityId,
            "presentation_mode": "partial",
            "is_persistent": true,
            "duration_seconds": 86_400.0,
            "leading": compactPair(id: "\(activityId)_lead", icon: "bell.and.waves.left.and.right.fill", text: deviceName),
            "trailing": ["type": "badge", "id": "\(activityId)_badge", "label": "Ringing", "tone": "accent"],
            "expanded": verticalStack(id: "\(activityId)_exp", children: [
                ["type": "divider", "id": "\(activityId)_div", "style": "centered_partial"],
                ["type": "text", "id": "\(activityId)_title", "content": "Ringing \(deviceName)", "style": "headline", "bold": true],
                ["type": "button", "id": "\(activityId)_stop", "title": "Stop Ringing", "icon": "bell.slash", "action_id": stopActionId, "style": "prominent"],
            ]),
        ]
    }

    public static func batteryAlertActivity(deviceId: String, deviceName: String, level: Int) -> [String: Any] {
        let activityId = "relay.battery.\(deviceId)"
        return [
            "id": activityId,
            "duration_seconds": 3.5,
            "leading": compactPair(id: "\(activityId)_lead", icon: "battery.25percent", text: deviceName),
            "trailing": ["type": "badge", "id": "\(activityId)_pct", "label": "\(level)%", "tone": level <= 10 ? "destructive" : "warning"],
        ]
    }

    public static func connectionActivity(deviceId: String, deviceName: String, connected: Bool) -> [String: Any] {
        let activityId = "relay.conn.\(deviceId)"
        let icon = connected ? "iphone.radiowaves.left.and.right" : "iphone.slash"
        return [
            "id": activityId,
            "duration_seconds": 2.5,
            "leading": compactPair(id: "\(activityId)_lead", icon: icon, text: deviceName),
            "trailing": compactText(id: "\(activityId)_state", text: connected ? "Connected" : "Offline"),
        ]
    }

    public static func clipboardActivity(deviceId: String, deviceName: String, multiDevice: Bool, preview: String) -> [String: Any] {
        let activityId = "relay.clip.\(deviceId)"
        let leadingText = multiDevice ? deviceName : "Clipboard"
        return [
            "id": activityId,
            "duration_seconds": 1.75,
            "leading": compactPair(id: "\(activityId)_lead", icon: "doc.on.clipboard", text: leadingText),
            "trailing": compactText(id: "\(activityId)_val", text: truncated(preview, limit: 24)),
        ]
    }

    /// Guided Live System Event for Finder "Capture Photo from Phone with Relay" workflow.
    public static func cameraCaptureActivity(
        deviceId: String,
        deviceName: String,
        session: RelayCaptureSession,
        cancelActionId: String?,
        revealActionId: String?,
        dismissActionId: String
    ) -> [String: Any] {
        let activityId = cameraCaptureActivityId(deviceId: deviceId, requestId: session.requestId)
        let folderName = URL(fileURLWithPath: session.destinationFolder).lastPathComponent

        let isFinished: Bool = switch session.state {
        case .completed, .cancelled, .failed: true
        case .openingCamera, .capturing, .uploading: false
        }

        let compactTrailing: [String: Any]
        let guidanceText: String
        switch session.state {
        case .openingCamera:
            compactTrailing = ["type": "badge", "id": "\(activityId)_state", "label": "Opening Camera", "tone": "accent"]
            guidanceText = "Opening camera on \(deviceName). Snap a photo to save into \"\(folderName)\"."
        case .capturing:
            compactTrailing = ["type": "badge", "id": "\(activityId)_state", "label": "Take Photo", "tone": "accent"]
            guidanceText = "Take a photo on \(deviceName) to save directly into \"\(folderName)\"."
        case .uploading:
            compactTrailing = ["type": "badge", "id": "\(activityId)_state", "label": "Uploading", "tone": "accent"]
            guidanceText = "Transferring captured photo to \"\(folderName)\"…"
        case .completed:
            compactTrailing = ["type": "badge", "id": "\(activityId)_state", "label": "Saved", "tone": "success"]
            let savedName = session.savedPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Photo"
            guidanceText = "Saved \(savedName) in \"\(folderName)\"."
        case .cancelled:
            compactTrailing = ["type": "badge", "id": "\(activityId)_state", "label": "Cancelled", "tone": "neutral"]
            guidanceText = "Remote photo capture was cancelled."
        case .failed:
            compactTrailing = ["type": "badge", "id": "\(activityId)_state", "label": "Failed", "tone": "destructive"]
            guidanceText = session.message ?? "Could not capture photo from \(deviceName)."
        }

        var detailChildren: [[String: Any]] = [
            ["type": "divider", "id": "\(activityId)_div", "style": "centered_partial"],
            ["type": "text", "id": "\(activityId)_guide", "content": guidanceText, "style": "secondary", "bold": false],
        ]

        var buttons: [[String: Any]] = []
        if !isFinished, let cancelActionId {
            buttons.append([
                "id": "\(activityId)_cancel",
                "title": "Cancel Capture",
                "icon": "xmark",
                "action_id": cancelActionId,
                "style": "plain",
            ])
        } else if session.state == .completed {
            if let revealActionId {
                buttons.append([
                    "id": "\(activityId)_reveal",
                    "title": "Reveal in Finder",
                    "icon": "folder",
                    "action_id": revealActionId,
                    "style": "prominent",
                ])
            }
            buttons.append([
                "id": "\(activityId)_dismiss",
                "title": "Dismiss",
                "icon": "xmark",
                "action_id": dismissActionId,
                "style": "plain",
            ])
        } else {
            buttons.append([
                "id": "\(activityId)_dismiss",
                "title": "Dismiss",
                "icon": "xmark",
                "action_id": dismissActionId,
                "style": "plain",
            ])
        }
        detailChildren.append([
            "type": "button_group",
            "id": "\(activityId)_actions",
            "buttons": buttons,
            "spacing": 8.0,
            "alignment": "leading",
        ])

        return [
            "id": activityId,
            "is_persistent": !isFinished,
            "duration_seconds": isFinished ? 5.0 : 86_400.0,
            "leading": compactPair(id: "\(activityId)_lead", icon: "camera.viewfinder", text: "Capture · \(deviceName)"),
            "trailing": compactTrailing,
            "expanded": verticalStack(id: "\(activityId)_exp", children: detailChildren),
        ]
    }
}
