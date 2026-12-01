import Foundation
import MacDroidCore
@testable import RelayCore
import XCTest

final class MacSharedFilesAndCLITests: XCTestCase {
    private var tempDirs: [URL] = []

    override func tearDown() async throws {
        for dir in tempDirs { try? FileManager.default.removeItem(at: dir) }
        tempDirs.removeAll()
        try await super.tearDown()
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "mac-shares-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirs.append(dir)
        return dir
    }

    func testPathJailAndReadWriteEnforcement() throws {
        let root = try makeTempDir()
        let readDir = root.appending(path: "DocsRO", directoryHint: .isDirectory)
        let writeDir = root.appending(path: "DropWO", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: readDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: writeDir, withIntermediateDirectories: true)
        let sampleFile = readDir.appending(path: "notes.txt")
        try Data("hello".utf8).write(to: sampleFile)

        let secretFile = root.appending(path: "secret.txt")
        try Data("topsecret".utf8).write(to: secretFile)

        let folders = [
            MacSharedFolder(id: "ro-1", path: readDir.path(percentEncoded: false), displayName: "DocsRO", accessMode: .readOnly),
            MacSharedFolder(id: "wo-1", path: writeDir.path(percentEncoded: false), displayName: "DropWO", accessMode: .writeOnly),
        ]

        // 1. Read-Only lists and allows pull inside jail
        let listed = MacSharedFilesPolicy.listEntries(rootId: "ro-1", relativePath: "/", folders: folders)
        XCTAssertNil(listed.error)
        XCTAssertEqual(listed.entries.map(\.name), ["notes.txt"])
        XCTAssertEqual(
            MacSharedFilesPolicy.resolvePullFileURL(rootId: "ro-1", relativePath: "notes.txt", folders: folders)?.lastPathComponent,
            "notes.txt"
        )

        // 2. Traversal attack rejected
        let escaped = MacSharedFilesPolicy.listEntries(rootId: "ro-1", relativePath: "../", folders: folders)
        XCTAssertNotNil(escaped.error)
        XCTAssertNil(MacSharedFilesPolicy.resolvePullFileURL(rootId: "ro-1", relativePath: "../secret.txt", folders: folders))

        // 3. Write-Only refuses listing and pull, accepts upload target
        let writeList = MacSharedFilesPolicy.listEntries(rootId: "wo-1", relativePath: "/", folders: folders)
        XCTAssertNotNil(writeList.error)
        XCTAssertNil(MacSharedFilesPolicy.resolvePullFileURL(rootId: "wo-1", relativePath: "anything.txt", folders: folders))
        XCTAssertNotNil(MacSharedFilesPolicy.resolveWriteTargetURL(rootId: "wo-1", relativePath: nil, folders: folders))
        XCTAssertNil(MacSharedFilesPolicy.resolveWriteTargetURL(rootId: "ro-1", relativePath: nil, folders: folders))
    }

    func testCLINewMacSharesAndSettingsParsing() throws {
        let addRead = try RelayCLIParser.parse(["mac-shares", "add", "/tmp/Shared", "--json"])
        guard case .macSharesAdd(let path, let mode, _, let json) = addRead else {
            return XCTFail("Expected macSharesAdd")
        }
        XCTAssertEqual(path, "/tmp/Shared")
        XCTAssertEqual(mode, .readOnly)
        XCTAssertTrue(json)

        let setWrite = try RelayCLIParser.parse(["mac-shares", "set-mode", "ro-1", "write-only"])
        guard case .macSharesSetMode(let idOrPath, let newMode, _, _) = setWrite else {
            return XCTFail("Expected macSharesSetMode")
        }
        XCTAssertEqual(idOrPath, "ro-1")
        XCTAssertEqual(newMode, .writeOnly)

        let ttlSet = try RelayCLIParser.parse(["settings", "photo-cache-ttl", "45"])
        guard case .photoCacheTTLSet(let minutes, _, _) = ttlSet else {
            return XCTFail("Expected photoCacheTTLSet")
        }
        XCTAssertEqual(minutes, 45)
    }
}
