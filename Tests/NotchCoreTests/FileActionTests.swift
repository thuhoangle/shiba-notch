import CoreGraphics
import CoreText
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import NotchCore

struct FileActionTests {
    private let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("file-action-\(UUID().uuidString.prefix(8))")

    /// A noisy picture, so lossy formats have something to throw away.
    private func image(
        _ name: String, width: Int = 64, height: Int = 32, alpha: Bool = false,
        orientation: Int? = nil, quality: Double? = nil
    ) throws -> URL {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let info = alpha
            ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info))
        var generator = SystemRandomNumberGenerator()
        for x in 0..<width {
            for y in 0..<height {
                context.setFillColor(
                    red: .random(in: 0...1, using: &generator), green: CGFloat(x) / 64,
                    blue: CGFloat(y) / 32, alpha: alpha && x < width / 2 ? 0 : 1)
                context.fill(CGRect(x: x, y: y, width: 1, height: 1))
            }
        }
        let picture = try #require(context.makeImage())
        let url = root.appendingPathComponent(name)
        let type = try #require(UTType(filenameExtension: url.pathExtension))
        let destination = try #require(CGImageDestinationCreateWithURL(
            url as CFURL, type.identifier as CFString, 1, nil))
        var properties: [CFString: Any] = [:]
        if let orientation { properties[kCGImagePropertyOrientation] = orientation }
        if let quality { properties[kCGImageDestinationLossyCompressionQuality] = quality }
        CGImageDestinationAddImage(destination, picture, properties as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    private func pixelSize(_ url: URL) throws -> (Int, Int) {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let properties = try #require(
            CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        return (
            properties[kCGImagePropertyPixelWidth] as? Int ?? 0,
            properties[kCGImagePropertyPixelHeight] as? Int ?? 0)
    }

    private func type(_ url: URL) throws -> String? {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        return CGImageSourceGetType(source) as String?
    }

    @Test func onlyAirDropTakesFilesThatAreNotImages() {
        let text = URL(fileURLWithPath: "/tmp/notes.txt")
        let photo = URL(fileURLWithPath: "/tmp/photo.PNG")
        #expect(FileAction.airDrop.accepts([text]))
        #expect(!FileAction.compress.accepts([text, photo]))
        #expect(FileAction.compress.accepts([photo]))
        #expect(!FileAction.resize.accepts([]))
        #expect(!FileAction.convert.accepts([URL(fileURLWithPath: "/tmp/logo.svg")]))
    }

    @Test func convertWritesBesideTheOriginalUnderItsName() async throws {
        let png = try image("shot.png")
        let outcome = await FileActionRunner.run(.convert, choice: .format(.jpeg), on: [png])
        #expect(outcome.failures.isEmpty)
        let made = try #require(outcome.made.first)
        #expect(made.lastPathComponent == "shot.jpg")
        #expect(made.deletingLastPathComponent() == png.deletingLastPathComponent())
        #expect(try type(made) == UTType.jpeg.identifier)
    }

    @Test func convertNeverOverwritesATakenName() async throws {
        let png = try image("shot.png")
        try Data("keep".utf8).write(to: root.appendingPathComponent("shot.jpg"))
        let outcome = await FileActionRunner.run(.convert, choice: .format(.jpeg), on: [png])
        #expect(outcome.made.map(\.lastPathComponent) == ["shot 2.jpg"])
        let kept = try Data(contentsOf: root.appendingPathComponent("shot.jpg"))
        #expect(kept == Data("keep".utf8))
    }

    @Test func convertToTheSameFormatFails() async throws {
        let png = try image("shot.png")
        let outcome = await FileActionRunner.run(.convert, choice: .format(.png), on: [png])
        #expect(outcome.made.isEmpty)
        #expect(outcome.failures.first?.reason == FileActionError.sameFormat("PNG")
            .errorDescription)
    }

    @Test func resizeScalesEachSide() async throws {
        let png = try image("big.png", width: 200, height: 100)
        let outcome = await FileActionRunner.run(.resize, choice: .scale(0.5), on: [png])
        let made = try #require(outcome.made.first)
        #expect(made.lastPathComponent == "big (50%).png")
        let (width, height) = try pixelSize(made)
        #expect(width == 100)
        #expect(height == 50)
    }

    /// Orientation 6 means "rotate 90° to show": the result must come out portrait.
    @Test func resizeAppliesTheOrientation() async throws {
        let jpeg = try image("phone.jpg", width: 200, height: 100, orientation: 6)
        let outcome = await FileActionRunner.run(.resize, choice: .scale(0.5), on: [jpeg])
        let (width, height) = try pixelSize(try #require(outcome.made.first))
        #expect(width == 50)
        #expect(height == 100)
    }

    @Test func compressKeepsTransparencyInHEICWhenItCan() async throws {
        let png = try image("cutout.png", width: 256, height: 256, alpha: true)
        let outcome = await FileActionRunner.run(.compress, on: [png])
        let made = try #require(outcome.made.first)
        let heic = ImageFileFormat.writable.contains(.heic)
        #expect(made.lastPathComponent == (heic ? "cutout (compressed).heic"
            : "cutout (compressed).jpg"))
    }

    /// Saved at a quality below the one Compress uses, so saving it again only grows it.
    @Test func compressThatSavesNothingLeavesNoFile() async throws {
        let jpeg = try image("tiny.jpg", quality: 0.05)
        let outcome = await FileActionRunner.run(.compress, on: [jpeg])
        #expect(outcome.made.isEmpty)
        #expect(outcome.failures.first?.reason == FileActionError.notSmaller.errorDescription)
        let left = try FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(left == ["tiny.jpg"])
    }

    @Test func makePDFPutsEveryImageOnItsOwnPage() async throws {
        let first = try image("a.png")
        let second = try image("b.png")
        let outcome = await FileActionRunner.run(.makePDF, on: [first, second])
        let made = try #require(outcome.made.first)
        #expect(made.lastPathComponent == "a and 1 more.pdf")
        let pdf = try #require(CGPDFDocument(made as CFURL))
        #expect(pdf.numberOfPages == 2)
    }

    @Test func aFileThatIsNotAnImageFailsWithItsName() async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let fake = root.appendingPathComponent("fake.png")
        try Data("not a png".utf8).write(to: fake)
        let good = try image("good.png")
        let outcome = await FileActionRunner.run(.convert, choice: .format(.jpeg), on: [fake, good])
        #expect(outcome.failures.map(\.name) == ["fake.png"])
        #expect(outcome.made.map(\.lastPathComponent) == ["good.jpg"])
    }

    @Test func aPictureWithNoWordsHasNoText() async throws {
        let png = try image("noise.png")
        let outcome = await FileActionRunner.run(.extractText, on: [png])
        #expect(outcome.text == nil)
        #expect(outcome.failures.first?.reason == FileActionError.noText.errorDescription)
    }

    @Test func anUnwritableFolderIsReported() async throws {
        let png = try image("locked.png")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root.path)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: root.path)
        }
        let outcome = await FileActionRunner.run(.convert, choice: .format(.jpeg), on: [png])
        #expect(outcome.failures.first?.reason == FileActionError.cantWrite.errorDescription)
    }

    /// A JPEG phone photo turned to PNG, which has no orientation tag, must come out portrait.
    @Test func convertToPNGAppliesTheOrientation() async throws {
        let jpeg = try image("portrait.jpg", width: 200, height: 100, orientation: 6)
        let outcome = await FileActionRunner.run(.convert, choice: .format(.png), on: [jpeg])
        let (width, height) = try pixelSize(try #require(outcome.made.first))
        #expect(width == 100)
        #expect(height == 200)
    }

    /// The see-through left half turns white, not black, in a JPEG.
    @Test func transparencyBecomesWhiteInJPEG() async throws {
        let png = try image("logo.png", width: 64, height: 64, alpha: true)
        let outcome = await FileActionRunner.run(.convert, choice: .format(.jpeg), on: [png])
        let made = try #require(outcome.made.first)
        let source = try #require(CGImageSourceCreateWithURL(made as CFURL, nil))
        let picture = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let context = try #require(CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(picture, in: CGRect(x: 0, y: 0, width: 64, height: 64))
        let pixel = try #require(context.data?.assumingMemoryBound(to: UInt8.self))
        #expect(pixel[0] > 240 && pixel[1] > 240 && pixel[2] > 240)
    }

    @Test func aCancelledActionMakesNothing() async throws {
        let png = try image("late.png")
        let task = Task { await FileActionRunner.run(.makePDF, on: [png]) }
        task.cancel()
        let outcome = await task.value
        #expect(outcome.made.isEmpty)
        #expect(outcome.wasCancelled)
        #expect(outcome.failures.isEmpty)
    }

    @Test func makePDFNamesTheImageThatFailed() async throws {
        let good = try image("good.png")
        let fake = root.appendingPathComponent("broken.png")
        try Data("nope".utf8).write(to: fake)
        let outcome = await FileActionRunner.run(.makePDF, on: [good, fake])
        #expect(outcome.made.isEmpty)
        #expect(outcome.failures.map(\.name) == ["broken.png"])
    }

    /// Black words on white, drawn with the system font.
    private func textImage(_ name: String, _ text: String) throws -> URL {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let width = 1400
        let height = 200
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let font = CTFontCreateWithName("Helvetica" as CFString, 72, nil)
        let black = CGColor(red: 0, green: 0, blue: 0, alpha: 1)
        let attributed = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): black,
        ])
        context.textPosition = CGPoint(x: 40, y: 70)
        CTLineDraw(CTLineCreateWithAttributedString(attributed), context)
        let picture = try #require(context.makeImage())
        let url = root.appendingPathComponent(name)
        let destination = try #require(CGImageDestinationCreateWithURL(
            url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, picture, nil)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    @Test func copyTextReadsVietnamese() async throws {
        let png = try textImage("note.png", "Xin chào thế giới")
        let outcome = await FileActionRunner.run(.extractText, on: [png])
        let text = try #require(outcome.text)
        #expect(text.localizedCaseInsensitiveContains("chào"))
        #expect(outcome.made.map(\.lastPathComponent) == ["note.txt"])
        let saved = try String(contentsOf: try #require(outcome.made.first), encoding: .utf8)
        #expect(saved == text)
    }
}
