import Foundation
import MacDroidCore
import RelayCore

/// Semantic action target encoded behind opaque Live Activity button/form tokens.
public enum RelayLiveActivityAction: Equatable, Sendable {
    case replyNotification(deviceId: String, key: String, activityId: String)
    case triggerNotificationAction(deviceId: String, key: String, actionIndex: Int, activityId: String)
    case muteNotificationApp(deviceId: String, packageName: String, activityId: String)
    case dismissNotification(deviceId: String, key: String, activityId: String)
    case callAction(deviceId: String, callId: String, action: CallActionKind)
    case cancelTransfer(deviceId: String, transferId: String, activityId: String)
    case openFile(url: URL, activityId: String)
    case revealFile(url: URL, activityId: String)
    case stopRing(deviceId: String, activityId: String)
    case cancelCameraCapture(deviceId: String, requestId: String, activityId: String)
    case dismissActivity(activityId: String)
}

/// Token descriptor map passed into `RelayLiveActivityBuilder`.
public struct RelayNotificationActionTokens: Sendable {
    public let replyActionId: String?
    public let appButtonActionIds: [String]
    public let muteActionId: String
    public let dismissActionId: String

    public init(
        replyActionId: String?,
        appButtonActionIds: [String],
        muteActionId: String,
        dismissActionId: String
    ) {
        self.replyActionId = replyActionId
        self.appButtonActionIds = appButtonActionIds
        self.muteActionId = muteActionId
        self.dismissActionId = dismissActionId
    }
}

/// Pure builder converting Relay device events into Archipelago `set_live_activity` SDUI payloads
/// conforming strictly to AGENTS.md Surface Visual Design Rules.
public enum RelayLiveActivityBuilder {
    public static func notificationActivityId(deviceId: String, key: String) -> String {
        let digest = Data(key.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "relay.notif.\(deviceId).\(digest)"
    }

    public static func callActivityId(deviceId: String, callId: String) -> String {
        "relay.call.\(deviceId).\(callId)"
    }

    public static func transferActivityId(deviceId: String, transferId: String) -> String {
        "relay.transfer.\(deviceId).\(transferId)"
    }

    public static func ringActivityId(deviceId: String) -> String {
        "relay.ring.\(deviceId)"
    }

    public static func cameraCaptureActivityId(deviceId: String, requestId: String) -> String {
        "relay.camera.\(deviceId).\(requestId)"
    }

    public static func notificationActivity(
        deviceId: String,
        deviceName: String,
        multiDevice: Bool,
        posted: NotificationPosted,
        tokens: RelayNotificationActionTokens,
        previewMode: NotificationPreviewMode = .partial,
        replySendKey: NotificationReplySendKey = .returnKey,
        showAppSourceInViaText: Bool = true,
        appIconPath: String? = nil,
        senderAvatarPath: String? = nil
    ) -> [String: Any] {
        let activityId = notificationActivityId(deviceId: deviceId, key: posted.key)
        let compactApp = multiDevice ? "\(posted.appName) · \(deviceName)" : posted.appName
        let titlePreview = truncated(posted.title.isEmpty ? posted.text : posted.title, limit: 34)

        var detailChildren: [[String: Any]] = [
            ["type": "divider", "id": "\(activityId)_div", "style": "centered_partial"],
        ]
        if let senderAvatarPath, !senderAvatarPath.isEmpty {
            detailChildren.append([
                "type": "image",
                "id": "\(activityId)_sender_avatar",
                "source": ["kind": "file", "url": senderAvatarPath, "name": "person.crop.circle.fill"],
                "width": 36.0,
                "height": 36.0,
                "corner_radius": 18.0,
            ])
        }
        if !deviceName.isEmpty {
            detailChildren.append([
                "type": "text",
                "id": "\(activityId)_device",
                "content": deviceName,
                "style": "caption",
                "bold": false,
            ])
        }
        if !posted.title.isEmpty {
            let headlineTitle: String
            if showAppSourceInViaText,
               !posted.appName.isEmpty,
               !posted.title.localizedCaseInsensitiveContains("via \(posted.appName)") {
                headlineTitle = "\(posted.title) via \(posted.appName)"
            } else {
                headlineTitle = posted.title
            }
            detailChildren.append([
                "type": "text",
                "id": "\(activityId)_title",
                "content": headlineTitle,
                "style": "headline",
                "bold": true,
            ])
        }
        if !posted.text.isEmpty {
            detailChildren.append([
                "type": "text",
                "id": "\(activityId)_body",
                "content": posted.text,
                "style": "secondary",
                "bold": false,
            ])
        }
        if posted.canReply, let replyId = tokens.replyActionId {
            detailChildren.append([
                "type": "form",
                "id": replyId,
                "submit_action_id": replyId,
                "submit_button_title": "Reply",
                "submit_shortcut": replySendKey.rawValue,
                "fields": [[
                    "type": "textField",
                    "id": "reply_text",
                    "label": "Reply",
                    "placeholder": "Reply on \(posted.appName)…",
                    "is_secure": false,
                    "is_required": true,
                ]],
            ])
        }

        var buttons: [[String: Any]] = []
        for (idx, action) in posted.actions.prefix(3).enumerated() {
            guard idx < tokens.appButtonActionIds.count else { break }
            buttons.append([
                "id": "\(activityId)_act_\(idx)",
                "title": action.title,
                "action_id": tokens.appButtonActionIds[idx],
                "style": idx == 0 ? "prominent" : "secondary",
            ])
        }
        buttons.append([
            "id": "\(activityId)_mute",
            "title": "Mute",
            "icon": "bell.slash",
            "action_id": tokens.muteActionId,
            "style": "secondary",
        ])
        buttons.append([
            "id": "\(activityId)_dismiss",
            "title": "Dismiss",
            "icon": "xmark",
            "action_id": tokens.dismissActionId,
            "style": "plain",
        ])
        detailChildren.append([
            "type": "button_group",
            "id": "\(activityId)_buttons",
            "buttons": buttons,
            "spacing": 8.0,
            "alignment": "leading",
        ])

        let durationSeconds: TimeInterval = {
            switch previewMode {
            case .minimal: return 4.0
            case .partial: return 5.5
            case .full: return 7.0
            }
        }()

        return [
            "id": activityId,
            "presentation_mode": previewMode.rawValue,
            "duration_seconds": durationSeconds,
            "leading": compactPair(
                id: "\(activityId)_lead",
                icon: "bell.badge.fill",
                iconFilePath: appIconPath,
                text: compactApp
            ),
            "trailing": compactText(id: "\(activityId)_trail", text: titlePreview),
            "expanded": verticalStack(id: "\(activityId)_exp", children: detailChildren),
        ]
    }

    public static func callActivity(
        deviceId: String,
        deviceName: String,
        multiDevice: Bool,
        call: CallInfo,
        answerActionId: String,
        declineActionId: String,
        hangUpActionId: String,
        showAppSourceInViaText: Bool = true,
        avatarFilePath: String? = nil
    ) -> [String: Any] {
        let activityId = callActivityId(deviceId: deviceId, callId: call.callId)
        let caller = [call.name, call.number].compactMap { $0 }.first(where: { !$0.isEmpty }) ?? "Unknown Caller"
        let callerHeadline: String
        if showAppSourceInViaText,
           let appName = call.appName,
           !appName.isEmpty,
           !caller.localizedCaseInsensitiveContains("via \(appName)") {
            callerHeadline = "\(caller) via \(appName)"
        } else {
            callerHeadline = caller
        }
        let leadingLabel = multiDevice ? "\(caller) · \(deviceName)" : caller
        let isRinging = call.phase == .ringing
        let leadIcon = isRinging ? "phone.arrow.down.left.fill" : "phone.fill"

        var detailChildren: [[String: Any]] = [
            ["type": "divider", "id": "\(activityId)_div", "style": "centered_partial"],
        ]
        if let avatarFilePath, !avatarFilePath.isEmpty {
            detailChildren.append([
                "type": "image",
                "id": "\(activityId)_avatar",
                "source": ["kind": "file", "url": avatarFilePath, "name": "person.crop.circle.fill"],
                "width": 56.0,
                "height": 56.0,
                "corner_radius": 28.0,
            ])
        }
        detailChildren.append([
            "type": "text",
            "id": "\(activityId)_caller",
            "content": callerHeadline,
            "style": "headline",
            "bold": true,
        ])
        var subtitleParts: [String] = [isRinging ? "Incoming Call" : "Active Call"]
        if let num = call.number, !num.isEmpty, num != caller {
            subtitleParts.append(num)
        }
        if !deviceName.isEmpty {
            subtitleParts.append(deviceName)
        }
        detailChildren.append([
            "type": "text",
            "id": "\(activityId)_meta",
            "content": subtitleParts.joined(separator: " · "),
            "style": "secondary",
            "bold": false,
        ])

        let actionButtons: [[String: Any]] = isRinging
            ? [
                [
                    "id": "\(activityId)_answer",
                    "title": "Answer",
                    "icon": "phone.fill",
                    "action_id": answerActionId,
                    "style": "prominent",
                ],
                [
                    "id": "\(activityId)_decline",
                    "title": "Decline",
                    "icon": "phone.down.fill",
                    "action_id": declineActionId,
                    "style": "destructive",
                ],
            ]
            : [[
                "id": "\(activityId)_hangup",
                "title": "Hang Up",
                "icon": "phone.down.fill",
                "action_id": hangUpActionId,
                "style": "destructive",
            ]]

        detailChildren.append([
            "type": "button_group",
            "id": "\(activityId)_buttons",
            "buttons": actionButtons,
            "spacing": 8.0,
            "alignment": "leading",
        ])

        let trailingNode: [String: Any] = isRinging
            ? [
                "type": "badge",
                "id": "\(activityId)_state",
                "label": "Ringing",
                "icon": "waveform",
                "tone": "success",
            ]
            : [
                "type": "badge",
                "id": "\(activityId)_state",
                "label": "Active",
                "icon": "phone.connection",
                "tone": "accent",
            ]

        return [
            "id": activityId,
            "presentation_mode": "partial",
            "is_persistent": true,
            "duration_seconds": 86_400.0,
            "leading": compactPair(
                id: "\(activityId)_lead",
                icon: leadIcon,
                iconFilePath: avatarFilePath,
                text: truncated(leadingLabel, limit: 28)
            ),
            "trailing": trailingNode,
            "expanded": verticalStack(id: "\(activityId)_exp", children: detailChildren),
        ]
    }

    static func compactPair(id: String, icon: String, iconFilePath: String? = nil, text: String) -> [String: Any] {
        let imageSource: [String: Any]
        var imageNode: [String: Any] = ["type": "image", "id": "\(id)_icon"]
        if let iconFilePath, !iconFilePath.isEmpty {
            imageSource = ["kind": "file", "url": iconFilePath, "name": icon]
            imageNode["width"] = 18.0
            imageNode["height"] = 18.0
            imageNode["corner_radius"] = 4.0
        } else {
            imageSource = ["kind": "system_symbol", "name": icon]
        }
        imageNode["source"] = imageSource

        return [
            "type": "container",
            "id": id,
            "axis": "horizontal",
            "alignment": "center",
            "spacing": 4.0,
            "children": [
                imageNode,
                compactText(id: "\(id)_txt", text: text),
            ],
        ]
    }

    static func compactText(id: String, text: String) -> [String: Any] {
        ["type": "text", "id": id, "content": text, "style": "body", "bold": true]
    }

    static func verticalStack(id: String, children: [[String: Any]]) -> [String: Any] {
        [
            "type": "container",
            "id": id,
            "axis": "vertical",
            "alignment": "leading",
            "spacing": 8.0,
            "children": children,
        ]
    }

    static func truncated(_ text: String, limit: Int) -> String {
        let singleLine = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard singleLine.count > limit else { return singleLine }
        return String(singleLine.prefix(max(1, limit - 1))) + "…"
    }
}
