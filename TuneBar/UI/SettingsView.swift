import SwiftUI

struct SettingsView: View {
    let store: MediaStore
    let scenarios: [MockScenario]
    let onSelect: (MockScenario.ID) -> Void
    let retry: () -> Void
    @State private var selection = "closed"

    var body: some View {
        Form {
            if scenarios.isEmpty {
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
        .frame(width: 350, height: 145)
    }
}
