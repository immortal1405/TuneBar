import SwiftUI

struct LastFMSettingsView: View {
    let model: LastFMModel
    var isSelected = true
    @Environment(\.openURL) private var openURL
    @State private var key = ""
    @State private var secret = ""
    @State private var editingCredentials = false
    @State private var confirmation: Confirmation?

    private enum Confirmation: String, Identifiable {
        case disable = "Stop scrobbling?"
        case disconnect = "Disconnect from Last.fm?"
        case clear = "Clear pending plays?"
        case retry = "Retry plays with uncertain delivery?"

        var id: String { rawValue }
    }

    private var status: LastFMStatus { model.status }

    var body: some View {
        SettingsPage("Last.fm") {
            SettingsGroup("Account") {
                if let account = status.account {
                    connectedAccount(account)
                } else if status.lockedByOtherInstance {
                    SettingsRowLabel("Last.fm is in use", detail: status.notice, symbol: "lock")
                } else {
                    authorization
                }
            }
            if status.account != nil {
                listeningActivity
            }
            if let notice = status.notice, !status.lockedByOtherInstance {
                Label(notice, systemImage: "info.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 2)
            }
            SettingsGroup("Privacy") {
                SettingsRowLabel(
                    "What TuneBar sends",
                    detail: "When enabled, TuneBar sends the artist, title, album, duration, and listening timestamp to Last.fm. Your Last.fm privacy settings govern who can see your history.",
                    symbol: "hand.raised"
                )
                Text("Using another scrobbler for the same playback can create duplicate entries.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 36)
            }
        }
        .task(id: isSelected) {
            if isSelected { await model.service.load() }
        }
        .confirmationDialog(confirmation?.rawValue ?? "", isPresented: Binding(
            get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }
        ), titleVisibility: .visible, presenting: confirmation) { action in
            switch action {
            case .disable:
                Button("Stop and Clear", role: .destructive) { Task { await model.service.setEnabled(false) } }
                Button("Stop and Keep Pending") { Task { await model.service.setEnabled(false, keepPending: true) } }
            case .disconnect:
                Button("Disconnect", role: .destructive) { Task { await model.service.disconnect() } }
            case .clear:
                Button("Clear", role: .destructive) { Task { await model.service.clearPending() } }
            case .retry:
                Button("Retry") { Task { await model.service.retryUncertain() } }
            }
        } message: { action in
            switch action {
            case .disable: Text("Choose what happens to unsent plays.")
            case .disconnect: Text("This removes the session from Keychain and clears this account’s pending plays.")
            case .clear: Text("Pending plays for this account will be removed.")
            case .retry: Text("Check your Last.fm history first. Retrying may create duplicates.")
            }
        }
    }


    private func connectedAccount(_ account: String) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            SettingsRowLabel("Connected account", detail: account, symbol: "person.crop.circle")
            HStack(spacing: 12) {
                Link("View profile", destination: URL(string: "https://www.last.fm/user/")!.appending(component: account))
                Spacer()
                Button("Disconnect…", role: .destructive) { confirmation = .disconnect }
            }
            .padding(.leading, 36)
        }
    }

    private var listeningActivity: some View {
        SettingsGroup("Listening activity") {
            SettingsToggle("Enable scrobbling", detail: "Add eligible plays to your Last.fm history.",
                           symbol: "music.note.list", isOn: Binding(get: { status.enabled }, set: { enabled in
                if enabled {
                    Task { await model.service.setEnabled(true) }
                } else {
                    confirmation = .disable
                }
            }))
            Divider()
            SettingsToggle("Send Now Playing", detail: "Show the current track on your Last.fm profile.",
                           symbol: "waveform", isOn: Binding(get: { status.nowPlaying }, set: { enabled in
                Task { await model.service.setNowPlaying(enabled) }
            }))
            .disabled(!status.enabled)
            Divider()
            HStack(spacing: 12) {
                SettingsRowLabel("Pending plays", symbol: "tray")
                Spacer(minLength: 0)
                Text(status.pending.formatted())
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
            }
            .accessibilityElement(children: .combine)
            if let date = status.lastSubmission {
                LabeledContent("Last submitted") { Text(date, format: .dateTime.month().day().hour().minute()) }
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 36)
            }
            if status.uncertain > 0 {
                Text("\(status.uncertain) pending plays may already be in your Last.fm history.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 36)
            }
            if status.pending > 0 {
                pendingActions.padding(.leading, 36)
            }
        }
    }

    private var pendingActions: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if status.pending > status.uncertain {
                    Button("Retry pending plays") { Task { await model.service.retryPending() } }
                        .disabled(!status.enabled)
                }
                Spacer()
                Button("Clear pending plays…", role: .destructive) { confirmation = .clear }
            }
            if status.uncertain > 0 {
                Button("Retry uncertain plays…") { confirmation = .retry }
                    .disabled(!status.enabled)
            }
        }
    }

    @ViewBuilder private var authorization: some View {
        if !status.configured || editingCredentials {
            credentialsForm
        } else if status.waitingForApproval {
            SettingsRowLabel("Approve TuneBar in your browser", detail: "Return here after granting access.", symbol: "arrow.up.right")
            HStack {
                Button("Cancel", action: cancelAuthorization)
                Spacer()
                Button("I’ve Authorized TuneBar") { Task { await model.service.finishConnect() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(status.authenticating)
            }
        } else if status.authenticating {
            HStack {
                ProgressView("Contacting Last.fm…").controlSize(.small)
                Spacer()
                Button("Cancel", action: cancelAuthorization)
            }
        } else {
            SettingsRowLabel("API credentials saved", detail: "Connect your account to authorize TuneBar.", symbol: "key.viewfinder")
            Button("Connect to Last.fm", action: connect)
                .buttonStyle(.borderedProminent)
                .frame(maxWidth: .infinity, alignment: .trailing)
            Divider()
            HStack {
                Button("Edit credentials") { editingCredentials = true }
                Spacer()
                Button("Remove credentials", role: .destructive) { Task { await model.service.removeKeys() } }
            }
        }
    }

    private var credentialsForm: some View {
        VStack(alignment: .leading, spacing: 11) {
            SettingsRowLabel(editingCredentials ? "Edit API credentials" : "Set up scrobbling",
                             detail: "Enter the API key and shared secret from your Last.fm API account.",
                             symbol: "key.viewfinder")
            HStack(alignment: .top, spacing: 10) {
                credentialField("API key", text: $key)
                credentialField("Shared secret", text: $secret)
            }
            HStack(spacing: 10) {
                Link("Create API account", destination: URL(string: "https://www.last.fm/api/account/create")!)
                Link("API terms", destination: URL(string: "https://www.last.fm/api/tos")!)
                Spacer()
                if editingCredentials {
                    Button("Cancel", action: resetForm)
                }
                Button("Save credentials", action: saveCredentials)
                    .buttonStyle(.borderedProminent)
                    .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              || secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func credentialField(_ title: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            SecureField("32 characters", text: text)
                .accessibilityLabel(title)
                .textFieldStyle(.roundedBorder)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func saveCredentials() {
        let credentials = LastFMKeys(key: key.trimmingCharacters(in: .whitespacesAndNewlines),
                                     secret: secret.trimmingCharacters(in: .whitespacesAndNewlines))
        Task {
            if await model.service.saveKeys(credentials) { resetForm() }
        }
    }

    private func resetForm() {
        editingCredentials = false
        key = ""
        secret = ""
    }

    private func connect() {
        Task {
            if let url = await model.service.connect() {
                openURL(url) { accepted in
                    if !accepted { Task { await model.service.browserOpenFailed(for: url) } }
                }
            }
        }
    }

    private func cancelAuthorization() {
        Task { await model.service.cancelAuthorization() }
    }
}
