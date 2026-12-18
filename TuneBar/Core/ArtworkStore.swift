import CryptoKit
import Foundation
import Observation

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
    private let catalog = CatalogArtwork()
    private let cache = NSCache<NSString, CacheEntry>()
    private let nativeRetryDelays: [Duration]
    private let nativeRefreshInterval: Duration
    private let nativeVerificationDelay: Duration?
    private var task: Task<Void, Never>?
    private var catalogTask: Task<Void, Never>?
    private var paletteTask: Task<Void, Never>?
    private var verificationTask: Task<Void, Never>?
    private var nativeRefreshAttempts = 0
    private var nextNativeRetry: ContinuousClock.Instant?
    private var lastNativeArtwork: (digest: SHA256.Digest, releaseKey: NSString?)?
    private var requestID = UUID()
    private var track: TrackIdentity?
    private var artist: String?
    private var album: String?
    private var title: String?
    private var displayingCatalogCover = false
    private var allowsCatalog = PlayerPreference.catalogArtwork.value()

    init(provider: MusicMediaProvider,
         nativeRetryDelays: [Duration] = [.zero, .milliseconds(80), .milliseconds(230), .milliseconds(550), .seconds(1.1)],
         nativeRefreshInterval: Duration = .seconds(2),
         nativeVerificationDelay: Duration? = .seconds(1.2)) {
        self.provider = provider
        self.nativeRetryDelays = nativeRetryDelays
        self.nativeRefreshInterval = nativeRefreshInterval
        self.nativeVerificationDelay = nativeVerificationDelay
        cache.countLimit = 16
        cache.totalCostLimit = 8 * 1_024 * 1_024
    }

    func update(to track: TrackIdentity?, artist: String? = nil, album: String? = nil, title: String? = nil) {
        if self.track == track {
            guard track != nil, current == nil,
                  (self.artist != artist || self.album != album || self.title != title) else { return }
        }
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

    func refreshNativeIfNeeded(for track: TrackIdentity) {
        guard self.track == track, let nextNativeRetry, nextNativeRetry <= .now else { return }
        self.nextNativeRetry = nil
        let requestID = self.requestID
        task = Task { [weak self] in
            guard let self else { return }
            let allowStale = self.nativeRefreshAttempts >= 1
            if await self.loadNative(for: track, releaseKey: self.releaseKey,
                                     requestID: requestID, allowStaleDuplicate: allowStale) { return }
            guard !Task.isCancelled, self.requestID == requestID else { return }
            self.nativeRefreshAttempts = min(2, self.nativeRefreshAttempts + 1)
            self.scheduleNativeRetry(requestID: requestID)
        }
    }

    private var releaseKey: NSString? {
        guard let artist, let album, !artist.isEmpty, !album.isEmpty else { return nil }
        return "release:\(artist.count):\(artist)\(album)" as NSString
    }

    private func cacheKey(for track: TrackIdentity) -> NSString {
        "\(track.sessionGeneration):\(track.itemKey)" as NSString
    }

    private func reload() {
        task?.cancel()
        task = nil
        catalogTask?.cancel()
        catalogTask = nil
        paletteTask?.cancel()
        paletteTask = nil
        verificationTask?.cancel()
        verificationTask = nil
        nativeRefreshAttempts = 0
        nextNativeRetry = nil
        let requestID = UUID()
        self.requestID = requestID
        displayingCatalogCover = false
        guard let track else {
            tint = nil
            state = .none
            setCurrent(nil)
            return
        }
        let releaseKey = self.releaseKey
        let trackKey = cacheKey(for: track)
        if let entry = cache.object(forKey: trackKey) {
            setCurrent(entry.artwork)
            if entry.artwork.ambientColors.isEmpty {
                enrich(entry.artwork, keys: [trackKey, releaseKey].compactMap { $0 }, requestID: requestID)
            }
            return
        }
        let catalogKey = releaseKey.map { ("catalog:" + ($0 as String)) as NSString }
        let cachedNative = releaseKey.flatMap { cache.object(forKey: $0)?.artwork }
        let cachedCatalog = allowsCatalog ? catalogKey.flatMap { cache.object(forKey: $0)?.artwork } : nil
        displayingCatalogCover = cachedNative == nil && cachedCatalog != nil
        state = .loading
        setCurrent(cachedNative ?? cachedCatalog)
        if let artwork = current, artwork.ambientColors.isEmpty {
            enrich(artwork, keys: [displayingCatalogCover ? catalogKey : releaseKey].compactMap { $0 }, requestID: requestID)
        }
        if current == nil, allowsCatalog, let artist, let album, let catalogKey {
            startCatalogLookup(artist: artist, album: album, title: title, key: catalogKey, requestID: requestID)
        }
        task = Task { [weak self, nativeRetryDelays] in
            let clock = ContinuousClock()
            let start = clock.now
            for delay in nativeRetryDelays {
                do { try await clock.sleep(until: start + delay) } catch { return }
                guard let self else { return }
                if await self.loadNative(for: track, releaseKey: releaseKey, requestID: requestID) { return }
                guard !Task.isCancelled, self.requestID == requestID else { return }
            }
            guard let self, !Task.isCancelled, self.requestID == requestID else { return }
            self.scheduleNativeRetry(requestID: requestID)
            self.markFailureIfFinished()
        }
    }

    private func startCatalogLookup(artist: String, album: String, title: String?, key: NSString, requestID: UUID) {
        catalogTask = Task { [weak self, catalog] in
            do { try await Task.sleep(for: .milliseconds(230)) } catch { return }
            let data = try? await catalog.cover(artist: artist, album: album, title: title)
            let artwork: TrackArtwork?
            if let data, !Task.isCancelled { artwork = await Self.thumbnail(data) } else { artwork = nil }
            guard let self, !Task.isCancelled, self.requestID == requestID else { return }
            self.catalogTask = nil
            if self.allowsCatalog, self.current == nil, let artwork {
                self.displayingCatalogCover = true
                self.show(artwork, keys: [key], requestID: requestID)
            }
            self.markFailureIfFinished()
        }
    }

    private func markFailureIfFinished() {
        guard current == nil, catalogTask == nil, nextNativeRetry != nil else { return }
        state = .failed
        onChange?(nil)
    }

    private func scheduleNativeRetry(requestID: UUID) {
        guard !Task.isCancelled, self.requestID == requestID else { return }
        nextNativeRetry = ContinuousClock.now + nativeRefreshInterval * (1 << nativeRefreshAttempts)
    }

    private func loadNative(
        for track: TrackIdentity,
        releaseKey: NSString?,
        requestID: UUID,
        allowStaleDuplicate: Bool = false
    ) async -> Bool {
        let data = try? await provider.artwork(for: track)
        guard !Task.isCancelled, self.requestID == requestID, let data else { return false }
        let digest = SHA256.hash(data: data)
        if !allowStaleDuplicate,
           let previous = lastNativeArtwork,
           previous.digest == digest,
           previous.releaseKey != releaseKey || releaseKey == nil {
            // Music.app can temporarily return the previous track's artwork bytes right after a track change.
            return false
        }
        let artwork = await Self.thumbnail(data)
        guard !Task.isCancelled, self.requestID == requestID, let artwork else { return false }
        lastNativeArtwork = (digest, releaseKey)
        catalogTask?.cancel()
        catalogTask = nil
        displayingCatalogCover = false
        show(artwork, keys: [cacheKey(for: track), releaseKey].compactMap { $0 }, requestID: requestID)
        scheduleVerification(for: track, releaseKey: releaseKey, digest: digest, requestID: requestID)
        return true
    }

    private func scheduleVerification(
        for track: TrackIdentity,
        releaseKey: NSString?,
        digest: SHA256.Digest,
        requestID: UUID
    ) {
        guard let delay = nativeVerificationDelay else { return }
        verificationTask?.cancel()
        verificationTask = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, !Task.isCancelled, self.requestID == requestID else { return }
            let data = try? await self.provider.artwork(for: track)
            guard !Task.isCancelled, self.requestID == requestID, let data else { return }
            let updatedDigest = SHA256.hash(data: data)
            guard updatedDigest != digest else { return }
            let artwork = await Self.thumbnail(data)
            guard !Task.isCancelled, self.requestID == requestID, let artwork else { return }
            self.lastNativeArtwork = (updatedDigest, releaseKey)
            self.catalogTask?.cancel()
            self.catalogTask = nil
            self.displayingCatalogCover = false
            self.show(artwork, keys: [self.cacheKey(for: track), releaseKey].compactMap { $0 }, requestID: requestID)
        }
    }

    private static func thumbnail(_ data: Data) async -> TrackArtwork? {
        await Task.detached(priority: .userInitiated) { ArtworkDecoder.thumbnail(data) }.value
    }

    private func show(_ artwork: TrackArtwork, keys: [NSString], requestID: UUID) {
        for key in keys { cacheArtwork(artwork, for: key) }
        setCurrent(artwork)
        enrich(artwork, keys: keys, requestID: requestID)
    }

    private func enrich(_ artwork: TrackArtwork, keys: [NSString], requestID: UUID) {
        paletteTask?.cancel()
        paletteTask = Task { [weak self] in
            let enriched = await Task.detached(priority: .utility) { ArtworkDecoder.addingPalette(artwork) }.value
            guard let self, !Task.isCancelled, self.requestID == requestID,
                  self.current?.image === artwork.image else { return }
            for key in keys { self.cacheArtwork(enriched, for: key) }
            self.setCurrent(enriched)
        }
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
