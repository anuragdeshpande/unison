import AppKit
import CoreImage
import CryptoKit
import Foundation
import MacDroidCore
import RelayCore

/// Renders and caches a HiDPI portrait phone mockup PNG compositing an external
/// `jamesjingyi/mockup-device-frames` bezel (or thin titanium frame) with an
/// actively backlit, luminance-lifted live wallpaper so the display looks vivid and lit.
public enum PhoneMockupCompositor {
    private static let srgbSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    private static let ciContext = CIContext(options: [
        .useSoftwareRenderer: false,
        .workingColorSpace: srgbSpace,
        .outputColorSpace: srgbSpace,
    ])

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
            "v5",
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
        let width = 320
        let height = 640
        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let cg = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: srgb,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        let canvas = CGRect(x: 0, y: 0, width: width, height: height)
        cg.clear(canvas)

        if let path = mockupLocalPath, let bezelImage = loadCGImage(at: path) {
            let bezelRect = aspectFitRect(
                imageSize: CGSize(width: bezelImage.width, height: bezelImage.height),
                in: canvas.insetBy(dx: 8, dy: 8)
            )
            if let transparentScreen = detectTransparentScreenAperture(in: bezelImage, bezelRect: bezelRect, slug: slug) {
                drawWallpaper(
                    in: cg,
                    rect: transparentScreen.rect,
                    cornerRadius: transparentScreen.cornerRadius,
                    wallpaperImagePath: wallpaperImagePath,
                    primaryHex: primaryHex,
                    secondaryHex: secondaryHex
                )
                drawActiveDisplayGloss(in: cg, rect: transparentScreen.rect, cornerRadius: transparentScreen.cornerRadius)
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
                drawActiveDisplayGloss(in: cg, rect: screenRect, cornerRadius: screenRadius)
                drawScreenCameraPill(in: cg, screenRect: screenRect, slug: slug)
            }
        } else {
            let chassisRect = CGRect(x: 20, y: 12, width: CGFloat(width - 40), height: CGFloat(height - 24))
            drawFallbackChassis(in: cg, rect: chassisRect)
            let screenRect = chassisRect.insetBy(dx: 10, dy: 12)
            drawWallpaper(
                in: cg,
                rect: screenRect,
                cornerRadius: 36,
                wallpaperImagePath: wallpaperImagePath,
                primaryHex: primaryHex,
                secondaryHex: secondaryHex
            )
            drawActiveDisplayGloss(in: cg, rect: screenRect, cornerRadius: 36)
            drawScreenCameraPill(in: cg, screenRect: screenRect, slug: slug)
        }

        guard let outCG = cg.makeImage() else { return nil }
        let outRep = NSBitmapImageRep(cgImage: outCG)
        return outRep.representation(using: .png, properties: [:])
    }

    /// Gently lifts luminance on very dark wallpapers in sRGB while preserving accurate hue and saturation.
    static func brightenForActiveDisplay(_ image: CGImage) -> CGImage {
        let luma = averageLuminance(of: image)
        let exposureEV: Double
        let gammaPower: Double
        let vibrance: Double
        let saturation: Double
        if luma < 0.16 {
            exposureEV = 0.42
            gammaPower = 0.90
            vibrance = 0.18
            saturation = 1.10
        } else if luma < 0.35 {
            exposureEV = 0.18
            gammaPower = 0.96
            vibrance = 0.12
            saturation = 1.06
        } else {
            exposureEV = 0.05
            gammaPower = 1.0
            vibrance = 0.08
            saturation = 1.04
        }

        var working = CIImage(cgImage: image)
        if let exposureFilter = CIFilter(name: "CIExposureAdjust") {
            exposureFilter.setValue(working, forKey: kCIInputImageKey)
            exposureFilter.setValue(exposureEV, forKey: kCIInputEVKey)
            if let out = exposureFilter.outputImage { working = out }
        }
        if abs(gammaPower - 1.0) > 0.01, let gammaFilter = CIFilter(name: "CIGammaAdjust") {
            gammaFilter.setValue(working, forKey: kCIInputImageKey)
            gammaFilter.setValue(gammaPower, forKey: "inputPower")
            if let out = gammaFilter.outputImage { working = out }
        }
        if let vibFilter = CIFilter(name: "CIVibrance") {
            vibFilter.setValue(working, forKey: kCIInputImageKey)
            vibFilter.setValue(vibrance, forKey: "inputAmount")
            if let out = vibFilter.outputImage { working = out }
        }
        if let colorFilter = CIFilter(name: "CIColorControls") {
            colorFilter.setValue(working, forKey: kCIInputImageKey)
            colorFilter.setValue(saturation, forKey: kCIInputSaturationKey)
            colorFilter.setValue(1.02, forKey: kCIInputContrastKey)
            colorFilter.setValue(0.0, forKey: kCIInputBrightnessKey)
            if let out = colorFilter.outputImage { working = out }
        }

        let extent = CIImage(cgImage: image).extent
        return ciContext.createCGImage(working, from: extent, format: .RGBA8, colorSpace: srgbSpace) ?? image
    }

    private static func averageLuminance(of image: CGImage) -> Double {
        let sampleW = 24
        let sampleH = 24
        var pixels = [UInt8](repeating: 0, count: sampleW * sampleH * 4)
        let space = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(
            data: &pixels,
            width: sampleW,
            height: sampleH,
            bitsPerComponent: 8,
            bytesPerRow: sampleW * 4,
            space: space,
            bitmapInfo: bitmapInfo
        ) else {
            return 0.5
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: sampleW, height: sampleH))
        var sum = 0.0
        for idx in stride(from: 0, to: pixels.count, by: 4) {
            let r = Double(pixels[idx]) / 255.0
            let g = Double(pixels[idx + 1]) / 255.0
            let b = Double(pixels[idx + 2]) / 255.0
            sum += 0.2126 * r + 0.7152 * g + 0.0722 * b
        }
        return sum / Double(sampleW * sampleH)
    }

    private static func drawActiveDisplayGloss(in cg: CGContext, rect: CGRect, cornerRadius: CGFloat) {
        let clipPath = CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
        // Crisp illuminated edge inside bezel without milky screen washout.
        cg.saveGState()
        cg.addPath(clipPath)
        cg.setStrokeColor(CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.24))
        cg.setLineWidth(1.5)
        cg.strokePath()
        cg.restoreGState()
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

        let sampleX1 = left + holeW / 4
        let sampleX2 = right - holeW / 4
        var top = cy
        while top > 0 && (alpha(sampleX1, top - 1) < 25 || alpha(sampleX2, top - 1) < 25) { top -= 1 }
        var bot = cy
        while bot < h - 1 && (alpha(sampleX1, bot + 1) < 25 || alpha(sampleX2, bot + 1) < 25) { bot += 1 }

        let holeH = bot - top + 1
        guard holeH >= h / 2 else { return nil }

        let nx = CGFloat(max(0, left - 3)) / CGFloat(w)
        let nw = CGFloat(min(w - max(0, left - 3), holeW + 6)) / CGFloat(w)
        let nyBottom = CGFloat(max(0, h - 1 - bot - 3)) / CGFloat(h)
        let nh = CGFloat(min(h, holeH + 6)) / CGFloat(h)

        let rect = CGRect(
            x: bezelRect.minX + bezelRect.width * nx,
            y: bezelRect.minY + bezelRect.height * nyBottom,
            width: bezelRect.width * nw,
            height: bezelRect.height * nh
        )
        let cornerRadius: CGFloat = slug.hasPrefix("ipad") || slug.hasPrefix("galaxy-tab") || slug.contains("tablet") ? 18 : 34
        return (rect, cornerRadius)
    }

    private static func drawFallbackChassis(in cg: CGContext, rect: CGRect) {
        let outerPath = CGPath(roundedRect: rect, cornerWidth: 44, cornerHeight: 44, transform: nil)
        cg.saveGState()
        cg.addPath(outerPath)
        cg.setFillColor(NSColor(srgbRed: 0.14, green: 0.15, blue: 0.18, alpha: 1.0).cgColor)
        cg.fillPath()

        cg.addPath(outerPath)
        cg.setStrokeColor(NSColor(white: 1.0, alpha: 0.34).cgColor)
        cg.setLineWidth(3.0)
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

        if let path = wallpaperImagePath, let rawImage = loadCGImage(at: path) {
            let wpImage = brightenForActiveDisplay(rawImage)
            let drawRect = aspectFillRect(
                imageSize: CGSize(width: wpImage.width, height: wpImage.height),
                in: rect
            )
            cg.interpolationQuality = .high
            cg.draw(wpImage, in: drawRect)
        } else {
            let topColor = colorFromHex(primaryHex) ?? NSColor(srgbRed: 0.28, green: 0.48, blue: 0.94, alpha: 1.0)
            let bottomColor = colorFromHex(secondaryHex) ?? NSColor(srgbRed: 0.12, green: 0.20, blue: 0.45, alpha: 1.0)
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
            cg.setFillColor(NSColor(white: 1.0, alpha: 0.24).cgColor)
            cg.fillEllipse(in: glowRect)
        }

        cg.restoreGState()
    }

    private static func drawScreenCameraPill(in cg: CGContext, screenRect: CGRect, slug: String) {
        if slug.hasPrefix("ipad") || slug.hasPrefix("galaxy-tab") || slug.contains("tablet") { return }
        cg.saveGState()
        if slug.hasPrefix("iphone") && !slug.contains("duo") {
            let pillWidth = screenRect.width * 0.28
            let pillHeight: CGFloat = 12
            let pillRect = CGRect(
                x: screenRect.midX - pillWidth / 2,
                y: screenRect.maxY - pillHeight - 10,
                width: pillWidth,
                height: pillHeight
            )
            let path = CGPath(roundedRect: pillRect, cornerWidth: pillHeight / 2, cornerHeight: pillHeight / 2, transform: nil)
            cg.addPath(path)
            cg.setFillColor(NSColor(white: 0.04, alpha: 0.94).cgColor)
            cg.fillPath()
        } else {
            let dotSize: CGFloat = 11
            let dotRect = CGRect(
                x: screenRect.midX - dotSize / 2,
                y: screenRect.maxY - dotSize - 10,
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
        return (rect, 32)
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
