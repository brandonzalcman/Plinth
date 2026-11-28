import Foundation

// MARK: - Tab actions in the command bar

/// A command bar row that goes to a tab that already exists, rather than opening something.
public struct TabAction: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// A page open on some window's bar.
        case switchToTab
        case goToPinned
        /// A page on the shelf.
        case restore
    }
    public var kind: Kind
    public var result: SearchResult
    /// Where the tab is, for opening the address again in a new page (⌥ or ⌘).
    public var url: URL

    public init(kind: Kind, result: SearchResult, url: URL) {
        self.kind = kind; self.result = result; self.url = url
    }
}

/// How the command bar's keyword rows are laid out for what is typed. Rows stack upward from the
/// field, so index 0 of `leading` is the one nearest it.
public struct CommandHead: Sendable, Equatable {
    public enum Item: Sendable, Equatable {
        /// The plain "Go to" or "Search for" row.
        case literal
        case action(TabAction)
        case result(SearchResult)
    }
    /// The first rows, always shown, in order from the field.
    public var leading: [Item]
    /// Ordinary results, listed after the search engine's suggestions and trimmed if there is no room.
    public var rest: [SearchResult]
    /// The index in `leading` selected to begin with, which is what Return does.
    public var selection: Int

    public init(leading: [Item], rest: [SearchResult], selection: Int) {
        self.leading = leading; self.rest = rest; self.selection = selection
    }
}
