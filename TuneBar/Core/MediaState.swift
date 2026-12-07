import Foundation

struct TrackIdentity: Hashable, Sendable {
    let sessionGeneration: UInt64
    let itemKey: String
}

enum PlaybackState: String, Decodable, Sendable {
    case playing, paused, stopped, unknown
}

struct MediaCapabilities: Decodable, Equatable, Sendable {
    let canPlay: Bool
    let canPause: Bool
    let canNext: Bool
    let canPrevious: Bool
    let canSeek: Bool
}

struct MediaSnapshot: Equatable, Sendable {
    let identity: TrackIdentity
    let title: String
    let artist: String?
    let album: String?
    let durationSeconds: Double?
    let positionSeconds: Double?
    let sampledAt: ContinuousClock.Instant
    let playback: PlaybackState
    let capabilities: MediaCapabilities

    init(
        identity: TrackIdentity,
        title: String,
        artist: String?,
        album: String?,
        durationSeconds: Double?,
        positionSeconds: Double?,
        sampledAt: ContinuousClock.Instant,
        playback: PlaybackState,
        capabilities: MediaCapabilities
    ) {
        self.identity = identity
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Unknown track" : title
        self.artist = artist
        self.album = album
        self.durationSeconds = durationSeconds.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        self.positionSeconds = positionSeconds.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        self.sampledAt = sampledAt
        self.playback = playback
        self.capabilities = capabilities
    }

    var canSeek: Bool {
        capabilities.canSeek && durationSeconds != nil && positionSeconds != nil
    }

    func resampled(position: Double?, at time: ContinuousClock.Instant, playback: PlaybackState) -> Self {
        Self(
            identity: identity,
            title: title,
            artist: artist,
            album: album,
            durationSeconds: durationSeconds,
            positionSeconds: position,
            sampledAt: time,
            playback: playback,
            capabilities: capabilities
        )
    }
}

enum ProviderState: Equatable, Sendable {
    case closed, connecting, noTrack, consentRequired, permissionRequired
    case ready(MediaSnapshot)
    case unavailable(String)

    var snapshot: MediaSnapshot? {
        guard case let .ready(snapshot) = self else { return nil }
        return snapshot
    }
}

enum MediaCommand: Sendable {
    case play, pause, previous, next
    case seek(seconds: Double)
}

protocol MediaProvider: Sendable {
    func updates() async -> AsyncStream<ProviderState>
    func send(_ command: MediaCommand, expectedTrack: TrackIdentity) async throws
}

struct TimelineAnchor: Sendable {
    let snapshot: MediaSnapshot

    func elapsed(at now: ContinuousClock.Instant) -> Double? {
        guard let position = snapshot.positionSeconds else { return nil }
        let delta = snapshot.sampledAt.duration(to: now).components
        let advanced = Double(delta.seconds) + Double(delta.attoseconds) / 1e18
        let projected = position + (snapshot.playback == .playing ? max(0, advanced) : 0)
        return min(projected, snapshot.durationSeconds ?? projected)
    }

    func remaining(at now: ContinuousClock.Instant) -> Double? {
        guard let duration = snapshot.durationSeconds, let elapsed = elapsed(at: now) else { return nil }
        return max(0, duration - elapsed)
    }
}
