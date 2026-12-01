import Foundation
import MacDroidCore
import NIOConcurrencyHelpers

/// Layer 3 LAN mutual-TLS 1.3 transport adapter wrapping `MultiDeviceMacDroidServer` + optional Bonjour.
public final class UnisonLanMtlsAdapter: MobileTransportAdapter {
    public let id: String
    public let kind: TransportKind = .lanMtlsV1

    private let identity: Identity
    private let router: any MultiDeviceServerRouter
    private let macName: String
    private let configuration: ServerConfiguration
    private let advertiseBonjour: Bool
    private let serviceType: String

    private let serverTaskBox = NIOLockedValueBox<Task<Void, Never>?>(nil)
    private let advertiserBox = NIOLockedValueBox<BonjourAdvertiser?>(nil)
    private let endpointBox = NIOLockedValueBox<TransportEndpointInfo?>(nil)

    public init(
        id: String = "lan-mtls-v1",
        identity: Identity,
        router: any MultiDeviceServerRouter,
        macName: String,
        configuration: ServerConfiguration = .init(),
        advertiseBonjour: Bool = true,
        serviceType: String = ProtocolInfo.serviceType
    ) {
        self.id = id
        self.identity = identity
        self.router = router
        self.macName = macName
        self.configuration = configuration
        self.advertiseBonjour = advertiseBonjour
        self.serviceType = serviceType
    }

    public func start() async throws -> TransportEndpointInfo {
        if let existing = endpointBox.withLockedValue({ $0 }) {
            return existing
        }

        let server = MultiDeviceMacDroidServer(
            identity: identity,
            router: router,
            macName: macName,
            configuration: configuration
        )

        let boundPort: Int = try await withCheckedThrowingContinuation { continuation in
            let resumed = NIOLockedValueBox(false)
            let task = Task {
                do {
                    try await server.run { port in
                        let shouldResume = resumed.withLockedValue { flag -> Bool in
                            guard !flag else { return false }
                            flag = true
                            return true
                        }
                        if shouldResume {
                            continuation.resume(returning: port)
                        }
                    }
                } catch {
                    let shouldResume = resumed.withLockedValue { flag -> Bool in
                        guard !flag else { return false }
                        flag = true
                        return true
                    }
                    if shouldResume {
                        continuation.resume(throwing: error)
                    }
                }
            }
            serverTaskBox.withLockedValue { $0 = task }
        }

        let fp = identity.fingerprint
        if advertiseBonjour, let port = UInt16(exactly: boundPort) {
            let advertiser = BonjourAdvertiser()
            try? advertiser.start(
                name: macName,
                port: port,
                txt: ["v": String(ProtocolInfo.version), "fp": String(fp.prefix(16))],
                serviceType: serviceType
            )
            advertiserBox.withLockedValue { $0 = advertiser }
        }

        let host = LocalAddress.primaryIPv4() ?? "127.0.0.1"
        let info = TransportEndpointInfo(
            kind: .lanMtlsV1,
            host: host,
            port: boundPort,
            serviceType: advertiseBonjour ? serviceType : nil,
            fingerprint: fp
        )
        endpointBox.withLockedValue { $0 = info }
        return info
    }

    public func stop() async {
        let advertiser = advertiserBox.withLockedValue { current -> BonjourAdvertiser? in
            let prev = current
            current = nil
            return prev
        }
        advertiser?.stop()

        let task = serverTaskBox.withLockedValue { current -> Task<Void, Never>? in
            let prev = current
            current = nil
            return prev
        }
        task?.cancel()
        await task?.value
        endpointBox.withLockedValue { $0 = nil }
    }

    public func disconnect(deviceId: String) async {
        // Disconnection of individual sessions is handled by `DeviceEntity.disconnect()`.
    }

    public func makePairingInvite(code: String, hostOverride: String? = nil) -> PairingInvite? {
        guard let info = endpointBox.withLockedValue({ $0 }) else { return nil }
        return PairingInvite(
            host: hostOverride ?? info.host,
            port: info.port,
            fingerprint: info.fingerprint,
            code: code,
            name: macName
        )
    }
}
