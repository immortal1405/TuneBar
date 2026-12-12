import ServiceManagement
import SwiftUI

struct SettingsView: View {
    let store: MediaStore
    let scenarios: [MockScenario]
    let onSelect: (MockScenario.ID) -> Void
    let retry: () -> Void
    let onNotchHoverChange: (Bool) -> Void
    let onCatalogLookupChange: (Bool) -> Void
    let onIdleVisibilityChange: () -> Void
    var lastFM: LastFMModel?
    @State private var selection = "closed"
    @AppStorage(PlayerPreference.notchHover.rawValue) private var notchHoverEnabled = PlayerPreference.notchHover.defaultValue
    @AppStorage(PlayerPreference.catalogArtwork.rawValue) private var catalogLookupEnabled = PlayerPreference.catalogArtwork.defaultValue
    @AppStorage(PlayerPreference.hideWhenIdle.rawValue) private var hideWhenIdle = PlayerPreference.hideWhenIdle.defaultValue
    @AppStorage(PlayerPreference.totalDuration.rawValue) private var showsTotalDuration = PlayerPreference.totalDuration.defaultValue

    var body: some View {
        if let lastFM {
            TabView {
                general.tabItem { Label("General", systemImage: "gearshape") }
                LastFMSettingsView(model: lastFM)
                    .tabItem { Label("Last.fm", systemImage: "music.note.list") }
            }
            .frame(width: 450, height: 465)
        } else {
            general.frame(width: 370, height: scenarios.isEmpty ? 365 : 145)
        }
    }

    private var general: some View {
        Form {
            Toggle("Show player on notch hover", isOn: $notchHoverEnabled)
                .onChange(of: notchHoverEnabled) { _, enabled in onNotchHoverChange(enabled) }
            if scenarios.isEmpty {
                LaunchAtLoginSetting()
                Toggle("Hide menu-bar icon when idle", isOn: $hideWhenIdle)
                    .onChange(of: hideWhenIdle) { _, _ in onIdleVisibilityChange() }
                Text("With the icon hidden, open TuneBar again from Spotlight to show Settings.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Toggle("Show total duration", isOn: $showsTotalDuration)
                Toggle("Look up missing album covers", isOn: $catalogLookupEnabled)
                    .onChange(of: catalogLookupEnabled) { _, enabled in onCatalogLookupChange(enabled) }
                Text("When Music supplies no cover, look up the song, artist, and album in Apple’s catalog or MusicBrainz and Cover Art Archive.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(store.state.musicStatus)
                    .fixedSize(horizontal: false, vertical: true)
                if let action = store.state.musicAction {
                    Button(action, action: retry)
                }
                if hideWhenIdle {
                    Button("Quit TuneBar") { NSApp.terminate(nil) }
                }
            } else {
                Picker("Playback preview", selection: $selection) {
                    ForEach(scenarios) { scenario in
                        Text(scenario.title).tag(scenario.id)
                    }
                }
                .onChange(of: selection) { _, id in onSelect(id) }
                Text("This build uses sample playback data. You can see the selected state in the menu bar player.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(20)
    }
}

private struct LaunchAtLoginSetting: View {
    @State private var status: SMAppService.Status = .notRegistered
    @State private var errorMessage: String?

    private var isRegistered: Bool {
        status == .enabled || status == .requiresApproval
    }

    var body: some View {
        Toggle("Launch at login", isOn: Binding(get: { isRegistered }, set: setRegistered))
            .onAppear(perform: refreshStatus)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                refreshStatus()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
                refreshStatus()
            }

        if let message {
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if status == .requiresApproval || errorMessage != nil {
            Button("Open Login Items Settings", action: SMAppService.openSystemSettingsLoginItems)
        }
    }

    private var message: String? {
        if let errorMessage { return errorMessage }
        switch status {
        case .requiresApproval:
            return "Allow TuneBar in System Settings before it can open at login."
        default:
            return nil
        }
    }

    private func refreshStatus() {
        let currentStatus = SMAppService.mainApp.status
        if status != currentStatus { errorMessage = nil }
        status = currentStatus
    }

    private func setRegistered(_ registered: Bool) {
        refreshStatus()
        guard isRegistered != registered else { return }
        let service = SMAppService.mainApp
        defer { status = service.status }
        errorMessage = nil
        do {
            if registered {
                try service.register()
            } else {
                try service.unregister()
            }
        } catch {
            let current = service.status
            let reachedRequestedState = registered
                ? current == .enabled || current == .requiresApproval
                : current == .notRegistered
            if !reachedRequestedState {
                errorMessage = registered ? "Couldn’t enable launch at login." : "Couldn’t turn off launch at login."
            }
        }
    }
}
