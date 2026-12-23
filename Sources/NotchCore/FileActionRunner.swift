import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// What an action made, and what it could not do.
public struct FileActionOutcome: Equatable, Sendable {
    public var made: [URL] = []
    public var failures: [ShelfFileFailure] = []
    /// Text read by Copy text, for the clipboard.
    public var text: String?
    public var wasCancelled = false

    public init() {}
}

public enum FileActionError: LocalizedError, Equatable {
    case unreadable
    case sameFormat(String)
    case notSmaller
    case noSubject
    case noText
    case cantWrite

    public var errorDescription: String? {
        switch self {
        case .unreadable: "it isn't an image ShibaNotch can read"
        case .sameFormat(let format): "it is already a \(format)"
        case .notSmaller: "it is already as small as it gets, so nothing was saved"
        case .noSubject: "no subject stood out from the background"
        case .noText: "no text was found in it"
        case .cantWrite: "its folder can't be written to"
        }
    }
}

/// Runs the image actions. Every result is written under a hidden name in the original's
/// folder and renamed to a free name once whole, so nothing is ever overwritten.
public enum FileActionRunner {
    static let compressQuality = 0.6
    static let convertQuality = 0.85

    @concurrent
    public static func run(
        _ action: FileAction, choice: FileActionChoice? = nil, on files: [URL]
    ) async -> FileActionOutcome {
        var outcome = FileActionOutcome()
        if action == .makePDF {
            record(in: &outcome, file: nil) { try makePDF(files) }
            return outcome
        }
        var texts: [String] = []
        for file in files {
            if Task.isCancelled {
                outcome.wasCancelled = true
                break
            }
            record(in: &outcome, file: file) {
                switch (action, choice) {
                case (.convert, .format(let format)?): return try convert(file, to: format)
                case (.resize, .scale(let scale)?): return try resize(file, scale: scale)
                case (.compress, _): return try compress(file)
                case (.removeBackground, _): return try removeBackground(file)
                case (.extractText, _):
                    let (url, text) = try extractText(file)
                    texts.append(text)
                    return url
                default: throw FileActionError.unreadable
                }
            }
        }
        if !texts.isEmpty { outcome.text = texts.joined(separator: "\n\n") }
        return outcome
    }

    /// `file` names a failure; Make PDF passes nil and names the image itself.
    private static func record(
        in outcome: inout FileActionOutcome, file: URL?, _ work: () throws -> URL
    ) {
        do {
            outcome.made.append(try work())
        } catch is CancellationError {
            outcome.wasCancelled = true
        } catch let failure as ShelfFileFailure {
            outcome.failures.append(failure)
        } catch {
            let name = file?.lastPathComponent ?? "the files"
            outcome.failures.append(ShelfFileFailure(
                name: name, reason: error.localizedDescription))
        }
    }

    // MARK: - Actions

    static func convert(_ file: URL, to format: ImageFileFormat) throws -> URL {
        let source = try imageSource(file)
        if let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }),
           ImageFileFormat(type) == format {
            throw FileActionError.sameFormat(format.title)
        }
        return try write(
            try fullSize(source), beside: file, name: stem(file), format: format,
            quality: convertQuality)
    }

    static func resize(_ file: URL, scale: Double) throws -> URL {
        let source = try imageSource(file)
        let longest = Double(max(pixelSize(source).width, pixelSize(source).height))
        let image = try upright(source, maxPixels: max(Int((longest * scale).rounded()), 1))
        let format = ImageFileFormat(sourceType(source)) ?? .png
        let percent = Int((scale * 100).rounded())
        return try write(
            image, beside: file, name: "\(stem(file)) (\(percent)%)", format: format,
            quality: convertQuality)
    }

    /// JPEG and HEIC are saved again at a lower quality. A lossless image becomes HEIC when it
    /// has transparency, so the cut-out stays, and JPEG when it has none.
    static func compress(_ file: URL) throws -> URL {
        let source = try imageSource(file)
        let format: ImageFileFormat = switch ImageFileFormat(sourceType(source)) {
        case .jpeg?: .jpeg
        case .heic? where ImageFileFormat.writable.contains(.heic): .heic
        default: hasAlpha(source) && ImageFileFormat.writable.contains(.heic) ? .heic : .jpeg
        }
        let made = try write(
            try fullSize(source), beside: file, name: "\(stem(file)) (compressed)",
            format: format, quality: compressQuality)
        if fileSize(made) >= fileSize(file) {
            try? FileManager.default.removeItem(at: made)
            throw FileActionError.notSmaller
        }
        return made
    }

    static func removeBackground(_ file: URL) throws -> URL {
        let image = try fullSize(try imageSource(file))
        let handler = VNImageRequestHandler(cgImage: image)
        let request = VNGenerateForegroundInstanceMaskRequest()
        try handler.perform([request])
        guard let observation = request.results?.first, !observation.allInstances.isEmpty else {
            throw FileActionError.noSubject
        }
        let buffer = try observation.generateMaskedImage(
            ofInstances: observation.allInstances, from: handler,
            croppedToInstancesExtent: false)
        let masked = CIImage(cvPixelBuffer: buffer)
        guard let cut = CIContext().createCGImage(masked, from: masked.extent) else {
            throw FileActionError.noSubject
        }
        return try write(cut, beside: file, name: "\(stem(file)) (no background)", format: .png)
    }

    static func extractText(_ file: URL) throws -> (URL, String) {
        let image = try fullSize(try imageSource(file))
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        try VNImageRequestHandler(cgImage: image).perform([request])
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        let text = lines.joined(separator: "\n")
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw FileActionError.noText
        }
        let url = try place(Data(text.utf8), beside: file, named: "\(stem(file)).txt")
        return (url, text)
    }

    /// One page per image, in the order given, each the image's own size at 72 dpi.
    static func makePDF(_ files: [URL]) throws -> URL {
        guard let first = files.first else { throw FileActionError.unreadable }
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: nil, nil) else {
            throw FileActionError.cantWrite
        }
        for file in files {
            try Task.checkCancellation()
            let image: CGImage
            do {
                image = try fullSize(try imageSource(file))
            } catch {
                throw ShelfFileFailure(file, error)
            }
            var box = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            context.beginPage(mediaBox: &box)
            context.draw(image, in: box)
            context.endPage()
        }
        context.closePDF()
        let name = files.count == 1 ? stem(first) : "\(stem(first)) and \(files.count - 1) more"
        return try place(data as Data, beside: first, named: "\(name).pdf")
    }

    // MARK: - Reading

    private static func imageSource(_ file: URL) throws -> CGImageSource {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              CGImageSourceGetCount(source) > 0 else { throw FileActionError.unreadable }
        return source
    }

    private static func properties(_ source: CGImageSource) -> [CFString: Any] {
        CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
    }

    /// Before the orientation is applied, which is fine for taking the longest side.
    private static func pixelSize(_ source: CGImageSource) -> (width: Int, height: Int) {
        let properties = properties(source)
        return (
            properties[kCGImagePropertyPixelWidth] as? Int ?? 0,
            properties[kCGImagePropertyPixelHeight] as? Int ?? 0)
    }

    private static func sourceType(_ source: CGImageSource) -> UTType {
        CGImageSourceGetType(source).flatMap { UTType($0 as String) } ?? .png
    }

    private static func hasAlpha(_ source: CGImageSource) -> Bool {
        properties(source)[kCGImagePropertyHasAlpha] as? Bool ?? false
    }

    /// Every result is drawn from this, so a phone photo's EXIF orientation is in its pixels:
    /// PNG keeps no orientation tag.
    private static func fullSize(_ source: CGImageSource) throws -> CGImage {
        let size = pixelSize(source)
        return try upright(source, maxPixels: max(size.width, size.height))
    }

    private static func upright(_ source: CGImageSource, maxPixels: Int) throws -> CGImage {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(maxPixels, 1),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { throw FileActionError.unreadable }
        return image
    }

    private static func fileSize(_ url: URL) -> Int {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    }

    private static func stem(_ file: URL) -> String {
        file.deletingPathExtension().lastPathComponent
    }

    // MARK: - Writing

    private static func write(
        _ image: CGImage, beside file: URL, name: String, format: ImageFileFormat,
        quality: Double? = nil
    ) throws -> URL {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data as CFMutableData, format.type.identifier as CFString, 1, nil)
        else { throw FileActionError.cantWrite }
        let options = format.isLossy
            ? quality.map { [kCGImageDestinationLossyCompressionQuality: $0] } ?? [:] : [:]
        let encoded = format == .jpeg ? try onWhite(image) : image
        CGImageDestinationAddImage(destination, encoded, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw FileActionError.unreadable }
        return try place(data as Data, beside: file, named: "\(name).\(format.fileExtension)")
    }

    /// JPEG has no transparency; left to ImageIO, see-through pixels turn black.
    private static func onWhite(_ image: CGImage) throws -> CGImage {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return image
        default: break
        }
        guard let context = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw FileActionError.unreadable }
        let box = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(box)
        context.draw(image, in: box)
        guard let flat = context.makeImage() else { throw FileActionError.unreadable }
        return flat
    }

    /// Writes under a hidden name, then renames to `name`, or "name 2", "name 3" when taken.
    static func place(_ data: Data, beside file: URL, named name: String) throws -> URL {
        try Task.checkCancellation()
        let folder = file.deletingLastPathComponent()
        let partial = folder.appendingPathComponent(".shiba-\(UUID().uuidString)")
        do {
            try data.write(to: partial, options: .withoutOverwriting)
        } catch {
            throw FileActionError.cantWrite
        }
        let free = ShelfFileName.free(name) {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
        }
        let target = folder.appendingPathComponent(free)
        do {
            try FileManager.default.moveItem(at: partial, to: target)
        } catch {
            try? FileManager.default.removeItem(at: partial)
            throw FileActionError.cantWrite
        }
        return target
    }
}
