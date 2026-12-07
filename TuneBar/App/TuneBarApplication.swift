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
    private let clickPanel = ClickPlayerPanel()
    private let notchPanel = NotchPlayerPanel()
    private var workspaceObservers: [NSObjectProtocol] = []
    private var settingsWindow: NSWindow?
    private var playerMenuTask: Task<Void, Never>?
    private var previewProvider: MockMediaProvider?
    private var musicProvider: MusicMediaProvider?
    private var store: MediaStore?
    private var artworkStore: ArtworkStore?
    private var scenarios: [MockScenario] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        let process = ProcessInfo.processInfo
        if process.arguments.contains("--preview") || process.environment["TUNEBAR_PREVIEW"] == "1" {
            startPreview()
        } else {
            let provider = MusicMediaProvider()
            musicProvider = provider
            store = MediaStore(provider: provider, initial: .closed)
            let artwork = ArtworkStore(provider: provider)
            artwork.onChange = { [weak self] image in self?.updateStatusImage(image) }
            artworkStore = artwork
            provider.startMonitoring()
        }

        store?.onTrackChange = { [weak self] track in
            self?.artworkStore?.update(to: track)
            self?.notchPanel.setTrackReady(track != nil)
        }
        clickPanel.onVisibilityChange = { [weak self] visible in
            guard let self else { return }
            if !visible { self.playerMenuTask?.cancel() }
            self.notchPanel.setClickPlayerOpen(visible)
            self.musicProvider?.setExpanded(visible)
        }
        notchPanel.onVisibilityChange = { [weak self] visible in
            self?.musicProvider?.setExpanded(visible)
        }
        notchPanel.content = { [weak self] in
            guard let self, let store = self.store, store.state.snapshot != nil else { return nil }
            return self.playerView(store: store, isNotch: true)
        }
        observeDisplayContext()
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            let label = previewProvider == nil ? "TuneBar" : "TuneBar Preview"
            button.setAccessibilityLabel(label)
            button.toolTip = label
            button.target = self
            button.action = #selector(statusItemClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item
        updateStatusImage(nil)
    }

    private func updateStatusImage(_ artwork: TrackArtwork?) {
        guard let button = statusItem?.button else { return }
        guard let artwork else {
            button.image = NSImage(systemSymbolName: "music.note", accessibilityDescription: nil)
            return
        }
        let image = NSImage(cgImage: artwork.image, size: .zero)
        let disc = NSImage(size: CGSize(width: 23, height: 23), flipped: false) { bounds in
            NSBezierPath(ovalIn: bounds).addClip()
            let scale = max(bounds.width / image.size.width, bounds.height / image.size.height)
            let scaled = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            let rect = CGRect(x: bounds.midX - scaled.width / 2, y: bounds.midY - scaled.height / 2,
                              width: scaled.width, height: scaled.height)
            image.draw(in: rect)
            return true
        }
        disc.isTemplate = false
        button.image = disc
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
        clickPanel.show(under: button, activationPoint: activationPoint, content: playerView(store: store))
    }

    private func playerView(store: MediaStore, isNotch: Bool = false) -> PlayerView {
        let showsMenus = !isNotch && musicProvider != nil
        return PlayerView(
            store: store,
            isPreview: previewProvider != nil,
            retry: { [weak self] in self?.musicProvider?.retry() },
            artworkStore: artworkStore,
            isNotch: isNotch,
            openPlaylistMenu: showsMenus ? { [weak self] in self?.showPlayerMenu(.playlist) } : nil,
            openOutputMenu: showsMenus ? { [weak self] in self?.showPlayerMenu(.output) } : nil
        )
    }

    private enum PlayerMenu {
        case playlist, output
    }

    private func showPlayerMenu(_ kind: PlayerMenu) {
        guard playerMenuTask == nil, let provider = musicProvider, let store,
              let track = store.state.snapshot?.identity else { return }
        let point = NSEvent.mouseLocation
        playerMenuTask = Task { [weak self] in
            guard let self else { return }
            defer { self.playerMenuTask = nil }
            let menu = NSMenu()
            menu.autoenablesItems = false
            do {
                switch kind {
                case .playlist:
                    let choices = try await provider.playlists()
                    let playlistMenu = NSMenu(title: "Add to Playlist")
                    playlistMenu.autoenablesItems = false
                    for playlist in choices {
                        playlistMenu.addItem(PlayerMenuItem(title: playlist.name) {
                            Task { await store.send(.addToPlaylist(playlist), expectedTrack: track) }
                        })
                    }
                    if choices.isEmpty { playlistMenu.addItem(self.unavailableMenuItem("No editable playlists")) }
                    let add = NSMenuItem(title: "Add to Playlist", action: nil, keyEquivalent: "")
                    add.submenu = playlistMenu
                    menu.addItem(add)
                case .output:
                    let outputs = try await provider.outputs()
                    for output in outputs {
                        let item = PlayerMenuItem(title: output.name) {
                            Task { await store.send(.selectOutput(output), expectedTrack: track) }
                        }
                        item.state = output.selected ? .on : .off
                        menu.addItem(item)
                    }
                    if outputs.isEmpty { menu.addItem(self.unavailableMenuItem("No Music outputs available")) }
                }
            } catch {
                menu.addItem(self.unavailableMenuItem(error.localizedDescription))
            }
            guard !Task.isCancelled, store.state.snapshot?.identity == track else { return }
            self.clickPanel.popUp(menu, at: point)
        }
    }

    private func unavailableMenuItem(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private func showStatusMenu() {
        clickPanel.dismiss()
        guard let button = statusItem?.button else { return }
        let menu = NSMenu()
        menu.addItem(withTitle: "Open Music", action: #selector(openMusic), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit TuneBar", action: #selector(quit), keyEquivalent: "").target = self
        menu.popUp(positioning: nil, at: CGPoint(x: button.bounds.minX, y: button.bounds.maxY), in: button)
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
                onNotchHoverChange: { [weak self] enabled in self?.notchPanel.isEnabled = enabled }
            ))
            let window = NSWindow(contentViewController: controller)
            window.title = "TuneBar Settings"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
        }
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        dismissPlayersForContextChange()
    }

    private func observeDisplayContext() {
        observe(NSWorkspace.didActivateApplicationNotification) { app in
            if NSWorkspace.shared.frontmostApplication?.bundleIdentifier != Bundle.main.bundleIdentifier {
                app.clickPanel.dismiss()
            }
        }
        observe(NSWorkspace.activeSpaceDidChangeNotification) { $0.dismissPlayersForContextChange() }
        observe(NSWorkspace.screensDidSleepNotification) { app in
            app.notchPanel.setDisplaysAwake(false)
            app.dismissPlayersForContextChange()
        }
        observe(NSWorkspace.screensDidWakeNotification) { $0.notchPanel.setDisplaysAwake(true) }
        observe(NSWorkspace.sessionDidResignActiveNotification) { app in
            app.notchPanel.setSessionAvailable(false)
            app.dismissPlayersForContextChange()
        }
        observe(NSWorkspace.sessionDidBecomeActiveNotification) { $0.notchPanel.setSessionAvailable(true) }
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
private final class PlayerMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(invoke), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("Player menu items are created in code.") }

    @objc private func invoke() { handler() }
}
