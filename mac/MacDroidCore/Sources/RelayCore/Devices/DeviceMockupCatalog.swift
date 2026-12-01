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

/// Maps phone hardware model names to the open-source `jamesjingyi/mockup-device-frames` repository
/// (latest Pixel, iPhone 16/17/18/Air, Duo foldables, and modern tablets) and caches fetched frames
/// outside the app bundle.
public enum DeviceMockupCatalog {
    public static let defaultRepoBaseURL = "https://raw.githubusercontent.com/jamesjingyi/mockup-device-frames/main/Exports"

    public static func defaultCacheDirectory() -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches.appending(path: "com.archipelago.relay/mockups-v2", directoryHint: .isDirectory)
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
        let encodedRelative = mapping.relativePath
            .split(separator: "/")
            .map { seg in
                String(seg).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String(seg)
            }
            .joined(separator: "/")
        let remoteURL = "\(normalizedBase)/\(encodedRelative)"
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
                    return Mapping(
                        slug: "ipad-pro-m5",
                        relativePath: "iPadOS/iPad Pro/M4 & M5/11/iPad Pro 11 M4 & M5 - Portrait - Space Black.png",
                        fallbackTitle: "iPad Pro"
                    )
                }
                if lower.contains("mini") {
                    return Mapping(
                        slug: "ipad-mini-a17",
                        relativePath: "iPadOS/iPad mini/A17 Pro/iPad mini - 8.3 - A17 Pro - Portrait - Starlight.png",
                        fallbackTitle: "iPad mini"
                    )
                }
                return Mapping(
                    slug: "ipad-air-m3",
                    relativePath: "iPadOS/iPad Air/M2 & M3/11/iPad Air 11 M2 & M3 - Portrait - Space Gray.png",
                    fallbackTitle: "iPad Air"
                )
            }
            if lower.contains("duo") || lower.contains("fold") {
                return Mapping(
                    slug: "iphone-duo",
                    relativePath: "iOS/Duo/iPhone Duo - Star White - Outer Screen.png",
                    fallbackTitle: "iPhone Duo"
                )
            }
            if lower.contains("air") {
                return Mapping(
                    slug: "iphone-air",
                    relativePath: "iOS/Air/Air - Space Black.png",
                    fallbackTitle: "iPhone Air"
                )
            }
            if lower.contains("17") {
                if lower.contains("max") || lower.contains("plus") {
                    return Mapping(
                        slug: "iphone-17-pro-max",
                        relativePath: "iOS/17 Pro Max/17 Pro Max - Deep Blue.png",
                        fallbackTitle: "iPhone 17 Pro Max"
                    )
                }
                return Mapping(
                    slug: "iphone-17-pro",
                    relativePath: "iOS/17 Pro/17 Pro - Deep Blue.png",
                    fallbackTitle: "iPhone 17 Pro"
                )
            }
            if lower.contains("16") {
                if lower.contains("pro") && (lower.contains("max") || lower.contains("plus")) {
                    return Mapping(
                        slug: "iphone-16-pro-max",
                        relativePath: "iOS/16 Pro Max/16 Pro Max - Black Titanium.png",
                        fallbackTitle: "iPhone 16 Pro Max"
                    )
                }
                if lower.contains("pro") {
                    return Mapping(
                        slug: "iphone-16-pro",
                        relativePath: "iOS/16 Pro/16 Pro - Black Titanium.png",
                        fallbackTitle: "iPhone 16 Pro"
                    )
                }
                if lower.contains("plus") {
                    return Mapping(
                        slug: "iphone-16-plus",
                        relativePath: "iOS/16 Plus/16 Plus - Black.png",
                        fallbackTitle: "iPhone 16 Plus"
                    )
                }
                return Mapping(
                    slug: "iphone-16",
                    relativePath: "iOS/16/16 - Black.png",
                    fallbackTitle: "iPhone 16"
                )
            }
            if lower.contains("15") {
                return Mapping(
                    slug: "iphone-15-pro-max",
                    relativePath: "iOS/15 Pro Max/15 Pro Max - Black Titanium.png",
                    fallbackTitle: "iPhone 15 Pro Max"
                )
            }
            if lower.contains("max") || lower.contains("plus") {
                return Mapping(
                    slug: "iphone-18-pro-max",
                    relativePath: "iOS/18 Pro Max/18 Pro Max - Black.png",
                    fallbackTitle: "iPhone Pro Max"
                )
            }
            // Latest modern Pro & default iPhone frame
            return Mapping(
                slug: "iphone-18-pro",
                relativePath: "iOS/18 Pro/18 Pro - Black.png",
                fallbackTitle: "iPhone Pro"
            )
        }

        if lower.contains("duo") || lower.contains("fold") || lower.contains("surface") {
            return Mapping(
                slug: "phone-fold-duo",
                relativePath: "iOS/Duo/iPhone Duo - Star White - Outer Screen.png",
                fallbackTitle: "Foldable"
            )
        }
        if lower.contains("tab") || lower.contains("tablet") {
            if lower.contains("samsung") || lower.contains("galaxy") || lower.contains("ultra") {
                return Mapping(
                    slug: "galaxy-tab-s11-ultra",
                    relativePath: "Android Tablet/Samsung Galaxy Tab S11 Ultra/Samsung Galaxy Tab S11 Ultra.png",
                    fallbackTitle: "Galaxy Tab S11 Ultra"
                )
            }
            return Mapping(
                slug: "pixel-tablet",
                relativePath: "Android Tablet/Pixel Tablet/Pixel Tablet - Hazel.png",
                fallbackTitle: "Pixel Tablet"
            )
        }
        if lower.contains("pixel 8") {
            if lower.contains("pro") {
                return Mapping(
                    slug: "pixel-8-pro",
                    relativePath: "Android Phone/Pixel 8 Pro/Pixel 8 Pro - Black.png",
                    fallbackTitle: "Pixel 8 Pro"
                )
            }
            return Mapping(
                slug: "pixel-8",
                relativePath: "Android Phone/Pixel 8/Pixel 8 - Hazel.png",
                fallbackTitle: "Pixel 8"
            )
        }
        if lower.contains("xl") || lower.contains("max") || lower.contains("ultra") || lower.contains("10") || lower.contains("11") {
            return Mapping(
                slug: "pixel-9-pro-xl",
                relativePath: "Android Phone/Pixel 9 Pro XL/Pixel 9 Pro XL Obsidian.png",
                fallbackTitle: "Pixel Pro XL"
            )
        }
        if lower.contains("pixel") && lower.contains("pro") {
            return Mapping(
                slug: "pixel-9-pro",
                relativePath: "Android Phone/Pixel 9 Pro/Pixel 9 Pro - Obsidian.png",
                fallbackTitle: "Pixel 9 Pro"
            )
        }
        // Default unrecognized Android phone to latest flagship Pixel frame
        return Mapping(
            slug: "pixel-9-pro-xl",
            relativePath: "Android Phone/Pixel 9 Pro XL/Pixel 9 Pro XL Obsidian.png",
            fallbackTitle: "Pixel Pro XL"
        )
    }
}
