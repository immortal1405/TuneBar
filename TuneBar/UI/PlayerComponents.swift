import SwiftUI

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

struct PlayerAmbientBackground: View {
    let artworkStore: ArtworkStore?
    var cornerRadius: CGFloat = 16
    var showsBorder = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var artworkIdentity: ObjectIdentifier? {
        artworkStore?.current.map { ObjectIdentifier($0.image) }
    }

    var body: some View {
        let tint = artworkStore?.tint
        let colors = artworkStore?.current?.ambientColors ?? []
        ZStack {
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
        .drawingGroup(opaque: false)
        .background { Rectangle().fill(.ultraThinMaterial).environment(\.colorScheme, .dark) }
        .overlay {
            if showsBorder {
                RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(.white.opacity(0.12), lineWidth: 1)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.4), value: tint)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.4), value: colors)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.28), value: artworkIdentity)
    }
}

struct PlayerArtworkView: View {
    let artworkStore: ArtworkStore?
    let size: CGFloat
    var cornerRadius: CGFloat = 13
    var usesSolidFallback = false
    var fallbackSymbolSize: CGFloat = 28
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var artworkIdentity: ObjectIdentifier? {
        artworkStore?.current.map { ObjectIdentifier($0.image) }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        ZStack {
            if usesSolidFallback {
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
                    .font(.system(size: fallbackSymbolSize, weight: .medium))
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
}

struct PlayerTimelineView: View {
    let store: MediaStore
    let track: MediaSnapshot
    let isPreview: Bool
    let artworkStore: ArtworkStore?
    let railContainerHeight: CGFloat
    let isPresented: () -> Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.playerAnimationsActive) private var animationsActive
    @GestureState private var seekDrag: SeekDrag?
    @State private var seekHovered = false
    @AppStorage(PlayerPreference.totalDuration.rawValue) private var showsTotalDuration = PlayerPreference.totalDuration.defaultValue

    var body: some View {
        TimelineView(.animation(minimumInterval: reduceMotion ? 1 : 1.0 / 10,
                                paused: !animationsActive || track.playback != .playing)) { _ in
            content(at: .now)
        }
    }

    private func content(at time: ContinuousClock.Instant) -> some View {
        let anchor = TimelineAnchor(snapshot: track, projectsFromZero: isPreview)
        let pendingSeek: Double? = if case let .seek(seconds) = pendingCommand(in: store, control: .seek, for: track),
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
            TimeLabelsView(
                elapsedLabel: Self.timeLabel(elapsed),
                rightLabel: remaining.flatMap { rem in
                    track.durationSeconds.map { dur in
                        showsTotalDuration ? Self.timeLabel(dur) : "−\(Self.timeLabel(rem))"
                    }
                },
                showsTotalDuration: showsTotalDuration,
                reduceMotion: reduceMotion || preview != nil,
                toggleTotalDuration: { showsTotalDuration.toggle() }
            )
            .equatable()

            if loading {
                timelineRail(highlighted: false)
                    .overlay { PlaybackLoadingSweep(reduceMotion: reduceMotion || !animationsActive).frame(height: 5) }
                    .frame(height: railContainerHeight)
                    .accessibilityLabel("Loading playback")
            } else if let elapsed, let duration = track.durationSeconds {
                if track.canSeek {
                    SeekControl { focused in
                        progressBar(elapsed: elapsed, duration: duration,
                                    isSeeking: preview != nil, seekFocused: focused)
                    }
                    .focusable()
                    .id(track.identity)
                    .onKeyPress(.leftArrow) {
                        adjustSeek(by: -5, from: elapsed, duration: duration)
                        return .handled
                    }
                    .onKeyPress(.rightArrow) {
                        adjustSeek(by: 5, from: elapsed, duration: duration)
                        return .handled
                    }
                } else {
                    timelineRail(highlighted: false)
                        .frame(height: railContainerHeight)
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

    private func progressBar(elapsed: Double, duration: Double, isSeeking: Bool, seekFocused: Bool) -> some View {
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
                    .animation(reduceMotion || isSeeking || !animationsActive ? nil : .linear(duration: 1.0 / 10), value: progress)
                if track.canSeek && thumb {
                    Circle().fill(.white)
                        .overlay { Circle().strokeBorder(accent, lineWidth: 1) }
                        .frame(width: thumbSize, height: thumbSize)
                        .offset(x: max(0, min(width - thumbSize, width * progress - thumbSize / 2)))
                        .animation(reduceMotion || isSeeking || !animationsActive ? nil : .linear(duration: 1.0 / 10), value: progress)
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
        .frame(height: railContainerHeight)
        .accessibilityLabel("Playback position")
        .accessibilityValue(Text(progress, format: .percent.precision(.fractionLength(0))))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: adjustSeek(by: 5, from: elapsed, duration: duration)
            case .decrement: adjustSeek(by: -5, from: elapsed, duration: duration)
            @unknown default: break
            }
        }
    }

    private func adjustSeek(by seconds: Double, from position: Double, duration: Double) {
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

    static func timeLabel(_ seconds: Double?) -> String {
        guard let seconds, let whole = UInt64(exactly: seconds.rounded(.down)) else { return "–:––" }
        let minutes = whole / 60
        let remainder = whole % 60
        return "\(minutes):\(remainder < 10 ? "0" : "")\(remainder)"
    }
}

struct PlayerTransportView: View {
    let store: MediaStore
    let track: MediaSnapshot
    let artworkStore: ArtworkStore?
    var spacing: CGFloat = 6
    var secondarySize: CGFloat = 12
    var skipSize: CGFloat = 15
    var playSize: CGFloat = 16
    var buttonDiameter: CGFloat = 27
    var prominentDiameter: CGFloat = 34

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let primary = Color.white.opacity(0.94)
        let secondary = Color.white.opacity(0.68)
        let accent = PlayerArtworkPalette(tint: artworkStore?.tint).accent
        let playing = switch pendingCommand(in: store, control: .playback, for: track) {
        case .play: true
        case .pause: false
        default: track.playback == .playing
        }
        HStack(spacing: spacing) {
            if let confirmed = track.options.shuffle {
                let shuffle = if case let .setShuffle(value) = pendingCommand(in: store, control: .shuffle, for: track) {
                    value
                } else {
                    confirmed
                }
                control(shuffle ? "Turn Shuffle Off" : "Turn Shuffle On", symbol: "shuffle",
                        .setShuffle(!shuffle), tint: shuffle ? accent : secondary, size: secondarySize,
                        active: shuffle, diameter: buttonDiameter, showsBackground: shuffle)
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
            }
            if track.capabilities.canPrevious {
                control("Previous Track", symbol: "backward.end", .previous,
                        tint: primary, size: skipSize, diameter: buttonDiameter, showsBackground: false)
            }
            if playing ? track.capabilities.canPause : track.capabilities.canPlay {
                control(
                    playing ? "Pause" : "Play", symbol: playing ? "pause.fill" : "play.fill",
                    playing ? .pause : .play, tint: Color(white: 0.12), size: playSize,
                    diameter: prominentDiameter, prominent: true
                )
            }
            if track.capabilities.canNext {
                control("Next Track", symbol: "forward.end", .next,
                        tint: primary, size: skipSize, diameter: buttonDiameter, showsBackground: false)
            }
            if let confirmed = track.options.repeatMode {
                let repeatMode = if case let .setRepeat(mode) = pendingCommand(in: store, control: .repeatMode, for: track) {
                    mode
                } else {
                    confirmed
                }
                let looping = repeatMode != .off
                let label = switch repeatMode {
                case .off: "Loop Off"
                case .all: "Loop All"
                case .one: "Loop One"
                }
                control(label, symbol: repeatMode == .one ? "repeat.1" : "repeat", .setRepeat(repeatMode.next),
                        tint: looping ? accent : secondary, size: secondarySize,
                        active: looping, diameter: buttonDiameter, showsBackground: looping)
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
            }
        }
        .frame(maxWidth: .infinity)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: track.options.shuffle != nil)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: track.options.repeatMode != nil)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: track.capabilities)
    }

    private func control(
        _ title: String, symbol: String, _ command: MediaCommand,
        tint: Color, size: CGFloat, active: Bool = false, diameter: CGFloat,
        prominent: Bool = false, showsBackground: Bool = true
    ) -> some View {
        PlayerControlButton(
            store: store,
            title: title,
            symbol: symbol,
            command: command,
            artworkStore: artworkStore,
            tint: tint,
            size: size,
            active: active,
            diameter: diameter,
            prominent: prominent,
            showsBackground: showsBackground
        )
    }
}

struct PlayerFavoriteButton: View {
    let store: MediaStore
    let track: MediaSnapshot
    let artworkStore: ArtworkStore?
    var diameter: CGFloat = 27

    var body: some View {
        if let confirmed = track.options.favorite {
            let favorite = if case let .setFavorite(value) = pendingCommand(in: store, control: .favorite, for: track) {
                value
            } else {
                confirmed
            }
            PlayerControlButton(
                store: store,
                title: favorite ? "Remove Favorite" : "Favorite",
                symbol: favorite ? "heart.fill" : "heart",
                command: .setFavorite(!favorite),
                artworkStore: artworkStore,
                tint: favorite ? .pink : .white.opacity(0.84),
                size: 12,
                active: favorite,
                diameter: diameter,
                showsBackground: true
            )
        }
    }
}

struct PlayerControlButton: View {
    let store: MediaStore
    let title: String
    let symbol: String
    let command: MediaCommand
    let artworkStore: ArtworkStore?
    let tint: Color
    var size: CGFloat = 12
    var active = false
    var diameter: CGFloat = 27
    var prominent = false
    var showsBackground = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            let track = command.followsTrackChanges ? nil : store.state.snapshot?.identity
            Task { await store.send(command, expectedTrack: track) }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(tint)
                .contentTransition(reduceMotion ? .identity : .symbolEffect)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: symbol)
                .frame(width: diameter, height: diameter)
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
}

struct PlayerFeedbackToast: View {
    let store: MediaStore

    var body: some View {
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
}

private struct TimeLabelsView: View, Equatable {
    let elapsedLabel: String
    let rightLabel: String?
    let showsTotalDuration: Bool
    let reduceMotion: Bool
    let toggleTotalDuration: () -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.elapsedLabel == rhs.elapsedLabel
            && lhs.rightLabel == rhs.rightLabel
            && lhs.showsTotalDuration == rhs.showsTotalDuration
            && lhs.reduceMotion == rhs.reduceMotion
    }

    var body: some View {
        HStack {
            Text(elapsedLabel)
                .contentTransition(reduceMotion ? .identity : .numericText())
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.17), value: elapsedLabel)
                .accessibilityLabel("Elapsed, \(elapsedLabel)")
            Spacer()
            if let rightLabel {
                Button(action: toggleTotalDuration) {
                    Text(rightLabel)
                        .contentTransition(reduceMotion ? .identity : .numericText())
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.17), value: rightLabel)
                }
                .buttonStyle(.plain)
                .help(showsTotalDuration ? "Show remaining time" : "Show total duration")
                .accessibilityLabel(showsTotalDuration ? "Total duration, \(rightLabel)" : "Remaining, \(rightLabel)")
            }
        }
        .font(.system(size: 10, weight: .regular).monospacedDigit())
        .foregroundStyle(.white.opacity(0.72))
    }
}

@MainActor
private func pendingCommand(in store: MediaStore, control: MediaControl, for track: MediaSnapshot) -> MediaCommand? {
    guard let action = store.pendingActions[control], action.track == track.identity else { return nil }
    return action.command
}

private struct PlaybackLoadingSweep: View {
    let reduceMotion: Bool
    @State private var startedAt = Date()

    var body: some View {
        Group {
            if reduceMotion {
                sweep(at: 0.5)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 15)) { context in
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
