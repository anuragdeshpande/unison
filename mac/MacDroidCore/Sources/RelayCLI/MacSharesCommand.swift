import Foundation
import MacDroidCore
import RelayCore

enum RelayCLISettingsHelper {
    private static func settingsURL(in stateDir: URL) -> URL {
        stateDir.appending(path: "extension-settings.json")
    }

    private static func readRoot(in stateDir: URL) -> [String: Any] {
        let url = settingsURL(in: stateDir)
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return obj
    }

    private static func writeRoot(_ root: [String: Any], in stateDir: URL) throws {
        let url = settingsURL(in: stateDir)
        try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: url, options: .atomic)
    }

    static func loadMacShares(in stateDir: URL) -> [MacSharedFolder] {
        let root = readRoot(in: stateDir)
        guard let rawList = root["macSharedFolders"] as? [[String: Any]],
              let data = try? JSONSerialization.data(withJSONObject: rawList),
              let decoded = try? JSONDecoder().decode([MacSharedFolder].self, from: data) else {
            return []
        }
        return decoded
    }

    static func saveMacShares(_ folders: [MacSharedFolder], in stateDir: URL) async throws {
        var root = readRoot(in: stateDir)
        let encoded = try JSONEncoder().encode(folders)
        if let jsonArr = try JSONSerialization.jsonObject(with: encoded) as? [[String: Any]] {
            root["macSharedFolders"] = jsonArr
        }
        try writeRoot(root, in: stateDir)

        if let client = try? RelayControlClient.fromStateDirectory(stateDir) {
            _ = try? await client.execute(.setMacSharedFolders(folders: folders))
        }
    }

    static func addMacShare(path: String, mode: MacFolderAccessMode, in stateDir: URL) async throws -> [MacSharedFolder] {
        let normalized = URL(fileURLWithPath: path).standardizedFileURL.path(percentEncoded: false)
        var folders = loadMacShares(in: stateDir)
        let name = URL(fileURLWithPath: normalized).lastPathComponent
        if let idx = folders.firstIndex(where: { $0.path == normalized }) {
            let existing = folders[idx]
            folders[idx] = MacSharedFolder(id: existing.id, path: normalized, displayName: existing.displayName, accessMode: mode)
        } else {
            folders.append(
                MacSharedFolder(
                    id: UUID().uuidString.lowercased(),
                    path: normalized,
                    displayName: name.isEmpty ? "Folder" : name,
                    accessMode: mode
                )
            )
        }
        try await saveMacShares(folders, in: stateDir)
        return folders
    }

    static func setMacShareMode(idOrPath: String, mode: MacFolderAccessMode, in stateDir: URL) async throws -> [MacSharedFolder] {
        let normalized = URL(fileURLWithPath: idOrPath).standardizedFileURL.path(percentEncoded: false)
        var folders = loadMacShares(in: stateDir)
        guard let idx = folders.firstIndex(where: { $0.id == idOrPath || $0.path == normalized || $0.displayName == idOrPath }) else {
            throw RelayCLIError.invalidArguments("Shared folder '\(idOrPath)' not found")
        }
        let existing = folders[idx]
        folders[idx] = MacSharedFolder(id: existing.id, path: existing.path, displayName: existing.displayName, accessMode: mode)
        try await saveMacShares(folders, in: stateDir)
        return folders
    }

    static func removeMacShare(idOrPath: String, in stateDir: URL) async throws -> [MacSharedFolder] {
        let normalized = URL(fileURLWithPath: idOrPath).standardizedFileURL.path(percentEncoded: false)
        var folders = loadMacShares(in: stateDir)
        let before = folders.count
        folders.removeAll { $0.id == idOrPath || $0.path == normalized || $0.displayName == idOrPath }
        guard folders.count != before else {
            throw RelayCLIError.invalidArguments("Shared folder '\(idOrPath)' not found")
        }
        try await saveMacShares(folders, in: stateDir)
        return folders
    }

    static func getPhotoCacheTTL(in stateDir: URL) -> Int {
        let root = readRoot(in: stateDir)
        return (root["photoCacheTTLMinutes"] as? Int) ?? 30
    }

    static func setPhotoCacheTTL(_ minutes: Int, in stateDir: URL) throws {
        var root = readRoot(in: stateDir)
        root["photoCacheTTLMinutes"] = minutes
        try writeRoot(root, in: stateDir)
    }
}
