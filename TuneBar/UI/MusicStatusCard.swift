import SwiftUI

struct MusicStatusCard: View {
    let state: ProviderState
    let openMusic: (() -> Void)?
    let retry: (() -> Void)?

    @Environment(\.playerAnimationsActive) private var animationsActive

    private var content: (title: String, detail: String?, symbol: String) {
        switch state {
        case .closed: ("Music is closed", "Play a song in Music.", "music.note")
        case .noTrack: ("Nothing playing", "Choose a track in Music.", "play.fill")
        case .connecting: ("Connecting to Music…", nil, "music.note")
        case .consentRequired: ("Connect to Music", state.musicStatus, "link")
        case .permissionRequired: ("Music access is off", "In Privacy & Security → Automation, allow TuneBar to control Music.", "lock")
        case .unavailable(let reason): ("Music is unavailable", reason, "exclamationmark")
        case .ready: (state.musicStatus, nil, "music.note")
        }
    }

    var body: some View {
        let content = content
        let isRecovery = PlayerPlacement.clickSize(for: state) == PlayerPlacement.recoverySize
        HStack(alignment: isRecovery ? .top : .center, spacing: 11) {
            badge(content.symbol)
            VStack(alignment: .leading, spacing: 3) {
                Text(content.title)
                    .font(.system(size: 14, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                if let detail = content.detail {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(detail)
                }
                if isRecovery, let retry, let label = state.musicAction {
                    action(state == .consentRequired ? "Connect" : label, perform: retry)
                        .padding(.top, 5)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if state.isIdle, let openMusic {
                action("Open Music", symbol: "arrow.up.right", perform: openMusic)
            }
        }
        .accessibilityElement(children: .contain)
    }

    static var background: some View {
        background(showsBorder: true)
    }

    static func background(showsBorder: Bool) -> some View {
        Rectangle()
            .fill(.ultraThinMaterial)
            .environment(\.colorScheme, .dark)
            .overlay { Color(white: 0.08).opacity(0.84) }
            .overlay {
                LinearGradient(colors: [Color(red: 0.29, green: 0.24, blue: 0.18).opacity(0.54), .clear],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            .overlay {
                if showsBorder {
                    RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.12), lineWidth: 1)
                }
            }
    }

    private func badge(_ symbol: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12)
        return ZStack {
            shape.fill(LinearGradient(colors: [.white.opacity(0.11), .white.opacity(0.035)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing))
            shape.strokeBorder(.white.opacity(0.10), lineWidth: 1)
            if state == .connecting && animationsActive {
                ProgressView().controlSize(.small).colorScheme(.dark)
            } else {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.84))
            }
        }
        .frame(width: 40, height: 40)
        .accessibilityHidden(true)
    }

    private func action(_ title: String, symbol: String? = nil, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack(spacing: 5) {
                Text(title).font(.system(size: 11, weight: .semibold))
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 9, weight: .semibold))
                        .accessibilityHidden(true)
                }
            }
            .fixedSize()
            .padding(.horizontal, 10)
            .frame(minHeight: 28)
        }
        .buttonStyle(MusicStatusButtonStyle())
    }
}

private struct MusicStatusButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Color(white: 0.12))
            .background(
                Color(red: 0.94, green: 0.92, blue: 0.88).opacity(configuration.isPressed ? 0.76 : hovered ? 1 : 0.92),
                in: Capsule()
            )
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .onHover { hovered = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: hovered)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: configuration.isPressed)
    }
}
