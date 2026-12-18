import CoreGraphics
import Foundation
import ImageIO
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

    @Test
    func playbackOptionsAllowCatalogAlbumsAndPlaylistsWhileExcludingRadio() {
        #expect(MusicOptionSupport.isSupported(hasFiniteDuration: true, playlistClass: nil))
        #expect(MusicOptionSupport.isSupported(hasFiniteDuration: true, playlistClass: 0x63557350)) // cUsP
        #expect(MusicOptionSupport.isSupported(hasFiniteDuration: true, playlistClass: 0x63537550)) // cSuP
        #expect(!MusicOptionSupport.isSupported(hasFiniteDuration: true, playlistClass: MusicOptionSupport.radioTunerPlaylistClass))
        #expect(!MusicOptionSupport.isSupported(hasFiniteDuration: false, playlistClass: nil))
        #expect(!MusicOptionSupport.isSupported(hasFiniteDuration: false, playlistClass: 0x63557350))
    }

    @Test @MainActor
    func playerInfoHintReconnectsFromClosedIdleState() async throws {
        let events = ControlledMusicEvents()
        var current: MusicProcess?
        let provider = MusicMediaProvider(events: events, runningProcess: { current })
        defer { provider.stopMonitoring() }
        var updates = provider.updates().makeAsyncIterator()
        #expect(await updates.next() == .closed)

        current = MusicProcess(pid: 201, launchedAt: nil)
        provider.handlePlayerInfoHint()
        let track = try #require(await nextTrack(from: &updates))
        #expect(track.identity.itemKey == "pid:201")
        #expect(track.playback == .playing)
    }

    @Test @MainActor
    func transientProcessGoneDoesNotTrapProviderInClosedWhenMusicIsRunning() async throws {
        let events = ControlledMusicEvents(readError: .processGone)
        let running = MusicProcess(pid: 202, launchedAt: nil)
        let provider = MusicMediaProvider(events: events, runningProcess: { running })
        defer { provider.stopMonitoring() }
        var updates = provider.updates().makeAsyncIterator()
        provider.setProcess(running)

        while let state = await updates.next() {
            if case .unavailable = state { break }
        }
        await events.setReadError(nil)
        provider.handlePlayerInfoHint()
        let recovered = try #require(await nextTrack(from: &updates))
        #expect(recovered.identity.itemKey == "pid:202")
        #expect(recovered.playback == .playing)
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
    func pausePressedDuringNextIsAppliedToTheNewTrack() async throws {
        let events = ControlledMusicEvents()
        let provider = MusicMediaProvider(events: events)
        defer { provider.stopMonitoring() }
        var updates = provider.updates().makeAsyncIterator()
        provider.setProcess(MusicProcess(pid: 107, launchedAt: nil))
        let active = try #require(await nextTrack(from: &updates))
        let store = MediaStore(provider: provider, initial: .ready(active))
        defer { store.stopObserving() }
        var starts = events.started.makeAsyncIterator()
        _ = await starts.next()

        let skip = Task { await store.send(.next) }
        _ = await starts.next() // Next is waiting for stable readback.
        await store.send(.pause)
        await skip.value

        let changed = try #require(await provider.currentSnapshot())
        #expect(changed.identity != active.identity)
        #expect(changed.playback == .paused)
        await store.send(.seek(seconds: 60), expectedTrack: active.identity)
        #expect(await events.seekCount == 0)
    }

    @Test @MainActor
    func pauseIsSentWhileThePlayReadbackIsStillWaiting() async throws {
        let events = ControlledMusicEvents(initialPlayback: .paused)
        let provider = MusicMediaProvider(events: events)
        defer { provider.stopMonitoring() }
        var updates = provider.updates().makeAsyncIterator()
        provider.setProcess(MusicProcess(pid: 110, launchedAt: nil))
        let active = try #require(await nextTrack(from: &updates))
        let store = MediaStore(provider: provider, initial: .ready(active))
        defer { store.stopObserving() }

        var held = events.heldConfirmations.makeAsyncIterator()
        await events.holdNextConfirmation()
        let play = Task { await store.send(.play) }
        #expect(await held.next() == .playback)
        await store.send(.pause)
        #expect(await provider.currentSnapshot()?.playback == .paused)
        await events.releaseConfirmation()
        await play.value
        #expect(await provider.currentSnapshot()?.playback == .paused)
        #expect(store.actionFeedback == nil)
    }

    @Test @MainActor
    func openingPanelDuringAWriteRequestsAnImmediateFullRefresh() async throws {
        let events = ControlledMusicEvents()
        let provider = MusicMediaProvider(events: events)
        defer { provider.stopMonitoring() }
        var updates = provider.updates().makeAsyncIterator()
        var reads = events.fullReads.makeAsyncIterator()
        var writes = events.heldWrites.makeAsyncIterator()
        provider.setProcess(MusicProcess(pid: 111, launchedAt: nil))
        let active = try #require(await nextTrack(from: &updates))
        _ = await reads.next()

        await events.holdNextWrite()
        let pause = Task { try await provider.send(.pause, expectedTrack: active.identity) }
        _ = await writes.next()
        provider.setExpanded(true)
        let releasedAt = ContinuousClock.now
        await events.releaseWrite()
        let readAt = try #require(await reads.next())
        #expect(releasedAt.duration(to: readAt) < .milliseconds(200))
        try await pause.value
    }

    @Test @MainActor
    func ignoredPlaybackAndOutputCommandsReportFailure() async throws {
        let events = ControlledMusicEvents(appliesPlayback: false)
        let provider = MusicMediaProvider(events: events)
        defer { provider.stopMonitoring() }
        var updates = provider.updates().makeAsyncIterator()
        provider.setProcess(MusicProcess(pid: 108, launchedAt: nil))
        let active = try #require(await nextTrack(from: &updates))

        await #expect(throws: MusicEventError.playbackUnconfirmed) {
            try await provider.send(.pause, expectedTrack: active.identity)
        }
        #expect(await provider.currentSnapshot()?.playback == .playing)

        let output = MusicOutput(id: 1, name: "Example Output", selected: false)
        await #expect(throws: MusicEventError.outputUnconfirmed) {
            try await provider.send(.selectOutput(output), expectedTrack: active.identity)
        }
        let store = MediaStore(provider: provider, initial: .ready(active))
        defer { store.stopObserving() }
        await events.applyOutputChanges()
        await store.send(.selectOutput(output), expectedTrack: active.identity)
        #expect(store.actionFeedback == "Music output: Example Output")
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

    @Test @MainActor
    func artworkRecoversOnTheSameTrackAfterAllInitialReadsMiss() async throws {
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jR1sAAAAASUVORK5CYII="))
        let events = ControlledMusicEvents(delayedArtwork: png, missingArtworkReads: 6)
        let provider = MusicMediaProvider(events: events)
        defer { provider.stopMonitoring() }
        var updates = provider.updates().makeAsyncIterator()
        provider.setProcess(MusicProcess(pid: 109, launchedAt: nil))
        let track = try #require(await nextTrack(from: &updates))
        let store = MediaStore(provider: provider, initial: .ready(track))
        defer { store.stopObserving() }
        let artwork = ArtworkStore(provider: provider, nativeRetryDelays: Array(repeating: .zero, count: 5),
                                   nativeRefreshInterval: .zero)
        let (changes, continuation) = AsyncStream.makeStream(of: ArtworkStore.LoadingState.self)
        artwork.onChange = { [weak artwork] _ in if let artwork { continuation.yield(artwork.state) } }
        store.onSnapshot = { snapshot in artwork.refreshNativeIfNeeded(for: snapshot.identity) }
        var states = changes.makeAsyncIterator()

        artwork.update(to: track.identity)
        #expect(await states.next() == .loading)
        #expect(await states.next() == .failed)
        #expect(await events.artworkReads == 5)

        provider.setExpanded(true)
        #expect(await states.next() == .available)
        #expect(artwork.displayedTrack == track.identity)
        #expect(await events.artworkReads == 7)
    }

    @Test @MainActor
    func staleDuplicateArtworkFromPreviousAlbumIsRejectedUntilNewCoverArrives() async throws {
        let oldCover = try solidPNG(red: 0.9, green: 0.1, blue: 0.1)
        let newCover = try solidPNG(red: 0.1, green: 0.5, blue: 0.9)
        let events = ControlledMusicEvents()
        await events.setArtworkSequence([oldCover, oldCover, newCover])
        let provider = MusicMediaProvider(events: events)
        defer { provider.stopMonitoring() }
        var updates = provider.updates().makeAsyncIterator()
        provider.setProcess(MusicProcess(pid: 114, launchedAt: nil))
        let firstTrack = try #require(await nextTrack(from: &updates))

        let artwork = ArtworkStore(
            provider: provider,
            nativeRetryDelays: [.zero, .milliseconds(10), .milliseconds(20)],
            nativeVerificationDelay: nil
        )
        let (changes, continuation) = AsyncStream.makeStream(of: TrackArtwork.self)
        artwork.onChange = { if let art = $0 { continuation.yield(art) } }
        var covers = changes.makeAsyncIterator()

        artwork.update(to: firstTrack.identity, artist: "The Weeknd", album: "After Hours", title: "After Hours")
        let firstArt = try #require(await covers.next())
        #expect((firstArt.averageColor?.red ?? 0) > 0.7)

        try await provider.send(.next, expectedTrack: firstTrack.identity)
        let secondTrack = try #require(await nextTrack(from: &updates))
        #expect(secondTrack.identity != firstTrack.identity)

        artwork.update(to: secondTrack.identity, artist: "The Japanese House", album: "Pools to Bathe In - EP", title: "Teeth")
        // Second read returns oldCover (rejected as stale duplicate); retry receives newCover.
        var resolved: TrackArtwork?
        while let next = await covers.next() {
            if (next.averageColor?.blue ?? 0) > 0.7 {
                resolved = next
                break
            }
        }
        let finalArt = try #require(resolved)
        #expect((finalArt.averageColor?.red ?? 1) < 0.3)
        #expect(await events.artworkReads == 3)
    }

    @Test @MainActor
    func postLoadVerificationReplacesArtworkIfMusicUpdatesCoverAfterInitialRead() async throws {
        let staleCover = try solidPNG(red: 0.9, green: 0.1, blue: 0.1)
        let realCover = try solidPNG(red: 0.1, green: 0.8, blue: 0.2)
        let events = ControlledMusicEvents()
        await events.setArtworkSequence([staleCover, realCover])
        let provider = MusicMediaProvider(events: events)
        defer { provider.stopMonitoring() }
        var updates = provider.updates().makeAsyncIterator()
        provider.setProcess(MusicProcess(pid: 115, launchedAt: nil))
        let track = try #require(await nextTrack(from: &updates))

        let artwork = ArtworkStore(
            provider: provider,
            nativeRetryDelays: [.zero],
            nativeVerificationDelay: .milliseconds(30)
        )
        let (changes, continuation) = AsyncStream.makeStream(of: TrackArtwork.self)
        artwork.onChange = { if let art = $0 { continuation.yield(art) } }
        var covers = changes.makeAsyncIterator()

        artwork.update(to: track.identity, artist: "The Japanese House", album: "Pools to Bathe In - EP", title: "Teeth")
        let initial = try #require(await covers.next())
        #expect((initial.averageColor?.red ?? 0) > 0.7)

        var verified: TrackArtwork?
        while let next = await covers.next() {
            if (next.averageColor?.green ?? 0) > 0.6 {
                verified = next
                break
            }
        }
        let finalArt = try #require(verified)
        #expect((finalArt.averageColor?.green ?? 0) > 0.6)
        #expect(await events.artworkReads == 2)
    }

    private func solidPNG(red: CGFloat, green: CGFloat, blue: CGFloat) throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(red: red, green: green, blue: blue, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
        return data as Data
    }

    @Test @MainActor
    func repeatedTrackChangesRecoverWithoutLongBackoff() async throws {
        let events = ControlledMusicEvents()
        let provider = MusicMediaProvider(events: events)
        defer { provider.stopMonitoring() }
        var updates = provider.updates().makeAsyncIterator()
        provider.setProcess(MusicProcess(pid: 112, launchedAt: nil))
        let track = try #require(await nextTrack(from: &updates))
        await events.simulateTrackChanges(3)
        let start = ContinuousClock.now
        provider.setExpanded(true)
        let recovered = try #require(await updates.next()?.snapshot)
        #expect(recovered.identity == track.identity)
        #expect(start.duration(to: .now) < .seconds(1))
        #expect(await events.readCount >= 5)
    }

    @Test @MainActor
    func lightweightPollRestoresLateDurationAndSeeking() async throws {
        let events = ControlledMusicEvents(duration: nil)
        let provider = MusicMediaProvider(events: events)
        defer { provider.stopMonitoring() }
        var updates = provider.updates().makeAsyncIterator()
        provider.setProcess(MusicProcess(pid: 113, launchedAt: nil))
        let initial = try #require(await nextTrack(from: &updates))
        #expect(!initial.canSeek)
        await events.setDuration(180)
        let updated = try #require(await nextTrack(from: &updates))
        #expect(updated.durationSeconds == 180)
        #expect(updated.canSeek)
    }

    @Test @MainActor
    func lateFavoriteConfirmationRefreshesOptionsAfterPause() async throws {
        let events = ControlledMusicEvents()
        let provider = MusicMediaProvider(events: events)
        defer { provider.stopMonitoring() }
        var updates = provider.updates().makeAsyncIterator()
        var held = events.heldConfirmations.makeAsyncIterator()
        provider.setProcess(MusicProcess(pid: 114, launchedAt: nil))
        let track = try #require(await nextTrack(from: &updates))
        await events.holdNextConfirmation()
        let favorite = Task { try await provider.send(.setFavorite(true), expectedTrack: track.identity) }
        #expect(await held.next() == .favorite)
        try await provider.send(.pause, expectedTrack: track.identity)
        await events.releaseConfirmation()
        try await favorite.value
        for _ in 0..<50 {
            if await provider.currentSnapshot()?.options.favorite == true { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let result = try #require(await provider.currentSnapshot())
        #expect(result.options.favorite == true)
        #expect(result.playback == .paused)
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
    private let missingArtworkReads: Int
    private let appliesPlayback: Bool
    private var appliesOutput = false
    private var selectedOutput: MusicOutput?
    private var pendingRead: CheckedContinuation<Void, Never>?
    private let startedContinuation: AsyncStream<MusicSession>.Continuation
    let started: AsyncStream<MusicSession>
    let heldConfirmations: AsyncStream<MusicSnapshotDetail>
    let heldWrites: AsyncStream<Void>
    let fullReads: AsyncStream<ContinuousClock.Instant>
    private let confirmationStarted: AsyncStream<MusicSnapshotDetail>.Continuation
    private let writeStarted: AsyncStream<Void>.Continuation
    private let fullReadStarted: AsyncStream<ContinuousClock.Instant>.Continuation
    private var waitsForConfirmation = false
    private var waitsForWrite = false
    private var pendingConfirmation: CheckedContinuation<Void, Never>?
    private var pendingWrite: CheckedContinuation<Void, Never>?
    private var playback: PlaybackState
    private let seekReadDelay: Int?
    private var duration: Double?
    private var favorite = false
    private var changesRemaining = 0
    func simulateTrackChanges(_ count: Int) { changesRemaining = count }
    func setDuration(_ seconds: Double) { duration = seconds }
    private var seekReadbacks = 0
    private var seekTarget: Double?
    private var position = 10.0
    private(set) var seekCount = 0
    private var nextTransition: Int?
    private var holdsNextSnapshot = false
    private(set) var readCount = 0
    private(set) var authorizationCount = 0
    private(set) var artworkReads = 0
    private var artworkSequence: [Data?]?

    init(readError: MusicEventError? = nil, authorizationError: MusicEventError? = nil,
         holdFirstRead: Bool = false, delayedArtwork: Data? = nil, missingArtworkReads: Int = 1,
         appliesPlayback: Bool = true, seekReadDelay: Int? = nil,
         duration: Double? = 180, initialPlayback: PlaybackState = .playing) {
        self.readError = readError
        self.authorizationError = authorizationError
        self.holdFirstRead = holdFirstRead
        self.delayedArtwork = delayedArtwork
        self.missingArtworkReads = missingArtworkReads
        self.appliesPlayback = appliesPlayback
        self.seekReadDelay = seekReadDelay
        self.duration = duration
        playback = initialPlayback
        (started, startedContinuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        (heldConfirmations, confirmationStarted) = AsyncStream.makeStream()
        (heldWrites, writeStarted) = AsyncStream.makeStream()
        (fullReads, fullReadStarted) = AsyncStream.makeStream()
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
        if changesRemaining > 0 {
            changesRemaining -= 1
            throw MusicEventError.trackChanged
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
            capabilities: MediaCapabilities(canPlay: true, canPause: true, canNext: true, canPrevious: true, canSeek: true),
            options: MusicOptions(favorite: favorite)
        )
        if holdsNextSnapshot {
            holdsNextSnapshot = false
            await withCheckedContinuation { pendingRead = $0 }
        }
        return snapshot
    }

    func sample(_ session: MusicSession, reusing previous: MediaSnapshot?, detail: MusicSnapshotDetail,
                afterCommand: Bool) async throws -> MediaSnapshot? {
        if !afterCommand, previous == nil { fullReadStarted.yield(.now) }
        let sample = try await read(session)
        if afterCommand, waitsForConfirmation {
            waitsForConfirmation = false
            await withCheckedContinuation {
                pendingConfirmation = $0
                confirmationStarted.yield(detail)
            }
        }
        return sample
    }

    func send(_ command: MediaCommand, track: TrackIdentity, session: MusicSession) async {
        if waitsForWrite {
            waitsForWrite = false
            await withCheckedContinuation {
                pendingWrite = $0
                writeStarted.yield(())
            }
        }
        if appliesPlayback, case .play = command { playback = .playing }
        if appliesPlayback, case .pause = command { playback = .paused }
        if case .selectOutput(let output) = command, appliesOutput {
            selectedOutput = MusicOutput(id: output.id, name: output.name, selected: true)
        }
        if case .setFavorite(let value) = command { favorite = value }
        if case .next = command { nextTransition = 0 }
        if case .seek(let seconds) = command {
            seekCount += 1
            seekReadbacks = 0
            seekTarget = seconds
        }
    }

    func artwork(for track: TrackIdentity, session: MusicSession) -> Data? {
        artworkReads += 1
        if let artworkSequence, !artworkSequence.isEmpty {
            let index = min(artworkReads - 1, artworkSequence.count - 1)
            return artworkSequence[index]
        }
        return artworkReads > missingArtworkReads ? delayedArtwork : nil
    }
    func outputs(_ session: MusicSession) -> [MusicOutput] { selectedOutput.map { [$0] } ?? [] }
    func applyOutputChanges() { appliesOutput = true }

    func setArtworkSequence(_ sequence: [Data?]) { artworkSequence = sequence }

    func setReadError(_ error: MusicEventError?) { readError = error }
    func holdNextSnapshot() { holdsNextSnapshot = true }
    func holdNextConfirmation() { waitsForConfirmation = true }
    func holdNextWrite() { waitsForWrite = true }

    func releaseConfirmation() {
        pendingConfirmation?.resume()
        pendingConfirmation = nil
    }

    func releaseWrite() {
        pendingWrite?.resume()
        pendingWrite = nil
    }

    func finishFirstRead() {
        pendingRead?.resume()
        pendingRead = nil
    }
}
