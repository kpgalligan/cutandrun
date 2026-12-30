import AppKit
import CoreImage
import Foundation
import MaceyCore
@testable import MaceyKit
import Testing

extension VisionTests {
    /// Runs Apple's Vision on QR codes made here, and the logic around it on stubbed reads.
    struct CodeRecognitionTests {
        // MARK: Images

        /// A QR code of `text`, one pixel per module with no margin.
        private func qr(_ text: String) throws -> CGImage {
            let filter = try #require(CIFilter(name: "CIQRCodeGenerator"))
            filter.setValue(Data(text.utf8), forKey: "inputMessage")
            filter.setValue("M", forKey: "inputCorrectionLevel")
            let output = try #require(filter.outputImage)
            return try #require(CIContext().createCGImage(output, from: output.extent))
        }

        /// Draws `codes` at their squares (top-left origin) and `lines` in 24 pt on a white image, and gives the file
        /// to `body`. Every code gets at least 4 px per module.
        private func withImage<Result>(
            width: Int, height: Int, codes: [(text: String, at: CGRect)] = [], lines: [String] = [],
            _ body: (URL) async throws -> Result
        ) async throws -> Result {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("MaceyCode-\(UUID().uuidString).png")
            try draw(width: width, height: height, codes: codes, lines: lines).write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            return try await body(url)
        }

        private func draw(width: Int, height: Int, codes: [(text: String, at: CGRect)], lines: [String]) throws -> Data {
            let rep = try #require(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            ))
            let context = try #require(NSGraphicsContext(bitmapImageRep: rep))
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = context
            NSColor.white.setFill()
            NSRect(x: 0, y: 0, width: width, height: height).fill()
            for (index, line) in lines.enumerated() {
                (line as NSString).draw(
                    at: NSPoint(x: 30, y: height - 60 - 36 * index), withAttributes: [.font: NSFont.systemFont(ofSize: 24)]
                )
            }
            context.cgContext.interpolationQuality = .none
            for code in codes {
                let image = try qr(code.text)
                #expect(code.at.width / CGFloat(image.width) >= 4)
                // White around the code, over any text.
                NSRect(x: code.at.minX - 20, y: CGFloat(height) - code.at.maxY - 20,
                       width: code.at.width + 40, height: code.at.height + 40).fill()
                context.cgContext.draw(image, in: CGRect(
                    x: code.at.minX, y: CGFloat(height) - code.at.maxY, width: code.at.width, height: code.at.height
                ))
            }
            context.flushGraphics()
            return try #require(rep.representation(using: .png, properties: [:]))
        }

        private func square(_ x: CGFloat, _ y: CGFloat, _ side: CGFloat) -> CGRect {
            CGRect(x: x, y: y, width: side, height: side)
        }

        // MARK: Vision

        @Test(arguments: [
            // A small one, a large one, and one that the full-size tiles cut.
            (3_456, 2_234, CGRect(x: 2_900, y: 1_900, width: 120, height: 120)),
            (3_456, 2_234, CGRect(x: 900, y: 300, width: 1_600, height: 1_600)),
            (3_456, 2_234, CGRect(x: 700, y: 600, width: 400, height: 400)),
            (1_200, 9_000, CGRect(x: 500, y: 6_000, width: 150, height: 150)),
        ])
        func readsACodeAmongText(width: Int, height: Int, at: CGRect) async throws {
            let lines = (0..<40).map { "Harbour report \($0) mentions lighthouse paint and silver anchors near the village" }
            let payload = "https://example.com/a"
            let codes = try await withImage(width: width, height: height, codes: [(payload, at)], lines: lines) {
                try await VisionTextRecognizer().codes(inImageAt: $0)
            }
            #expect(codes == [payload])
        }

        @Test func readsEveryCodeOnceFromTheTop() async throws {
            let drawn: [(text: String, at: CGRect)] = [
                ("third", square(1_800, 1_100, 700)), ("first", square(2_500, 100, 120)), ("second", square(200, 500, 300)),
                ("fourth", square(100, 1_950, 150)), ("second", square(3_000, 1_900, 200)),
            ]
            let codes = try await withImage(width: 3_456, height: 2_234, codes: drawn) {
                try await VisionTextRecognizer().codes(inImageAt: $0)
            }
            #expect(codes == ["first", "second", "third", "fourth"])
        }

        @Test func textOnlyHasNoCodes() async throws {
            let codes = try await withImage(width: 1_500, height: 900, lines: ["zanzibar harbour meeting", "https://example.com"]) {
                try await VisionTextRecognizer().codes(inImageAt: $0)
            }
            #expect(codes.isEmpty)
        }

        @Test func aGarbageFileThrows() async throws {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("MaceyCode-\(UUID().uuidString).png")
            try Data((0..<4_096).map { UInt8(truncatingIfNeeded: $0 &* 31) }).write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            await #expect(throws: (any Error).self) { try await VisionTextRecognizer().codes(inImageAt: url) }
        }

        // MARK: Passes

        private struct ReadFailed: Error {}

        private struct Read: Equatable {
            var tile: CGRect?
            var width: Int
            var height: Int
        }

        private func reads(width: Int, height: Int) throws -> [Read] {
            var reads: [Read] = []
            let codes = try VisionTextRecognizer.codes(width: width, height: height) { tile, width, height in
                reads.append(Read(tile: tile, width: width, height: height))
                return []
            }
            #expect(codes.isEmpty)
            return reads
        }

        @Test func anImageOfOneTileIsReadOnce() throws {
            #expect(try reads(width: 1_024, height: 1_024) == [Read(width: 1_024, height: 1_024)])
            #expect(try reads(width: 3, height: 2) == [Read(width: 3, height: 2)])
        }

        @Test func largerImagesAreReadWholeAndInTilesDownToOne() throws {
            for (width, height, whole, sizes) in [
                (1_025, 10, (1_025, 10), [(1_025, 10), (512, 5)]),
                (2_048, 1_500, (2_048, 1_500), [(2_048, 1_500), (1_024, 750)]),
                (3_456, 2_234, (2_048, 1_323), [(3_456, 2_234), (1_728, 1_117), (864, 558)]),
                (8_000, 6_000, (2_048, 1_536), [(8_000, 6_000), (4_000, 3_000), (2_000, 1_500), (1_000, 750)]),
                (1_200, 9_000, (273, 2_048), [(1_200, 9_000), (600, 4_500), (300, 2_250), (150, 1_125), (75, 562)]),
                (1, 9_000, (1, 2_048), [(1, 9_000), (1, 4_500), (1, 2_250), (1, 1_125), (1, 562)]),
            ] {
                let expected = [Read(width: whole.0, height: whole.1)] + sizes.flatMap { width, height in
                    ImageTextLayout.tiles(width: width, height: height).map { Read(tile: $0, width: width, height: height) }
                }
                #expect(try reads(width: width, height: height) == expected)
            }
        }

        @Test func noReadIsLargerThanTheLimit() throws {
            for (width, height) in [(8_000, 6_000), (2_049, 2_049), (48_000, 1_000)] {
                for read in try reads(width: width, height: height) {
                    let size = read.tile?.size ?? CGSize(width: read.width, height: read.height)
                    #expect(max(size.width, size.height) <= CGFloat(VisionTextRecognizer.wholeReadSide))
                }
            }
        }

        // MARK: Order and failures

        /// Codes of a 4096 x 2048 image: the whole read is at half size.
        private func codes(
            whole: [ImageCodeSighting] = [], fullSize: [ImageCodeSighting] = [], reduced: [ImageCodeSighting] = [],
            failing: (_ tile: CGRect?, _ width: Int) -> Bool = { _, _ in false }
        ) throws -> [String] {
            try VisionTextRecognizer.codes(width: 4_096, height: 2_048) { tile, width, _ in
                if failing(tile, width) { throw ReadFailed() }
                guard let tile else { return whole }
                let all = width == 4_096 ? fullSize : width == 2_048 ? reduced : []
                return all.filter { tile.contains($0.box) }
            }
        }

        private func code(_ payload: String, _ x: CGFloat, _ y: CGFloat, _ side: CGFloat = 100) -> ImageCodeSighting {
            ImageCodeSighting(payload: payload, box: square(x, y, side))
        }

        @Test func codesAreOrderedByWhereTheyWereFirstSeen() throws {
            // In full-size pixels: a at y 1000, b at 900, c at 1100, d beside a.
            #expect(try codes(
                whole: [code("a", 500, 500, 0)], fullSize: [code("b", 10, 900, 0), code("a", 0, 0)], reduced: [code("c", 5, 550, 0)]
            ) == ["b", "a", "c"])
            #expect(try codes(whole: [code("a", 500, 500), code("d", 100, 500)]) == ["d", "a"])
        }

        @Test func repeatsAreReturnedOnce() throws {
            #expect(try codes(
                whole: [code("a", 0, 0), code("a", 900, 900), code("b", 0, 500)], fullSize: [code("b", 0, 1_000), code("a", 0, 0)]
            ) == ["a", "b"])
        }

        @Test func aFailedReadLosesOnlyItsOwnCodes() throws {
            let whole = [code("a", 0, 0)], fullSize = [code("b", 0, 1_000)]
            #expect(try codes(whole: whole, fullSize: fullSize) { tile, _ in tile == nil } == ["b"])
            #expect(try codes(whole: whole, fullSize: fullSize) { tile, _ in tile != nil } == ["a"])
            #expect(throws: ReadFailed.self) { try codes { tile, width in tile?.minX == 0 && width == 2_048 } }
            #expect(throws: ReadFailed.self) { try codes(whole: whole) { _, _ in true } }
            #expect(try codes() == [])
        }
    }
}
