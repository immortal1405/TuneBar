import Foundation

struct ScrobbleTrack: Codable, Equatable, Sendable {
    let title: String
    let artist: String
    let album: String?
    let duration: Int

    init?(_ snapshot: MediaSnapshot) {
        guard let artist = snapshot.artist?.trimmingCharacters(in: .whitespacesAndNewlines),
              !artist.isEmpty, !snapshot.title.isEmpty, snapshot.title != "Unknown track",
              let seconds = snapshot.durationSeconds, seconds > 30,
              let duration = Int(exactly: seconds.rounded(.down)) else { return nil }
        self.artist = artist
        title = snapshot.title
        album = snapshot.album
        self.duration = duration
    }
}

struct Scrobble: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let track: ScrobbleTrack
    let timestamp: Int
}

struct ListeningTracker {
    private struct Occurrence {
        let identity: TrackIdentity
        let scrobble: Scrobble
        var heard: Double = 0
        var announced = false
        var queued = false
    }

    private var occurrence: Occurrence?
    private var previous: MediaSnapshot?
    private var lastSampleAt: ContinuousClock.Instant?
    private(set) var playingID: UUID?

    mutating func interrupt() {
        previous = nil
        playingID = nil
    }

    mutating func finish() {
        interrupt()
        occurrence = nil
    }

    mutating func receive(_ snapshot: MediaSnapshot, now: ContinuousClock.Instant, wall: Date)
        -> (nowPlaying: Scrobble?, eligible: Scrobble?) {
        guard snapshot.sampledAt <= now, snapshot.sampledAt.duration(to: now) <= .seconds(6) else {
            interrupt()
            return (nil, nil)
        }
        if let lastSampleAt, snapshot.sampledAt < lastSampleAt { return (nil, nil) }
        lastSampleAt = snapshot.sampledAt
        if snapshot.playback == .stopped {
            finish()
            return (nil, nil)
        }
        if occurrence?.identity != snapshot.identity { finish() }
        guard snapshot.playback == .playing,
              let track = ScrobbleTrack(snapshot), let position = snapshot.positionSeconds,
              let duration = snapshot.durationSeconds else {
            interrupt()
            return (nil, nil)
        }
        if let previous, snapshot.sampledAt <= previous.sampledAt { return (nil, nil) }
        defer { previous = snapshot }

        var progress: Double = 0
        var wrapped = false
        if let previous, let old = previous.positionSeconds {
            let delta = previous.sampledAt.duration(to: snapshot.sampledAt).components
            let gap = Double(delta.seconds) + Double(delta.attoseconds) / 1e18
            if gap > 0, gap <= 6 {
                let tolerance = max(0.35, gap * 0.25)
                let step = position - old
                if step > 0, abs(step - gap) <= tolerance {
                    progress = min(step, gap)
                } else if step < 0, old >= duration - 6, position <= 6,
                          abs(duration - old + position - gap) <= tolerance {
                    wrapped = true
                }
            }
        }

        if occurrence == nil || wrapped {
            let sampledAgo = snapshot.sampledAt.duration(to: now).components
            let observedDate = wall.timeIntervalSince1970 - Double(sampledAgo.seconds)
                - Double(sampledAgo.attoseconds) / 1e18
            guard let timestamp = Int(exactly: observedDate.rounded(.down)), timestamp > 0 else {
                return (nil, nil)
            }
            occurrence = Occurrence(identity: snapshot.identity,
                                    scrobble: Scrobble(id: UUID(), track: track, timestamp: timestamp))
        }
        guard var current = occurrence else { return (nil, nil) }
        playingID = current.scrobble.id
        current.heard += progress
        let nowPlaying = current.announced ? nil : current.scrobble
        current.announced = true
        let eligible = !current.queued && current.heard >= min(duration / 2, 240) ? current.scrobble : nil
        occurrence = current
        return (nowPlaying, eligible)
    }

    mutating func markQueued(_ id: UUID) {
        if occurrence?.scrobble.id == id { occurrence?.queued = true }
    }
}
