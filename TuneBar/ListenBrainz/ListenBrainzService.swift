import Foundation

struct ListenBrainzStatus: Equatable, Sendable {
    var configured = false
    var account: String?
    var enabled = false
    var nowPlaying = true
    var pending = 0
    var uncertain = 0
    var lastSubmission: Date?
    var authenticating = false
    var lockedByOtherInstance = false
    var notice: String?
}

actor ListenBrainzService {
    private let client: ListenBrainzClient
    private let keychain: ListenBrainzKeychain
    private let defaults: UserDefaults
    private let monotonic: @Sendable () -> ContinuousClock.Instant
    private let wall: @Sendable () -> Date
    private let jitter: @Sendable () -> Double
    private let minimumRequestSpacing: TimeInterval

    private static let enabledKey = "listenBrainzEnabledAccount"
    private static let nowPlayingKey = "listenBrainzSendNowPlaying"
    private static let lastSubmissionKey = "listenBrainzLastSubmission"
    private static let retryUntilKey = "listenBrainzRetryUntil"

    static var defaultOutboxFile: URL {
        URL.applicationSupportDirectory.appending(path: "TuneBar/ListenBrainz/outbox.json")
    }

    nonisolated let updates: AsyncStream<ListenBrainzStatus>
    private let update: AsyncStream<ListenBrainzStatus>.Continuation

    private var outbox: ScrobbleOutbox
    private var outboxLease: ScrobbleOutbox.Lease?
    private var tracker = ListeningTracker()
    private var credentials: ListenBrainzCredentials?
    private var status = ListenBrainzStatus()
    private var trackingSince: ContinuousClock.Instant?
    private var nowPlaying: Scrobble?
    private var lastPlayingSample: ContinuousClock.Instant?
    private var sendingNowPlaying: UUID?
    private var activeListen: UUID?
    private var worker: Task<Void, Never>?
    private var wake: Task<Void, Never>?
    private var authTask: Task<String, Error>?
    private var authorizationRevision = 0
    private var submissionRevision = 0
    private var rateLimitUntil: Date?
    private var nextRequestAt: Date?

    init(client: ListenBrainzClient = ListenBrainzClient(),
         keychain: ListenBrainzKeychain = .live,
         file: URL = ListenBrainzService.defaultOutboxFile,
         defaultsSuite: String? = nil,
         monotonic: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
         wall: @escaping @Sendable () -> Date = { .now },
         jitter: @escaping @Sendable () -> Double = { Double.random(in: 0.8...1.2) },
         minimumRequestSpacing: TimeInterval = 1) {
        self.client = client
        self.keychain = keychain
        defaults = defaultsSuite.flatMap(UserDefaults.init(suiteName:)) ?? .standard
        self.monotonic = monotonic
        self.wall = wall
        self.jitter = jitter
        self.minimumRequestSpacing = max(0, minimumRequestSpacing)
        outbox = ScrobbleOutbox(file: file)
        (updates, update) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        update.yield(status)
    }

    func restoreIfEnabled() {
        if defaults.string(forKey: Self.enabledKey) != nil { load() }
    }

    func load() {
        guard outboxLease == nil else { return }
        status.lockedByOtherInstance = false
        let lease: ScrobbleOutbox.Lease
        do {
            lease = try ScrobbleOutbox.Lease(outboxFile: outbox.file)
            try outbox.load()
        } catch ScrobbleOutbox.Lease.LockError.busy {
            status.lockedByOtherInstance = true
            status.notice = "ListenBrainz is managed by another running copy of TuneBar. Close that copy and reopen Settings."
            publish()
            return
        } catch {
            status.notice = "Couldn’t read the ListenBrainz queue in Application Support. Sharing is paused."
            publish()
            return
        }
        do {
            credentials = try keychain.load()
            outboxLease = lease
            status.notice = nil
            rateLimitUntil = defaults.object(forKey: Self.retryUntilKey) as? Date
            status.nowPlaying = defaults.object(forKey: Self.nowPlayingKey) == nil || defaults.bool(forKey: Self.nowPlayingKey)
            if let username = credentials?.username,
               defaults.string(forKey: Self.enabledKey) == username.lowercased() {
                status.enabled = true
                trackingSince = monotonic()
            }
        } catch {
            status.notice = "Couldn’t read ListenBrainz credentials. Check Keychain access and reopen Settings."
        }
        publish()
        drain()
    }

    func connect(token rawToken: String) async -> Bool {
        load()
        guard outboxLease != nil, credentials == nil, !status.authenticating else { return false }
        guard let cleanToken = ListenBrainzClient.sanitizeToken(rawToken) else {
            status.notice = "Enter a valid ListenBrainz user token."
            publish()
            return false
        }
        cancelConnect()
        let revision = authorizationRevision
        status.authenticating = true
        status.notice = nil
        publish()
        let task = Task { [client] in
            try await client.validateToken(cleanToken)
        }
        authTask = task
        defer { finishAuthorizationRequest(revision) }
        do {
            let username = try await task.value
            guard revision == authorizationRevision else { return false }
            let connected = ListenBrainzCredentials(username: username, token: cleanToken)
            try keychain.save(connected)
            credentials = connected
            status.notice = "Connected as \(username). Enable scrobbling to start sharing listening activity."
            return true
        } catch {
            guard revision == authorizationRevision else { return false }
            if let failure = error as? ListenBrainzError {
                status.notice = failure.message
            } else {
                status.notice = "Couldn’t save the ListenBrainz token in Keychain."
            }
            return false
        }
    }

    func cancelConnect() {
        authorizationRevision += 1
        authTask?.cancel()
        authTask = nil
        status.authenticating = false
        status.notice = nil
        publish()
    }

    private func finishAuthorizationRequest(_ revision: Int) {
        guard revision == authorizationRevision else { return }
        status.authenticating = false
        authTask = nil
        publish()
    }

    func setEnabled(_ enabled: Bool, keepPending: Bool = false) {
        guard let account = accountID else { return }
        if enabled {
            guard !status.enabled else { return }
            defaults.set(account, forKey: Self.enabledKey)
            status.enabled = true
            trackingSince = monotonic()
            status.notice = nil
        } else {
            stopSharing()
            status.notice = nil
            if !keepPending {
                do { try outbox.clear(account: account) }
                catch { status.notice = "Scrobbling stopped. Pending listens couldn’t be removed." }
            }
        }
        publish()
        drain()
    }

    func setNowPlaying(_ enabled: Bool) {
        guard outboxLease != nil else { return }
        status.nowPlaying = enabled
        defaults.set(enabled, forKey: Self.nowPlayingKey)
        if !enabled {
            nowPlaying = nil
            if sendingNowPlaying != nil { worker?.cancel() }
        }
        publish()
    }

    func disconnect() {
        guard let account = accountID else { return }
        stopSharing()
        cancelConnect()
        do {
            try outbox.clear(account: account)
            try keychain.save(nil)
            credentials = nil
            saveLastSubmission(nil, account: account)
            defaults.removeObject(forKey: Self.retryUntilKey)
            rateLimitUntil = nil
            nextRequestAt = nil
            status.notice = "Disconnected from ListenBrainz."
        } catch {
            status.notice = "Scrobbling stopped, but disconnect couldn’t finish. Try again."
        }
        publish()
    }

    func clearPending() {
        guard let account = accountID else { return }
        submissionRevision += 1
        worker?.cancel()
        do {
            try outbox.clear(account: account)
            status.notice = nil
        } catch {
            status.notice = "Couldn’t remove pending listens."
        }
        publish()
        drain()
    }

    func retryUncertain() {
        guard status.enabled, let account = accountID else { return }
        do {
            try outbox.releaseHeld(account: account, excluding: activeListen, now: wall())
            status.notice = nil
        } catch {
            status.notice = "Couldn’t update pending listens."
        }
        publish()
        drain()
    }

    func retryPending() {
        guard status.enabled, let account = accountID, worker == nil else { return }
        let now = wall()
        if let until = rateLimitUntil, until > now {
            status.notice = "ListenBrainz is in a retry delay. Pending listens will retry automatically."
        } else if !outbox.entries.contains(where: { $0.account == account && !$0.uncertain && $0.eligibleAt <= now }) {
            status.notice = "No pending listens are ready to retry."
        }
        publish()
        drain()
    }

    func receive(_ event: ListeningEvent) {
        guard status.enabled, let trackingSince, let account = accountID else { return }
        switch event {
        case .discontinuity:
            tracker.interrupt()
        case .snapshot(.closed), .snapshot(.noTrack):
            tracker.finish()
        case .snapshot(.ready(let snapshot)) where snapshot.sampledAt >= trackingSince:
            let result = tracker.receive(snapshot, now: monotonic(), wall: wall())
            if tracker.playingID != nil {
                lastPlayingSample = snapshot.sampledAt
            }
            if status.nowPlaying, let playing = result.nowPlaying {
                nowPlaying = playing
            }
            if let play = result.eligible {
                do {
                    try outbox.enqueue(play, account: account)
                    tracker.markQueued(play.id)
                } catch ScrobbleOutbox.StorageError.full {
                    status.notice = "The ListenBrainz queue is full. New listens can’t be saved until space is available."
                } catch {
                    status.notice = "Couldn’t save a pending listen."
                }
                publish()
            }
        case .snapshot:
            tracker.interrupt()
        }
        if nowPlaying?.id != tracker.playingID { nowPlaying = nil }
        if let sendingNowPlaying, sendingNowPlaying != tracker.playingID { worker?.cancel() }
        drain()
    }

    private var accountID: String? { credentials?.username.lowercased() }

    private func stopSharing() {
        defaults.removeObject(forKey: Self.enabledKey)
        status.enabled = false
        trackingSince = nil
        tracker.finish()
        nowPlaying = nil
        lastPlayingSample = nil
        submissionRevision += 1
        worker?.cancel()
        wake?.cancel()
        wake = nil
    }

    private func publish() {
        status.configured = credentials != nil
        status.account = credentials?.username
        let pending = outbox.entries.filter { $0.account == accountID }
        status.pending = pending.count
        status.uncertain = pending.filter { $0.uncertain && $0.play.id != activeListen }.count
        status.lastSubmission = accountID.flatMap { defaults.dictionary(forKey: Self.lastSubmissionKey)?[$0] as? Date }
        update.yield(status)
    }

    private func saveLastSubmission(_ date: Date?, account: String) {
        var history = defaults.dictionary(forKey: Self.lastSubmissionKey) ?? [:]
        history[account] = date
        defaults.set(history, forKey: Self.lastSubmissionKey)
    }

    private func drain() {
        guard status.enabled, worker == nil, let account = accountID,
              let credentials else { return }
        wake?.cancel()
        wake = nil
        let now = wall()
        let blockedUntil = [rateLimitUntil, nextRequestAt].compactMap { $0 }.max()
        if let blockedUntil, blockedUntil > now {
            if let rateLimitUntil, rateLimitUntil > now { nowPlaying = nil }
            schedule(at: blockedUntil, after: now)
            return
        }
        let revision = submissionRevision
        if let playing = nowPlaying {
            nowPlaying = nil
            if playing.id == tracker.playingID, let lastPlayingSample,
               lastPlayingSample.duration(to: monotonic()) <= .seconds(6) {
                sendingNowPlaying = playing.id
                if minimumRequestSpacing > 0 {
                    nextRequestAt = now.addingTimeInterval(minimumRequestSpacing)
                }
                worker = Task { [client] in
                    let result = await Result { try await client.nowPlaying(playing.track, token: credentials.token) }
                    finishNowPlaying(result, revision: revision)
                }
                return
            }
        }
        let entries = outbox.entries.filter { $0.account == account && !$0.uncertain }
        guard var entry = entries.first(where: { $0.eligibleAt <= now }) else {
            if let earliest = entries.map(\.eligibleAt).min() { schedule(at: earliest, after: now) }
            return
        }
        // A crash or cancellation after transmission leaves a held entry until the user decides to retry.
        entry.uncertain = true
        do {
            try outbox.update(entry)
            activeListen = entry.play.id
            publish()
        } catch {
            status.notice = "Couldn’t update the ListenBrainz queue. Sending is paused."
            publish()
            schedule(at: now.addingTimeInterval(30), after: now)
            return
        }
        if minimumRequestSpacing > 0 {
            nextRequestAt = now.addingTimeInterval(minimumRequestSpacing)
        }
        let candidate = entry
        worker = Task { [client] in
            let result = await Result { try await client.submitListen(candidate.play, token: credentials.token) }
            finishListen(candidate, result: result, revision: revision)
        }
    }

    private func finishNowPlaying(_ result: Result<Date?, any Error>, revision: Int) {
        sendingNowPlaying = nil
        defer { worker = nil; drain() }
        guard revision == submissionRevision else { return }
        switch result {
        case .success(let resetAt):
            if let resetAt { backOff(until: resetAt) }
        case .failure(let error):
            switch error as? ListenBrainzError {
            case .tokenRevoked, .tokenInvalid:
                revokeToken()
            case .retry(let date):
                backOff(until: date ?? wall().addingTimeInterval(15))
            default:
                break
            }
        }
    }

    private func finishListen(_ entry: ScrobbleOutbox.Entry, result: Result<Date?, any Error>, revision: Int) {
        defer { activeListen = nil; worker = nil; publish(); drain() }
        guard revision == submissionRevision else { return }
        do {
            switch result {
            case .success(let resetAt):
                try outbox.remove(entry.play.id)
                saveLastSubmission(wall(), account: entry.account)
                if let resetAt { backOff(until: resetAt) }
                status.notice = nil
            case .failure(let error):
                switch error as? ListenBrainzError {
                case .retry(let retryAt):
                    var waiting = entry
                    waiting.attempts += 1
                    let delay = min(3_600, 15 * pow(2, Double(min(waiting.attempts - 1, 8))) * jitter())
                    waiting.eligibleAt = max(wall().addingTimeInterval(delay), retryAt ?? .distantPast)
                    waiting.uncertain = false
                    backOff(until: waiting.eligibleAt)
                    try outbox.update(waiting)
                    status.notice = "ListenBrainz is temporarily unavailable. Pending listens will retry."
                case .tokenRevoked, .tokenInvalid:
                    var waiting = entry
                    waiting.uncertain = false
                    defer { revokeToken() }
                    try outbox.update(waiting)
                case .rejected(let reason):
                    try outbox.remove(entry.play.id)
                    status.notice = reason
                default:
                    status.notice = "One listen has an uncertain delivery result. Review it before retrying."
                }
            }
        } catch {
            status.notice = "Couldn’t update the ListenBrainz queue. Delivery may need review."
        }
    }

    private func revokeToken() {
        stopSharing()
        do { try keychain.save(nil) } catch { /* Opt-out is persisted even if Keychain is unavailable. */ }
        credentials = nil
        status.notice = ListenBrainzError.tokenRevoked.message
        publish()
    }

    private func schedule(at date: Date, after now: Date) {
        let delay = max(0, min(date.timeIntervalSince(now), 86_400))
        wake = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            await self?.drain()
        }
    }

    private func backOff(until date: Date) {
        rateLimitUntil = date
        defaults.set(date, forKey: Self.retryUntilKey)
    }
}

private extension Result where Failure == any Error {
    init(_ body: () async throws -> Success) async {
        do { self = .success(try await body()) }
        catch { self = .failure(error) }
    }
}
