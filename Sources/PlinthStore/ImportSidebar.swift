import Foundation
import PlinthModel

/// A tab or pin brought over from another browser's sidebar.
public struct ImportedPage: Sendable, Equatable {
    public var url: URL
    /// The page's own title.
    public var title: String
    /// A name the person typed for it in the other browser; kept as the page's custom name.
    public var customName: String?

    public init(url: URL, title: String, customName: String? = nil) {
        self.url = url; self.title = title; self.customName = customName
    }
}

/// What `importPin` did with a page.
public enum PinImportResult: Sendable, Equatable {
    case added(SiteID)
    /// This page is already pinned.
    case alreadyPinned
    /// Another page of the same site holds the site's one pin.
    case siteTaken
    /// Only web addresses can be pinned.
    case notWeb
}

public enum TabImportResult: Sendable, Equatable {
    case added(PageID)
    /// Already open, pinned or on the shelf.
    case alreadyThere
    case notWeb
}

extension BrowserStore {
    /// Pins a page without opening it: no events, no history. It loads when first selected, like a pin
    /// restored at launch. With `folderNamed`, the pin joins the pin folder of that name (made if there
    /// isn't one), after its last member. With spaces, it goes to `space` (the first one when nil);
    /// `shared` shows it in every space on that space's profile.
    @discardableResult
    public func importPin(_ item: ImportedPage, folderNamed folderName: String? = nil, space target: SpaceID? = nil,
                          shared: Bool = false) -> PinImportResult {
        guard Self.isWeb(item.url) else { return .notWeb }
        let home = space(target)?.id ?? spaces.first?.id
        let visible = pins(visibleIn: home)
        let wanted = URLCanonical.key(item.url)
        if visible.contains(where: { URLCanonical.key($0.homeURL) == wanted || URLCanonical.key($0.page.url) == wanted }) {
            return .alreadyPinned
        }
        let key = identity.key(for: item.url)
        guard !visible.contains(where: { $0.key == key }) else { return .siteTaken }

        var siteName = identity.siteName(for: key)
        if siteName.isEmpty { siteName = key.host }
        let page = importedPage(item, siteName: siteName)

        // The person's own name for the tab also names the pin.
        var pin = PinnedSite(key: key, name: page.customName ?? siteName, homeURL: item.url, page: page, space: home,
                             isShared: shared && home != nil)
        var at = pins.count
        if let folderName = Self.importedFolderName(folderName) {
            if let folder = pins.filter({ $0.space == home }).compactMap(\.folder).first(where: { $0.name == folderName }) {
                pin.folder = folder
                if let last = pins.lastIndex(where: { $0.folder?.id == folder.id }) { at = last + 1 }
            } else {
                pin.folder = PinFolder(name: folderName)
            }
        }
        pins.insert(pin, at: at)
        commit()
        return .added(pin.id)
    }

    /// The name `importPin` gives a pin folder: trimmed and as short as folder names are kept.
    public static func importedFolderName(_ name: String?) -> String? {
        guard let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(40)).trimmingCharacters(in: .whitespaces)
    }

    /// Adds a page to the end of a window's bar without selecting or loading it and without a history
    /// entry, so importing many tabs doesn't fetch them all at once. A page of an open site joins that
    /// site. A bar with nothing selected gets this page selected, as with any page it is given. With
    /// spaces, it joins `space`'s bar (the window's own when nil).
    @discardableResult
    public func importOpenPage(_ item: ImportedPage, into window: WindowID, space target: SpaceID? = nil) -> TabImportResult {
        guard Self.isWeb(item.url) else { return .notWeb }
        guard let wi = windows.firstIndex(where: { $0.id == window }), !windows[wi].isPrivate else { return .alreadyThere }
        let home = windows[wi].spaceID
        let there = space(target)?.id ?? home
        guard !holds(item.url, space: there) else { return .alreadyThere }
        if let there { windows[wi].show(there) }

        let key = identity.key(for: item.url)
        let added: PageID
        var selected = false
        if let si = windows[wi].sites.firstIndex(where: { $0.key == key }) {
            let page = importedPage(item, siteName: windows[wi].sites[si].name)
            windows[wi].sites[si].pages.append(page)
            selected = selectIfNothingIs(page.id, site: si, window: wi)
            added = page.id
        } else {
            var siteName = identity.siteName(for: key)
            if siteName.isEmpty { siteName = key.host }
            let page = importedPage(item, siteName: siteName)
            windows[wi].sites.append(Site(key: key, name: siteName, pages: [page]))
            selected = selectIfNothingIs(page.id, site: windows[wi].sites.count - 1, window: wi)
            added = page.id
        }
        if let home { windows[wi].show(home) }
        if selected, there == home { emit(.selectionChanged(windows[wi].id)) }
        commit()
        return .added(added)
    }

    /// Puts an imported page on a space's shelf.
    @discardableResult
    public func importShelvedPage(_ item: ImportedPage, space target: SpaceID? = nil) -> TabImportResult {
        guard Self.isWeb(item.url) else { return .notWeb }
        let there = space(target)?.id ?? spaces.first?.id
        guard !holds(item.url, space: there) else { return .alreadyThere }
        let key = identity.key(for: item.url)
        var siteName = identity.siteName(for: key)
        if siteName.isEmpty { siteName = key.host }
        let page = importedPage(item, siteName: siteName)
        addToShelf([page], key: key, name: siteName, space: there, quiet: true)
        commit()
        return .added(page.id)
    }

    /// The address is already open, pinned or shelved in this space (anywhere, without spaces).
    private func holds(_ url: URL, space: SpaceID?) -> Bool {
        let wanted = URLCanonical.key(url)
        if pins(visibleIn: space).contains(where: { URLCanonical.key($0.homeURL) == wanted || URLCanonical.key($0.page.url) == wanted }) {
            return true
        }
        for w in windows where !w.isPrivate {
            let sites = space == nil || w.spaceID == space ? w.sites : w.parked.first { $0.space == space }?.sites ?? []
            if sites.contains(where: { $0.pages.contains { URLCanonical.key($0.url) == wanted } }) { return true }
        }
        return shelf.contains { $0.space == space && $0.pages.contains { URLCanonical.key($0.url) == wanted } }
    }

    private func selectIfNothingIs(_ page: PageID, site: Int, window: Int) -> Bool {
        guard windows[window].selectedPageID == nil else { return false }
        windows[window].selectedPageID = page
        windows[window].sites[site].currentPageID = page
        return true
    }

    private func importedPage(_ item: ImportedPage, siteName: String) -> Page {
        let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let custom = item.customName?.trimmingCharacters(in: .whitespacesAndNewlines)
        var page = Page(url: item.url, rawTitle: title, name: "", customName: custom?.isEmpty == false ? custom : nil,
                        usage: Usage(at: now()))
        page.name = displayName(page, siteName: siteName)
        return page
    }

    private static func isWeb(_ url: URL) -> Bool {
        let scheme = url.scheme?.lowercased()
        return (scheme == "http" || scheme == "https") && url.host?.isEmpty == false
    }
}
