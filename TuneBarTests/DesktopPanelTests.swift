import AppKit
import SwiftUI
import Testing
@testable import TuneBar

// These tests share AppKit's key window and would dismiss each other's panels in parallel.
@Suite(.serialized)
struct DesktopPanelTests {
    private let sampleTime = ContinuousClock.now

    @Test @MainActor
    func outsideClickDismissesThePanelAndLeavesTheStatusButtonToItsToggle() throws {
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        defer { NSStatusBar.system.removeStatusItem(status) }
        let button = try #require(status.button)
        let window = try #require(button.window)
        let screen = try #require(window.screen)
        let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
        let panel = ClickPlayerPanel()
        var visibility: [Bool] = []
        panel.onVisibilityChange = { visibility.append($0) }
        defer { panel.dismiss() }

        panel.show(under: button, content: Text("TuneBar"))
        try #require(panel.isVisible)
        #expect(visibility == [true])
        panel.dismissForExternalClick(at: CGPoint(x: anchor.midX, y: anchor.midY))
        #expect(panel.isVisible)
        panel.dismissForExternalClick(at: CGPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY))
        #expect(!panel.isVisible)
        #expect(visibility == [true, false])
    }

    @Test @MainActor
    func clickPanelResizesTheSameWindowAsPlaybackComesAndGoes() async throws {
        let provider = MockMediaProvider(scenarios: try fixtures())
        let store = MediaStore(provider: provider, initial: .closed)
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let panel = ClickPlayerPanel(dismissesOnResignKey: false)
        defer {
            panel.dismiss()
            NSStatusBar.system.removeStatusItem(status)
            store.stopObserving()
        }
        let button = try #require(status.button)
        let previousWindows = Set(NSApp.windows.map(ObjectIdentifier.init))
        let content = PlayerView(store: store, onSizeChange: { [weak panel] size in panel?.setPlayerSize(size) })
        panel.show(under: button, size: PlayerPlacement.standbySize, content: content)
        let window = try #require(NSApp.windows.first { !previousWindows.contains(ObjectIdentifier($0)) && $0.isVisible })
        checkOverlay(window)
        let top = window.frame.maxY
        #expect(window.frame.size == PlayerPlacement.standbySize)

        await provider.select("playing")
        for _ in 0..<50 where window.frame.size != PlayerPlacement.clickSize {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(store.state.snapshot != nil)
        #expect(window.frame.size == PlayerPlacement.clickSize)
        #expect(window.frame.maxY == top)

        await provider.select("closed")
        for _ in 0..<50 where window.frame.size != PlayerPlacement.standbySize {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(window.frame.size == PlayerPlacement.standbySize)
        #expect(window.frame.maxY == top && panel.isVisible)
    }

    @Test @MainActor
    func outputPickerOpensInAttachedPanelWithoutClosingOrResizingPlayer() throws {
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let panel = ClickPlayerPanel(dismissesOnResignKey: false)
        defer {
            panel.dismiss()
            NSStatusBar.system.removeStatusItem(status)
        }
        let button = try #require(status.button)
        let screen = try #require(button.window?.screen)
        var visibility: [Bool] = []
        panel.onVisibilityChange = { visibility.append($0) }

        let outputState = OutputPickerState()
        let beforeWindows = Set(NSApp.windows.map(ObjectIdentifier.init))
        panel.prepareOutput {
            OutputPickerAttachment(state: outputState, artwork: nil, alwaysRender: true,
                                   close: {}, select: { _ in }, openSettings: {})
        }
        panel.show(under: button, size: PlayerPlacement.clickSize, content: Text("Player"))
        let mainWindow = try #require(NSApp.windows.first {
            !beforeWindows.contains(ObjectIdentifier($0)) && $0.isVisible && $0.canBecomeKey
        })
        let initialFrame = mainWindow.frame

        panel.setOutputPickerVisible(true)
        #expect(panel.isVisible)
        #expect(panel.isOutputPickerVisible)
        #expect(visibility == [true])
        #expect(mainWindow.frame == initialFrame)

        let outputWindow = try #require(NSApp.windows.first {
            !beforeWindows.contains(ObjectIdentifier($0)) && $0 !== mainWindow && $0.isVisible
        })
        checkOverlay(outputWindow)
        #expect(!outputWindow.canBecomeKey)
        #expect(outputWindow.frame.maxY <= mainWindow.frame.minY + 1)

        panel.setOutputPickerVisible(false)
        #expect(panel.isVisible)
        #expect(!panel.isOutputPickerVisible)
        #expect(visibility == [true])
        #expect(mainWindow.frame == initialFrame)

        panel.setOutputPickerVisible(true)
        #expect(panel.isOutputPickerVisible)
        panel.dismissForExternalClick(at: CGPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY))
        #expect(!panel.isVisible)
        #expect(!panel.isOutputPickerVisible)
        #expect(visibility == [true, false])
    }

    @Test @MainActor
    func notchHoverWaitsForDwellAndAllowsMovingIntoThePanel() throws {
        let previews = try fixtures()
        let playing = try #require(previews.first { $0.id == "playing" })
        let provider = MockMediaProvider(scenarios: previews, initial: playing.state)
        let store = MediaStore(provider: provider, initial: playing.state)
        defer { store.stopObserving() }
        let screen = try #require(NSScreen.main).frame
        let safeTop = screen.maxY - 38
        let visible = CGRect(x: screen.minX, y: screen.minY, width: screen.width, height: screen.height - 38)
        let left = CGRect(x: screen.minX, y: safeTop, width: screen.width / 2 - 104, height: 38)
        let right = CGRect(x: screen.midX + 104, y: safeTop, width: left.width, height: 38)
        let geometry = try #require(NotchPlacement(screen: screen, visible: visible, topInset: 38, left: left, right: right))
        let previousWindows = Set(NSApp.windows.map(ObjectIdentifier.init))
        let player = NotchPlayerPanel()
        defer { player.setTrackReady(false) }
        var changes: [Bool] = []
        player.onVisibilityChange = { changes.append($0) }
        player.content = { PlayerView(store: store, isNotch: true) }
        let entry = CGPoint(x: geometry.trigger.midX, y: geometry.trigger.maxY - 1)
        let card = CGPoint(x: geometry.panel.midX, y: geometry.panel.midY)
        let elsewhere = CGPoint(x: screen.midX, y: screen.midY)
        let approach = CGPoint(x: geometry.trigger.midX, y: safeTop - 5)

        player.movePointer(to: approach, over: geometry, at: sampleTime - .milliseconds(120))
        player.movePointer(to: approach, over: geometry, at: sampleTime - .milliseconds(30))
        #expect(changes.isEmpty)
        player.movePointer(to: entry, over: geometry, at: sampleTime)
        player.movePointer(to: entry, over: geometry, at: sampleTime + .milliseconds(12))
        #expect(changes.isEmpty)
        player.movePointer(to: entry, over: geometry, at: sampleTime + .milliseconds(20))
        let overlay = try #require(NSApp.windows.first { !previousWindows.contains(ObjectIdentifier($0)) && $0.isVisible })
        checkOverlay(overlay)
        player.movePointer(to: card, over: geometry, at: sampleTime + .milliseconds(700))
        #expect(changes == [true])
        player.movePointer(to: elsewhere, over: nil, at: sampleTime + .milliseconds(800))
        player.movePointer(to: elsewhere, over: nil, at: sampleTime + .milliseconds(870))
        #expect(changes == [true])
        player.movePointer(to: elsewhere, over: nil, at: sampleTime + .milliseconds(890))
        #expect(changes == [true, false])

        player.movePointer(to: entry, over: geometry, at: sampleTime + .milliseconds(1_200))
        player.movePointer(to: entry, over: geometry, at: sampleTime + .milliseconds(1_235))
        player.setClickPlayerOpen(true)
        #expect(changes == [true, false, true, false])
    }

    @Test @MainActor
    func desktopPlayerWindowStaysOptionalAndLeavesMenuBarActiveWhenClosed() async throws {
        let previews = try fixtures()
        let playing = try #require(previews.first { $0.id == "playing" })
        let provider = MockMediaProvider(scenarios: previews, initial: playing.state)
        let store = MediaStore(provider: provider, initial: playing.state)
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let desktop = DesktopPlayerWindow(autosaveName: nil)
        defer {
            desktop.close()
            NSStatusBar.system.removeStatusItem(status)
            store.stopObserving()
        }

        var visibility: [Bool] = []
        var openStates: [Bool] = []
        desktop.onVisibilityChange = { visibility.append($0) }
        desktop.onOpenStateChange = { openStates.append($0) }

        let previousWindows = Set(NSApp.windows.map(ObjectIdentifier.init))
        desktop.show { DesktopPlayerView(store: store, isPresented: { desktop.isVisible }) }

        let window = try #require(NSApp.windows.first { !previousWindows.contains(ObjectIdentifier($0)) && $0.isVisible })
        #expect(window.styleMask.contains([.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]))
        #expect(!window.styleMask.contains(.nonactivatingPanel))
        #expect(desktop.isVisible)
        #expect(desktop.isOpen)
        #expect(visibility == [true])
        #expect(openStates == [true])

        // Opening another window or resigning key keeps the desktop window open.
        let sibling = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 120, height: 120),
                               styleMask: [.titled, .closable], backing: .buffered, defer: false)
        sibling.isReleasedWhenClosed = false
        sibling.makeKeyAndOrderFront(nil)
        defer { sibling.close() }
        #expect(desktop.isVisible)
        #expect(desktop.isOpen)

        desktop.close()
        #expect(!desktop.isVisible)
        #expect(!desktop.isOpen)
        #expect(visibility == [true, false])
        #expect(openStates == [true, false])
        #expect(status.isVisible)

        // Reopening reuses the window cleanly.
        desktop.show { DesktopPlayerView(store: store, isPresented: { desktop.isVisible }) }
        #expect(desktop.isVisible)
        #expect(desktop.isOpen)
        #expect(visibility == [true, false, true])
        #expect(openStates == [true, false, true])
    }

    @MainActor
    private func checkOverlay(_ window: NSWindow) {
        #expect(window.collectionBehavior.contains([.canJoinAllSpaces, .fullScreenAuxiliary, .canJoinAllApplications]))
        #expect(!window.collectionBehavior.contains(.fullScreenNone))
        #expect(!window.hidesOnDeactivate)
        #expect(window.styleMask.contains(.nonactivatingPanel))
    }

    private func fixtures() throws -> [MockScenario] {
        let url = try #require(Bundle.main.url(forResource: "music-provider-states", withExtension: "json"))
        return try MockScenario.load(from: url, sampledAt: sampleTime)
    }
}
