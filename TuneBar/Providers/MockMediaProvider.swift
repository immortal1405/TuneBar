import Foundation

actor MockMediaProvider: MediaProvider {
    enum CommandError: LocalizedError, Equatable {
        case trackChanged
        case unsupported

        var errorDescription: String? {
            switch self {
            case .trackChanged: "The active track changed."
            case .unsupported: "This action is unavailable for the active track."
            }
        }
    }

    private let scenarios: [MockScenario]
    private let tracks: [MediaSnapshot]
    private let now: @Sendable () -> ContinuousClock.Instant
    private let stream: AsyncStream<ProviderState>
    private let continuation: AsyncStream<ProviderState>.Continuation
    private var state: ProviderState

    init(
        scenarios: [MockScenario],
        initial: ProviderState = .closed,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }
    ) {
        self.scenarios = scenarios
        self.now = now
        tracks = scenarios.compactMap { scenario in
            guard let track = scenario.state.snapshot, track.playback == .playing,
                  track.durationSeconds != nil else { return nil }
            return track
        }
        (stream, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        state = initial
        continuation.yield(initial)
    }

    func updates() -> AsyncStream<ProviderState> { stream }

    func currentSnapshot() async -> MediaSnapshot? { state.snapshot }

    // Phase 1 has one consumer, the app's MediaStore.
    deinit { continuation.finish() }

    func select(_ id: MockScenario.ID) {
        guard let scenario = scenarios.first(where: { $0.id == id }) else { return }
        if let track = scenario.state.snapshot {
            publish(.ready(track.resampled(position: track.positionSeconds, at: now(), playback: track.playback)))
        } else {
            publish(scenario.state)
        }
    }

    func send(_ command: MediaCommand, expectedTrack: TrackIdentity) throws {
        guard let track = state.snapshot, track.identity == expectedTrack else {
            throw CommandError.trackChanged
        }

        let time = now()
        let elapsed = TimelineAnchor(snapshot: track, projectsFromZero: true).elapsed(at: time)
        let updated: MediaSnapshot

        switch command {
        case .play where track.capabilities.canPlay:
            updated = track.resampled(position: elapsed, at: time, playback: .playing)
        case .pause where track.capabilities.canPause:
            updated = track.resampled(position: elapsed, at: time, playback: .paused)
        case let .seek(seconds) where track.canSeek && seconds.isFinite:
            guard let duration = track.durationSeconds else { throw CommandError.unsupported }
            updated = track.resampled(position: min(max(seconds, 0), duration), at: time, playback: track.playback)
        case .next where track.capabilities.canNext:
            updated = try move(from: track, offset: 1, at: time)
        case .previous where track.capabilities.canPrevious:
            updated = try move(from: track, offset: -1, at: time)
        default:
            throw CommandError.unsupported
        }

        publish(.ready(updated))
    }

    private func move(from track: MediaSnapshot, offset: Int, at time: ContinuousClock.Instant) throws -> MediaSnapshot {
        guard !tracks.isEmpty else { throw CommandError.unsupported }
        let current = tracks.firstIndex(where: { $0.identity == track.identity })
        let index = current.map { ($0 + offset + tracks.count) % tracks.count }
            ?? (offset > 0 ? 0 : tracks.count - 1)
        return tracks[index].resampled(position: 0, at: time, playback: track.playback)
    }

    private func publish(_ newState: ProviderState) {
        state = newState
        continuation.yield(newState)
    }
}
