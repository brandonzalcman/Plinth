import Foundation
import PlinthModel

extension BrowserStore {
    /// The one space sync carries; nil without spaces.
    private var syncedSpace: SpaceID? { space(syncSpaceID)?.id ?? spaces.first?.id }

    /// The synced part of the store: pins, shelf and history. Windows never sync, and neither do
    /// spaces yet: only one space's pins and shelf and the default profile's history go.
    public func syncPayload() -> SyncPayload {
        guard let first = syncedSpace else { return SyncPayload(pins: pins, shelf: shelf, history: history) }
        // The payload carries no space, so another Mac files them in its own first space.
        let syncedPins = pins.filter { $0.space == first }.map { pin in
            var p = pin; p.space = nil; p.isShared = false; return p
        }
        let syncedShelf = shelf.filter { $0.space == first }.map { entry in
            var e = entry; e.space = nil; return e
        }
        return SyncPayload(pins: syncedPins, shelf: syncedShelf, history: history.filter { $0.profile == nil })
    }

    /// Replaces pins, shelf and history with the merged result from sync, keeping local state that
    /// is not synced:
    /// - Pins are matched by key. A matched pin keeps its local id and page (id, URL, scroll, usage,
    ///   custom name) and takes the remote name and home URL. A pin missing remotely is removed
    ///   (`.pageClosed`; windows showing it move to their most recent page with `.selectionChanged`).
    ///   A new remote pin gets a fresh page at its home URL and emits nothing: the web view is made
    ///   when it is first selected.
    /// - Shelf pages are matched by page id and keep their local fields. A local shelf page missing
    ///   remotely is removed (`.pageClosed`). A remote shelf page whose id is on a local bar (or is a
    ///   pin's page) is dropped from the shelf side.
    /// - History is replaced; each page's pointer to its current visit is kept while the entry exists.
    /// Then the same repairs as loading a file run.
    public func applySynced(_ payload: SyncPayload) {
        // With spaces, sync only ever touches one of them (and the default profile's history).
        let first = syncedSpace
        let otherPins = first.map { id in pins.filter { $0.space != id } } ?? []
        let otherShelf = first.map { id in shelf.filter { $0.space != id } } ?? []
        let otherHistory = first == nil ? [] : history.filter { $0.profile != nil }
        let syncedPins = pins.filter { first == nil || $0.space == first }

        // Pins
        var localPins: [SiteKey: PinnedSite] = [:]
        for pin in syncedPins where localPins[pin.key] == nil { localPins[pin.key] = pin }
        var localSiteIDs = Set(windows.flatMap { $0.sites.map(\.id) })
        localSiteIDs.formUnion(shelf.map(\.id))
        localSiteIDs.formUnion(pins.map(\.id))
        var newPins: [PinnedSite] = []
        for remote in payload.pins where !newPins.contains(where: { $0.key == remote.key }) {
            if var local = localPins[remote.key] {
                let name = remote.name.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty { local.name = name }
                local.homeURL = remote.homeURL
                local.folder = remote.folder
                local.space = first
                local.page.name = displayName(local.page, siteName: local.name)
                newPins.append(local)
            } else {
                var page = Page(url: remote.homeURL, name: "", customName: remote.page.customName, usage: Usage(at: now()))
                let name = remote.name.isEmpty ? identity.siteName(for: remote.key) : remote.name
                page.name = displayName(page, siteName: name)
                let id = localSiteIDs.contains(remote.id) || newPins.contains(where: { $0.id == remote.id }) ? SiteID() : remote.id
                newPins.append(PinnedSite(id: id, key: remote.key, name: name, homeURL: remote.homeURL, page: page, folder: remote.folder,
                                          space: first))
            }
        }
        let keptPinKeys = Set(newPins.map(\.key))
        let removedPinPages = syncedPins.filter { !keptPinKeys.contains($0.key) }.map(\.page.id)
        pins = newPins + otherPins
        pruneAndTidyPinFolders()

        // Shelf
        var onBar = Set<PageID>()
        for w in windows { for site in w.sites { onBar.formUnion(site.pages.map(\.id)) } }
        onBar.formUnion(newPins.map(\.page.id))
        var localShelved: [PageID: Page] = [:]
        for entry in shelf { for page in entry.pages { localShelved[page.id] = page } }
        var keptShelved = Set<PageID>()
        var newShelf: [ShelfEntry] = []
        for remote in payload.shelf {
            var entry = remote
            entry.pages = remote.pages.compactMap { page in
                guard !onBar.contains(page.id), keptShelved.insert(page.id).inserted else { return nil }
                return localShelved[page.id] ?? page
            }
            entry.space = first
            if !entry.pages.isEmpty { newShelf.append(entry) }
        }
        keptShelved.formUnion(otherShelf.flatMap(\.pages).map(\.id))
        let removedShelfPages = shelf.flatMap(\.pages).map(\.id).filter { !keptShelved.contains($0) }
        shelf = newShelf + otherShelf

        // History
        history = first == nil ? payload.history : (payload.history + otherHistory).sorted { $0.visitedAt > $1.visitedAt }
        let historyIDs = Set(history.map(\.id))
        latestHistory = latestHistory.filter { historyIDs.contains($0.value) }

        for id in removedPinPages + removedShelfPages {
            latestHistory[id] = nil
            emit(.pageClosed(id))
        }
        let goneSelections = Set(removedPinPages)
        for wi in windows.indices {
            guard let selected = windows[wi].selectedPageID, goneSelections.contains(selected) else { continue }
            var w = windows[wi]
            w.selectedPageID = nil
            if let next = mostRecentPage(in: w) { focus(next, in: &w) }
            emit(.selectionChanged(w.id))
            windows[wi] = w
        }

        sanitize()
        // Sanitising may drop duplicates; forget pointers for pages that no longer exist anywhere.
        var everywhere = Set(pins.map(\.page.id))
        for w in windows { for site in w.sites { everywhere.formUnion(site.pages.map(\.id)) } }
        for entry in shelf { everywhere.formUnion(entry.pages.map(\.id)) }
        latestHistory = latestHistory.filter { everywhere.contains($0.key) }
        commit()
    }

    /// This Mac's open pages for other devices: every page on every window's bar, in window then
    /// bar order, one per URL. Blank (`about:`) pages are left out. Pins are synced separately.
    public func openPagesSummary() -> [OpenPageSummary] {
        var seen = Set<URL>()
        var result: [OpenPageSummary] = []
        for w in windows where !w.isPrivate {
            // With spaces, only the synced space's pages are described to other devices.
            let shared = syncedSpace.map { id in w.spaceID == id ? w.sites : w.parked.first { $0.space == id }?.sites ?? [] }
            for site in shared ?? w.sites {
                for page in site.pages where page.url.scheme?.lowercased() != "about" && seen.insert(page.url).inserted {
                    result.append(OpenPageSummary(url: page.url, name: page.name, title: page.rawTitle, key: site.key))
                }
            }
        }
        return result
    }
}
