import Foundation
import Testing
@testable import TuneBar

struct MusicProviderTests {
    @Test @MainActor
    func consentIsRequestedExplicitlyAndDenialRetryOnlyReads() async throws {
        let events = ControlledMusicEvents(readError: .consentNeeded, authorizationError: .permissionDenied)
        let provider = MusicMediaProvider(events: events)
        defer { provider.stopMonitoring() }
        var updates = provider.updates().makeAsyncIterator()
        provider.setProcess(MusicProcess(pid: 100, launchedAt: nil))
        while let state = await updates.next(), state != .consentRequired {}
        #expect(await events.authorizationCount == 0)
        #expect(await events.readCount == 1)

        provider.setExpanded(true)
        provider.retry()
        while let state = await updates.next(), state != .permissionRequired {}
        #expect(await events.authorizationCount == 1)
        #expect(await events.readCount == 1)

        await events.setReadError(nil)
        provider.retry()
        #expect(await nextTrack(from: &updates) != nil)
        #expect(await events.authorizationCount == 1)
        #expect(await events.readCount == 2)
    }

    @Test @MainActor
    func processChangeDiscardsAnInFlightSnapshot() async throws {
        let events = ControlledMusicEvents(holdFirstRead: true)
        let provider = MusicMediaProvider(events: events)
        defer { provider.stopMonitoring() }
        var updates = provider.updates().makeAsyncIterator()
        var started = events.started.makeAsyncIterator()
        provider.setProcess(MusicProcess(pid: 101, launchedAt: nil))
        let initial = try #require(await started.next())

        provider.setProcess(nil)
        #expect(await updates.next() == .closed)
        provider.setProcess(MusicProcess(pid: 102, launchedAt: nil))
        await events.finishFirstRead()

        let track = try #require(await nextTrack(from: &updates))
        #expect(track.identity.itemKey == "pid:102")
        #expect(track.identity.sessionGeneration != initial.generation)
        #expect(await events.readCount == 2)
    }

    @Test @MainActor
    func transportRefreshesTheConfirmedState() async throws {
        let events = ControlledMusicEvents()
        let provider = MusicMediaProvider(events: events)
        defer { provider.stopMonitoring() }
        var updates = provider.updates().makeAsyncIterator()
        provider.setProcess(MusicProcess(pid: 103, launchedAt: nil))
        let playing = try #require(await nextTrack(from: &updates))
        #expect(playing.playback == .playing)

        try await provider.send(.pause, expectedTrack: playing.identity)
        let paused = try #require(await nextTrack(from: &updates))
        #expect(paused.playback == .paused)
        #expect(paused.identity == playing.identity)
        #expect(await events.readCount == 2)
    }

    @Test @MainActor
    func transportCanConfirmWhileAnOlderPlaybackReadIsStillPending() async throws {
        let events = ControlledMusicEvents()
        let provider = MusicMediaProvider(events: events)
        defer { provider.stopMonitoring() }
        var updates = provider.updates().makeAsyncIterator()
        var started = events.started.makeAsyncIterator()
        provider.setProcess(MusicProcess(pid: 106, launchedAt: nil))
        let playing = try #require(await nextTrack(from: &updates))
        _ = await started.next()

        await events.holdNextSnapshot()
        provider.setExpanded(true)
        _ = await started.next()
        try await provider.send(.pause, expectedTrack: playing.identity)
        #expect(await nextTrack(from: &updates)?.playback == .paused)

        await events.finishFirstRead()
        #expect(await nextTrack(from: &updates)?.playback == .paused)
    }

    @Test
    func bridgeRejectsAMissingProcessBeforeSending() async {
        let session = MusicSession(process: MusicProcess(pid: -1, launchedAt: nil), generation: 1)
        await #expect(throws: MusicEventError.processGone) {
            _ = try await NativeMusicEvents().read(session)
        }
    }

    @Test @MainActor
    func nextKeepsTheCardVisibleThroughInconsistentAndEmptySamples() async throws {
        let events = ControlledMusicEvents()
        let provider = MusicMediaProvider(events: events)
        defer { provider.stopMonitoring() }
        var updates = provider.updates().makeAsyncIterator()
        provider.setProcess(MusicProcess(pid: 104, launchedAt: nil))
        let previous = try #require(await nextTrack(from: &updates))

        try await provider.send(.next, expectedTrack: previous.identity)
        let next = try #require(await updates.next()?.snapshot)
        #expect(next.identity != previous.identity)
        #expect(await events.readCount == 4)
    }

    @Test @MainActor
    func seekWaitsForReadbackWithoutSendingTheCommandAgain() async throws {
        let events = ControlledMusicEvents(seekReadDelay: 1)
        let provider = MusicMediaProvider(events: events)
        defer { provider.stopMonitoring() }
        var updates = provider.updates().makeAsyncIterator()
        provider.setProcess(MusicProcess(pid: 107, launchedAt: nil))
        let track = try #require(await nextTrack(from: &updates))

        try await provider.send(.seek(seconds: 60), expectedTrack: track.identity)
        #expect(await nextTrack(from: &updates)?.positionSeconds == 60)
        #expect(await events.seekCount == 1)
    }

    @Test @MainActor
    func anIgnoredSeekReportsFailureAndKeepsTheConfirmedPosition() async throws {
        let events = ControlledMusicEvents(seekReadDelay: nil)
        let provider = MusicMediaProvider(events: events)
        defer { provider.stopMonitoring() }
        var updates = provider.updates().makeAsyncIterator()
        provider.setProcess(MusicProcess(pid: 108, launchedAt: nil))
        let track = try #require(await nextTrack(from: &updates))

        await #expect(throws: MusicEventError.seekUnconfirmed) {
            try await provider.send(.seek(seconds: 60), expectedTrack: track.identity)
        }
        #expect(await nextTrack(from: &updates)?.positionSeconds == 10)
        #expect(await events.seekCount == 1)
    }

    @Test @MainActor
    func unknownDurationRejectsSeekBeforeSendingToMusic() async throws {
        let events = ControlledMusicEvents(duration: nil)
        let provider = MusicMediaProvider(events: events)
        defer { provider.stopMonitoring() }
        var updates = provider.updates().makeAsyncIterator()
        provider.setProcess(MusicProcess(pid: 109, launchedAt: nil))
        let track = try #require(await nextTrack(from: &updates))

        #expect(!track.canSeek)
        await #expect(throws: MusicEventError.unsupported) {
            try await provider.send(.seek(seconds: 60), expectedTrack: track.identity)
        }
        #expect(await events.seekCount == 0)
    }

    @Test @MainActor
    func artworkRecoversWhenMusicInitiallyReturnsNoCover() async throws {
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jR1sAAAAASUVORK5CYII="))
        let events = ControlledMusicEvents(delayedArtwork: png)
        let provider = MusicMediaProvider(events: events)
        defer { provider.stopMonitoring() }
        var updates = provider.updates().makeAsyncIterator()
        provider.setProcess(MusicProcess(pid: 105, launchedAt: nil))
        let track = try #require(await nextTrack(from: &updates))
        let artwork = ArtworkStore(provider: provider)
        let (ready, continuation) = AsyncStream.makeStream(of: Bool.self)
        artwork.onChange = { if $0 != nil { continuation.yield(true) } }

        artwork.update(to: track.identity)
        var covers = ready.makeAsyncIterator()
        #expect(await covers.next() == true)
        #expect(artwork.displayedTrack == track.identity)
        #expect(await events.artworkReads == 2)
    }

    private func nextTrack(from updates: inout AsyncStream<ProviderState>.Iterator) async -> MediaSnapshot? {
        while let state = await updates.next() {
            if let snapshot = state.snapshot { return snapshot }
        }
        return nil
    }
}

private actor ControlledMusicEvents: MusicEvents {
    private var readError: MusicEventError?
    private let authorizationError: MusicEventError?
    private let holdFirstRead: Bool
    private let delayedArtwork: Data?
    private var pendingRead: CheckedContinuation<Void, Never>?
    private let startedContinuation: AsyncStream<MusicSession>.Continuation
    let started: AsyncStream<MusicSession>
    private var playback: PlaybackState = .playing
    private let seekReadDelay: Int?
    private let duration: Double?
    private var seekReadbacks = 0
    private var seekTarget: Double?
    private var position = 10.0
    private(set) var seekCount = 0
    private var nextTransition: Int?
    private var holdsNextSnapshot = false
    private(set) var readCount = 0
    private(set) var authorizationCount = 0
    private(set) var artworkReads = 0

    init(readError: MusicEventError? = nil, authorizationError: MusicEventError? = nil,
         holdFirstRead: Bool = false, delayedArtwork: Data? = nil, seekReadDelay: Int? = nil,
         duration: Double? = 180) {
        self.readError = readError
        self.authorizationError = authorizationError
        self.holdFirstRead = holdFirstRead
        self.delayedArtwork = delayedArtwork
        self.seekReadDelay = seekReadDelay
        self.duration = duration
        (started, startedContinuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    func requestConsent(for session: MusicSession) throws {
        authorizationCount += 1
        if let authorizationError { throw authorizationError }
    }

    func read(_ session: MusicSession) async throws -> MediaSnapshot? {
        readCount += 1
        startedContinuation.yield(session)
        if holdFirstRead && readCount == 1 {
            await withCheckedContinuation { pendingRead = $0 }
        }
        if let readError { throw readError }
        if nextTransition == 0 {
            nextTransition = 1
            throw MusicEventError.trackChanged
        }
        if nextTransition == 1 {
            nextTransition = 2
            return nil
        }
        if let seekTarget, let seekReadDelay {
            if seekReadbacks >= seekReadDelay {
                position = seekTarget
                self.seekTarget = nil
            }
            seekReadbacks += 1
        }
        let snapshot = MediaSnapshot(
            identity: TrackIdentity(sessionGeneration: session.generation, itemKey: "pid:\(session.process.pid)\(nextTransition == 2 ? ":next" : "")"),
            title: "Example", artist: nil, album: nil, durationSeconds: duration,
            positionSeconds: position, sampledAt: .now, playback: playback,
            capabilities: MediaCapabilities(canPlay: true, canPause: true, canNext: true, canPrevious: true, canSeek: true)
        )
        if holdsNextSnapshot {
            holdsNextSnapshot = false
            await withCheckedContinuation { pendingRead = $0 }
        }
        return snapshot
    }

    func send(_ command: MediaCommand, track: TrackIdentity, session: MusicSession) {
        if case .pause = command { playback = .paused }
        if case .next = command { nextTransition = 0 }
        if case .seek(let seconds) = command {
            seekCount += 1
            seekReadbacks = 0
            seekTarget = seconds
        }
    }

    func artwork(for track: TrackIdentity, session: MusicSession) -> Data? {
        artworkReads += 1
        return artworkReads > 1 ? delayedArtwork : nil
    }
    func outputs(_ session: MusicSession) -> [MusicOutput] { [] }

    func setReadError(_ error: MusicEventError?) { readError = error }
    func holdNextSnapshot() { holdsNextSnapshot = true }

    func finishFirstRead() {
        pendingRead?.resume()
        pendingRead = nil
    }
}
