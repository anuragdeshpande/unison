import Crypto
import Foundation
import MacDroidCore

/// File-backed `IdentityStore` persisting P-256 identity in `<directory>/identity.json` (`0600`)
/// so ad-hoc extension binaries keep a stable TLS fingerprint across restarts without triggering
/// Keychain ACL prompts or colliding with `dev.macdroid.identity`.
public final class FileIdentityStore: IdentityStore, @unchecked Sendable {
    private struct StoredIdentity: Codable {
        let privateKeyBase64: String
        let certificateDERBase64: String
    }

    private let fileURL: URL
    private let lock = NSLock()

    public init(directory: URL, fileName: String = "identity.json") {
        self.fileURL = directory.appending(path: fileName)
    }

    public func load() throws -> Identity? {
        lock.lock()
        defer { lock.unlock() }

        guard FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)) else {
            return nil
        }
        let data = try Data(contentsOf: fileURL)
        let stored = try JSONDecoder().decode(StoredIdentity.self, from: data)
        guard let keyBytes = Data(base64Encoded: stored.privateKeyBase64),
              let certBytes = Data(base64Encoded: stored.certificateDERBase64) else {
            return nil
        }
        return Identity(
            privateKey: try P256.Signing.PrivateKey(rawRepresentation: keyBytes),
            certificateDER: Array(certBytes)
        )
    }

    public func save(_ identity: Identity) throws {
        lock.lock()
        defer { lock.unlock() }

        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stored = StoredIdentity(
            privateKeyBase64: identity.privateKey.rawRepresentation.base64EncodedString(),
            certificateDERBase64: Data(identity.certificateDER).base64EncodedString()
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(stored)
        try data.write(to: fileURL, options: .atomic)
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: fileURL.path(percentEncoded: false)
        )
    }
}
