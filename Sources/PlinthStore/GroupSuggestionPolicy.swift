import Foundation
import PlinthModel

// When a site group is worth suggesting, and when to keep quiet. Pure: no store and no clock of its
// own, so every rule and number can be tested by itself. The store follows it when it is given one
// (`BrowserStore(groupPolicy:)`, see GroupOffers.swift); without one, suggestions follow the simpler
// rules at the top of Groups.swift.
//
// - Evidence: two sites are used together while both have been the current page's site within the
//   last few minutes. A pair qualifies after enough of that time, on several separate days, with real
//   switching between the two. Sitting open on the bar side by side counts for nothing.
// - Dismissals are kept for good, with the set and the cluster of sites used around it. Anything that
//   overlaps either heavily stays hidden unless the evidence for it grows far past what it was.
// - Back-off: each "Not now" lengthens a quiet period; accepting a suggestion starts over.
// - Frequency: one new suggestion every few days at most, none just after launch, and one that is
//   left unanswered retires by itself and counts as a milder "Not now".

/// How one pair of sites has been used together.
public struct PairUse: Codable, Equatable, Sendable {
    /// Time both were in use.
    public var together: TimeInterval
    /// Days with at least `GroupSuggestionPolicy.minTogetherPerDay` of that time.
    public var days: Int
    /// Moves from one straight to the other.
    public var switches: Int
    /// The day `dayTogether` belongs to.
    public var day: Int
    public var dayTogether: TimeInterval
    /// Last time they were used together, or the last decay step.
    public var updatedAt: Date

    public init(together: TimeInterval = 0, days: Int = 0, switches: Int = 0, day: Int = 0,
                dayTogether: TimeInterval = 0, updatedAt: Date) {
        self.together = together; self.days = days; self.switches = switches
        self.day = day; self.dayTogether = dayTogether; self.updatedAt = updatedAt
    }

    /// Halves everything for each whole `interval` the pair went unused; nil once nothing worth keeping is left.
    func decayed(at t: Date, interval: TimeInterval, minimum: TimeInterval) -> PairUse? {
        let idle = t.timeIntervalSince(updatedAt)
        guard idle >= interval else { return self }
        let periods = (idle / interval).rounded(.down)
        let factor = pow(0.5, periods)
        var use = self
        use.together *= factor
        use.days = Int(Double(use.days) * factor)
        use.switches = Int(Double(use.switches) * factor)
        use.dayTogether = 0
        use.updatedAt += periods * interval
        return use.together < minimum ? nil : use
    }
}

/// A suggestion turned down ("Not now"), or left unanswered until it retired.
public struct GroupDismissal: Codable, Equatable, Sendable {
    /// The suggested sites' hosts, sorted.
    public var hosts: [String]
    /// The suggested sites and those closely used with them at the time, sorted.
    public var cluster: [String]
    public var date: Date
    /// How long the least-used pair of the set had been used together by then.
    public var together: TimeInterval
    /// Left unanswered rather than turned down: it holds for a while, not for good.
    public var soft: Bool

    public init(hosts: [String], cluster: [String], date: Date, together: TimeInterval, soft: Bool) {
        self.hosts = hosts; self.cluster = cluster; self.date = date; self.together = together; self.soft = soft
    }
}

/// The suggestion on offer. Its sites and names never change while it lasts.
public struct GroupOffer: Codable, Equatable, Sendable {
    public var window: WindowID
    public var hosts: [String]
    public var names: [String]
    public var offeredAt: Date
    /// How long it has been on screen.
    public var seen: TimeInterval

    public init(window: WindowID, hosts: [String], names: [String], offeredAt: Date, seen: TimeInterval = 0) {
        self.window = window; self.hosts = hosts; self.names = names; self.offeredAt = offeredAt; self.seen = seen
    }
}

/// Everything the policy remembers between launches.
public struct GroupSuggestionState: Codable, Equatable, Sendable {
    /// Oldest first.
    public var dismissals: [GroupDismissal] = []
    /// Back-off since the last accepted suggestion, in half steps: "Not now" adds two, ignoring one.
    public var strikes = 0
    public var quietUntil: Date?
    public var lastOfferedAt: Date?
    public var offer: GroupOffer?

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // A missing or unreadable value falls back to its default: this must never fail the state file.
        dismissals = (try? c.decode([GroupDismissal].self, forKey: .dismissals)) ?? []
        strikes = (try? c.decode(Int.self, forKey: .strikes)) ?? 0
        quietUntil = try? c.decode(Date.self, forKey: .quietUntil)
        lastOfferedAt = try? c.decode(Date.self, forKey: .lastOfferedAt)
        offer = try? c.decode(GroupOffer.self, forKey: .offer)
    }
}

public struct GroupSuggestionPolicy: Equatable, Sendable {
    private static let minute: TimeInterval = 60
    private static let day: TimeInterval = 24 * 60 * 60

    // MARK: Evidence

    /// A site counts as in use while it was the current page's site within this long.
    public var recencyWindow = 10 * minute
    /// Time every pair of a set must have been used together.
    public var minTogether = 45 * minute
    /// A day counts for a pair once it has this much time together on it.
    public var minTogetherPerDay = 3 * minute
    /// Separate days every pair must have.
    public var minDays = 3
    /// Moves between the two sites every pair must have.
    public var minSwitches = 4
    public var minSites = 3
    public var maxSites = 5

    // MARK: Dismissals

    /// Two sets this alike (Jaccard similarity), or sharing most of the smaller one, are "the same" suggestion.
    public var overlapSimilarity = 0.5
    /// A site belongs to a dismissed set's cluster when it has this share of `minTogether` with half of the set.
    public var clusterShare = 0.5
    public var maxClusterSites = 20
    /// To come back despite overlapping a dismissal, a different set needs this many times the evidence
    /// (against the dismissed set's, or `minTogether` if that is more)…
    public var returnTogetherFactor = 4.0
    /// …on this many times `minDays`…
    public var returnDayFactor = 2
    /// …and no sooner than this.
    public var returnWait = 30 * day
    /// How long an unanswered (retired) suggestion stays hidden.
    public var softMemory = 60 * day
    public var dismissalCap = 200

    // MARK: Back-off

    /// Quiet after the first, second and third "Not now" in a row.
    public var quietPeriods = [3 * day, 14 * day, 60 * day]
    /// Quiet after every one beyond those.
    public var longQuiet = 180 * day

    // MARK: Frequency

    /// At most one new suggestion in this long.
    public var minInterval = 4 * day
    /// Nothing is shown this soon after launch.
    public var launchQuiet = 10 * minute
    /// On screen this long without an answer, a suggestion retires.
    public var retireAfterSeen = 30 * minute
    /// A suggestion also ends this long after it was made…
    public var offerLifetime = 7 * day
    /// …counting as unanswered only if it was on screen at least this long.
    public var seenEnoughToCount = 1 * minute
    /// How often the store looks for something to offer.
    public var searchInterval = 1 * minute

    public init() {}

    /// The Chromium build's rules.
    public static let calm = GroupSuggestionPolicy()

    // MARK: - Evidence

    func noteTogether(_ use: inout PairUse, seconds: TimeInterval, at t: Date, day: Int) {
        if use.day != day {
            use.day = day
            use.dayTogether = 0
        }
        let before = use.dayTogether
        use.together += seconds
        use.dayTogether += seconds
        if before < minTogetherPerDay, use.dayTogether >= minTogetherPerDay { use.days += 1 }
        use.updatedAt = max(use.updatedAt, t)
    }

    public func qualifies(_ use: PairUse) -> Bool {
        use.together >= minTogether && use.days >= minDays && use.switches >= minSwitches
    }

    // MARK: - Choosing

    /// The set to offer from `sites` (those on a bar that may be grouped): the largest in which every pair
    /// qualifies and that no dismissal hides, then the one whose weakest pair is strongest, then by host.
    /// It must leave at least one of the bar's `barCount` sites out, or grouping would hide nothing.
    func pick(from sites: [SiteKey], barCount: Int, dismissals: [GroupDismissal], at t: Date,
              use: (SiteKey, SiteKey) -> PairUse?) -> (keys: [SiteKey], together: TimeInterval)? {
        let keys = sites.sorted { $0.host < $1.host }
        let n = keys.count
        let largest = min(maxSites, barCount - 1, n)
        guard largest >= minSites else { return nil }

        // The evidence for each qualifying pair.
        var edge: [[PairUse?]] = Array(repeating: Array(repeating: nil, count: n), count: n)
        for i in 0..<n {
            for j in (i + 1)..<max(i + 1, n) {
                if let u = use(keys[i], keys[j]), qualifies(u) { edge[i][j] = u; edge[j][i] = u }
            }
        }

        var best: (keys: [SiteKey], together: TimeInterval)?
        func extend(_ current: [Int], together: TimeInterval, days: Int, from start: Int) {
            if current.count >= minSites,
               current.count > (best?.keys.count ?? 0) || (current.count == best?.keys.count && together > best!.together) {
                let set = current.map { keys[$0] }
                if !hides(Set(set.map(\.host)), together: together, days: days, dismissals: dismissals, at: t) {
                    best = (set, together)
                }
            }
            guard current.count < largest else { return }
            for j in start..<n {
                var weakest = together, fewest = days, joins = true
                for i in current {
                    guard let u = edge[i][j] else { joins = false; break }
                    weakest = min(weakest, u.together)
                    fewest = min(fewest, u.days)
                }
                if joins { extend(current + [j], together: weakest, days: fewest, from: j + 1) }
            }
        }
        extend([], together: .infinity, days: .max, from: 0)
        return best
    }

    // MARK: - Dismissals

    /// Two sets are close enough that turning one down answers the other.
    func overlaps(_ a: Set<String>, _ b: Set<String>) -> Bool {
        let shared = a.intersection(b).count
        // One site in common is never enough.
        guard shared >= 2 else { return false }
        return Double(shared) / Double(a.union(b).count) >= overlapSimilarity || shared * 2 > min(a.count, b.count)
    }

    /// Whether a past dismissal keeps `candidate` hidden. `together` and `days` are its weakest pair's.
    public func hides(_ candidate: Set<String>, together: TimeInterval, days: Int,
                      dismissals: [GroupDismissal], at t: Date) -> Bool {
        dismissals.contains { d in
            let hosts = Set(d.hosts)
            // The set itself, or part of it, turned down: never again.
            if !d.soft, candidate.isSubset(of: hosts) { return true }
            guard overlaps(candidate, hosts) || overlaps(candidate, Set(d.cluster)) else { return false }
            if d.soft { return t.timeIntervalSince(d.date) < softMemory }
            let muchStronger = t.timeIntervalSince(d.date) >= returnWait
                && together >= returnTogetherFactor * max(d.together, minTogether)
                && days >= returnDayFactor * minDays
            return !muchStronger
        }
    }

    /// `set` and the sites closely used with at least half of it.
    func cluster(around set: Set<SiteKey>, among sites: Set<SiteKey>, use: (SiteKey, SiteKey) -> PairUse?) -> Set<SiteKey> {
        var near: [(key: SiteKey, links: Int)] = []
        for other in sites.subtracting(set) {
            let links = set.filter { (use($0, other)?.together ?? 0) >= minTogether * clusterShare }.count
            if links > 0, links * 2 >= set.count { near.append((other, links)) }
        }
        near.sort { $0.links != $1.links ? $0.links > $1.links : $0.key.host < $1.key.host }
        return set.union(near.prefix(max(0, maxClusterSites - set.count)).map(\.key))
    }

    /// The quiet that follows when the back-off stands at `strikes` half steps.
    public func quietPeriod(strikes: Int) -> TimeInterval {
        guard strikes > 0 else { return 0 }
        let step = (strikes + 1) / 2
        return step <= quietPeriods.count ? quietPeriods[step - 1] : longQuiet
    }

    /// Records a "Not now" (`soft` false) or an unanswered suggestion (`soft` true) and backs off.
    public func dismiss(hosts: Set<String>, cluster: Set<String>, together: TimeInterval, soft: Bool, at t: Date,
                        in state: inout GroupSuggestionState) {
        guard !hosts.isEmpty else { return }
        let sorted = hosts.sorted()
        var firm = !soft
        // Turned down before, or ignored twice: it stays.
        if soft, state.dismissals.contains(where: { $0.soft ? overlaps(hosts, Set($0.hosts)) : $0.hosts == sorted }) { firm = true }
        state.dismissals.removeAll { $0.hosts == sorted }
        state.dismissals.append(GroupDismissal(hosts: sorted, cluster: cluster.union(hosts).sorted(), date: t,
                                               together: together, soft: !firm))
        trim(&state)
        state.strikes = min(state.strikes + (soft ? 1 : 2), 2 * quietPeriods.count + 2)
        let until = t.addingTimeInterval(quietPeriod(strikes: state.strikes))
        state.quietUntil = max(state.quietUntil ?? until, until)
    }

    /// A suggestion was taken up: the back-off starts over. Dismissals stay.
    public func accept(in state: inout GroupSuggestionState) {
        state.strikes = 0
        state.quietUntil = nil
    }

    /// Takes in sets dismissed before this policy kept its own record. `firstTime` (no record at all
    /// yet) also starts the back-off where those dismissals would have left it, up to two steps.
    public func adopt(_ sets: [Set<String>], firstTime: Bool, at t: Date, into state: inout GroupSuggestionState) {
        var added = 0
        for set in sets where set.count >= 2 {
            let sorted = set.sorted()
            guard !state.dismissals.contains(where: { $0.hosts == sorted }) else { continue }
            state.dismissals.append(GroupDismissal(hosts: sorted, cluster: sorted, date: t, together: 0, soft: false))
            added += 1
        }
        trim(&state)
        guard firstTime, added > 0 else { return }
        state.strikes = 2 * min(added, 2)
        state.quietUntil = t.addingTimeInterval(quietPeriod(strikes: state.strikes))
    }

    private func trim(_ state: inout GroupSuggestionState) {
        if state.dismissals.count > dismissalCap { state.dismissals.removeFirst(state.dismissals.count - dismissalCap) }
    }

    // MARK: - Frequency

    public func hasSettled(launchedAt: Date, at t: Date) -> Bool {
        t.timeIntervalSince(launchedAt) >= launchQuiet
    }

    /// Whether a new suggestion may be made now.
    public func mayOffer(_ state: GroupSuggestionState, launchedAt: Date, at t: Date) -> Bool {
        guard state.offer == nil, hasSettled(launchedAt: launchedAt, at: t) else { return false }
        if let quiet = state.quietUntil, t < quiet { return false }
        if let last = state.lastOfferedAt, t.timeIntervalSince(last) < minInterval { return false }
        return true
    }

    public enum OfferFate: Equatable, Sendable {
        case stays
        /// Left unanswered: counts as a soft dismissal.
        case retires
        /// Ran out without having been seen: simply dropped.
        case lapses
    }

    public func fate(of offer: GroupOffer, at t: Date) -> OfferFate {
        if offer.seen >= retireAfterSeen { return .retires }
        guard t.timeIntervalSince(offer.offeredAt) >= offerLifetime else { return .stays }
        return offer.seen >= seenEnoughToCount ? .retires : .lapses
    }
}
