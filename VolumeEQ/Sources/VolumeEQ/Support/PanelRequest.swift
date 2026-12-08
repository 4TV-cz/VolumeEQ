import AppKit

/// A request from another app to show VolumeEQ's panel: the `volumeeq://panel` URL.
///
///     volumeeq://panel                                     toggle the panel under the menu bar icon
///     volumeeq://panel?rect=1800,8,126,44&edge=bottom      toggle it beside that rectangle (a dock / bar button)
///
/// `rect` is `x,y,width,height` in AppKit screen coordinates (points, origin at the bottom-left of the main
/// screen) — what `NSWindow.convertToScreen` gives. `edge` is the screen edge the caller sits on (`top`, `bottom`,
/// `left`, `right`): the panel opens away from it — above a bottom bar, beside a left / right one. Without `edge`
/// it's the screen edge nearest to `rect`. Any app can send it (`open "volumeeq://panel"`); VolumeEQ starts if
/// it isn't running.
struct PanelRequest: Equatable {
    enum Edge: String { case top, bottom, left, right }

    var rect: NSRect?
    var edge: Edge?

    init(rect: NSRect? = nil, edge: Edge? = nil) {
        self.rect = rect
        self.edge = edge
    }

    init?(url: URL) {
        guard url.scheme?.lowercased() == "volumeeq",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        // volumeeq://panel (host) or volumeeq:panel (path).
        let target = (components.host?.isEmpty == false ? components.host : components.path)?.lowercased()
        guard target == "panel" else { return nil }
        let items = components.queryItems ?? []
        if let raw = items.first(where: { $0.name == "rect" })?.value {
            // Exactly four finite numbers ("1,,2,3" or "nan" must not reach NSWindow.setFrame).
            let numbers = raw.split(separator: ",", omittingEmptySubsequences: false)
                .map { Double($0.trimmingCharacters(in: .whitespaces)) }
            if numbers.count == 4, let x = numbers[0], let y = numbers[1], let width = numbers[2], let height = numbers[3],
               [x, y, width, height].allSatisfy(\.isFinite), width > 0, height > 0 {
                rect = NSRect(x: x, y: y, width: width, height: height)
            }
        }
        edge = items.first(where: { $0.name == "edge" })?.value.flatMap { Edge(rawValue: $0.lowercased()) }
    }

    /// The edge the caller sits on: as given, else the screen edge nearest to `rect` in `screen`.
    func resolvedEdge(in screen: NSRect) -> Edge {
        if let edge { return edge }
        guard let rect else { return .top }
        let distances: [(Edge, CGFloat)] = [
            (.bottom, rect.minY - screen.minY), (.top, screen.maxY - rect.maxY),
            (.left, rect.minX - screen.minX), (.right, screen.maxX - rect.maxX),
        ]
        return distances.min { $0.1 < $1.1 }!.0
    }
}

/// A request from another app to open an equalizer editor:
///
///     volumeeq://equalizer                          the current output device's EQ
///     volumeeq://equalizer?app=com.spotify.client   an app's EQ
struct EditorRequest: Equatable {
    /// The app whose equalizer to open; nil = the current output device's.
    var bundleID: String?

    init(bundleID: String? = nil) {
        self.bundleID = bundleID
    }

    init?(url: URL) {
        guard url.scheme?.lowercased() == "volumeeq",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let target = (components.host?.isEmpty == false ? components.host : components.path)?.lowercased()
        guard target == "equalizer" else { return nil }
        let app = components.queryItems?.first { $0.name == "app" }?.value?.trimmingCharacters(in: .whitespaces)
        bundleID = app?.isEmpty == false ? app : nil
    }
}

enum PanelPlacement {
    static let screenMargin: CGFloat = 8

    /// Where a panel of `size` goes beside `rect` (a button on the `edge` side of the screen), kept inside
    /// `visible` on both axes: above it for a bottom edge (growing upwards), under it for a top edge (growing
    /// downwards), next to it for a left / right edge (top edge fixed, centred on the button where there's room).
    /// A panel larger than `visible` keeps its top (or, from a bottom bar, its bottom) inside.
    static func anchor(for size: NSSize, beside rect: NSRect, edge: PanelRequest.Edge, in visible: NSRect,
                       gap: CGFloat) -> StatusPanel.Anchor {
        let area = bounds(in: visible)
        let x: CGFloat
        switch edge {
        case .bottom, .top: x = rect.midX - size.width / 2
        case .left: x = rect.maxX + gap
        case .right: x = rect.minX - gap - size.width
        }
        let left = clamp(x, area.minX, area.maxX - size.width)
        switch edge {
        case .bottom:
            return .bottomLeft(NSPoint(x: left, y: clamp(rect.maxY + gap, area.minY, area.maxY - size.height)))
        case .top:
            return .topLeft(NSPoint(x: left, y: clamp(rect.minY - gap, area.minY + size.height, area.maxY, keepHigh: true)))
        case .left, .right:
            let top = clamp(rect.midY + size.height / 2, area.minY + size.height, area.maxY, keepHigh: true)
            return .topLeft(NSPoint(x: left, y: top))
        }
    }

    /// Where the panel may be: `visible` (the screen without menu bar and Dock) less a margin at the sides and the
    /// bottom. No margin at the top: hanging from the menu bar the panel starts right under it.
    static func bounds(in visible: NSRect) -> NSRect {
        let m = screenMargin
        return NSRect(x: visible.minX + m, y: visible.minY + m, width: max(0, visible.width - 2 * m),
                      height: max(0, visible.height - m))
    }

    /// `frame`'s origin moved so the frame lies inside `bounds`. A frame taller than `bounds` keeps its top inside
    /// (its bottom with `keepBottom`, for a panel standing on a bottom bar).
    static func origin(of frame: NSRect, keptIn bounds: NSRect, keepBottom: Bool) -> NSPoint {
        NSPoint(
            x: clamp(frame.minX, bounds.minX, bounds.maxX - frame.width),
            y: clamp(frame.minY, bounds.minY, bounds.maxY - frame.height, keepHigh: !keepBottom)
        )
    }

    /// The apps list's height limit so a panel that is `panelHeight` tall with an apps list of `appsHeight` fits
    /// into `available`: at most `AppsSection.maxHeight`, at least `minAppsHeight`.
    static func appsMaxHeight(panelHeight: CGFloat, appsHeight: CGFloat, available: CGFloat) -> CGFloat {
        let rest = max(0, panelHeight - appsHeight)
        return min(AppsSection.maxHeight, max(minAppsHeight, available - rest))
    }

    static let minAppsHeight: CGFloat = 120

    /// `value` within `low…high`; when the range is empty (the panel doesn't fit) `low`, or `high` with `keepHigh`.
    static func clamp(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat, keepHigh: Bool = false) -> CGFloat {
        guard high >= low else { return keepHigh ? high : low }
        return min(max(value, low), high)
    }

    /// The screen showing `rect` (most of it), else the main screen.
    static func screen(for rect: NSRect) -> NSScreen? {
        NSScreen.screens.max { a, b in
            a.frame.intersection(rect).width * a.frame.intersection(rect).height
                < b.frame.intersection(rect).width * b.frame.intersection(rect).height
        }.flatMap { $0.frame.intersects(rect) ? $0 : nil } ?? NSScreen.main
    }
}
