import AppKit
import CryptoKit
import Foundation
import MacDroidCore
import RelayCore

/// Renders and caches a portrait phone mockup PNG compositing either a cached external
/// `jamesjingyi/mockup-device-frames` bezel or a thin titanium chassis frame with the phone's live wallpaper.
public enum PhoneMockupCompositor {
    public static func defaultCacheDirectory() -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches.appending(path: "com.archipelago.relay/composites", directoryHint: .isDirectory)
    }

    /// Returns a file path to a cached composited PNG, rendering it synchronously on demand if absent or stale.
    public static func composite(
        deviceId: String,
        slug: String,
        mockupLocalPath: String?,
        wallpaperImagePath: String?,
        primaryHex: String?,
        secondaryHex: String?,
        cacheDirectory: URL = defaultCacheDirectory()
    ) -> String? {
        let fm = FileManager.default
        let wpMtime: TimeInterval = {
            guard let wallpaperImagePath,
                  let attrs = try? fm.attributesOfItem(atPath: wallpaperImagePath),
                  let date = attrs[.modificationDate] as? Date else {
                return 0
            }
            return date.timeIntervalSince1970
        }()
        let hasMockup = mockupLocalPath.map { fm.fileExists(atPath: $0) } ?? false
        let signature = [
            "v2",
            deviceId,
            slug,
            hasMockup ? (mockupLocalPath ?? "") : "fallback",
            wallpaperImagePath ?? "",
            String(format: "%.0f", wpMtime),
            primaryHex ?? "",
            secondaryHex ?? "",
        ].joined(separator: "|")

        let digest = SHA256.hash(data: Data(signature.utf8))
            .prefix(8)
            .map { String(format: "%02x", $0) }
            .joined()
        let safeDevice = deviceId.replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "-", options: .regularExpression)
        let targetURL = cacheDirectory.appending(path: "\(safeDevice)-\(digest).png")
        let targetPath = targetURL.path(percentEncoded: false)

        if fm.fileExists(atPath: targetPath) {
            return targetPath
        }

        guard let pngData = renderPNG(
            slug: slug,
            mockupLocalPath: hasMockup ? mockupLocalPath : nil,
            wallpaperImagePath: wallpaperImagePath,
            primaryHex: primaryHex,
            secondaryHex: secondaryHex
        ) else {
            return nil
        }

        try? fm.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        cleanupOldComposites(for: safeDevice, keeping: targetURL.lastPathComponent, in: cacheDirectory)
        do {
            try pngData.write(to: targetURL, options: .atomic)
            return targetPath
        } catch {
            return nil
        }
    }

    private static func renderPNG(
        slug: String,
        mockupLocalPath: String?,
        wallpaperImagePath: String?,
        primaryHex: String?,
        secondaryHex: String?
    ) -> Data? {
        let width = 160
        let height = 320
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return nil
        }
        rep.size = NSSize(width: width, height: height)

        guard let graphicsContext = NSGraphicsContext(bitmapImageRep: rep) else {
            return nil
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphicsContext
        defer { NSGraphicsContext.restoreGraphicsState() }

        let cg = graphicsContext.cgContext
        let canvas = CGRect(x: 0, y: 0, width: width, height: height)
        cg.clear(canvas)

        if let path = mockupLocalPath, let bezelImage = loadCGImage(at: path) {
            let bezelRect = aspectFitRect(
                imageSize: CGSize(width: bezelImage.width, height: bezelImage.height),
                in: canvas.insetBy(dx: 4, dy: 4)
            )
            if let transparentScreen = detectTransparentScreenAperture(in: bezelImage, bezelRect: bezelRect, slug: slug) {
                // Modern frame PNGs have transparent screen interiors: draw wallpaper first, then composite hardware bezel over it.
                drawWallpaper(
                    in: cg,
                    rect: transparentScreen.rect,
                    cornerRadius: transparentScreen.cornerRadius,
                    wallpaperImagePath: wallpaperImagePath,
                    primaryHex: primaryHex,
                    secondaryHex: secondaryHex
                )
                cg.interpolationQuality = .high
                cg.draw(bezelImage, in: bezelRect)
            } else {
                cg.interpolationQuality = .high
                cg.draw(bezelImage, in: bezelRect)
                let (screenRect, screenRadius) = fallbackOpaqueAperture(for: slug, in: bezelRect)
                drawWallpaper(
                    in: cg,
                    rect: screenRect,
                    cornerRadius: screenRadius,
                    wallpaperImagePath: wallpaperImagePath,
                    primaryHex: primaryHex,
                    secondaryHex: secondaryHex
                )
                drawScreenCameraPill(in: cg, screenRect: screenRect, slug: slug)
            }
        } else {
            let chassisRect = CGRect(x: 10, y: 6, width: CGFloat(width - 20), height: CGFloat(height - 12))
            drawFallbackChassis(in: cg, rect: chassisRect)
            let screenRect = chassisRect.insetBy(dx: 5, dy: 6)
            drawWallpaper(
                in: cg,
                rect: screenRect,
                cornerRadius: 18,
                wallpaperImagePath: wallpaperImagePath,
                primaryHex: primaryHex,
                secondaryHex: secondaryHex
            )
            drawScreenCameraPill(in: cg, screenRect: screenRect, slug: slug)
        }

        return rep.representation(using: .png, properties: [:])
    }

    private static func detectTransparentScreenAperture(
        in image: CGImage,
        bezelRect: CGRect,
        slug: String
    ) -> (rect: CGRect, cornerRadius: CGFloat)? {
        let w = image.width
        let h = image.height
        guard w >= 16, h >= 16 else { return nil }

        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(
            data: &pixels,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        func alpha(_ x: Int, _ y: Int) -> UInt8 {
            pixels[(y * w + x) * 4 + 3]
        }

        let cx = w / 2
        let cy = h / 2
        guard alpha(cx, cy) < 25 else { return nil }

        var left = cx
        while left > 0 && alpha(left - 1, cy) < 25 { left -= 1 }
        var right = cx
        while right < w - 1 && alpha(right + 1, cy) < 25 { right += 1 }

        let holeW = right - left + 1
        guard holeW >= w / 3 else { return nil }

        // Scan vertically off-center so Dynamic Island or punch-hole camera doesn't stop the scan prematurely.
        let sampleX1 = left + holeW / 4
        let sampleX2 = right - holeW / 4
        var top = cy
        while top > 0 && (alpha(sampleX1, top - 1) < 25 || alpha(sampleX2, top - 1) < 25) { top -= 1 }
        var bot = cy
        while bot < h - 1 && (alpha(sampleX1, bot + 1) < 25 || alpha(sampleX2, bot + 1) < 25) { bot += 1 }

        let holeH = bot - top + 1
        guard holeH >= h / 2 else { return nil }

        // Slight 1px bleed under inner bezel edge prevents hairline seams around curved OLED corners.
        let nx = CGFloat(max(0, left - 2)) / CGFloat(w)
        let nw = CGFloat(min(w - max(0, left - 2), holeW + 4)) / CGFloat(w)
        let nyBottom = CGFloat(max(0, h - 1 - bot - 2)) / CGFloat(h)
        let nh = CGFloat(min(h, holeH + 4)) / CGFloat(h)

        let rect = CGRect(
            x: bezelRect.minX + bezelRect.width * nx,
            y: bezelRect.minY + bezelRect.height * nyBottom,
            width: bezelRect.width * nw,
            height: bezelRect.height * nh
        )
        let cornerRadius: CGFloat = slug.hasPrefix("ipad") || slug.hasPrefix("galaxy-tab") || slug.contains("tablet") ? 10 : 18
        return (rect, cornerRadius)
    }

    private static func drawFallbackChassis(in cg: CGContext, rect: CGRect) {
        let outerPath = CGPath(roundedRect: rect, cornerWidth: 24, cornerHeight: 24, transform: nil)
        cg.saveGState()
        cg.addPath(outerPath)
        cg.setFillColor(NSColor(srgbRed: 0.10, green: 0.11, blue: 0.13, alpha: 1.0).cgColor)
        cg.fillPath()

        cg.addPath(outerPath)
        cg.setStrokeColor(NSColor(white: 1.0, alpha: 0.24).cgColor)
        cg.setLineWidth(2.0)
        cg.strokePath()
        cg.restoreGState()
    }

    private static func drawWallpaper(
        in cg: CGContext,
        rect: CGRect,
        cornerRadius: CGFloat,
        wallpaperImagePath: String?,
        primaryHex: String?,
        secondaryHex: String?
    ) {
        let clipPath = CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
        cg.saveGState()
        cg.addPath(clipPath)
        cg.clip()

        if let path = wallpaperImagePath, let wpImage = loadCGImage(at: path) {
            let drawRect = aspectFillRect(
                imageSize: CGSize(width: wpImage.width, height: wpImage.height),
                in: rect
            )
            cg.interpolationQuality = .high
            cg.draw(wpImage, in: drawRect)
        } else {
            let topColor = colorFromHex(primaryHex) ?? NSColor(srgbRed: 0.24, green: 0.36, blue: 0.78, alpha: 1.0)
            let bottomColor = colorFromHex(secondaryHex) ?? NSColor(srgbRed: 0.09, green: 0.14, blue: 0.32, alpha: 1.0)
            let space = CGColorSpaceCreateDeviceRGB()
            if let gradient = CGGradient(
                colorsSpace: space,
                colors: [bottomColor.cgColor, topColor.cgColor] as CFArray,
                locations: [0.0, 1.0]
            ) {
                cg.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: rect.minX, y: rect.minY),
                    end: CGPoint(x: rect.maxX, y: rect.maxY),
                    options: []
                )
            } else {
                cg.setFillColor(topColor.cgColor)
                cg.fill(rect)
            }

            let glowRect = CGRect(x: rect.midX - rect.width * 0.45, y: rect.midY, width: rect.width * 0.9, height: rect.width * 0.9)
            cg.setFillColor(NSColor(white: 1.0, alpha: 0.16).cgColor)
            cg.fillEllipse(in: glowRect)
        }

        cg.restoreGState()
    }

    private static func drawScreenCameraPill(in cg: CGContext, screenRect: CGRect, slug: String) {
        if slug.hasPrefix("ipad") || slug.hasPrefix("galaxy-tab") || slug.contains("tablet") { return }
        cg.saveGState()
        if slug.hasPrefix("iphone") && !slug.contains("duo") {
            let pillWidth = screenRect.width * 0.28
            let pillHeight: CGFloat = 6
            let pillRect = CGRect(
                x: screenRect.midX - pillWidth / 2,
                y: screenRect.maxY - pillHeight - 5,
                width: pillWidth,
                height: pillHeight
            )
            let path = CGPath(roundedRect: pillRect, cornerWidth: pillHeight / 2, cornerHeight: pillHeight / 2, transform: nil)
            cg.addPath(path)
            cg.setFillColor(NSColor(white: 0.04, alpha: 0.94).cgColor)
            cg.fillPath()
        } else {
            let dotSize: CGFloat = 5.5
            let dotRect = CGRect(
                x: screenRect.midX - dotSize / 2,
                y: screenRect.maxY - dotSize - 5,
                width: dotSize,
                height: dotSize
            )
            cg.setFillColor(NSColor(white: 0.05, alpha: 0.94).cgColor)
            cg.fillEllipse(in: dotRect)
        }
        cg.restoreGState()
    }

    private static func fallbackOpaqueAperture(for slug: String, in bezelRect: CGRect) -> (CGRect, CGFloat) {
        let insetX: CGFloat = (slug.hasPrefix("ipad") || slug.hasPrefix("galaxy-tab")) ? 0.06 : 0.05
        let insetY: CGFloat = (slug.hasPrefix("ipad") || slug.hasPrefix("galaxy-tab")) ? 0.06 : 0.035
        let rect = CGRect(
            x: bezelRect.minX + bezelRect.width * insetX,
            y: bezelRect.minY + bezelRect.height * insetY,
            width: bezelRect.width * (1 - insetX * 2),
            height: bezelRect.height * (1 - insetY * 2)
        )
        return (rect, 16)
    }

    private static func loadCGImage(at path: String) -> CGImage? {
        guard let nsImage = NSImage(contentsOfFile: path) else { return nil }
        var rect = CGRect(origin: .zero, size: nsImage.size)
        return nsImage.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }

    private static func aspectFitRect(imageSize: CGSize, in bounds: CGRect) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return bounds }
        let scale = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let w = imageSize.width * scale
        let h = imageSize.height * scale
        return CGRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
    }

    private static func aspectFillRect(imageSize: CGSize, in bounds: CGRect) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return bounds }
        let scale = max(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let w = imageSize.width * scale
        let h = imageSize.height * scale
        return CGRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
    }

    private static func colorFromHex(_ raw: String?) -> NSColor? {
        guard let raw else { return nil }
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") { cleaned.removeFirst() }
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else { return nil }
        let r = CGFloat((value >> 16) & 0xFF) / 255.0
        let g = CGFloat((value >> 8) & 0xFF) / 255.0
        let b = CGFloat(value & 0xFF) / 255.0
        return NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
    }

    private static func cleanupOldComposites(for prefix: String, keeping currentFile: String, in dir: URL) {
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return
        }
        for file in files where file.lastPathComponent.hasPrefix("\(prefix)-") && file.lastPathComponent != currentFile {
            try? FileManager.default.removeItem(at: file)
        }
    }
}
