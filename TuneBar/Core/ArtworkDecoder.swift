import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO

struct TrackArtwork: Sendable {
    let image: CGImage
    let averageColor: RGB?
    let ambientColors: [RGB]

    struct RGB: Equatable, Sendable {
        let red: Double
        let green: Double
        let blue: Double
    }
}

enum ArtworkDecoder {
    static let maximumBytes = 12 * 1_024 * 1_024
    static let thumbnailPixels = 288
    private static let context = CIContext(options: [.cacheIntermediates: false])

    static func canRead(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        return CGImageSourceGetType(source) != nil
    }

    static func decode(_ data: Data) -> TrackArtwork? {
        thumbnail(data).map(addingPalette)
    }

    static func thumbnail(_ data: Data) -> TrackArtwork? {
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
        return TrackArtwork(image: image, averageColor: averageColor(of: image), ambientColors: [])
    }

    static func addingPalette(_ artwork: TrackArtwork) -> TrackArtwork {
        TrackArtwork(image: artwork.image, averageColor: artwork.averageColor, ambientColors: palette(of: artwork.image))
    }

    private static func palette(of image: CGImage) -> [TrackArtwork.RGB] {
        let size = Double(max(image.width, image.height))
        let scale = min(1, 48 / size)
        let sample = CIImage(cgImage: image).transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let filter = CIFilter.kMeans()
        filter.inputImage = sample
        filter.extent = sample.extent
        filter.count = 3
        filter.perceptual = true
        guard let output = filter.outputImage,
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return [] }
        let bytesPerPalette = 12
        func pixels(_ image: CIImage) -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: bytesPerPalette)
            bytes.withUnsafeMutableBytes { buffer in
                guard let base = buffer.baseAddress else { return }
                context.render(image, toBitmap: base, rowBytes: bytesPerPalette,
                               bounds: output.extent, format: .RGBA8, colorSpace: colorSpace)
            }
            return bytes
        }
        let weights = pixels(output)
        let colors = pixels(output.settingAlphaOne(in: output.extent))
        return [0, 4, 8].filter { weights[$0 + 3] > 0 }
            .sorted { weights[$0 + 3] > weights[$1 + 3] }.prefix(2).map { offset in
                TrackArtwork.RGB(red: Double(colors[offset]) / 255, green: Double(colors[offset + 1]) / 255,
                                 blue: Double(colors[offset + 2]) / 255)
            }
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
