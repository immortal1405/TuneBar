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
    var isPresented: () -> Bool = { true }
    var onSizeChange: ((CGSize) -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.playerAnimationsActive) private var animationsActive
    @GestureState private var seekDrag: SeekDrag?
    @State private var seekHovered = false
    @AppStorage(PlayerPreference.totalDuration.rawValue) private var showsTotalDuration = PlayerPreference.totalDuration.defaultValue

    private var artworkIdentity: ObjectIdentifier? {
        artworkStore?.current.map { ObjectIdentifier($0.image) }
    }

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
                if store.state.snapshot != nil { background } else { MusicStatusCard.background }
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if let message = store.actionFeedback {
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
        .onChange(of: size, initial: true) { _, size in onSizeChange?(size) }
    }

    private var background: some View {
        let tint = artworkStore?.tint
        let colors = artworkStore?.current?.ambientColors ?? []
        return ZStack {
            PlayerArtworkPalette(tint: colors.first ?? tint, secondary: colors.dropFirst().first)
                .background.opacity(0.96)
            if let image = artworkStore?.current?.image {
                GeometryReader { geometry in
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                        .blur(radius: 28)
                        .saturation(0.65)
                        .opacity(0.12)
                }
                .clipped()
                .id(artworkIdentity)
                .transition(.opacity)
            }
        }
            .background { Rectangle().fill(.ultraThinMaterial).environment(\.colorScheme, .dark) }
            .overlay {
                RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.12), lineWidth: 1)
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.4), value: tint)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.4), value: colors)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.28), value: artworkIdentity)
    }

    private func trackView(_ track: MediaSnapshot) -> some View {
        VStack(spacing: 10) {
            trackDetails(track)
            if !isNotch, let openOutputMenu {
                Divider().overlay(.white.opacity(0.08))
                Button(action: openOutputMenu) {
                    Label("Audio Output", systemImage: "airplay.audio")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(outputPicker?.isPresented == true
                            ? PlayerArtworkPalette(tint: artworkStore?.tint).accent : .white.opacity(0.72))
                        .padding(.vertical, 3)
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(isPreview ? "Preview track" : "Current track")
        .help(store.commandError ?? "")
    }

    private func trackDetails(_ track: MediaSnapshot) -> some View {
        HStack(spacing: isNotch ? 12 : 20) {
            artwork
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: isNotch ? 6 : 11) {
                header(track)

                TimelineView(.animation(minimumInterval: reduceMotion ? 1 : 1.0 / 30,
                                        paused: !animationsActive || track.playback != .playing)) { _ in
                    timeline(track, at: .now)
                }

                transport(track)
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

            if let confirmed = track.options.favorite {
                let favorite = if case let .setFavorite(value) = pendingCommand(.favorite, for: track) { value } else { confirmed }
                control(favorite ? "Remove Favorite" : "Favorite", symbol: favorite ? "heart.fill" : "heart",
                        .setFavorite(!favorite), tint: favorite ? .pink : .white.opacity(0.84), active: favorite)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: track.identity)
    }

    private var artwork: some View {
        let size: CGFloat = isNotch ? 86 : 140
        let shape = RoundedRectangle(cornerRadius: isNotch ? 10 : 13)
        return ZStack {
            if isNotch {
                shape.fill(Color(white: 0.09))
            } else {
                shape.fill(.ultraThinMaterial)
                    .environment(\.colorScheme, .dark)
            }
            LinearGradient(colors: [.white.opacity(0.15), .clear, .black.opacity(0.35)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            if let image = artworkStore?.current?.image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFill()
                    .id(artworkIdentity)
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
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.28), value: artworkIdentity)
    }

    private func timeline(_ track: MediaSnapshot, at time: ContinuousClock.Instant) -> some View {
        let anchor = TimelineAnchor(snapshot: track, projectsFromZero: isPreview)
        let pendingSeek: Double? = if case let .seek(seconds) = pendingCommand(.seek, for: track),
                                     seconds.isFinite, let duration = track.durationSeconds {
            min(duration, max(0, seconds))
        } else {
            nil
        }
        let preview = seekPreview(for: track) ?? pendingSeek
        let loading = preview == nil && (anchor.isWaitingForPosition(since: store.waitingForPositionSince, at: time)
            || store.startingPlayback == track.identity)
        let elapsed = preview ?? anchor.elapsed(at: time)
        let remaining = preview.flatMap { seconds in track.durationSeconds.map { max(0, $0 - seconds) } }
            ?? anchor.remaining(at: time)
        return VStack(spacing: 2) {
            HStack {
                Text(Self.timeLabel(elapsed))
                    .contentTransition(reduceMotion || preview != nil ? .identity : .numericText())
                    .animation(reduceMotion || preview != nil ? nil : .easeInOut(duration: 0.17),
                               value: Self.timeLabel(elapsed))
                    .accessibilityLabel("Elapsed, \(Self.timeLabel(elapsed))")
                Spacer()
                if let remaining, let duration = track.durationSeconds {
                    let label = showsTotalDuration ? Self.timeLabel(duration) : "−\(Self.timeLabel(remaining))"
                    Button { showsTotalDuration.toggle() } label: {
                        Text(label)
                            .contentTransition(reduceMotion || preview != nil ? .identity : .numericText())
                            .animation(reduceMotion || preview != nil ? nil : .easeInOut(duration: 0.17), value: label)
                    }
                        .buttonStyle(.plain)
                        .help(showsTotalDuration ? "Show remaining time" : "Show total duration")
                        .accessibilityLabel(showsTotalDuration ? "Total duration, \(label)" : "Remaining, \(label)")
                }
            }
            .font(.system(size: 10, weight: .regular).monospacedDigit())
            .foregroundStyle(.white.opacity(0.72))

            if loading {
                timelineRail(highlighted: false)
                    .overlay { PlaybackLoadingSweep(reduceMotion: reduceMotion || !animationsActive).frame(height: 5) }
                    .frame(height: isNotch ? 12 : 16)
                    .accessibilityLabel("Loading playback")
            } else if let elapsed, let duration = track.durationSeconds {
                if track.canSeek {
                    SeekControl { focused in
                        progressBar(elapsed: elapsed, duration: duration, track: track,
                                    isSeeking: preview != nil, seekFocused: focused)
                    }
                    .focusable()
                    .id(track.identity)
                    .onKeyPress(.leftArrow) {
                        adjustSeek(by: -5, from: elapsed, duration: duration, track: track)
                        return .handled
                    }
                    .onKeyPress(.rightArrow) {
                        adjustSeek(by: 5, from: elapsed, duration: duration, track: track)
                        return .handled
                    }
                } else {
                    timelineRail(highlighted: false)
                        .frame(height: isNotch ? 12 : 16)
                        .accessibilityHidden(true)
                }
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.20), value: loading)
    }

    private func timelineRail(highlighted: Bool) -> some View {
        Capsule()
            .fill(LinearGradient(colors: [.white.opacity(0.08), .white.opacity(0.17)],
                                 startPoint: .top, endPoint: .bottom))
            .overlay { Capsule().strokeBorder(.white.opacity(highlighted ? 0.16 : 0.10), lineWidth: 0.5) }
            .frame(height: highlighted ? 6 : 5)
    }

    // Read the enclosing focusable control’s state without creating a binding on each timeline tick.
    private struct SeekControl<Content: View>: View {
        @Environment(\.isFocused) private var focused
        let content: (Bool) -> Content

        var body: some View {
            content(focused)
        }
    }

    private func progressBar(elapsed: Double, duration: Double, track: MediaSnapshot,
                             isSeeking: Bool, seekFocused: Bool) -> some View {
        let progress = min(1, max(0, elapsed / duration))
        return GeometryReader { geometry in
            let accent = PlayerArtworkPalette(tint: artworkStore?.tint).accent
            let width = geometry.size.width
            let seekPreview = seekPreview(for: track)
            let thumb = seekHovered || seekFocused || isSeeking
            let railHeight: CGFloat = thumb ? 6 : 5
            let thumbSize: CGFloat = 9
            ZStack(alignment: .leading) {
                timelineRail(highlighted: thumb)
                Capsule().fill(LinearGradient(colors: [accent.opacity(0.50), accent],
                                               startPoint: .leading, endPoint: .trailing))
                    .overlay { Capsule().strokeBorder(.white.opacity(0.19), lineWidth: 0.5) }
                    .frame(width: width * progress, height: railHeight)
                    .animation(reduceMotion || isSeeking || !animationsActive ? nil : .linear(duration: 1.0 / 30), value: progress)
                if track.canSeek && thumb {
                    Circle().fill(.white)
                        .overlay { Circle().strokeBorder(accent, lineWidth: 1) }
                        .frame(width: thumbSize, height: thumbSize)
                        .offset(x: max(0, min(width - thumbSize, width * progress - thumbSize / 2)))
                        .animation(reduceMotion || isSeeking || !animationsActive ? nil : .linear(duration: 1.0 / 30), value: progress)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onHover { seekHovered = $0 }
            .gesture(DragGesture(minimumDistance: 0)
                .updating($seekDrag) { value, drag, _ in
                    guard width > 0 else { return }
                    drag = SeekDrag(track: track.identity, seconds: seekSeconds(at: value.location.x, width: width,
                                                                               duration: duration))
                }
                .onEnded { value in
                    guard width > 0, isPresented(), store.state.snapshot?.identity == track.identity else { return }
                    let target = seekSeconds(at: value.location.x, width: width, duration: duration)
                    Task { await store.send(.seek(seconds: target), expectedTrack: track.identity) }
                }, isEnabled: track.canSeek)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: thumb)
            .overlay(alignment: .topLeading) {
                if let seekPreview {
                    Text(Self.timeLabel(seekPreview))
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.90), in: Capsule())
                        .frame(width: 53)
                        .offset(x: max(0, min(width - 53, width * progress - 26.5)), y: -20)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        }
        .frame(height: isNotch ? 12 : 16)
        .accessibilityLabel("Playback position")
        .accessibilityValue(Text(progress, format: .percent.precision(.fractionLength(0))))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: adjustSeek(by: 5, from: elapsed, duration: duration, track: track)
            case .decrement: adjustSeek(by: -5, from: elapsed, duration: duration, track: track)
            @unknown default: break
            }
        }
    }

    private func adjustSeek(by seconds: Double, from position: Double, duration: Double, track: MediaSnapshot) {
        guard isPresented() else { return }
        let target = max(0, min(duration, position + seconds))
        Task { await store.send(.seek(seconds: target), expectedTrack: track.identity) }
    }

    private struct SeekDrag {
        let track: TrackIdentity
        let seconds: Double
    }

    private func seekPreview(for track: MediaSnapshot) -> Double? {
        seekDrag?.track == track.identity ? seekDrag?.seconds : nil
    }

    private func seekSeconds(at x: CGFloat, width: CGFloat, duration: Double) -> Double {
        max(0, min(1, x / width)) * duration
    }

    private func transport(_ track: MediaSnapshot) -> some View {
        let primary = Color.white.opacity(0.94)
        let secondary = Color.white.opacity(0.68)
        let accent = PlayerArtworkPalette(tint: artworkStore?.tint).accent
        let playing = switch pendingCommand(.playback, for: track) {
        case .play: true
        case .pause: false
        default: track.playback == .playing
        }
        return HStack(spacing: isNotch ? 10 : 6) {
            if let confirmed = track.options.shuffle {
                let shuffle = if case let .setShuffle(value) = pendingCommand(.shuffle, for: track) { value } else { confirmed }
                control(shuffle ? "Turn Shuffle Off" : "Turn Shuffle On", symbol: "shuffle",
                        .setShuffle(!shuffle), tint: shuffle ? accent : secondary, active: shuffle,
                        showsBackground: shuffle)
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
            }
            if track.capabilities.canPrevious {
                control("Previous Track", symbol: "backward.end", .previous,
                        tint: primary, size: 15, showsBackground: false)
            }
            if playing ? track.capabilities.canPause : track.capabilities.canPlay {
                control(
                    playing ? "Pause" : "Play", symbol: playing ? "pause.fill" : "play.fill",
                    playing ? .pause : .play, tint: Color(white: 0.12), size: 16, prominent: true
                )
            }
            if track.capabilities.canNext {
                control("Next Track", symbol: "forward.end", .next,
                        tint: primary, size: 15, showsBackground: false)
            }
            if let confirmed = track.options.repeatMode {
                let repeatMode = if case let .setRepeat(mode) = pendingCommand(.repeatMode, for: track) { mode } else { confirmed }
                let looping = repeatMode != .off
                let label = switch repeatMode {
                case .off: "Loop Off"
                case .all: "Loop All"
                case .one: "Loop One"
                }
                control(label, symbol: repeatMode == .one ? "repeat.1" : "repeat", .setRepeat(repeatMode.next),
                        tint: looping ? accent : secondary, active: looping, showsBackground: looping)
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
            }
        }
        .frame(maxWidth: .infinity)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: track.options.shuffle != nil)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: track.options.repeatMode != nil)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: track.capabilities)
    }

    private func pendingCommand(_ control: MediaControl, for track: MediaSnapshot) -> MediaCommand? {
        guard let action = store.pendingActions[control], action.track == track.identity else { return nil }
        return action.command
    }

    private func control(
        _ title: String, symbol: String, _ command: MediaCommand, enabled: Bool = true,
        tint: Color, size: CGFloat = 12, active: Bool = false, prominent: Bool = false,
        showsBackground: Bool = true
    ) -> some View {
        symbolButton(title, symbol: symbol, tint: tint, size: size, active: active, prominent: prominent,
                     showsBackground: showsBackground) {
            let track = command.followsTrackChanges ? nil : store.state.snapshot?.identity
            Task { await store.send(command, expectedTrack: track) }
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
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: symbol)
                .frame(width: prominent ? 34 : 27, height: prominent ? 34 : 27)
                .background {
                    if prominent {
                        Circle().fill(PlayerArtworkPalette(tint: artworkStore?.tint).accent)
                    } else if showsBackground {
                        Circle().fill(active ? tint.opacity(0.24) : .white.opacity(0.04))
                    }
                }
                .overlay {
                    Circle().strokeBorder(tint.opacity(active ? 0.36 : 0), lineWidth: 1)
                }
                .contentShape(Circle())
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: active)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: tint)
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

private struct PlaybackLoadingSweep: View {
    let reduceMotion: Bool
    @State private var startedAt = Date()

    var body: some View {
        Group {
            if reduceMotion {
                sweep(at: 0.5)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                    let cycle = 1.12
                    let phase = max(0, context.date.timeIntervalSince(startedAt)).truncatingRemainder(dividingBy: cycle)
                    sweep(at: phase / cycle)
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func sweep(at fraction: Double) -> some View {
        GeometryReader { geometry in
            let tail = min(geometry.size.width * 0.30, 62)
            let x = (geometry.size.width + tail + 5) * fraction - 5
            ZStack(alignment: .trailing) {
                LinearGradient(colors: [.clear, .white.opacity(0.18), .white.opacity(0.68)],
                               startPoint: .leading, endPoint: .trailing)
                Circle().fill(.white).frame(width: 5, height: 5)
            }
            .frame(width: tail, height: 5)
            .offset(x: x - tail)
        }
        .clipShape(Capsule())
    }
}

struct PlayerArtworkPalette {
    let tint: TrackArtwork.RGB?
    var secondary: TrackArtwork.RGB?

    var accent: Color {
        guard let tint else { return .white }
        return Color(red: tint.red * 0.6 + 0.4, green: tint.green * 0.6 + 0.4, blue: tint.blue * 0.6 + 0.4)
    }

    var background: some View {
        let primary = muted(tint, fallback: Color(red: 0.46, green: 0.40, blue: 0.31))
        let secondary = muted(secondary, fallback: primary)
        return ZStack {
            Color(white: 0.075)
            RadialGradient(colors: [primary.opacity(0.63), .clear], center: .topLeading,
                           startRadius: 12, endRadius: 325)
            RadialGradient(colors: [secondary.opacity(0.30), .clear], center: .bottomTrailing,
                           startRadius: 0, endRadius: 205)
            LinearGradient(colors: [.clear, .black.opacity(0.27)], startPoint: .top, endPoint: .bottom)
        }
    }

    private func muted(_ value: TrackArtwork.RGB?, fallback: Color) -> Color {
        guard let value else { return fallback }
        let gray = 0.21 * value.red + 0.72 * value.green + 0.07 * value.blue
        return Color(red: 0.62 * value.red + 0.38 * gray, green: 0.62 * value.green + 0.38 * gray,
                     blue: 0.62 * value.blue + 0.38 * gray)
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
