import BackgroundTasks
import SwiftUI
import UserNotifications

// MARK: - When

/// When the apps are renewed with nobody asking. Static, so it's tested
/// without a device.
enum AutoRenewalPolicy {
    /// An app is due once it has this long left: most of a free Apple ID's
    /// seven days are still to come after a renewal, and there are days of
    /// further attempts if one fails.
    static let window: TimeInterval = 4 * 86_400
    /// How long a failed attempt waits before the next.
    static let pause: TimeInterval = 4 * 3_600
    /// The same after Apple turned a sign-in down: asking again and again can
    /// get an Apple ID locked.
    static let pauseAfterSignIn: TimeInterval = 12 * 3_600

    /// Apps already expired are due too: a new profile opens them again.
    static func isDue(_ record: RenewalRecord, now: Date) -> Bool {
        guard let expires = record.expires else { return false }
        return expires.timeIntervalSince(now) <= window
    }

    /// When to try next: as the first app comes due, an hour from now at the
    /// soonest. Nil with nothing to renew.
    static func nextAttempt(for records: [RenewalRecord], now: Date, notBefore: Date?) -> Date? {
        guard let first = records.compactMap(\.expires).min() else { return nil }
        return max(first.addingTimeInterval(-window), now.addingTimeInterval(3_600), notBefore ?? .distantPast)
    }
}

// MARK: - Renewing

/// Renews the apps by itself: when the app is opened, and in the background
/// when iOS lets it, which it doesn't promise to do.
///
/// Such a run only ever installs a new provisioning profile. It never signs or
/// installs an app, this one included, and never makes or revokes a
/// certificate: whatever needs that waits for the user, who's told so
/// (`Engine.refreshInstalledApp`, `allowsReinstall`). Nor does it start a VPN or
/// ask for anything: this iPhone has to be in reach as it is.
@MainActor
final class AutoRenewal: ObservableObject {
    static let shared = AutoRenewal()

    /// UserDefaults key of Settings' switch; on until turned off.
    nonisolated static let enabledKey = "autoRenewal"

    /// How the last run went, for Settings.
    struct Report: Codable, Equatable {
        let date: Date
        let renewed: Int
        /// Why not all of it worked, as it's shown.
        let problem: String?
    }

    /// What a run that stopped needs the user for.
    private enum Need: String {
        case connection, signIn, attention
    }

    @Published private(set) var last: Report?

    /// True while a run works, so what it needs is kept up in the background.
    private(set) var isHolding = false

    private let defaults = UserDefaults.standard
    private static let reportKey = "autoRenewal.last"
    private static let notBeforeKey = "autoRenewal.notBefore"
    private static let needsSignInKey = "autoRenewal.needsSignIn"
    private static let notifiedKey = "autoRenewal.notified"

    private var engine: Engine { Engine.shared }
    private var manager: SideloadedAppsManager { SideloadedAppsManager.shared }

    private init() {
        last = defaults.data(forKey: Self.reportKey).flatMap { try? JSONDecoder().decode(Report.self, from: $0) }
    }

    nonisolated static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    // MARK: Starting

    /// Takes on the background tasks and watches the app come and go. Once, as
    /// the app launches: iOS accepts no task handlers later.
    func start() {
        for identifier in Self.taskIdentifiers {
            _ = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
                MainActor.assumeIsolated { AutoRenewal.shared.run(task) }
            }
        }
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in await AutoRenewal.shared.appOpened() }
        }
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in AutoRenewal.shared.schedule() }
        }
    }

    /// Settings' switch was turned.
    func settingChanged() {
        schedule()
        guard Self.isEnabled else { return }
        Task { await appOpened() }
    }

    /// An Apple ID signed in: whatever kept the runs waiting for that is over.
    func signedIn() {
        guard defaults.bool(forKey: Self.needsSignInKey) else { return }
        defaults.removeObject(forKey: Self.needsSignInKey)
        defaults.removeObject(forKey: Self.notBeforeKey)
    }

    /// Leaves whatever opening the app was for a moment to begin first.
    private func appOpened() async {
        try? await Task.sleep(for: .seconds(3))
        guard UIApplication.shared.applicationState == .active else { return }
        await renewIfDue(inBackground: false)
    }

    // MARK: Background tasks

    /// This app's two in Info.plist, by how they end: a signing tool can have
    /// changed the bundle ID they begin with.
    private nonisolated static let refreshSuffix = ".renew.refresh"
    private nonisolated static let processingSuffix = ".renew.processing"
    private static let taskIdentifiers: [String] = {
        let all = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String] ?? []
        return all.filter { $0.hasSuffix(refreshSuffix) || $0.hasSuffix(processingSuffix) }
    }()

    /// Asks iOS for the next run, in place of the one asked for before. It
    /// decides when, and whether.
    func schedule() {
        let next = Self.isEnabled
            ? AutoRenewalPolicy.nextAttempt(for: RenewalStore.known(), now: Date(), notBefore: notBefore) : nil
        for identifier in Self.taskIdentifiers {
            guard let next else {
                BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
                continue
            }
            // Submitting can take a moment, so not on the main thread.
            Task.detached(priority: .utility) { Self.submit(identifier, earliest: next) }
        }
    }

    private nonisolated static func submit(_ identifier: String, earliest: Date) {
        let request: BGTaskRequest
        if identifier.hasSuffix(processingSuffix) {
            let processing = BGProcessingTaskRequest(identifier: identifier)
            processing.requiresNetworkConnectivity = true
            request = processing
        } else {
            request = BGAppRefreshTaskRequest(identifier: identifier)
        }
        request.earliestBeginDate = earliest
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            let ns = error as NSError
            Engine.shared.log("Automatic renewal: iOS took no background task (\(ns.domain) \(ns.code)).")
        }
    }

    /// A background task iOS started, completed exactly once.
    @MainActor
    private final class Running {
        private var task: BGTask?
        init(_ task: BGTask) { self.task = task }

        func complete(_ success: Bool) {
            task?.setTaskCompleted(success: success)
            task = nil
        }
    }

    private func run(_ task: BGTask) {
        let running = Running(task)
        // The next one first, in case iOS ends the app during this one.
        schedule()
        let inBackground = UIApplication.shared.applicationState == .background
        let work = Task { await renewIfDue(inBackground: inBackground) }
        task.expirationHandler = {
            Task { @MainActor in
                work.cancel()
                AutoRenewal.shared.stop()
                running.complete(false)
            }
        }
        Task {
            await work.value
            running.complete(true)
        }
    }

    /// iOS wants the time back: ends the run after the app it's on.
    private func stop() {
        guard isHolding else { return }
        manager.cancelRefresh()
    }

    // MARK: One run

    private var notBefore: Date? { defaults.object(forKey: Self.notBeforeKey) as? Date }

    /// Nothing else is going on, and everything a run needs was set up by hand
    /// before.
    private var canRun: Bool {
        guard Self.isEnabled, !isHolding, !Engine.runsInLiveContainer,
              defaults.bool(forKey: SetupView.acceptedTermsKey),
              engine.hasPairingFile, !engine.signsWithImportedCertificate,
              !engine.normalizedAppleID.isEmpty, !engine.applePassword.isEmpty else { return false }
        guard !engine.isRunning, !engine.isImportingIPA, !engine.savedAccountInUse,
              engine.pendingLink == nil, engine.customizeRequest == nil else { return false }
        return !manager.isWorking && !manager.isRefreshing && SelfResign.recovery == .none
    }

    private func renewIfDue(inBackground: Bool) async {
        let now = Date()
        guard canRun, (notBefore ?? .distantPast) <= now,
              // Asked before, Apple would only want a code again.
              !(inBackground && defaults.bool(forKey: Self.needsSignInKey)),
              RenewalStore.known().contains(where: { AutoRenewalPolicy.isDue($0, now: now) }) else { return }
        isHolding = true
        defer {
            isHolding = false
            schedule()
        }
        guard await isInReach() else {
            // In front, the Apps screen says what to turn on.
            if inBackground, !Task.isCancelled {
                finish(renewed: 0, need: .connection,
                       problem: L("This iPhone couldn't be reached: Wi-Fi or Loopback is off."))
            }
            return
        }
        guard !Task.isCancelled, !manager.isWorking, !manager.isRefreshing, !engine.isRunning else { return }
        engine.log("=== Automatic renewal (\(inBackground ? "background" : "app opened")) ===")

        let questions: Task<Void, Never>? = inBackground ? Task { await cancelQuestions() } : nil
        defer { questions?.cancel() }
        do {
            guard let outcome = try await manager.renewQuietly({ AutoRenewalPolicy.isDue($0, now: now) }) else {
                return
            }
            report(outcome, inBackground: inBackground)
        } catch is CancellationError {
            // iOS wanted the time back before anything was renewed.
        } catch {
            finish(renewed: 0, need: .connection,
                   problem: (error as? LocalizedError)?.errorDescription ?? String(describing: error))
        }
    }

    private func report(_ outcome: SideloadedAppsManager.RefreshOutcome, inBackground: Bool) {
        if Task.isCancelled {
            finish(renewed: outcome.refreshed, need: nil, problem: L("iOS stopped it before it was done."))
        } else if outcome.stoppedAtSignIn {
            let asked = inBackground && defaults.bool(forKey: Self.needsSignInKey)
            finish(renewed: 0, need: .signIn,
                   problem: asked ? L("Apple is asking you to sign in again.") : outcome.failure)
        } else if let failure = outcome.failure {
            finish(renewed: 0, need: .attention, problem: failure)
        } else {
            let failed = outcome.jobs.compactMap { job -> String? in
                if case .failed(let reason) = job.state { return reason }
                return nil
            }
            finish(renewed: outcome.refreshed, need: failed.isEmpty ? nil : .attention, problem: failed.first)
        }
    }

    /// Whether this iPhone answers with nothing turned on for it. The tunnel
    /// takes a few seconds to come back when iOS has just started the app.
    private func isInReach() async -> Bool {
        for attempt in 0..<6 {
            if attempt > 0 { try? await Task.sleep(for: .seconds(1)) }
            if Task.isCancelled { return false }
            await engine.settleNetworkStatus()
            if engine.readsDeviceQuietly { return true }
        }
        return false
    }

    /// Turns down a code or team question that comes up with nobody there, and
    /// makes the next runs wait until the user has signed in.
    private func cancelQuestions() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(500))
            guard UIApplication.shared.applicationState == .background else { continue }
            let phase = engine.twoFactor
            let question = engine.teamQuestion
            guard phase?.isAsking == true || question != nil else { continue }
            defaults.set(true, forKey: Self.needsSignInKey)
            if let phase { engine.cancelTwoFactor(phase) }
            if let question { engine.cancelTeamQuestion(question) }
        }
    }

    // MARK: How it went

    private func finish(renewed: Int, need: Need?, problem: String?) {
        let report = Report(date: Date(), renewed: renewed, problem: problem)
        last = report
        if let data = try? JSONEncoder().encode(report) { defaults.set(data, forKey: Self.reportKey) }
        engine.log("Automatic renewal: \(renewed) renewed\(problem.map { ", stopped: " + $0 } ?? "").")
        guard let problem else {
            defaults.removeObject(forKey: Self.notBeforeKey)
            return
        }
        let pause = need == .signIn ? AutoRenewalPolicy.pauseAfterSignIn : AutoRenewalPolicy.pause
        defaults.set(Date().addingTimeInterval(pause), forKey: Self.notBeforeKey)
        if let need { notify(need, problem) }
    }

    /// Says so when the user isn't looking, once a day for each reason.
    private func notify(_ need: Need, _ problem: String) {
        guard UIApplication.shared.applicationState != .active else { return }
        var notified = defaults.dictionary(forKey: Self.notifiedKey) as? [String: Date] ?? [:]
        if let before = notified[need.rawValue], Date().timeIntervalSince(before) < 20 * 3_600 { return }
        notified[need.rawValue] = Date()
        defaults.set(notified, forKey: Self.notifiedKey)

        let content = UNMutableNotificationContent()
        content.title = L("Your apps weren't renewed")
        switch need {
        case .connection: content.body = L("Turn on Wi-Fi and Loopback, then open Pocket Store.")
        case .signIn:     content.body = L("Apple wants you to sign in again. Open Pocket Store and tap Renew all.")
        case .attention:  content.body = problem
        }
        content.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "auto-renewal-\(need.rawValue)", content: content, trigger: nil))
    }
}

// MARK: - Settings

/// Settings' renewal rows: the switch and how the last run went, the reminder,
/// and the Shortcuts automation, which iOS keeps to better.
struct RenewalSection: View {
    @Environment(Engine.self) private var engine
    @EnvironmentObject private var loc: Localizer
    @ObservedObject private var auto = AutoRenewal.shared
    @AppStorage(AutoRenewal.enabledKey) private var renewsItself = true
    @AppStorage(RenewalReminder.enabledKey) private var reminds = true
    /// True once iOS has been told not to show this app's notifications.
    @State private var notificationsRefused = false

    var body: some View {
        Section {
            Toggle(L("Renew automatically"), isOn: $renewsItself)
                .onChange(of: renewsItself) { _, _ in
                    auto.settingChanged()
                    askForNotifications()
                }
            if renewsItself, let last = auto.last { row(for: last) }
            if renewsItself, UIApplication.shared.backgroundRefreshStatus != .available {
                warning(L("Background App Refresh is off for Pocket Store, so it only renews when you open it. Turn it on in the Settings app."))
            }
            Toggle(L("Remind me 2 days before"), isOn: $reminds)
                .onChange(of: reminds) { _, _ in askForNotifications() }
            if notificationsRefused, reminds || renewsItself {
                warning(L("Notifications are off for Pocket Store. Turn them on in the Settings app, under Notifications."))
            }
            Button {
                engine.showGuide(Guides.refreshDaily(needsLoopback: !engine.pairingOpensDirectly))
            } label: {
                Label(L("Every day through Shortcuts"), systemImage: "clock.arrow.circlepath")
            }
            .disabled(engine.isRunning)
        } header: {
            Text(L("Renewal"))
        } footer: {
            Text(L("With 4 days or less left, Pocket Store renews the apps when you open it and tries to in the background. iOS decides when that runs, and doesn't promise it will. It needs Wi-Fi and Loopback on, and doesn't work after you swipe the app away. An automation in Shortcuts is more reliable."))
        }
        .task { notificationsRefused = await RenewalReminder.isRefused() }
    }

    private func row(for report: AutoRenewal.Report) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L("Last run: %@", report.date.formatted(
                Date.FormatStyle(date: .abbreviated, time: .shortened).locale(Localizer.locale))))
            if let problem = report.problem {
                Text(problem).foregroundStyle(Theme.warning)
            } else {
                Text(L("Apps renewed: %d", report.renewed))
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle")
            .font(.footnote)
            .foregroundStyle(Theme.warning)
    }

    private func askForNotifications() {
        Task {
            await RenewalReminder.start()
            notificationsRefused = await RenewalReminder.isRefused()
        }
    }
}
