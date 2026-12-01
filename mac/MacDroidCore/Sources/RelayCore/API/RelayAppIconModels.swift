import Foundation

/// Standard metadata and local PNG reference for a cached phone application icon.
public struct RelayAppIconSnapshot: Codable, Equatable, Sendable {
    public let deviceId: String
    public let packageName: String?
    public let appName: String?
    public let iconHash: String
    public let filePath: String
    public let dataURL: String?

    public init(
        deviceId: String,
        packageName: String?,
        appName: String?,
        iconHash: String,
        filePath: String,
        dataURL: String? = nil
    ) {
        self.deviceId = deviceId
        self.packageName = packageName
        self.appName = appName
        self.iconHash = iconHash
        self.filePath = filePath
        self.dataURL = dataURL
    }

    public static func loadDataURL(from fileURL: URL) -> String? {
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else { return nil }
        return "data:image/png;base64,\(data.base64EncodedString())"
    }
}
