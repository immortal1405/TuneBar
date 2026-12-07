import Foundation
import Observation

@MainActor
@Observable
final class ArtworkStore {
    private(set) var current: TrackArtwork?
    private(set) var tint: TrackArtwork.RGB?
    private(set) var displayedTrack: TrackIdentity?
    var onChange: ((TrackArtwork?) -> Void)?

    private let provider: MusicMediaProvider
    private let cache = NSCache<NSString, CacheEntry>()
    private var task: Task<Void, Never>?
    private var track: TrackIdentity?

    init(provider: MusicMediaProvider) {
        self.provider = provider
        cache.countLimit = 16
        cache.totalCostLimit = 8 * 1_024 * 1_024
    }

    func update(to track: TrackIdentity?) {
        guard self.track != track else { return }
        self.track = track
        task?.cancel()
        task = nil
        setCurrent(nil)
        guard let track else {
            tint = nil
            return
        }
        let key = "\(track.sessionGeneration):\(track.itemKey)" as NSString
        if let entry = cache.object(forKey: key) {
            setCurrent(entry.artwork)
            return
        }
        task = Task { [weak self, provider] in
            for delay in [Duration.zero, .milliseconds(300), .milliseconds(900), .seconds(2), .seconds(4)] {
                do { try await Task.sleep(for: delay) } catch { return }
                guard let data = try? await provider.artwork(for: track), !Task.isCancelled else { continue }
                let artwork = await Task.detached(priority: .utility) { ArtworkDecoder.decode(data) }.value
                guard let self, !Task.isCancelled, self.track == track else { return }
                guard let artwork else { continue }
                let cost = artwork.image.bytesPerRow * artwork.image.height
                self.cache.setObject(CacheEntry(artwork), forKey: key, cost: cost)
                self.setCurrent(artwork)
                return
            }
        }
    }

    private func setCurrent(_ artwork: TrackArtwork?) {
        current = artwork
        displayedTrack = artwork == nil ? nil : track
        if let artwork { tint = artwork.averageColor }
        onChange?(artwork)
    }

    private final class CacheEntry {
        let artwork: TrackArtwork
        init(_ artwork: TrackArtwork) { self.artwork = artwork }
    }
}
