import Foundation

/// Resolved external phone frame mockup reference from an external open-source mockup repo.
/// Mockup assets are never bundled inside the Relay extension binary or Archipelago app; they
/// are resolved to an external repository URL and lazily cached in `~/Library/Caches`.
public struct DeviceMockupSpec: Codable, Equatable, Sendable {
    public let slug: String
    public let displayModel: String
    public let remoteURL: String
    public let localCachedPath: String?
    public let fallbackSymbol: String

    public init(
        slug: String,
        displayModel: String,
        remoteURL: String,
        localCachedPath: String?,
        fallbackSymbol: String
    ) {
        self.slug = slug
        self.displayModel = displayModel
        self.remoteURL = remoteURL
        self.localCachedPath = localCachedPath
        self.fallbackSymbol = fallbackSymbol
    }

    /// Preferred SDUI image source parameters (`file` when cached locally, else `url`).
    public var preferredSourceDictionary: [String: Any] {
        if let localCachedPath, FileManager.default.fileExists(atPath: localCachedPath) {
            return ["kind": "file", "name": "mockup", "url": localCachedPath]
        }
        return ["kind": "url", "name": "mockup", "url": remoteURL]
    }
}

/// Maps phone hardware model names to the open-source `pixelsign/html5-device-mockups` repository
/// (or a user-configured external mockup repository) and caches fetched frames outside the app bundle.
public enum DeviceMockupCatalog {
    public static let defaultRepoBaseURL = "https://raw.githubusercontent.com/pixelsign/html5-device-mockups/master/device-mockups"

    public static func defaultCacheDirectory() -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches.appending(path: "com.archipelago.relay/mockups", directoryHint: .isDirectory)
    }

    public static func resolve(
        model: String,
        platform: DevicePlatform,
        repoBaseURL: String? = nil,
        cacheDirectory: URL = defaultCacheDirectory()
    ) -> DeviceMockupSpec {
        let normalizedBase = (repoBaseURL?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? repoBaseURL!.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
            : defaultRepoBaseURL

        let mapping = matchSlug(model: model, platform: platform)
        let remoteURL = "\(normalizedBase)/\(mapping.relativePath)"
        let cachedURL = cacheDirectory.appending(path: "\(mapping.slug).png")
        let cachedPath = FileManager.default.fileExists(atPath: cachedURL.path(percentEncoded: false))
            ? cachedURL.path(percentEncoded: false)
            : nil

        return DeviceMockupSpec(
            slug: mapping.slug,
            displayModel: model.isEmpty ? mapping.fallbackTitle : model,
            remoteURL: remoteURL,
            localCachedPath: cachedPath,
            fallbackSymbol: platform == .ios ? "iphone" : "smartphone"
        )
    }

    /// Best-effort asynchronous background cache warm-up so subsequent Dock Widget renders use local disk cache.
    public static func prefetchInBackground(
        model: String,
        platform: DevicePlatform,
        repoBaseURL: String? = nil,
        cacheDirectory: URL = defaultCacheDirectory(),
        onDownloaded: (@Sendable () -> Void)? = nil
    ) {
        let spec = resolve(model: model, platform: platform, repoBaseURL: repoBaseURL, cacheDirectory: cacheDirectory)
        guard spec.localCachedPath == nil, let url = URL(string: spec.remoteURL) else { return }
        let targetURL = cacheDirectory.appending(path: "\(spec.slug).png")
        Task.detached(priority: .utility) {
            let fm = FileManager.default
            guard !fm.fileExists(atPath: targetURL.path(percentEncoded: false)) else { return }
            var request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 10)
            request.setValue("Relay-Archipelago/0.1", forHTTPHeaderField: "User-Agent")
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  !data.isEmpty else {
                return
            }
            try? fm.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            try? data.write(to: targetURL, options: .atomic)
            onDownloaded?()
        }
    }

    private struct Mapping {
        let slug: String
        let relativePath: String
        let fallbackTitle: String
    }

    private static func matchSlug(model: String, platform: DevicePlatform) -> Mapping {
        let lower = model.lowercased()
        if platform == .ios || lower.contains("iphone") || lower.contains("ipad") {
            if lower.contains("ipad") {
                if lower.contains("pro") {
                    return Mapping(slug: "ipad-pro", relativePath: "iPadPro/portrait_black.png", fallbackTitle: "iPad Pro")
                }
                return Mapping(slug: "ipad-air", relativePath: "iPadAir2/portrait_black.png", fallbackTitle: "iPad")
            }
            if lower.contains("se") {
                return Mapping(slug: "iphone-se", relativePath: "iPhoneSE/portrait_black.png", fallbackTitle: "iPhone SE")
            }
            if lower.contains("max") || lower.contains("plus") {
                return Mapping(slug: "iphone-xs-max", relativePath: "iPhoneXSMax/portrait_spacegrey.png", fallbackTitle: "iPhone Max")
            }
            if lower.contains("pro") || lower.contains("xs") {
                return Mapping(slug: "iphone-xs", relativePath: "iPhoneXS/portrait_spacegrey.png", fallbackTitle: "iPhone Pro")
            }
            return Mapping(slug: "iphone-x", relativePath: "iPhoneX/portrait_black.png", fallbackTitle: "iPhone")
        }
        if lower.contains("duo") || lower.contains("fold") || lower.contains("surface") {
            return Mapping(slug: "surface-duo", relativePath: "Surface/portrait_black.png", fallbackTitle: "Surface Duo")
        }
        if lower.contains("tab") || lower.contains("tablet") {
            return Mapping(slug: "galaxy-tab", relativePath: "galaxyTab4/portrait_black.png", fallbackTitle: "Android Tablet")
        }
        if lower.contains("galaxy") || lower.contains("sm-") || lower.contains("samsung") {
            return Mapping(slug: "galaxy-s5", relativePath: "galaxyS5/portrait_black.png", fallbackTitle: "Samsung Galaxy")
        }
        if lower.contains("htc") {
            return Mapping(slug: "htc-one-m8", relativePath: "HtcOneM8/portrait_black.png", fallbackTitle: "HTC One")
        }
        if lower.contains("huawei") {
            return Mapping(slug: "huawei-p8", relativePath: "HuaweiP8/portrait_gold.png", fallbackTitle: "Huawei")
        }
        if lower.contains("lumia") {
            return Mapping(slug: "lumia-930", relativePath: "Lumia930/portrait_black.png", fallbackTitle: "Lumia")
        }
        // Pixel or unrecognized Android device defaults to the latest Pixel mockup
        return Mapping(slug: "pixel-black", relativePath: "Pixel/portrait_black.png", fallbackTitle: "Pixel")
    }
}
