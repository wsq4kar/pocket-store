import SwiftUI

// MARK: - Where this copy came from

/// Asked once, before an Apple ID is first typed in: is this copy the owner's
/// own build? This is an unofficial fork, and the source is open, so anyone
/// can publish a copy that sends the Apple ID somewhere else. "No" says why
/// that's a risk, with Back to answer again.
///
/// The first-run setup lays the same pieces out as a page of its own
/// (`SetupView`), with the buttons at its foot.
struct OfficialSourceCheck: View {
    /// Set once the user says the copy is their own build.
    static let defaultsKey = "confirmedOfficialSource"
    /// Where the fork is built.
    static let repositoryURL = URL(string: "https://github.com/wsq4kar/pocket-store")!

    @EnvironmentObject private var loc: Localizer
    @State private var unofficial = false
    let onConfirm: () -> Void

    var body: some View {
        VStack(spacing: 24) {
            if unofficial {
                VStack(spacing: 24) {
                    OfficialSourceWarning()
                    OfficialSourceWarningActions(onBack: { unofficial = false }, onConfirm: onConfirm)
                }
                .transition(.cardAppear)
            } else {
                VStack(spacing: 24) {
                    OfficialSourceQuestion()
                    OfficialSourceAnswers(onYes: onConfirm) { unofficial = true }
                }
                .transition(.cardAppear)
            }
        }
        .animation(.smooth(duration: 0.35), value: unofficial)
    }
}

/// The question, and why it's asked.
struct OfficialSourceQuestion: View {
    @EnvironmentObject private var loc: Localizer

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.shield")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
                .padding(.bottom, 4)
                .setupObject(0)
            Text(L("Is this your own build?"))
                .font(.title2.weight(.semibold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .setupObject(1)
            Text(L("This is an unofficial copy of %@, built from the wsq4kar/pocket-store repository. A copy from anywhere else could steal the Apple ID typed into it.", AppBrand.upstream))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .setupObject(2)
        }
    }
}

/// Its two answers.
struct OfficialSourceAnswers: View {
    let onYes: () -> Void
    let onNo: () -> Void
    @EnvironmentObject private var loc: Localizer

    var body: some View {
        VStack(spacing: 12) {
            Button(L("Yes, it's my build"), action: onYes)
                .buttonStyle(PrimaryButtonStyle())
                .setupObject(3)
            Button(action: onNo) {
                Text(L("No, or I'm not sure"))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(SecondaryButtonStyle(), sound: .press)
            .controlSize(.large)
            .setupObject(4)
        }
    }
}

/// What "No" says: don't sign in with this copy.
struct OfficialSourceWarning: View {
    @EnvironmentObject private var loc: Localizer

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.title3)
                .foregroundStyle(Theme.warning)
            VStack(alignment: .leading, spacing: 4) {
                Text(L("Don't sign in with this copy"))
                    .font(.headline)
                Text(L("A copy you didn't build may have been changed to steal your Apple ID. Delete it, install the one built in your repository, and sign in there."))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface(in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
    }
}

/// Under the warning: the way to the fork's builds, Back to answer again, and
/// a dim way past it for those who know the risk.
struct OfficialSourceWarningActions: View {
    let onBack: () -> Void
    let onConfirm: () -> Void
    @EnvironmentObject private var loc: Localizer
    @State private var confirmRisk = false

    var body: some View {
        VStack(spacing: 16) {
            Link(destination: OfficialSourceCheck.repositoryURL) {
                Text(L("Open the repository"))
            }
            .buttonStyle(PrimaryButtonStyle())
            Button(L("Back"), action: onBack)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .buttonStyle(.plain, sound: .tap)

            // Kept small and dim on purpose, and behind a confirmation, so
            // it's there for people who know what they're doing without
            // reading as the way on.
            Button(L("I understand the risks")) { confirmRisk = true }
                .font(.caption)
                .foregroundStyle(Theme.muted.opacity(0.7))
                .buttonStyle(.plain, sound: .tap)
                .padding(.top, 8)
        }
        .alert(L("Use an unofficial copy?"), isPresented: $confirmRisk) {
            Button(L("Cancel"), role: .cancel) {}
            Button(L("Continue"), role: .destructive, action: onConfirm)
        } message: {
            Text(L("If this copy was changed, it can send your Apple ID and password to someone else. Continue only if you trust where it came from."))
        }
    }
}

/// Which of the two credential fields has the keyboard.
enum AccountField: Hashable { case email, password }

// MARK: - Add / edit sheet

/// What the editor is open for: a new Apple ID, or one already saved.
enum AccountEditorTarget: Identifiable {
    case new
    case existing(SavedAccount)

    var id: String {
        switch self {
        case .new:               return "new"
        case let .existing(acc): return acc.id.uuidString
        }
    }

    var account: SavedAccount? {
        if case let .existing(acc) = self { return acc }
        return nil
    }
}

/// Sheet to add an Apple ID or update a saved one. Saving makes it the active
/// account.
struct AccountEditor: View {
    /// Why the saved Apple IDs can't be changed right now
    /// (`Engine.savedAccountInUse`).
    static var inUseNote: String {
        L("The Apple ID can't be changed while an app is being installed or refreshed.")
    }

    @Environment(Engine.self) private var engine
    @EnvironmentObject private var accounts: AccountStore
    @AppStorage(OfficialSourceCheck.defaultsKey) private var confirmedOfficialSource = false
    @EnvironmentObject private var loc: Localizer
    @Environment(\.dismiss) private var dismiss

    let target: AccountEditorTarget

    @State private var email = ""
    @State private var password = ""
    @FocusState private var focus: AccountField?

    private var canSave: Bool {
        !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !password.isEmpty
    }

    var body: some View {
        NavigationStack {
            // Someone who skipped first-run setup hasn't been asked yet.
            if confirmedOfficialSource || target.account != nil {
                form
            } else {
                ScrollView {
                    OfficialSourceCheck {
                        confirmedOfficialSource = true
                        // Once the form has replaced the question.
                        Task {
                            try? await Task.sleep(for: .milliseconds(400))
                            focus = .email
                        }
                    }
                    .padding(20)
                    .pageColumn()
                }
                .navigationTitle(L("Add Apple ID"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(L("Cancel")) { dismiss() }
                    }
                }
            }
        }
        .onAppear {
            if let account = target.account { email = account.appleID }
            guard confirmedOfficialSource || target.account != nil else { return }
            focus = target.account == nil ? .email : .password
        }
    }

    private var form: some View {
        Form {
            Section {
                TextField(L("Email"), text: $email)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.emailAddress)
                    .textContentType(.username)
                    .submitLabel(.next)
                    .focused($focus, equals: .email)
                    .onSubmit { focus = .password }
                SecureField(L("Password"), text: $password)
                    .textContentType(.password)
                    .focused($focus, equals: .password)
            } footer: {
                // Saved passwords aren't displayed, so editing requires
                // entering the password again.
                Text(engine.savedAccountInUse ? Self.inUseNote
                     : target.account == nil
                     ? L("Saved in this iPhone's keychain, and sent only to Apple when signing in.")
                     : L("Enter the password again to save this Apple ID."))
            }
        }
        .formPage()
        .navigationTitle(target.account == nil ? L("Add Apple ID") : L("Edit Apple ID"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button(L("Cancel")) { dismiss() }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button(L("Save")) {
                    accounts.save(appleID: email, password: password, replacing: target.account)
                    dismiss()
                }
                .disabled(!canSave || engine.savedAccountInUse)
            }
        }
    }
}
