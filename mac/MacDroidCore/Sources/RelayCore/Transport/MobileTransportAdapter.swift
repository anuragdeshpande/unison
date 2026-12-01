import Foundation

/// Transport protocol family used to communicate with a paired mobile device.
public enum TransportKind: String, Codable, Equatable, Hashable, Sendable {
    case lanMtlsV1 = "lan_mtls_v1"
    case iosCompanion = "ios_companion"
    case usb
    case simulated
}

/// Active endpoint descriptor returned when a `MobileTransportAdapter` starts.
public struct TransportEndpointInfo: Codable, Equatable, Sendable {
    public let kind: TransportKind
    public let host: String
    public let port: Int
    public let serviceType: String?
    public let fingerprint: String

    public init(
        kind: TransportKind,
        host: String,
        port: Int,
        serviceType: String? = nil,
        fingerprint: String
    ) {
        self.kind = kind
        self.host = host
        self.port = port
        self.serviceType = serviceType
        self.fingerprint = fingerprint
    }
}

/// Pluggable Layer 3 transport contract decoupling wire protocols from `DeviceEntity` & `RelayEngine`.
public protocol MobileTransportAdapter: Sendable {
    var id: String { get }
    var kind: TransportKind { get }

    func start() async throws -> TransportEndpointInfo
    func stop() async
    func disconnect(deviceId: String) async
}
