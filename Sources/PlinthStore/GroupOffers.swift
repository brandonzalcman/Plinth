import Foundation
import PlinthModel

// The store's side of `GroupSuggestionPolicy`: it watches which sites are used together, holds the one
// suggestion on offer and records the answers. All of it is idle for a store made without a policy.

/// What the store keeps for the policy while it runs.
struct GroupOfferTracker {
    var state = GroupSuggestionState()
    var launchedAt = Date.distantPast
    var enabled = true
    /// Per window: the current site at the last tick, and when each site was last the current one.
    var use: [WindowID: (current: SiteKey, seen: [SiteKey: Date])] = [:]
    var lastSearch: Date?
    var announcedSettled = false
}

extension BrowserStore {
    /// "Don't suggest groups" sets this false. Evidence of use is still kept, so turning it back on works.
    public var groupSuggestionsEnabled: Bool {
        get {
            _ = suggestionRevision
            return offers.enabled
        }
        set {
            guard offers.enabled != newValue else { return }
            offers.enabled = newValue
            if !newValue, offers.state.offer != nil {
                offers.state.offer = nil
                scheduleAutosave()
            }
            suggestionRevision += 1
        }
    }

    /// What the policy remembers (dismissals, back-off, the offer). For the shell's diagnostics and tests.
    public var groupSuggestionState: GroupSuggestionState { offers.state }

    /// Call while a window's suggestion is actually on screen. Left unanswered long enough, it retires.
    public func noteGroupSuggestionShown(seconds: TimeInterval, in window: WindowID) {
        guard let policy = groupPolicy, seconds.isFinite, seconds > 0, groupSuggestion(for: window) != nil,
              var offer = offers.state.offer else { return }
        offer.seen += min(seconds, Self.coOpenMaxTick)
        offers.state.offer = offer
        if policy.fate(of: offer, at: now()) == .retires { retire(offer, policy) }
    }

    /// Makes `keys` the suggestion on offer for a window, whatever the evidence. For scripted checks.
    public func debugOfferGroup(_ keys: [SiteKey], in window: WindowID) {
        guard groupPolicy != nil, let w = self.window(window) else { return }
        let sorted = Self.normalizedKeySet(keys)
        makeOffer(sorted, in: w, at: now())
    }

    /// The offer, when this window can show it as it stands.
    func offeredSuggestion(for window: WindowID, _ policy: GroupSuggestionPolicy) -> GroupSuggestion? {
        _ = suggestionRevision
        guard offers.enabled, let offer = offers.state.offer, offer.window == window,
              let w = self.window(window), !w.isPrivate, w.focusedGroup == nil,
              policy.hasSettled(launchedAt: offers.launchedAt, at: now()) else { return nil }
        let bar = Set(w.sites.map(\.key))
        let keys = offer.hosts.map { SiteKey($0) }
        let taken = unavailableForGrouping(in: window)
        // Shown as made or not at all: never a different set under the same buttons.
        guard keys.count == offer.names.count, bar.count > keys.count,
              keys.allSatisfy({ bar.contains($0) && !taken.contains($0) }) else { return nil }
        return GroupSuggestion(window: window, keys: keys, siteNames: offer.names)
    }

    /// Sites already in a group, or pinned.
    private func unavailableForGrouping(in window: WindowID) -> Set<SiteKey> {
        Set(groups.flatMap(\.keys)).union(pins(in: window).map(\.key))
    }

    /// One tick of use: which pairs were in use together, and which the user moved between.
    func noteSiteUse(seconds: TimeInterval, at t: Date, _ policy: GroupSuggestionPolicy) {
        var together = Set<CoOpenPair>(), moved = Set<CoOpenPair>()
        for w in windows where !w.isPrivate {
            // A pin is not on the bar: time on it leaves the last bar site as it was.
            guard let selected = w.selectedPageID, let key = w.site(containing: selected)?.key else { continue }
            var use = offers.use[w.id] ?? (current: key, seen: [:])
            let bar = Set(w.sites.map(\.key))
            use.seen = use.seen.filter { bar.contains($0.key) && t.timeIntervalSince($0.value) <= policy.recencyWindow }
            for other in use.seen.keys where other != key {
                together.insert(CoOpenPair(key, other))
                if other == use.current { moved.insert(CoOpenPair(key, other)) }
            }
            use.current = key
            use.seen[key] = t
            offers.use[w.id] = use
        }
        let day = Calendar.current.ordinality(of: .day, in: .era, for: t) ?? 0
        for pair in together {
            var stat = coOpen[pair] ?? CoOpenStat(seconds: 0, updatedAt: t)
            // Old evidence fades before new is added to it (after a long sleep, say).
            var use = stat.use?.decayed(at: t, interval: Self.coOpenDecayInterval, minimum: Self.coOpenMinimum)
                ?? PairUse(updatedAt: t)
            if moved.contains(pair) { use.switches += 1 }
            policy.noteTogether(&use, seconds: seconds, at: t, day: day)
            stat.use = use
            coOpen[pair] = stat
        }
    }

    /// Ends an offer that is over, and makes a new one when the policy allows.
    func reviewGroupOffer(at t: Date, _ policy: GroupSuggestionPolicy) {
        if !offers.announcedSettled, policy.hasSettled(launchedAt: offers.launchedAt, at: t) {
            offers.announcedSettled = true
            // A suggestion saved from last time may show now.
            if offers.state.offer != nil { suggestionRevision += 1 }
        }
        if let offer = offers.state.offer {
            let taken = unavailableForGrouping(in: offer.window)
            if window(offer.window) == nil || offer.hosts.contains(where: { taken.contains(SiteKey($0)) }) {
                dropOffer()
            } else {
                switch policy.fate(of: offer, at: t) {
                case .stays: break
                case .retires: retire(offer, policy)
                case .lapses: dropOffer()
                }
            }
        }
        guard offers.enabled, policy.mayOffer(offers.state, launchedAt: offers.launchedAt, at: t),
              offers.lastSearch.map({ t.timeIntervalSince($0) >= policy.searchInterval }) ?? true else { return }
        offers.lastSearch = t
        var best: (keys: [SiteKey], together: TimeInterval, window: WindowState)?
        for w in windows where !w.isPrivate && w.focusedGroup == nil {
            let taken = unavailableForGrouping(in: w.id)
            let bar = Set(w.sites.map(\.key))
            guard let found = policy.pick(from: Array(bar.subtracting(taken)), barCount: bar.count,
                                          dismissals: offers.state.dismissals, at: t, use: pairUse) else { continue }
            if let best, (best.keys.count, best.together) >= (found.keys.count, found.together) { continue }
            best = (found.keys, found.together, w)
        }
        if let best { makeOffer(best.keys, in: best.window, at: t) }
    }

    private func makeOffer(_ keys: [SiteKey], in w: WindowState, at t: Date) {
        let names = keys.map { key in w.sites.first { $0.key == key }?.name ?? identity.siteName(for: key) }
        offers.state.offer = GroupOffer(window: w.id, hosts: keys.map(\.host), names: names, offeredAt: t)
        offers.state.lastOfferedAt = t
        suggestionRevision += 1
        scheduleAutosave()
    }

    private func dropOffer() {
        offers.state.offer = nil
        suggestionRevision += 1
        scheduleAutosave()
    }

    private func retire(_ offer: GroupOffer, _ policy: GroupSuggestionPolicy) {
        recordDismissal(of: Set(offer.hosts.map { SiteKey($0) }), soft: true, policy)
    }

    /// Records the answer, with the cluster and evidence as they stand, and takes the offer down.
    func recordDismissal(of set: Set<SiteKey>, soft: Bool, _ policy: GroupSuggestionPolicy) {
        var known = Set<SiteKey>()
        for pair in coOpen.keys { known.insert(pair.a); known.insert(pair.b) }
        let cluster = policy.cluster(around: set, among: known, use: pairUse)
        var weakest: TimeInterval?
        for a in set {
            for b in set where a.host < b.host {
                let together = pairUse(a, b)?.together ?? 0
                weakest = min(weakest ?? together, together)
            }
        }
        policy.dismiss(hosts: Set(set.map(\.host)), cluster: Set(cluster.map(\.host)), together: weakest ?? 0,
                       soft: soft, at: now(), in: &offers.state)
        if offers.state.offer.map({ Set($0.hosts) == Set(set.map(\.host)) }) == true { offers.state.offer = nil }
        suggestionRevision += 1
        scheduleAutosave()
    }

    func recordAcceptance(of set: Set<SiteKey>, _ policy: GroupSuggestionPolicy) {
        policy.accept(in: &offers.state)
        if offers.state.offer?.hosts.contains(where: { set.contains(SiteKey($0)) }) == true { offers.state.offer = nil }
        suggestionRevision += 1
        scheduleAutosave()
    }

    private func pairUse(_ a: SiteKey, _ b: SiteKey) -> PairUse? {
        coOpen[CoOpenPair(a, b)]?.use
    }
}
