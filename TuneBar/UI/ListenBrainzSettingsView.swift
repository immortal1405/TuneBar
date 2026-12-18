import SwiftUI

struct ListenBrainzSettingsView: View {
    let model: ListenBrainzModel
    var isSelected = true
    @State private var token = ""
    @State private var confirmation: Confirmation?

    private enum Confirmation: String, Identifiable {
        case disable = "Stop scrobbling?"
        case disconnect = "Disconnect from ListenBrainz?"
        case clear = "Clear pending listens?"
        case retry = "Retry listens with uncertain delivery?"

        var id: String { rawValue }
    }

    private var status: ListenBrainzStatus { model.status }

    var body: some View {
        SettingsPage("ListenBrainz") {
            SettingsGroup("Account") {
                if let account = status.account {
                    connectedAccount(account)
                } else if status.lockedByOtherInstance {
                    SettingsRowLabel("ListenBrainz is in use", detail: status.notice, symbol: "lock")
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
                    detail: "When enabled, TuneBar sends the artist, title, album, duration, and listening timestamp to ListenBrainz. Submitted listens are public under ListenBrainz’s CC0 license.",
                    symbol: "hand.raised"
                )
                Text("Using another scrobbler for ListenBrainz can create duplicate listens.")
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
            case .disable: Text("Choose what happens to unsent listens.")
            case .disconnect: Text("This removes your token from Keychain and clears this account’s pending listens.")
            case .clear: Text("Pending listens for this account will be removed.")
            case .retry: Text("Check your ListenBrainz profile first. Retrying may create duplicates.")
            }
        }
    }

    private func connectedAccount(_ account: String) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            SettingsRowLabel("Connected account", detail: account, symbol: "person.crop.circle")
            HStack(spacing: 12) {
                Link("View profile", destination: URL(string: "https://listenbrainz.org/user/")!.appending(component: account))
                Spacer()
                Button("Disconnect…", role: .destructive) { confirmation = .disconnect }
            }
            .padding(.leading, 36)
        }
    }

    private var listeningActivity: some View {
        SettingsGroup("Listening activity") {
            SettingsToggle("Enable scrobbling", detail: "Submit eligible plays to your ListenBrainz history.",
                           symbol: "music.note.list", isOn: Binding(get: { status.enabled }, set: { enabled in
                if enabled {
                    Task { await model.service.setEnabled(true) }
                } else {
                    confirmation = .disable
                }
            }))
            Divider()
            SettingsToggle("Send Now Playing", detail: "Show the current track on your ListenBrainz profile.",
                           symbol: "waveform", isOn: Binding(get: { status.nowPlaying }, set: { enabled in
                Task { await model.service.setNowPlaying(enabled) }
            }))
            .disabled(!status.enabled)
            Divider()
            HStack(spacing: 12) {
                SettingsRowLabel("Pending listens", symbol: "tray")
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
                Text("\(status.uncertain) pending listens may already be in your ListenBrainz history.")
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
                    Button("Retry pending listens") { Task { await model.service.retryPending() } }
                        .disabled(!status.enabled)
                }
                Spacer()
                Button("Clear pending listens…", role: .destructive) { confirmation = .clear }
            }
            if status.uncertain > 0 {
                Button("Retry uncertain listens…") { confirmation = .retry }
                    .disabled(!status.enabled)
            }
        }
    }

    @ViewBuilder private var authorization: some View {
        if status.authenticating {
            HStack {
                ProgressView("Validating token…").controlSize(.small)
                Spacer()
                Button("Cancel", action: cancelConnect)
            }
        } else {
            VStack(alignment: .leading, spacing: 11) {
                SettingsRowLabel(
                    "Connect with user token",
                    detail: "ListenBrainz publishes listening history under CC0 public domain. Do not connect if you want a private history.",
                    symbol: "key.viewfinder"
                )
                VStack(alignment: .leading, spacing: 5) {
                    Text("User token")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    SecureField("Paste token from listenbrainz.org/settings", text: $token)
                        .accessibilityLabel("User token")
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(connect)
                }
                HStack(spacing: 10) {
                    Link("Get user token", destination: URL(string: "https://listenbrainz.org/settings/")!)
                    Link("Terms & CC0", destination: URL(string: "https://listenbrainz.org/terms-of-service/")!)
                    Spacer()
                    Button("Connect", action: connect)
                        .buttonStyle(.borderedProminent)
                        .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private func connect() {
        let candidate = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty else { return }
        Task {
            if await model.service.connect(token: candidate) {
                token = ""
            }
        }
    }

    private func cancelConnect() {
        Task { await model.service.cancelConnect() }
    }
}
