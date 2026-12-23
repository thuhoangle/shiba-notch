import CoreGraphics
import Testing

@testable import NotchCore

struct SnapLayoutTests {
    private static let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
    private static let tolerance = 0.0001

    @Test(arguments: SnapLayout.allCases)
    func partsTileTheWholeDisplay(_ layout: SnapLayout) {
        let parts = layout.parts
        #expect(!parts.isEmpty)
        for part in parts {
            #expect(Self.unit.insetBy(dx: -Self.tolerance, dy: -Self.tolerance).contains(part))
            #expect(part.width > 0 && part.height > 0)
        }
        for (index, part) in parts.enumerated() {
            for other in parts[(index + 1)...] {
                let overlap = part.intersection(other)
                #expect(overlap.isNull || overlap.width * overlap.height < Self.tolerance)
            }
        }
        let area = parts.reduce(0) { $0 + $1.width * $1.height }
        #expect(abs(area - 1) < Self.tolerance)
    }

    @Test(arguments: SnapLayout.allCases)
    func everyPartHasItsOwnName(_ layout: SnapLayout) {
        let names = layout.parts.indices.map(layout.partName)
        #expect(Set(names).count == names.count)
    }

    @Test func theFocusWindowIsTheLargest() throws {
        let parts = SnapLayout.focus.parts
        #expect(parts.count == 3)
        let large = try #require(parts.first)
        for side in parts.dropFirst() {
            #expect(large.width * large.height > side.width * side.height)
        }
    }

    /// A visible frame below a 24pt menu bar on a 1512×982 display, AppKit coordinates.
    private static let visible = CGRect(x: 0, y: 0, width: 1512, height: 958)

    @Test func theLeftHalfSitsAtTheLeftEdge() {
        let frame = SnapSlot(layout: .halves, index: 0).frame(in: Self.visible)
        #expect(frame == CGRect(x: 0, y: 0, width: 756, height: 958))
    }

    /// Top in the drawing means a high y in AppKit.
    @Test func theTopRightQuarterSitsUnderTheMenuBar() {
        let frame = SnapSlot(layout: .quarters, index: 1).frame(in: Self.visible)
        #expect(frame == CGRect(x: 756, y: 479, width: 756, height: 479))
    }

    /// Rounded edges are shared, so thirds of an odd width meet with no gap.
    @Test func thirdsMeetWithoutAGap() {
        let frames = (0..<3).map { SnapSlot(layout: .thirds, index: $0).frame(in: Self.visible) }
        #expect(frames[0].maxX == frames[1].minX)
        #expect(frames[1].maxX == frames[2].minX)
        #expect(frames[2].maxX == Self.visible.maxX)
    }

    @Test func aSecondDisplayKeepsItsOffset() {
        let display = CGRect(x: 1512, y: -200, width: 1920, height: 1055)
        let frame = SnapSlot(layout: .full, index: 0).frame(in: display)
        #expect(frame == display)
    }

    @Test func accessibilityCountsDownFromThePrimaryDisplaysTop() {
        let rect = CGRect(x: 10, y: 100, width: 300, height: 200)
        let flipped = ScreenFlip.toAccessibility(rect, primaryHeight: 982)
        #expect(flipped == CGRect(x: 10, y: 682, width: 300, height: 200))
        #expect(ScreenFlip.point(CGPoint(x: 5, y: 982), primaryHeight: 982) == CGPoint(x: 5, y: 0))
    }

    @Test func everySlotIsListedOnce() {
        let count = SnapLayout.allCases.reduce(0) { $0 + $1.parts.count }
        #expect(SnapSlot.all.count == count)
        #expect(Set(SnapSlot.all).count == count)
    }
}
