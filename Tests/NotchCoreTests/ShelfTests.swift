import Foundation
import Testing

@testable import NotchCore

struct ShelfTests {
    private let home = "/Users/me"

    private func url(_ path: String) -> URL { URL(fileURLWithPath: path) }

    @Test func addsFilesOnceInTheOrderGiven() {
        var shelf = Shelf()
        let added = shelf.add([url("/Users/me/a.png"), url("/Users/me/b.pdf"), url("/Users/me/a.png")])
        #expect(added.map(\.name) == ["a.png", "b.pdf"])
        #expect(shelf.add([url("/Users/me/./b.pdf")]).isEmpty)
        #expect(shelf.items.map(\.name) == ["a.png", "b.pdf"])
    }

    @Test func skipsURLsThatAreNotFiles() {
        var shelf = Shelf()
        shelf.add([URL(string: "https://example.com/a.png")!])
        #expect(shelf.isEmpty)
    }

    @Test func removeTakesOnlyTheGivenItems() {
        var shelf = Shelf()
        let added = shelf.add([url("/a"), url("/b"), url("/c")])
        shelf.remove([added[0].id, added[2].id])
        #expect(shelf.items.map(\.name) == ["b"])
        shelf.removeAll()
        #expect(shelf.isEmpty)
    }

    @Test func moveKeepsTheItemAndItsPlace() {
        var shelf = Shelf()
        let added = shelf.add([url("/x/old.txt"), url("/x/other.txt")])
        shelf.move(added[0].id, to: url("/x/new.txt"))
        #expect(shelf.items.map(\.name) == ["new.txt", "other.txt"])
        #expect(shelf.items[0].id == added[0].id)
    }

    @Test func folderShortensTheHomeFolder() {
        #expect(ShelfItem(url: url("/Users/me/Desktop/a.png")).folder(home: home) == "~/Desktop")
        #expect(ShelfItem(url: url("/Users/me/a.png")).folder(home: home) == "~")
        #expect(ShelfItem(url: url("/Users/meg/a.png")).folder(home: home) == "/Users/meg")
        #expect(ShelfItem(url: url("/tmp/a.png")).folder(home: home) == "/tmp")
    }

    private func sortedNames(_ sort: ShelfSort, _ facts: [String: ShelfFileFacts]) -> [String] {
        var shelf = Shelf(sort: sort)
        shelf.add(["b 10.txt", "a.png", "b 9.txt", "gone.mov"].map { url("/f/\($0)") })
        return shelf.sorted { facts[$0.name] ?? .missing }.map(\.name)
    }

    private let facts: [String: ShelfFileFacts] = [
        "b 10.txt": ShelfFileFacts(exists: true, kind: "Plain Text", size: 10),
        "a.png": ShelfFileFacts(exists: true, kind: "PNG image", size: 500),
        "b 9.txt": ShelfFileFacts(exists: true, kind: "Plain Text", size: 10),
    ]

    @Test func dateAddedKeepsArrivalOrder() {
        #expect(sortedNames(.added, facts) == ["b 10.txt", "a.png", "b 9.txt", "gone.mov"])
    }

    @Test func nameSortsNumbersLikeFinder() {
        #expect(sortedNames(.name, facts) == ["a.png", "b 9.txt", "b 10.txt", "gone.mov"])
    }

    @Test func kindGroupsThenSortsByName() {
        #expect(sortedNames(.kind, facts) == ["b 9.txt", "b 10.txt", "a.png", "gone.mov"])
    }

    @Test func sizePutsLargestFirstAndUnknownLast() {
        #expect(sortedNames(.size, facts) == ["a.png", "b 9.txt", "b 10.txt", "gone.mov"])
    }

    @Test func storeRoundTripsAndToleratesABadFile() throws {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("shelf-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ShelfStore(fileURL: folder.appendingPathComponent("Shelf.json"))
        #expect(store.load() == Shelf())

        var shelf = Shelf(sort: .size)
        shelf.add([url("/Users/me/a.png")], now: Date(timeIntervalSince1970: 100))
        try store.save(shelf)
        #expect(store.load() == shelf)

        try Data("not json".utf8).write(to: store.fileURL)
        #expect(store.load() == Shelf())
    }
}

struct ShelfRenameTests {
    private let file = URL(fileURLWithPath: "/f/Report.pdf")

    private func rename(_ name: String, existing: Set<String> = []) -> Result<URL, ShelfRename.Problem> {
        ShelfRename.destination(for: file, newName: name) { existing.contains($0.path) }
    }

    @Test func movesWithinTheSameFolder() {
        #expect(rename("  Final.pdf ") == .success(URL(fileURLWithPath: "/f/Final.pdf")))
    }

    @Test func sameNameIsANoOp() {
        #expect(rename("Report.pdf") == .success(file))
    }

    @Test func rejectsEmptySlashAndDots() {
        #expect(rename("   ") == .failure(.empty))
        #expect(rename("a/b.pdf") == .failure(.slash))
        #expect(rename("..") == .failure(.reserved))
    }

    @Test func refusesANameThatIsTaken() {
        #expect(rename("Other.pdf", existing: ["/f/Other.pdf"]) == .failure(.taken("Other.pdf")))
    }

    /// The caller decides whether a same-named file is another file; a change of case on a
    /// case-insensitive disk finds the file itself, which the caller does not count.
    @Test func changeOfCaseFollowsTheCallersAnswer() {
        #expect(rename("report.pdf") == .success(URL(fileURLWithPath: "/f/report.pdf")))
        #expect(rename("report.pdf", existing: ["/f/report.pdf"]) == .failure(.taken("report.pdf")))
    }
}
