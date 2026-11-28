import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// What the layout engine takes and what the bar view draws.

public enum BarTextStyle: Sendable, Hashable {
    /// 13 pt medium: a page name that is not current.
    case page
    /// 13 pt semibold: the current page.
    case currentPage
    /// 13 pt regular: a faded single-page site, and the search button.
    case regular
}

/// Sizes in points, taken from the bar artboard.
public struct BarMetrics: Sendable, Equatable {
    public var barHeight: CGFloat = 64
    public var sideInset: CGFloat = 20
    public var bottomInset: CGFloat = 16
    public var barCornerRadius: CGFloat = 20
    public var barPadding: CGFloat = 10
    public var itemGap: CGFloat = 8
    /// Pin tiles, the new-page button, and the height of every page button.
    public var tile: CGFloat = 44
    public var tileCornerRadius: CGFloat = 12
    public var dividerWidth: CGFloat = 1
    public var dividerHeight: CGFloat = 28
    public var capsuleHeight: CGFloat = 48
    public var capsuleCornerRadius: CGFloat = 14
    public var capsuleLeading: CGFloat = 10
    public var capsuleTrailing: CGFloat = 2
    public var capsuleGap: CGFloat = 2
    public var iconSize: CGFloat = 16
    public var iconCornerRadius: CGFloat = 4
    /// Space between a capsule's icon and its first page button (on top of `capsuleGap`).
    public var iconTrailing: CGFloat = 4
    public var pagePadding: CGFloat = 10
    public var currentPagePadding: CGFloat = 14
    /// A single-page site drawn on its own: horizontal padding and icon-to-text gap.
    public var singlePadding: CGFloat = 12
    public var singleIconGap: CGFloat = 8
    public var searchPadding: CGFloat = 14
    public var searchGap: CGFloat = 12
    /// Names are never shortened below this many points of text.
    public var minLabelWidth: CGFloat = 36
    /// When the tabs do not fit at natural width, every page that is not on screen keeps at most this much name.
    public var compactLabelWidth: CGFloat = 96
    /// Names are never drawn wider than this, however much room there is.
    public var maxLabelWidth: CGFloat = 180

    /// Natural widths are used only while the bar has this much room to spare, so the selected page
    /// growing (or a split pair appearing) can never tip a bar that was deciding on natural widths into overflow.
    public var naturalSlack: CGFloat = 48
    /// Once compact, the bar returns to natural widths only with this much more room than it takes to stay natural (a bit over one full-width tab),
    /// so opening, closing or resizing near the threshold does not flip every tab back and forth.
    public var compactHysteresis: CGFloat = 240
    /// Room the overflow tile takes from the sites region while the strip scrolls: the tile and its gap.
    public var overflowReserve: CGFloat { tile + itemGap }

    public init() {}
    public static let standard = BarMetrics()
}

public struct BarInput: Sendable, Equatable {
    public var pins: [PinnedSite]
    public var sites: [Site]
    /// The page with focus.
    public var selected: PageID?
    public var split: SplitPair?
    /// Whether the previous layout of this bar was compact; lets the engine add hysteresis to the switch.
    public var wasCompact: Bool

    public init(pins: [PinnedSite], sites: [Site], selected: PageID?, split: SplitPair?, wasCompact: Bool = false) {
        self.pins = pins; self.sites = sites; self.selected = selected; self.split = split; self.wasCompact = wasCompact
    }
}

public enum SplitRole: Sendable, Equatable { case leading, trailing }

public struct BarPinItem: Identifiable, Sendable, Equatable {
    public var id: SiteID
    public var pageID: PageID
    public var key: SiteKey
    public var name: String
    public var isCurrent: Bool
    /// 1...9 when ⌘-number reaches this page.
    public var shortcut: Int?
    public var folderID: UUID?

    public init(id: SiteID, pageID: PageID, key: SiteKey, name: String, isCurrent: Bool, shortcut: Int?, folderID: UUID? = nil) {
        self.id = id; self.pageID = pageID; self.key = key; self.name = name; self.isCurrent = isCurrent; self.shortcut = shortcut
        self.folderID = folderID
    }
}

/// A pin folder as one tile: its members in order. Always one pin tile wide.
public struct BarFolderItem: Identifiable, Sendable, Equatable {
    public var id: UUID
    public var name: String
    public var members: [BarPinItem]
    /// One of the members is the current page.
    public var isCurrent: Bool

    public init(id: UUID, name: String, members: [BarPinItem]) {
        self.id = id; self.name = name; self.members = members; self.isCurrent = members.contains { $0.isCurrent }
    }
}

/// One tile in the pins block: a pin on its own, or a folder.
public enum BarPinSlot: Identifiable, Sendable, Equatable {
    case pin(BarPinItem)
    case folder(BarFolderItem)

    public var id: String {
        switch self {
        case .pin(let p): return "pin-" + p.id.raw.uuidString
        case .folder(let f): return "folder-" + f.id.uuidString
        }
    }
}

public struct BarPageItem: Identifiable, Sendable, Equatable {
    public var id: PageID
    /// The name as drawn. The view truncates with an ellipsis to `labelWidth`.
    public var name: String
    /// Width given to the text alone, excluding padding.
    public var labelWidth: CGFloat
    /// Filled with the accent: the focused page, and its split partner.
    public var isCurrent: Bool
    public var fade: FadeStage
    public var shortcut: Int?
    public var splitRole: SplitRole?

    public init(id: PageID, name: String, labelWidth: CGFloat, isCurrent: Bool, fade: FadeStage, shortcut: Int?, splitRole: SplitRole?) {
        self.id = id; self.name = name; self.labelWidth = labelWidth; self.isCurrent = isCurrent
        self.fade = fade; self.shortcut = shortcut; self.splitRole = splitRole
    }
}

public enum BarSiteForm: Sendable, Equatable {
    /// One page: icon and page name in one button, no capsule background.
    case single
    /// Two or more pages inside a capsule led by the site icon.
    case capsule
    /// Icon, site name and a page count; `pages` is empty. Either overflow (the name, until it is
    /// shortened away) or folded by hand (`BarSiteItem.isFolded`: icon and count only).
    case collapsed
}

public struct BarSiteItem: Identifiable, Sendable, Equatable {
    public var id: SiteID
    public var key: SiteKey
    public var name: String
    public var form: BarSiteForm
    public var fade: FadeStage
    public var isKept: Bool
    public var pages: [BarPageItem]
    public var pageCount: Int
    /// Width given to the site name when collapsed, excluding padding.
    public var labelWidth: CGFloat
    /// Full outer width of the item.
    public var width: CGFloat
    /// Collapsed because the user folded it, not because the bar ran out of room.
    public var isFolded: Bool
    /// Compact layout: every page button has the same padding and a name capped at `compactLabelWidth`,
    /// whether or not it is the current page, so selecting never changes a width.
    public var compact: Bool

    public init(id: SiteID, key: SiteKey, name: String, form: BarSiteForm, fade: FadeStage, isKept: Bool,
                pages: [BarPageItem], pageCount: Int, labelWidth: CGFloat, width: CGFloat, isFolded: Bool = false, compact: Bool = false) {
        self.id = id; self.key = key; self.name = name; self.form = form; self.fade = fade; self.isKept = isKept
        self.pages = pages; self.pageCount = pageCount; self.labelWidth = labelWidth; self.width = width
        self.isFolded = isFolded; self.compact = compact
    }
}

public struct BarLayout: Sendable, Equatable {
    /// Every pin, folder members included, in bar order.
    public var pins: [BarPinItem]
    /// The tiles of the pins block, in order: a folder is one tile however many pins it holds.
    public var pinSlots: [BarPinSlot] = []
    public var sites: [BarSiteItem]
    /// Width of the sites region as laid out.
    public var sitesWidth: CGFloat
    /// Width the sites region may occupy before it has to scroll (less the overflow tile while scrolling).
    public var sitesAvailable: CGFloat
    /// True only when the compact widths do not fit either. The strip then scrolls and an overflow tile
    /// follows it; `sitesAvailable` already has the tile's room taken off.
    public var scrolls: Bool
    /// The tabs did not fit at natural widths, so every page button is at its fixed compact width.
    public var compact: Bool

    public init(pins: [BarPinItem], pinSlots: [BarPinSlot]? = nil, sites: [BarSiteItem], sitesWidth: CGFloat, sitesAvailable: CGFloat, scrolls: Bool, compact: Bool = false) {
        self.compact = compact
        self.pins = pins; self.pinSlots = pinSlots ?? pins.map { .pin($0) }; self.sites = sites; self.sitesWidth = sitesWidth; self.sitesAvailable = sitesAvailable; self.scrolls = scrolls
    }
}

/// Implemented by `PlinthLayout.BarLayoutEngine`. Pure.
public protocol BarLayouting: Sendable {
    /// - Parameters:
    ///   - barWidth: the bar's full outer width (window width minus both side insets).
    ///   - measure: width of a string in a text style, in points.
    func layout(_ input: BarInput, barWidth: CGFloat, metrics: BarMetrics,
                measure: (String, BarTextStyle) -> CGFloat) -> BarLayout
}

/// Everything the bar can ask for. The bar view only reports; the shell decides.
public enum BarAction: Sendable, Equatable {
    case selectPage(PageID)
    case closePage(PageID)
    case selectPin(SiteID)
    /// A collapsed site was clicked.
    case selectSite(SiteID)
    /// The icon at the head of a capsule (fold it) or of a folded site (unfold it) was clicked.
    case toggleFold(SiteID)
    case newPage
    case openCommandBar
    case openShelf
    /// The downloads tray button, next to the shelf.
    case openDownloads
    /// The back, forward and reload buttons at the left of the bar (reload turns into stop while loading).
    case goBack
    case goForward
    case reload
    case stopLoading
    case setKept(SiteID, Bool)
    case pinSite(SiteID)
    case unpin(SiteID)
    /// Put a pin in a folder (a new one when the id is nil, named `PinFolder.defaultName`).
    case movePinToFolder(SiteID, folder: UUID?)
    /// A pin was dropped on another pin: the two become a new folder (or, if the other is in a
    /// folder, the pin joins it).
    case groupPins(SiteID, onto: SiteID)
    case removePinFromFolder(SiteID)
    case renamePinFolder(UUID, String)
    /// Dissolve a folder: its pins go back among the others.
    case ungroupPinFolder(UUID)
    case resetPin(SiteID)
    case shelveSite(SiteID)
    case closeSite(SiteID)
    case renamePage(PageID, String?)
    /// Show this page beside the current one.
    case splitWithCurrent(PageID)
    case endSplit
    /// A site (single button, capsule or collapsed item) was dragged to a new position among the
    /// window's sites. `toIndex` is the index in `WindowState.sites` after removal (store semantics).
    case moveSite(SiteID, toIndex: Int)
    /// A page was dragged to a new position inside its own capsule. `toIndex` is the index in the
    /// site's `pages` after removal.
    case movePage(PageID, toIndex: Int)
    /// A page was dropped onto another page: show the two side by side (dragged one trailing).
    case splitPages(PageID, onto: PageID)
    case moveSiteToSpace(SiteID, SpaceID)
    case movePinToSpace(SiteID, SpaceID)
    case setPinShared(SiteID, Bool)
}
