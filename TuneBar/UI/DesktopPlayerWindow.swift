import AppKit
import OSLog
import SwiftUI

/// Persistent, optional desktop player window; closing it leaves the menu bar and notch players active.
@MainActor
final class DesktopPlayerWindow: NSObject, NSWindowDelegate {
    static let defaultSize = CGSize(width: 390, height: 536)
    static let minSize = CGSize(width: 360, height: 196)
    static let maxSize = CGSize(width: 720, height: 760)
    static let defaultAutosaveName = "TuneBarDesktopPlayerWindow"

    private var window: NSWindow?
    private let presentation = DesktopPresentation()
    private let autosaveName: String?
    private let logger = Logger(subsystem: "local.tunebar.app", category: "DesktopPlayer")

    var onVisibilityChange: (Bool) -> Void = { _ in }
    var onOpenStateChange: (Bool) -> Void = { _ in }

    /// Whether the window is currently visible on screen (not closed or miniaturized).
    var isVisible: Bool { presentation.isActive }

    /// Whether the window exists in an open or miniaturized state.
    var isOpen: Bool {
        guard let window else { return false }
        return window.isVisible || window.isMiniaturized
    }

    init(autosaveName: String? = defaultAutosaveName) {
        self.autosaveName = autosaveName
        super.init()
    }

    func show<Content: View>(@ViewBuilder content: () -> Content) {
        if window == nil {
            let created = NSWindow(
                contentRect: CGRect(origin: .zero, size: Self.defaultSize),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            let host = NSHostingView(rootView: DesktopWindowHost(content: content(), presentation: presentation))
            host.sizingOptions = []
            created.contentView = host
            created.title = "TuneBar"
            created.titlebarAppearsTransparent = true
            created.titleVisibility = .hidden
            created.isMovableByWindowBackground = true
            created.appearance = NSAppearance(named: .darkAqua)
            created.backgroundColor = .clear
            created.isOpaque = false
            created.hasShadow = true
            created.minSize = Self.minSize
            created.maxSize = Self.maxSize
            created.isReleasedWhenClosed = false
            created.delegate = self
            created.center()
            if let autosaveName {
                created.setFrameAutosaveName(autosaveName)
            }
            window = created
        }

        guard let window else { return }
        let wasOpen = isOpen
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.makeKeyAndOrderFront(nil)
        setActive(true)
        if !wasOpen {
            onOpenStateChange(true)
            logger.notice("Desktop player window opened.")
        }
    }

    func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        guard notification.object as? NSWindow === window else { return }
        setActive(false)
        onOpenStateChange(false)
        logger.notice("Desktop player window closed.")
    }

    func windowDidMiniaturize(_ notification: Notification) {
        guard notification.object as? NSWindow === window else { return }
        setActive(false)
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        guard let window, notification.object as? NSWindow === window else { return }
        setActive(window.occlusionState.contains(.visible))
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let window, notification.object as? NSWindow === window else { return }
        let visible = window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
        setActive(visible)
    }

    private func setActive(_ active: Bool) {
        guard presentation.isActive != active else { return }
        presentation.isActive = active
        onVisibilityChange(active)
    }
}

@MainActor @Observable
private final class DesktopPresentation {
    var isActive = false
}

private struct DesktopWindowHost<Content: View>: View {
    let content: Content
    let presentation: DesktopPresentation

    var body: some View {
        content
            .environment(\.playerAnimationsActive, presentation.isActive)
    }
}

struct DesktopPlayerView: View {
    let store: MediaStore
    var isPreview = true
    var retry: (() -> Void)?
    var openMusic: (() -> Void)?
    var openSettings: (() -> Void)?
    var artworkStore: ArtworkStore?
    var openOutputMenu: (() -> Void)?
    var closeOutputMenu: (() -> Void)?
    var selectOutput: ((MusicOutput) -> Void)?
    var openSoundSettings: (() -> Void)?
    var outputPicker: OutputPickerState?
    var isPresented: () -> Bool = { true }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.playerAnimationsActive) private var animationsActive

    var body: some View {
        GeometryReader { geometry in
            let isCompact = geometry.size.height < 330
            ZStack {
                if store.state.snapshot != nil {
                    PlayerAmbientBackground(artworkStore: artworkStore, cornerRadius: 0, showsBorder: false)
                        .ignoresSafeArea()
                } else {
                    MusicStatusCard.background(showsBorder: false)
                        .ignoresSafeArea()
                }

                VStack(spacing: 0) {
                    topBar(compact: isCompact)
                    Spacer(minLength: 0)
                    if let track = store.state.snapshot {
                        trackLayout(track, size: geometry.size, compact: isCompact)
                    } else {
                        standbyLayout
                    }
                    Spacer(minLength: 0)
                }

                if let outputPicker, outputPicker.isPresented, let closeOutputMenu, let selectOutput, let openSoundSettings {
                    outputOverlay(
                        state: outputPicker,
                        size: geometry.size,
                        close: closeOutputMenu,
                        select: selectOutput,
                        openSettings: openSoundSettings
                    )
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .foregroundStyle(.white)
            .overlay(alignment: .bottomTrailing) {
                PlayerFeedbackToast(store: store)
            }
        }
        .ignoresSafeArea()
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.space) {
            togglePlayback()
        }
        .help(store.commandError ?? "")
    }

    private func togglePlayback() -> KeyPress.Result {
        guard let track = store.state.snapshot else { return .ignored }
        let command: MediaCommand
        if track.playback == .playing, track.capabilities.canPause {
            command = .pause
        } else if track.playback != .playing, track.capabilities.canPlay {
            command = .play
        } else {
            return .ignored
        }
        Task { await store.send(command) }
        return .handled
    }

    private func topBar(compact: Bool) -> some View {
        HStack(spacing: 6) {
            Spacer()
            if compact, store.state.snapshot != nil, let openOutputMenu {
                outputMenuButton(compact: true, action: openOutputMenu)
            }
            if !isPreview, let openMusic {
                headerIconButton("Open Music", symbol: "arrow.up.right", action: openMusic)
            }
            if let openSettings {
                headerIconButton("Settings…", symbol: "gearshape", action: openSettings)
            }
        }
        .padding(.top, compact ? 8 : 10)
        .padding(.trailing, 12)
        .padding(.leading, 78)
        .frame(height: compact ? 36 : 40)
    }

    private func headerIconButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.72))
                .frame(width: 26, height: 26)
                .background(.white.opacity(0.08), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .help(title)
    }

    @ViewBuilder
    private func trackLayout(_ track: MediaSnapshot, size: CGSize, compact: Bool) -> some View {
        if compact {
            let artSize = max(84, min(116, size.height - 76))
            HStack(spacing: 14) {
                PlayerArtworkView(
                    artworkStore: artworkStore,
                    size: artSize,
                    cornerRadius: 12,
                    fallbackSymbolSize: 28
                )
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 10) {
                    trackHeader(track, titleSize: 15, detailSize: 12)
                    PlayerTimelineView(
                        store: store,
                        track: track,
                        isPreview: isPreview,
                        artworkStore: artworkStore,
                        railContainerHeight: 16,
                        isPresented: isPresented
                    )
                    PlayerTransportView(
                        store: store,
                        track: track,
                        artworkStore: artworkStore,
                        spacing: 6
                    )
                }
                .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 16)
        } else {
            let artSize = max(140, min(size.width - 56, size.height - 252))
            VStack(spacing: 16) {
                PlayerArtworkView(
                    artworkStore: artworkStore,
                    size: artSize,
                    cornerRadius: 16,
                    fallbackSymbolSize: 42
                )
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 13) {
                    trackHeader(track, titleSize: 17, detailSize: 13)
                    PlayerTimelineView(
                        store: store,
                        track: track,
                        isPreview: isPreview,
                        artworkStore: artworkStore,
                        railContainerHeight: 16,
                        isPresented: isPresented
                    )
                    PlayerTransportView(
                        store: store,
                        track: track,
                        artworkStore: artworkStore,
                        spacing: 12,
                        secondarySize: 13,
                        skipSize: 17,
                        playSize: 18,
                        buttonDiameter: 32,
                        prominentDiameter: 42
                    )
                }
                .frame(maxWidth: 440)

                if let openOutputMenu {
                    Divider().overlay(.white.opacity(0.08))
                    HStack {
                        outputMenuButton(compact: false, action: openOutputMenu)
                        Spacer()
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 18)
        }
    }

    private func trackHeader(_ track: MediaSnapshot, titleSize: CGFloat, detailSize: CGFloat) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                ScrollingTrackText(
                    value: track.title,
                    font: .system(size: titleSize, weight: .semibold),
                    isActive: animationsActive
                )
                let details = [track.artist, track.album]
                    .compactMap { $0 }
                    .filter { !$0.isEmpty }
                    .joined(separator: " · ")
                if !details.isEmpty {
                    ScrollingTrackText(
                        value: details,
                        font: .system(size: detailSize, weight: .medium),
                        isActive: animationsActive
                    )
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

    private func outputMenuButton(compact: Bool, action: @escaping () -> Void) -> some View {
        let isOpen = outputPicker?.isPresented == true
        let tint = isOpen ? PlayerArtworkPalette(tint: artworkStore?.tint).accent : .white.opacity(0.74)
        return Button(action: action) {
            if compact {
                Image(systemName: "airplay.audio")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 26, height: 26)
                    .background(.white.opacity(isOpen ? 0.14 : 0.08), in: Circle())
                    .contentShape(Circle())
            } else {
                Label("Audio Output", systemImage: "airplay.audio")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(tint)
                    .padding(.vertical, 3)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Audio Output")
        .help("Audio Output")
    }

    private var standbyLayout: some View {
        MusicStatusCard(
            state: store.state,
            openMusic: isPreview ? nil : openMusic,
            retry: isPreview ? nil : retry
        )
        .padding(20)
        .frame(maxWidth: 344)
        .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.10), lineWidth: 1)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
    }

    private func outputOverlay(
        state: OutputPickerState,
        size: CGSize,
        close: @escaping () -> Void,
        select: @escaping (MusicOutput) -> Void,
        openSettings: @escaping () -> Void
    ) -> some View {
        let colors = artworkStore?.current?.ambientColors ?? []
        let palette = PlayerArtworkPalette(
            tint: colors.first ?? artworkStore?.tint,
            secondary: colors.dropFirst().first
        )
        return ZStack {
            Color.black.opacity(0.46)
                .ignoresSafeArea()
                .onTapGesture(perform: close)

            OutputPickerView(
                state: state,
                palette: palette,
                width: min(360, max(280, size.width - 28)),
                maxHeight: min(OutputPickerView.height, max(160, size.height - 28)),
                close: close,
                select: select,
                openSettings: openSettings
            )
            .shadow(color: .black.opacity(0.45), radius: 18, y: 8)
        }
        .transition(.scale(scale: 0.97).combined(with: .opacity))
    }
}
