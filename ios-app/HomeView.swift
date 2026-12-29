import SwiftUI

// MARK: - What the grid shows

/// The Apps screen's icons: what is installed, and what the sources offer
/// beside it. Static, so it's tested without a device.
enum HomeGrid {
    struct Tile: Identifiable, Equatable {
        let id: String
        let name: String
        /// What is on this iPhone; nil for an app only a source has.
        let record: RenewalRecord?
        /// The source's app it is; nil for one no source here has.
        let listing: SourceListing?

        var isInstalled: Bool { record != nil }
        var hasUpdate: Bool { isInstalled && listing?.hasUpdate == true }
        /// False for a source's app with no version this iPhone's iOS takes.
        var runsHere: Bool { isInstalled || listing?.app.latest?.runsHere == true }
    }

    struct Content: Equatable {
        var installed: [Tile] = []
        var available: [Tile] = []
    }

    /// `mine` are the apps this app keeps alive. `others`, sideloaded by
    /// something else, show only where a source here has them, so that tapping
    /// one isn't taken for a first install.
    static func content(mine: [RenewalRecord], others: [RenewalRecord],
                        listings: [SourceListing]) -> Content {
        let offered = newest(of: listings)
        func matches(_ record: RenewalRecord) -> [SourceListing] {
            offered.filter {
                ProfileMatcher.installed(record.bundleID, isBuiltFrom: $0.app.bundleIdentifier, teamID: nil)
            }
        }

        var content = Content()
        var taken = Set<String>()
        let known = mine.map { ($0, true) } + others.map { ($0, false) }
        for (record, isMine) in known {
            let found = matches(record)
            guard isMine || !found.isEmpty else { continue }
            // Builds that share a bundle ID replace each other, so none of
            // them is offered beside the one installed.
            taken.formUnion(found.map(\.id))
            let listing = found.first { $0.app.name == record.name } ?? found.first
            content.installed.append(Tile(id: "installed|" + record.bundleID, name: record.name,
                                          record: record, listing: listing))
        }
        content.installed.sort(by: runsOutFirst)
        content.available = offered.filter { !taken.contains($0.id) }
            .map { Tile(id: $0.id, name: $0.app.name, record: nil, listing: $0) }
        return content
    }

    // MARK: Search

    /// The tiles of `content` that `text` finds by the app's name, its
    /// developer or its bundle ID, those found by the name first. Every word of
    /// it has to be there, in any order; case and accents don't matter.
    static func search(_ content: Content, for text: String) -> Content {
        let words = text.split(whereSeparator: \.isWhitespace).map { plain(String($0)) }
        guard !words.isEmpty else { return content }
        return Content(installed: found(in: content.installed, words),
                       available: found(in: content.available, words))
    }

    /// What the search field shows under it: every app `text` finds, the
    /// installed ones first. Those have their own place on the screen as well,
    /// so here they go by another id.
    static func results(_ content: Content, for text: String) -> [Tile] {
        let found = search(content, for: text)
        return found.installed.map {
            Tile(id: "found|" + $0.id, name: $0.name, record: $0.record, listing: $0.listing)
        } + found.available
    }

    private static func found(in tiles: [Tile], _ words: [String]) -> [Tile] {
        var byName: [Tile] = []
        var byRest: [Tile] = []
        for tile in tiles {
            let names = [tile.name, tile.listing?.app.name ?? ""].map(plain)
            if words.allSatisfy({ word in names.contains { $0.contains(word) } }) {
                byName.append(tile)
                continue
            }
            let developer = plain(tile.listing?.app.developerName ?? "")
            let ids = [tile.record?.bundleID ?? "", tile.listing?.app.bundleIdentifier ?? ""].map(plain)
            let isFound = words.allSatisfy { word in
                if names.contains(where: { $0.contains(word) }) || developer.contains(word) { return true }
                // A letter or two is in nearly every bundle ID.
                return word.count > 2 && ids.contains { $0.contains(word) }
            }
            if isFound { byRest.append(tile) }
        }
        return byName + byRest
    }

    private static func plain(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    /// One listing for each app, where several sources have it: the newest
    /// version this iPhone's iOS takes. Apps with nothing but betas are left
    /// to the Sources tab.
    private static func newest(of listings: [SourceListing]) -> [SourceListing] {
        var order: [String] = []
        var best: [String: SourceListing] = [:]
        for listing in listings {
            guard let version = listing.app.latest else { continue }
            let key = listing.app.bundleIdentifier + "|" + listing.app.name.lowercased()
            guard let current = best[key], let held = current.app.latest else {
                order.append(key)
                best[key] = listing
                continue
            }
            let isBetter = version.runsHere == held.runsHere
                ? UpdateChecker.isNewer(version.version, than: held.version)
                : version.runsHere
            if isBetter { best[key] = listing }
        }
        return order.compactMap { best[$0] }
    }

    private static func runsOutFirst(_ lhs: Tile, _ rhs: Tile) -> Bool {
        let left = lhs.record?.expires ?? .distantFuture
        let right = rhs.record?.expires ?? .distantFuture
        if left != right { return left < right }
        return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
    }
}

// MARK: - Screen

/// The Apps tab: how long the apps have left with one button to renew them
/// all, then their icons, then the icons of the apps the sources offer. A tap
/// on one of those installs it.
struct HomeView: View {
    @Environment(Engine.self) private var engine
    /// Observed so labels redraw when the language changes.
    @EnvironmentObject private var loc: Localizer
    @ObservedObject var manager: SideloadedAppsManager
    @ObservedObject var sources: SourcesManager
    /// Brings the Sources tab forward.
    let openSources: () -> Void

    /// The installed app whose sheet is up.
    @State private var selected: HomeGrid.Tile?
    /// What the sheet's button does once it's gone: popups come up under a
    /// sheet, so nothing starts while it's still there.
    @State private var afterSheet: (() -> Void)?
    /// The source's app whose page is open.
    @State private var opened: SourceListing?
    /// The tile the open page or sheet grew out of.
    @State private var openedFrom = ""
    @State private var showImporter = false
    /// What the search field holds.
    @State private var searchText = ""
    /// True once something was searched for: icons that come back then do so at
    /// once, not one after another.
    @State private var hasSearched = false
    @FocusState private var isTyping: Bool
    /// The app an install has just put here, for the bar to say so a moment.
    @State private var justInstalled: String?
    @Namespace private var icons
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Read so the days are counted again when the app comes back.
        let _ = engine.foregroundVisits
        let mine = records
        let content = HomeGrid.content(mine: mine, others: others, listings: listings)
        let offered = isSearching ? HomeGrid.results(content, for: searchText) : content.available
        NavigationStack {
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        page(mine: mine, installed: content.installed, offered: offered)
                    }
                    .padding(20)
                    .pageColumn()
                    .animation(.smooth(duration: 0.35), value: content)
                    .animation(.smooth(duration: 0.3), value: offered)
                    .animation(.smooth(duration: 0.3), value: engine.reach)
                }
                .scrollDismissesKeyboard(.immediately)
                // Up to the top of the screen, so what's found shows above the
                // keyboard, once that is on its way.
                .onChange(of: isTyping) { _, typing in
                    guard typing else { return }
                    Task {
                        try? await Task.sleep(for: .milliseconds(250))
                        guard isTyping else { return }
                        withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) {
                            scroll.scrollTo(Self.searchID, anchor: .top)
                        }
                    }
                }
            }
            .background(AppBackground())
            .onChange(of: isSearching) { _, searching in
                if searching { hasSearched = true }
            }
            .refreshable {
                manager.load(quiet: true)
                await sources.refresh()
            }
            .navigationTitle(L("Apps"))
            .toolbar { ToolbarItem(placement: .topBarTrailing) { addMenu } }
            .navigationDestination(item: $opened) {
                SourceAppView(listing: $0, manager: sources)
                    .zoomDestination(openedFrom, in: icons)
            }
            .safeAreaInset(edge: .bottom) {
                if isInstalling {
                    InstallBar()
                        .padding(.horizontal, 16)
                        .padding(.bottom, 8)
                        .transition(barTransition)
                } else if let justInstalled {
                    InstalledBar(name: justInstalled)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 8)
                        .transition(barTransition)
                }
            }
            .animation(.snappy(duration: 0.35), value: isInstalling)
            .animation(.snappy(duration: 0.35), value: justInstalled)
            .sensoryFeedback(.success, trigger: justInstalled) { _, name in name != nil }
        }
        .sheet(item: $selected, onDismiss: runAfterSheet) { tile in
            InstalledAppSheet(tile: tile, ipa: ipa(of: tile),
                              canRenew: canRenew(tile), isBusy: isBusy,
                              onRenew: { close { manager.renew(bundleID: tile.record?.bundleID) } },
                              onUpdate: { close { install(tile) } },
                              onDetails: { close { open(tile) } })
                .zoomSheet(tile.id, in: icons)
        }
        .sheet(isPresented: $showImporter) {
            FileImporterRepresentableView(allowedContentTypes: [.ipa]) { urls in
                showImporter = false
                guard let url = urls.first else { return }   // empty means cancelled
                Task {
                    // The Customize sheet can't come up while this one leaves.
                    try? await Task.sleep(for: .milliseconds(600))
                    _ = engine.open(url)
                }
            }
            .ignoresSafeArea()
        }
        .onAppear { manager.autoLoadMine() }
        .task {
            await RenewalReminder.start()
            await sources.refreshMissing()
        }
        .onChange(of: engine.deviceReachable) { _, reachable in
            if reachable { manager.autoLoadMine() }
        }
        .onChange(of: engine.isRunning) { _, running in
            guard !running else { return }
            sources.installEnded()
            if engine.finished {
                manager.load(quiet: true)
                celebrate()
            }
        }
        .onChange(of: engine.lastError) { _, error in
            if error != nil { sources.installEnded() }
        }
    }

    // MARK: Data

    /// The apps to keep alive: as just read, or as last read before that.
    private var records: [RenewalRecord] {
        manager.hasLoaded ? manager.mine.map { RenewalRecord($0) } : RenewalStore.known()
    }

    /// What other tools put on this iPhone.
    private var others: [RenewalRecord] {
        let mine = Set(manager.mine.map(\.id))
        return manager.entries.filter { !mine.contains($0.id) }.map { RenewalRecord($0) }
    }

    private var listings: [SourceListing] { sources.listings(installed: manager.entries) }

    /// The .ipa a tile's app was installed from, for its icon.
    private func ipa(of tile: HomeGrid.Tile) -> URL? {
        guard let id = tile.record?.bundleID else { return nil }
        return manager.job(for: id)?.ipa
    }

    private func canRenew(_ tile: HomeGrid.Tile) -> Bool {
        guard let id = tile.record?.bundleID else { return false }
        // Before the device is read, renewing reads it first.
        return !manager.hasLoaded || manager.job(for: id) != nil
    }

    private var isInstalling: Bool { engine.isRunning || engine.isImportingIPA }
    private var isBusy: Bool { isInstalling || manager.isRefreshing || manager.isWorking }

    /// The search as it's shown and as it counts, without the spaces around it.
    private var query: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isSearching: Bool { !query.isEmpty }

    // MARK: Actions

    private func tap(_ tile: HomeGrid.Tile) {
        isTyping = false
        if tile.isInstalled {
            selected = tile
        } else {
            install(tile)
        }
    }

    /// Installs what the tile's source has, the newest version this iPhone's
    /// iOS takes. With none, its page says which iOS it needs.
    private func install(_ tile: HomeGrid.Tile) {
        guard let listing = tile.listing, !isInstalling, !manager.isRefreshing else { return }
        guard listing.app.latest?.runsHere == true else {
            open(tile)
            return
        }
        // Said before the download, which would be for nothing.
        guard engine.signsWithImportedCertificate
                || (!engine.normalizedAppleID.isEmpty && !engine.applePassword.isEmpty) else {
            engine.showGuide(Guides.account)
            return
        }
        sources.installLatest(listing)
    }

    /// Opens the page of the source's app a tile is.
    private func open(_ tile: HomeGrid.Tile) {
        openedFrom = tile.id
        opened = tile.listing
    }

    /// Says for a moment that the install is done.
    private func celebrate() {
        justInstalled = engine.signedDisplayName ?? L("your app")
        Task {
            try? await Task.sleep(for: .seconds(2.5))
            justInstalled = nil
        }
    }

    /// Closes the installed app's sheet, then does `action`.
    private func close(then action: @escaping () -> Void) {
        afterSheet = action
        selected = nil
    }

    private func runAfterSheet() {
        let action = afterSheet
        afterSheet = nil
        action?()
    }

    // MARK: Pieces

    private static let searchID = "search"

    /// The screen from top to bottom. What's above the search field doesn't
    /// change with the search, and the field is always there, so it neither
    /// jumps nor loses the keyboard. `offered` is what goes under it: the
    /// sources' apps, or whatever the search finds.
    @ViewBuilder
    private func page(mine: [RenewalRecord], installed: [HomeGrid.Tile],
                      offered: [HomeGrid.Tile]) -> some View {
        SystemVersionLabel(version: engine.osVersionText)
            .padding(.bottom, -8)
        RenewalCard(manager: manager, records: mine)
        if engine.showsConnectionNote {
            PanelCard { ConnectionNote() }
        }
        if !installed.isEmpty {
            VStack(alignment: .leading, spacing: 16) {
                heading(L("On this iPhone"))
                grid(installed)
            }
        }
        VStack(alignment: .leading, spacing: 16) {
            heading(isSearching ? L("Search results") : L("From your sources"))
            searchField
            VStack(alignment: .leading, spacing: 16) {
                if !offered.isEmpty {
                    grid(offered)
                } else if !isSearching, sources.urls.isEmpty {
                    noSources
                } else if sources.isRefreshing {
                    ProgressView().frame(maxWidth: .infinity)
                } else if isSearching {
                    nothingFound.transition(.opacity)
                }
            }
            // Room to stay at the top of the screen with few apps under it.
            .frame(minHeight: isTyping || isSearching ? 480 : nil, alignment: .top)
        }
        .id(Self.searchID)
    }

    /// How the bar at the foot comes and goes.
    private var barTransition: AnyTransition {
        guard !reduceMotion else { return AnyTransition.opacity }
        return AnyTransition.move(edge: .bottom).combined(with: AnyTransition.opacity)
    }

    private var addMenu: some View {
        Menu {
            Button { showImporter = true } label: {
                Label(L("Choose an .ipa file"), systemImage: "doc")
            }
            .disabled(isBusy)
            Button(action: openSources) {
                Label(L("Add a source"), systemImage: "link")
            }
        } label: {
            Image(systemName: "plus")
        }
        .accessibilityLabel(L("Add an app"))
    }

    /// As many icons to a row as fit, four on an iPhone.
    private static let columns = [GridItem(.adaptive(minimum: 68), spacing: 16, alignment: .top)]

    private func heading(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .contentTransition(.opacity)
            .accessibilityAddTraits(.isHeader)
    }

    private func grid(_ tiles: [HomeGrid.Tile]) -> some View {
        LazyVGrid(columns: Self.columns, spacing: 20) {
            ForEach(Array(tiles.enumerated()), id: \.element.id) { index, tile in
                Button { tap(tile) } label: {
                    HomeTileView(tile: tile, ipa: ipa(of: tile), activity: activity(of: tile),
                                 icons: icons)
                }
                .buttonStyle(HomeTileStyle(), sound: .tap)
                .contextMenu { menu(for: tile) }
                .modifier(TileEntrance(index: hasSearched ? 0 : index))
            }
        }
    }

    @ViewBuilder
    private func menu(for tile: HomeGrid.Tile) -> some View {
        if tile.isInstalled, canRenew(tile) {
            Button { manager.renew(bundleID: tile.record?.bundleID) } label: {
                Label(L("Renew"), systemImage: "arrow.clockwise")
            }
            .disabled(isBusy)
        }
        if tile.listing != nil {
            if tile.hasUpdate || !tile.isInstalled, tile.runsHere {
                Button { install(tile) } label: {
                    Label(tile.isInstalled ? L("Update") : L("Install"), systemImage: "arrow.down.circle")
                }
                .disabled(isBusy)
            }
            Button { open(tile) } label: {
                Label(L("Details"), systemImage: "info.circle")
            }
        }
    }

    /// What is under way for a tile's app, drawn on its icon.
    private func activity(of tile: HomeGrid.Tile) -> HomeTileView.Activity? {
        if isInstalling, let id = sources.installingID, tile.listing?.id == id {
            if engine.isImportingIPA {
                if case .fraction(let done)? = engine.importProgress { return .fraction(done) }
                return .working
            }
            return .fraction(engine.overallProgress)
        }
        guard manager.isRefreshing, let id = tile.record?.bundleID,
              let job = manager.jobs.first(where: { $0.bundleID == id }) else { return nil }
        switch job.state {
        case .pending: return .waiting
        case .working: return .working
        case .done, .failed: return nil
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(isTyping ? Theme.accent : Theme.muted)
                .animation(.smooth(duration: 0.2), value: isTyping)
                .accessibilityHidden(true)
            TextField(L("Search apps"), text: $searchText)
                .textFieldStyle(.plain)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($isTyping)
                // Room for the button, which is laid over the field so its
                // 44 points don't make the field taller.
                .padding(.trailing, 24)
        }
        .fieldBackground()
        // Opaque, so the page's grid doesn't run through the text.
        .background(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous).fill(Theme.card))
        .overlay(alignment: .trailing) {
            if !searchText.isEmpty {
                Button { searchText = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Theme.muted)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain, sound: .tap)
                .accessibilityLabel(L("Clear"))
                .transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.2), value: searchText.isEmpty)
    }

    /// In place of the icons when the search finds none.
    private var nothingFound: some View {
        VStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.title2.weight(.semibold))
                .foregroundStyle(Theme.muted)
                .accessibilityHidden(true)
            Text(L("Nothing found for “%@”.", query))
                .font(.headline)
            Text(L("Search looks at the name, the developer and the bundle ID. The app may be in a source you haven't added."))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: openSources) {
                Label(L("Add a source"), systemImage: "plus")
                    .font(.subheadline.weight(.medium))
            }
            .buttonStyle(SecondaryButtonStyle(), sound: .tap)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.top, 24)
    }

    private var noSources: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Add a source and its apps show up here."))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button(action: openSources) {
                Label(L("Add a source"), systemImage: "plus")
                    .font(.subheadline.weight(.medium))
            }
            .buttonStyle(SecondaryButtonStyle(), sound: .tap)
        }
    }
}

/// The iOS this iPhone runs, under the screen's title.
private struct SystemVersionLabel: View {
    let version: String

    var body: some View {
        (Text(verbatim: "iOS ").foregroundStyle(Theme.ink)
            + Text(verbatim: version).foregroundStyle(Theme.accent))
            .font(.title3.weight(.semibold))
            .monospacedDigit()
            .accessibilityElement(children: .combine)
    }
}

// MARK: - Renewal

/// How long the apps have left, the button that renews them all, and how the
/// last renewal went.
private struct RenewalCard: View {
    @Environment(Engine.self) private var engine
    @EnvironmentObject private var loc: Localizer
    @ObservedObject var manager: SideloadedAppsManager
    let records: [RenewalRecord]

    /// True for a moment after every app was renewed.
    @State private var succeeded = false

    private var state: RenewalState { RenewalState.of(records) }

    var body: some View {
        PanelCard {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 16) {
                    RenewalRing(phase: phase)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title)
                            .font(.headline)
                            .foregroundStyle(tint)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(detail)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .contentTransition(.opacity)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(spoken)
                action
                if !manager.isRefreshing { failures }
            }
            .animation(.smooth(duration: 0.3), value: manager.isRefreshing)
            .animation(.smooth(duration: 0.3), value: manager.isWorking)
            .animation(.smooth(duration: 0.3), value: succeeded)
        }
        .onChange(of: manager.isRefreshing) { was, isRefreshing in
            guard was, !isRefreshing, !manager.jobs.isEmpty,
                  manager.jobs.allSatisfy({ $0.state == .done }) else { return }
            succeeded = true
            Task {
                try? await Task.sleep(for: .seconds(2.5))
                succeeded = false
            }
        }
        .sensoryFeedback(.success, trigger: succeeded) { _, now in now }
        .sensoryFeedback(.error, trigger: manager.isRefreshing) { was, now in
            was && !now && manager.jobs.contains { reason(of: $0) != nil }
        }
    }

    /// What the ring shows.
    private var phase: RenewalRing.Phase {
        if manager.isRefreshing {
            let done = manager.jobs.filter { $0.state != .pending && $0.state != .working }.count
            let current = min(max(engine.installProgress, 0), 1)
            let total = Double(max(manager.jobs.count, 1))
            // The last app's progress is still there as the next one starts.
            let partial = current < 1 ? current : 0
            return .renewing(min((Double(done) + partial) / total, 1))
        }
        if succeeded { return .done }
        switch state {
        case .nothing:           return .empty
        case .expired:           return .expired
        case .days(let days, _): return .days(days)
        }
    }

    private var title: String {
        if manager.isRefreshing { return L("Renewing") }
        if succeeded { return L("Renewed") }
        switch state {
        case .nothing:            return L("Nothing to renew yet")
        case .expired(let count): return DaysLeft.expired(count)
        case .days(let days, _):  return days <= 2 ? L("Time to renew") : L("Your apps are fine")
        }
    }

    private var spoken: String {
        if !manager.isRefreshing, !succeeded, case .days(let days, _) = state {
            return "\(DaysLeft.text(days)). \(detail)"
        }
        return "\(title). \(detail)"
    }

    private var detail: String {
        if manager.isRefreshing { return manager.refreshStatus ?? L("Getting ready") }
        switch state {
        case .nothing:
            return L("Apps you install here open for 7 days, then need renewing.")
        case .expired:
            return L("Renew to open them again. Their data is safe.")
        case .days(_, let first):
            let date = (first.expires ?? Date()).formatted(
                Date.FormatStyle(date: .abbreviated, time: .omitted).locale(Localizer.locale))
            return L("%@ is the first, on %@.", first.name, date)
        }
    }

    private var tint: Color {
        if manager.isRefreshing || succeeded { return .primary }
        switch state {
        case .nothing: return .primary
        case .expired: return Theme.negative
        case .days(let days, _): return days <= 2 ? Theme.warning : .primary
        }
    }

    @ViewBuilder
    private var action: some View {
        if manager.isRefreshing {
            // Only the install step reports progress.
            if engine.installProgress > 0, engine.installProgress < 1 {
                InstallProgressBar(progress: engine.installProgress, tint: Theme.accent)
            } else {
                ProgressView().tint(Theme.accent)
            }
            // Replacing this app's own certificate has no halfway to stop at.
            if !manager.isSigningOwnCopy {
                Button(role: .cancel) { manager.cancelRefresh() } label: {
                    Text(L("Cancel")).frame(maxWidth: .infinity)
                }
                .buttonStyle(SecondaryButtonStyle(), sound: .tap)
                .controlSize(.large)
            }
        } else {
            Button { state == .nothing ? manager.load() : manager.renew() } label: {
                if manager.isWorking {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text(L("Reading the device"))
                    }
                } else {
                    Text(state == .nothing ? L("Check this iPhone") : L("Renew all"))
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(manager.isWorking || engine.isRunning || engine.isImportingIPA)
        }
    }

    /// Why an app wasn't renewed, or that all of them were.
    @ViewBuilder
    private var failures: some View {
        let failed = manager.jobs.filter { reason(of: $0) != nil }
        if failed.isEmpty {
            if let summary = manager.refreshSummary {
                Text(summary)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } else {
            ForEach(failed) { job in
                Label("\(job.name): \(reason(of: job) ?? "")", systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(Theme.negative)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Why `job` failed; nil when it didn't.
    private func reason(of job: RefreshJob) -> String? {
        guard case .failed(let reason) = job.state else { return nil }
        return reason
    }
}

/// The days left as a ring that empties over the week, fills as the apps are
/// renewed, and closes green once they are. Moves only when what it shows
/// changes.
private struct RenewalRing: View {
    enum Phase: Equatable {
        case empty, expired, done
        case days(Int)
        case renewing(Double)
    }

    let phase: Phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Drawn in from nothing as the screen first shows.
    @State private var isDrawn = false

    private static let line: CGFloat = 7

    var body: some View {
        ZStack {
            Circle().stroke(Theme.control, lineWidth: Self.line)
            Circle()
                .trim(from: 0, to: isDrawn || reduceMotion ? fraction : 0)
                .stroke(color, style: StrokeStyle(lineWidth: Self.line, lineCap: .round))
                .rotationEffect(.degrees(-90))
            center.transition(centerTransition)
        }
        .padding(Self.line / 2)
        .frame(width: 76, height: 76)
        .animation(.smooth(duration: 0.6), value: phase)
        .onAppear {
            withAnimation(.smooth(duration: 0.9).delay(0.15)) { isDrawn = true }
        }
    }

    private var centerTransition: AnyTransition {
        guard !reduceMotion else { return AnyTransition.opacity }
        return AnyTransition.scale(scale: 0.7).combined(with: AnyTransition.opacity)
    }

    private var fraction: Double {
        switch phase {
        case .empty:               return 0
        case .expired, .done:      return 1
        case .days(let days):      return min(max(Double(days) / 7, 0.04), 1)
        case .renewing(let share): return max(share, 0.04)
        }
    }

    private var color: Color {
        switch phase {
        case .empty, .renewing: return Theme.accent
        case .expired:          return Theme.negative
        case .done:             return Theme.positive
        case .days(let days):   return days <= 2 ? Theme.warning : Theme.accent
        }
    }

    @ViewBuilder
    private var center: some View {
        switch phase {
        case .empty:
            symbol("iphone", Theme.muted)
        case .expired:
            symbol("exclamationmark", Theme.negative)
        case .done:
            symbol("checkmark", Theme.positive)
        case .renewing:
            symbol("arrow.clockwise", Theme.accent)
                .symbolEffect(.pulse, isActive: !reduceMotion)
        case .days(let days):
            VStack(spacing: -2) {
                Text(verbatim: "\(days)")
                    .font(.title2.weight(.semibold))
                    .monospacedDigit()
                    .contentTransition(.numericText(value: Double(days)))
                Text(DaysLeft.unit(days))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(Theme.muted)
            }
        }
    }

    private func symbol(_ name: String, _ color: Color) -> some View {
        Image(systemName: name)
            .font(.title2.weight(.semibold))
            .foregroundStyle(color)
    }
}

// MARK: - Icon tile

/// One icon of the grid, as on the Home Screen: the icon, the name, and for an
/// installed app how long it has left.
private struct HomeTileView: View {
    /// What is under way for the app.
    enum Activity: Equatable {
        case waiting, working
        case fraction(Double)
    }

    let tile: HomeGrid.Tile
    let ipa: URL?
    let activity: Activity?
    /// Where the icon's page and sheet grow out of it.
    let icons: Namespace.ID

    private static let side: CGFloat = 60

    var body: some View {
        VStack(spacing: 6) {
            HomeIcon(tile: tile, ipa: ipa, side: Self.side)
                .overlay { overlay }
                .zoomSource(tile.id, in: icons, cornerRadius: Self.side * 0.225)
                .overlay(alignment: .topTrailing) {
                    if tile.hasUpdate, activity == nil {
                        updateMark.transition(.scale.combined(with: .opacity))
                    }
                }
                .animation(.smooth(duration: 0.25), value: activity == nil)
            VStack(spacing: 2) {
                Text(tile.name)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if let left {
                    Text(left)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(color)
                        .lineLimit(1)
                        .contentTransition(.numericText())
                        .animation(.smooth(duration: 0.4), value: left)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .opacity(tile.runsHere ? 1 : 0.4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    /// "6 d", short enough for the icon's width.
    private var left: String? {
        guard let record = tile.record else { return nil }
        if record.isExpired() { return L("Expired") }
        guard let days = record.daysLeft() else { return nil }
        return days <= 0 ? L("Today") : L("%d d", days)
    }

    private var color: Color {
        guard let record = tile.record, let days = record.daysLeft() else { return Theme.muted }
        if record.isExpired() || days <= 1 { return Theme.negative }
        return days <= 2 ? Theme.warning : Theme.muted
    }

    private var spoken: String {
        guard let record = tile.record else { return L("Install %@", tile.name) }
        if record.isExpired() { return "\(tile.name), \(L("Expired"))" }
        guard let days = record.daysLeft() else { return tile.name }
        return "\(tile.name), \(DaysLeft.text(days))"
    }

    private var updateMark: some View {
        Image(systemName: "arrow.down.circle.fill")
            .font(.system(size: 20))
            .symbolRenderingMode(.palette)
            .foregroundStyle(Theme.onFill, Theme.fill)
            .offset(x: 6, y: -6)
    }

    @ViewBuilder
    private var overlay: some View {
        if let activity {
            ZStack {
                RoundedRectangle(cornerRadius: Self.side * 0.225, style: .continuous)
                    .fill(.black.opacity(0.55))
                switch activity {
                case .waiting:
                    Image(systemName: "clock").foregroundStyle(.white)
                case .working:
                    ProgressView().tint(.white)
                case .fraction(let done):
                    ZStack {
                        Circle().stroke(.white.opacity(0.25), lineWidth: 3)
                        Circle()
                            .trim(from: 0, to: min(max(done, 0.03), 1))
                            .stroke(.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .animation(.smooth(duration: 0.3), value: done)
                    }
                    .frame(width: 28, height: 28)
                }
            }
        }
    }
}

/// An app's icon wherever it can be had: this app's own, one the app ships, its
/// source's, or the one in its .ipa; the icon template otherwise.
private struct HomeIcon: View {
    let tile: HomeGrid.Tile
    let ipa: URL?
    let side: CGFloat

    var body: some View {
        if let asset {
            let shape = RoundedRectangle(cornerRadius: side * 0.225, style: .continuous)
            Group {
                if asset == Self.ownLogo {
                    LogoArt(asset)
                } else {
                    Image(asset).resizable().scaledToFill()
                }
            }
            .frame(width: side, height: side)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Theme.hairline, lineWidth: 1))
        } else if let url = tile.listing?.app.iconURL {
            AppIconView(url: url, fallback: ipa, side: side)
        } else {
            AppIconView(url: ipa, side: side)
        }
    }

    private static let ownLogo = "AppLogo"

    private var asset: String? {
        guard let id = tile.record?.bundleID else { return nil }
        if id == SideloadedAppsManager.ownBundleID { return Self.ownLogo }
        // A source's own icon comes first: a fork can share the bundle ID.
        guard tile.listing?.app.iconURL == nil else { return nil }
        return MyApps.source(of: id).iconImage
    }
}

/// An icon gives under the finger; with Reduce Motion on, it only dims.
private struct HomeTileStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Pressed(configuration: configuration)
    }

    private struct Pressed: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.92 : 1)
                .opacity(configuration.isPressed ? 0.75 : 1)
                .animation(.spring(response: 0.28, dampingFraction: 0.65), value: configuration.isPressed)
        }
    }
}

/// The icons settle in one after another as they first show, and stay put from
/// then on.
private struct TileEntrance: ViewModifier {
    let index: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    /// 30 ms apart, and nothing past the twelfth waits longer than the twelfth.
    private var delay: Double { Double(min(index, 11)) * 0.03 }

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .scaleEffect(shown || reduceMotion ? 1 : 0.8)
            .onAppear {
                guard !shown else { return }
                let animation = reduceMotion
                    ? Animation.easeOut(duration: 0.2)
                    : Animation.spring(response: 0.45, dampingFraction: 0.72).delay(delay)
                withAnimation(animation) { shown = true }
            }
    }
}

// MARK: - Installed app

/// The sheet for an installed app: what it is, how long it has left, and what
/// can be done about it.
private struct InstalledAppSheet: View {
    @EnvironmentObject private var loc: Localizer
    let tile: HomeGrid.Tile
    let ipa: URL?
    let canRenew: Bool
    let isBusy: Bool
    let onRenew: () -> Void
    let onUpdate: () -> Void
    let onDetails: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                VStack(spacing: 12) {
                    HomeIcon(tile: tile, ipa: ipa, side: 80)
                    VStack(spacing: 4) {
                        Text(tile.name)
                            .font(.title2.weight(.semibold))
                            .multilineTextAlignment(.center)
                        Text(status)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                }
                actions
            }
            .padding(24)
            .padding(.top, 8)
            .pageColumn()
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var status: String {
        var parts: [String] = []
        if let version = tile.record?.version, !version.isEmpty { parts.append(L("Version %@", version)) }
        if let record = tile.record {
            if record.isExpired() {
                parts.append(L("Expired"))
            } else if let days = record.daysLeft() {
                parts.append(DaysLeft.text(days))
            }
        }
        return parts.joined(separator: " · ")
    }

    /// The update comes first when there is one: it renews the app as well.
    @ViewBuilder
    private var actions: some View {
        VStack(spacing: 12) {
            if tile.hasUpdate, let update = tile.listing?.update {
                Button(L("Update to %@", update.to), action: onUpdate)
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(isBusy)
                if canRenew {
                    secondary(L("Renew"), action: onRenew).disabled(isBusy)
                }
            } else if canRenew {
                Button(L("Renew"), action: onRenew)
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(isBusy)
            } else {
                Text(L("Pocket Store can't renew this app: something else installed it. Renew it there, or install it again from here."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if tile.listing != nil {
                secondary(L("Details"), action: onDetails)
            }
        }
    }

    private func secondary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).frame(maxWidth: .infinity)
        }
        .buttonStyle(SecondaryButtonStyle(), sound: .tap)
        .controlSize(.large)
    }
}

// MARK: - Install bar

/// Takes the install bar's place for a moment once the app is on.
private struct InstalledBar: View {
    let name: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .font(.title3)
                .foregroundStyle(Theme.positive)
                .symbolEffect(.bounce, value: shown && !reduceMotion)
            Text(L("%@ is installed", name))
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .frame(minHeight: 60)
        .floatingGlass(in: RoundedRectangle(cornerRadius: 30, style: .continuous))
        .accessibilityElement(children: .combine)
        .onAppear { shown = true }
    }
}

/// The install under way, floating over the foot of the grid: the step it's
/// on, how far it has got, and the way to stop it.
private struct InstallBar: View {
    @Environment(Engine.self) private var engine
    @EnvironmentObject private var loc: Localizer
    @State private var confirmingCancel = false

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                InstallProgressBar(progress: progress, tint: Theme.accent)
            }
            Button {
                if engine.isRunning { confirmingCancel = true } else { engine.cancelLinkImport() }
            } label: {
                Image(systemName: "xmark")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain, sound: .tap)
            .disabled(engine.isCancelling)
            .opacity(engine.isCancelling ? 0.4 : 1)
            .accessibilityLabel(L("Cancel"))
        }
        .padding(.leading, 20)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .floatingGlass(in: RoundedRectangle(cornerRadius: 30, style: .continuous))
        .alert(L("Cancel the install?"), isPresented: $confirmingCancel) {
            Button(L("Yes"), role: .destructive) { engine.cancelOneClick() }
            Button(L("No"), role: .cancel) { }
        }
        .onChange(of: engine.isRunning) { _, running in
            // A run that ended by itself leaves nothing to cancel.
            if !running { confirmingCancel = false }
        }
    }

    private var title: String {
        if engine.isRunning {
            return engine.isCancelling ? L("Cancelling") : engine.stepTitle(step)
        }
        // A file copy reports nothing; a download does.
        switch engine.importProgress {
        case .fraction(let done)?:
            return L("Downloading… %d%%", Int(done * 100))
        case .bytes(let count)?:
            return L("Downloading… %@", ByteCountFormatter.string(fromByteCount: count, countStyle: .file))
        case nil:
            return L("Importing…")
        }
    }

    private var progress: Double {
        if engine.isRunning { return engine.overallProgress }
        if case .fraction(let done)? = engine.importProgress { return done }
        return 0
    }

    /// The step in flight, else the last one done.
    private var step: Step {
        Step.allCases.first { engine.stepStates[$0] == .active || engine.stepStates[$0] == .waiting }
            ?? Step.allCases.last { engine.stepStates[$0] == .done }
            ?? .network
    }
}

extension View {
    /// Floats this control over the page: on Liquid Glass from iOS 26, on a
    /// material before. Only for controls, never for content.
    @ViewBuilder
    func floatingGlass<S: Shape>(in shape: S) -> some View {
        if #available(iOS 26.0, *) {
            glassEffect(.regular, in: shape)
        } else {
            background(.regularMaterial, in: shape)
        }
    }
}
