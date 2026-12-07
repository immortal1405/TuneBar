import Foundation

struct MockScenario: Identifiable, Sendable {
    let id: String
    let state: ProviderState

    var title: String { id.replacingOccurrences(of: "-", with: " ").capitalized }

    static func load(from url: URL, sampledAt: ContinuousClock.Instant) throws -> [Self] {
        try JSONDecoder().decode([Fixture].self, from: Data(contentsOf: url)).map { fixture in
            let state: ProviderState
            switch fixture.snapshot.state {
            case .closed: state = .closed
            case .connecting: state = .connecting
            case .noTrack: state = .noTrack
            case .permissionRequired: state = .permissionRequired
            case .unavailable: state = .unavailable(fixture.snapshot.reason ?? "Music is unavailable.")
            case .ready:
                let input = fixture.snapshot
                guard let generation = input.sessionGeneration, let itemKey = input.itemKey,
                      let playback = input.playback, let capabilities = input.capabilities else {
                    throw FixtureError.incompleteSnapshot(fixture.id)
                }
                state = .ready(MediaSnapshot(
                    identity: TrackIdentity(sessionGeneration: generation, itemKey: itemKey),
                    title: input.title ?? "Unknown track",
                    artist: input.artist,
                    album: input.album,
                    durationSeconds: input.durationSeconds,
                    positionSeconds: input.positionSeconds,
                    sampledAt: sampledAt,
                    playback: playback,
                    capabilities: capabilities
                ))
            }
            return Self(id: fixture.id, state: state)
        }
    }

    private enum FixtureError: Error {
        case incompleteSnapshot(String)
    }

    private struct Fixture: Decodable {
        let id: String
        let snapshot: Snapshot

        enum CodingKeys: String, CodingKey {
            case id = "case"
            case snapshot
        }
    }

    private struct Snapshot: Decodable {
        enum State: String, Decodable {
            case closed, connecting, noTrack, permissionRequired, ready, unavailable
        }

        let state: State
        let sessionGeneration: UInt64?
        let itemKey: String?
        let title: String?
        let artist: String?
        let album: String?
        let durationSeconds: Double?
        let positionSeconds: Double?
        let playback: PlaybackState?
        let capabilities: MediaCapabilities?
        let reason: String?
    }
}
