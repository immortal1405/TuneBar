import Foundation

struct LastFMStatus: Equatable, Sendable {
    var configured = false
    var account: String?
    var enabled = false
    var nowPlaying = true
    var pending = 0
    var uncertain = 0
    var lastSubmission: Date?
    var waitingForApproval = false
    var authenticating = false
    var lockedByOtherInstance = false
    var notice: String?
}

enum ListeningEvent: Sendable {
    case snapshot(ProviderState)
    case discontinuity
}

actor LastFMService {
    private struct Authorization {
        let token: String
        let expires: Date
    }

    private let client: LastFMClient
    private let keychain: LastFMKeychain
    private let defaults: UserDefaults
    private let monotonic: @Sendable () -> ContinuousClock.Instant
    private let wall: @Sendable () -> Date
    private let jitter: @Sendable () -> Double
    private static let enabledKey = "lastFMEnabledAccount"
    private static let nowPlayingKey = "lastFMSendNowPlaying"
    private static let lastSubmissionKey = "lastFMLastSubmission"
    private static let retryUntilKey = "lastFMRetryUntil"
    nonisolated let updates: AsyncStream<LastFMStatus>
    private let update: AsyncStream<LastFMStatus>.Continuation

    private var outbox: ScrobbleOutbox
    private var outboxLease: ScrobbleOutbox.Lease?
    private var tracker = ListeningTracker()
    private var credentials: LastFMCredentials?
    private var authorization: Authorization?
    private var status = LastFMStatus()
    private var trackingSince: ContinuousClock.Instant?
    private var nowPlaying: Scrobble?
    private var lastPlayingSample: ContinuousClock.Instant?
    private var sendingNowPlaying: UUID?
    private var activeScrobble: UUID?
    private var worker: Task<Void, Never>?
    private var wake: Task<Void, Never>?
    private var authTask: Task<Authorization, Error>?
    private var sessionTask: Task<LastFMSession, Error>?
    private var authorizationRevision = 0
    private var submissionRevision = 0
    private var rateLimitUntil: Date?

    init(client: LastFMClient = LastFMClient(), keychain: LastFMKeychain = .live,
         file: URL = ScrobbleOutbox.defaultFile, defaultsSuite: String? = nil,
         monotonic: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
         wall: @escaping @Sendable () -> Date = { .now },
         jitter: @escaping @Sendable () -> Double = { Double.random(in: 0.8...1.2) }) {
        self.client = client
        self.keychain = keychain
        defaults = defaultsSuite.flatMap(UserDefaults.init(suiteName:)) ?? .standard
        self.monotonic = monotonic
        self.wall = wall
        self.jitter = jitter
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
            status.notice = "Last.fm is managed by another running copy of TuneBar. Close that copy and reopen Settings."
            publish()
            return
        } catch {
            status.notice = "Couldn’t read the Last.fm queue in Application Support. Sharing is paused."
            publish()
            return
        }
        do {
            credentials = try keychain.load()
            outboxLease = lease
            status.notice = nil
            rateLimitUntil = defaults.object(forKey: Self.retryUntilKey) as? Date
            status.nowPlaying = defaults.object(forKey: Self.nowPlayingKey) == nil || defaults.bool(forKey: Self.nowPlayingKey)
            if let name = credentials?.session?.name,
               defaults.string(forKey: Self.enabledKey) == name.lowercased() {
                status.enabled = true
                trackingSince = monotonic()
            }
        } catch {
            status.notice = "Couldn’t read Last.fm credentials. Check Keychain access and reopen Settings."
        }
        publish()
        drain()
    }

    func saveKeys(_ keys: LastFMKeys) -> Bool {
        load()
        guard outboxLease != nil, credentials?.session == nil else { return false }
        let hex = CharacterSet(charactersIn: "0123456789abcdefABCDEF")
        guard [keys.key, keys.secret].allSatisfy({ $0.utf8.count == 32 && $0.unicodeScalars.allSatisfy(hex.contains) }) else {
            status.notice = "Enter a 32-character hexadecimal API key and shared secret."
            publish()
            return false
        }
        cancelAuthorization()
        do {
            let replacement = LastFMCredentials(keys: keys)
            try keychain.save(replacement)
            credentials = replacement
            status.notice = "API credentials saved in Keychain."
            publish()
            return true
        } catch {
            status.notice = "Couldn’t save Last.fm credentials in Keychain."
            publish()
            return false
        }
    }

    func connect() async -> URL? {
        guard let keys = credentials?.keys, credentials?.session == nil, !status.authenticating else { return nil }
        cancelAuthorization()
        let revision = authorizationRevision
        status.authenticating = true
        publish()
        let task = Task { [client, wall] in
            let started = wall()
            let token = try await client.token(keys: keys)
            return Authorization(token: token, expires: started.addingTimeInterval(3_600))
        }
        authTask = task
        defer { finishAuthorizationRequest(revision) }
        do {
            let grant = try await task.value
            guard revision == authorizationRevision else { return nil }
            authorization = grant
            return LastFMClient.authorizationURL(keys: keys, token: grant.token)
        } catch {
            guard revision == authorizationRevision else { return nil }
            status.notice = (error as? LastFMError)?.message ?? "Couldn’t start Last.fm authorization."
            return nil
        }
    }

    func finishConnect() async {
        guard let grant = authorization, let keys = credentials?.keys, !status.authenticating else { return }
        guard grant.expires > wall() else {
            cancelAuthorization()
            status.notice = "The authorization token expired. Start Connect again."
            publish()
            return
        }
        let revision = authorizationRevision
        status.authenticating = true
        status.notice = nil
        publish()
        let task = Task { [client] in try await client.session(keys: keys, token: grant.token) }
        sessionTask = task
        defer { finishAuthorizationRequest(revision) }
        do {
            let session = try await task.value
            guard revision == authorizationRevision else { return }
            authorization = nil
            let connected = LastFMCredentials(keys: keys, session: session)
            try keychain.save(connected)
            credentials = connected
            status.notice = "Connected. Enable scrobbling to start sharing listening activity."
        } catch {
            guard revision == authorizationRevision else { return }
            let failure = error as? LastFMError
            switch failure {
            case .authorizationPending, .retry: break
            default: authorization = nil
            }
            status.notice = failure?.message ?? "Couldn’t store the Last.fm session in Keychain. Connect again."
        }
    }

    func cancelAuthorization() {
        authorizationRevision += 1
        authorization = nil
        authTask?.cancel()
        sessionTask?.cancel()
        authTask = nil
        sessionTask = nil
        status.authenticating = false
        status.notice = nil
        publish()
    }

    func browserOpenFailed(for url: URL) {
        guard let grant = authorization, let keys = credentials?.keys,
              url == LastFMClient.authorizationURL(keys: keys, token: grant.token) else { return }
        cancelAuthorization()
        status.notice = "Couldn’t open your browser. Start Connect again."
        publish()
    }

    private func finishAuthorizationRequest(_ revision: Int) {
        guard revision == authorizationRevision else { return }
        status.authenticating = false
        authTask = nil
        sessionTask = nil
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
                catch { status.notice = "Scrobbling stopped. Pending plays couldn’t be removed." }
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
        guard let account = accountID, var saved = credentials else { return }
        stopSharing()
        cancelAuthorization()
        do {
            try outbox.clear(account: account)
            saved.session = nil
            try keychain.save(saved)
            credentials = saved
            saveLastSubmission(nil, account: account)
            status.notice = "Disconnected from Last.fm."
        } catch {
            status.notice = "Scrobbling stopped, but disconnect couldn’t finish. Try again."
        }
        publish()
    }

    func removeKeys() {
        guard outboxLease != nil, credentials?.session == nil else { return }
        cancelAuthorization()
        do {
            try keychain.save(nil)
            credentials = nil
            status.notice = nil
        } catch {
            status.notice = "Couldn’t remove your Last.fm API credentials from Keychain."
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
            status.notice = "Couldn’t remove pending plays."
        }
        publish()
        drain()
    }

    func retryUncertain() {
        guard status.enabled, let account = accountID else { return }
        do {
            try outbox.releaseHeld(account: account, excluding: activeScrobble, now: wall())
            status.notice = nil
        } catch {
            status.notice = "Couldn’t update pending plays."
        }
        publish()
        drain()
    }

    func retryPending() {
        guard status.enabled, let account = accountID, worker == nil else { return }
        let now = wall()
        if let until = rateLimitUntil, until > now {
            status.notice = "Last.fm is in a retry delay. Pending plays will retry automatically."
        } else if !outbox.entries.contains(where: { $0.account == account && !$0.uncertain && $0.eligibleAt <= now }) {
            status.notice = "No pending plays are ready to retry."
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
                    status.notice = "The Last.fm queue is full. New plays can’t be saved until space is available."
                } catch {
                    status.notice = "Couldn’t save a pending scrobble."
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

    private var accountID: String? { credentials?.session?.name.lowercased() }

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
        status.account = credentials?.session?.name
        status.waitingForApproval = authorization != nil
        let pending = outbox.entries.filter { $0.account == accountID }
        status.pending = pending.count
        status.uncertain = pending.filter { $0.uncertain && $0.play.id != activeScrobble }.count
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
              let credentials, let session = credentials.session else { return }
        wake?.cancel()
        wake = nil
        let now = wall()
        if let rateLimitUntil, rateLimitUntil > now {
            nowPlaying = nil
            schedule(at: rateLimitUntil, after: now)
            return
        }
        let revision = submissionRevision
        if let playing = nowPlaying {
            nowPlaying = nil
            if playing.id == tracker.playingID, let lastPlayingSample,
               lastPlayingSample.duration(to: monotonic()) <= .seconds(6) {
                sendingNowPlaying = playing.id
                worker = Task { [client] in
                    let result = await Result { try await client.nowPlaying(playing.track, keys: credentials.keys, session: session) }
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
            activeScrobble = entry.play.id
            publish()
        } catch {
            status.notice = "Couldn’t update the Last.fm queue. Sending is paused."
            publish()
            schedule(at: now.addingTimeInterval(30), after: now)
            return
        }
        let candidate = entry
        worker = Task { [client] in
            let result = await Result { try await client.scrobble(candidate.play, keys: credentials.keys, session: session) }
            finishScrobble(candidate, result: result, revision: revision)
        }
    }

    private func finishNowPlaying(_ result: Result<Void, any Error>, revision: Int) {
        sendingNowPlaying = nil
        defer { worker = nil; drain() }
        guard revision == submissionRevision, case .failure(let error) = result else { return }
        switch error as? LastFMError {
        case .sessionRevoked: revokeSession()
        case .retry(let date):
            backOff(until: date ?? wall().addingTimeInterval(15))
        default: break
        }
    }

    private func finishScrobble(_ entry: ScrobbleOutbox.Entry, result: Result<Void, any Error>, revision: Int) {
        defer { activeScrobble = nil; worker = nil; publish(); drain() }
        guard revision == submissionRevision else { return }
        do {
            switch result {
            case .success:
                try outbox.remove(entry.play.id)
                saveLastSubmission(wall(), account: entry.account)
                status.notice = nil
            case .failure(let error):
                switch error as? LastFMError {
                case .retry(let retryAt):
                    var waiting = entry
                    waiting.attempts += 1
                    let delay = min(3_600, 15 * pow(2, Double(min(waiting.attempts - 1, 8))) * jitter())
                    waiting.eligibleAt = max(wall().addingTimeInterval(delay), retryAt ?? .distantPast)
                    waiting.uncertain = false
                    backOff(until: waiting.eligibleAt)
                    try outbox.update(waiting)
                    status.notice = "Last.fm is temporarily unavailable. Pending plays will retry."
                case .sessionRevoked:
                    var waiting = entry
                    waiting.uncertain = false
                    defer { revokeSession() }
                    try outbox.update(waiting)
                case .rejected(let reason):
                    try outbox.remove(entry.play.id)
                    status.notice = reason
                default:
                    status.notice = "One play has an uncertain delivery result. Review it before retrying."
                }
            }
        } catch {
            status.notice = "Couldn’t update the Last.fm queue. Delivery may need review."
        }
    }

    private func revokeSession() {
        stopSharing()
        if var saved = credentials {
            saved.session = nil
            do { try keychain.save(saved) } catch { /* Opt-out is persisted even if Keychain is unavailable. */ }
            credentials = saved
        }
        status.notice = LastFMError.sessionRevoked.message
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
