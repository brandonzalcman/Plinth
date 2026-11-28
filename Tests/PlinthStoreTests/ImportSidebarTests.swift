import Foundation
import Testing
import PlinthModel
@testable import PlinthStore

@MainActor @Suite struct ImportSidebarTests {
    func url(_ s: String) -> URL { URL(string: s)! }
    func page(_ s: String, _ title: String = "Title", custom: String? = nil) -> ImportedPage {
        ImportedPage(url: url(s), title: title, customName: custom)
    }

    @Test func pinsWithoutOpeningOrTouchingHistory() {
        let r = Rig()
        let w = r.store.createWindow()
        var events: [StoreEvent] = []
        r.store.onEvent = { events.append($0) }
        guard case .added = r.store.importPin(page("https://a.com/x", custom: "My A")) else { Issue.record("not added"); return }
        #expect(events.isEmpty)
        #expect(r.store.history.isEmpty)
        #expect(r.store.window(w)?.sites.isEmpty == true)
        #expect(r.store.pins.map(\.name) == ["My A"])
        #expect(r.store.pins[0].page.name == "My A")
        #expect(r.store.pins[0].homeURL == url("https://a.com/x"))
        r.ok()
    }

    @Test func onePinPerSiteAndNoDuplicates() {
        let r = Rig()
        r.store.createWindow()
        _ = r.store.importPin(page("https://a.com/one"))
        #expect(r.store.importPin(page("https://www.a.com/one/")) == .alreadyPinned)
        #expect(r.store.importPin(page("https://a.com/two")) == .siteTaken)
        #expect(r.store.importPin(page("chrome-extension://abc/x.html")) == .notWeb)
        #expect(r.store.pins.count == 1)
        r.ok()
    }

    @Test func foldersAreJoinedByNameAndStayTogether() {
        let r = Rig()
        r.store.createWindow()
        _ = r.store.importPin(page("https://a.com/"), folderNamed: "Work")
        _ = r.store.importPin(page("https://b.com/"))
        _ = r.store.importPin(page("https://c.com/"), folderNamed: " Work ")
        #expect(r.store.pins.map { $0.key.host } == ["a.com", "c.com", "b.com"])
        #expect(r.store.pinFolders.count == 1)
        #expect(r.store.pinFolders[0].pins.count == 2)
        let long = String(repeating: "n", count: 60)
        _ = r.store.importPin(page("https://d.com/"), folderNamed: long)
        _ = r.store.importPin(page("https://e.com/"), folderNamed: long)
        #expect(r.store.pinFolders.count == 2)
        r.ok()
    }

    @Test func openPagesAreNotLoadedOrRepeated() {
        let r = Rig()
        let w = r.store.createWindow()
        var events: [StoreEvent] = []
        r.store.onEvent = { events.append($0) }
        _ = r.store.importPin(page("https://pinned.com/"))
        guard case .added = r.store.importOpenPage(page("https://a.com/1", "One"), into: w),
              case .added = r.store.importOpenPage(page("https://a.com/2", custom: "Second"), into: w),
              case .added = r.store.importOpenPage(page("https://b.com/", "B"), into: w) else { Issue.record("not added"); return }
        #expect(r.store.importOpenPage(page("https://a.com/1#part"), into: w) == .alreadyThere)
        #expect(r.store.importOpenPage(page("https://pinned.com/"), into: w) == .alreadyThere)
        #expect(r.store.importOpenPage(page("file:///tmp/a"), into: w) == .notWeb)
        let window = r.store.window(w)!
        #expect(window.sites.map(\.key.host) == ["a.com", "b.com"])
        #expect(window.sites[0].pages.count == 2)
        #expect(window.sites[0].pages[1].name == "Second")
        // Only the empty window's first page is selected; nothing asks the shell to load the rest.
        #expect(window.selectedPageID == window.sites[0].pages[0].id)
        #expect(events.count == 1)
        #expect(r.store.history.isEmpty)
        r.ok()
    }
}
