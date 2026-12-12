import AppKit
import SwiftUI
import Testing
@testable import TuneBar

struct PlaybackTests {
    @Test
    func onlyClosedMusicAndNoTrackAreIdle() throws {
        #expect(ProviderState.closed.isIdle)
        #expect(ProviderState.noTrack.isIdle)
        #expect(!ProviderState.connecting.isIdle)
        #expect(!ProviderState.consentRequired.isIdle)
        #expect(!ProviderState.permissionRequired.isIdle)
        #expect(!ProviderState.unavailable("Timed out").isIdle)
        #expect(try !fixture("paused").state.isIdle)
        #expect(try !fixture("stopped").state.isIdle)
    }

    @Test
    func preferencesKeepExistingDefaultsAndStoredKeys() throws {
        let suite = "TuneBarTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(PlayerPreference.notchHover.value(in: defaults))
        #expect(!PlayerPreference.hideWhenIdle.value(in: defaults))
        #expect(!PlayerPreference.totalDuration.value(in: defaults))
        #expect(!PlayerPreference.catalogArtwork.value(in: defaults))

        defaults.set(false, forKey: "notchHoverEnabled")
        defaults.set(true, forKey: "hideWhenIdle")
        defaults.set(true, forKey: "playerShowsTotalDuration")
        defaults.set(true, forKey: "lookupMissingAlbumCovers")
        let reopened = try #require(UserDefaults(suiteName: suite))
        #expect(!PlayerPreference.notchHover.value(in: reopened))
        #expect(PlayerPreference.hideWhenIdle.value(in: reopened))
        #expect(PlayerPreference.totalDuration.value(in: reopened))
        #expect(PlayerPreference.catalogArtwork.value(in: reopened))
    }

    @Test
    func trackTextScrollsOnlyWhenItOverflowsAndMotionIsAllowed() {
        #expect(TrackTextScroll.distance(textWidth: 140, availableWidth: 150, reduceMotion: false) == nil)
        #expect(TrackTextScroll.distance(textWidth: 151, availableWidth: 150, reduceMotion: false) == nil)
        #expect(TrackTextScroll.distance(textWidth: 240, availableWidth: 150, reduceMotion: true) == nil)
        #expect(TrackTextScroll.distance(textWidth: 240, availableWidth: 0, reduceMotion: false) == nil)
        #expect(TrackTextScroll.distance(textWidth: 240, availableWidth: 150, reduceMotion: false) == 268)
    }

    private let sampleTime = ContinuousClock.now

    @Test
    func timelineAdvancesWhilePlayingAndClampsAtDuration() throws {
        let playing = try fixture("playing")
        let track = try #require(playing.state.snapshot)
        let anchor = TimelineAnchor(snapshot: track)

        #expect(anchor.elapsed(at: sampleTime - .seconds(1)) == 52)
        #expect(anchor.elapsed(at: sampleTime + .milliseconds(1_500)) == 53.5)
        #expect(anchor.elapsed(at: sampleTime + .seconds(200)) == 186)
        #expect(anchor.remaining(at: sampleTime + .seconds(200)) == 0)
    }

    @Test
    func timelineFreezesForPausedOrStoppedTracks() throws {
        for scenarioID in ["paused", "stopped"] {
            let track = try #require(fixture(scenarioID).state.snapshot)
            let anchor = TimelineAnchor(snapshot: track)
            #expect(anchor.elapsed(at: sampleTime + .seconds(100)) == track.positionSeconds)
        }
    }

    @Test
    func timelineWaitsForMusicToReportAnAdvancingPlayhead() throws {
        let track = try #require(fixture("playing").state.snapshot)
        let delayed = TimelineAnchor(snapshot: track.resampled(position: 0, at: sampleTime, playback: .playing))
        #expect(delayed.isWaitingForPosition(since: sampleTime, at: sampleTime))
        #expect(delayed.elapsed(at: sampleTime + .seconds(2)) == 0)
        let later = sampleTime + .seconds(5)
        let stillAtZero = TimelineAnchor(snapshot: track.resampled(position: 0, at: later, playback: .playing))
        #expect(!stillAtZero.isWaitingForPosition(since: sampleTime, at: later))
        #expect(stillAtZero.elapsed(at: later) == 0)

        let started = TimelineAnchor(snapshot: track.resampled(position: 0.5, at: sampleTime, playback: .playing))
        #expect(!started.isWaitingForPosition(since: sampleTime, at: sampleTime))
        #expect(started.elapsed(at: sampleTime + .seconds(1)) == 1.5)

        let paused = TimelineAnchor(snapshot: track.resampled(position: 0, at: sampleTime, playback: .paused))
        #expect(!paused.isWaitingForPosition(since: sampleTime, at: sampleTime))

        let unavailable = TimelineAnchor(snapshot: track.resampled(position: nil, at: sampleTime, playback: .playing))
        #expect(!unavailable.isWaitingForPosition(since: sampleTime, at: sampleTime))
        #expect(unavailable.elapsed(at: sampleTime) == nil)

        let preview = TimelineAnchor(snapshot: delayed.snapshot, projectsFromZero: true)
        #expect(!preview.isWaitingForPosition(since: sampleTime, at: sampleTime))
        #expect(preview.elapsed(at: sampleTime + .seconds(2)) == 2)
    }

    @Test
    func unknownDurationAndInvalidNumericValuesAreUnavailable() throws {
        let station = try #require(fixture("unknown-duration").state.snapshot)
        let anchor = TimelineAnchor(snapshot: station)
        #expect(anchor.elapsed(at: sampleTime) == nil)
        #expect(anchor.remaining(at: sampleTime) == nil)
        #expect(!station.canSeek)

        let invalid = MediaSnapshot(
            identity: station.identity,
            title: " ",
            artist: nil,
            album: nil,
            durationSeconds: .infinity,
            positionSeconds: .nan,
            sampledAt: sampleTime,
            playback: .unknown,
            capabilities: station.capabilities
        )
        #expect(invalid.title == "Unknown track")
        #expect(invalid.positionSeconds == nil)
        #expect(invalid.durationSeconds == nil)
    }

    @Test
    func mockTransportPublishesConfirmedStateAndGuardsTrackIdentity() async throws {
        let previews = try fixtures()
        let provider = MockMediaProvider(scenarios: previews, now: { sampleTime })
        var updates = await provider.updates().makeAsyncIterator()
        #expect(await updates.next() == .closed)

        await provider.select("playing")
        let playing = try #require(await updates.next()?.snapshot)

        try await provider.send(.pause, expectedTrack: playing.identity)
        let paused = try #require(await updates.next()?.snapshot)
        #expect(paused.playback == .paused)

        try await provider.send(.seek(seconds: 60), expectedTrack: paused.identity)
        let sought = try #require(await updates.next()?.snapshot)
        #expect(sought.playback == .paused)
        #expect(sought.positionSeconds == 60)

        try await provider.send(.play, expectedTrack: sought.identity)
        #expect(await updates.next()?.snapshot?.playback == .playing)

        try await provider.send(.next, expectedTrack: playing.identity)
        let next = try #require(await updates.next()?.snapshot)
        #expect(next.identity != playing.identity)
        #expect(next.positionSeconds == 0)

        await #expect(throws: MockMediaProvider.CommandError.trackChanged) {
            try await provider.send(.seek(seconds: 90), expectedTrack: playing.identity)
        }

        try await provider.send(.previous, expectedTrack: next.identity)
        #expect(await updates.next()?.snapshot?.identity == playing.identity)
    }

    @Test @MainActor
    func eachBundledScenarioRendersInThePlayer() throws {
        let previews = try fixtures()
        #expect(Set(previews.map(\.id)) == [
            "playing", "paused", "next-track", "unknown-duration", "closed",
            "connecting", "stopped", "no-track", "permission-denied", "timeout",
        ])

        for preview in previews {
            let provider = MockMediaProvider(scenarios: previews, initial: preview.state)
            let store = MediaStore(provider: provider, initial: preview.state)
            defer { store.stopObserving() }
            let renderer = ImageRenderer(content: PlayerView(store: store))
            let image = try #require(renderer.nsImage)
            #expect(image.size == PlayerPlacement.clickSize(for: preview.state), Comment(rawValue: preview.id))
        }
    }

    @Test @MainActor
    func standbyAndRecoveryCardsFitWithTheirActions() throws {
        for state in [ProviderState.closed, .noTrack, .connecting, .consentRequired, .permissionRequired] {
            let provider = MockMediaProvider(scenarios: [], initial: state)
            let store = MediaStore(provider: provider, initial: state)
            defer { store.stopObserving() }
            let view = PlayerView(store: store, isPreview: false, retry: {}, openMusic: {})
            let image = try #require(ImageRenderer(content: view).nsImage)
            let expected: CGSize = state == .permissionRequired || state == .consentRequired
                ? PlayerPlacement.recoverySize : PlayerPlacement.standbySize
            #expect(image.size == expected)
        }
    }

    @Test @MainActor
    func clickPanelResizesTheSameWindowAsPlaybackComesAndGoes() async throws {
        let provider = MockMediaProvider(scenarios: try fixtures())
        let store = MediaStore(provider: provider, initial: .closed)
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let panel = ClickPlayerPanel()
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
    func outputActionIsBoundToTheTrackForWhichTheMenuWasOpened() async throws {
        let active = try #require(fixture("playing").state.snapshot)
        let previous = try #require(fixture("next-track").state.snapshot)
        let provider = RecordingPlayerActions(snapshot: active)
        let store = MediaStore(provider: provider, initial: .ready(active))
        defer { store.stopObserving() }
        let output = MusicOutput(id: 1, name: "Example Output", selected: false)

        await store.send(.selectOutput(output), expectedTrack: previous.identity)
        #expect(await provider.sentTracks.isEmpty)
        #expect(store.actionFeedback == "The active track changed.")

        await store.send(.selectOutput(output), expectedTrack: active.identity)
        #expect(await provider.sentTracks == [active.identity])
        #expect(store.actionFeedback == "Music output: Example Output")
    }

    @Test @MainActor
    func trackRendersInBothPlayerLayouts() throws {
        let previews = try fixtures()
        let playing = try #require(previews.first { $0.id == "playing" })
        let provider = MockMediaProvider(scenarios: previews, initial: playing.state)
        let store = MediaStore(provider: provider, initial: playing.state)
        defer { store.stopObserving() }
        let click = PlayerView(store: store)
        let notch = PlayerView(store: store, isNotch: true)

        let light = try #require(ImageRenderer(content: click.environment(\.colorScheme, .light)).nsImage)
        let dark = try #require(ImageRenderer(content: click.environment(\.colorScheme, .dark)).nsImage)
        let hover = try #require(ImageRenderer(content: notch.environment(\.colorScheme, .dark)).nsImage)
        #expect(light.size == PlayerPlacement.clickSize)
        #expect(dark.size == light.size)
        #expect(hover.size == NotchPlacement.panelSize)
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

    private func fixtures() throws -> [MockScenario] {
        let url = try #require(Bundle.main.url(forResource: "music-provider-states", withExtension: "json"))
        return try MockScenario.load(from: url, sampledAt: sampleTime)
    }

    private func fixture(_ id: MockScenario.ID) throws -> MockScenario {
        try #require(fixtures().first(where: { $0.id == id }))
    }
}

private actor RecordingPlayerActions: MediaProvider {
    let snapshot: MediaSnapshot
    private(set) var sentTracks: [TrackIdentity] = []

    init(snapshot: MediaSnapshot) { self.snapshot = snapshot }

    func currentSnapshot() -> MediaSnapshot? { snapshot }

    func updates() -> AsyncStream<ProviderState> {
        AsyncStream { continuation in
            continuation.yield(.ready(snapshot))
            continuation.finish()
        }
    }

    func send(_ command: MediaCommand, expectedTrack: TrackIdentity) {
        sentTracks.append(expectedTrack)
    }
}
