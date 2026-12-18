import ServiceManagement
import SwiftUI

struct SettingsView: View {
    private enum Page: String, CaseIterable {
        case general = "General"
        case listenBrainz = "ListenBrainz"
        case lastFM = "Last.fm"

        var symbol: String {
            switch self {
            case .general: "slider.horizontal.3"
            case .listenBrainz: "headphones"
            case .lastFM: "music.note.list"
            }
        }
    }

    let store: MediaStore
    let scenarios: [MockScenario]
    let onSelect: (MockScenario.ID) -> Void
    let retry: () -> Void
    let onNotchHoverChange: (Bool) -> Void
    let onCatalogLookupChange: (Bool) -> Void
    let onIdleVisibilityChange: () -> Void
    var openDesktopWindow: (() -> Void)?
    var listenBrainz: ListenBrainzModel?
    var lastFM: LastFMModel?
    @State private var page: Page = .general
    @State private var selection = "closed"
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(PlayerPreference.notchHover.rawValue) private var notchHoverEnabled = PlayerPreference.notchHover.defaultValue
    @AppStorage(PlayerPreference.catalogArtwork.rawValue) private var catalogLookupEnabled = PlayerPreference.catalogArtwork.defaultValue
    @AppStorage(PlayerPreference.hideWhenIdle.rawValue) private var hideWhenIdle = PlayerPreference.hideWhenIdle.defaultValue
    @AppStorage(PlayerPreference.totalDuration.rawValue) private var showsTotalDuration = PlayerPreference.totalDuration.defaultValue
    @AppStorage(PlayerPreference.openWindowOnLaunch.rawValue) private var openWindowOnLaunch = PlayerPreference.openWindowOnLaunch.defaultValue

    private var accent: Color {
        colorScheme == .dark ? Color(red: 0.81, green: 0.64, blue: 0.45) : Color(red: 0.51, green: 0.32, blue: 0.17)
    }

    private var visiblePages: [Page] {
        Page.allCases.filter {
            switch $0 {
            case .general: true
            case .listenBrainz: listenBrainz != nil
            case .lastFM: lastFM != nil
            }
        }
    }

    var body: some View {
        if listenBrainz != nil || lastFM != nil {
            HStack(spacing: 0) {
                navigation
                Divider()
                ZStack {
                    general.settingsPageVisibility(page == .general)
                    if let listenBrainz {
                        ListenBrainzSettingsView(model: listenBrainz, isSelected: page == .listenBrainz)
                            .settingsPageVisibility(page == .listenBrainz)
                    }
                    if let lastFM {
                        LastFMSettingsView(model: lastFM, isSelected: page == .lastFM)
                            .settingsPageVisibility(page == .lastFM)
                    }
                }
            }
            .frame(width: 650, height: 530)
            .background(Color(nsColor: .windowBackgroundColor))
            .tint(accent)
        } else {
            general.frame(width: 445, height: scenarios.isEmpty ? 530 : 285)
                .tint(accent)
        }
    }

    private var navigation: some View {
        VStack(spacing: 5) {
            ForEach(visiblePages, id: \.self) { item in
                Button {
                    page = item
                } label: {
                    Label {
                        Text(item.rawValue).font(.system(size: 13, weight: page == item ? .semibold : .medium))
                    } icon: {
                        Image(systemName: item.symbol)
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 18)
                            .foregroundStyle(page == item ? accent : .secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(SettingsNavigationStyle(selected: page == item, accent: accent))
                .accessibilityAddTraits(page == item ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.top, 24)
        .frame(width: 148)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.52))
    }

    private var general: some View {
        SettingsPage("General") {
            if scenarios.isEmpty {
                SettingsGroup("Connection") {
                    HStack(spacing: 12) {
                        let connected = store.state.snapshot != nil
                        SettingsRowLabel("Apple Music", detail: connected ? "Connected" : store.state.musicStatus,
                                         symbol: connected ? "checkmark.circle" : "music.note")
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if let action = store.state.musicAction {
                            Button(action, action: retry)
                        }
                    }
                }
                SettingsGroup("Playback") {
                    SettingsToggle("Show player on notch hover", symbol: "rectangle.topthird.inset.filled",
                                   isOn: $notchHoverEnabled)
                        .onChange(of: notchHoverEnabled) { _, enabled in onNotchHoverChange(enabled) }
                    Divider()
                    SettingsToggle("Show total duration", detail: "Show the track length on the right of the timeline.",
                                   symbol: "clock", isOn: $showsTotalDuration)
                    Divider()
                    SettingsToggle("Look up missing album covers",
                                   detail: "Search Apple’s catalog or MusicBrainz and Cover Art Archive using the song, artist, and album.",
                                   symbol: "photo", isOn: $catalogLookupEnabled)
                        .onChange(of: catalogLookupEnabled) { _, enabled in onCatalogLookupChange(enabled) }
                }
                SettingsGroup("Window & Menu bar") {
                    SettingsToggle("Open player window at launch",
                                   detail: "Closing the window keeps TuneBar running in the menu bar and notch.",
                                   symbol: "macwindow", isOn: $openWindowOnLaunch)
                    if let openDesktopWindow {
                        Button("Show Player Window", action: openDesktopWindow)
                    }
                    Divider()
                    LaunchAtLoginSetting()
                    Divider()
                    SettingsToggle("Hide the icon when idle", detail: "Reopen TuneBar from Spotlight to get back to Settings.",
                                   symbol: "menubar.rectangle", isOn: $hideWhenIdle)
                        .onChange(of: hideWhenIdle) { _, _ in onIdleVisibilityChange() }
                    if hideWhenIdle {
                        Button("Quit TuneBar") { NSApp.terminate(nil) }
                    }
                }
            } else {
                SettingsGroup("Playback preview") {
                    SettingsToggle("Show player on notch hover", symbol: "rectangle.topthird.inset.filled",
                                   isOn: $notchHoverEnabled)
                        .onChange(of: notchHoverEnabled) { _, enabled in onNotchHoverChange(enabled) }
                    Divider()
                    if let openDesktopWindow {
                        Button("Show Player Window", action: openDesktopWindow)
                        Divider()
                    }
                    Picker("Sample playback", selection: $selection) {
                        ForEach(scenarios) { scenario in
                            Text(scenario.title).tag(scenario.id)
                        }
                    }
                    .onChange(of: selection) { _, id in onSelect(id) }
                }
            }
        }
    }
}

private struct SettingsNavigationStyle: ButtonStyle {
    let selected: Bool
    let accent: Color
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        configuration.label
            .padding(.horizontal, 10)
            .frame(height: 36)
            .foregroundStyle(.primary)
            .background {
                if selected {
                    shape.fill(accent.opacity(configuration.isPressed ? 0.24 : 0.15))
                } else if hovered || configuration.isPressed {
                    shape.fill(.primary.opacity(configuration.isPressed ? 0.10 : 0.055))
                }
            }
            .contentShape(shape)
            .onHover { hovered = $0 }
    }
}

private extension View {
    func settingsPageVisibility(_ isVisible: Bool) -> some View {
        opacity(isVisible ? 1 : 0)
            .allowsHitTesting(isVisible)
            .disabled(!isVisible)
            .accessibilityHidden(!isVisible)
    }
}

private struct LaunchAtLoginSetting: View {
    @State private var status: SMAppService.Status = .notRegistered
    @State private var errorMessage: String?

    private var isRegistered: Bool {
        status == .enabled || status == .requiresApproval
    }

    var body: some View {
        SettingsToggle("Launch at login", symbol: "power", isOn: Binding(get: { isRegistered }, set: setRegistered))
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
