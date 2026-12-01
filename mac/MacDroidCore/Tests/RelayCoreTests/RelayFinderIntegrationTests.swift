import Crypto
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

@Suite struct RelayFinderIntegrationTests {
    private func clientTLS(for identity: Identity) throws -> TLSConfiguration {
        var tls = TLSConfiguration.makeClientConfiguration()
        tls.certificateVerification = .none
        tls.minimumTLSVersion = .tlsv13
        tls.certificateChain = [.certificate(try identity.nioCertificate())]
        tls.privateKey = .privateKey(try identity.nioPrivateKey())
        return tls
    }

    @Test func finderQuickActionInstallsValidWorkflowAndUninstallsCleanly() throws {
        let servicesDir = FileManager.default.temporaryDirectory
            .appending(path: "relay-finder-svc-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: servicesDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: servicesDir) }

        #expect(!RelayFinderQuickActionInstaller.isInstalled(in: servicesDir))

        let wfURL = try RelayFinderQuickActionInstaller.install(
            relayBinaryPath: "/opt/homebrew/bin/relay",
            servicesDirectory: servicesDir,
            stateDirectory: servicesDir.appending(path: "State", directoryHint: .isDirectory)
        )
        #expect(RelayFinderQuickActionInstaller.isInstalled(in: servicesDir))

        let infoData = try Data(contentsOf: wfURL.appending(path: "Contents/Info.plist"))
        let infoPlist = try #require(
            try PropertyListSerialization.propertyList(from: infoData, format: nil) as? [String: Any]
        )
        let services = try #require(infoPlist["NSServices"] as? [[String: Any]])
        #expect((services.first?["NSMenuItem"] as? [String: String])?["default"] == RelayFinderQuickActionInstaller.menuTitle)
        #expect((services.first?["NSRequiredContext"] as? [String: String])?["NSApplicationIdentifier"] == "com.apple.finder")

        let wflowData = try Data(contentsOf: wfURL.appending(path: "Contents/document.wflow"))
        let wflowText = String(decoding: wflowData, as: UTF8.self)
        #expect(wflowText.contains("'/opt/homebrew/bin/relay' finder send"))

        try RelayFinderQuickActionInstaller.uninstall(servicesDirectory: servicesDir)
        #expect(!RelayFinderQuickActionInstaller.isInstalled(in: servicesDir))
    }

    @Test func finderSelectionExpandsFoldersSkipsDSStoreAndDisambiguatesClashes() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "relay-finder-sel-\(UUID().uuidString)", directoryHint: .isDirectory)
        let subA = root.appending(path: "FolderA", directoryHint: .isDirectory)
        let subB = root.appending(path: "FolderB", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: subA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: subB, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let file1 = subA.appending(path: "notes.txt")
        let file2 = subB.appending(path: "notes.txt")
        let dsStore = subA.appending(path: ".DS_Store")
        let appleDouble = subB.appending(path: "._notes.txt")
        try Data("alpha".utf8).write(to: file1)
        try Data("bravo".utf8).write(to: file2)
        try Data("junk".utf8).write(to: dsStore)
        try Data("junk".utf8).write(to: appleDouble)

        // Include duplicate path & folders -> expects 2 clean files with disambiguated names
        let report = try RelayFinderSelection.prepare(paths: [
            root.path(percentEncoded: false),
            file1.path(percentEncoded: false),
        ])

        #expect(report.files.count == 2)
        #expect(report.totalBytes == 10)
        #expect(Set(report.files.map(\.transferName)) == ["notes.txt", "notes (2).txt"])
        #expect(report.skippedPaths.contains(where: { $0.hasSuffix(".DS_Store") }))
        #expect(report.skippedPaths.contains(where: { $0.hasSuffix("._notes.txt") }))

        let expectedSHA = SHA256.hash(data: Data("alpha".utf8)).map { String(format: "%02x", $0) }.joined()
        #expect(report.files.first(where: { $0.transferName == "notes.txt" })?.sha256Hex == expectedSHA)
    }

    @Test func finderSendPipelineDeliversFilesToMultipleMtlsPhonesWithSHA256Verification() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "relay-finder-mtls-\(UUID().uuidString)", directoryHint: .isDirectory)
        let selectionDir = root.appending(path: "Selection", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: selectionDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let macIdentity = try Identity.generate(commonName: "Finder Mac")
        let phoneA = try Identity.generate(commonName: "Pixel 9")
        let phoneB = try Identity.generate(commonName: "Galaxy S25")

        let engine = RelayEngine(store: InMemoryDeviceStore(), macName: "Finder Mac", appVersion: "1.0.0", stateRoot: root)
        let lanAdapter = UnisonLanMtlsAdapter(
            identity: macIdentity,
            router: engine.registry,
            macName: "Finder Mac",
            configuration: ServerConfiguration(host: "127.0.0.1", port: 0),
            advertiseBonjour: false
        )
        await engine.addAdapter(lanAdapter)
        let endpoints = try await engine.start()
        let port = try #require(endpoints.first?.port)

        let controlServer = RelayControlServer(engine: engine, stateDirectory: root)
        let controlEndpoint = try await controlServer.start()
        let client = RelayControlClient(endpoint: controlEndpoint)

        // Pair both mTLS phones
        for (id, name, model) in [(phoneA, "Pixel 9", "Pixel 9"), (phoneB, "Galaxy S25", "SM-S931")] {
            let win = await engine.registry.openPairingWindow()
            let http = TestClient(host: "localhost", port: port, configuration: .init(tlsConfiguration: try clientTLS(for: id), serverName: "localhost"))
            http.connect()
            let res = try await http.post("/v1/pair", headers: [.contentType: "application/json"], body: ByteBuffer(string: #"{"code":"\#(win.code)","deviceName":"\#(name)","model":"\#(model)"}"#))
            #expect(res.status == .ok)
        }

        // Create Finder folder selection
        let docURL = selectionDir.appending(path: "Contract.pdf")
        let docBytes = Data("Relay multi-phone Finder PDF payload 2026".utf8)
        try docBytes.write(to: docURL)
        let expectedHash = SHA256.hash(data: docBytes).map { String(format: "%02x", $0) }.joined()

        let parsedOp = try RelayCLIParser.parse([
            "--state-dir", root.path(percentEncoded: false),
            "--all",
            "finder", "send",
            selectionDir.path(percentEncoded: false),
        ])
        guard case .finderSend(let target, let rawPaths, _, _) = parsedOp else {
            Issue.record("Expected finderSend operation")
            return
        }
        let report = try RelayFinderSelection.prepare(paths: rawPaths)
        let sendResp = try await client.execute(.sendFiles(target: target, paths: report.files.map(\.path)))
        #expect(sendResp.ok)

        // Both phones connect over WSS, receive transfer.offer, download over HTTPS /v1/files/<id>, and verify SHA-256!
        let tlsA = try clientTLS(for: phoneA)
        let tlsB = try clientTLS(for: phoneB)

        try await withThrowingTaskGroup(of: Void.self) { group in
            for (label, tls) in [("pixel", tlsA), ("galaxy", tlsB)] {
                group.addTask {
                    try await WebSocketClient.connect(url: "wss://localhost:\(port)/v1/ws", tlsConfiguration: tls, logger: Logger(label: label)) { inbound, outbound, _ in
                        var iter = inbound.messages(maxSize: 1 << 20).makeAsyncIterator()
                        _ = try await iter.next()
                        try await outbound.write(.text(MessageCodec.encode(.hello(Hello(app: "1.0", device: label, features: ProtocolInfo.features)))))

                        var offeredId: String?
                        while case .text(let msgText)? = try await iter.next() {
                            if case .transferOffer(let offer) = try MessageCodec.decode(msgText) {
                                offeredId = offer.transferId
                                break
                            }
                        }
                        let tid = try #require(offeredId)
                        let probe = TestClient(host: "localhost", port: port, configuration: .init(tlsConfiguration: tls, serverName: "localhost"))
                        probe.connect()
                        let dl = try await probe.get("/v1/files/\(tid)")
                        #expect(dl.status == .ok)
                        let bodyBuf = try #require(dl.body)
                        let downloaded = Data(bodyBuf.readableBytesView)
                        let gotHash = SHA256.hash(data: downloaded).map { String(format: "%02x", $0) }.joined()
                        #expect(gotHash == expectedHash)
                    }
                }
            }
            try await group.waitForAll()
        }

        await controlServer.stop()
        await engine.stop()
    }
}
