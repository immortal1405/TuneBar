import Foundation
import Observation
import OSLog

@MainActor
@Observable
final class ArtworkStore {
    enum LoadingState: Equatable {
        case none, loading, available, failed
    }

    private(set) var state: LoadingState = .none
    private(set) var current: TrackArtwork?
    private(set) var tint: TrackArtwork.RGB?
    private(set) var displayedTrack: TrackIdentity?
    var onChange: ((TrackArtwork?) -> Void)?

    private let provider: MusicMediaProvider
    private let logger = Logger(subsystem: "local.tunebar.app", category: "Artwork")
    private let catalog = CatalogArtwork()
    private let cache = NSCache<NSString, CacheEntry>()
    private var task: Task<Void, Never>?
    private var requestID = UUID()
    private var track: TrackIdentity?
    private var artist: String?
    private var album: String?
    private var title: String?
    private var displayingCatalogCover = false
    private var allowsCatalog = UserDefaults.standard.bool(forKey: CatalogArtwork.preferenceKey)

    init(provider: MusicMediaProvider) {
        self.provider = provider
        cache.countLimit = 16
        cache.totalCostLimit = 8 * 1_024 * 1_024
    }

    func update(to track: TrackIdentity?, artist: String? = nil, album: String? = nil, title: String? = nil) {
        guard self.track != track else { return }
        self.track = track
        self.artist = artist
        self.album = album
        self.title = title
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
        let requestID = UUID()
        self.requestID = requestID
        displayingCatalogCover = false
        guard let track else {
            tint = nil
            state = .none
            setCurrent(nil)
            return
        }
        let key = "\(track.sessionGeneration):\(track.itemKey)" as NSString
        let releaseKey: NSString?
        if let artist, let album, !artist.isEmpty, !album.isEmpty {
            releaseKey = "release:\(artist.count):\(artist)\(album)" as NSString
        } else {
            releaseKey = nil
        }

        if let entry = cache.object(forKey: key) {
            setCurrent(entry.artwork)
            return
        }
        state = .loading
        setCurrent(releaseKey.flatMap { cache.object(forKey: $0)?.artwork })
        let metadata = (artist, album)
        let title = self.title
        let lookupOnline = allowsCatalog
        task = Task { [weak self, provider, catalog] in
            var onlineTask: Task<Void, Never>?
            defer { onlineTask?.cancel() }
            let clock = ContinuousClock()
            let start = clock.now
            let delays: [Duration] = [.zero, .milliseconds(120), .milliseconds(450), .seconds(2), .seconds(4)]
            for (attempt, delay) in delays.enumerated() {
                do { try await clock.sleep(until: start + delay) } catch { return }
                let nativeData = try? await provider.artwork(for: track)
                guard let self, !Task.isCancelled, self.requestID == requestID else { return }
                self.logger.debug("Native artwork bytes: \(nativeData?.count ?? 0, privacy: .public)")
                if let nativeData {
                    let artwork = await Self.decode(nativeData)
                    guard !Task.isCancelled, self.requestID == requestID else { return }
                    self.logger.debug("Native artwork decode and downsample: \(artwork != nil, privacy: .public)")
                    if let artwork {
                        self.cacheArtwork(artwork, for: key)
                        if let releaseKey { self.cacheArtwork(artwork, for: releaseKey) }
                        self.displayingCatalogCover = false
                        self.setCurrent(artwork)
                        self.logger.debug("Assigned native artwork to the active track.")
                        return
                    }
                }

                if attempt == 2, lookupOnline, self.current == nil,
                   let releaseKey, let artist = metadata.0, let album = metadata.1 {
                    onlineTask = Task { [weak self, catalog] in
                        let catalogKey = ("catalog:" + (releaseKey as String)) as NSString
                        let artwork: TrackArtwork?
                        if let entry = self?.cache.object(forKey: catalogKey) {
                            artwork = entry.artwork
                        } else if let data = try? await catalog.cover(artist: artist, album: album, title: title) {
                            artwork = await Self.decode(data)
                        } else {
                            artwork = nil
                        }
                        guard let self, !Task.isCancelled, self.requestID == requestID,
                              self.allowsCatalog, self.current == nil, let artwork else { return }
                        self.cacheArtwork(artwork, for: catalogKey)
                        self.displayingCatalogCover = true
                        self.setCurrent(artwork)
                        self.logger.notice("Displayed a catalog artwork fallback.")
                    }
                }
            }
            if let onlineTask {
                await withTaskCancellationHandler {
                    await onlineTask.value
                } onCancel: {
                    onlineTask.cancel()
                }
            }
            guard let self, !Task.isCancelled, self.requestID == requestID else { return }
            if self.current == nil {
                self.state = .failed
                self.onChange?(nil)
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
        if let artwork {
            tint = artwork.averageColor
            state = .available
        }
        onChange?(artwork)
    }

    private final class CacheEntry {
        let artwork: TrackArtwork
        init(_ artwork: TrackArtwork) { self.artwork = artwork }
    }
}
