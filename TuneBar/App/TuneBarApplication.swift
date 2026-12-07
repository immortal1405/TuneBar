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
private final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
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

        popover.behavior = .transient
        popover.delegate = self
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
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        guard let button = statusItem?.button, let store else { return }
        popover.contentViewController = NSHostingController(rootView: PlayerView(
            store: store,
            openSettings: { [weak self] in self?.showSettings() },
            quit: { NSApp.terminate(nil) },
            isPreview: previewProvider != nil,
            retry: { [weak self] in self?.musicProvider?.retry() }
        ))
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        musicProvider?.setExpanded(true)
    }

    func popoverDidClose(_ notification: Notification) {
        popover.contentViewController = nil
        musicProvider?.setExpanded(false)
    }

    private func showSettings() {
        popover.performClose(nil)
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
        store?.stopObserving()
        musicProvider?.stopMonitoring()
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
    }
}
