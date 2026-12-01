import Foundation
import MacDroidCore

/// Pure path-jailed Mac folder sharing policy & file listing service exposed to connected phones.
/// Every folder defaults to `.readOnly` and can be toggled to `.writeOnly`:
/// - `.readOnly`: phone can list and download files inside `root.path`, never write into it.
/// - `.writeOnly`: phone can upload files into `root.path`, never browse or download from it.
public enum MacSharedFilesPolicy {
    public static func resolveJailedURL(rootPath: String, relativePath: String) -> URL? {
        if relativePath.contains("\0") { return nil }
        let rootURL = URL(fileURLWithPath: rootPath, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
        let cleaned = relativePath
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let candidate = (cleaned.isEmpty || cleaned == ".")
            ? rootURL
            : rootURL.appending(path: cleaned).standardizedFileURL.resolvingSymlinksInPath()
        let rawRootStr = rootURL.path(percentEncoded: false)
        let rootStr = (rawRootStr.count > 1 && rawRootStr.hasSuffix("/")) ? String(rawRootStr.dropLast()) : rawRootStr
        let rawTargetStr = candidate.path(percentEncoded: false)
        let targetStr = (rawTargetStr.count > 1 && rawTargetStr.hasSuffix("/")) ? String(rawTargetStr.dropLast()) : rawTargetStr
        let inside = (targetStr == rootStr) || (rootStr == "/" ? targetStr.hasPrefix("/") : targetStr.hasPrefix(rootStr + "/"))
        return inside ? candidate : nil
    }

    public static func protocolRoots(from folders: [MacSharedFolder]) -> [MacSharedRoot] {
        folders.map { folder in
            MacSharedRoot(id: folder.id, name: folder.displayName, path: folder.path, mode: folder.accessMode.rawValue)
        }
    }

    public static func listEntries(
        rootId: String,
        relativePath: String,
        folders: [MacSharedFolder]
    ) -> MacFilesEntries {
        guard let folder = folders.first(where: { $0.id == rootId }) else {
            return MacFilesEntries(rootId: rootId, path: relativePath, mode: "read_only", entries: [], error: "Shared folder not found")
        }
        if folder.accessMode == .writeOnly {
            return MacFilesEntries(
                rootId: rootId,
                path: relativePath,
                mode: folder.accessMode.rawValue,
                entries: [],
                error: "Folder is Write-Only: browse/download disabled, uploads allowed."
            )
        }
        guard let dirURL = resolveJailedURL(rootPath: folder.path, relativePath: relativePath) else {
            return MacFilesEntries(rootId: rootId, path: relativePath, mode: folder.accessMode.rawValue, entries: [], error: "Path outside shared folder")
        }
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return MacFilesEntries(rootId: rootId, path: relativePath, mode: folder.accessMode.rawValue, entries: [], error: "Unable to read Mac folder")
        }
        let mapped: [MacFileEntry] = items.compactMap { url in
            let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            let isDir = vals?.isDirectory ?? false
            let size = Int64(vals?.fileSize ?? 0)
            return MacFileEntry(name: url.lastPathComponent, isDirectory: isDir, size: isDir ? 0 : size)
        }.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
        return MacFilesEntries(rootId: rootId, path: normalizedRelativePath(relativePath), mode: folder.accessMode.rawValue, entries: mapped)
    }

    public static func resolvePullFileURL(
        rootId: String,
        relativePath: String,
        folders: [MacSharedFolder]
    ) -> URL? {
        guard let folder = folders.first(where: { $0.id == rootId }),
              folder.accessMode == .readOnly,
              let target = resolveJailedURL(rootPath: folder.path, relativePath: relativePath) else {
            return nil
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: target.path(percentEncoded: false), isDirectory: &isDir),
              !isDir.boolValue else {
            return nil
        }
        return target
    }

    public static func resolveWriteTargetURL(
        rootId: String,
        relativePath: String?,
        folders: [MacSharedFolder]
    ) -> URL? {
        guard let folder = folders.first(where: { $0.id == rootId }),
              folder.accessMode == .writeOnly else {
            return nil
        }
        return resolveJailedURL(rootPath: folder.path, relativePath: relativePath ?? "/")
    }

    private static func normalizedRelativePath(_ raw: String) -> String {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return cleaned.isEmpty ? "/" : "/" + cleaned
    }
}
