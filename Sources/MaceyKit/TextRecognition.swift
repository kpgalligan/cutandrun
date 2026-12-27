import Foundation
import ImageIO
import MaceyCore
import Vision

/// Reads the text in an image file.
public protocol TextRecognizing: Sendable {
    /// The text in the image file, one recognized line per line; "" when there is none. Throws when it
    /// cannot be read, or when a part of it cannot and the rest shows no text.
    func text(inImageAt url: URL) async throws -> String
}

/// Reads text with Apple's Vision on this Mac. The image is read in overlapping tiles of at most
/// `ImageTextLayout.tileSide` px, because Vision misses small text in a large image, and `ImageTextLayout` puts the
/// lines back together.
public struct VisionTextRecognizer: TextRecognizing {
    private struct Unreadable: Error {}

    public init() {}

    /// Images with more pixels are decoded at a half, a quarter or an eighth of their size, so that the
    /// decoded image stays under about 190 MB.
    static let maxPixels = 48_000_000

    public func text(inImageAt url: URL) async throws -> String {
        try await Task.detached(priority: .utility) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = Self.image(from: source) else {
                throw Unreadable()
            }
            return try Self.text(width: image.width, height: image.height) { tile, width, height in
                try Self.fragments(of: image, drawnAt: CGSize(width: width, height: height), in: tile)
            }
        }.value
    }

    /// The text of an image `width` x `height` px. `read` gives the lines in one tile of the image drawn at
    /// the size it is passed. A tile that fails loses only its own lines; its error is thrown when no text was
    /// found at all, so "" means that every tile was read.
    static func text(
        width: Int, height: Int, read: (_ tile: CGRect, _ width: Int, _ height: Int) throws -> [ImageTextFragment]
    ) throws -> String {
        var failure: (any Error)?
        func pass(reducedBy reduction: Int) -> ImageTextPass {
            let width = max(1, width / reduction), height = max(1, height / reduction)
            var fragments: [ImageTextFragment] = []
            for tile in ImageTextLayout.tiles(width: width, height: height) {
                do {
                    fragments += try read(tile, width, height)
                } catch {
                    failure = failure ?? error
                }
            }
            return ImageTextPass(fragments: fragments, width: width, height: height)
        }
        let fullSize = pass(reducedBy: 1)
        let reduced = ImageTextLayout.wantsReducedRead(after: fullSize) ? pass(reducedBy: ImageTextLayout.reduction) : nil
        let text = ImageTextLayout.lines(fullSize: fullSize, reduced: reduced).joined(separator: "\n")
        if text.isEmpty, let failure { throw failure }
        return text
    }

    /// The decoded image. nil when it cannot be decoded or is too large even at an eighth of its size.
    private static func image(from source: CGImageSource) -> CGImage? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0 else { return nil }
        var factor = 1
        while width * height / (factor * factor) > maxPixels {
            guard factor < 8 else { return nil }
            factor *= 2
        }
        var options: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true]
        // ImageIO subsamples while it decodes, so the full-size image is never in memory.
        if factor > 1 { options[kCGImageSourceSubsampleFactor] = factor }
        return CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
    }

    /// One accurate request for `tile` of `image` drawn at `size`. The tile is drawn into a bitmap of its own:
    /// Vision then copies a tile and not the whole image, and never sees `CGImage.cropping(to:)`, which
    /// crashed Core Image.
    private static func fragments(of image: CGImage, drawnAt size: CGSize, in tile: CGRect) throws -> [ImageTextFragment] {
        guard let bitmap = Self.bitmap(of: image, drawnAt: size, in: tile) else { throw Unreadable() }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        try VNImageRequestHandler(cgImage: bitmap).perform([request])
        return (request.results ?? []).compactMap { observation in
            guard let text = observation.topCandidates(1).first?.string else { return nil }
            // Normalized to the tile, with the origin at the bottom left.
            let box = observation.boundingBox
            return ImageTextFragment(
                text: text,
                box: CGRect(x: tile.minX + box.minX * tile.width, y: tile.minY + (1 - box.maxY) * tile.height,
                            width: box.width * tile.width, height: box.height * tile.height),
                tile: tile
            )
        }
    }

    /// `tile` (top-left origin) of `image` drawn at `size`, as an 8-bit sRGB bitmap.
    private static func bitmap(of image: CGImage, drawnAt size: CGSize, in tile: CGRect) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: Int(tile.width), height: Int(tile.height), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        // The context's origin is at the bottom left: move the image so that the tile lands on it.
        context.draw(image, in: CGRect(x: -tile.minX, y: tile.maxY - size.height, width: size.width, height: size.height))
        return context.makeImage()
    }
}
