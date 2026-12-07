import SwiftUI

struct PlayerView: View {
    let store: MediaStore
    var isPreview = true
    var retry: (() -> Void)?
    var artworkStore: ArtworkStore?
    var isNotch = false
    var openOutputMenu: (() -> Void)?
    var outputPicker: OutputPickerState?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var seekPreview: Double?
    @State private var seekTrack: TrackIdentity?
    @State private var seekHovered = false

    var body: some View {
        let size = isNotch ? NotchPlacement.panelSize : PlayerPlacement.clickSize
        Group {
            if let track = store.state.snapshot {
                trackView(track)
            } else {
                idleView
            }
        }
        .padding(12)
        .frame(width: size.width, height: size.height, alignment: .leading)
        .foregroundStyle(.white)
        .onChange(of: store.state.snapshot?.identity) { _, _ in
            seekPreview = nil
            seekTrack = nil
        }
        .background {
            if !isNotch {
                background
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if !isNotch, let message = store.actionFeedback {
                Text(message)
                    .font(.caption)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.86), in: RoundedRectangle(cornerRadius: 6))
                    .padding(7)
                    .allowsHitTesting(false)
                    .task(id: message) {
                        do { try await Task.sleep(for: .seconds(3)) } catch { return }
                        store.clearActionFeedback()
                    }
            }
        }
    }

    private var background: some View {
        let tint = artworkStore?.tint
        return ZStack {
            PlayerArtworkPalette(tint: tint).background.opacity(0.94)
            if let image = artworkStore?.current?.image {
                GeometryReader { geometry in
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                        .blur(radius: 28)
                        .saturation(0.65)
                        .opacity(0.23)
                }
                .clipped()
                .id(artworkStore?.displayedTrack)
                .transition(.opacity)
            }
        }
            .background { Rectangle().fill(.ultraThinMaterial).environment(\.colorScheme, .dark) }
            .overlay {
                RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.12), lineWidth: 1)
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.4), value: tint)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.28), value: artworkStore?.displayedTrack)
    }

    private var idleView: some View {
        HStack(spacing: 12) {
            Image(systemName: "music.note")
                .font(.title2)
                .foregroundStyle(.white.opacity(0.66))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text(store.state.musicStatus)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                if !isPreview, let label = store.state.musicAction, let retry {
                    Button(label, action: retry)
                        .buttonStyle(.plain)
                        .fontWeight(.semibold)
                }
            }
        }
        .padding(.horizontal, 6)
    }

    private func trackView(_ track: MediaSnapshot) -> some View {
        HStack(spacing: isNotch ? 12 : 15) {
            artwork
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: isNotch ? 6 : 7) {
                header(track)

                if track.playback == .playing {
                    TimelineView(.periodic(from: .now, by: reduceMotion ? 1 : 0.2)) { _ in
                        timeline(track, at: .now)
                    }
                } else {
                    timeline(track, at: .now)
                }

                transport(track)
            }
            .frame(maxWidth: .infinity)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(isPreview ? "Preview track" : "Current track")
        .help(store.commandError ?? "")
    }

    private func header(_ track: MediaSnapshot) -> some View {
        HStack(alignment: .top, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                ScrollingTrackText(value: track.title, font: .system(size: isNotch ? 12 : 15, weight: .semibold))
                if let artist = track.artist, !artist.isEmpty {
                    ScrollingTrackText(value: artist, font: .system(size: isNotch ? 10 : 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.75))
                }
                if !isNotch, let album = track.album, !album.isEmpty {
                    Text(album)
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.56))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .id(track.identity)
            .transition(.opacity)

            if !isNotch, let favorite = track.options.favorite {
                control(favorite ? "Remove Favorite" : "Favorite", symbol: favorite ? "heart.fill" : "heart",
                        .setFavorite(!favorite), tint: favorite ? .pink : .white.opacity(0.84), active: favorite)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: track.identity)
    }

    private var artwork: some View {
        let size: CGFloat = isNotch ? 86 : 114
        let shape = RoundedRectangle(cornerRadius: isNotch ? 10 : 13)
        return ZStack {
            shape.fill(.ultraThinMaterial)
                .environment(\.colorScheme, .dark)
            LinearGradient(colors: [.white.opacity(0.15), .clear, .black.opacity(0.35)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            if let image = artworkStore?.current?.image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFill()
                    .id(artworkStore?.displayedTrack)
                    .transition(.opacity)
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(.white.opacity(0.7))
                    .symbolEffect(.pulse, options: .repeating,
                                  isActive: !reduceMotion && artworkStore?.state == .loading)
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay { shape.strokeBorder(.white.opacity(0.14), lineWidth: 1) }
        .shadow(color: .black.opacity(0.32), radius: 6, y: 3)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: artworkStore?.displayedTrack)
    }

    private func timeline(_ track: MediaSnapshot, at time: ContinuousClock.Instant) -> some View {
        let anchor = TimelineAnchor(snapshot: track)
        let preview = seekTrack == track.identity ? seekPreview : nil
        let elapsed = preview ?? anchor.elapsed(at: time)
        let remaining = preview.flatMap { seconds in track.durationSeconds.map { max(0, $0 - seconds) } }
            ?? anchor.remaining(at: time)
        return VStack(spacing: 2) {
            HStack {
                Text(Self.timeLabel(elapsed))
                    .accessibilityLabel("Elapsed, \(Self.timeLabel(elapsed))")
                Spacer()
                if let remaining {
                    Text("−\(Self.timeLabel(remaining))")
                        .accessibilityLabel("Remaining, \(Self.timeLabel(remaining))")
                }
            }
            .font(.system(size: 10, weight: .semibold).monospacedDigit())
            .foregroundStyle(.white.opacity(0.78))

            if let elapsed, let duration = track.durationSeconds {
                let progress = elapsed / duration
                progressBar(progress, duration: duration, track: track)
                    .id(track.identity)
            }
        }
    }

    private func progressBar(_ progress: Double, duration: Double, track: MediaSnapshot) -> some View {
        GeometryReader { geometry in
            let accent = PlayerArtworkPalette(tint: artworkStore?.tint).accent
            let width = geometry.size.width
            let thumb = seekHovered || seekPreview != nil
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.22))
                    .frame(height: 3)
                Capsule().fill(accent)
                    .frame(width: width * progress, height: 3)
                    .shadow(color: accent.opacity(0.4), radius: 2)
                    .animation(reduceMotion || seekPreview != nil ? nil : .linear(duration: 0.2), value: progress)
                if track.canSeek {
                    Circle().fill(accent)
                        .frame(width: thumb ? 8 : 5, height: thumb ? 8 : 5)
                        .offset(x: max(0, min(width - 8, width * progress - 4)))
                        .animation(reduceMotion || seekPreview != nil ? nil : .linear(duration: 0.2), value: progress)
                }
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onHover { seekHovered = $0 }
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if seekTrack == nil { seekTrack = track.identity }
                    guard seekTrack == track.identity, width > 0 else { return }
                    seekPreview = max(0, min(1, value.location.x / width)) * duration
                }
                .onEnded { _ in
                    if let target = seekPreview, let identity = seekTrack {
                        Task { await store.send(.seek(seconds: target), expectedTrack: identity) }
                    }
                    seekPreview = nil
                    seekTrack = nil
                }, isEnabled: track.canSeek)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: thumb)
        }
        .frame(height: 10)
        .accessibilityLabel("Playback position")
        .accessibilityValue(Text(progress, format: .percent.precision(.fractionLength(0))))
        .accessibilityAdjustableAction { direction in
            guard track.canSeek else { return }
            let target = duration * progress + (direction == .increment ? 5 : -5)
            Task { await store.send(.seek(seconds: max(0, min(duration, target))), expectedTrack: track.identity) }
        }
    }

    private func transport(_ track: MediaSnapshot) -> some View {
        let primary = Color.white.opacity(0.94)
        let secondary = Color.white.opacity(0.68)
        let accent = PlayerArtworkPalette(tint: artworkStore?.tint).accent
        let playing = track.playback == .playing
        return HStack(spacing: isNotch ? 10 : 6) {
            if let openOutputMenu {
                let active = outputPicker?.isPresented == true
                symbolButton("Audio Output", symbol: "airplay.audio", tint: active ? accent : secondary,
                             size: 13, active: active, action: openOutputMenu)
            }
            if !isNotch, let shuffle = track.options.shuffle {
                control(shuffle ? "Turn Shuffle Off" : "Turn Shuffle On", symbol: "shuffle",
                        .setShuffle(!shuffle), tint: shuffle ? accent : secondary, active: shuffle)
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
            }
            if track.capabilities.canPrevious {
                control("Previous Track", symbol: "backward.fill", .previous,
                        tint: primary, size: 15, showsBackground: false)
            }
            if playing ? track.capabilities.canPause : track.capabilities.canPlay {
                control(
                    playing ? "Pause" : "Play", symbol: playing ? "pause.fill" : "play.fill",
                    playing ? .pause : .play, tint: primary, size: 18, prominent: true, showsBackground: false
                )
            }
            if track.capabilities.canNext {
                control("Next Track", symbol: "forward.fill", .next,
                        tint: primary, size: 15, showsBackground: false)
            }
            if !isNotch, let repeatMode = track.options.repeatMode {
                let label = switch repeatMode {
                case .off: "Loop Off"
                case .all: "Loop All"
                case .one: "Loop One"
                }
                control(label, symbol: repeatMode == .one ? "repeat.1" : "repeat", .setRepeat(repeatMode.next),
                        tint: repeatMode == .off ? secondary : accent, active: repeatMode != .off)
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
            }
        }
        .frame(maxWidth: .infinity)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: track.options.shuffle != nil)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: track.options.repeatMode != nil)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: track.capabilities)
    }

    private func control(
        _ title: String, symbol: String, _ command: MediaCommand, enabled: Bool = true,
        tint: Color, size: CGFloat = 12, active: Bool = false, prominent: Bool = false,
        showsBackground: Bool = true
    ) -> some View {
        symbolButton(title, symbol: symbol, tint: tint, size: size, active: active, prominent: prominent,
                     showsBackground: showsBackground) {
            Task { await store.send(command) }
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
    }

    private func symbolButton(
        _ title: String, symbol: String, tint: Color, size: CGFloat = 12,
        active: Bool = false, prominent: Bool = false, showsBackground: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(tint)
                .contentTransition(reduceMotion ? .identity : .symbolEffect)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: symbol)
                .frame(width: prominent ? 34 : 27, height: prominent ? 34 : 27)
                .background {
                    if showsBackground {
                        Circle().fill(active ? tint.opacity(0.24) : .white.opacity(0.04))
                    }
                }
                .overlay {
                    Circle().strokeBorder(tint.opacity(active ? 0.36 : 0), lineWidth: 1)
                }
                .contentShape(Circle())
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: active)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.4), value: tint)
        }
        .buttonStyle(PlayerPressStyle(showsBackground: showsBackground))
        .accessibilityLabel(title)
        .help(title)
    }

    private static func timeLabel(_ seconds: Double?) -> String {
        guard let seconds, let whole = UInt64(exactly: seconds.rounded(.down)) else { return "–:––" }
        let minutes = whole / 60
        let remainder = whole % 60
        return "\(minutes):\(remainder < 10 ? "0" : "")\(remainder)"
    }
}

struct PlayerArtworkPalette {
    let tint: TrackArtwork.RGB?

    var accent: Color {
        guard let tint else { return .white }
        return Color(red: tint.red * 0.6 + 0.4, green: tint.green * 0.6 + 0.4, blue: tint.blue * 0.6 + 0.4)
    }

    var background: some View {
        let color = Color(red: tint?.red ?? 0.48, green: tint?.green ?? 0.28, blue: tint?.blue ?? 0.24)
        return LinearGradient(
            colors: [Color(red: 0.17, green: 0.125, blue: 0.13), Color(red: 0.09, green: 0.066, blue: 0.073)],
            startPoint: .top, endPoint: .bottomTrailing
        )
        .overlay {
            LinearGradient(colors: [color.opacity(0.46), color.opacity(0.10)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }
}

private struct PlayerPressStyle: ButtonStyle {
    let showsBackground: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.90 : 1)
            .opacity(hovered && !showsBackground ? 0.8 : 1)
            .background {
                if showsBackground && (configuration.isPressed || hovered) {
                    Circle().fill(.white.opacity(configuration.isPressed ? 0.14 : 0.08))
                }
            }
            .onHover { hovered = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
            .animation(reduceMotion ? nil : .easeOut(duration: configuration.isPressed ? 0.07 : 0.15),
                       value: configuration.isPressed)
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
