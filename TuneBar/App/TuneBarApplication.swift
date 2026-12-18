import AppKit
import SwiftUI

@main
@MainActor
enum TuneBarApplication {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private let statusDisc = StatusDiscView()
    private var statusDiscOffset: NSLayoutConstraint?
    private var statusImageWidth: CGFloat?
    private let waveform = StatusWaveformView()
    private let statusSelection = StatusSelectionView()
    private let statusArtGap: CGFloat = 4
    private let clickPanel = ClickPlayerPanel()
    private let notchPanel = NotchPlayerPanel()
    private let desktopWindow = DesktopPlayerWindow()
    private let outputPicker = OutputPickerState()
    private let desktopOutputPicker = OutputPickerState()
    private var workspaceObservers: [NSObjectProtocol] = []
    private var settingsWindow: NSWindow?
    private var outputPickerTasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var macOutputTask: Task<[SystemAudioOutput]?, Never>?
    private var macOutputCache: (time: ContinuousClock.Instant, outputs: [SystemAudioOutput])?
    private var previewProvider: MockMediaProvider?
    private var musicProvider: MusicMediaProvider?
    private var store: MediaStore?
    private var artworkStore: ArtworkStore?
    private var listenBrainz: ListenBrainzModel?
    private var lastFM: LastFMModel?
    private var scenarios: [MockScenario] = []

    private var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let process = ProcessInfo.processInfo
        if process.arguments.contains("--preview") || process.environment["TUNEBAR_PREVIEW"] == "1" {
            startPreview()
        } else {
            let provider = MusicMediaProvider()
            musicProvider = provider
            store = MediaStore(provider: provider, initial: .closed)
            let listenBrainz = ListenBrainzModel()
            let lastFM = LastFMModel()
            self.listenBrainz = listenBrainz
            self.lastFM = lastFM
            store?.onListeningEvent = { [weak self] event in self?.sendListeningEvent(event) }
            let artwork = ArtworkStore(provider: provider)
            artwork.onChange = { [weak self] image in self?.updateStatusImage(image) }
            store?.onSnapshot = { [weak artwork] snapshot in
                artwork?.update(to: snapshot.identity, artist: snapshot.artist, album: snapshot.album, title: snapshot.title)
                artwork?.refreshNativeIfNeeded(for: snapshot.identity)
            }
            artworkStore = artwork
            provider.startMonitoring()
        }

        store?.onTrackChange = { [weak self] track in
            guard let self else { return }
            if track == nil { self.artworkStore?.update(to: nil) }
            self.notchPanel.setTrackReady(track != nil)
            if self.outputPicker.isPresented { self.closeOutputPicker(self.outputPicker, forClickPanel: true) }
            if self.desktopOutputPicker.isPresented { self.closeOutputPicker(self.desktopOutputPicker, forClickPanel: false) }
        }
        store?.onPlaybackChange = { [weak self] playback in self?.updateStatusPlayback(playback) }
        store?.onIdleChange = { [weak self] in self?.updateStatusVisibility() }
        clickPanel.onVisibilityChange = { [weak self] visible in
            guard let self else { return }
            self.statusSelection.panelOpen = visible
            if !visible { self.closeOutputPicker(self.outputPicker, forClickPanel: true) }
            self.notchPanel.setClickPlayerOpen(visible)
            self.updateExpandedSurfaceState()
            if visible, self.musicProvider != nil, self.cachedMacOutputs == nil {
                Task { [weak self] in _ = await self?.discoverMacOutputs() }
            }
        }
        notchPanel.onVisibilityChange = { [weak self] _ in
            self?.updateExpandedSurfaceState()
        }
        desktopWindow.onVisibilityChange = { [weak self] visible in
            guard let self else { return }
            if !visible, self.desktopOutputPicker.isPresented {
                self.closeOutputPicker(self.desktopOutputPicker, forClickPanel: false)
            }
            self.updateExpandedSurfaceState()
            if visible {
                self.musicProvider?.reconnectIfNeeded()
                if self.cachedMacOutputs == nil {
                    Task { [weak self] in _ = await self?.discoverMacOutputs() }
                }
            }
        }
        desktopWindow.onOpenStateChange = { [weak self] _ in
            self?.updateActivationPolicy()
        }
        notchPanel.content = { [weak self] in
            guard let self, let store = self.store, store.state.snapshot != nil else { return nil }
            return self.playerView(store: store, isNotch: true)
        }
        buildMainMenu()
        observeDisplayContext()
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            let label = previewProvider == nil ? "TuneBar" : "TuneBar Preview"
            button.setAccessibilityLabel(label)
            button.setAccessibilityCustomActions([
                NSAccessibilityCustomAction(name: "Show TuneBar Menu", target: self,
                                            selector: #selector(showAccessibleStatusMenu))
            ])
            button.toolTip = label
            button.target = self
            button.action = #selector(statusItemClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            waveform.translatesAutoresizingMaskIntoConstraints = false
            statusDisc.translatesAutoresizingMaskIntoConstraints = false
            statusSelection.translatesAutoresizingMaskIntoConstraints = false
            button.addSubview(statusSelection)
            button.addSubview(statusDisc)
            button.addSubview(waveform)
            let discOffset = statusDisc.centerXAnchor.constraint(equalTo: button.centerXAnchor)
            statusDiscOffset = discOffset
            NSLayoutConstraint.activate([
                statusSelection.leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: 2),
                statusSelection.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -2),
                statusSelection.centerYAnchor.constraint(equalTo: button.centerYAnchor),
                statusSelection.heightAnchor.constraint(equalToConstant: 27),
                discOffset,
                statusDisc.centerYAnchor.constraint(equalTo: button.centerYAnchor),
                statusDisc.widthAnchor.constraint(equalToConstant: StatusDiscView.diameter),
                statusDisc.heightAnchor.constraint(equalToConstant: StatusDiscView.diameter),
                waveform.centerXAnchor.constraint(equalTo: button.centerXAnchor, constant: (StatusDiscView.diameter + statusArtGap) / 2),
                waveform.centerYAnchor.constraint(equalTo: button.centerYAnchor),
                waveform.widthAnchor.constraint(equalToConstant: StatusWaveformView.width),
                waveform.heightAnchor.constraint(equalToConstant: StatusWaveformView.height),
            ])
        }
        statusItem = item
        Task { [weak self] in
            guard let self, let store = self.store else { return }
            self.clickPanel.prepare { self.clickContent(store: store) }
            self.clickPanel.prepareOutput { self.outputContent(store: store) }
        }
        updateStatusImage(nil)
        updateStatusVisibility()
        if !isRunningTests && PlayerPreference.openWindowOnLaunch.value() {
            showDesktopWindow()
        }
    }

    private func updateExpandedSurfaceState() {
        let expanded = clickPanel.isVisible || notchPanel.isVisible
        musicProvider?.setExpanded(expanded)
    }

    private func updateActivationPolicy() {
        guard !isRunningTests else { return }
        let target: NSApplication.ActivationPolicy = desktopWindow.isOpen ? .regular : .accessory
        if NSApp.activationPolicy() != target {
            NSApp.setActivationPolicy(target)
        }
    }

    private func updateStatusVisibility() {
        guard let statusItem else { return }
        let hide = previewProvider == nil && PlayerPreference.hideWhenIdle.value() && store?.state.isIdle == true
        if hide { clickPanel.dismiss() }
        statusItem.isVisible = !hide
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if statusItem?.isVisible == false && !desktopWindow.isOpen {
            showSettings()
            return false
        }
        showDesktopWindow()
        return false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if statusItem?.isVisible == false && settingsWindow?.isVisible != true && !desktopWindow.isOpen {
            showSettings()
        }
    }

    private func updateStatusPlayback(_ playback: PlaybackState?) {
        let wasHidden = waveform.isHidden
        waveform.update(playback, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        updateDiscMotion()
        if waveform.isHidden != wasHidden { updateStatusImage(artworkStore?.current) }
    }

    private func updateDiscMotion() {
        let playing = store?.state.snapshot?.playback == .playing
        statusDisc.setSpinning(playing && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    private func updateStatusImage(_ artwork: TrackArtwork?) {
        guard let button = statusItem?.button else { return }
        statusDisc.setImage(artwork?.image, trackIsLoaded: store?.state.snapshot != nil,
                            keepPrevious: artworkStore?.state == .loading)
        waveform.setTint(artworkStore?.tint, animate: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        updateDiscMotion()
        let trailingSpace = waveform.isHidden ? 0 : statusArtGap + StatusWaveformView.width
        statusDiscOffset?.constant = -trailingSpace / 2
        if statusDisc.isHidden, waveform.isHidden {
            if statusImageWidth != nil || button.image == nil {
                statusImageWidth = nil
                button.image = NSImage(systemSymbolName: "music.note", accessibilityDescription: nil)
            }
            return
        }
        let size = StatusDiscView.diameter
        let width = size + trailingSpace
        guard statusImageWidth != width else { return }
        statusImageWidth = width
        button.image = NSImage(size: CGSize(width: width, height: size), flipped: false) { _ in true }
    }

    private func startPreview() {
        let initial: ProviderState
        do {
            guard let url = Bundle.main.url(forResource: "music-provider-states", withExtension: "json") else {
                throw CocoaError(.fileNoSuchFile)
            }
            scenarios = try MockScenario.load(from: url, sampledAt: .now)
            initial = .closed
        } catch {
            initial = .unavailable("Preview data could not be loaded.")
        }
        let provider = MockMediaProvider(scenarios: scenarios, initial: initial)
        previewProvider = provider
        store = MediaStore(provider: provider, initial: initial)
    }

    @objc private func statusItemClicked() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            showStatusMenu()
            return
        }
        if clickPanel.isVisible {
            clickPanel.dismiss()
            return
        }
        guard let button = statusItem?.button, let store else { return }
        let activationPoint: CGPoint?
        if let event = NSApp.currentEvent, [.leftMouseDown, .leftMouseUp].contains(event.type) {
            activationPoint = NSEvent.mouseLocation
        } else {
            activationPoint = nil
        }
        clickPanel.prepareOutput { outputContent(store: store) }
        clickPanel.show(under: button, aligningTo: statusDisc, activationPoint: activationPoint,
                        size: PlayerPlacement.clickSize(for: store.state),
                        content: clickContent(store: store))
    }

    private func clickContent(store: MediaStore) -> some View {
        playerView(store: store)
            .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private func outputContent(store: MediaStore) -> some View {
        OutputPickerAttachment(
            state: outputPicker,
            artwork: artworkStore,
            alwaysRender: true,
            close: { [weak self] in
                guard let self else { return }
                self.closeOutputPicker(self.outputPicker, forClickPanel: true)
            },
            select: { [weak self] route in self?.selectOutput(route, picker: self?.outputPicker, forClickPanel: true) },
            openSettings: { [weak self] in self?.openSoundSettings() }
        )
    }

    private func playerView(store: MediaStore, isNotch: Bool = false) -> PlayerView {
        let showsOutputMenu = !isNotch && musicProvider != nil
        return PlayerView(
            store: store,
            isPreview: previewProvider != nil,
            retry: { [weak self] in self?.musicProvider?.retry() },
            openMusic: { [weak self] in self?.openMusic() },
            artworkStore: artworkStore,
            isNotch: isNotch,
            openOutputMenu: showsOutputMenu ? { [weak self] in
                guard let self else { return }
                self.toggleOutputPicker(self.outputPicker, forClickPanel: true)
            } : nil,
            outputPicker: showsOutputMenu ? outputPicker : nil,
            openDesktopWindow: isNotch ? nil : { [weak self] in self?.showDesktopWindow() },
            isPresented: { [weak self] in
                guard let self else { return false }
                return isNotch ? self.notchPanel.isVisible : self.clickPanel.isVisible
            },
            onSizeChange: isNotch ? nil : { [weak self] size in self?.clickPanel.setPlayerSize(size) }
        )
    }

    private func desktopView(store: MediaStore) -> DesktopPlayerView {
        let showsOutputMenu = musicProvider != nil
        return DesktopPlayerView(
            store: store,
            isPreview: previewProvider != nil,
            retry: { [weak self] in self?.musicProvider?.retry() },
            openMusic: { [weak self] in self?.openMusic() },
            openSettings: { [weak self] in self?.showSettings() },
            artworkStore: artworkStore,
            openOutputMenu: showsOutputMenu ? { [weak self] in
                guard let self else { return }
                self.toggleOutputPicker(self.desktopOutputPicker, forClickPanel: false)
            } : nil,
            closeOutputMenu: showsOutputMenu ? { [weak self] in
                guard let self else { return }
                self.closeOutputPicker(self.desktopOutputPicker, forClickPanel: false)
            } : nil,
            selectOutput: showsOutputMenu ? { [weak self] route in
                self?.selectOutput(route, picker: self?.desktopOutputPicker, forClickPanel: false)
            } : nil,
            openSoundSettings: { [weak self] in self?.openSoundSettings() },
            outputPicker: showsOutputMenu ? desktopOutputPicker : nil,
            isPresented: { [weak self] in self?.desktopWindow.isVisible == true }
        )
    }

    private func toggleOutputPicker(_ picker: OutputPickerState, forClickPanel: Bool) {
        if picker.isPresented {
            closeOutputPicker(picker, forClickPanel: forClickPanel)
            return
        }
        let taskKey = ObjectIdentifier(picker)
        guard outputPickerTasks[taskKey] == nil, let provider = musicProvider, let store,
              let track = store.state.snapshot?.identity else { return }
        picker.prepare(generation: track.sessionGeneration, macOutputs: cachedMacOutputs)
        let motion: Animation? = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? nil : (forClickPanel ? .easeOut(duration: 0.14) : .spring(duration: 0.22, bounce: 0.1))
        withAnimation(motion) { picker.isPresented = true }
        if forClickPanel { clickPanel.setOutputPickerVisible(true) }

        outputPickerTasks[taskKey] = Task { [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { self.outputPickerTasks[taskKey] = nil } }
            async let mac: Void = self.showMacOutputs(for: track, into: picker)
            do {
                let music = try await provider.outputs()
                if !Task.isCancelled, picker.isPresented, store.state.snapshot?.identity == track {
                    picker.receiveMusic(music, generation: track.sessionGeneration, error: nil)
                }
            } catch {
                if !Task.isCancelled, picker.isPresented, store.state.snapshot?.identity == track {
                    picker.receiveMusic([], generation: track.sessionGeneration, error: error.localizedDescription)
                }
            }
            await mac
        }
    }

    private var cachedMacOutputs: [SystemAudioOutput]? {
        guard let macOutputCache, macOutputCache.time.duration(to: .now) < .seconds(5) else { return nil }
        return macOutputCache.outputs
    }

    private func discoverMacOutputs() async -> [SystemAudioOutput] {
        if let macOutputTask { return await macOutputTask.value ?? [] }
        let task = Task.detached(priority: .userInitiated) { try? SystemAudioOutput.discover() }
        macOutputTask = task
        let outputs = await task.value
        macOutputTask = nil
        if let outputs { macOutputCache = (.now, outputs) }
        return outputs ?? []
    }

    private func showMacOutputs(for track: TrackIdentity, into picker: OutputPickerState) async {
        let outputs = await discoverMacOutputs()
        guard !Task.isCancelled, picker.isPresented, store?.state.snapshot?.identity == track else { return }
        picker.mac = outputs
    }

    private func closeOutputPicker(_ picker: OutputPickerState, forClickPanel: Bool) {
        let taskKey = ObjectIdentifier(picker)
        outputPickerTasks[taskKey]?.cancel()
        outputPickerTasks[taskKey] = nil
        let motion: Animation? = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .easeOut(duration: 0.14)
        withAnimation(motion) { picker.isPresented = false }
        if forClickPanel { clickPanel.setOutputPickerVisible(false) }
    }

    private func selectOutput(_ output: MusicOutput, picker: OutputPickerState?, forClickPanel: Bool) {
        guard let store, let track = store.state.snapshot?.identity else { return }
        if let picker {
            picker.invalidateMusic()
            closeOutputPicker(picker, forClickPanel: forClickPanel)
        }
        Task { await store.send(.selectOutput(output), expectedTrack: track) }
    }

    private func openSoundSettings() {
        if let sound = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension?output") {
            NSWorkspace.shared.open(sound)
        }
    }

    private func showStatusMenu() {
        clickPanel.dismiss()
        guard let button = statusItem?.button else { return }
        let menu = NSMenu()
        let windowTitle = desktopWindow.isOpen ? "Show Player Window" : "Open Player Window"
        menu.addItem(withTitle: windowTitle, action: #selector(showDesktopWindow), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Open Music", action: #selector(openMusic), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit TuneBar", action: #selector(quit), keyEquivalent: "").target = self
        menu.popUp(positioning: nil, at: CGPoint(x: button.bounds.minX, y: button.bounds.maxY), in: button)
    }

    @objc private func showAccessibleStatusMenu() -> Bool {
        showStatusMenu()
        return true
    }

    @objc private func showDesktopWindow() {
        clickPanel.dismiss()
        guard let store else { return }
        if !isRunningTests && NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        desktopWindow.show { desktopView(store: store) }
        if !NSApp.isActive { NSApp.activate() }
    }

    @objc private func togglePlaybackFromMenu() {
        guard let store, let snapshot = store.state.snapshot else { return }
        let command: MediaCommand = snapshot.playback == .playing ? .pause : .play
        Task { await store.send(command) }
    }

    @objc private func previousTrackFromMenu() {
        guard let store else { return }
        Task { await store.send(.previous) }
    }

    @objc private func nextTrackFromMenu() {
        guard let store else { return }
        Task { await store.send(.next) }
    }

    private func buildMainMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About TuneBar", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide TuneBar", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = NSMenuItem(title: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(hideOthers)
        appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        let quitItem = NSMenuItem(title: "Quit TuneBar", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        appMenu.addItem(quitItem)
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        let playbackItem = NSMenuItem()
        let playbackMenu = NSMenu(title: "Playback")
        let playPauseItem = NSMenuItem(title: "Play / Pause", action: #selector(togglePlaybackFromMenu), keyEquivalent: "p")
        playPauseItem.target = self
        playbackMenu.addItem(playPauseItem)
        let prevItem = NSMenuItem(title: "Previous Track", action: #selector(previousTrackFromMenu), keyEquivalent: "[")
        prevItem.target = self
        playbackMenu.addItem(prevItem)
        let nextItem = NSMenuItem(title: "Next Track", action: #selector(nextTrackFromMenu), keyEquivalent: "]")
        nextItem.target = self
        playbackMenu.addItem(nextItem)
        playbackMenu.addItem(.separator())
        let musicItem = NSMenuItem(title: "Open Music", action: #selector(openMusic), keyEquivalent: "")
        musicItem.target = self
        playbackMenu.addItem(musicItem)
        playbackItem.submenu = playbackMenu
        mainMenu.addItem(playbackItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(.separator())
        let playerWindowItem = NSMenuItem(title: "Player Window", action: #selector(showDesktopWindow), keyEquivalent: "0")
        playerWindowItem.target = self
        windowMenu.addItem(playerWindowItem)
        windowItem.submenu = windowMenu
        mainMenu.addItem(windowItem)

        NSApp.mainMenu = mainMenu
    }

    @objc private func openMusic() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: MusicProcess.bundleID) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
    }

    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func showSettings() {
        clickPanel.dismiss()
        guard let store else { return }
        if settingsWindow == nil {
            let controller = NSHostingController(rootView: SettingsView(
                store: store,
                scenarios: scenarios,
                onSelect: { [weak self] id in
                    guard let provider = self?.previewProvider else { return }
                    Task { await provider.select(id) }
                },
                retry: { [weak self] in self?.musicProvider?.retry() },
                onNotchHoverChange: { [weak self] enabled in self?.notchPanel.isEnabled = enabled },
                onCatalogLookupChange: { [weak self] enabled in self?.artworkStore?.setCatalogLookupEnabled(enabled) },
                onIdleVisibilityChange: { [weak self] in self?.updateStatusVisibility() },
                openDesktopWindow: { [weak self] in self?.showDesktopWindow() },
                listenBrainz: listenBrainz,
                lastFM: lastFM
            ))
            let window = NSWindow(contentViewController: controller)
            window.title = "TuneBar Settings"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
        }
        if !NSApp.isActive { NSApp.activate() }
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        dismissPlayersForContextChange()
    }

    private func observeDisplayContext() {
        observe(NSWorkspace.accessibilityDisplayOptionsDidChangeNotification) { app in
            app.updateStatusPlayback(app.store?.state.snapshot?.playback)
            app.statusSelection.updateHighlight()
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                app.statusDisc.stopArtworkTransition()
            }
        }
        observe(NSWorkspace.didActivateApplicationNotification) { app in
            if NSWorkspace.shared.frontmostApplication?.bundleIdentifier != Bundle.main.bundleIdentifier {
                app.clickPanel.dismiss()
            }
        }
        observe(NSWorkspace.activeSpaceDidChangeNotification) { $0.dismissPlayersForContextChange() }
        observe(NSWorkspace.screensDidSleepNotification) { app in
            app.sendListeningEvent(.discontinuity)
            app.notchPanel.setDisplaysAwake(false)
            app.dismissPlayersForContextChange()
        }
        observe(NSWorkspace.screensDidWakeNotification) { $0.notchPanel.setDisplaysAwake(true) }
        observe(NSWorkspace.sessionDidResignActiveNotification) { app in
            app.sendListeningEvent(.discontinuity)
            app.notchPanel.setSessionAvailable(false)
            app.dismissPlayersForContextChange()
        }
        observe(NSWorkspace.sessionDidBecomeActiveNotification) { $0.notchPanel.setSessionAvailable(true) }
        observe(NSWorkspace.willSleepNotification) { $0.sendListeningEvent(.discontinuity) }
        observe(NSWorkspace.didWakeNotification) { $0.sendListeningEvent(.discontinuity) }
    }

    private func sendListeningEvent(_ event: ListeningEvent) {
        listenBrainz?.receive(event)
        lastFM?.receive(event)
    }

    private func observe(_ name: NSNotification.Name, _ action: @escaping @MainActor @Sendable (AppDelegate) -> Void) {
        let observer = NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) {
            [weak self] _ in
            Task { @MainActor in if let self { action(self) } }
        }
        workspaceObservers.append(observer)
    }

    private func dismissPlayersForContextChange() {
        notchPanel.resetContext()
        clickPanel.dismiss()
    }

    func applicationWillTerminate(_ notification: Notification) {
        for task in outputPickerTasks.values { task.cancel() }
        outputPickerTasks.removeAll()
        desktopWindow.close()
        notchPanel.setTrackReady(false)
        clickPanel.dismiss()
        store?.stopObserving()
        artworkStore?.update(to: nil)
        musicProvider?.stopMonitoring()
        for observer in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
    }
}

@MainActor
private final class StatusSelectionView: NSView {
    var panelOpen = false { didSet { updateHighlight() } }
    private var hovered = false
    private var tracking: NSTrackingArea?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 13.5
        layer?.borderWidth = 0.75
        layer?.opacity = 0
        layer?.transform = CATransform3DMakeScale(0.8, 1, 1)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Status selection is created in code.") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        let foreground = NSColor.labelColor
        layer?.backgroundColor = foreground.withAlphaComponent(0.12).cgColor
        layer?.borderColor = foreground.withAlphaComponent(0.18).cgColor
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        updateHighlight()
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        updateHighlight()
    }

    func updateHighlight() {
        guard let layer else { return }
        let opacity: Float = panelOpen ? 1 : hovered ? 0.72 : 0
        let scale = CATransform3DMakeScale(panelOpen || hovered ? 1 : 0.8, 1, 1)
        let previous = layer.presentation() ?? layer
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = previous.opacity
        fade.toValue = opacity
        let expand = CABasicAnimation(keyPath: "transform")
        expand.fromValue = previous.transform
        expand.toValue = scale
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = opacity
        layer.transform = scale
        CATransaction.commit()
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let motion = CAAnimationGroup()
            motion.duration = 0.19
            motion.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            fade.duration = motion.duration
            expand.duration = motion.duration
            motion.animations = [fade, expand]
            layer.add(motion, forKey: "selection")
        } else {
            layer.removeAnimation(forKey: "selection")
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
