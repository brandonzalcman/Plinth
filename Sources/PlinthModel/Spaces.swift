import Foundation

public struct SpaceID: Hashable, Codable, Sendable {
    public let raw: UUID
    public init(_ raw: UUID = UUID()) { self.raw = raw }
}

public struct ProfileID: Hashable, Codable, Sendable {
    public let raw: UUID
    public init(_ raw: UUID = UUID()) { self.raw = raw }
}

/// A browser profile besides the default one: its own cookies, logins, history and extensions.
/// The default profile has no value of its own; a nil `ProfileID` means it.
public struct SpaceProfile: Identifiable, Codable, Sendable, Equatable {
    public let id: ProfileID
    public var name: String

    public init(id: ProfileID = ProfileID(), name: String) { self.id = id; self.name = name }
}

/// A place to browse with its own pins, pages, shelf, look and, optionally, profile.
public struct Space: Identifiable, Codable, Sendable, Equatable {
    public let id: SpaceID
    public var name: String
    /// An emoji, or an SF Symbol name.
    public var icon: String
    /// Up to three "#RRGGBB" colours; empty means the app's own accent.
    public var colours: [String]
    public var profile: ProfileID?
    /// Links to these hosts (and their subdomains) open here.
    public var linkDomains: [String]
    /// Links from these apps (bundle identifiers) open here.
    public var linkApps: [String]

    public static let maxColours = 3

    public init(id: SpaceID = SpaceID(), name: String, icon: String, colours: [String] = [], profile: ProfileID? = nil,
                linkDomains: [String] = [], linkApps: [String] = []) {
        self.id = id; self.name = name; self.icon = icon; self.colours = colours; self.profile = profile
        self.linkDomains = linkDomains; self.linkApps = linkApps
    }

    /// True when `icon` names an SF Symbol rather than being an emoji.
    public var iconIsSymbol: Bool { icon.allSatisfy { $0.isASCII } && !icon.isEmpty }
}

/// Another space, as the bar's "Move to Space" menus list it.
public struct BarSpaceTarget: Sendable, Equatable, Identifiable {
    public let id: SpaceID
    public var name: String

    public init(id: SpaceID, name: String) { self.id = id; self.name = name }
}

/// The pages a window holds in a space that is not on screen.
public struct SpaceTabs: Codable, Sendable, Equatable {
    public var space: SpaceID
    public var sites: [Site]
    public var selectedPageID: PageID?
    public var split: SplitPair?
    public var focusedGroup: GroupID?

    public init(space: SpaceID, sites: [Site] = [], selectedPageID: PageID? = nil, split: SplitPair? = nil,
                focusedGroup: GroupID? = nil) {
        self.space = space; self.sites = sites; self.selectedPageID = selectedPageID; self.split = split
        self.focusedGroup = focusedGroup
    }

    /// Nothing worth keeping.
    public var isEmpty: Bool { sites.isEmpty && selectedPageID == nil }
}
