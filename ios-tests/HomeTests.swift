import Foundation
import Testing
@testable import SideInstaller

/// The Apps screen's grid, the days left, and the reminder. Bundle IDs and
/// teams are made up.
@MainActor
@Suite("Apps screen")
struct HomeTests {

    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let day: TimeInterval = 86_400

    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        return calendar
    }

    private func record(_ bundleID: String, name: String = "App", days: Double? = nil) -> RenewalRecord {
        RenewalRecord(bundleID: bundleID, name: name, version: "1.0",
                      expires: days.map { Self.now.addingTimeInterval($0 * Self.day) })
    }

    private func listing(_ bundleID: String, name: String, version: String = "1.0",
                         minimumOS: String = "15.0", source: String = "a",
                         developer: String = "Someone") throws -> SourceListing {
        let json = """
        {"name": "Test", "apps": [
          {"bundleIdentifier": "\(bundleID)", "name": "\(name)", "developerName": "\(developer)", "versions": [
            {"version": "\(version)", "minOSVersion": "\(minimumOS)",
             "downloadURL": "https://example.com/\(source)/\(version).ipa"}]}
        ]}
        """
        let decoded = try JSONDecoder().decode(AppSource.self, from: Data(json.utf8))
        return SourceListing(app: try #require(decoded.apps.first),
                             sourceURL: try #require(URL(string: "https://example.com/\(source).json")),
                             sourceName: source, installedVersion: nil)
    }

    // MARK: Grid

    @Test("An installed app takes its source's place, and the one that runs out first leads")
    func installedApps() throws {
        let content = HomeGrid.content(
            mine: [record("com.example.one.ABCDE12345", name: "One", days: 6),
                   record("com.example.two.ABCDE12345", name: "Two", days: 1)],
            others: [],
            listings: [try listing("com.example.one", name: "One"),
                       try listing("com.example.three", name: "Three")])
        #expect(content.installed.map(\.name) == ["Two", "One"])
        #expect(content.installed.last?.listing?.app.bundleIdentifier == "com.example.one")
        #expect(content.available.map(\.name) == ["Three"])
    }

    @Test("Another tool's app shows only where a source has it")
    func otherTools() throws {
        let content = HomeGrid.content(
            mine: [],
            others: [record("com.example.one.ABCDE12345", name: "One"), record("com.example.else", name: "Else")],
            listings: [try listing("com.example.one", name: "One")])
        #expect(content.installed.map(\.name) == ["One"])
        #expect(content.available.isEmpty)
    }

    @Test("An app in two sources is offered once, in the newest version that runs here")
    func newestThatRuns() throws {
        let content = HomeGrid.content(mine: [], others: [], listings: [
            try listing("com.example.one", name: "One", version: "1.2", source: "a"),
            try listing("com.example.one", name: "One", version: "1.10", source: "b"),
            try listing("com.example.one", name: "One", version: "3.0", minimumOS: "99.0", source: "c"),
        ])
        #expect(content.available.count == 1)
        #expect(content.available.first?.listing?.app.latest?.version == "1.10")
    }

    // MARK: Search

    @Test("A search finds apps by name, developer and bundle ID, whatever the case and accents")
    func search() throws {
        let content = HomeGrid.content(
            mine: [record("com.example.player.ABCDE12345", name: "Музыка", days: 3)],
            others: [],
            listings: [try listing("org.sample.reader", name: "Café Reader", developer: "Zoë Quill"),
                       try listing("org.sample.notes", name: "Notes", developer: "Reader Labs")])
        func names(_ text: String) -> [String] {
            let found = HomeGrid.search(content, for: text)
            return (found.installed + found.available).map(\.name)
        }
        #expect(names("  ") == ["Музыка", "Café Reader", "Notes"])
        #expect(names("музы") == ["Музыка"])
        #expect(names("CAFE") == ["Café Reader"])
        #expect(names("zoe") == ["Café Reader"])
        #expect(names("example.player") == ["Музыка"])
        // Shown under the field, an installed app goes by an id of its own.
        let shown = HomeGrid.results(content, for: "музы")
        #expect(shown.map(\.name) == ["Музыка"])
        #expect(shown.first?.isInstalled == true)
        #expect(shown.first?.id != content.installed.first?.id)
        // Every word counts, in any order and wherever it's found.
        #expect(names("quill café") == ["Café Reader"])
        #expect(names("quill notes").isEmpty)
        // A letter or two isn't looked for in bundle IDs, which all have it.
        #expect(names("or").isEmpty)
        #expect(names("nothing like it").isEmpty)
    }

    @Test("Apps found by their name come before those found by the rest")
    func searchOrder() throws {
        let content = HomeGrid.content(mine: [], others: [], listings: [
            try listing("org.sample.notes", name: "Notes", developer: "Reader Labs"),
            try listing("org.sample.reader", name: "Reader"),
        ])
        #expect(HomeGrid.search(content, for: "reader").available.map(\.name) == ["Reader", "Notes"])
    }

    // MARK: Days left

    @Test("The app that runs out first gives the days left; an expired one comes before all")
    func state() {
        let soon = record("b", days: 2), later = record("a", days: 5)
        #expect(RenewalState.of([], now: Self.now, calendar: utc) == .nothing)
        #expect(RenewalState.of([record("c")], now: Self.now, calendar: utc) == .nothing)
        #expect(RenewalState.of([later, soon], now: Self.now, calendar: utc) == .days(2, first: soon))
        #expect(RenewalState.of([later, record("d", days: -1)], now: Self.now, calendar: utc) == .expired(count: 1))
    }

    @Test("Russian counts days in three forms, English in two")
    func forms() {
        for count in [1, 21, 101] { #expect(DaysLeft.form(of: count, in: .russian) == .one) }
        for count in [2, 4, 22] { #expect(DaysLeft.form(of: count, in: .russian) == .few) }
        for count in [0, 5, 7, 11, 12, 14, 111] { #expect(DaysLeft.form(of: count, in: .russian) == .many) }
        #expect(DaysLeft.form(of: 1, in: .english) == .one)
        #expect(DaysLeft.form(of: 21, in: .english) == .many)
    }

    // MARK: Reminder

    @Test("The reminder comes two days before, or twelve hours before when that has gone by")
    func reminder() {
        let far = RenewalReminder.next(for: [record("a", days: 7), record("b", days: 5)], now: Self.now)
        #expect(far?.app.bundleID == "b")
        #expect(far?.date == Self.now.addingTimeInterval(3 * Self.day))
        let near = RenewalReminder.next(for: [record("a", days: 1)], now: Self.now)
        #expect(near?.date == Self.now.addingTimeInterval(Self.day / 2))
        let tooLate = RenewalReminder.next(for: [record("a", days: 0.25)], now: Self.now)
        #expect(tooLate?.date == nil)
        let none = RenewalReminder.next(for: [record("a", days: -1), record("b")], now: Self.now)
        #expect(none?.date == nil)
    }

    // MARK: Automatic renewal

    @Test("Apps come due with four days left, and stay due once they've expired")
    func due() {
        #expect(!AutoRenewalPolicy.isDue(record("a", days: 5), now: Self.now))
        #expect(AutoRenewalPolicy.isDue(record("a", days: 4), now: Self.now))
        #expect(AutoRenewalPolicy.isDue(record("a", days: -1), now: Self.now))
        #expect(!AutoRenewalPolicy.isDue(record("a"), now: Self.now))
    }

    @Test("The next attempt waits for the first app to come due, and out a failure's pause")
    func nextAttempt() {
        let week = [record("a", days: 7), record("b", days: 6), record("c")]
        #expect(AutoRenewalPolicy.nextAttempt(for: week, now: Self.now, notBefore: nil)
                == Self.now.addingTimeInterval(2 * Self.day))
        let soon = [record("a", days: 1)]
        #expect(AutoRenewalPolicy.nextAttempt(for: soon, now: Self.now, notBefore: nil)
                == Self.now.addingTimeInterval(3_600))
        let pause = Self.now.addingTimeInterval(4 * 3_600)
        #expect(AutoRenewalPolicy.nextAttempt(for: soon, now: Self.now, notBefore: pause) == pause)
        #expect(AutoRenewalPolicy.nextAttempt(for: [record("c")], now: Self.now, notBefore: nil) == nil)
    }

    @Test("A copy on the revoked certificate has to be signed; one on another is done")
    func certificateRecovery() {
        #expect(SelfResign.recoveryState(revoked: nil, serials: ["A1"]) == .none)
        #expect(SelfResign.recoveryState(revoked: "A1", serials: ["A1", "FF"]) == .needsSigning)
        #expect(SelfResign.recoveryState(revoked: "A1", serials: ["B2", "FF"]) == .done)
    }

    @Test("This app's own copy is added, or replaces an older reading of it")
    func ownCopy() {
        let own = record("own", days: 7)
        #expect(RenewalStore.withOwnCopy([], own: own) == [own])
        #expect(RenewalStore.withOwnCopy([record("own", days: 3)], own: own) == [own])
        let newer = record("own", days: 9)
        #expect(RenewalStore.withOwnCopy([newer], own: own) == [newer])
        #expect(RenewalStore.withOwnCopy([newer], own: nil) == [newer])
    }

    @Test("This app signs itself under the bundle ID it had before the team's was added")
    func unsignedBundleID() {
        #expect(SelfResign.unsignedBundleID(of: "com.example.app.ABCDE12345", team: "ABCDE12345") == "com.example.app")
        #expect(SelfResign.unsignedBundleID(of: "com.example.app", team: "ABCDE12345") == nil)
        #expect(SelfResign.unsignedBundleID(of: "com.example.app.ABCDE12345", team: "ZZZZZ99999") == nil)
        #expect(SelfResign.unsignedBundleID(of: "com.example.app", team: "") == nil)
    }
}
