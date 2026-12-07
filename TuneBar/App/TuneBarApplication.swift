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
    private var settingsWindow: NSWindow?
    private var previewProvider: MockMediaProvider?
    private var musicProvider: MusicMediaProvider?
    private var store: MediaStore?
    private var scenarios: [MockScenario] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        let process = ProcessInfo.processInfo
        if process.arguments.contains("--preview") || process.environment["TUNEBAR_PREVIEW"] == "1" {
            startPreview()
        } else {
            let provider = MusicMediaProvider()
            musicProvider = provider
            store = MediaStore(provider: provider, initial: .closed)
            provider.startMonitoring()
        }

        clickPanel.onVisibilityChange = { [weak self] visible in
            self?.musicProvider?.setExpanded(visible)
        }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "music.note", accessibilityDescription: nil)
            let label = previewProvider == nil ? "TuneBar" : "TuneBar Preview"
            button.setAccessibilityLabel(label)
            button.toolTip = label
            button.target = self
            button.action = #selector(togglePopover)
        }
        statusItem = item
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

    @objc private func togglePopover() {
        if clickPanel.isVisible {
            clickPanel.dismiss()
            return
        }
        guard let button = statusItem?.button, let store else { return }
        clickPanel.show(under: button, content: PlayerView(
            store: store,
            openSettings: { [weak self] in self?.showSettings() },
            quit: { NSApp.terminate(nil) },
            isPreview: previewProvider != nil,
            retry: { [weak self] in self?.musicProvider?.retry() }
        ))
    }

    private func showSettings() {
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
                retry: { [weak self] in self?.musicProvider?.retry() }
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

    func applicationWillTerminate(_ notification: Notification) {
        clickPanel.dismiss()
        store?.stopObserving()
        musicProvider?.stopMonitoring()
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
    }
}
