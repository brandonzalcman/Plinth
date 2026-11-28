import Foundation
import Testing
import PlinthModel
@testable import PlinthStore

@MainActor @Suite struct SpacesTests {
    private func item(_ s: String, _ title: String = "") -> ImportedPage {
        ImportedPage(url: u(s), title: title, customName: title.isEmpty ? nil : title)
    }

    /// A rig with spaces on, one window, and the first space's id.
    private func setUp(dir: URL? = nil) -> (Rig, WindowID, SpaceID) {
        let rig = Rig(dir: dir)
        let w = rig.store.createWindow()
        let home = rig.store.enableSpaces(name: "Home", icon: "house.fill")
        return (rig, w, home)
    }

    @Test func withoutSpacesNothingChanges() {
        let rig = Rig()
        let w = rig.store.createWindow()
        rig.open("https://a.com/", in: w)
        #expect(rig.store.window(w)?.spaceID == nil)
        #expect(rig.store.pins(in: w).isEmpty)
        #expect(rig.store.shelf(in: w).isEmpty)
        rig.ok()
    }

    @Test func enablingMovesEverythingIntoTheFirstSpace() {
        let rig = Rig()
        let w = rig.store.createWindow()
        rig.open("https://a.com/", in: w)
        rig.open("https://b.com/", in: w)
        rig.store.pin(site: rig.store.window(w)!.sites[0].id)
        let home = rig.store.enableSpaces(name: "Home", icon: "house.fill")
        #expect(rig.store.window(w)?.spaceID == home)
        #expect(rig.store.pins.allSatisfy { $0.space == home })
        #expect(rig.bar(w) == "b.com[b.com]")
        #expect(rig.store.enableSpaces(name: "Other", icon: "x") == home)
        rig.ok()
    }

    @Test func eachSpaceKeepsItsOwnPagesAndSelection() {
        let (rig, w, home) = setUp()
        let a = rig.open("https://a.com/", in: w)
        let work = rig.store.createSpace(name: "Work", icon: "briefcase.fill")
        rig.store.switchSpace(work, in: w)
        #expect(rig.store.window(w)!.sites.isEmpty)
        #expect(rig.store.window(w)!.selectedPageID == nil)
        let b = rig.open("https://b.com/", in: w)
        rig.store.switchSpace(home, in: w)
        #expect(rig.bar(w) == "a.com[a.com]")
        #expect(rig.store.window(w)!.selectedPageID == a)
        #expect(rig.store.page(b) != nil)
        #expect(rig.store.windowID(containing: b) == w)
        #expect(rig.store.spaceID(ofPage: b) == work)
        rig.store.switchSpace(offset: 1, in: w)
        #expect(rig.store.window(w)!.selectedPageID == b)
        rig.store.switchSpace(offset: 1, in: w)
        #expect(rig.store.window(w)!.spaceID == home)
        rig.ok()
    }

    @Test func selectingAPageInAnotherSpaceGoesThere() {
        let (rig, w, home) = setUp()
        let a = rig.open("https://a.com/", in: w)
        let work = rig.store.createSpace(name: "Work", icon: "briefcase.fill")
        rig.store.switchSpace(work, in: w)
        rig.open("https://b.com/", in: w)
        rig.store.select(a, in: w)
        #expect(rig.store.window(w)!.spaceID == home)
        #expect(rig.store.window(w)!.selectedPageID == a)
        rig.ok()
    }

    @Test func changesToAParkedPageStayInItsSpace() {
        let (rig, w, home) = setUp()
        let a = rig.open("https://a.com/one", in: w)
        let work = rig.store.createSpace(name: "Work", icon: "briefcase.fill")
        rig.store.switchSpace(work, in: w)
        let b = rig.open("https://b.com/", in: w)
        rig.log.clear()
        rig.store.pageDidUpdate(a, url: u("https://c.com/two"), title: "Two", siteNameHint: nil)
        #expect(rig.store.window(w)!.spaceID == work)
        #expect(rig.store.window(w)!.selectedPageID == b)
        #expect(rig.store.page(a)?.url == u("https://c.com/two"))
        // A popup from a parked page opens beside it, without leaving this space.
        let child = rig.store.openPage(url: u("https://c.com/three"), in: w, select: true, opener: a)
        #expect(rig.store.window(w)!.spaceID == work)
        #expect(rig.store.spaceID(ofPage: child) == home)
        rig.store.closePage(child)
        rig.store.closePage(a)
        #expect(rig.store.page(a) == nil)
        #expect(rig.log.events.contains(.pageClosed(a)))
        #expect(rig.store.window(w)!.selectedPageID == b)
        rig.ok()
        // Reopening goes back to the space the page was closed in.
        #expect(rig.store.reopenClosedPage(in: w) == a)
        #expect(rig.store.window(w)!.spaceID == home)
        rig.ok()
    }

    @Test func pinsBelongToASpaceUnlessShared() {
        let (rig, w, home) = setUp()
        rig.open("https://a.com/", in: w)
        rig.store.pin(site: rig.store.window(w)!.sites[0].id)
        let pin = rig.store.pins[0]
        let work = rig.store.createSpace(name: "Work", icon: "briefcase.fill")
        let other = rig.store.createProfile(name: "Uni")
        let uni = rig.store.createSpace(name: "Uni", icon: "book.fill", profile: other)
        rig.store.switchSpace(work, in: w)
        #expect(rig.store.pins(in: w).isEmpty)
        rig.store.setPinShared(pin.id, true)
        #expect(rig.store.pins(in: w).map(\.id) == [pin.id])
        // Shared means shared with spaces on the same profile.
        rig.store.switchSpace(uni, in: w)
        #expect(rig.store.pins(in: w).isEmpty)
        // Choosing the pin goes to its home space.
        rig.store.selectPin(pin.id, in: w)
        #expect(rig.store.window(w)!.spaceID == home)
        #expect(rig.store.window(w)!.selectedPageID == pin.page.id)
        rig.ok()
    }

    @Test func theSamePinCanExistInTwoSpaces() {
        let (rig, w, home) = setUp()
        #expect(rig.store.importPin(item("https://a.com/", "A"), space: home) != .siteTaken)
        let work = rig.store.createSpace(name: "Work", icon: "briefcase.fill")
        guard case .added(let second) = rig.store.importPin(item("https://a.com/", "A work"), space: work) else {
            Issue.record("not pinned"); return
        }
        #expect(rig.store.importPin(item("https://a.com/x"), space: work) == .siteTaken)
        rig.store.switchSpace(work, in: w)
        #expect(rig.store.pins(in: w).map(\.id) == [second])
        #expect(!rig.store.canMovePin(second, toSpace: home))
        rig.ok()
    }

    @Test func movingASiteChangesSpaceAndResetsAcrossProfiles() {
        let (rig, w, home) = setUp()
        let a = rig.open("https://a.com/", in: w)
        rig.open("https://b.com/", in: w)
        let work = rig.store.createSpace(name: "Work", icon: "briefcase.fill")
        let profile = rig.store.createProfile(name: "Client")
        let client = rig.store.createSpace(name: "Client", icon: "person.fill", profile: profile)
        rig.log.clear()
        rig.store.moveSite(rig.store.window(w)!.sites[0].id, toSpace: work)
        #expect(rig.bar(w) == "b.com[b.com]")
        #expect(rig.store.spaceID(ofPage: a) == work)
        #expect(!rig.log.events.contains(.pageReset(a)))
        rig.store.movePage(a, toSpace: client)
        #expect(rig.log.events.contains(.pageReset(a)))
        #expect(rig.store.profileID(ofPage: a) == profile)
        #expect(rig.store.window(w)!.spaceID == home)
        rig.ok()
    }

    @Test func shelfAndHistoryFollowTheirSpaceAndProfile() {
        let (rig, w, home) = setUp()
        let profile = rig.store.createProfile(name: "Uni")
        let uni = rig.store.createSpace(name: "Uni", icon: "book.fill", profile: profile)
        rig.open("https://a.com/", in: w)
        rig.store.switchSpace(uni, in: w)
        rig.open("https://a.com/", in: w)
        rig.store.shelve(site: rig.store.window(w)!.sites[0].id)
        rig.store.switchSpace(home, in: w)
        rig.store.shelve(site: rig.store.window(w)!.sites[0].id)
        #expect(rig.store.shelf.count == 2)
        #expect(rig.store.shelf(in: w).map(\.space) == [home])
        #expect(rig.store.history(profile: profile).count == 1)
        #expect(rig.store.history(profile: nil).count == 1)
        let entry = rig.store.shelf.first { $0.space == uni }!
        rig.store.restore(entry: entry.id, page: nil, into: w)
        #expect(rig.store.window(w)!.spaceID == uni)
        #expect(rig.store.clearShelf(space: home) == 1)
        #expect(rig.store.undoClearShelf() == 1)
        rig.ok()
    }

    @Test func deletingASpaceKeepsItsPagesOnTheShelf() {
        let (rig, w, home) = setUp()
        let work = rig.store.createSpace(name: "Work", icon: "briefcase.fill")
        rig.open("https://home.com/", in: w)
        rig.store.switchSpace(work, in: w)
        let a = rig.open("https://a.com/", in: w)
        rig.store.importPin(item("https://p.com/", "P"), space: work)
        rig.store.deleteSpace(work)
        #expect(rig.store.spaces.map(\.id) == [home])
        #expect(rig.store.window(w)!.spaceID == home)
        #expect(rig.bar(w) == "home.com[home.com]")
        #expect(Set(rig.store.shelf(in: w).map(\.key.host)) == ["a.com", "p.com"])
        #expect(rig.log.events.contains { if case .pagesShelved(let ids, _) = $0 { return ids.contains(a) } else { return false } })
        #expect(rig.store.pins.isEmpty)
        rig.store.deleteSpace(home)
        #expect(rig.store.spaces.count == 1)
        rig.ok()
    }

    @Test func profilesInUseCannotBeDeleted() {
        let (rig, _, _) = setUp()
        let profile = rig.store.createProfile(name: "Uni")
        let uni = rig.store.createSpace(name: "Uni", icon: "book.fill", profile: profile)
        #expect(!rig.store.deleteProfile(profile))
        rig.store.deleteSpace(uni)
        #expect(rig.store.deleteProfile(profile))
        #expect(rig.store.profiles.isEmpty)
        rig.ok()
    }

    @Test func linksOpenWhereTheyAreClaimed() {
        let (rig, _, home) = setUp()
        let work = rig.store.createSpace(name: "Work", icon: "briefcase.fill")
        var space = rig.store.space(work)!
        space.linkDomains = ["https://www.Example.com/path", "*.docs.example.com", " "]
        space.linkApps = ["com.tinyspeck.slackmacgap"]
        rig.store.updateSpace(space)
        #expect(rig.store.space(work)!.linkDomains == ["example.com", "docs.example.com"])
        var first = rig.store.space(home)!
        first.linkDomains = ["mail.example.com"]
        rig.store.updateSpace(first)
        #expect(rig.store.space(forLink: u("https://a.example.com/"), fromApp: nil) == work)
        #expect(rig.store.space(forLink: u("https://mail.example.com/"), fromApp: nil) == home)
        #expect(rig.store.space(forLink: u("https://mail.example.com/"), fromApp: "com.tinyspeck.slackmacgap") == work)
        #expect(rig.store.space(forLink: u("https://notexample.com/"), fromApp: nil) == nil)
    }

    @Test func changingAProfileResetsItsPages() {
        let (rig, w, home) = setUp()
        let a = rig.open("https://a.com/", in: w)
        let profile = rig.store.createProfile(name: "New")
        var space = rig.store.space(home)!
        space.profile = profile
        rig.log.clear()
        rig.store.updateSpace(space)
        #expect(rig.log.events.contains(.pageReset(a)))
        rig.ok()
    }

    @Test func fadingReachesOtherSpacesButKeepsTheirCurrentPage() {
        let (rig, w, home) = setUp()
        let old = rig.open("https://a.com/old", in: w)
        let current = rig.open("https://a.com/current", in: w)
        let work = rig.store.createSpace(name: "Work", icon: "briefcase.fill")
        rig.store.switchSpace(work, in: w)
        rig.fader.script = { sites, visible in
            var verdict = FadeVerdict()
            verdict.pagesToShelve = sites.flatMap { $0.pages.map(\.id) }.filter { !visible.contains($0) }
            return verdict
        }
        rig.store.runFade()
        #expect(rig.store.page(old) == nil)
        #expect(rig.store.page(current) != nil)
        #expect(rig.store.shelf.map(\.space) == [home])
        #expect(rig.store.window(w)!.spaceID == work)
        rig.ok()
    }

    @Test func importedPagesArePutAwayQuietly() {
        let (rig, w, home) = setUp()
        let work = rig.store.createSpace(name: "Work", icon: "briefcase.fill")
        rig.log.clear()
        guard case .added(let a) = rig.store.importOpenPage(item("https://a.com/", "A"), into: w, space: work) else {
            Issue.record("not added"); return
        }
        rig.store.importShelvedPage(item("https://s.com/", "S"), space: work)
        #expect(rig.store.importOpenPage(item("https://a.com/"), into: w, space: work) == .alreadyThere)
        #expect(rig.store.importShelvedPage(item("https://a.com/"), space: work) == .alreadyThere)
        #expect(rig.store.window(w)!.spaceID == home)
        #expect(rig.store.spaceID(ofPage: a) == work)
        #expect(!rig.log.events.contains { if case .pageOpened = $0 { return true } else { return false } })
        #expect(rig.store.history.isEmpty)
        rig.ok()
    }

    @Test func spacesSurviveARelaunch() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let (rig, w, home) = setUp(dir: dir)
        let profile = rig.store.createProfile(name: "Uni")
        let uni = rig.store.createSpace(name: "Uni", icon: "🎓", colours: ["#112233"], profile: profile)
        rig.open("https://a.com/", in: w)
        rig.store.switchSpace(uni, in: w)
        let b = rig.open("https://b.com/", in: w)
        rig.store.importPin(item("https://p.com/", "P"), space: uni, shared: true)
        try rig.store.save()
        let again = Rig(dir: dir)
        #expect(again.store.spaces == rig.store.spaces)
        #expect(again.store.profiles == rig.store.profiles)
        #expect(again.store.window(w)?.spaceID == uni)
        #expect(again.store.window(w)?.parked.map(\.space) == [home])
        #expect(again.store.profileID(ofPage: b) == profile)
        #expect(again.store.pins.first?.isShared == true)
        again.ok()
    }

    @Test func closingAWindowShelvesEverySpace() {
        let (rig, w, home) = setUp()
        let second = rig.store.createWindow()
        #expect(rig.store.window(second)?.spaceID == home)
        let work = rig.store.createSpace(name: "Work", icon: "briefcase.fill")
        rig.open("https://a.com/", in: w)
        rig.store.switchSpace(work, in: w)
        rig.open("https://b.com/", in: w)
        rig.store.closeWindow(w)
        #expect(Set(rig.store.shelf.map(\.space)) == [home, work])
        rig.ok()
    }

    @Test func privateWindowsHaveNoSpace() {
        let (rig, _, _) = setUp()
        let p = rig.store.createPrivateWindow()
        let work = rig.store.createSpace(name: "Work", icon: "briefcase.fill")
        rig.store.switchSpace(work, in: p)
        #expect(rig.store.window(p)?.spaceID == nil)
        #expect(rig.store.pins(in: p).isEmpty)
        #expect(rig.store.shelf(in: p).isEmpty)
        rig.ok()
    }

    @Test func syncOnlyTouchesTheFirstSpace() {
        let (rig, w, home) = setUp()
        rig.store.importPin(item("https://a.com/", "A"), space: home)
        let work = rig.store.createSpace(name: "Work", icon: "briefcase.fill")
        rig.store.importPin(item("https://b.com/", "B"), space: work)
        rig.store.switchSpace(work, in: w)
        rig.open("https://c.com/", in: w)
        rig.store.shelve(site: rig.store.window(w)!.sites[0].id)
        var payload = rig.store.syncPayload()
        #expect(payload.pins.map(\.key.host) == ["a.com"])
        #expect(payload.shelf.isEmpty)
        payload.pins = []
        rig.store.applySynced(payload)
        #expect(rig.store.pins.map(\.key.host) == ["b.com"])
        #expect(rig.store.shelf.map(\.key.host) == ["c.com"])
        rig.ok()
    }

    @Test func searchFindsOtherSpacesAndNamesThem() {
        let (rig, w, home) = setUp()
        let a = rig.open("https://alpha.com/", in: w)
        rig.store.importPin(item("https://bravo.com/", "Bravo"), space: home)
        let work = rig.store.createSpace(name: "Work", icon: "briefcase.fill")
        rig.store.switchSpace(work, in: w)
        let head = rig.store.commandHead(for: "alpha", results: rig.store.suggestions(for: "alpha", in: w), in: w)
        guard case .action(let action) = head.leading[head.selection] else { Issue.record("no switch row"); return }
        #expect(action.result.target == .openPage(a, window: w))
        #expect(action.result.spaceName == "Home")
        let pinned = rig.store.commandHead(for: "bravo", results: rig.store.suggestions(for: "bravo", in: w), in: w)
        #expect(pinned.leading.contains { if case .action(let p) = $0 { return p.kind == .goToPinned && p.result.spaceName == "Home" } else { return false } })
        rig.ok()
    }

    @Test func historySuggestionsStayInTheirProfile() {
        let (rig, w, _) = setUp()
        rig.open("https://secret.com/page", in: w)
        rig.store.closePage(rig.store.window(w)!.selectedPageID!)
        let profile = rig.store.createProfile(name: "Uni")
        let uni = rig.store.createSpace(name: "Uni", icon: "book.fill", profile: profile)
        #expect(rig.store.suggestions(for: "secret", in: w).contains { $0.subtitle.hasPrefix("secret.com") })
        rig.store.switchSpace(uni, in: w)
        #expect(!rig.store.suggestions(for: "secret", in: w).contains { $0.subtitle == "secret.com/page" })
        #expect(rig.store.suggestedPages(in: w).isEmpty)
    }

    @Test func aPinCannotJoinAFolderIntoASpaceThatPinsItsSite() {
        let (rig, w, home) = setUp()
        guard case .added(let shared) = rig.store.importPin(item("https://y.com/"), space: home, shared: true) else { return }
        rig.store.importPin(item("https://x.com/home"), space: home)
        let work = rig.store.createSpace(name: "Work", icon: "briefcase.fill")
        guard case .added(let mine) = rig.store.importPin(item("https://x.com/work"), space: work) else { return }
        rig.store.switchSpace(work, in: w)
        rig.store.groupPins(mine, onto: shared)
        #expect(rig.store.pins.first { $0.id == mine }?.space == work)
        #expect(rig.store.pins.first { $0.id == mine }?.folder == nil)
        rig.store.createPinFolder(with: shared)
        rig.store.movePin(mine, toFolder: rig.store.pins.first { $0.id == shared }!.folder!.id)
        #expect(rig.store.pins.first { $0.id == mine }?.space == work)
        #expect(rig.store.pins.count == 3)
        rig.ok()
    }

    @Test func deletingASpaceKeepsAWanderedPinAndItsHome() {
        let (rig, w, home) = setUp()
        let work = rig.store.createSpace(name: "Work", icon: "briefcase.fill")
        guard case .added(let id) = rig.store.importPin(item("https://mail.com/"), space: work) else { return }
        rig.store.switchSpace(work, in: w)
        let page = rig.store.pins.first { $0.id == id }!.page.id
        rig.store.pageDidUpdate(page, url: u("https://login.idp.com/x"), title: "Sign in", siteNameHint: nil)
        rig.store.deleteSpace(work)
        let shelved = rig.store.shelf(in: w).flatMap(\.pages).map(\.url.absoluteString)
        #expect(Set(shelved) == ["https://mail.com/", "https://login.idp.com/x"])
        #expect(rig.store.window(w)?.spaceID == home)
        rig.ok()
    }

    @Test func aPageChangingProfileLeavesItsOldVisitAlone() {
        let (rig, w, _) = setUp()
        let a = rig.open("https://mail.com/", in: w)
        rig.store.pageDidUpdate(a, url: nil, title: "Personal inbox", siteNameHint: nil)
        let profile = rig.store.createProfile(name: "Job")
        let job = rig.store.createSpace(name: "Job", icon: "briefcase.fill", profile: profile)
        rig.store.movePage(a, toSpace: job)
        rig.store.pageDidUpdate(a, url: nil, title: "Work inbox", siteNameHint: nil)
        #expect(rig.store.history(profile: nil).map(\.title) == ["Personal inbox"])
        rig.ok()
    }

    @Test func undoAfterDeletingTheSpaceStillShows() {
        let (rig, w, home) = setUp()
        let work = rig.store.createSpace(name: "Work", icon: "briefcase.fill")
        rig.store.importShelvedPage(item("https://a.com/"), space: work)
        rig.store.clearShelf(space: work)
        rig.store.deleteSpace(work)
        rig.store.undoClearShelf()
        #expect(rig.store.shelf(in: w).map(\.space) == [home])
        rig.ok()
    }

    @Test func reorderingSpacesDoesNotChangeWhatSyncs() {
        let (rig, w, home) = setUp()
        rig.store.importPin(item("https://a.com/"), space: home)
        let work = rig.store.createSpace(name: "Work", icon: "briefcase.fill")
        rig.store.switchSpace(work, in: w)
        rig.open("https://secret.com/", in: w)
        rig.store.moveSpace(work, toIndex: 0)
        #expect(rig.store.syncPayload().pins.map(\.key.host) == ["a.com"])
        #expect(rig.store.openPagesSummary().isEmpty)
    }

    @Test func randomSpaceOperationsKeepTheRules() {
        for seed in 1...150 {
            var random = SeededRandom(seed: UInt64(seed))
            let (rig, w, _) = setUp()
            let second = rig.store.createWindow()
            var log: [String] = []
            for step in 0..<120 {
                let s = rig.store
                let windows = [w, second]
                let window = windows[random.next(2)]
                let spaces = s.spaces.map(\.id)
                let space = spaces[random.next(spaces.count)]
                let host = ["a", "b", "c", "d"][random.next(4)]
                let pages = windows.flatMap { s.allPages(in: $0) }.map(\.id)
                let page = pages.isEmpty ? nil : pages[random.next(pages.count)]
                let pin = s.pins.isEmpty ? nil : s.pins[random.next(s.pins.count)]
                let other = s.pins.isEmpty ? nil : s.pins[random.next(s.pins.count)]
                let op = random.next(20)
                log.append("\(step):\(op)")
                switch op {
                case 0, 1: rig.open("https://\(host).com/\(random.next(3))", in: window)
                case 2: s.switchSpace(space, in: window)
                case 3: if spaces.count < 5 { s.createSpace(name: host, icon: "circle", profile: random.next(2) == 0 ? nil : s.createProfile(name: host)) }
                case 4: s.deleteSpace(space)
                case 5: if let page { s.movePage(page, toSpace: space) }
                case 6: if let page, let site = s.window(window)?.site(containing: page) { s.pin(site: site.id) }
                case 7: if let pin { s.unpin(pin.id, into: window) }
                case 8: if let pin { s.movePin(pin.id, toSpace: space) }
                case 9: if let pin { s.setPinShared(pin.id, !pin.isShared) }
                case 10: if let pin, let other { s.groupPins(pin.id, onto: other.id) }
                case 11: if let page { s.closePage(page) }
                case 12: s.reopenClosedPage(in: window)
                case 13: if let site = s.window(window)?.sites.first { s.shelve(site: site.id) }
                case 14: if let entry = s.shelf.first { s.restore(entry: entry.id, page: nil, into: window) }
                case 15: if let page { s.select(page, in: window) }
                case 16: if let pin { s.selectPin(pin.id, in: window) }
                case 17: if let page { s.pageDidUpdate(page, url: u("https://\(host).com/new"), title: host, siteNameHint: nil) }
                case 18:
                    if var changed = s.space(space) {
                        changed.profile = s.profiles.isEmpty || random.next(2) == 0 ? nil : s.profiles[random.next(s.profiles.count)].id
                        s.updateSpace(changed)
                    }
                default: s.clearShelf(space: space); s.undoClearShelf()
                }
                let problems = s.checkInvariants()
                if !problems.isEmpty {
                    Issue.record("seed \(seed): \(problems) after \(log.suffix(8))")
                    return
                }
            }
        }
    }
}

private struct SeededRandom {
    var seed: UInt64
    mutating func next(_ below: Int) -> Int {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Int((seed >> 33) % UInt64(max(below, 1)))
    }
}
