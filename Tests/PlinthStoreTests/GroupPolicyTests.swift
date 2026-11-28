import Foundation
import Testing
import PlinthModel
@testable import PlinthStore

private let minute: TimeInterval = 60
private let day: TimeInterval = 24 * 60 * 60

// MARK: - The rules by themselves

@Suite struct GroupSuggestionPolicyTests {
    let policy = GroupSuggestionPolicy.calm
    let t = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func strong(together: TimeInterval = 60 * 60, days: Int = 3, switches: Int = 10) -> PairUse {
        PairUse(together: together, days: days, switches: switches, updatedAt: t)
    }

    func dismissed(_ hosts: [String], cluster: [String]? = nil, soft: Bool = false, together: TimeInterval = 50 * 60) -> GroupDismissal {
        GroupDismissal(hosts: hosts, cluster: cluster ?? hosts, date: t, together: together, soft: soft)
    }

    func hides(_ set: Set<String>, _ d: GroupDismissal, together: TimeInterval = 60 * 60, days: Int = 5,
               after: TimeInterval = 40 * day) -> Bool {
        policy.hides(set, together: together, days: days, dismissals: [d], at: t + after)
    }

    @Test func aPairNeedsTimeDaysAndSwitching() {
        #expect(policy.qualifies(strong()))
        #expect(!policy.qualifies(strong(together: 44 * minute)))
        #expect(!policy.qualifies(strong(days: 2)))
        #expect(!policy.qualifies(strong(switches: 3)))
    }

    @Test func aDayCountsOnceItHasEnoughTimeTogether() {
        var use = PairUse(updatedAt: t)
        policy.noteTogether(&use, seconds: 2 * minute, at: t, day: 1)
        #expect(use.days == 0)
        policy.noteTogether(&use, seconds: minute, at: t, day: 1)
        policy.noteTogether(&use, seconds: 30 * minute, at: t, day: 1)
        #expect(use.days == 1)
        policy.noteTogether(&use, seconds: 2 * minute, at: t + day, day: 2)
        #expect(use.days == 1)
        policy.noteTogether(&use, seconds: 2 * minute, at: t + day, day: 2)
        #expect(use.days == 2)
        #expect(use.together == 37 * minute)
    }

    @Test func unusedEvidenceFades() throws {
        let use = strong(days: 6, switches: 20)
        #expect(use.decayed(at: t + 13 * day, interval: 14 * day, minimum: 60) == use)
        let later = try #require(use.decayed(at: t + 29 * day, interval: 14 * day, minimum: 60))
        #expect(later.together == 15 * minute && later.days == 1 && later.switches == 5)
        #expect(use.decayed(at: t + 200 * day, interval: 14 * day, minimum: 60) == nil)
    }

    @Test func theDismissedSetAndItsPartsNeverReturn() {
        let d = dismissed(["a", "b", "c", "d"])
        #expect(hides(["a", "b", "c", "d"], d, together: 1000 * 60 * 60, days: 100, after: 1000 * day))
        #expect(hides(["a", "b", "c"], d, together: 1000 * 60 * 60, days: 100, after: 1000 * day))
    }

    @Test func setsThatMostlyOverlapStayHidden() {
        let d = dismissed(["a", "b", "c"])
        #expect(hides(["a", "b", "d"], d))                       // similarity 0.5
        #expect(hides(["a", "b", "c", "d", "e"], d))             // contains all of it
        #expect(hides(["a", "b", "x", "y", "c"], d))
        #expect(!hides(["a", "x", "y"], d))                      // one site in common
        #expect(!hides(["x", "y", "z"], d))
    }

    @Test func theClusterCountsToo() {
        let d = dismissed(["a", "b", "c"], cluster: ["a", "b", "c", "d", "e", "f"])
        #expect(hides(["d", "e", "f"], d))
        #expect(hides(["d", "e", "x"], d))
        #expect(!hides(["d", "x", "y"], d))
    }

    @Test func muchStrongerEvidenceBringsADifferentSetBackAfterAWhile() {
        let d = dismissed(["a", "b", "c"], together: 50 * minute)
        let other: Set = ["a", "b", "d"]
        #expect(!hides(other, d, together: 200 * minute, days: 6, after: 30 * day))
        #expect(hides(other, d, together: 199 * minute, days: 6, after: 30 * day))
        #expect(hides(other, d, together: 200 * minute, days: 5, after: 30 * day))
        #expect(hides(other, d, together: 200 * minute, days: 6, after: 29 * day))
        // With nothing recorded (a dismissal from before), the bar is the usual minimum.
        #expect(hides(other, dismissed(["a", "b", "c"], together: 0), together: 179 * minute, days: 9))
        #expect(!hides(other, dismissed(["a", "b", "c"], together: 0), together: 180 * minute, days: 9))
    }

    @Test func anIgnoredSetHidesForAWhileOnly() {
        let d = dismissed(["a", "b", "c"], soft: true)
        #expect(hides(["a", "b", "c"], d, after: 59 * day))
        #expect(!hides(["a", "b", "c"], d, after: 60 * day))
    }

    @Test func theClusterIsTheSitesUsedWithHalfTheSet() {
        let a = SiteKey("a"), b = SiteKey("b"), c = SiteKey("c"), d = SiteKey("d"), e = SiteKey("e")
        let linked: [Set<SiteKey>] = [[a, d], [b, d], [e, a]]
        let cluster = policy.cluster(around: [a, b, c], among: [a, b, c, d, e]) { x, y in
            linked.contains([x, y]) ? strong(together: 30 * minute) : nil
        }
        #expect(cluster == [a, b, c, d])   // d with two of three; e with only one
    }

    @Test func eachNotNowMakesTheQuietLonger() {
        var state = GroupSuggestionState()
        var at = t
        var quiet: [TimeInterval] = []
        for i in 0..<5 {
            policy.dismiss(hosts: ["a\(i)", "b\(i)"], cluster: [], together: 0, soft: false, at: at, in: &state)
            quiet.append(state.quietUntil!.timeIntervalSince(at) / day)
            at = state.quietUntil!
        }
        #expect(quiet == [3, 14, 60, 180, 180])
        policy.accept(in: &state)
        #expect(state.strikes == 0 && state.quietUntil == nil && state.dismissals.count == 5)
        policy.dismiss(hosts: ["z", "y"], cluster: [], together: 0, soft: false, at: at, in: &state)
        #expect(state.quietUntil == at + 3 * day)
    }

    @Test func ignoringCountsHalfAndTwiceIsForGood() {
        var state = GroupSuggestionState()
        policy.dismiss(hosts: ["a", "b", "c"], cluster: [], together: 0, soft: true, at: t, in: &state)
        #expect(state.strikes == 1 && state.dismissals[0].soft && state.quietUntil == t + 3 * day)
        policy.dismiss(hosts: ["a", "b", "d"], cluster: [], together: 0, soft: true, at: t + 70 * day, in: &state)
        #expect(state.strikes == 2 && !state.dismissals[1].soft)
    }

    @Test func offersAreSpacedAndNotMadeJustAfterLaunch() {
        var state = GroupSuggestionState()
        #expect(!policy.mayOffer(state, launchedAt: t, at: t + 9 * minute))
        #expect(policy.mayOffer(state, launchedAt: t, at: t + 10 * minute))
        state.lastOfferedAt = t
        #expect(!policy.mayOffer(state, launchedAt: t, at: t + 4 * day - 1))
        #expect(policy.mayOffer(state, launchedAt: t, at: t + 4 * day))
        state.quietUntil = t + 14 * day
        #expect(!policy.mayOffer(state, launchedAt: t, at: t + 13 * day))
        state.offer = GroupOffer(window: WindowID(), hosts: ["a"], names: ["A"], offeredAt: t)
        #expect(!policy.mayOffer(state, launchedAt: t, at: t + 20 * day))
    }

    @Test func anOfferRetiresOnceSeenLongEnoughOrLapsesUnseen() {
        var offer = GroupOffer(window: WindowID(), hosts: ["a"], names: ["A"], offeredAt: t)
        #expect(policy.fate(of: offer, at: t + 6 * day) == .stays)
        #expect(policy.fate(of: offer, at: t + 7 * day) == .lapses)
        offer.seen = 2 * minute
        #expect(policy.fate(of: offer, at: t + 7 * day) == .retires)
        offer.seen = 30 * minute
        #expect(policy.fate(of: offer, at: t + minute) == .retires)
    }

    @Test func earlierDismissalsAreTakenInAndStartTheBackOff() {
        var state = GroupSuggestionState()
        policy.adopt([["a", "b"], ["c", "d"], ["e", "f"], ["g"]], firstTime: true, at: t, into: &state)
        #expect(state.dismissals.map(\.hosts) == [["a", "b"], ["c", "d"], ["e", "f"]])
        #expect(state.strikes == 4 && state.quietUntil == t + 14 * day)
        let before = state
        policy.adopt([["a", "b"]], firstTime: false, at: t + day, into: &state)
        #expect(state == before)
    }

    @Test func aDamagedRecordStillDecodes() throws {
        let state = try JSONDecoder().decode(GroupSuggestionState.self, from: Data(#"{"strikes":3,"offer":{"nonsense":1}}"#.utf8))
        #expect(state.strikes == 3 && state.offer == nil && state.dismissals.isEmpty)
    }
}

// MARK: - In the store

/// A store under the calm rules with five sites open, past the launch quiet.
@MainActor struct Calm {
    var r: Rig
    let w: WindowID
    var pages: [String: PageID] = [:]

    init(dir: URL? = nil, sites: [String] = ["a", "b", "c", "d", "e"]) {
        r = Rig(dir: dir, groupPolicy: .calm)
        w = r.store.createWindow()
        for h in sites { pages[h] = r.open("https://\(h).com/1", in: w) }
    }

    var offer: [String]? { r.store.groupSuggestion(for: w)?.keys.map(\.host) }

    /// A day's work: a minute on each site in turn.
    func work(_ sites: [String], minutes: Int = 30) {
        for i in 0..<minutes {
            r.store.select(pages[sites[i % sites.count]]!, in: w)
            r.clock.advance(minute)
            r.store.noteCoOpen(seconds: minute)
        }
    }

    func days(_ n: Int, _ sites: [String], minutes: Int = 30) {
        for _ in 0..<n {
            r.clock.advance(day - Double(minutes) * minute)
            work(sites, minutes: minutes)
        }
    }

    /// Quits and opens again over the same folder.
    mutating func relaunch(dir: URL) throws {
        try r.store.save()
        r = Rig(dir: dir, clock: r.clock, groupPolicy: .calm)
    }
}

@MainActor @Suite struct CalmSuggestionStoreTests {
    let abc = ["a.com", "b.com", "c.com"]

    @Test func sitesMerelyOpenTogetherAreNeverSuggested() {
        let c = Calm()
        for _ in 0..<10 { c.days(1, ["a"], minutes: 180) }
        #expect(c.r.store.coOpenTime(SiteKey("a.com"), SiteKey("b.com")) >= 30 * 60 * 60)
        #expect(c.offer == nil)
        #expect(c.r.store.groupSuggestionState.offer == nil)
    }

    @Test func needsSeveralDaysOfRealUse() {
        let c = Calm()
        c.work(["a", "b", "c"], minutes: 300)   // plenty, but all in one go
        #expect(c.offer == nil)
        c.days(1, ["a", "b", "c"])
        #expect(c.offer == nil)
        c.days(1, ["a", "b", "c"])
        #expect(c.offer == abc)
        #expect(c.r.store.groupSuggestion(for: c.w)?.siteNames == ["A", "B", "C"])
        c.r.ok()
    }

    @Test func twoSitesAreNotEnough() {
        let c = Calm()
        c.days(6, ["a", "b"])
        #expect(c.offer == nil)
    }

    @Test func theOfferNeverChangesWhileItLasts() {
        let c = Calm(sites: ["a", "b", "c", "d", "e", "f"])
        c.days(3, ["a", "b", "c"])
        #expect(c.offer == abc)
        c.days(3, ["a", "b", "c", "d", "e"], minutes: 120)   // a bigger set now qualifies
        #expect(c.offer == abc)
    }

    @Test func anOfferIsHiddenRatherThanAlteredWhenASiteLeaves() {
        let c = Calm()
        c.days(3, ["a", "b", "c"])
        c.r.store.closePage(c.pages["c"]!)
        #expect(c.offer == nil)
        c.r.store.reopenClosedPage(in: c.w)
        #expect(c.offer == abc)
    }

    @Test func groupedAndPinnedSitesAreLeftOut() {
        let c = Calm(sites: ["a", "b", "c", "d", "e", "f"])
        c.r.store.groupSuggestionsEnabled = false
        c.days(4, ["a", "b", "c"])
        c.days(4, ["c", "d", "e"])
        c.r.store.acceptSuggestion(GroupSuggestion(window: c.w, keys: [SiteKey("a.com"), SiteKey("x.com")], siteNames: ["A", "X"]))
        c.r.store.pin(site: c.r.store.window(c.w)!.sites.first { $0.key.host == "b.com" }!.id)
        c.r.store.groupSuggestionsEnabled = true
        c.work(["f"], minutes: 1)
        #expect(c.offer == ["c.com", "d.com", "e.com"])   // a, b, c would otherwise come first
        // Grouping or pinning one of them withdraws it, without counting against anything.
        c.r.store.pin(site: c.r.store.window(c.w)!.sites.first { $0.key.host == "c.com" }!.id)
        #expect(c.offer == nil)
        c.work(["d", "e"], minutes: 2)
        #expect(c.r.store.groupSuggestionState.offer == nil && c.r.store.groupSuggestionState.strikes == 0)
    }

    @Test func nothingShowsJustAfterLaunch() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        var c = Calm(dir: dir)
        c.days(3, ["a", "b", "c"])
        #expect(c.offer == abc)
        try c.relaunch(dir: dir)
        #expect(c.offer == nil)
        c.work(["a"], minutes: 9)
        #expect(c.offer == nil)
        c.work(["a"], minutes: 1)
        #expect(c.offer == abc)   // the same one, as it was
    }

    @Test func notNowHoldsThroughRelaunchesAndForOverlappingSets() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        var c = Calm(dir: dir, sites: ["a", "b", "c", "d", "e", "f", "g"])
        c.days(3, ["a", "b", "c"])
        c.r.store.dismissSuggestion(try #require(c.r.store.groupSuggestion(for: c.w)))
        #expect(c.offer == nil)
        try c.relaunch(dir: dir)
        #expect(c.r.store.groupSuggestionState.dismissals.map(\.hosts) == [abc])
        c.days(8, ["a", "b", "c", "d"])   // the same sites with one more
        #expect(c.offer == nil)
        c.days(5, ["e", "f", "g"])        // somewhere else entirely
        #expect(c.offer == ["e.com", "f.com", "g.com"])
        c.r.ok()
    }

    @Test func leftOnScreenItRetires() {
        let c = Calm()
        c.days(3, ["a", "b", "c"])
        for _ in 0..<29 { c.r.store.noteGroupSuggestionShown(seconds: minute, in: c.w) }
        #expect(c.offer == abc)
        c.r.store.noteGroupSuggestionShown(seconds: minute, in: c.w)
        #expect(c.offer == nil)
        let state = c.r.store.groupSuggestionState
        #expect(state.strikes == 1 && state.dismissals.map(\.soft) == [true])
        c.days(10, ["a", "b", "c"])
        #expect(c.offer == nil)
        #expect(c.r.store.dismissedSuggestions.isEmpty)   // not a "Not now"
    }

    @Test func neverSeenItLapsesWithoutCounting() {
        let c = Calm()
        c.days(3, ["a", "b", "c"])
        let first = c.r.store.groupSuggestionState.offer?.offeredAt
        c.days(8, ["a", "b", "c"])
        let state = c.r.store.groupSuggestionState
        #expect(state.strikes == 0 && state.dismissals.isEmpty)
        #expect(state.offer != nil && state.offer?.offeredAt != first)
    }

    @Test func acceptingStartsTheBackOffOver() throws {
        let c = Calm(sites: ["a", "b", "c", "d", "e", "f", "g"])
        c.days(3, ["a", "b", "c"])
        c.r.store.dismissSuggestion(try #require(c.r.store.groupSuggestion(for: c.w)))
        c.days(6, ["e", "f", "g"])
        let next = try #require(c.r.store.groupSuggestion(for: c.w))
        c.r.store.acceptSuggestion(next)
        let state = c.r.store.groupSuggestionState
        #expect(state.strikes == 0 && state.quietUntil == nil && state.offer == nil)
        #expect(c.r.store.groups.map(\.keys) == [next.keys])
    }

    @Test func switchedOffThereIsNothingAndEvidenceStillGrows() {
        let c = Calm()
        c.r.store.groupSuggestionsEnabled = false
        c.days(4, ["a", "b", "c"])
        #expect(c.offer == nil && c.r.store.groupSuggestionState.offer == nil)
        c.r.store.groupSuggestionsEnabled = true
        c.work(["a", "b", "c"], minutes: 2)
        #expect(c.offer == abc)
    }

    @Test func privateWindowsLeaveNoEvidence() {
        let r = Rig(groupPolicy: .calm)
        let w = r.store.createPrivateWindow()
        let pages = ["a", "b", "c", "d"].map { r.open("https://\($0).com/1", in: w) }
        for i in 0..<200 {
            r.store.select(pages[i % 3], in: w)
            r.clock.advance(day / 20)
            r.store.noteCoOpen(seconds: minute)
        }
        #expect(r.store.coOpen.isEmpty && r.store.groupSuggestion(for: w) == nil)
    }

    /// A state file written by the version before: dismissals are honoured, and the old co-open time
    /// alone suggests nothing.
    @Test func anOlderStateFileKeepsItsDismissals() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let old = Rig(dir: dir)
        let w = old.store.createWindow()
        for h in ["a", "b", "c", "d"] { old.open("https://\(h).com/1", in: w) }
        tick(old, minutes: 600)
        old.store.dismissSuggestion(try #require(old.store.groupSuggestion(for: w)))
        try old.store.save()
        let file = dir.appendingPathComponent("state.json")
        let written = String(decoding: try Data(contentsOf: file), as: UTF8.self)
        // A store without a policy writes nothing new.
        #expect(!written.contains("groupSuggestions") && !written.contains("\"use\""))

        let r = Rig(dir: dir, clock: old.clock, groupPolicy: .calm)
        #expect(r.store.recoveredCorruptFile == nil)
        #expect(r.store.coOpenTime(SiteKey("a.com"), SiteKey("b.com")) == 600 * 60)
        let state = r.store.groupSuggestionState
        #expect(state.dismissals.map(\.hosts) == [["a.com", "b.com", "c.com"]])
        #expect(state.quietUntil == r.clock.t + 3 * day)
        r.clock.advance(30 * minute)
        r.store.noteCoOpen(seconds: minute)
        #expect(r.store.groupSuggestion(for: w) == nil)
        r.ok()
    }

    @Test func useAndOffersSurviveARelaunch() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        var c = Calm(dir: dir)
        c.days(3, ["a", "b", "c"])
        let coOpen = c.r.store.coOpen, state = c.r.store.groupSuggestionState
        try c.relaunch(dir: dir)
        #expect(c.r.store.coOpen == coOpen)
        #expect(c.r.store.groupSuggestionState == state)
    }
}
