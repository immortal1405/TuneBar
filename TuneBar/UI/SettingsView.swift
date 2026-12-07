import SwiftUI

struct SettingsView: View {
    let store: MediaStore
    let scenarios: [MockScenario]
    let onSelect: (MockScenario.ID) -> Void
    let retry: () -> Void
    let onNotchHoverChange: (Bool) -> Void
    let onCatalogLookupChange: (Bool) -> Void
    @State private var selection = "closed"
    @AppStorage(PlayerPreferences.notchHoverKey) private var notchHoverEnabled = true
    @AppStorage(CatalogArtwork.preferenceKey) private var catalogLookupEnabled = false

    var body: some View {
        Form {
            Toggle("Show player on notch hover", isOn: $notchHoverEnabled)
                .onChange(of: notchHoverEnabled) { _, enabled in onNotchHoverChange(enabled) }
            if scenarios.isEmpty {
                Toggle("Look up missing album covers", isOn: $catalogLookupEnabled)
                    .onChange(of: catalogLookupEnabled) { _, enabled in onCatalogLookupChange(enabled) }
                Text("When Music supplies no cover, send the album and artist names to MusicBrainz and load the matching image from Cover Art Archive.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(store.state.musicStatus)
                    .fixedSize(horizontal: false, vertical: true)
                if let action = store.state.musicAction {
                    Button(action, action: retry)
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
        .frame(width: 350, height: scenarios.isEmpty ? 205 : 145)
    }
}
