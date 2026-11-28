import Foundation
import PlinthModel

// Spaces and profiles. A shell that creates no space sees none of this: pins, the shelf and history
// stay global, exactly as before.
//
// Each window holds its active space in `sites` and its other spaces in `parked`, so everything that
// works on a bar works on the active space unchanged. A change to a page in a parked space shows that
// space on the window, makes the change and switches back (`inParked`) before events are delivered.

extension BrowserStore {
    // MARK: - Reading

    public var hasSpaces: Bool { !spaces.isEmpty }

    public func space(_ id: SpaceID?) -> Space? {
        guard let id else { return nil }
        return spaces.first { $0.id == id }
    }

    public func profile(_ id: ProfileID?) -> SpaceProfile? {
        guard let id else { return nil }
        return profiles.first { $0.id == id }
    }

    /// The space a window shows. nil for a private window, or while there are no spaces.
    public func activeSpace(in window: WindowID) -> Space? { space(self.window(window)?.spaceID) }

    /// The space whose bar, parked pages, pins or shelf hold the page.
    public func spaceID(ofPage page: PageID) -> SpaceID? {
        guard hasSpaces else { return nil }
        if let loc = findPage(page) { return windows[loc.w].spaceID }
        if let at = parkedLocation(of: page) { return at.space }
        if let pin = pins.first(where: { $0.page.id == page }) { return pin.space }
        if let loc = findShelved(page) { return shelf[loc.e].space }
        return nil
    }

    /// The profile a page belongs to; nil is the default profile.
    public func profileID(ofPage page: PageID) -> ProfileID? { space(spaceID(ofPage: page))?.profile }

    /// The pins a bar showing `space` has: its own, and shared pins from spaces on the same profile.
    /// Where both pin one site, the space's own pin wins.
    public func pins(visibleIn space: SpaceID?) -> [PinnedSite] {
        guard let space, let here = self.space(space) else { return pins }
        let own = Set(pins.filter { $0.space == space }.map(\.key))
        var shared = Set<SiteKey>()
        return pins.filter { pin in
            if pin.space == space || pin.space == nil { return true }
            guard pin.isShared, !own.contains(pin.key), self.space(pin.space)?.profile == here.profile else { return false }
            return shared.insert(pin.key).inserted
        }
    }

    /// The shelf a window shows: its space's, or all of it without spaces. Private windows show none.
    public func shelf(in window: WindowID) -> [ShelfEntry] {
        guard let w = self.window(window), !w.isPrivate else { return [] }
        guard let space = w.spaceID else { return shelf }
        return shelf.filter { $0.space == space }
    }

    /// History made in one profile, newest first.
    public func history(profile: ProfileID?) -> [HistoryEntry] {
        guard !profiles.isEmpty else { return history }
        return history.filter { $0.profile == profile }
    }

    /// Every page a window holds, in any space.
    public func allPages(in window: WindowID) -> [Page] { self.window(window)?.allSites.flatMap(\.pages) ?? [] }

    /// Results as seen from `window`: one that lives in another space carries that space's name.
    public func namingSpaces(_ results: [SearchResult], from window: WindowID) -> [SearchResult] {
        guard spaces.count > 1, let here = self.window(window)?.spaceID else { return results }
        let visible = Set(pins(visibleIn: here).map(\.id))
        return results.map { result in
            var result = result
            let there: SpaceID?
            switch result.target {
            case .openPage(let page, _): there = spaceID(ofPage: page)
            case .pin(let id): there = visible.contains(id) ? here : pins.first { $0.id == id }?.space
            case .shelf(let entry, _): there = shelf.first { $0.id == entry }?.space
            case .history: there = here
            }
            result.spaceName = there == here ? nil : space(there)?.name
            return result
        }
    }

    // MARK: - Making and editing spaces

    /// Turns spaces on: what is there becomes the first space. Does nothing when there are spaces.
    @discardableResult public func enableSpaces(name: String, icon: String) -> SpaceID {
        if let first = spaces.first { return first.id }
        let home = Space(name: name, icon: icon)
        spaces = [home]
        syncSpaceID = home.id
        for wi in windows.indices where !windows[wi].isPrivate { windows[wi].spaceID = home.id }
        for pi in pins.indices { pins[pi].space = home.id }
        for ei in shelf.indices { shelf[ei].space = home.id }
        for i in closed.indices { closed[i].space = home.id }
        commit()
        return home.id
    }

    @discardableResult
    public func createSpace(name: String, icon: String, colours: [String] = [], profile: ProfileID? = nil) -> SpaceID {
        let new = Space(name: cleaned(name, fallback: "Space"), icon: icon.isEmpty ? "circle.fill" : icon,
                        colours: Array(colours.prefix(Space.maxColours)), profile: self.profile(profile)?.id)
        spaces.append(new)
        announceSpaces()
        commit()
        return new.id
    }

    /// Replaces a space's name, look, profile and link rules. A new profile reloads its pages.
    public func updateSpace(_ changed: Space) {
        guard let i = spaces.firstIndex(where: { $0.id == changed.id }), spaces[i] != changed else { return }
        let old = spaces[i]
        var new = changed
        new.name = cleaned(changed.name, fallback: old.name)
        if new.icon.isEmpty { new.icon = old.icon }
        new.colours = Array(new.colours.prefix(Space.maxColours))
        if new.profile != nil, self.profile(new.profile) == nil { new.profile = old.profile }
        new.linkDomains = Self.cleanedDomains(new.linkDomains)
        let moved = old.profile != new.profile ? pageIDs(inSpace: new.id) : []
        if old.profile != new.profile { forgetVisits(inSpace: new.id) }
        spaces[i] = new
        for id in moved { emit(.pageReset(id)) }
        repairPinSelections()
        announceSpaces()
        commit()
    }

    /// `toIndex` is the space's position once moved; it is clamped.
    public func moveSpace(_ id: SpaceID, toIndex: Int) {
        guard let from = spaces.firstIndex(where: { $0.id == id }) else { return }
        let to = min(max(toIndex, 0), spaces.count - 1)
        guard to != from else { return }
        spaces.insert(spaces.remove(at: from), at: to)
        announceSpaces()
        commit()
    }

    /// Removes a space. Its pages and pins go to the shelf of `destination` (the neighbouring space
    /// when nil). The last space stays.
    public func deleteSpace(_ id: SpaceID, movingTo destination: SpaceID? = nil) {
        guard spaces.count > 1, let index = spaces.firstIndex(where: { $0.id == id }) else { return }
        let neighbour = spaces[index == 0 ? 1 : index - 1].id
        let target = destination.flatMap { d in d != id && space(d) != nil ? d : nil } ?? neighbour
        if space(id)?.profile != space(target)?.profile { forgetVisits(inSpace: id) }
        // Shelf entries move first, so the pages leaving the bar merge into them.
        let leaving = shelf.filter { $0.space == id }
        shelf.removeAll { $0.space == id }
        for entry in leaving.reversed() { addToShelf(entry.pages, key: entry.key, name: entry.name, space: target, quiet: true) }

        for wi in windows.indices where !windows[wi].isPrivate {
            var w = windows[wi]
            let showing = w.spaceID
            w.show(id)
            let gone = w.sites
            w.sites = []; w.selectedPageID = nil; w.split = nil; w.focusedGroup = nil
            w.show(showing == id ? target : showing)
            for site in gone { addToShelf(site.pages, key: site.key, name: site.name, space: target) }
            if showing == id {
                if w.selectedPageID == nil, let next = mostRecentPage(in: w) { focus(next, in: &w, countPageVisit: false) }
                emit(.selectionChanged(w.id))
            }
            windows[wi] = w
        }
        let doomed = pins.filter { $0.space == id }
        pins.removeAll { $0.space == id }
        for pin in doomed { shelve(pin: pin, to: target) }
        for i in closed.indices where closed[i].space == id { closed[i].space = target }
        // A clear that can still be undone comes back to the space that takes over.
        for i in clearedShelf.indices where clearedShelf[i].space == id { clearedShelf[i].space = target }
        spaces.removeAll { $0.id == id }
        repairPinSelections()
        announceSpaces()
        commit()
    }

    // MARK: - Profiles

    @discardableResult public func createProfile(name: String) -> ProfileID {
        let profile = SpaceProfile(name: cleaned(name, fallback: "Profile \(profiles.count + 2)"))
        profiles.append(profile)
        announceSpaces()
        commit()
        return profile.id
    }

    public func renameProfile(_ id: ProfileID, to name: String) {
        guard let i = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[i].name = cleaned(name, fallback: profiles[i].name)
        announceSpaces()
        commit()
    }

    /// Only a profile no space uses can go. Its history goes with it.
    @discardableResult public func deleteProfile(_ id: ProfileID) -> Bool {
        guard profile(id) != nil, !spaces.contains(where: { $0.profile == id }) else { return false }
        profiles.removeAll { $0.id == id }
        history.removeAll { $0.profile == id }
        let alive = Set(history.map(\.id))
        latestHistory = latestHistory.filter { alive.contains($0.value) }
        announceSpaces()
        commit()
        return true
    }

    // MARK: - Switching

    public func switchSpace(_ id: SpaceID, in window: WindowID) {
        guard let wi = windows.firstIndex(where: { $0.id == window }), !windows[wi].isPrivate,
              space(id) != nil, windows[wi].spaceID != id else { return }
        var w = windows[wi]
        w.show(id)
        if let selected = w.selectedPageID, w.page(selected) == nil,
           !pins(visibleIn: id).contains(where: { $0.page.id == selected }) {
            w.selectedPageID = nil
        }
        if let selected = w.selectedPageID ?? mostRecentPage(in: w) { focus(selected, in: &w, countPageVisit: false) }
        windows[wi] = w
        emit(.spaceChanged(window))
        emit(.selectionChanged(window))
        commit()
    }

    /// The space before (-1) or after (+1) the one on screen, wrapping round.
    public func switchSpace(offset: Int, in window: WindowID) {
        guard spaces.count > 1, let current = self.window(window)?.spaceID,
              let i = spaces.firstIndex(where: { $0.id == current }) else { return }
        let next = (((i + offset) % spaces.count) + spaces.count) % spaces.count
        switchSpace(spaces[next].id, in: window)
    }

    // MARK: - Moving things between spaces

    /// Moves a site's pages to another space of the same window.
    public func moveSite(_ site: SiteID, toSpace target: SpaceID) {
        for wi in windows.indices where !windows[wi].isPrivate {
            guard let found = windows[wi].allSites.first(where: { $0.id == site }) else { continue }
            move(found.pages.map(\.id), of: found, inWindow: wi, to: target)
            return
        }
    }

    /// Moves one page to another space of the same window.
    public func movePage(_ page: PageID, toSpace target: SpaceID) {
        for wi in windows.indices where !windows[wi].isPrivate {
            guard let found = windows[wi].allSites.first(where: { $0.pages.contains { $0.id == page } }) else { continue }
            move([page], of: found, inWindow: wi, to: target)
            return
        }
    }

    private func move(_ ids: [PageID], of site: Site, inWindow wi: Int, to target: SpaceID) {
        var w = windows[wi]
        guard space(target) != nil, let home = w.spaceID else { return }
        guard let source = ([home] + w.parked.map(\.space)).first(where: { s in
            var view = w
            view.show(s)
            return view.sites.contains { $0.id == site.id }
        }), source != target else { return }
        w.show(source)
        var moved: [Page] = []
        for id in ids { if let d = detach(id, from: &w) { moved.append(d.page) } }
        repair(&w, removed: Set(ids))
        w.show(target)
        let wasThere = w.sites.contains { $0.key == site.key }
        for var page in moved {
            page.fade = .live
            insert(page, key: site.key, siteName: site.name, into: &w, at: .end)
        }
        if !wasThere, moved.count == site.pages.count, let si = w.sites.firstIndex(where: { $0.key == site.key }) {
            w.sites[si].isKept = site.isKept
        }
        if w.selectedPageID == nil, let first = moved.first { focus(first.id, in: &w, countPageVisit: false) }
        w.show(home)
        windows[wi] = w
        if space(source)?.profile != space(target)?.profile {
            for page in moved {
                latestHistory[page.id] = nil
                emit(.pageReset(page.id))
            }
        }
        emit(.selectionChanged(w.id))
        commit()
    }

    /// Whether `movePin(_:toSpace:)` would do anything.
    public func canMovePin(_ pin: SiteID, toSpace target: SpaceID) -> Bool {
        guard space(target) != nil, let p = pins.first(where: { $0.id == pin }), p.space != target else { return false }
        return !pins.contains { $0.space == target && $0.key == p.key }
    }

    public func movePin(_ pin: SiteID, toSpace target: SpaceID) {
        guard canMovePin(pin, toSpace: target), let i = pins.firstIndex(where: { $0.id == pin }) else { return }
        var moved = pins.remove(at: i)
        let changedProfile = space(moved.space)?.profile != space(target)?.profile
        moved.space = target
        moved.folder = nil
        pins.append(moved)
        pruneAndTidyPinFolders()
        if changedProfile {
            latestHistory[moved.page.id] = nil
            emit(.pageReset(moved.page.id))
        }
        repairPinSelections()
        announceSpaces()
        commit()
    }

    /// Shows a pin (or stops showing it) in every space on its profile.
    public func setPinShared(_ pin: SiteID, _ shared: Bool) {
        guard let i = pins.firstIndex(where: { $0.id == pin }), pins[i].isShared != shared else { return }
        pins[i].isShared = shared
        if let folder = pins[i].folder?.id { for j in pins.indices where pins[j].folder?.id == folder { pins[j].isShared = shared } }
        repairPinSelections()
        announceSpaces()
        commit()
    }

    // MARK: - Where links open

    /// The space that claims a link: the app it came from first, then the most specific website.
    public func space(forLink url: URL, fromApp app: String?) -> SpaceID? {
        if let app, let claimed = spaces.first(where: { $0.linkApps.contains(app) }) { return claimed.id }
        guard let host = url.host?.lowercased() else { return nil }
        var best: (id: SpaceID, length: Int)?
        for space in spaces {
            for domain in space.linkDomains where host == domain || host.hasSuffix("." + domain) {
                if best == nil || domain.count > best!.length { best = (space.id, domain.count) }
            }
        }
        return best?.id
    }

    /// "https://www.GitHub.com/x" -> "github.com"; blanks and repeats go.
    public static func cleanedDomains(_ domains: [String]) -> [String] {
        var out: [String] = []
        for raw in domains {
            var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let r = s.range(of: "://") { s.removeSubrange(s.startIndex..<r.upperBound) }
            s = String(s.prefix { !"/?#:".contains($0) })
            if s.hasPrefix("*.") { s.removeFirst(2) }
            if s.hasPrefix("www.") { s.removeFirst(4) }
            if !s.isEmpty, !s.contains(" "), !out.contains(s) { out.append(s) }
        }
        return out
    }

    // MARK: - Internals

    /// The window and space holding a page that is on a bar nobody can see right now.
    func parkedLocation(of page: PageID) -> (w: Int, space: SpaceID)? {
        for wi in windows.indices {
            for tabs in windows[wi].parked where tabs.sites.contains(where: { $0.pages.contains { $0.id == page } }) {
                return (wi, tabs.space)
            }
        }
        return nil
    }

    /// When `page` is parked: shows its space, runs `body`, switches back and delivers the events.
    /// Returns false, without running `body`, for any other page.
    func inParked(_ page: PageID, _ body: () -> Void) -> Bool {
        guard findPage(page) == nil, let at = parkedLocation(of: page) else { return false }
        let id = windows[at.w].id
        let home = windows[at.w].spaceID
        windows[at.w].show(at.space)
        holding += 1
        body()
        holding -= 1
        if let wi = windows.firstIndex(where: { $0.id == id }) { windows[wi].show(home) }
        commit()
        return true
    }

    /// A page that changes profile stops adding to the visit it made in the old one: what it shows
    /// next must not land in that profile's history.
    private func forgetVisits(inSpace id: SpaceID) {
        for page in pageIDs(inSpace: id) { latestHistory[page] = nil }
        for entry in shelf where entry.space == id { for page in entry.pages { latestHistory[page.id] = nil } }
    }

    /// A pin of a deleted space goes to a shelf under the site its page is on. A page that wandered
    /// off (to a sign-in host, say) also leaves the pin's home behind.
    private func shelve(pin: PinnedSite, to target: SpaceID) {
        let key = identity.key(for: pin.page.url)
        let home = identity.key(for: pin.homeURL)
        if key != home {
            var page = Page(url: pin.homeURL, name: "", customName: pin.page.customName, usage: pin.page.usage)
            page.name = displayName(page, siteName: pin.name)
            addToShelf([page], key: home, name: pin.name, space: target, quiet: true)
        }
        var siteName = key == pin.key ? pin.name : identity.siteName(for: key)
        if siteName.isEmpty { siteName = key.host }
        addToShelf([pin.page], key: key, name: siteName, space: target)
    }

    /// Every page of a space: on any window's bar, and its own pins.
    private func pageIDs(inSpace id: SpaceID) -> [PageID] {
        var out: [PageID] = []
        for w in windows {
            if w.spaceID == id { out += w.sites.flatMap { $0.pages.map(\.id) } }
            for tabs in w.parked where tabs.space == id { out += tabs.sites.flatMap { $0.pages.map(\.id) } }
        }
        return out + pins.filter { $0.space == id }.map(\.page.id)
    }

    /// A selection on a pin that a space no longer shows moves to a page it does show.
    func repairPinSelections() {
        for wi in windows.indices where !windows[wi].isPrivate {
            var w = windows[wi]
            let home = w.spaceID
            for space in ([home] + w.parked.map { Optional($0.space) }) {
                if let space { w.show(space) }
                guard let selected = w.selectedPageID, w.page(selected) == nil,
                      !pins(visibleIn: w.spaceID).contains(where: { $0.page.id == selected }) else { continue }
                w.selectedPageID = nil
                if let next = mostRecentPage(in: w) { focus(next, in: &w, countPageVisit: false) }
                if w.spaceID == home { emit(.selectionChanged(w.id)) }
            }
            w.show(home)
            if w != windows[wi] { windows[wi] = w }
        }
    }

    private func announceSpaces() {
        for w in windows where !w.isPrivate { emit(.spaceChanged(w.id)) }
    }

    private func cleaned(_ name: String, fallback: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : trimmed
    }
}
