import Foundation
import Testing
import PlinthModel
@testable import PlinthStore

struct TabMatcherWordTests {
    @Test func wordsMatchOnlyWhereAWordBegins() {
        #expect(TabMatcher.startsWord("doc", in: "swift documentation"))
        #expect(TabMatcher.startsWord("doc", in: "api-docs"))
        #expect(!TabMatcher.startsWord("ocu", in: "swift documentation"))
        // A later occurrence counts when the first one is inside a word.
        #expect(TabMatcher.startsWord("red", in: "shared red notes"))
        // No spaces between Chinese words.
        #expect(TabMatcher.startsWord("天气", in: "今天天气"))
    }

    @Test func hostMatchesByPartButNotByEnding() {
        #expect(TabMatcher.startsHost("swi", host: "swift.org"))
        #expect(TabMatcher.startsHost("swift.or", host: "docs.swift.org"))
        #expect(TabMatcher.startsHost("sheets", host: "my-sheets.example.com"))
        #expect(!TabMatcher.startsHost("org", host: "swift.org"))
        #expect(!TabMatcher.startsHost("co", host: "bbc.co.uk"))
        #expect(!TabMatcher.startsHost("wift", host: "swift.org"))
        #expect(TabMatcher.startsHost("local", host: "localhost"))
    }

    @Test func qualityPrefersAddressThenNameThenTitle() {
        let url = u("https://www.swift.org/documentation/")
        func q(_ typed: String, name: String = "Docs", title: String = "The Swift Book") -> Int? {
            TabMatcher.quality(TabMatcher.tokens(typed), typed: typed, names: [name, "Swift"], title: title, url: url)
        }
        #expect(q("swift.org/documentation") == 3)
        #expect(q("https://swift.org/documentation/") == 3)
        #expect(q("docs swift") == 2)
        #expect(q("book") == 1)
        // Deep in the address, or inside a word, is not a match.
        #expect(q("umentation") == nil)
        #expect(q("documentation") == nil)
        #expect(q("swift.org/doc") == nil)
        #expect(q("docs zebra") == nil)
    }

    @Test func anAddressStandingInForATitleDoesNotMatch() {
        let url = u("https://example.com/reports/quarterly")
        let q = TabMatcher.quality(["quarterly"], typed: "quarterly", names: ["Example"],
                                   title: "example.com/reports/quarterly", url: url)
        #expect(q == nil)
    }
}

@MainActor @Suite struct TabActionTests {
    /// swift.org and example.com open (example.com selected), a pinned quokka.test and a shelved kiwi.test.
    private func rig() -> (r: Rig, window: WindowID) {
        let r = Rig()
        let w = r.store.createWindow()
        r.open("https://kiwi.test/fruit", in: w)
        r.store.shelve(site: r.store.window(w)!.sites[0].id)
        r.open("https://quokka.test/inbox", in: w)
        r.store.pin(site: r.store.window(w)!.sites[0].id)
        r.open("https://swift.org/blog", in: w)
        r.open("https://example.com/start", in: w)
        return (r, w)
    }

    private func head(_ r: Rig, _ query: String, in w: WindowID) -> CommandHead {
        r.store.commandHead(for: query, results: r.store.suggestions(for: query), in: w)
    }

    /// The leading rows as text, "*" on the one Return takes.
    private func rows(_ head: CommandHead) -> [String] {
        head.leading.enumerated().map { index, item in
            let text = switch item {
            case .literal: "literal"
            case .action(let action): "\(action.kind) \(action.url.absoluteString)"
            case .result(let result): "result \(result.subtitle)"
            }
            return (index == head.selection ? "*" : "") + text
        }
    }

    private func page(_ r: Rig, _ host: String, in w: WindowID) -> PageID {
        r.store.window(w)!.sites.first { $0.key.host == host }!.pages[0].id
    }

    @Test func anOpenTabTakesReturnWithThePlainRowDirectlyBelow() {
        let (r, w) = rig()
        let head = head(r, "swi", in: w)
        #expect(rows(head) == ["literal", "*switchToTab https://swift.org/blog"])
        // It is listed once.
        #expect(!head.rest.contains { $0.subtitle == "swift.org/blog" })
    }

    @Test func nothingIsOfferedForOneLetter() {
        let (r, w) = rig()
        let head = head(r, "s", in: w)
        #expect(rows(head) == ["*literal"])
        #expect(head.rest.contains { $0.subtitle == "swift.org/blog" })
        #expect(head.rest.allSatisfy { !$0.isTopHit })
    }

    @Test func textInsideAWordOrAddressDoesNotTakeReturn() {
        let (r, w) = rig()
        for query in ["wift", "blo/g", "lo"] {
            let head = head(r, query, in: w)
            #expect(rows(head) == ["*literal"], "\(query)")
        }
    }

    @Test func thePageYouAreOnIsNeverOffered() {
        let (r, w) = rig()
        let head = head(r, "example", in: w)
        #expect(!head.leading.contains { if case .action = $0 { true } else { false } })
        #expect(!head.rest.contains { if case .openPage = $0.target { true } else { false } })
        // The address as ⌘L prefills it.
        #expect(!self.head(r, "https://example.com/start", in: w).leading.contains { if case .action = $0 { true } else { false } })
    }

    @Test func aTabInAnotherWindowIsOffered() {
        let (r, w) = rig()
        let other = r.store.createWindow()
        r.open("https://zebra.test/", in: other)
        guard case .action(let action) = head(r, "zebra", in: w).leading[1] else { Issue.record("no action"); return }
        #expect(action.result.target == .openPage(page(r, "zebra.test", in: other), window: other))
        // The page selected in another window is not "the page you're on" here.
        #expect(action.kind == .switchToTab)
    }

    @Test func aShelvedTabIsOfferedWhenNothingOpenMatches() {
        let (r, w) = rig()
        #expect(rows(head(r, "kiwi", in: w)) == ["literal", "*restore https://kiwi.test/fruit"])
        r.open("https://kiwi.test/new", in: w)
        r.open("https://example.com/other", in: w)
        #expect(rows(head(r, "kiwi", in: w)) == ["literal", "*switchToTab https://kiwi.test/new"])
    }

    @Test func aShelvedCopyOfThePageYouAreOnIsNotOffered() {
        let (r, w) = rig()
        r.open("https://kiwi.test/fruit", in: w)
        #expect(!head(r, "kiwi", in: w).leading.contains { if case .action = $0 { true } else { false } })
    }

    @Test func aPinThatLeadsAlreadyKeepsReturn() {
        let (r, w) = rig()
        #expect(r.store.suggestions(for: "quokka inbox").first?.target == .pin(r.store.pins[0].id))
        #expect(rows(head(r, "quokka inbox", in: w)) == ["literal", "*goToPinned https://quokka.test/inbox"])
        // One letter offers nothing new, and today's top hit stays as it was.
        #expect(rows(head(r, "q", in: w)) == ["*result quokka.test/inbox", "literal"])
    }

    @Test func aPinThatDoesNotLeadSitsAboveThePlainRowWithoutTakingReturn() {
        let (r, w) = rig()
        // One word naming a site leads with its front page, so the pin is only an option.
        let top = r.store.suggestions(for: "quokka").first
        #expect(top?.target == .history(u("https://quokka.test/")))
        #expect(rows(head(r, "quokka", in: w)) == ["*result quokka.test", "literal", "goToPinned https://quokka.test/inbox"])
    }

    @Test func anOpenTabComesBeforeAMatchingPin() {
        let (r, w) = rig()
        r.open("https://quokkas.test/list", in: w)
        r.open("https://example.com/other", in: w)
        #expect(rows(head(r, "quokka", in: w)) == ["literal", "*switchToTab https://quokkas.test/list",
                                                 "goToPinned https://quokka.test/inbox"])
    }

    @Test func aMatchingPinIsKeptWhenOtherRowsWouldCrowdItOut() {
        let (r, w) = rig()
        for n in 1...6 { r.open("https://site\(n).test/quokka", in: w) }
        let pages = r.store.window(w)!.sites.filter { $0.key.host.hasPrefix("site") }
        for site in pages { r.store.pageDidUpdate(site.pages[0].id, url: nil, title: "Quokka \(site.name)", siteNameHint: nil) }
        r.open("https://example.com/other", in: w)
        let results = r.store.suggestions(for: "quokka", limit: 2)
        let head = r.store.commandHead(for: "quokka", results: results.filter { if case .pin = $0.target { false } else { true } }, in: w)
        #expect(head.leading.contains { if case .action(let a) = $0 { a.kind == .goToPinned } else { false } })
    }

    @Test func aHistoryTopHitKeepsReturnAndThePinSitsByThePlainRow() {
        let (r, w) = rig()
        let history = SearchResult(id: "history-x", target: .history(u("https://news.test/")), title: "News",
                                   subtitle: "news.test", key: SiteKey("news.test"), isTopHit: true)
        r.store.pageDidUpdate(r.store.pins[0].page.id, url: nil, title: "News from quokka", siteNameHint: nil)
        let head = r.store.commandHead(for: "news", results: [history], in: w)
        #expect(rows(head) == ["*result news.test", "literal", "goToPinned https://quokka.test/inbox"])
    }

    @Test func historyRowsForTheOfferedAddressAreDropped() {
        let (r, w) = rig()
        let same = SearchResult(id: "history-same", target: .history(u("http://www.swift.org/blog/")), title: "Blog",
                                subtitle: "swift.org/blog", key: SiteKey("swift.org"), isTopHit: true)
        let head = r.store.commandHead(for: "swift", results: [same], in: w)
        #expect(rows(head) == ["literal", "*switchToTab https://swift.org/blog"])
        #expect(head.rest.isEmpty)
    }

    @Test func aSecondCopyOfTheOfferedTabIsNotListedAgain() {
        let (r, w) = rig()
        r.open("https://swift.org/blog", in: w)
        r.open("https://example.com/other", in: w)
        let head = head(r, "swift", in: w)
        #expect(rows(head) == ["literal", "*switchToTab https://swift.org/blog"])
        #expect(!head.rest.contains { $0.subtitle == "swift.org/blog" })
    }

    @Test func aPageUsuallyPickedForTheseWordsIsOfferedThoughTheWordsDoNotStartIt() {
        let (r, w) = rig()
        let target = page(r, "swift.org", in: w)
        r.store.recordSuggestionPick(url: u("https://swift.org/blog"), input: "lo")
        #expect(r.store.suggestions(for: "lo").first?.target == .openPage(target, window: w))
        #expect(rows(head(r, "lo", in: w)) == ["literal", "*switchToTab https://swift.org/blog"])
    }

    @Test func aPrivateWindowIsOfferedNothingAndPrivatePagesNeverAppear() {
        let (r, w) = rig()
        let priv = r.store.createPrivateWindow()
        r.open("https://secret.test/", in: priv)
        r.open("https://hidden.test/", in: priv)
        #expect(!head(r, "secret", in: w).leading.contains { if case .action = $0 { true } else { false } })
        for query in ["swift", "quokka", "kiwi", "secret"] {
            let head = head(r, query, in: priv)
            #expect(!head.leading.contains { if case .action = $0 { true } else { false } }, "\(query)")
            let all = head.leading.compactMap { if case .result(let x) = $0 { x } else { nil } } + head.rest
            #expect(!all.contains { if case .openPage = $0.target { true } else { false } }, "\(query)")
        }
    }

    @Test func theMatcherUsesOnlyThePinsItIsGiven() {
        let (r, w) = rig()
        let none = TabMatcher.matches("quokka", windows: r.store.windows, pins: [], shelf: r.store.shelf, in: w)
        #expect(none.pinned == nil)
        let some = TabMatcher.matches("quokka", windows: r.store.windows, pins: r.store.pins, shelf: r.store.shelf, in: w)
        #expect(some.pinned?.result.target == .pin(r.store.pins[0].id))
    }
}
