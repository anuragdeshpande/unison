import Foundation
import HTTPTypes
import HummingbirdTesting
import Logging
import NIOCore
import NIOSSL
import Testing
import WSClient
@testable import MacDroidCore
@testable import RelayCore

@Suite struct MultiDeviceServerTests {
    private func clientTLS(for identity: Identity) throws -> TLSConfiguration {
        var tls = TLSConfiguration.makeClientConfiguration()
        tls.certificateVerification = .none
        tls.minimumTLSVersion = .tlsv13
        tls.certificateChain = [.certificate(try identity.nioCertificate())]
        tls.privateKey = .privateKey(try identity.nioPrivateKey())
        return tls
    }

    @Test func realMtlsServerPairsAndServesTwoConcurrentPhonesWithTransferIsolation() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "relay-server-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let macIdentity = try Identity.generate(commonName: "Relay Mac")
        let phoneA = try Identity.generate(commonName: "Phone A")
        let phoneB = try Identity.generate(commonName: "Phone B")

        let engine = RelayEngine(
            store: InMemoryDeviceStore(),
            macName: "Relay Mac",
            appVersion: "1.0.0",
            stateRoot: root
        )
        let lanAdapter = UnisonLanMtlsAdapter(
            identity: macIdentity,
            router: engine.registry,
            macName: "Relay Mac",
            configuration: ServerConfiguration(host: "127.0.0.1", port: 0),
            advertiseBonjour: false
        )
        await engine.addAdapter(lanAdapter)
        let endpoints = try await engine.start()
        let port = try #require(endpoints.first?.port)
        #expect(port > 0)

        // Pair Phone A
        let wA = await engine.registry.openPairingWindow()
        let httpA = TestClient(
            host: "localhost",
            port: port,
            configuration: .init(tlsConfiguration: try clientTLS(for: phoneA), serverName: "localhost")
        )
        httpA.connect()
        let pairResA = try await httpA.post(
            "/v1/pair",
            headers: [.contentType: "application/json"],
            body: ByteBuffer(string: #"{"code":"\#(wA.code)","deviceName":"Phone A","model":"Nothing Phone (3)"}"#)
        )
        #expect(pairResA.status == .ok)
        #expect(lanAdapter.makePairingInvite(code: wA.code)?.uri.hasPrefix("macdroid://pair?") == true)

        // Pair Phone B without displacing Phone A
        let wB = await engine.registry.openPairingWindow()
        let httpB = TestClient(
            host: "localhost",
            port: port,
            configuration: .init(tlsConfiguration: try clientTLS(for: phoneB), serverName: "localhost")
        )
        httpB.connect()
        let pairResB = try await httpB.post(
            "/v1/pair",
            headers: [.contentType: "application/json"],
            body: ByteBuffer(string: #"{"code":"\#(wB.code)","deviceName":"Phone B","model":"iPhone 17"}"#)
        )
        #expect(pairResB.status == .ok)

        #expect(try await httpA.get("/v1/info").status == .ok)
        #expect(try await httpB.get("/v1/info").status == .ok)

        // Queue an outgoing file on Phone A and verify Phone B cannot probe it (404 isolation)
        let recordA = try #require(await engine.registry.device(forFingerprint: phoneA.fingerprint))
        let recordB = try #require(await engine.registry.device(forFingerprint: phoneB.fingerprint))
        let payloadURL = root.appending(path: "secret.txt")
        try Data("device-a-only".utf8).write(to: payloadURL)

        let queued = try await engine.execute(.sendFiles(target: .device(recordA.id), paths: [payloadURL.path()]))
        guard case .queuedTransfers(let dict) = queued,
              let transferIdA = dict[recordA.id]?.first else {
            Issue.record("Expected queued transfer id")
            return
        }
        #expect(!transferIdA.isEmpty)

        // Connect both WebSockets concurrently and verify both appear connected simultaneously
        // plus transfer route isolation once Phone A's queued transfer transitions to .offered.
        let tlsA = try clientTLS(for: phoneA)
        let tlsB = try clientTLS(for: phoneB)

        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await WebSocketClient.connect(
                    url: "wss://localhost:\(port)/v1/ws",
                    tlsConfiguration: tlsA,
                    logger: Logger(label: "test-a")
                ) { inbound, outbound, _ in
                    var iter = inbound.messages(maxSize: 1 << 20).makeAsyncIterator()
                    _ = try await iter.next()
                    try await outbound.write(.text(MessageCodec.encode(.hello(Hello(app: "1.0", device: "Phone A", features: ProtocolInfo.features)))))
                    try await outbound.write(.text(MessageCodec.encode(.deviceStatus(DeviceStatus(battery: 91, charging: true)))))
                    // Wait for transfer.offer so the file enters .offered phase
                    while case .text(let msgText)? = try await iter.next() {
                        if case .transferOffer = try MessageCodec.decode(msgText) { break }
                    }
                    let probeA = TestClient(host: "localhost", port: port, configuration: .init(tlsConfiguration: tlsA, serverName: "localhost"))
                    probeA.connect()
                    let probeB = TestClient(host: "localhost", port: port, configuration: .init(tlsConfiguration: tlsB, serverName: "localhost"))
                    probeB.connect()
                    #expect(try await probeA.get("/v1/files/\(transferIdA)").status == .ok)
                    #expect(try await probeB.get("/v1/files/\(transferIdA)").status == .notFound)
                    try await probeA.shutdown()
                    try await probeB.shutdown()
                    try await Task.sleep(for: .milliseconds(150))
                    try await outbound.close(.normalClosure, reason: nil)
                }
            }
            group.addTask {
                try await WebSocketClient.connect(
                    url: "wss://localhost:\(port)/v1/ws",
                    tlsConfiguration: tlsB,
                    logger: Logger(label: "test-b")
                ) { inbound, outbound, _ in
                    var iter = inbound.messages(maxSize: 1 << 20).makeAsyncIterator()
                    _ = try await iter.next()
                    try await outbound.write(.text(MessageCodec.encode(.hello(Hello(app: "1.0", device: "Phone B", features: [Feature.files])))))
                    try await outbound.write(.text(MessageCodec.encode(.deviceStatus(DeviceStatus(battery: 37, charging: false)))))
                    try await Task.sleep(for: .milliseconds(150))
                    // Check snapshots mid-overlap while both sockets are alive!
                    let snaps = await engine.currentSnapshots()
                    let sA = snaps.first { $0.id == recordA.id }
                    let sB = snaps.first { $0.id == recordB.id }
                    #expect(sA?.connected == true && sA?.battery == 91)
                    #expect(sB?.connected == true && sB?.battery == 37)
                    try await outbound.close(.normalClosure, reason: nil)
                }
            }
            try await group.waitForAll()
        }

        // Forgetting Phone A revokes Phone A's access while Phone B remains trusted
        _ = try await engine.execute(.forgetDevice(deviceId: recordA.id))
        #expect(try await httpA.get("/v1/info").status == .forbidden)
        #expect(try await httpB.get("/v1/info").status == .ok)

        try await httpA.shutdown()
        try await httpB.shutdown()
        await engine.stop()
    }
}
