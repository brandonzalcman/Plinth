import SwiftUI
import AppKit
import PlinthModel

/// Plinth's only chrome: the floating bar that lists open pages by name, grouped by website.
///
/// The view draws a `BarLayout`; it never decides what overflows. Place it at the bottom of the
/// window with `metrics.sideInset` / `metrics.bottomInset` padding. It fills the width it is
/// given and is `metrics.barHeight` tall.
public struct BottomBarView: View {
    private let layoutForWidth: (CGFloat) -> BarLayout
    private let metrics: BarMetrics
    private let accent: Color
    private let icon: (SiteKey) -> NSImage?
    private let onAction: (BarAction) -> Void
    private let downloads: BarDownloadsState?
    private let nav: BarNavState

    @Environment(\.colorScheme) private var colorScheme
    private let spaces: [BarSpaceTarget]
    private let sharedPins: Set<SiteID>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drag: BarDragModel
    @State private var pinDrag = PinDragModel()

    /// - Parameters:
    ///   - layoutForWidth: returns the layout for a bar of the given outer width. It is called with the
    ///     view's width less `BottomBarView.reservedWidth(metrics:)`, the room the shelf button takes,
    ///     which the layout engine does not know about.
    ///   - icon: the site's favicon if it has loaded, else nil.
    ///   - downloads: when non-nil, a downloads button sits next to the shelf button.
    public init(layoutForWidth: @escaping (CGFloat) -> BarLayout,
                metrics: BarMetrics = .standard,
                accent: Color,
                icon: @escaping (SiteKey) -> NSImage?,
                downloads: BarDownloadsState? = nil,
                nav: BarNavState = BarNavState(),
                spaces: [BarSpaceTarget] = [],
                sharedPins: Set<SiteID>? = nil,
                onAction: @escaping (BarAction) -> Void) {
        self.spaces = spaces
        self.sharedPins = sharedPins
        self.downloads = downloads
        self.nav = nav
        self.layoutForWidth = layoutForWidth
        self.metrics = metrics
        self.accent = accent
        self.icon = icon
        self.onAction = onAction
        _drag = State(initialValue: BarDragModel(itemGap: metrics.itemGap))
    }

    static let shelfWidth: CGFloat = 32
    static let shelfGap: CGFloat = 4

    /// Width the bar keeps back from the layout engine: the shelf button, its gap, and the
    /// gap on the far side of the flexible space.
    public static func reservedWidth(metrics: BarMetrics = .standard, withDownloads: Bool = false) -> CGFloat {
        navWidth(metrics: metrics) + shelfWidth + shelfGap + metrics.itemGap + (withDownloads ? shelfWidth + shelfGap : 0)
    }

    static let navButtonWidth: CGFloat = 28
    static let navGap: CGFloat = 2

    /// The back, forward and reload buttons and the gap after them.
    static func navWidth(metrics: BarMetrics) -> CGFloat {
        navButtonWidth * 3 + navGap * 2 + metrics.itemGap
    }

    /// Wires drops to actions. The model's closure is not observed, so setting it here is harmless.
    private func configureDrag() {
        let onAction = onAction
        drag.dropAnimation = reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.86)
        pinDrag.dropAnimation = drag.dropAnimation
        pinDrag.onDrop = onAction
        drag.onDrop = { outcome in
            switch outcome {
            case .none: break
            case .moveSite(let id, let index): onAction(.moveSite(id, toIndex: index))
            case .movePage(let id, let index): onAction(.movePage(id, toIndex: index))
            case .split(let page, let target): onAction(.splitPages(page, onto: target))
            }
        }
    }

    public var body: some View {
        let palette = BarPalette.resolve(colorScheme)
        let ctx = BarContext(metrics: metrics, palette: palette, accent: accent, icon: icon,
                             onAction: onAction, reduceMotion: reduceMotion, drag: drag, pinDrag: pinDrag,
                             spaces: spaces, sharedPins: sharedPins)
        let _ = configureDrag()
        let shape = RoundedRectangle(cornerRadius: metrics.barCornerRadius, style: .continuous)
        GeometryReader { geo in
            let width = geo.size.width
            if width > 1 {
                BarContent(layout: layoutForWidth(max(0, width - Self.reservedWidth(metrics: metrics, withDownloads: downloads != nil))),
                           width: width, downloads: downloads, nav: nav, ctx: ctx)
            }
        }
        .frame(height: metrics.barHeight)
        .background {
            shape.fill(palette.bar)
                .shadow(color: palette.shadow, radius: 16, x: 0, y: 10)   // CSS 0 10px 32px: blur 32 = radius 16
        }
        .overlay { shape.strokeBorder(palette.barBorder, lineWidth: 1).allowsHitTesting(false) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Open pages")
    }
}

/// The row inside the bar's chrome.
private struct BarContent: View {
    let layout: BarLayout
    let width: CGFloat
    let downloads: BarDownloadsState?
    let nav: BarNavState
    let ctx: BarContext

    @State private var moreBefore = false
    @State private var moreAfter = false
    @State private var scrollPosition = ScrollPosition(edge: .leading)
    @State private var scrollX: CGFloat = 0

    private var searchWidth: CGFloat {
        ctx.metrics.searchPadding * 2 + BarTextMeasurer.width("Search", style: .regular)
            + ctx.metrics.searchGap + BarTextMeasurer.width("⌘L", style: .regular)
    }

    /// Room actually left for the sites region, from this view's own arithmetic.
    private var sitesRoom: CGFloat {
        let m = ctx.metrics
        let pins = CGFloat(layout.pinSlots.count)
        var fixed = m.barPadding * 2
        fixed += BottomBarView.navWidth(metrics: m)                            // back, forward, reload
        fixed += pins * (m.tile + m.itemGap)                                   // pins, each with its gap
        if !layout.pinSlots.isEmpty { fixed += m.dividerWidth + m.itemGap }        // divider
        fixed += m.itemGap + m.tile                                            // gap, new page
        fixed += m.itemGap * 2                                                 // either side of the flexible space
        fixed += BottomBarView.shelfWidth + BottomBarView.shelfGap + searchWidth
        if downloads != nil { fixed += BottomBarView.shelfWidth + BottomBarView.shelfGap }
        return max(0, width - fixed)
    }

    private var currentPage: PageID? {
        for site in layout.sites { if let page = site.pages.first(where: \.isCurrent) { return page.id } }
        return nil
    }

    /// Where the site holding the current page sits inside the sites row, in the row's own coordinates.
    private var currentSiteRange: ClosedRange<CGFloat>? {
        var x: CGFloat = 0
        for site in layout.sites {
            if site.pages.contains(where: \.isCurrent) { return x...(x + site.width) }
            x += site.width + ctx.metrics.itemGap
        }
        return nil
    }

    var body: some View {
        let m = ctx.metrics
        let room = sitesRoom
        // The layout says whether to scroll; if its idea of the room and ours ever differ,
        // scrolling is also the fallback, so nothing can push the search button off the bar.
        let scrolls = layout.scrolls || layout.sitesWidth > room + 0.5
        // While the strip scrolls, the overflow tile sits right after it and takes its room from the strip.
        let viewport = scrolls ? max(0, room - m.overflowReserve) : min(layout.sitesWidth, room)
        let _ = { ctx.drag.layout = layout }()
        let _ = { ctx.pinDrag.order = layout.pinSlots.map { slot in
            switch slot {
            case .pin(let pin): PinDropTarget.pin(pin.id)
            case .folder(let f): PinDropTarget.folder(f.id)
            }
        } }()
        HStack(spacing: m.itemGap) {
            NavButtons(state: nav, ctx: ctx)
            let folders = layout.pinSlots.compactMap { slot -> BarFolderItem? in
                if case .folder(let f) = slot { return f } else { return nil }
            }
            ForEach(layout.pinSlots) { slot in
                switch slot {
                case .pin(let pin): PinTileView(pin: pin, folders: folders, ctx: ctx).transition(itemTransition)
                    .zIndex(ctx.pinDrag.isDragging(pin: pin.id) ? 1 : 0)
                case .folder(let f): FolderTileView(folder: f, folders: folders, ctx: ctx).transition(itemTransition)
                }
            }
            if !layout.pinSlots.isEmpty {
                Rectangle()
                    .fill(ctx.palette.divider)
                    .frame(width: m.dividerWidth, height: m.dividerHeight)
                    .accessibilityHidden(true)
            }
            if !layout.sites.isEmpty {
                sitesRegion(scrolls: scrolls, viewport: viewport)
                    .frame(width: viewport, height: m.barHeight, alignment: .leading)
                    .zIndex(ctx.drag.isDragging ? 1 : 0)   // a dragged item passes over the new-page button
                if scrolls { OverflowTile(layout: layout, ctx: ctx) }
            }
            NewPageButton(ctx: ctx)
            Spacer(minLength: 0)
            HStack(spacing: BottomBarView.shelfGap) {
                ShelfButton(ctx: ctx)
                if let downloads { DownloadsButton(state: downloads, ctx: ctx) }
                SearchButton(width: searchWidth, ctx: ctx)
            }
        }
        .padding(.horizontal, m.barPadding)
        .frame(width: width, height: m.barHeight, alignment: .leading)
        .coordinateSpace(.named(PinDragModel.space))
        .animation(ctx.reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.86),
                   value: BarLayoutSignature(layout))
    }

    private var itemTransition: AnyTransition {
        ctx.reduceMotion ? .opacity : .scale(scale: 0.9).combined(with: .opacity)
    }

    /// The sites, full bar height so the split bracket has room beneath the buttons.
    private var sitesRow: some View {
        HStack(spacing: ctx.metrics.itemGap) {
            ForEach(layout.sites) { site in
                SiteItemView(site: site, ctx: ctx)
                    .transition(itemTransition)
                    .zIndex(ctx.drag.contains(site: site.id) ? 1 : 0)
            }
        }
        .frame(height: ctx.metrics.barHeight)
        .coordinateSpace(.named(BarDragModel.space))
        .overlay(alignment: .topLeading) { insertionMarker }
        .overlayPreferenceValue(SplitAnchorKey.self) { anchors in
            GeometryReader { proxy in
                if !anchors.isEmpty {
                    SplitBracket(rects: anchors.map { proxy[$0] })
                        .stroke(ctx.palette.accentLine(ctx.accent),
                                style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    /// Where a dragged site or page would land.
    @ViewBuilder
    private var insertionMarker: some View {
        if let x = ctx.drag.markerX {
            let height = ctx.metrics.dividerHeight + 8
            Capsule()
                .fill(ctx.palette.accentLine(ctx.accent))
                .frame(width: 3, height: height)
                .offset(x: x - 1.5, y: (ctx.metrics.barHeight - height) / 2)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .transition(.opacity)
        }
    }

    @ViewBuilder
    private func sitesRegion(scrolls: Bool, viewport: CGFloat) -> some View {
        if scrolls {
            ScrollView(.horizontal) {
                sitesRow
            }
            .scrollPosition($scrollPosition)
            .scrollIndicators(.hidden)
            .onScrollGeometryChange(for: ScrollEdges3.self) { geo in
                ScrollEdges3(before: geo.contentOffset.x > 1,
                             after: geo.contentOffset.x + geo.containerSize.width < geo.contentSize.width - 1,
                             x: geo.contentOffset.x)
            } action: { _, edges in
                moreBefore = edges.before
                moreAfter = edges.after
                scrollX = edges.x
            }
            .mask(edgeMask)
            .onChange(of: RevealKey(page: currentPage, range: currentSiteRange, viewport: viewport)) { _, key in
                reveal(key.range, viewport: viewport, animated: true)
            }
            .onAppear { reveal(currentSiteRange, viewport: viewport, animated: false) }
        } else {
            sitesRow
        }
    }

    /// Scrolls only as far as it takes to bring the current page's site fully into view; a site
    /// that is already visible never moves the strip, so selecting a tab never shifts the others.
    private func reveal(_ range: ClosedRange<CGFloat>?, viewport: CGFloat, animated: Bool) {
        guard let range, viewport > 0 else { return }
        let pad: CGFloat = 24   // clear of the edge fades
        var target: CGFloat?
        if range.lowerBound < scrollX + pad { target = max(0, range.lowerBound - pad) }
        else if range.upperBound > scrollX + viewport - pad { target = min(range.lowerBound, range.upperBound - viewport + pad) }
        guard let target, abs(target - scrollX) > 0.5 else { return }
        if animated && !ctx.reduceMotion {
            withAnimation(.easeOut(duration: 0.22)) { scrollPosition.scrollTo(x: target) }
        } else {
            scrollPosition.scrollTo(x: target)
        }
    }

    /// Soft fades on whichever edges have more to scroll to.
    private var edgeMask: some View {
        HStack(spacing: 0) {
            LinearGradient(colors: [.black.opacity(moreBefore ? 0 : 1), .black], startPoint: .leading, endPoint: .trailing)
                .frame(width: 20)
            Rectangle().fill(.black)
            LinearGradient(colors: [.black, .black.opacity(moreAfter ? 0 : 1)], startPoint: .leading, endPoint: .trailing)
                .frame(width: 20)
        }
    }
}

private struct ScrollEdges3: Equatable { var before: Bool; var after: Bool; var x: CGFloat }

private struct RevealKey: Equatable {
    var page: PageID?
    var range: ClosedRange<CGFloat>?
    var viewport: CGFloat
}

// MARK: - Overflow tile

/// Shown after the strip while it scrolls: the number of open pages, and a menu listing every one.
/// It is how a page that is scrolled out of sight is always one click away.
private struct OverflowTile: View {
    let layout: BarLayout
    let ctx: BarContext
    @State private var hovering = false

    private var total: Int { layout.sites.reduce(0) { $0 + $1.pageCount } }

    var body: some View {
        let m = ctx.metrics
        let shape = RoundedRectangle(cornerRadius: m.tileCornerRadius, style: .continuous)
        Menu {
            ForEach(layout.sites) { site in
                if site.pages.isEmpty {
                    Button("\(site.name) (\(site.pageCount))") { ctx.onAction(.selectSite(site.id)) }
                } else {
                    ForEach(site.pages) { page in
                        Toggle(page.name.isEmpty ? site.name : page.name,
                               isOn: Binding(get: { page.isCurrent }, set: { _ in ctx.onAction(.selectPage(page.id)) }))
                    }
                }
                if site.id != layout.sites.last?.id { Divider() }
            }
        } label: {
            HStack(spacing: 3) {
                Text("\(total)").font(.system(size: 12, weight: .semibold).monospacedDigit())
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
            }
            .foregroundStyle(ctx.palette.text)
            .frame(width: m.tile, height: m.tile)
            .background { shape.fill(hovering ? ctx.palette.hover : ctx.palette.searchFill) }
            .overlay { shape.strokeBorder(ctx.palette.searchBorder, lineWidth: 1) }
            .contentShape(shape)
        }
        .menuStyle(.button)
        .buttonStyle(BarPressStyle())
        .menuIndicator(.hidden)
        .onHover { over in withAnimation(ctx.hoverAnimation) { hovering = over } }
        .help("All open pages")
        .accessibilityLabel("All \(total) open pages")
    }
}

// MARK: - Fixed buttons

private struct NewPageButton: View {
    let ctx: BarContext
    @State private var hovering = false

    var body: some View {
        let m = ctx.metrics
        let shape = RoundedRectangle(cornerRadius: m.tileCornerRadius, style: .continuous)
        Button { ctx.onAction(.newPage) } label: {
            // The artboard's glyph: an 18 pt box, arms from 5 to 19 of 24, stroke 2, round caps.
            Path { path in
                path.move(to: CGPoint(x: 9, y: 3.75)); path.addLine(to: CGPoint(x: 9, y: 14.25))
                path.move(to: CGPoint(x: 3.75, y: 9)); path.addLine(to: CGPoint(x: 14.25, y: 9))
            }
            .stroke(ctx.palette.text, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            .frame(width: 18, height: 18)
            .frame(width: m.tile, height: m.tile)
            .background { if hovering { shape.fill(ctx.palette.hover) } }
            .contentShape(shape)
        }
        .buttonStyle(BarPressStyle())
        .onHover { over in withAnimation(ctx.hoverAnimation) { hovering = over } }
        .help("New page  ⌘T")
        .accessibilityLabel("New page")
    }
}

private struct ShelfButton: View {
    let ctx: BarContext
    @State private var hovering = false

    var body: some View {
        let m = ctx.metrics
        let shape = RoundedRectangle(cornerRadius: m.tileCornerRadius, style: .continuous)
        Button { ctx.onAction(.openShelf) } label: {
            Image(systemName: "tray")
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(ctx.palette.text)
                .frame(width: BottomBarView.shelfWidth, height: m.tile)
                .background { if hovering { shape.fill(ctx.palette.hover) } }
                .contentShape(shape)
        }
        .buttonStyle(BarPressStyle())
        .onHover { over in withAnimation(ctx.hoverAnimation) { hovering = over } }
        .help("Shelf: pages that have been put away")
        .accessibilityLabel("Shelf")
    }
}

/// The downloads tray button: a tray-style arrow that turns into a progress ring while something
/// downloads (a spinning arc when no running download knows its size), with a count badge when
/// more than one is running.
private struct DownloadsButton: View {
    let state: BarDownloadsState
    let ctx: BarContext
    @State private var hovering = false
    @State private var spin = false

    var body: some View {
        let m = ctx.metrics
        let shape = RoundedRectangle(cornerRadius: m.tileCornerRadius, style: .continuous)
        let running = state.runningCount > 0
        Button { ctx.onAction(.openDownloads) } label: {
            ZStack {
                if running {
                    let ring = Circle().inset(by: 0.75)
                    ring.stroke(ctx.palette.divider, lineWidth: 1.5)
                    if let progress = state.progress {
                        ring.trim(from: 0, to: max(progress, 0.04))
                            .stroke(ctx.accent, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    } else {
                        ring.trim(from: 0, to: 0.28)
                            .stroke(ctx.accent, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                            .rotationEffect(.degrees(spin ? 270 : -90))
                    }
                }
                Image(systemName: "arrow.down")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(running ? ctx.accent : ctx.palette.text)
            }
            .frame(width: 22, height: 22)
            .overlay(alignment: .topTrailing) {
                if state.runningCount > 1 {
                    Text("\(min(state.runningCount, 9))")
                        .font(.system(size: 8.5, weight: .bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .frame(minWidth: 12, minHeight: 12)
                        .background(Capsule().fill(ctx.accent))
                        .offset(x: 6, y: -5)
                        .accessibilityHidden(true)
                }
            }
            .frame(width: BottomBarView.shelfWidth, height: m.tile)
            .background { if hovering { shape.fill(ctx.palette.hover) } }
            .contentShape(shape)
        }
        .buttonStyle(BarPressStyle())
        .onHover { over in withAnimation(ctx.hoverAnimation) { hovering = over } }
        .onAppear { startSpinning() }
        .onChange(of: state.progress == nil && running) { _, _ in startSpinning() }
        .help("Downloads")
        .accessibilityLabel(state.accessibilityText)
    }

    private func startSpinning() {
        guard !ctx.reduceMotion, state.runningCount > 0, state.progress == nil else { spin = false; return }
        spin = false
        withAnimation(.linear(duration: 1).repeatForever(autoreverses: false)) { spin = true }
    }
}

private struct SearchButton: View {
    let width: CGFloat
    let ctx: BarContext
    @State private var hovering = false

    var body: some View {
        let m = ctx.metrics
        let shape = RoundedRectangle(cornerRadius: m.tileCornerRadius, style: .continuous)
        Button { ctx.onAction(.openCommandBar) } label: {
            HStack(spacing: m.searchGap) {
                Text("Search")
                Text("⌘L")
            }
            .font(ctx.font(.regular))
            .foregroundStyle(ctx.palette.text)
            .lineLimit(1)
            .fixedSize()
            .frame(width: width, height: m.tile)
            .background {
                shape.fill(ctx.palette.searchFill)
                if hovering { shape.fill(ctx.palette.hover) }
            }
            .overlay { shape.strokeBorder(ctx.palette.searchBorder, lineWidth: 1) }
            .contentShape(shape)
        }
        .buttonStyle(BarPressStyle())
        .onHover { over in withAnimation(ctx.hoverAnimation) { hovering = over } }
        .help("Search pages, history and the web  ⌘L")
        .contextMenu {
            Button("Open Shelf") { ctx.onAction(.openShelf) }
        }
        .accessibilityLabel("Search")
    }
}


/// Back, forward and reload (stop while loading), at the left of the bar.
private struct NavButtons: View {
    let state: BarNavState
    let ctx: BarContext

    var body: some View {
        HStack(spacing: BottomBarView.navGap) {
            NavButton(symbol: "chevron.left", help: "Back  ⌘[", label: "Back", enabled: state.canGoBack, ctx: ctx) { ctx.onAction(.goBack) }
            NavButton(symbol: "chevron.right", help: "Forward  ⌘]", label: "Forward", enabled: state.canGoForward, ctx: ctx) { ctx.onAction(.goForward) }
            if state.isLoading {
                NavButton(symbol: "xmark", help: "Stop loading", label: "Stop", enabled: true, ctx: ctx) { ctx.onAction(.stopLoading) }
            } else {
                NavButton(symbol: "arrow.clockwise", help: "Reload  ⌘R", label: "Reload", enabled: state.hasPage, ctx: ctx) { ctx.onAction(.reload) }
            }
        }
    }
}

private struct NavButton: View {
    let symbol: String
    let help: String
    let label: String
    let enabled: Bool
    let ctx: BarContext
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let m = ctx.metrics
        let shape = RoundedRectangle(cornerRadius: m.tileCornerRadius, style: .continuous)
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(ctx.palette.text.opacity(enabled ? 1 : 0.32))
                .frame(width: BottomBarView.navButtonWidth, height: m.tile)
                .background { if hovering && enabled { shape.fill(ctx.palette.hover) } }
                .contentShape(shape)
        }
        .buttonStyle(BarPressStyle())
        .disabled(!enabled)
        .onHover { over in withAnimation(ctx.hoverAnimation) { hovering = over } }
        .help(help)
        .accessibilityLabel(label)
    }
}
