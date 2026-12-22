import CoreGraphics
import NotchCore
import Testing

struct NotchGeometryTests {
    /// A 14" MacBook Pro: 1512×982 with a 185×32 camera housing.
    private let builtIn = ScreenSnapshot(
        frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
        visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 950),
        safeAreaTop: 32,
        auxiliaryTopLeftWidth: 663.5,
        auxiliaryTopRightWidth: 663.5
    )

    /// A 1920×1080 external display to the right of the built-in one, 24pt menu bar.
    private let external = ScreenSnapshot(
        frame: CGRect(x: 1512, y: 0, width: 1920, height: 1080),
        visibleFrame: CGRect(x: 1512, y: 0, width: 1920, height: 1056)
    )

    private func choose(_ screens: [ScreenSnapshot]) throws -> NotchGeometry {
        try #require(NotchGeometry.choose(from: screens))
    }

    @Test func noScreensGivesNoGeometry() {
        #expect(NotchGeometry.choose(from: []) == nil)
    }

    @Test func notchedScreenHangsFromTheHousing() throws {
        let geometry = try choose([builtIn])
        #expect(geometry.style == .notch)
        #expect(geometry.notchSize == CGSize(width: 185, height: 32))
        #expect(geometry.centerX == 756)
        #expect(geometry.topInset == 0)
        #expect(geometry.cutoutWidth == 185)
        #expect(geometry.headerHeight == 32)
    }

    @Test func notchedScreenWinsOverAPrimaryExternal() throws {
        let geometry = try choose([external, builtIn])
        #expect(geometry.style == .notch)
        #expect(geometry.screenTop == 982)
    }

    @Test func externalOnlyGetsAPillCentredOnThePrimary() throws {
        let other = ScreenSnapshot(
            frame: CGRect(x: -1280, y: 0, width: 1280, height: 800),
            visibleFrame: CGRect(x: -1280, y: 0, width: 1280, height: 776))
        let geometry = try choose([external, other])
        #expect(geometry.style == .pill)
        #expect(geometry.centerX == 2472)
        #expect(geometry.screenTop == 1080)
        #expect(geometry.cutoutWidth == 0)
    }

    @Test func chosenExternalGetsThePillBesideANotchedScreen() throws {
        var chosen = external
        chosen.id = "external"
        let geometry = try #require(
            NotchGeometry.choose(from: [builtIn, chosen], preferring: "external"))
        #expect(geometry.style == .pill)
        #expect(geometry.centerX == 2472)
        #expect(geometry.screenTop == 1080)
    }

    @Test func chosenNotchedScreenKeepsItsNotch() throws {
        var chosen = builtIn
        chosen.id = "built-in"
        let geometry = try #require(
            NotchGeometry.choose(from: [external, chosen], preferring: "built-in"))
        #expect(geometry.style == .notch)
        #expect(geometry.centerX == 756)
    }

    @Test func chosenDisplayThatIsUnpluggedFallsBackToAutomatic() throws {
        let geometry = try #require(
            NotchGeometry.choose(from: [external, builtIn], preferring: "unplugged"))
        #expect(geometry.style == .notch)
        #expect(geometry.screenTop == 982)
    }

    @Test func allDisplaysGetOnePlacementEach() {
        let placements = NotchPlacement.all(
            from: [builtIn, external], choice: NotchPlacement.allDisplays)
        #expect(placements.map(\.geometry.style) == [.notch, .pill])
        #expect(placements.map(\.screenFrame) == [builtIn.frame, external.frame])
        #expect(placements[1].geometry.centerX == 2472)
    }

    @Test func oneDisplayChoiceGetsOnePlacement() {
        var chosen = external
        chosen.id = "external"
        let picked = NotchPlacement.all(from: [builtIn, chosen], choice: "external")
        #expect(picked.map(\.geometry.style) == [.pill])
        let automatic = NotchPlacement.all(from: [chosen, builtIn], choice: nil)
        #expect(automatic.map(\.screenFrame) == [builtIn.frame])
        #expect(NotchPlacement.all(from: [], choice: NotchPlacement.allDisplays).isEmpty)
    }

    @Test func pointerPicksThePlacementOnItsScreen() {
        let placements = NotchPlacement.all(
            from: [builtIn, external], choice: NotchPlacement.allDisplays)
        #expect(NotchPlacement.index(at: CGPoint(x: 2000, y: 500), in: placements) == 1)
        #expect(NotchPlacement.index(at: CGPoint(x: 10, y: 10), in: placements) == 0)
        #expect(NotchPlacement.index(at: CGPoint(x: -500, y: 10), in: placements) == 0)
        #expect(NotchPlacement.index(at: .zero, in: []) == nil)
    }

    @Test func pillSitsCentredInTheMenuBar() throws {
        let geometry = try choose([external])
        #expect(geometry.topInset == 1)
        let pill = geometry.visibleRect(
            width: geometry.collapsedWidth(for: nil, theme: .zoo), height: geometry.collapsedHeight)
        #expect(pill.maxY == 1079)
        #expect(pill.minY == 1057)
        #expect(pill.minY > external.visibleFrame.maxY)
    }

    @Test func hiddenMenuBarKeepsThePillWhereItWas() throws {
        var autoHidden = external
        autoHidden.visibleFrame = external.frame
        #expect(try choose([autoHidden]) == choose([external]))
    }

    @Test func tallMenuBarCentresThePill() throws {
        var tall = external
        tall.visibleFrame.size.height = 1080 - 37
        #expect(try choose([tall]).topInset == 7)
    }

    @Test func pillWidthFollowsItsContent() throws {
        let geometry = try choose([external])
        let idle = geometry.collapsedWidth(for: nil, theme: .zoo)
        let one = geometry.collapsedWidth(for: .session(phase: .working, count: 1), theme: .zoo)
        let three = geometry.collapsedWidth(for: .session(phase: .working, count: 3), theme: .zoo)
        let done = geometry.collapsedWidth(for: .done(count: 2), theme: .zoo)
        #expect(idle == 32)
        #expect(one == idle)
        #expect(three == 50)
        #expect(done == three)
    }

    @Test func pillGrowsForA24PixelSprite() throws {
        let geometry = try choose([external])
        let ci = WingActivity.failingCI(count: 1)
        #expect(geometry.collapsedWidth(for: ci, theme: .zoo) == 40)
        #expect(geometry.collapsedWidth(for: ci, theme: .shibapawpaw) == 32)
        #expect(geometry.collapsedWidth(for: .done(count: 1), theme: .zoo) == 32)
        #expect(geometry.collapsedWidth(for: .done(count: 2), theme: .shibapawpaw) == 58)
    }

    @Test func notchWidensOnlyForActivity() throws {
        let geometry = try choose([builtIn])
        #expect(geometry.collapsedWidth(for: nil, theme: .zoo) == 185)
        #expect(geometry.collapsedWidth(for: .done(count: 1), theme: .zoo) == CGFloat(185 + 2 * 38))
    }

    @Test func pillUsesItsOwnHeights() throws {
        let geometry = try choose([external])
        #expect(geometry.collapsedHeight == PillMetrics.height)
        #expect(geometry.headerHeight == PillMetrics.headerHeight)
        #expect(geometry.bannerHeight(isQuestion: false) == CGFloat(22 + 56))
        #expect(geometry.bannerWidth == NotchGeometry.bannerMinWidth)
        #expect(geometry.expandedWidth == NotchGeometry.expandedSize.width)
    }

    @Test func panelFrameHoldsEveryShapeAndItsShadow() throws {
        let geometry = try choose([external])
        let panel = geometry.panelFrame()
        let expanded = geometry.visibleRect(
            width: geometry.expandedWidth, height: geometry.detailMaxHeight)
        #expect(panel.maxY == geometry.screenTop)
        #expect(panel.contains(expanded))
        #expect(expanded.minX - panel.minX == PillMetrics.shadowMargin)
        #expect(expanded.minY - panel.minY == PillMetrics.shadowMargin)
    }

    @Test func notchPanelFrameIsTheExpandedShape() throws {
        let geometry = try choose([builtIn])
        let expanded = geometry.visibleRect(
            width: geometry.expandedWidth, height: geometry.detailMaxHeight)
        #expect(geometry.panelFrame() == expanded)
    }

    @Test func detailHeightLeavesTheBottomMargin() throws {
        let short = ScreenSnapshot(
            frame: CGRect(x: 0, y: 0, width: 1280, height: 600),
            visibleFrame: CGRect(x: 0, y: 0, width: 1280, height: 576))
        let geometry = try choose([short])
        #expect(geometry.detailMaxHeight == CGFloat(600 - 1 - 80))
        #expect(try choose([external]).detailMaxHeight == NotchGeometry.detailHeightCap)
    }

    @Test func hitRectReachesTheScreenEdge() throws {
        let geometry = try choose([external])
        let pill = geometry.visibleRect(width: 32, height: 22)
        let hit = geometry.hitRect(pill)
        #expect(hit.contains(CGPoint(x: pill.midX, y: 1080)))
        #expect(hit.contains(CGPoint(x: pill.midX, y: 1079.5)))
        #expect(!pill.contains(CGPoint(x: pill.midX, y: 1079.5)))
        #expect(!hit.contains(CGPoint(x: pill.maxX + 1, y: 1080)))
    }
}
