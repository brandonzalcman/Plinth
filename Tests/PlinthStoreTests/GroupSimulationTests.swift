import Foundation
import Testing
import PlinthModel
@testable import PlinthStore

/// Eight weeks of browsing, replayed minute by minute with a relaunch every morning, counting how
/// often a group suggestion turns up under the old rules and under the calm ones.
@MainActor private struct Simulation {
    enum Reaction { case notNow, ignores }

    struct Result: CustomStringConvertible {
        /// Times a suggestion for a different set of sites came on screen.
        var prompts = 0
        var minutesOnScreen = 0
        var days: [Int] = []
        var mostInADay = 0
        var perWeek = Array(repeating: 0, count: 8)
        var description: String {
            "\(prompts) suggestions, most in a day \(mostInADay), on screen \(minutesOnScreen) min, by week \(perWeek)"
        }
    }

    /// What the Chromium build did before: a "Not now" quieted sets made only of turned-down sites for a day.
    private struct DaySnooze {
        var hosts: Set<String> = []
        var until = Date.distantPast
        func hides(_ s: GroupSuggestion, _ now: Date) -> Bool { now < until && s.keys.allSatisfy { hosts.contains($0.host) } }
        mutating func notNow(_ s: GroupSuggestion, _ now: Date) {
            if now >= until { hosts = [] }
            hosts.formUnion(s.keys.map(\.host))
            until = now + 24 * 60 * 60
        }
    }

    /// Everyday sites; the work ones are used in rotation, the rest dipped into.
    static let work = ["mail", "docs", "calendar"]
    static let code = ["github", "ci", "tracker"]
    static let other = ["news", "video", "shop", "wiki", "maps", "bank", "social", "recipes"]

    let calm: Bool
    let reaction: Reaction

    func run(weeks: Int = 8) throws -> Result {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = Clock()
        let policy: GroupSuggestionPolicy? = calm ? .calm : nil
        var r = Rig(dir: dir, clock: clock, groupPolicy: policy)
        let w = r.store.createWindow()
        for host in Self.work + Self.code + Self.other.prefix(4) { r.open("https://\(host).com/", in: w) }
        var random: UInt64 = 42
        func roll(_ n: Int) -> Int {
            random = random &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((random >> 33) % UInt64(n))
        }
        var result = Result(), snooze = DaySnooze()
        let start = clock.t

        for dayNumber in 0..<(weeks * 7) {
            clock.t = start + Double(dayNumber) * 86_400
            try r.store.save()
            r = Rig(dir: dir, clock: clock, groupPolicy: policy)
            // One casual site comes or goes most days, as pages are closed and opened.
            let casual = Self.other[roll(Self.other.count)]
            if let site = r.store.window(w)!.sites.first(where: { $0.key.host == "\(casual).com" }) {
                r.store.closeSite(site.id)
            } else {
                r.store.openPage(url: u("https://\(casual).com/"), in: w)
            }
            var today = 0, last: [SiteKey]?, waited = 0
            let weekend = dayNumber % 7 >= 5
            // Stretches of 20 minutes, each on one kind of thing.
            for stretch in 0..<(weekend ? 4 : 12) {
                let kind = weekend ? 2 : [0, 0, 1, 2][roll(4)]
                var current = 0
                for _ in 0..<20 {
                    let sites = r.store.window(w)!.sites
                    let pool = kind == 0 ? Self.work : kind == 1 ? Self.code
                        : sites.map { String($0.key.host.dropLast(4)) }.filter { Self.other.contains($0) }
                    // Stay a few minutes, then move on.
                    if roll(3) == 0 { current = roll(max(pool.count, 1)) }
                    if !pool.isEmpty, let site = sites.first(where: { $0.key.host == "\(pool[current % pool.count]).com" }) {
                        r.store.selectSite(site.id, in: w)
                    }
                    clock.advance(60)
                    r.store.noteCoOpen(seconds: 60)

                    var shown = r.store.groupSuggestion(for: w)
                    if !calm, let s = shown, snooze.hides(s, clock.t) { shown = nil }
                    guard let shown else { waited = 0; continue }
                    result.minutesOnScreen += 1
                    if shown.keys != last {
                        last = shown.keys
                        waited = 0
                        result.prompts += 1
                        result.perWeek[dayNumber / 7] += 1
                        result.days.append(dayNumber)
                        today += 1
                    }
                    waited += 1
                    if calm { r.store.noteGroupSuggestionShown(seconds: 60, in: w) }
                    if reaction == .notNow, waited >= 2 {
                        if !calm { snooze.notNow(shown, clock.t) }
                        r.store.dismissSuggestion(shown)
                        waited = 0
                    }
                }
                if stretch % 4 == 3 { clock.advance(30 * 60) }
            }
            result.mostInADay = max(result.mostInADay, today)
            r.ok()
        }
        return result
    }
}

@MainActor @Suite struct GroupSimulationTests {
    @Test func someoneWhoSaysNotNowIsLeftAlone() throws {
        let before = try Simulation(calm: false, reaction: .notNow).run()
        let after = try Simulation(calm: true, reaction: .notNow).run()
        print("Eight weeks, answering Not now\n  before: \(before)\n  after:  \(after)")
        #expect(before.prompts > 50)
        #expect(after.prompts >= 1 && after.prompts <= 4)
        #expect(after.mostInADay <= 1)
        #expect(zip(after.days, after.days.dropFirst()).allSatisfy { $1 - $0 >= 4 })
    }

    @Test func someoneWhoIgnoresThemSeesFewAndBriefly() throws {
        let before = try Simulation(calm: false, reaction: .ignores).run()
        let after = try Simulation(calm: true, reaction: .ignores).run()
        print("Eight weeks, ignoring them\n  before: \(before)\n  after:  \(after)")
        #expect(after.prompts >= 1 && after.prompts <= 5)
        #expect(after.mostInADay <= 1)
        #expect(after.minutesOnScreen <= 5 * 31)
        #expect(after.minutesOnScreen < before.minutesOnScreen / 10)
    }
}
