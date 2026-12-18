import SwiftUI

@MainActor
@Observable
final class OutputPickerState {
    var isPresented = false
    var music: [MusicOutput]?
    var mac: [SystemAudioOutput]?
    var musicError: String?
    @ObservationIgnored private var musicCache: (generation: UInt64, time: ContinuousClock.Instant, outputs: [MusicOutput])?

    func prepare(generation: UInt64, macOutputs: [SystemAudioOutput]?) {
        mac = macOutputs
        musicError = nil
        music = if let musicCache, musicCache.generation == generation,
                   musicCache.time.duration(to: .now) < .seconds(2) { musicCache.outputs } else { nil }
    }

    func receiveMusic(_ outputs: [MusicOutput], generation: UInt64, error: String?) {
        music = outputs
        musicError = error
        musicCache = error == nil ? (generation, .now, outputs) : nil
    }

    func invalidateMusic() { musicCache = nil }

}

struct OutputPickerAttachment: View {
    let state: OutputPickerState
    let artwork: ArtworkStore?
    var alwaysRender = false
    let close: () -> Void
    let select: (MusicOutput) -> Void
    let openSettings: () -> Void

    var body: some View {
        if alwaysRender || state.isPresented {
            let colors = artwork?.current?.ambientColors ?? []
            OutputPickerView(state: state,
                             palette: PlayerArtworkPalette(tint: colors.first ?? artwork?.tint,
                                                           secondary: colors.dropFirst().first),
                             close: close, select: select, openSettings: openSettings)
                .transition(.opacity)
        }
    }
}

struct OutputPickerView: View {
    static let height: CGFloat = 258
    static let spacing: CGFloat = 8
    let state: OutputPickerState
    let palette: PlayerArtworkPalette
    var width: CGFloat? = PlayerPlacement.clickSize.width
    var maxHeight: CGFloat? = Self.height
    let close: () -> Void
    let select: (MusicOutput) -> Void
    let openSettings: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var accent: Color { palette.accent }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "airplay.audio")
                    .foregroundStyle(accent)
                    .frame(width: 32, height: 32)
                    .background(accent.opacity(0.13), in: Circle())
                Text("Audio Output").font(.system(size: 15, weight: .semibold))
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 26, height: 26)
                        .background(.white.opacity(0.08), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close Audio Output")
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 5) {
                    sectionTitle("Music & AirPlay")
                    if let music = state.music {
                        ForEach(music) { output in
                            Button {
                                select(output)
                            } label: {
                                row(output.name, symbol: "airplay.audio", selected: output.selected)
                                    .contentShape(RoundedRectangle(cornerRadius: 9))
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(output.selected ? [.isSelected] : [])
                        }
                        if music.isEmpty { detail(state.musicError ?? "No Music outputs available") }
                    } else {
                        finding("Finding Music outputs…")
                    }

                    sectionTitle("Mac Audio Outputs").padding(.top, 5)
                    if let mac = state.mac {
                        ForEach(Array(mac.enumerated()), id: \.offset) { _, output in
                            row(output.name, symbol: output.symbol, selected: output.isDefault)
                                .accessibilityValue(output.isDefault ? "Current Mac output" : "")
                        }
                        if mac.isEmpty { detail("No Mac outputs found") }
                    } else {
                        finding("Finding Mac outputs…")
                    }
                }
            }
            .scrollIndicators(.visible)

            Divider()
            Button(action: openSettings) {
                Label("Sound Settings", systemImage: "gearshape")
                    .font(.system(size: 11, weight: .medium))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(accent)
        }
        .foregroundStyle(.white)
        .padding(13)
        .frame(width: width, height: maxHeight)
        .frame(maxWidth: width == nil ? .infinity : nil, maxHeight: maxHeight == nil ? .infinity : nil)
        .background {
            palette.background
                .clipShape(RoundedRectangle(cornerRadius: 17))
                .overlay {
                    RoundedRectangle(cornerRadius: 17).strokeBorder(.white.opacity(0.12), lineWidth: 1)
                }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.4), value: palette.tint)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.4), value: palette.secondary)
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
    }

    private func finding(_ message: String) -> some View {
        ProgressView(message)
            .controlSize(.small)
            .font(.system(size: 11))
            .padding(.vertical, 3)
    }

    private func row(_ name: String, symbol: String, selected: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(selected ? accent : .white.opacity(0.58))
                .frame(width: 24, height: 24)
                .background(.white.opacity(0.08), in: Circle())
                .accessibilityHidden(true)
            Text(name)
                .font(.system(size: 11, weight: selected ? .semibold : .medium))
                .lineLimit(1)
            Spacer(minLength: 0)
            if selected {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(accent)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(selected ? accent.opacity(0.11) : .white.opacity(0.035), in: RoundedRectangle(cornerRadius: 9))
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.white.opacity(0.65))
            .accessibilityAddTraits(.isHeader)
    }

    private func detail(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.white.opacity(0.70))
    }
}
