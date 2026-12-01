import Foundation

/// Installs/uninstalls the macOS Finder Quick Action "Capture Photo from Phone with Relay.workflow".
/// Resolves selected Finder folder (or parent directory of selected file) and asks the connected phone
/// to open its camera UI and upload the captured photo straight into that directory.
public enum RelayFinderCaptureQuickActionInstaller {
    public static let workflowFilename = "Capture Photo from Phone with Relay.workflow"
    public static let menuTitle = "Capture Photo from Phone with Relay"

    public static func workflowURL(
        in servicesDirectory: URL = RelayFinderQuickActionInstaller.defaultServicesDirectory()
    ) -> URL {
        servicesDirectory.appending(path: workflowFilename, directoryHint: .isDirectory)
    }

    public static func isInstalled(
        in servicesDirectory: URL = RelayFinderQuickActionInstaller.defaultServicesDirectory()
    ) -> Bool {
        let info = workflowURL(in: servicesDirectory).appending(path: "Contents/Info.plist")
        return FileManager.default.fileExists(atPath: info.path(percentEncoded: false))
    }

    @discardableResult
    public static func install(
        relayBinaryPath: String,
        servicesDirectory: URL = RelayFinderQuickActionInstaller.defaultServicesDirectory(),
        stateDirectory: URL? = nil
    ) throws -> URL {
        let fm = FileManager.default
        let wfDir = workflowURL(in: servicesDirectory)
        let contentsDir = wfDir.appending(path: "Contents", directoryHint: .isDirectory)
        try fm.createDirectory(at: contentsDir, withIntermediateDirectories: true)

        let infoPlist: [String: Any] = [
            "CFBundleName": menuTitle,
            "CFBundleIdentifier": "com.archipelago.relay.finder-capture",
            "CFBundleShortVersionString": "1.0",
            "NSServices": [[
                "NSMenuItem": ["default": menuTitle],
                "NSMessage": "runWorkflowAsService",
                "NSSendFileTypes": ["public.item", "public.folder"],
                "NSRequiredContext": [
                    "NSApplicationIdentifier": "com.apple.finder",
                ],
            ]],
        ]
        let infoData = try PropertyListSerialization.data(fromPropertyList: infoPlist, format: .xml, options: 0)
        try infoData.write(to: contentsDir.appending(path: "Info.plist"), options: .atomic)

        let escapedBin = shellQuote(relayBinaryPath)
        let stateFlag = stateDirectory.map { " --state-dir \(shellQuote($0.path(percentEncoded: false)))" } ?? ""
        let script = """
        TARGET="${1:-$HOME/Downloads}"
        if [ -f "$TARGET" ]; then
          TARGET="$(dirname "$TARGET")"
        fi
        \(escapedBin) camera capture --dest "$TARGET"\(stateFlag)
        """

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

    public static func uninstall(
        servicesDirectory: URL = RelayFinderQuickActionInstaller.defaultServicesDirectory()
    ) throws {
        let wf = workflowURL(in: servicesDirectory)
        if FileManager.default.fileExists(atPath: wf.path(percentEncoded: false)) {
            try FileManager.default.removeItem(at: wf)
        }
    }

    private static func shellQuote(_ raw: String) -> String {
        "'" + raw.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
