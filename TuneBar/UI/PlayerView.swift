import SwiftUI

extension EnvironmentValues {
    @Entry var playerAnimationsActive = true
}

struct PlayerView: View {
    let store: MediaStore
    var isPreview = true
    var retry: (() -> Void)?
    var openMusic: (() -> Void)?
    var artworkStore: ArtworkStore?
    var isNotch = false
    var openOutputMenu: (() -> Void)?
    var outputPicker: OutputPickerState?
    var openDesktopWindow: (() -> Void)?
    var isPresented: () -> Bool = { true }
    var onSizeChange: ((CGSize) -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.playerAnimationsActive) private var animationsActive

    var body: some View {
        let size = isNotch ? NotchPlacement.panelSize : PlayerPlacement.clickSize(for: store.state)
        Group {
            if let track = store.state.snapshot {
                trackView(track)
            } else {
                MusicStatusCard(state: store.state, openMusic: isPreview || isNotch ? nil : openMusic,
                                retry: isPreview || isNotch ? nil : retry)
            }
        }
        .padding(isNotch ? 12 : 16)
        .frame(width: size.width, height: size.height, alignment: .leading)
        .foregroundStyle(.white)
        .background {
            if !isNotch {
                if store.state.snapshot != nil {
                    PlayerAmbientBackground(artworkStore: artworkStore)
                } else {
                    MusicStatusCard.background
                }
            }
        }
        .overlay(alignment: .bottomTrailing) {
            PlayerFeedbackToast(store: store)
        }
        .onChange(of: size, initial: true) { _, size in onSizeChange?(size) }
    }

    private func trackView(_ track: MediaSnapshot) -> some View {
        VStack(spacing: 10) {
            trackDetails(track)
            if !isNotch, openOutputMenu != nil || openDesktopWindow != nil {
                Divider().overlay(.white.opacity(0.08))
                HStack(spacing: 12) {
                    if let openOutputMenu {
                        Button(action: openOutputMenu) {
                            Label("Audio Output", systemImage: "airplay.audio")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(outputPicker?.isPresented == true
                                    ? PlayerArtworkPalette(tint: artworkStore?.tint).accent : .white.opacity(0.72))
                                .padding(.vertical, 3)
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer(minLength: 0)
                    if let openDesktopWindow {
                        Button(action: openDesktopWindow) {
                            Image(systemName: "macwindow")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.white.opacity(0.68))
                                .frame(width: 24, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Open Player Window")
                        .help("Open Player Window")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(isPreview ? "Preview track" : "Current track")
        .help(store.commandError ?? "")
    }

    private func trackDetails(_ track: MediaSnapshot) -> some View {
        HStack(spacing: isNotch ? 12 : 20) {
            PlayerArtworkView(
                artworkStore: artworkStore,
                size: isNotch ? 86 : 140,
                cornerRadius: isNotch ? 10 : 13,
                usesSolidFallback: isNotch
            )
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: isNotch ? 6 : 11) {
                header(track)

                PlayerTimelineView(
                    store: store,
                    track: track,
                    isPreview: isPreview,
                    artworkStore: artworkStore,
                    railContainerHeight: isNotch ? 12 : 16,
                    isPresented: isPresented
                )

                PlayerTransportView(
                    store: store,
                    track: track,
                    artworkStore: artworkStore,
                    spacing: isNotch ? 10 : 6
                )
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func header(_ track: MediaSnapshot) -> some View {
        HStack(alignment: .top, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                ScrollingTrackText(value: track.title, font: .system(size: isNotch ? 12 : 15, weight: .semibold),
                                   isActive: animationsActive)
                let details = [track.artist, isNotch ? nil : track.album]
                    .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                if !details.isEmpty {
                    ScrollingTrackText(value: details, font: .system(size: isNotch ? 10 : 12, weight: .medium),
                                       isActive: animationsActive)
                        .foregroundStyle(.white.opacity(0.75))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .id(track.identity)
            .transition(.opacity)

            PlayerFavoriteButton(store: store, track: track, artworkStore: artworkStore)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: track.identity)
    }
}

extension ProviderState {
    var musicStatus: String {
        switch self {
        case .closed: "Music is closed"
        case .connecting: "Connecting to Music…"
        case .noTrack: "No track is loaded"
        case .consentRequired: "Allow TuneBar to read the current track and control playback in Music."
        case .permissionRequired: "Enable TuneBar → Music in System Settings → Privacy & Security → Automation, then retry."
        case let .unavailable(reason): reason
        case .ready: "Connected to Music"
        }
    }

    var musicAction: String? {
        switch self {
        case .consentRequired: "Connect to Music"
        case .permissionRequired, .unavailable: "Retry"
        default: nil
        }
    }
}
