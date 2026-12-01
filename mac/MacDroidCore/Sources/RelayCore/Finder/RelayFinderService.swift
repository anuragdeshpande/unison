import Crypto
import Foundation
import MacDroidCore

public struct RelayStagedFile: Codable, Equatable, Sendable {
    public let path: String
    public let transferName: String
    public let sizeBytes: Int64
    public let sha256Hex: String

    public init(path: String, transferName: String, sizeBytes: Int64, sha256Hex: String) {
        self.path = path
        self.transferName = transferName
        self.sizeBytes = sizeBytes
        self.sha256Hex = sha256Hex
    }
}

public struct RelayFinderSelectionReport: Codable, Equatable, Sendable {
    public let files: [RelayStagedFile]
    public let skippedPaths: [String]

    public var totalBytes: Int64 {
        files.reduce(0) { $0 + $1.sizeBytes }
    }

    public init(files: [RelayStagedFile], skippedPaths: [String]) {
        self.files = files
        self.skippedPaths = skippedPaths
    }
}

public struct RelayFinderSendResult: Codable, Equatable, Sendable {
    public let fileCount: Int
    public let totalBytes: Int64
    public let queuedByDevice: [String: [String]]
    public let skippedPaths: [String]

    public init(
        fileCount: Int,
        totalBytes: Int64,
        queuedByDevice: [String: [String]],
        skippedPaths: [String]
    ) {
        self.fileCount = fileCount
        self.totalBytes = totalBytes
        self.queuedByDevice = queuedByDevice
        self.skippedPaths = skippedPaths
    }
}

/// Pure Finder selection expander: flattens folders deterministically, skips `.DS_Store`/`._*`
/// metadata files, deduplicates canonical paths, disambiguates name collisions, and digests SHA-256.
public enum RelayFinderSelection {
    public static func prepare(paths: [String]) throws -> RelayFinderSelectionReport {
        let fm = FileManager.default
        var seenCanonical = Set<String>()
        var rawFileURLs: [URL] = []
        var skipped: [String] = []

        func appendFileIfValid(_ url: URL) {
            let name = url.lastPathComponent
            if name == ".DS_Store" || name.hasPrefix("._") || name.isEmpty {
                skipped.append(url.path(percentEncoded: false))
                return
            }
            let canonical = url.standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false)
            guard !seenCanonical.contains(canonical) else { return }
            guard fm.isReadableFile(atPath: canonical) else {
                skipped.append(canonical)
                return
            }
            seenCanonical.insert(canonical)
            rawFileURLs.append(URL(fileURLWithPath: canonical))
        }

        for rawPath in paths {
            let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let url = URL(fileURLWithPath: trimmed).standardizedFileURL
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory) else {
                skipped.append(trimmed)
                continue
            }

            if !isDirectory.boolValue {
                appendFileIfValid(url)
                continue
            }

            let children = (try? fm.subpathsOfDirectory(atPath: url.path(percentEncoded: false)))?.sorted() ?? []
            for rel in children {
                let childURL = url.appending(path: rel)
                var childIsDir: ObjCBool = false
                guard fm.fileExists(atPath: childURL.path(percentEncoded: false), isDirectory: &childIsDir),
                      !childIsDir.boolValue else {
                    continue
                }
                appendFileIfValid(childURL)
            }
        }

        guard !rawFileURLs.isEmpty else {
            throw RelayError.invalidInput("No readable files found in Finder selection.")
        }

        let disambiguated = disambiguatedNames(for: rawFileURLs.map(\.lastPathComponent))
        var staged: [RelayStagedFile] = []
        staged.reserveCapacity(rawFileURLs.count)

        for (index, fileURL) in rawFileURLs.enumerated() {
            let digest = try sha256File(at: fileURL)
            staged.append(RelayStagedFile(
                path: fileURL.path(percentEncoded: false),
                transferName: disambiguated[index],
                sizeBytes: digest.sizeBytes,
                sha256Hex: digest.sha256Hex
            ))
        }

        return RelayFinderSelectionReport(files: staged, skippedPaths: skipped)
    }

    public static func disambiguatedNames(for basenames: [String]) -> [String] {
        var counts: [String: Int] = [:]
        return basenames.map { raw in
            let safe = raw
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: ":", with: "_")
            let key = safe.lowercased()
            let seen = (counts[key] ?? 0) + 1
            counts[key] = seen
            guard seen > 1 else { return safe }

            let url = URL(fileURLWithPath: safe)
            let ext = url.pathExtension
            let stem = url.deletingPathExtension().lastPathComponent
            return ext.isEmpty ? "\(stem) (\(seen))" : "\(stem) (\(seen)).\(ext)"
        }
    }

    private static func sha256File(at url: URL) throws -> (sizeBytes: Int64, sha256Hex: String) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var total: Int64 = 0
        while true {
            let chunk = try handle.read(upToCount: 64 * 1024) ?? Data()
            if chunk.isEmpty { break }
            total += Int64(chunk.count)
            hasher.update(data: chunk)
        }
        let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (total, hex)
    }
}

/// Manages installation/uninstallation of macOS Finder's "Send to Phone with Relay.workflow" Quick Action.
public enum RelayFinderQuickActionInstaller {
    public static let workflowFilename = "Send to Phone with Relay.workflow"
    public static let menuTitle = "Send to Phone with Relay"

    public static func defaultServicesDirectory() -> URL {
        if let override = ProcessInfo.processInfo.environment["RELAY_SERVICES_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Services", directoryHint: .isDirectory)
    }

    public static func workflowURL(in servicesDirectory: URL = defaultServicesDirectory()) -> URL {
        servicesDirectory.appending(path: workflowFilename, directoryHint: .isDirectory)
    }

    public static func isInstalled(in servicesDirectory: URL = defaultServicesDirectory()) -> Bool {
        let wf = workflowURL(in: servicesDirectory)
        let info = wf.appending(path: "Contents/Info.plist")
        return FileManager.default.fileExists(atPath: info.path(percentEncoded: false))
    }

    @discardableResult
    public static func install(
        relayBinaryPath: String,
        servicesDirectory: URL = defaultServicesDirectory(),
        stateDirectory: URL? = nil
    ) throws -> URL {
        let fm = FileManager.default
        let wfDir = workflowURL(in: servicesDirectory)
        let contentsDir = wfDir.appending(path: "Contents", directoryHint: .isDirectory)
        try fm.createDirectory(at: contentsDir, withIntermediateDirectories: true)

        let infoPlist: [String: Any] = [
            "CFBundleName": menuTitle,
            "CFBundleIdentifier": "com.archipelago.relay.finder-send",
            "CFBundleShortVersionString": "1.0",
            "NSServices": [[
                "NSMenuItem": ["default": menuTitle],
                "NSMessage": "runWorkflowAsService",
                "NSSendFileTypes": ["public.item"],
                "NSRequiredContext": [
                    "NSApplicationIdentifier": "com.apple.finder",
                ],
            ]],
        ]
        let infoData = try PropertyListSerialization.data(fromPropertyList: infoPlist, format: .xml, options: 0)
        try infoData.write(to: contentsDir.appending(path: "Info.plist"), options: .atomic)

        let escapedBin = shellQuote(relayBinaryPath)
        let stateFlag = stateDirectory.map { " --state-dir \(shellQuote($0.path(percentEncoded: false)))" } ?? ""
        let script = "\(escapedBin) finder send\(stateFlag) \"$@\""

        let docWflow: [String: Any] = [
            "AMApplicationBuild": "523",
            "AMApplicationVersion": "2.10",
            "AMDocumentVersion": "2",
            "actions": [[
                "action": [
                    "ActionName": "Run Shell Script",
                    "BundleIdentifier": "com.apple.RunShellScript",
                    "ActionParameters": [
                        "COMMAND_STRING": script,
                        "CheckedForUserDefaultShell": true,
                        "inputMethod": 1,
                        "shell": "/bin/zsh",
                    ],
                ],
            ]],
            "workflowMetaData": [
                "serviceApplicationBundleID": "com.apple.finder",
                "serviceInputTypeIdentifier": "com.apple.Automator.fileSystemObject",
                "workflowTypeIdentifier": "com.apple.Automator.servicesMenu",
            ],
        ]
        let wflowData = try PropertyListSerialization.data(fromPropertyList: docWflow, format: .xml, options: 0)
        try wflowData.write(to: contentsDir.appending(path: "document.wflow"), options: .atomic)

        return wfDir
    }

    public static func uninstall(servicesDirectory: URL = defaultServicesDirectory()) throws {
        let wf = workflowURL(in: servicesDirectory)
        if FileManager.default.fileExists(atPath: wf.path(percentEncoded: false)) {
            try FileManager.default.removeItem(at: wf)
        }
    }

    private static func shellQuote(_ raw: String) -> String {
        "'" + raw.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
