import Foundation
import Observation
import OSLog

@MainActor
@Observable
final class ArtworkStore {
    private(set) var current: TrackArtwork?
    private(set) var tint: TrackArtwork.RGB?
    private(set) var displayedTrack: TrackIdentity?
    var onChange: ((TrackArtwork?) -> Void)?

    private let provider: MusicMediaProvider
    private let logger = Logger(subsystem: "local.tunebar.app", category: "Artwork")
    private let catalog = CatalogArtwork()
    private let cache = NSCache<NSString, CacheEntry>()
    private var task: Task<Void, Never>?
    private var track: TrackIdentity?
    private var artist: String?
    private var album: String?
    private var displayingCatalogCover = false
    private var allowsCatalog = UserDefaults.standard.bool(forKey: CatalogArtwork.preferenceKey)

    init(provider: MusicMediaProvider) {
        self.provider = provider
        cache.countLimit = 16
        cache.totalCostLimit = 8 * 1_024 * 1_024
    }

    func update(to track: TrackIdentity?, artist: String? = nil, album: String? = nil) {
        guard self.track != track else { return }
        self.track = track
        self.artist = artist
        self.album = album
        reload()
    }

    func setCatalogLookupEnabled(_ enabled: Bool) {
        guard enabled != allowsCatalog else { return }
        allowsCatalog = enabled
        if current == nil || displayingCatalogCover { reload() }
    }

    private func reload() {
        task?.cancel()
        task = nil
        displayingCatalogCover = false
        guard let track else {
            tint = nil
            setCurrent(nil)
            return
        }
        let key = "\(track.sessionGeneration):\(track.itemKey)" as NSString
        if let entry = cache.object(forKey: key) {
            setCurrent(entry.artwork)
            return
        }
        setCurrent(nil)
        let metadata = (artist, album)
        let lookupOnline = allowsCatalog
        task = Task { [weak self, provider, catalog] in
            var misses = 0
            for delay in [Duration.zero, .milliseconds(300), .milliseconds(900), .seconds(2), .seconds(4)] {
                do { try await Task.sleep(for: delay) } catch { return }
                let nativeData = try? await provider.artwork(for: track)
                guard let self, !Task.isCancelled, self.track == track else { return }
                if let nativeData, let artwork = await Self.decode(nativeData) {
                    guard !Task.isCancelled, self.track == track else { return }
                    self.cacheArtwork(artwork, for: key)
                    self.displayingCatalogCover = false
                    self.setCurrent(artwork)
                    return
                }
                misses += 1
                guard misses == 3, lookupOnline, let artist = metadata.0, let album = metadata.1,
                      !Task.isCancelled else { continue }
                let releaseKey = "release:\(artist.count):\(artist)\(album)" as NSString
                let artwork: TrackArtwork?
                if let entry = self.cache.object(forKey: releaseKey) {
                    artwork = entry.artwork
                } else if let data = try? await catalog.cover(artist: artist, album: album) {
                    artwork = await Self.decode(data)
                } else {
                    artwork = nil
                }
                if let artwork, !Task.isCancelled, self.track == track, self.allowsCatalog {
                    self.cacheArtwork(artwork, for: releaseKey)
                    self.displayingCatalogCover = true
                    self.setCurrent(artwork)
                    self.logger.notice("Displayed an artwork fallback from Cover Art Archive.")
                }
            }
        }
    }

    private static func decode(_ data: Data) async -> TrackArtwork? {
        await Task.detached(priority: .utility) { ArtworkDecoder.decode(data) }.value
    }

    private func cacheArtwork(_ artwork: TrackArtwork, for key: NSString) {
        let cost = artwork.image.bytesPerRow * artwork.image.height
        cache.setObject(CacheEntry(artwork), forKey: key, cost: cost)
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
