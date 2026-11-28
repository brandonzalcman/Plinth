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
    /// isn't one), after its last member.
    @discardableResult
    public func importPin(_ item: ImportedPage, folderNamed folderName: String? = nil) -> PinImportResult {
        guard Self.isWeb(item.url) else { return .notWeb }
        let wanted = URLCanonical.key(item.url)
        if pins.contains(where: { URLCanonical.key($0.homeURL) == wanted || URLCanonical.key($0.page.url) == wanted }) {
            return .alreadyPinned
        }
        let key = identity.key(for: item.url)
        guard !pins.contains(where: { $0.key == key }) else { return .siteTaken }

        var siteName = identity.siteName(for: key)
        if siteName.isEmpty { siteName = key.host }
        let page = importedPage(item, siteName: siteName)

        // The person's own name for the tab also names the pin.
        var pin = PinnedSite(key: key, name: page.customName ?? siteName, homeURL: item.url, page: page)
        var at = pins.count
        if let folderName = Self.importedFolderName(folderName) {
            if let folder = pins.compactMap(\.folder).first(where: { $0.name == folderName }) {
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
    /// site. A window with nothing selected gets this page selected, as with any page it is given.
    @discardableResult
    public func importOpenPage(_ item: ImportedPage, into window: WindowID) -> TabImportResult {
        guard Self.isWeb(item.url) else { return .notWeb }
        guard let wi = windows.firstIndex(where: { $0.id == window }), !windows[wi].isPrivate else { return .alreadyThere }
        let wanted = URLCanonical.key(item.url)
        let there = pins.contains { URLCanonical.key($0.homeURL) == wanted || URLCanonical.key($0.page.url) == wanted }
            || windows.contains { w in !w.isPrivate && w.sites.contains { $0.pages.contains { URLCanonical.key($0.url) == wanted } } }
            || shelf.contains { $0.pages.contains { URLCanonical.key($0.url) == wanted } }
        guard !there else { return .alreadyThere }

        let key = identity.key(for: item.url)
        if let si = windows[wi].sites.firstIndex(where: { $0.key == key }) {
            let page = importedPage(item, siteName: windows[wi].sites[si].name)
            windows[wi].sites[si].pages.append(page)
            selectIfNothingIs(page.id, site: si, window: wi)
            commit()
            return .added(page.id)
        }
        var siteName = identity.siteName(for: key)
        if siteName.isEmpty { siteName = key.host }
        let page = importedPage(item, siteName: siteName)
        windows[wi].sites.append(Site(key: key, name: siteName, pages: [page]))
        selectIfNothingIs(page.id, site: windows[wi].sites.count - 1, window: wi)
        commit()
        return .added(page.id)
    }

    private func selectIfNothingIs(_ page: PageID, site: Int, window: Int) {
        guard windows[window].selectedPageID == nil else { return }
        windows[window].selectedPageID = page
        windows[window].sites[site].currentPageID = page
        emit(.selectionChanged(windows[window].id))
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
