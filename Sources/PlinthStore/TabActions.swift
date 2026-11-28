import Foundation
import PlinthModel

// "Switch to tab", "Go to pinned tab" and "Restore tab" in the command bar. Opt-in: a shell asks
// `commandHead(for:results:in:)` for the layout; `suggestions(for:)` itself is unchanged.
//
// The matching is a plain function over the windows, pins and shelf it is handed, so a caller can
// narrow any of them (pins that belong to one part of the browser, say).

/// Finds the tabs that already exist for what was typed.
public enum TabMatcher {
    /// The best tab of each kind, if any. `shelved` is only looked for when nothing open matches.
    public struct Matches: Equatable, Sendable {
        public var open: TabAction?
        public var pinned: TabAction?
        public var shelved: TabAction?

        public init(open: TabAction? = nil, pinned: TabAction? = nil, shelved: TabAction? = nil) {
            self.open = open; self.pinned = pinned; self.shelved = shelved
        }
    }

    /// Nothing is offered for fewer letters than this: one letter starts a word almost everywhere.
    public static let minimumLength = 2

    /// A tab matches when every typed word starts a word of its name, title, site name or host, or
    /// when what is typed is exactly its address. Text found only inside a word or an address does
    /// not count.
    ///
    /// - Parameters:
    ///   - window: where the command bar is. The page selected there is never offered, and a
    ///     private window is offered nothing. Private windows' pages are never offered to anyone.
    ///   - preferred: wins over other matches of its kind (the ranker's top hit).
    ///   - trusted: counts as a match whatever its words are (a page the user reaches by typing this).
    public static func matches(_ query: String, windows: [WindowState], pins: [PinnedSite], shelf: [ShelfEntry],
                               in window: WindowID, preferred: SearchResult.Target? = nil,
                               trusted: SearchResult.Target? = nil) -> Matches {
        let raw = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = tokens(raw)
        let here = windows.first { $0.id == window }
        guard words.contains(where: { $0.count >= minimumLength }), here?.isPrivate != true else { return Matches() }
        let current = here?.selectedPageID

        struct Hit { var action: TabAction; var preferred: Bool; var quality: Int; var lastUsed: Date }
        func hit(_ kind: TabAction.Kind, _ page: Page, target: SearchResult.Target, id: String, title: String,
                 siteName: String, key: SiteKey) -> Hit? {
            let names = [page.name, page.customName ?? "", siteName]
            guard let quality = quality(words, typed: raw, names: names, title: page.rawTitle, url: page.url)
                ?? (target == trusted ? 0 : nil) else { return nil }
            let subtitle = URLCanonical.display(page.url)
            let result = SearchResult(id: id, target: target, title: title.isEmpty ? subtitle : title, subtitle: subtitle, key: key)
            return Hit(action: TabAction(kind: kind, result: result, url: page.url), preferred: target == preferred,
                       quality: quality, lastUsed: page.usage.lastUsed)
        }
        // The first of equals stays, so ties keep bar order.
        func best(_ hits: [Hit]) -> TabAction? {
            hits.reduce(nil as Hit?) { top, next in
                guard let top else { return next }
                return (next.preferred ? 1 : 0, next.quality, next.lastUsed) > (top.preferred ? 1 : 0, top.quality, top.lastUsed) ? next : top
            }?.action
        }

        var out = Matches()
        var open: [Hit] = []
        for other in windows where !other.isPrivate {
            for site in other.sites {
                for page in site.pages where page.id != current {
                    if let found = hit(.switchToTab, page, target: .openPage(page.id, window: other.id),
                                       id: "page-\(page.id.raw.uuidString)", title: page.name, siteName: site.name, key: site.key) {
                        open.append(found)
                    }
                }
            }
        }
        out.open = best(open)

        out.pinned = best(pins.filter { $0.page.id != current }.compactMap { pin in
            hit(.goToPinned, pin.page, target: .pin(pin.id), id: "pin-\(pin.id.raw.uuidString)",
                title: pin.name, siteName: pin.name, key: pin.key)
        })

        if out.open == nil {
            // Putting back a second copy of the page you are on is no use.
            let currentAddress = current.flatMap { id in
                here?.page(id) ?? pins.first { $0.page.id == id }?.page
            }.map { URLCanonical.key($0.url) }
            out.shelved = best(shelf.flatMap { entry in
                entry.pages.filter { URLCanonical.key($0.url) != currentAddress }.compactMap { page in
                    hit(.restore, page, target: .shelf(entry: entry.id, page: page.id), id: "shelf-\(page.id.raw.uuidString)",
                        title: page.name, siteName: entry.name, key: entry.key)
                }
            })
        }
        return out
    }

    // MARK: Words

    /// The typed words, folded, leaving out ones with no letter or digit (a stray dash).
    static func tokens(_ query: String) -> [String] {
        URLCanonical.fold(query).split(whereSeparator: { $0.isWhitespace }).map(String.init)
            .filter { $0.contains { $0.isLetter || $0.isNumber } }
    }

    /// nil for no match. 3 = exactly this address, 2 = every word starts a name or the host,
    /// 1 = some word only starts a word of the page's title.
    static func quality(_ words: [String], typed: String, names: [String], title: String, url: URL) -> Int? {
        if isAddress(typed, of: url) { return 3 }
        guard !words.isEmpty else { return nil }
        let host = URLCanonical.host(url)
        // A page without a title is often named after its address, which is not a name to match.
        func text(_ s: String) -> String {
            let folded = URLCanonical.fold(s)
            let looksLikeAddress = folded.contains("://") || (!host.isEmpty && !folded.contains(" ") && folded.contains(host + "/"))
            return looksLikeAddress ? "" : folded
        }
        let foldedNames = names.map(text)
        let foldedTitle = text(title)
        var quality = 2
        for word in words {
            if foldedNames.contains(where: { startsWord(word, in: $0) }) || startsHost(word, host: host) { continue }
            guard startsWord(word, in: foldedTitle) else { return nil }
            quality = 1
        }
        return quality
    }

    /// The typed text is this page's address, give or take the scheme, "www." and a final slash.
    static func isAddress(_ typed: String, of url: URL) -> Bool {
        guard !typed.isEmpty, !typed.contains(where: { $0.isWhitespace }),
              url.scheme == "http" || url.scheme == "https" else { return false }
        let address = typed.contains("://") ? typed : "https://" + typed
        return URLCanonical.key(address) == URLCanonical.key(url)
    }

    /// `word` is found in `text` where a word begins.
    static func startsWord(_ word: String, in text: String) -> Bool {
        var from = text.startIndex
        while let found = text.range(of: word, range: from..<text.endIndex) {
            if found.lowerBound == text.startIndex { return true }
            let before = text[text.index(before: found.lowerBound)]
            // Chinese and Japanese put no spaces between words.
            if !(before.isLetter || before.isNumber) || isIdeograph(before) || isIdeograph(text[found.lowerBound]) { return true }
            from = text.index(after: found.lowerBound)
        }
        return false
    }

    private static func isIdeograph(_ c: Character) -> Bool {
        c.unicodeScalars.first?.properties.isIdeographic ?? false
    }

    /// `word` starts the host or one of its parts, leaving out the ending ("com", "co.uk"), which
    /// says nothing about the site.
    static func startsHost(_ word: String, host: String) -> Bool {
        let labels = host.split(separator: ".").map(String.init)
        var ending = labels.count > 1 ? 1 : 0
        if labels.count > 2, labels[labels.count - 1].count == 2,
           ["co", "com", "org", "net", "ac", "gov", "edu"].contains(labels[labels.count - 2]) { ending = 2 }
        return (0..<(labels.count - ending)).contains { i in
            labels[i...].joined(separator: ".").hasPrefix(word)
                || labels[i].split(separator: "-").dropFirst().contains { $0.hasPrefix(word) }
        }
    }
}

extension BrowserStore {
    /// Lays out the command bar's keyword rows for a window with the tab actions in them.
    /// `results` are the rows it would otherwise show for `query`, as `suggestions(for:)` ranked
    /// them (without bookmarks' or by-meaning rows).
    ///
    /// - An open tab that matches is the default, as "Switch to tab", just above the plain row.
    /// - With none open, a shelved one is, as "Restore tab".
    /// - A matching pin always gets its row beside the plain one, and is the default only when it
    ///   was already the top hit.
    /// - Rows for the page you are on are left out. A private window gets no actions.
    public func commandHead(for query: String, results: [SearchResult], in window: WindowID) -> CommandHead {
        let state = self.window(window)
        let isPrivate = state?.isPrivate ?? false
        let current = state?.selectedPageID
        let list = results.filter { result in
            switch result.target {
            case .openPage(let page, _): return page != current && !isPrivate
            case .pin(let id): return current == nil || pins.first { $0.id == id }?.page.id != current
            case .shelf, .history: return true
            }
        }
        let top = list.first.flatMap { $0.isTopHit ? $0 : nil }
        // A private window keeps the plain list: it can neither switch to a tab nor restore one.
        guard !isPrivate else { return arrange(list, matches: nil) }

        var trusted: SearchResult.Target?
        if let top {
            if case .pin = top.target { trusted = top.target }
            else if isChosenBefore(top.target, query: query) { trusted = top.target }
        }
        // Every space is searched; choosing a tab goes to its space.
        let everywhere = windows.map { var w = $0; w.sites = w.allSites; return w }
        var matches = TabMatcher.matches(query, windows: everywhere, pins: searchablePins(from: window), shelf: shelf,
                                         in: window, preferred: top?.target, trusted: trusted)
        matches.open = matches.open.map { namingSpace($0, from: window) }
        matches.pinned = matches.pinned.map { namingSpace($0, from: window) }
        matches.shelved = matches.shelved.map { namingSpace($0, from: window) }
        let longEnough = TabMatcher.tokens(query).contains { $0.count >= TabMatcher.minimumLength }
        // Too little typed to offer anything: a pin that leads today still does.
        if !longEnough, case .pin = top?.target { return arrange(list, matches: nil) }
        return arrange(list, matches: matches)
    }

    /// The window's pins first, then other spaces' pins of sites those don't cover.
    private func searchablePins(from window: WindowID) -> [PinnedSite] {
        let here = pins(in: window)
        guard hasSpaces, !isPrivate(window: window) else { return here }
        let covered = Set(here.map(\.key))
        return here + pins.filter { !covered.contains($0.key) }
    }

    private func namingSpace(_ action: TabAction, from window: WindowID) -> TabAction {
        var action = action
        action.result = namingSpaces([action.result], from: window)[0]
        return action
    }

    /// The user has picked this page before after typing something like `query`.
    private func isChosenBefore(_ target: SearchResult.Target, query: String) -> Bool {
        let words = Self.fold(query).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard let url = url(of: target), let record = picks[URLCanonical.key(url)] else { return false }
        return SuggestionRanker.inputMatches(record, query: words)
    }

    /// `matches` nil keeps the list as the command bar shows it without actions.
    private func arrange(_ list: [SearchResult], matches: TabMatcher.Matches?) -> CommandHead {
        var top = list.first.flatMap { $0.isTopHit ? $0 : nil }
        var preselected: TabAction?
        if let matches {
            if let open = matches.open { preselected = open }
            else if let pin = matches.pinned, pin.result.target == top?.target { preselected = pin }
            else { preselected = matches.shelved }
            // Without an action of its own, an open or shelved page does not take Return from the plain row.
            if preselected == nil, let target = top?.target {
                switch target {
                case .openPage, .shelf: top = nil
                case .pin, .history: break
                }
            }
        }
        let actions = [preselected, matches?.pinned, matches?.shelved].compactMap { $0 }
            .reduce(into: [TabAction]()) { out, action in if !out.contains(action) { out.append(action) } }

        var leading: [CommandHead.Item] = []
        if preselected == nil, let top { leading.append(.result(top)) }
        let selection = preselected == nil ? 0 : 1
        leading.append(.literal)
        leading += actions.map { .action($0) }

        // An address with a row of its own is not listed again: not from history, nor as a second copy.
        let addresses = Set(actions.map { URLCanonical.key($0.url) })
        let rest = list.compactMap { result -> SearchResult? in
            if preselected == nil, result.id == top?.id, result.target == top?.target { return nil }
            if let url = url(of: result.target), addresses.contains(URLCanonical.key(url)) { return nil }
            var result = result
            result.isTopHit = false
            return result
        }
        return CommandHead(leading: leading, rest: rest, selection: selection)
    }
}
