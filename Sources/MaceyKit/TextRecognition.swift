import Foundation
import ImageIO
import MaceyCore
import Vision

/// Reads the text and the QR codes in an image file.
public protocol TextRecognizing: Sendable {
    /// The text in the image file, one recognized line per line; "" when there is none. Throws when it
    /// cannot be read, or when a part of it cannot and the rest shows no text.
    func text(inImageAt url: URL) async throws -> String
    /// What each QR code in the image says, each payload once, top to bottom; [] when there is none. Throws
    /// when the image cannot be read, or when a part of it cannot and the rest shows no code. A payload can hold
    /// a password: never log or store one, only give it to `ImageCode(payload:)`.
    func codes(inImageAt url: URL) async throws -> [String]
}

/// One QR code as seen in one read of an image. `box` is in pixels of the image as read, with the origin at the
/// top left.
struct ImageCodeSighting: Equatable {
    var payload: String
    var box: CGRect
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

    // MARK: QR codes

    /// The longer side, in px, of the largest image Vision is given whole. A larger one costs memory: the whole
    /// read of an 8000 x 6000 image drawn at this size takes no more than its tiles do.
    static let wholeReadSide = 2_048

    public func codes(inImageAt url: URL) async throws -> [String] {
        try await Task.detached(priority: .utility) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = Self.image(from: source) else {
                throw Unreadable()
            }
            return try Self.codes(width: image.width, height: image.height) { tile, width, height in
                try Self.sightings(in: image, drawnAt: CGSize(width: width, height: height), tile: tile)
            }
        }.value
    }

    /// The payloads of the QR codes in an image `width` x `height` px. `read` gives the codes in one tile of the
    /// image drawn at the size it is passed, or in the whole image when `tile` is nil. A larger image than one
    /// tile is read whole and in tiles, at full size and at a half, a quarter and so on until it fits one tile:
    /// small codes show in the first tiles, codes the tiles cut in the later ones. A read that fails loses only
    /// its own codes; its error is thrown when no code was found at all.
    static func codes(
        width: Int, height: Int, read: (_ tile: CGRect?, _ width: Int, _ height: Int) throws -> [ImageCodeSighting]
    ) throws -> [String] {
        var failure: (any Error)?
        var seen: Set<String> = []
        var found: [ImageCodeSighting] = []
        func look(_ tile: CGRect?, _ drawnWidth: Int, _ drawnHeight: Int) {
            do {
                let scaleX = CGFloat(width) / CGFloat(drawnWidth), scaleY = CGFloat(height) / CGFloat(drawnHeight)
                for sighting in try read(tile, drawnWidth, drawnHeight) where seen.insert(sighting.payload).inserted {
                    let box = sighting.box.applying(CGAffineTransform(scaleX: scaleX, y: scaleY))
                    found.append(ImageCodeSighting(payload: sighting.payload, box: box))
                }
            } catch {
                failure = failure ?? error
            }
        }

        let longer = max(width, height)
        if longer <= wholeReadSide {
            look(nil, width, height)
        } else {
            look(nil, max(1, width * wholeReadSide / longer), max(1, height * wholeReadSide / longer))
        }
        if longer > ImageTextLayout.tileSide {
            var reduction = 1
            while true {
                let width = max(1, width / reduction), height = max(1, height / reduction)
                for tile in ImageTextLayout.tiles(width: width, height: height) { look(tile, width, height) }
                if max(width, height) <= ImageTextLayout.tileSide { break }
                reduction *= 2
            }
        }
        if found.isEmpty, let failure { throw failure }
        return found.sorted { ($0.box.midY, $0.box.midX) < ($1.box.midY, $1.box.midX) }.map(\.payload)
    }

    /// One request for the QR codes in `tile` of `image` drawn at `size`, or in all of it when `tile` is nil.
    private static func sightings(in image: CGImage, drawnAt size: CGSize, tile: CGRect?) throws -> [ImageCodeSighting] {
        let area = tile ?? CGRect(origin: .zero, size: size)
        let isDecodedImage = tile == nil && size == CGSize(width: image.width, height: image.height)
        guard let bitmap = isDecodedImage ? image : Self.bitmap(of: image, drawnAt: size, in: area) else {
            throw Unreadable()
        }
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try VNImageRequestHandler(cgImage: bitmap).perform([request])
        return (request.results ?? []).compactMap { observation in
            guard let payload = observation.payloadStringValue else { return nil }
            // Normalized to the area, with the origin at the bottom left.
            let box = observation.boundingBox
            return ImageCodeSighting(payload: payload, box: CGRect(
                x: area.minX + box.minX * area.width, y: area.minY + (1 - box.maxY) * area.height,
                width: box.width * area.width, height: box.height * area.height
            ))
        }
    }

    // MARK: Pixels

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
