import AppKit
import Testing
@testable import VolumeEQ

@Suite struct PanelRequestTests {
    func request(_ string: String) -> PanelRequest? { PanelRequest(url: URL(string: string)!) }

    @Test func plainAndPathForms() {
        #expect(request("volumeeq://panel") == PanelRequest())
        #expect(request("volumeeq:panel") == PanelRequest())
        #expect(request("VolumeEQ://Panel") == PanelRequest())
        #expect(request("volumeeq://settings") == nil)
        #expect(request("https://panel") == nil)
    }

    @Test func rectAndEdge() {
        #expect(request("volumeeq://panel?rect=1800,8,126,44&edge=bottom")
            == PanelRequest(rect: NSRect(x: 1800, y: 8, width: 126, height: 44), edge: .bottom))
        #expect(request("volumeeq://panel?rect=-1920.5,%2010,20,20")?.rect == NSRect(x: -1920.5, y: 10, width: 20, height: 20))
        #expect(request("volumeeq://panel?edge=LEFT")?.edge == .left)
        #expect(request("volumeeq://panel?edge=middle")?.edge == nil)
    }

    @Test(arguments: [
        "1,2,3", "1,2,3,4,5", "1,,2,3,4", "1,2,,3", ",1,2,3", "nan,2,3,4", "1,inf,3,4", "1,2,-inf,4", "1,2,0,4",
        "1,2,3,-4", "a,b,c,d", "",
    ])
    func invalidRectsAreIgnored(rect: String) {
        let parsed = request("volumeeq://panel?rect=\(rect)")
        #expect(parsed != nil) // still a panel request...
        #expect(parsed?.rect == nil) // ...just without a position
    }

    @Test func nearestEdgeWithoutAnExplicitOne() {
        let screen = NSRect(x: 0, y: 0, width: 1000, height: 800)
        #expect(PanelRequest(rect: NSRect(x: 500, y: 2, width: 40, height: 30)).resolvedEdge(in: screen) == .bottom)
        #expect(PanelRequest(rect: NSRect(x: 500, y: 770, width: 40, height: 28)).resolvedEdge(in: screen) == .top)
        #expect(PanelRequest(rect: NSRect(x: 2, y: 400, width: 30, height: 40)).resolvedEdge(in: screen) == .left)
        #expect(PanelRequest(rect: NSRect(x: 965, y: 400, width: 30, height: 40)).resolvedEdge(in: screen) == .right)
        #expect(PanelRequest().resolvedEdge(in: screen) == .top)
    }
}

@Suite struct PanelPlacementTests {
    let visible = NSRect(x: 0, y: 0, width: 1440, height: 875) // under a 25 pt menu bar
    let size = NSSize(width: 380, height: 600)
    var m: CGFloat { PanelPlacement.screenMargin }

    func frame(_ anchor: StatusPanel.Anchor, _ size: NSSize) -> NSRect {
        switch anchor {
        case .topLeft(let p): NSRect(x: p.x, y: p.y - size.height, width: size.width, height: size.height)
        case .bottomLeft(let p): NSRect(origin: p, size: size)
        }
    }

    func isInside(_ frame: NSRect, _ visible: NSRect) -> Bool {
        PanelPlacement.bounds(in: visible).insetBy(dx: -0.001, dy: -0.001).contains(frame)
    }

    @Test func underAMenuBarIcon() {
        let icon = NSRect(x: 1200, y: 877, width: 30, height: 22)
        let anchor = PanelPlacement.anchor(for: size, beside: icon, edge: .top, in: visible, gap: 5)
        let placed = frame(anchor, size)
        #expect(placed.maxY == icon.minY - 5) // the gap under the icon, unchanged
        #expect(abs(placed.midX - icon.midX) < 0.001)
        #expect(isInside(placed, visible))
    }

    @Test func menuBarIconAtTheRightEdgeKeepsTheMargin() {
        let icon = NSRect(x: 1420, y: 877, width: 20, height: 22)
        let placed = frame(PanelPlacement.anchor(for: size, beside: icon, edge: .top, in: visible, gap: 5), size)
        #expect(placed.maxX == visible.maxX - m)
    }

    @Test func aboveABottomBar() {
        let button = NSRect(x: 30, y: 4, width: 40, height: 30)
        let anchor = PanelPlacement.anchor(for: size, beside: button, edge: .bottom, in: visible, gap: 6)
        guard case .bottomLeft(let origin) = anchor else { Issue.record("expected a bottom anchor"); return }
        #expect(origin.y == button.maxY + 6)
        #expect(origin.x == visible.minX + m) // clamped at the left
        #expect(isInside(frame(anchor, size), visible))
    }

    @Test func aboveABottomBarNeverRunsUnderTheMenuBar() {
        // A bar button high up (a vertical stack of bars): the panel must not grow past the top.
        let button = NSRect(x: 600, y: 400, width: 40, height: 30)
        let placed = frame(PanelPlacement.anchor(for: size, beside: button, edge: .bottom, in: visible, gap: 6), size)
        #expect(placed.maxY <= visible.maxY)
        #expect(isInside(placed, visible))
    }

    @Test(arguments: [PanelRequest.Edge.left, .right])
    func besideASideBar(edge: PanelRequest.Edge) {
        let button = edge == .left
            ? NSRect(x: 0, y: 860, width: 40, height: 40) // near the top: the panel moves down
            : NSRect(x: 1400, y: 10, width: 40, height: 40) // near the bottom: the panel moves up
        let placed = frame(PanelPlacement.anchor(for: size, beside: button, edge: edge, in: visible, gap: 6), size)
        #expect(isInside(placed, visible))
        #expect(edge == .left ? placed.minX == button.maxX + 6 : placed.maxX == button.minX - 6)
    }

    @Test func sideBarButtonOffScreenIsClampedHorizontally() {
        let button = NSRect(x: -100, y: 400, width: 40, height: 40)
        let placed = frame(PanelPlacement.anchor(for: size, beside: button, edge: .right, in: visible, gap: 6), size)
        #expect(placed.minX == visible.minX + m)
    }

    @Test func screenLeftOfAndBelowTheMainOne() {
        let second = NSRect(x: -1920, y: -1080, width: 1920, height: 1055)
        let icon = NSRect(x: -30, y: -25, width: 30, height: 22)
        let placed = frame(PanelPlacement.anchor(for: size, beside: icon, edge: .top, in: second, gap: 5), size)
        #expect(isInside(placed, second))
        #expect(placed.maxY == icon.minY - 5)
    }

    @Test func panelTallerThanTheScreenKeepsItsTopOrBottom() {
        let short = NSRect(x: 0, y: 0, width: 1024, height: 500)
        let tall = NSSize(width: 380, height: 700)
        let bounds = PanelPlacement.bounds(in: short)
        let fromTop = frame(PanelPlacement.anchor(for: tall, beside: NSRect(x: 500, y: 502, width: 20, height: 22),
                                                  edge: .top, in: short, gap: 5), tall)
        #expect(fromTop.maxY == bounds.maxY)
        let fromBottom = frame(PanelPlacement.anchor(for: tall, beside: NSRect(x: 500, y: 2, width: 20, height: 30),
                                                     edge: .bottom, in: short, gap: 5), tall)
        #expect(fromBottom.minY == bounds.minY)
    }

    @Test func growingContentStaysInside() {
        let bounds = PanelPlacement.bounds(in: visible)
        // Hanging from the top, grown past the bottom: moves up.
        let grown = NSRect(x: 1300, y: -40, width: 380, height: 900)
        let moved = PanelPlacement.origin(of: grown, keptIn: bounds, keepBottom: false)
        #expect(moved.x == bounds.maxX - 380)
        #expect(moved.y == bounds.maxY - 900) // taller than the bounds: the top stays inside
        // Standing on a bottom bar, grown past the top: moves down, bottom first.
        let standing = NSRect(x: 100, y: 500, width: 380, height: 600)
        #expect(PanelPlacement.origin(of: standing, keptIn: bounds, keepBottom: true).y == bounds.maxY - 600)
        let tooTall = NSRect(x: 100, y: 500, width: 380, height: 1000)
        #expect(PanelPlacement.origin(of: tooTall, keptIn: bounds, keepBottom: true).y == bounds.minY)
        // Already inside: unchanged.
        let fine = NSRect(x: 100, y: 100, width: 380, height: 400)
        #expect(PanelPlacement.origin(of: fine, keptIn: bounds, keepBottom: false) == fine.origin)
    }

    @Test func appsListShrinksOnShortScreens() {
        // Panel 640 tall of which the apps list is 360; 280 for everything else.
        #expect(PanelPlacement.appsMaxHeight(panelHeight: 640, appsHeight: 360, available: 900) == AppsSection.maxHeight)
        #expect(PanelPlacement.appsMaxHeight(panelHeight: 640, appsHeight: 360, available: 560) == 280)
        #expect(PanelPlacement.appsMaxHeight(panelHeight: 640, appsHeight: 360, available: 300) == PanelPlacement.minAppsHeight)
    }
}

@Suite struct EditorRequestTests {
    @Test func outputEqualizer() {
        #expect(EditorRequest(url: URL(string: "volumeeq://equalizer")!) == EditorRequest())
        #expect(EditorRequest(url: URL(string: "VolumeEQ:equalizer")!) == EditorRequest())
    }

    @Test func appEqualizer() {
        #expect(EditorRequest(url: URL(string: "volumeeq://equalizer?app=com.spotify.client")!)
            == EditorRequest(bundleID: "com.spotify.client"))
        #expect(EditorRequest(url: URL(string: "volumeeq://equalizer?app=")!) == EditorRequest()) // empty = output
    }

    @Test func otherURLsAreNotEditorRequests() {
        #expect(EditorRequest(url: URL(string: "volumeeq://panel")!) == nil)
        #expect(EditorRequest(url: URL(string: "https://equalizer")!) == nil)
        #expect(PanelRequest(url: URL(string: "volumeeq://equalizer")!) == nil)
    }
}
