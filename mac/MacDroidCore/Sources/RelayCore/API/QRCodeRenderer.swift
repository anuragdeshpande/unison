import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Headless CoreImage QR code generator producing PNG bytes and base64 `data_url` strings
/// for SDUI v2 settings and CLI/API pairing responses without AppKit or SwiftUI dependencies.
public enum QRCodeRenderer {
    public static func pngData(for payload: String, scale: CGFloat = 6.0) -> Data? {
        guard !payload.isEmpty,
              let filter = CIFilter(name: "CIQRCodeGenerator") else {
            return nil
        }
        filter.setValue(Data(payload.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let outputImage = filter.outputImage else { return nil }

        let scaled = outputImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let context = CIContext(options: nil)
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }

        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return mutableData as Data
    }

    public static func dataURL(for payload: String, scale: CGFloat = 6.0) -> String? {
        guard let data = pngData(for: payload, scale: scale) else { return nil }
        return "data:image/png;base64,\(data.base64EncodedString())"
    }
}
