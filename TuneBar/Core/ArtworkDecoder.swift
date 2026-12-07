import CoreGraphics
import Foundation
import ImageIO

struct TrackArtwork: Sendable {
    let image: CGImage
    let averageColor: RGB?

    struct RGB: Equatable, Sendable {
        let red: Double
        let green: Double
        let blue: Double
    }
}

enum ArtworkDecoder {
    static let maximumBytes = 12 * 1_024 * 1_024
    static let thumbnailPixels = 288

    static func canRead(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        return CGImageSourceGetType(source) != nil
    }

    static func decode(_ data: Data) -> TrackArtwork? {
        guard !data.isEmpty, data.count <= maximumBytes,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let metadata = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = metadata[kCGImagePropertyPixelWidth] as? Int,
              let height = metadata[kCGImagePropertyPixelHeight] as? Int,
              (1...12_000).contains(width), (1...12_000).contains(height) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: thumbnailPixels,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return TrackArtwork(image: image, averageColor: averageColor(of: image))
    }

    private static func averageColor(of image: CGImage) -> TrackArtwork.RGB? {
        var pixel = [UInt8](repeating: 0, count: 4)
        let didRender = pixel.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        guard didRender, pixel[3] > 0 else { return nil }
        let alpha = Double(pixel[3])
        return TrackArtwork.RGB(red: Double(pixel[0]) / alpha, green: Double(pixel[1]) / alpha, blue: Double(pixel[2]) / alpha)
    }
}
