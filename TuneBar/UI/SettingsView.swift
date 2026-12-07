import SwiftUI

struct SettingsView: View {
    let scenarios: [MockScenario]
    let onSelect: (MockScenario.ID) -> Void
    @State private var selection = "closed"

    var body: some View {
        Form {
            if !scenarios.isEmpty {
                Picker("Playback preview", selection: $selection) {
                    ForEach(scenarios) { scenario in
                        Text(scenario.title).tag(scenario.id)
                    }
                }
                .onChange(of: selection) { _, id in onSelect(id) }
            }
            Text("This build uses sample playback data. You can see the selected state in the menu bar player.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(width: 350, height: 145)
    }
}
