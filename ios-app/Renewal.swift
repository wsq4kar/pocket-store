import Foundation
import UserNotifications

// MARK: - What has to be renewed

/// An app on this iPhone and the day it stops opening, as it was last read.
struct RenewalRecord: Codable, Equatable, Identifiable {
    /// The bundle ID on the device, team ID and all.
    let bundleID: String
    let name: String
    let version: String?
    let expires: Date?

    var id: String { bundleID }

    /// Calendar days until it expires: 0 is today, negative once it has. Nil
    /// when nothing says.
    func daysLeft(now: Date = Date(), calendar: Calendar = .current) -> Int? {
        guard let expires else { return nil }
        return calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                       to: calendar.startOfDay(for: expires)).day
    }

    func isExpired(now: Date = Date()) -> Bool {
        expires.map { $0 <= now } ?? false
    }
}

extension RenewalRecord {
    init(_ status: SideloadedAppStatus) {
        self.init(bundleID: status.app.bundleID, name: status.app.name,
                  version: status.app.version, expires: status.current?.expirationDate)
    }
}

/// How the apps stand together: the one that runs out first decides.
enum RenewalState: Equatable {
    /// Nothing here has a day to run out on.
    case nothing
    case expired(count: Int)
    /// 0 is today. `first` is the app that runs out first.
    case days(Int, first: RenewalRecord)

    static func of(_ records: [RenewalRecord], now: Date = Date(),
                   calendar: Calendar = .current) -> RenewalState {
        let expired = records.filter { $0.isExpired(now: now) }.count
        if expired > 0 { return .expired(count: expired) }
        let dated = records.filter { $0.expires != nil }
        guard let first = dated.min(by: { ($0.expires ?? .distantFuture) < ($1.expires ?? .distantFuture) }),
              let days = first.daysLeft(now: now, calendar: calendar) else { return .nothing }
        return .days(max(0, days), first: first)
    }
}

/// The apps as the last read of the device found them, so the Apps screen and
/// the reminder have them before, or without, another read.
enum RenewalStore {
    private static let key = "renewal.records"

    static func load(_ defaults: UserDefaults = .standard) -> [RenewalRecord] {
        guard let data = defaults.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([RenewalRecord].self, from: data)) ?? []
    }

    static func save(_ records: [RenewalRecord], defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(records) else { return }
        defaults.set(data, forKey: key)
    }

    /// The last read, with this app's own copy as its bundle has it.
    static func known(_ defaults: UserDefaults = .standard) -> [RenewalRecord] {
        withOwnCopy(load(defaults), own: ownCopy)
    }

    /// This app, by the profile it was signed with. A renewal that installs
    /// only a new profile doesn't show here, and is in the last read instead.
    static var ownCopy: RenewalRecord? {
        guard let id = SideloadedAppsManager.ownBundleID,
              let expires = SelfResign.ownProfile?.expirationDate else { return nil }
        return RenewalRecord(bundleID: id, name: AppBrand.name,
                             version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                             expires: expires)
    }

    /// `records` with `own` in them: added when it's missing, and in place of
    /// an older reading, as after this app was signed again.
    static func withOwnCopy(_ records: [RenewalRecord], own: RenewalRecord?) -> [RenewalRecord] {
        guard let own else { return records }
        guard let index = records.firstIndex(where: { $0.bundleID == own.bundleID }) else { return records + [own] }
        guard (own.expires ?? .distantPast) > (records[index].expires ?? .distantPast) else { return records }
        var updated = records
        updated[index] = own
        return updated
    }
}

// MARK: - Reminder

/// The notification that comes two days before the first app runs out. It's
/// handed to iOS ahead of time, so it comes whether or not this app ever runs
/// again, and moved each time the device is read.
///
/// When this app renews itself by installing its new copy, iOS ends it before
/// it can move the reminder, which then may come early. Opening the app moves
/// it.
@MainActor
enum RenewalReminder {
    /// UserDefaults key of Settings' switch; on until turned off.
    nonisolated static let enabledKey = "renewalReminder"
    private static let identifier = "renewal-reminder"

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    /// How long before an app runs out: two days, or twelve hours when that
    /// moment has already gone by.
    nonisolated static let leads: [TimeInterval] = [2 * 86_400, 12 * 3_600]

    /// The app that runs out first among those that haven't yet, and when to
    /// say so. Nil when there's none, or it's too late to.
    nonisolated static func next(for records: [RenewalRecord], now: Date) -> (app: RenewalRecord, date: Date)? {
        let running = records.filter { ($0.expires ?? .distantPast) > now }
        guard let app = running.min(by: { ($0.expires ?? .distantFuture) < ($1.expires ?? .distantFuture) }),
              let expires = app.expires,
              let date = leads.map({ expires.addingTimeInterval(-$0) }).first(where: { $0 > now })
        else { return nil }
        return (app: app, date: date)
    }

    /// Asks to allow notifications the first time, then sets the reminder.
    static func start() async {
        if isEnabled || AutoRenewal.isEnabled, await status() == .notDetermined {
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        }
        update()
    }

    /// Sets the reminder for the apps as last read, in place of the one before.
    static func update() {
        let center = UNUserNotificationCenter.current()
        guard isEnabled, let due = next(for: RenewalStore.known(), now: Date()),
              let expires = due.app.expires else {
            center.removePendingNotificationRequests(withIdentifiers: [identifier])
            return
        }
        let content = UNMutableNotificationContent()
        content.title = L("Time to renew your apps")
        content.body = L("%@ stops opening on %@. Open Pocket Store and tap Renew all.", due.app.name,
                         expires.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened)
                             .locale(Localizer.locale)))
        content.sound = .default
        let moment = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second],
                                                     from: due.date)
        // The same identifier, so it takes the last one's place.
        center.add(UNNotificationRequest(identifier: identifier, content: content,
                                         trigger: UNCalendarNotificationTrigger(dateMatching: moment, repeats: false)))
    }

    /// True when iOS won't show the reminder: notifications were refused.
    static func isRefused() async -> Bool {
        await status() == .denied
    }

    private nonisolated static func status() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }
}

// MARK: - Copy

/// "3 days left", in the form the number takes: Russian has three.
enum DaysLeft {
    enum Form { case one, few, many }

    static func form(of count: Int, in language: AppLanguage) -> Form {
        guard language == .russian else { return count == 1 ? .one : .many }
        let tens = count % 100, ones = count % 10
        if (11...14).contains(tens) { return .many }
        switch ones {
        case 1:     return .one
        case 2...4: return .few
        default:    return .many
        }
    }

    static func text(_ count: Int) -> String {
        guard count > 0 else { return L("Expires today") }
        switch form(of: count, in: Localizer.shared.language.resolved) {
        case .one:  return L("One|%d day left", count)
        case .few:  return L("Few|%d days left", count)
        case .many: return L("Many|%d days left", count)
        }
    }

    /// The word under the number alone: "3" over "days".
    static func unit(_ count: Int) -> String {
        switch form(of: count, in: Localizer.shared.language.resolved) {
        case .one:  return L("One|day")
        case .few:  return L("Few|days")
        case .many: return L("Many|days")
        }
    }

    static func expired(_ count: Int) -> String {
        switch form(of: count, in: Localizer.shared.language.resolved) {
        case .one:  return L("One|%d app has expired", count)
        case .few:  return L("Few|%d apps have expired", count)
        case .many: return L("Many|%d apps have expired", count)
        }
    }
}
