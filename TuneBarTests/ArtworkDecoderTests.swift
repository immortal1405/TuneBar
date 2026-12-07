import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import TuneBar

struct ArtworkDecoderTests {
    @Test
    func downsamplingPreservesAspectRatioAndProducesATint() throws {
        let context = try #require(CGContext(
            data: nil, width: 576, height: 288, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(red: 0.7, green: 0.3, blue: 0.1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 576, height: 288))
        let original = try #require(context.makeImage())
        let png = NSMutableData()
        let output = try #require(CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(output, original, nil)
        try #require(CGImageDestinationFinalize(output))

        let artwork = try #require(ArtworkDecoder.decode(png as Data))
        let color = try #require(artwork.averageColor)
        #expect(artwork.image.width == 288)
        #expect(artwork.image.height == 144)
        #expect(abs(color.red - 0.7) < 0.05)
        #expect(abs(color.green - 0.3) < 0.05)
        let dominant = try #require(artwork.ambientColors.first)
        #expect(dominant.red > dominant.green)
        #expect(dominant.green > dominant.blue)
    }

    @Test
    func rejectsMissingInvalidAndOversizedData() {
        #expect(ArtworkDecoder.decode(Data()) == nil)
        #expect(ArtworkDecoder.decode(Data([0, 1, 2])) == nil)
        #expect(ArtworkDecoder.decode(Data(count: ArtworkDecoder.maximumBytes + 1)) == nil)
    }
}
