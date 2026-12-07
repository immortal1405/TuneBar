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

    @Test
    func bridgeRejectsAMissingProcessBeforeSending() async {
        let session = MusicSession(process: MusicProcess(pid: -1, launchedAt: nil), generation: 1)
        await #expect(throws: MusicEventError.processGone) {
            _ = try await NativeMusicEvents().read(session)
        }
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
    private var pendingRead: CheckedContinuation<Void, Never>?
    private let startedContinuation: AsyncStream<MusicSession>.Continuation
    let started: AsyncStream<MusicSession>
    private var playback: PlaybackState = .playing
    private(set) var readCount = 0
    private(set) var authorizationCount = 0

    init(readError: MusicEventError? = nil, authorizationError: MusicEventError? = nil, holdFirstRead: Bool = false) {
        self.readError = readError
        self.authorizationError = authorizationError
        self.holdFirstRead = holdFirstRead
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
        return MediaSnapshot(
            identity: TrackIdentity(sessionGeneration: session.generation, itemKey: "pid:\(session.process.pid)"),
            title: "Example", artist: nil, album: nil, durationSeconds: 180,
            positionSeconds: 10, sampledAt: .now, playback: playback,
            capabilities: MediaCapabilities(canPlay: true, canPause: true, canNext: true, canPrevious: true, canSeek: true)
        )
    }

    func send(_ command: MediaCommand, track: TrackIdentity, session: MusicSession) {
        if case .pause = command { playback = .paused }
    }

    func artwork(for track: TrackIdentity, session: MusicSession) -> Data? { nil }
    func playlists(_ session: MusicSession) -> [MusicPlaylist] { [] }
    func outputs(_ session: MusicSession) -> [MusicOutput] { [] }

    func setReadError(_ error: MusicEventError?) { readError = error }

    func finishFirstRead() {
        pendingRead?.resume()
        pendingRead = nil
    }
}
