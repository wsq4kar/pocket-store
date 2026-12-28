import Foundation

// MARK: - What SideInstaller installed

/// The apps SideInstaller installed, by the bundle ID they have on the device
/// (isideload's `<bundle id>.<team id>`), so the Apps screen can tell them from apps
/// other tools installed. Each read of the device forgets the ones that are
/// gone.
enum InstalledAppsLedger {
    /// Bundle ID → when SideInstaller installed it.
    private static let key = "installedApps"

    private static func all(_ defaults: UserDefaults) -> [String: Date] {
        defaults.dictionary(forKey: key)?.compactMapValues { $0 as? Date } ?? [:]
    }

    /// The bundle IDs SideInstaller installed.
    static func installed(_ defaults: UserDefaults = .standard) -> Set<String> {
        Set(all(defaults).keys)
    }

    /// Notes an app SideInstaller has just installed. `flush` writes it out at
    /// once, for when this process is about to end (SideInstaller replacing
    /// itself).
    static func record(_ bundleID: String, flush: Bool = false, defaults: UserDefaults = .standard) {
        var apps = all(defaults)
        apps[bundleID] = Date()
        defaults.set(apps, forKey: key)
        if flush { defaults.synchronize() }
    }

    /// Forgets the apps that aren't among `onDevice` any more.
    static func keep(_ onDevice: Set<String>, defaults: UserDefaults = .standard) {
        let apps = all(defaults)
        let kept = apps.filter { onDevice.contains($0.key) }
        if kept.count != apps.count { defaults.set(kept, forKey: key) }
    }
}

/// Which listed apps are SideInstaller's own. Static, so it's tested without
/// a device.
enum MyApps {
    /// The apps SideInstaller recorded installing, and, from before it kept a
    /// record, the ones it holds an IPA for that carry the team suffix its
    /// signing adds.
    static func select(_ entries: [SideloadedAppStatus], recorded: Set<String>,
                       refreshable: [RefreshJob]) -> [SideloadedAppStatus] {
        let signedHere = Set(refreshable.filter { job in
            guard let team = job.teamID, !team.isEmpty else { return false }
            return job.bundleID.hasSuffix("." + team)
        }.map(\.bundleID))
        return entries.filter { recorded.contains($0.id) || signedHere.contains($0.id) }
    }

    /// Whose icon an installed app gets: SideInstaller's builds by their
    /// bundle ID, anything else a custom IPA's plain tile.
    static func source(of bundleID: String) -> InstallSource {
        InstallSource.allCases.first { source in
            source.pairingBundleIDBase.map { bundleID == $0 || bundleID.hasPrefix($0 + ".") } ?? false
        } ?? .custom
    }
}
