import Foundation

/// Wire-compatible permission declaration matching Archipelago `ExtensionPermissionDeclaration`.
public struct RelayPermissionDeclaration: Equatable, Sendable {
    public let name: String
    public let title: String
    public let kind: String
    public let justification: String
    public let systemPermission: String?

    public init(
        name: String,
        title: String,
        kind: String = "host_delegated",
        justification: String,
        systemPermission: String? = nil
    ) {
        self.name = name
        self.title = title
        self.kind = kind
        self.justification = justification
        self.systemPermission = systemPermission
    }

    public func toDictionary() -> [String: Any] {
        var dict: [String: Any] = [
            "name": name,
            "title": title,
            "kind": kind,
            "justification": justification,
        ]
        if let systemPermission {
            dict["system_permission"] = systemPermission
        }
        return dict
    }
}

/// Wire-compatible credits & upstream attribution metadata sent on handshake.
public struct RelayCreditsMetadata: Equatable, Sendable {
    public let basedOnName: String
    public let basedOnRepositoryURL: String
    public let basedOnAuthor: String
    public let basedOnLicense: String
    public let basedOnNotes: String
    public let attributions: [[String: String]]

    public func toDictionary() -> [String: Any] {
        [
            "based_on": [
                "name": basedOnName,
                "repository_url": basedOnRepositoryURL,
                "author": basedOnAuthor,
                "license": basedOnLicense,
                "notes": basedOnNotes,
            ],
            "attributions": attributions,
        ]
    }
}

/// Canonical handshake metadata advertised by `com.archipelago.relay`.
public enum RelayExtensionMetadata {
    public static let extensionId = "com.archipelago.relay"
    public static let displayName = "Relay"
    public static let iconName = "iphone.and.arrow.left.and.arrow.right"
    public static let supportedSurfaces = ["settings-pane", "live-activity", "dock-widget"]

    public static let permissions: [RelayPermissionDeclaration] = [
        RelayPermissionDeclaration(
            name: "local_network",
            title: "Local Network",
            kind: "direct_system",
            justification: "Discover and communicate with paired phones over your local Wi-Fi network using mutual TLS.",
            systemPermission: "local_network"
        ),
        RelayPermissionDeclaration(
            name: "notifications",
            title: "Notifications",
            kind: "direct_system",
            justification: "Mirror incoming phone notifications, calls, and file transfer updates into Archipelago surfaces.",
            systemPermission: "notifications"
        ),
    ]

    public static let credits = RelayCreditsMetadata(
        basedOnName: "Unison",
        basedOnRepositoryURL: "https://github.com/Venu005/unison",
        basedOnAuthor: "Venu005",
        basedOnLicense: "MIT",
        basedOnNotes: "Relay is an AGPL-3.0-or-later ground-up multi-device refactor of Unison (MacDroid), preserving upstream MIT copyright notices.",
        attributions: [
            [
                "id": "relay-upstream-unison",
                "title": "Unison (MacDroid)",
                "author": "Venu005",
                "license": "MIT",
                "url": "https://github.com/Venu005/unison",
                "summary": "Original macOS–Android LAN mTLS companion app and wire protocol refactored cleanly into Relay.",
                "icon_name": "iphone.and.arrow.left.and.arrow.right",
            ],
            [
                "id": "relay-dep-hummingbird",
                "title": "Hummingbird 2",
                "author": "Hummingbird Project",
                "license": "Apache-2.0",
                "url": "https://github.com/hummingbird-project/hummingbird",
                "summary": "HTTP/WebSocket server runtime powering Relay's LAN transport and loopback control API.",
                "icon_name": "server.rack",
            ],
            [
                "id": "relay-dep-swiftnio",
                "title": "SwiftNIO & SwiftNIO SSL",
                "author": "Apple Inc.",
                "license": "Apache-2.0",
                "url": "https://github.com/apple/swift-nio",
                "summary": "Event-driven network I/O and mutual-TLS 1.3 transport security.",
                "icon_name": "lock.shield",
            ],
            [
                "id": "relay-dep-swiftcrypto",
                "title": "Swift Crypto & Certificates",
                "author": "Apple Inc.",
                "license": "Apache-2.0",
                "url": "https://github.com/apple/swift-crypto",
                "summary": "X.509 certificate generation and SHA-256 fingerprint pinning.",
                "icon_name": "key.fill",
            ],
            [
                "id": "relay-dep-mockup-frames",
                "title": "jamesjingyi/mockup-device-frames",
                "author": "jamesjingyi",
                "license": "Open Source",
                "url": "https://github.com/jamesjingyi/mockup-device-frames",
                "summary": "Modern high-resolution Pixel, iPhone, Duo, and tablet external device mockup frames used in Relay's Dock Widget.",
                "icon_name": "iphone",
            ],
        ]
    )
}

/// Errors thrown while decoding 4-byte big-endian length-prefixed JSON IPC frames.
public enum RelayIPCError: Error, Equatable, Sendable, LocalizedError {
    case truncatedLengthHeader
    case truncatedPayload(expected: Int, actual: Int)
    case invalidJSONObject

    public var errorDescription: String? {
        switch self {
        case .truncatedLengthHeader:
            return "Truncated 4-byte IPC frame length header."
        case .truncatedPayload(let expected, let actual):
            return "Truncated IPC frame payload (expected \(expected) bytes, got \(actual))."
        case .invalidJSONObject:
            return "IPC frame body is not a valid JSON object."
        }
    }
}

/// Decoded inbound IPC frame received from `ExtensionHostManager`.
public struct RelayIPCFrame: Equatable, Sendable {
    public let kind: String
    public let requestID: String?
    public let method: String?
    public let nonce: String?
    public let payloadData: Data?

    public init(
        kind: String,
        requestID: String? = nil,
        method: String? = nil,
        nonce: String? = nil,
        payloadData: Data? = nil
    ) {
        self.kind = kind
        self.requestID = requestID
        self.method = method
        self.nonce = nonce
        self.payloadData = payloadData
    }

    public func payloadDictionary() -> [String: Any]? {
        guard let payloadData else { return nil }
        return (try? JSONSerialization.jsonObject(with: payloadData)) as? [String: Any]
    }

    public func payloadString() -> String? {
        payloadData.flatMap { String(data: $0, encoding: .utf8) }
    }
}

/// Pure wire framing helpers for Archipelago's 4-byte big-endian length-prefixed JSON IPC.
public enum RelayIPCFraming {
    public static func encodeFrame(_ body: Data) -> Data {
        var length = UInt32(body.count).bigEndian
        var frame = Data(bytes: &length, count: 4)
        frame.append(body)
        return frame
    }

    public static func parseFrameBody(_ bodyData: Data) throws -> RelayIPCFrame {
        guard let json = try JSONSerialization.jsonObject(with: bodyData) as? [String: Any] else {
            throw RelayIPCError.invalidJSONObject
        }

        let kind = json["kind"] as? String ?? ""
        let requestID = (json["requestID"] as? String) ?? (json["request_id"] as? String)
        let method = json["method"] as? String
        let nonce = json["nonce"] as? String
        let rawPayload = json["payload"]

        let payloadData: Data?
        if let str = rawPayload as? String {
            payloadData = Data(base64Encoded: str) ?? str.data(using: .utf8)
        } else if let obj = rawPayload as? [String: Any] {
            payloadData = try? JSONSerialization.data(withJSONObject: obj)
        } else if let arr = rawPayload as? [Any] {
            payloadData = try? JSONSerialization.data(withJSONObject: arr)
        } else {
            payloadData = nil
        }

        return RelayIPCFrame(
            kind: kind,
            requestID: requestID,
            method: method,
            nonce: nonce,
            payloadData: payloadData
        )
    }

    public static func readFrame(from handle: FileHandle = .standardInput) throws -> RelayIPCFrame? {
        let lengthData = try handle.read(upToCount: 4) ?? Data()
        if lengthData.isEmpty {
            return nil
        }
        guard lengthData.count == 4 else {
            throw RelayIPCError.truncatedLengthHeader
        }
        let length = Int(lengthData.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian })
        let bodyData = try handle.read(upToCount: length) ?? Data()
        guard bodyData.count == length else {
            throw RelayIPCError.truncatedPayload(expected: length, actual: bodyData.count)
        }
        return try parseFrameBody(bodyData)
    }
}

/// Thread-safe writer emitting Archipelago length-prefixed JSON frames.
public final class RelayIPCWriter: @unchecked Sendable {
    private let writeBytes: @Sendable (Data) -> Void
    private let lock = NSLock()

    public init(handle: FileHandle = .standardOutput) {
        self.writeBytes = { data in
            try? handle.write(contentsOf: data)
        }
    }

    public init(writeHandler: @escaping @Sendable (Data) -> Void) {
        self.writeBytes = writeHandler
    }

    public func writeFrameData(_ bodyData: Data) {
        let frame = RelayIPCFraming.encodeFrame(bodyData)
        lock.lock()
        defer { lock.unlock() }
        writeBytes(frame)
    }

    public func writeJSONObject(_ object: Any) throws {
        let data = try JSONSerialization.data(withJSONObject: object)
        writeFrameData(data)
    }

    public func sendHandshake() throws {
        let payload: [String: Any] = [
            "name": RelayExtensionMetadata.displayName,
            "icon": RelayExtensionMetadata.iconName,
            "surfaces": RelayExtensionMetadata.supportedSurfaces,
            "permissions": RelayExtensionMetadata.permissions.map { $0.toDictionary() },
            "credits": RelayExtensionMetadata.credits.toDictionary(),
        ]
        try writeJSONObject([
            "kind": "handshake",
            "method": "register_extension",
            "payload": payload,
        ])
    }

    public func sendHeartbeatAck(nonce: String?) throws {
        var envelope: [String: Any] = ["kind": "heartbeatAck"]
        if let nonce {
            envelope["nonce"] = nonce
        }
        try writeJSONObject(envelope)
    }

    public func sendEvent(method: String, payload: Any) throws {
        try writeJSONObject([
            "kind": "event",
            "method": method,
            "payload": payload,
        ])
    }

    public func sendResponse(requestID: String, payload: Data, nonce: String? = nil) throws {
        var envelope: [String: Any] = [
            "kind": "response",
            "requestID": requestID,
            "payload": payload.base64EncodedString(),
        ]
        if let nonce {
            envelope["nonce"] = nonce
        }
        try writeJSONObject(envelope)
    }

    public func sendError(requestID: String?, message: String, nonce: String? = nil) throws {
        var envelope: [String: Any] = [
            "kind": "error",
            "error": message,
        ]
        if let requestID {
            envelope["requestID"] = requestID
        }
        if let nonce {
            envelope["nonce"] = nonce
        }
        try writeJSONObject(envelope)
    }
}
