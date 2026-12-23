import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Something done to files dropped on the notch. The result lands next to the original.
public enum FileAction: String, CaseIterable, Sendable {
    case convert
    case resize
    case compress
    case removeBackground
    case extractText
    case makePDF
    case airDrop

    public var title: String {
        switch self {
        case .convert: "Convert"
        case .resize: "Resize"
        case .compress: "Compress"
        case .removeBackground: "Remove background"
        case .extractText: "Copy text"
        case .makePDF: "Make PDF"
        case .airDrop: "AirDrop"
        }
    }

    public var symbol: String {
        switch self {
        case .convert: "arrow.triangle.2.circlepath"
        case .resize: "arrow.down.right.and.arrow.up.left"
        case .compress: "arrow.down.to.line.compact"
        case .removeBackground: "person.and.background.dotted"
        case .extractText: "text.viewfinder"
        case .makePDF: "doc.richtext"
        case .airDrop: "dot.radiowaves.left.and.right"
        }
    }

    /// Convert and Resize ask what to make before they run.
    public var choices: [FileActionChoice] {
        switch self {
        case .convert: ImageFileFormat.writable.map(FileActionChoice.format)
        case .resize: FileActionChoice.scales
        default: []
        }
    }

    /// AirDrop takes any file; the rest only images.
    public func accepts(_ files: [URL]) -> Bool {
        guard !files.isEmpty else { return false }
        if self == .airDrop { return true }
        return files.allSatisfy(Self.isImage)
    }

    public static func isImage(_ url: URL) -> Bool {
        let type = UTType(filenameExtension: url.pathExtension)
        return type?.conforms(to: .image) == true && type?.conforms(to: .svg) != true
    }
}

/// What Convert or Resize makes, picked after the drop.
public enum FileActionChoice: Hashable, Sendable {
    case format(ImageFileFormat)
    /// A fraction of each side, such as 0.5.
    case scale(Double)

    public static let scales: [FileActionChoice] = [.scale(0.75), .scale(0.5), .scale(0.25)]

    public var title: String {
        switch self {
        case .format(let format): format.title
        case .scale(let scale): "\(Int((scale * 100).rounded()))%"
        }
    }
}

public enum ImageFileFormat: String, CaseIterable, Sendable {
    case png
    case jpeg
    case heic
    case tiff

    public var title: String { rawValue.uppercased() }

    public var type: UTType {
        switch self {
        case .png: .png
        case .jpeg: .jpeg
        case .heic: .heic
        case .tiff: .tiff
        }
    }

    public var fileExtension: String { rawValue == "jpeg" ? "jpg" : rawValue }

    public var isLossy: Bool { self == .jpeg || self == .heic }

    /// The formats this Mac's ImageIO can write; HEIC needs a hardware encoder.
    public static var writable: [ImageFileFormat] {
        let types = Set((CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? [])
        return allCases.filter { types.contains($0.type.identifier) }
    }

    public init?(_ type: UTType) {
        guard let format = Self.allCases.first(where: { type.conforms(to: $0.type) }) else {
            return nil
        }
        self = format
    }
}
