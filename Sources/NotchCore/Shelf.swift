import Foundation

/// One file collected on the shelf. The shelf keeps a reference, never a copy: the file stays
/// where it was, and taking it off the shelf leaves it there.
public struct ShelfItem: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public var url: URL
    public let addedAt: Date

    public init(id: UUID = UUID(), url: URL, addedAt: Date = Date()) {
        self.id = id
        self.url = url
        self.addedAt = addedAt
    }

    public var name: String { url.lastPathComponent }

    /// The folder it came from, with the home folder written as `~`.
    public func folder(home: String = NSHomeDirectory()) -> String {
        let parent = url.deletingLastPathComponent().path
        guard parent == home || parent.hasPrefix(home + "/") else { return parent }
        return "~" + parent.dropFirst(home.count)
    }
}

/// What the shelf reads about a file to sort and show it. `size` is nil for a folder or a file
/// that is gone.
public struct ShelfFileFacts: Equatable, Sendable {
    public var exists: Bool
    public var kind: String
    public var size: Int64?

    public init(exists: Bool, kind: String, size: Int64?) {
        self.exists = exists
        self.kind = kind
        self.size = size
    }

    public static let missing = ShelfFileFacts(exists: false, kind: "", size: nil)
}

public enum ShelfSort: String, Codable, CaseIterable, Sendable {
    case added
    case name
    case kind
    case size

    public var title: String {
        switch self {
        case .added: "Date Added"
        case .name: "Name"
        case .kind: "Kind"
        case .size: "Size"
        }
    }
}

/// The files the user gathered to move or send together, and the order they are shown in.
public struct Shelf: Codable, Sendable, Equatable {
    public private(set) var items: [ShelfItem]
    public var sort: ShelfSort

    public init(items: [ShelfItem] = [], sort: ShelfSort = .added) {
        self.items = items
        self.sort = sort
    }

    public var isEmpty: Bool { items.isEmpty }

    /// Adds the file URLs not already on the shelf, in the order given; anything that is not a
    /// file URL is skipped. Returns the items it added.
    @discardableResult
    public mutating func add(_ urls: [URL], now: Date = Date()) -> [ShelfItem] {
        var known = Set(items.map { Self.key($0.url) })
        var added: [ShelfItem] = []
        for url in urls where url.isFileURL {
            let key = Self.key(url)
            guard known.insert(key).inserted else { continue }
            added.append(ShelfItem(url: url.standardizedFileURL, addedAt: now))
        }
        items.append(contentsOf: added)
        return added
    }

    public mutating func remove(_ ids: Set<UUID>) {
        items.removeAll { ids.contains($0.id) }
    }

    public mutating func removeAll() {
        items.removeAll()
    }

    /// After a rename on disk, the item points at the file's new name.
    public mutating func move(_ id: UUID, to url: URL) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].url = url.standardizedFileURL
    }

    /// Items in the current sort. Date Added keeps the order they arrived in; Kind and Size put
    /// files they know nothing about (folders, missing files) last; ties fall back to the name.
    public func sorted(facts: (ShelfItem) -> ShelfFileFacts) -> [ShelfItem] {
        let byName: (ShelfItem, ShelfItem) -> Bool = {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        switch sort {
        case .added:
            return items
        case .name:
            return items.sorted(by: byName)
        case .kind:
            let kinds = Dictionary(uniqueKeysWithValues: items.map { ($0.id, facts($0).kind) })
            return items.sorted { a, b in
                let ka = kinds[a.id] ?? "", kb = kinds[b.id] ?? ""
                // A missing file has no kind; it goes last, not first.
                if ka.isEmpty != kb.isEmpty { return !ka.isEmpty }
                if ka != kb { return ka.localizedStandardCompare(kb) == .orderedAscending }
                return byName(a, b)
            }
        case .size:
            let sizes = Dictionary(uniqueKeysWithValues: items.map { ($0.id, facts($0).size) })
            return items.sorted { a, b in
                switch (sizes[a.id] ?? nil, sizes[b.id] ?? nil) {
                case let (sa?, sb?) where sa != sb: return sa > sb
                case (.some, nil): return true
                case (nil, .some): return false
                default: return byName(a, b)
                }
            }
        }
    }

    private static func key(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }
}

/// Checks a new name typed for a shelf file and works out where the file moves to.
public enum ShelfRename {
    public enum Problem: Error, Equatable, Sendable {
        case empty
        case slash
        case reserved
        case taken(String)

        public var message: String {
            switch self {
            case .empty: "A file name can't be empty."
            case .slash: "A file name can't contain “/”."
            case .reserved: "“.” and “..” can't be used as a file name."
            case .taken(let name): "There is already a file named “\(name)” in that folder."
            }
        }
    }

    /// The URL the file at `url` gets when renamed to `newName`, trimmed of surrounding spaces.
    /// The same name returns `url` itself, so the caller can skip the move. `isTaken` says
    /// whether a different file already has the target's name: on a case-insensitive disk a
    /// change of case finds the file itself there, which does not count.
    public static func destination(
        for url: URL, newName: String, isTaken: (URL) -> Bool
    ) -> Result<URL, Problem> {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return .failure(.empty) }
        if name.contains("/") { return .failure(.slash) }
        if name == "." || name == ".." { return .failure(.reserved) }
        if name == url.lastPathComponent { return .success(url) }
        let target = url.deletingLastPathComponent().appendingPathComponent(name)
        if isTaken(target) { return .failure(.taken(name)) }
        return .success(target)
    }
}

/// Saves the shelf between launches, as JSON beside the app's other files.
public struct ShelfStore: Sendable {
    public let fileURL: URL

    public init(fileURL: URL = NotchPaths.shelfURL) {
        self.fileURL = fileURL
    }

    /// No file, or one that does not parse, gives an empty shelf: losing a list of references
    /// loses no files.
    public func load() -> Shelf {
        guard let data = try? Data(contentsOf: fileURL),
              let shelf = try? JSONDecoder().decode(Shelf.self, from: data)
        else { return Shelf() }
        return shelf
    }

    public func save(_ shelf: Shelf) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(shelf).write(to: fileURL, options: .atomic)
    }
}
