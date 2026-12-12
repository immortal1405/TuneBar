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

enum MusicRepeat: Hashable, Sendable {
    case off, all, one

    var next: Self {
        switch self {
        case .off: .all
        case .all: .one
        case .one: .off
        }
    }
}

struct MusicOptions: Equatable, Sendable {
    var shuffle: Bool?
    var repeatMode: MusicRepeat?
    var favorite: Bool?
}

struct MusicOutput: Identifiable, Equatable, Sendable {
    let id: Int32
    let name: String
    let selected: Bool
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
    let options: MusicOptions

    init(
        identity: TrackIdentity,
        title: String,
        artist: String?,
        album: String?,
        durationSeconds: Double?,
        positionSeconds: Double?,
        sampledAt: ContinuousClock.Instant,
        playback: PlaybackState,
        capabilities: MediaCapabilities,
        options: MusicOptions = MusicOptions()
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
        self.options = options
    }

    var canSeek: Bool {
        capabilities.canSeek && durationSeconds != nil && positionSeconds != nil
    }

    func resampled(position: Double?, at time: ContinuousClock.Instant, playback: PlaybackState) -> Self {
        resampled(position: position, at: time, playback: playback, options: options)
    }

    func resampled(position: Double?, at time: ContinuousClock.Instant, playback: PlaybackState, options: MusicOptions) -> Self {
        Self(
            identity: identity,
            title: title,
            artist: artist,
            album: album,
            durationSeconds: durationSeconds,
            positionSeconds: position,
            sampledAt: time,
            playback: playback,
            capabilities: capabilities,
            options: options
        )
    }
}

enum ProviderState: Equatable, Sendable {
    case closed, connecting, noTrack, consentRequired, permissionRequired
    case ready(MediaSnapshot)
    case unavailable(String)

    var isIdle: Bool {
        self == .closed || self == .noTrack
    }

    var snapshot: MediaSnapshot? {
        guard case let .ready(snapshot) = self else { return nil }
        return snapshot
    }
}

enum MediaControl: Hashable, Sendable {
    case playback, navigation, seek, shuffle, repeatMode, favorite, output
}

enum MediaCommand: Sendable {
    case play, pause, previous, next
    case seek(seconds: Double)
    case setShuffle(Bool)
    case setRepeat(MusicRepeat)
    case setFavorite(Bool)
    case selectOutput(MusicOutput)

    var control: MediaControl {
        switch self {
        case .play, .pause: .playback
        case .previous, .next: .navigation
        case .seek: .seek
        case .setShuffle: .shuffle
        case .setRepeat: .repeatMode
        case .setFavorite: .favorite
        case .selectOutput: .output
        }
    }

    var followsTrackChanges: Bool {
        switch self {
        case .play, .pause, .previous, .next: true
        default: false
        }
    }
}

protocol MediaProvider: Sendable {
    func updates() async -> AsyncStream<ProviderState>
    func send(_ command: MediaCommand, expectedTrack: TrackIdentity) async throws
    func dispatch(_ command: MediaCommand, expectedTrack: TrackIdentity, followsTrackChanges: Bool) async throws -> Task<Void, Error>?
    func currentSnapshot() async -> MediaSnapshot?
}

extension MediaProvider {
    func dispatch(_ command: MediaCommand, expectedTrack: TrackIdentity, followsTrackChanges: Bool) async throws -> Task<Void, Error>? {
        try await send(command, expectedTrack: expectedTrack)
        return nil
    }
}

struct TimelineAnchor: Sendable {
    let snapshot: MediaSnapshot
    var projectsFromZero = false

    var isPlayingAtZero: Bool {
        snapshot.playback == .playing && snapshot.durationSeconds != nil
            && snapshot.positionSeconds == 0 && !projectsFromZero
    }

    func isWaitingForPosition(since start: ContinuousClock.Instant?, at now: ContinuousClock.Instant) -> Bool {
        isPlayingAtZero && (start ?? snapshot.sampledAt).duration(to: now) < .seconds(4)
    }

    func elapsed(at now: ContinuousClock.Instant) -> Double? {
        guard let position = snapshot.positionSeconds else { return nil }
        if isPlayingAtZero { return position }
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
