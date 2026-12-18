import AppKit
import OSLog

@MainActor
final class MusicMediaProvider: MediaProvider {
    private enum Confirmation: Hashable {
        case playback, navigation, seek, output, option(MusicSnapshotDetail)

        init(_ command: MediaCommand) {
            switch command {
            case .play, .pause: self = .playback
            case .next, .previous: self = .navigation
            case .seek: self = .seek
            case .selectOutput: self = .output
            case .setShuffle: self = .option(.shuffle)
            case .setRepeat: self = .option(.loop)
            case .setFavorite: self = .option(.favorite)
            }
        }
    }

    private let logger = Logger(subsystem: "local.tunebar.app", category: "Music")
    private let events: any MusicEvents
    private let runningProcess: @MainActor () -> MusicProcess?
    private let stream: AsyncStream<ProviderState>
    private let continuation: AsyncStream<ProviderState>.Continuation
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var state: ProviderState = .closed
    private var session: MusicSession?
    private var generation: UInt64 = 0
    private var timer: Task<Void, Never>?
    private var deadline: ContinuousClock.Instant?
    private var readTask: Task<Void, Never>?
    private var authorizationTask: Task<Void, Never>?
    private var commandInFlight = false
    private var commandRevision: UInt64 = 0
    private var refreshPending = false
    private var confirmations: [Confirmation: (revision: UInt64, task: Task<Void, Error>)] = [:]
    private var lastMetadataRead: ContinuousClock.Instant?
    private var lastOptionsRead: ContinuousClock.Instant?
    private var isExpanded = false
    private var failures = 0
    private var emptyReads = 0

    init(events: any MusicEvents = NativeMusicEvents(),
         runningProcess: @escaping @MainActor () -> MusicProcess? = { MusicProcess.running }) {
        self.events = events
        self.runningProcess = runningProcess
        (stream, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        continuation.yield(.closed)
    }

    func updates() -> AsyncStream<ProviderState> { stream }

    func currentSnapshot() async -> MediaSnapshot? { state.snapshot }

    func artwork(for track: TrackIdentity) async throws -> Data? {
        guard let session, state.snapshot?.identity == track else { return nil }
        let result = try await events.artwork(for: track, session: session)
        guard self.session == session, state.snapshot?.identity == track else { return nil }
        return result
    }

    func startMonitoring() {
        guard observers.isEmpty else { return }
        let workspace = NSWorkspace.shared.notificationCenter
        let launched = workspace.addObserver(forName: NSWorkspace.didLaunchApplicationNotification,
                                             object: nil, queue: .main) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier == MusicProcess.bundleID else { return }
            let process = app.isTerminated ? nil : MusicProcess(pid: app.processIdentifier, launchedAt: app.launchDate)
            Task { @MainActor in
                guard let self else { return }
                self.setProcess(process ?? self.runningProcess())
            }
        }
        let activated = workspace.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                              object: nil, queue: .main) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier == MusicProcess.bundleID else { return }
            let process = app.isTerminated ? nil : MusicProcess(pid: app.processIdentifier, launchedAt: app.launchDate)
            Task { @MainActor in
                guard let self, self.session == nil || self.state.isIdle else { return }
                if self.session == nil, let process {
                    self.setProcess(process)
                }
                self.reconnectIfNeeded()
            }
        }
        let terminated = workspace.addObserver(forName: NSWorkspace.didTerminateApplicationNotification,
                                                object: nil, queue: .main) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let pid = app.processIdentifier
            Task { @MainActor in
                guard let self, self.session?.process.pid == pid else { return }
                self.setProcess(nil)
                if let replacement = self.runningProcess(), replacement.pid != pid {
                    self.setProcess(replacement)
                }
            }
        }
        let wake = workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.handleSystemResume() }
        }
        let screenWake = workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.handleSystemResume() }
        }
        let sessionActive = workspace.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.handleSystemResume() }
        }
        observers = [
            (workspace, launched),
            (workspace, activated),
            (workspace, terminated),
            (workspace, wake),
            (workspace, screenWake),
            (workspace, sessionActive),
        ]
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handlePlayerInfoNotification),
            name: Notification.Name("com.apple.Music.playerInfo"),
            object: nil,
            suspensionBehavior: .deliverImmediately
        )
        setProcess(runningProcess())
    }

    func stopMonitoring() {
        for (center, observer) in observers { center.removeObserver(observer) }
        observers.removeAll()
        DistributedNotificationCenter.default().removeObserver(
            self,
            name: Notification.Name("com.apple.Music.playerInfo"),
            object: nil
        )
        setProcess(nil)
        readTask?.cancel()
        authorizationTask?.cancel()
        continuation.finish()
    }

    func setProcess(_ process: MusicProcess?) {
        guard session?.process != process else { return }
        cancelTimer()
        for confirmation in confirmations.values { confirmation.task.cancel() }
        confirmations.removeAll()
        lastMetadataRead = nil
        lastOptionsRead = nil
        generation += 1
        session = process.map { MusicSession(process: $0, generation: generation) }
        failures = 0
        emptyReads = 0
        refreshPending = false
        publish(process == nil ? .closed : .connecting)
        scheduleRefresh(after: .zero)
    }

    func setExpanded(_ expanded: Bool) {
        isExpanded = expanded
        if expanded {
            reconnectIfNeeded()
        }
    }

    func reconnectIfNeeded() {
        if !observers.isEmpty {
            reconnectProcessIfNeeded()
        }
        refreshMusicDetails()
    }

    func handlePlayerInfoHint() {
        reconnectProcessIfNeeded()
        refreshMusicDetails()
    }

    private func reconnectProcessIfNeeded() {
        if session == nil || session?.process.isRunning() != true {
            setProcess(runningProcess())
        }
    }

    @objc private nonisolated func handlePlayerInfoNotification(_ notification: Notification) {
        Task { @MainActor [weak self] in
            self?.handlePlayerInfoHint()
        }
    }

    private func handleSystemResume() {
        setProcess(runningProcess())
        if state.snapshot != nil { publish(.connecting) }
        scheduleRefresh(after: .zero)
    }

    private func refreshMusicDetails() {
        lastMetadataRead = nil
        scheduleRefresh(after: .zero)
    }

    func outputs() async throws -> [MusicOutput] {
        guard let session else { throw MusicEventError.processGone }
        let choices = try await events.outputs(session)
        guard self.session == session else { throw MusicEventError.processGone }
        return choices
    }

    func retry() {
        guard let session, authorizationTask == nil else { return }
        if state == .consentRequired {
            cancelTimer()
            publish(.connecting)
            authorizationTask = Task { [weak self, events] in
                let error: (any Error)?
                do {
                    try await events.requestConsent(for: session)
                    error = nil
                } catch let caught {
                    error = caught
                }
                guard let self else { return }
                self.authorizationTask = nil
                if self.session == session, let error { self.accept(error) }
                self.scheduleRefresh(after: .zero)
            }
        } else {
            // When permission was denied, Retry only checks the current System Settings grant.
            if state == .permissionRequired { publish(.connecting) }
            scheduleRefresh(after: .zero)
        }
    }

    func send(_ command: MediaCommand, expectedTrack: TrackIdentity) async throws {
        let confirmation = try await dispatch(command, expectedTrack: expectedTrack, followsTrackChanges: false)
        try await withTaskCancellationHandler {
            try await confirmation?.value
        } onCancel: {
            confirmation?.cancel()
        }
    }

    func dispatch(_ command: MediaCommand, expectedTrack: TrackIdentity,
                  followsTrackChanges: Bool) async throws -> Task<Void, Error>? {
        guard let session, let snapshot = state.snapshot, !commandInFlight,
              snapshot.identity == expectedTrack || (followsTrackChanges && command.followsTrackChanges
                  && session.generation == expectedTrack.sessionGeneration) else {
            throw MusicEventError.trackChanged
        }
        if case .seek(let seconds) = command, !snapshot.canSeek || !seconds.isFinite {
            throw MusicEventError.unsupported
        }
        try Task.checkCancellation()
        cancelTimer()
        commandInFlight = true
        commandRevision &+= 1
        let revision = commandRevision
        let kind = Confirmation(command)
        var written = false
        defer {
            commandInFlight = false
            scheduleRefresh(after: refreshPending || !written ? .zero : refreshInterval)
        }
        do {
            if followsTrackChanges && command.followsTrackChanges {
                try await events.sendTransport(command, previousTrack: snapshot.identity, session: session)
            } else {
                try await events.send(command, track: expectedTrack, session: session)
            }
            guard self.session == session else { throw MusicEventError.trackChanged }
            written = true
        } catch {
            guard self.session == session else { throw MusicEventError.trackChanged }
            acceptCommandError(error)
            throw error
        }
        confirmations[kind]?.task.cancel()
        if kind == .navigation {
            confirmations[.seek]?.task.cancel()
            confirmations[.option(.favorite)]?.task.cancel()
        }
        let acceptedAt = ContinuousClock.now
        let task = Task { [weak self] in
            guard let self else { throw CancellationError() }
            defer {
                if self.confirmations[kind]?.revision == revision { self.confirmations[kind] = nil }
            }
            do {
                try await self.confirm(command, kind: kind, from: snapshot, at: acceptedAt,
                                       session: session, revision: revision)
            } catch {
                if self.session == session, self.commandRevision == revision, !Task.isCancelled {
                    self.acceptCommandError(error)
                }
                throw error
            }
        }
        confirmations[kind] = (revision, task)
        return task
    }

    private func confirm(_ command: MediaCommand, kind: Confirmation, from previous: MediaSnapshot,
                         at acceptedAt: ContinuousClock.Instant, session: MusicSession, revision: UInt64) async throws {
        let checkpoints: [Int]
        let detail: MusicSnapshotDetail
        switch kind {
        case .navigation: (checkpoints, detail) = ([0, 35, 95, 200, 370], .playback)
        case .playback:
            if case .play = command {
                checkpoints = [0, 50, 140, 320, 650, 1_200, 2_000]
            } else {
                checkpoints = [0, 35, 100, 200, 360]
            }
            detail = .playback
        case .seek: (checkpoints, detail) = ([0, 45, 120, 260, 500, 750], .playback)
        case .option(let option): (checkpoints, detail) = ([0, 45, 140, 260], option)
        case .output: (checkpoints, detail) = ([0, 55, 135, 300, 650, 1_200], .playback)
        }

        var latest: MediaSnapshot?
        for checkpoint in checkpoints {
            if checkpoint > 0 {
                try await ContinuousClock().sleep(until: acceptedAt + .milliseconds(checkpoint))
            }
            try Task.checkCancellation()
            guard self.session == session else { throw MusicEventError.trackChanged }
            if case .selectOutput(let output) = command {
                let selected = try await events.isOutputSelected(output, session: session)
                try Task.checkCancellation()
                guard self.session == session else { throw MusicEventError.trackChanged }
                if selected { return }
                continue
            }

            let sample: MediaSnapshot?
            do {
                sample = try await events.sample(session, reusing: state.snapshot ?? previous, detail: detail, afterCommand: true)
            } catch MusicEventError.trackChanged {
                continue
            }
            try Task.checkCancellation()
            guard self.session == session else { throw MusicEventError.trackChanged }
            guard let sample else { continue }
            latest = sample
            if !command.followsTrackChanges && sample.identity != previous.identity {
                publishReadback(sample, detail: detail, revision: revision)
                throw MusicEventError.trackChanged
            }
            if confirms(command, sample: sample, previous: previous, acceptedAt: acceptedAt) {
                publishReadback(sample, detail: detail, revision: revision)
                return
            }
        }
        if let latest { publishReadback(latest, detail: detail, revision: revision) }
        switch kind {
        case .navigation: return // At the end of a queue, a skip can leave the track unchanged.
        case .playback: throw MusicEventError.playbackUnconfirmed
        case .seek: throw MusicEventError.seekUnconfirmed
        case .output: throw MusicEventError.outputUnconfirmed
        case .option(.shuffle): throw MusicEventError.settingUnconfirmed("Shuffle")
        case .option(.loop): throw MusicEventError.settingUnconfirmed("Loop")
        case .option(.favorite): throw MusicEventError.settingUnconfirmed("Favorite")
        case .option: throw MusicEventError.unsupported
        }
    }

    private func confirms(_ command: MediaCommand, sample: MediaSnapshot, previous: MediaSnapshot,
                          acceptedAt: ContinuousClock.Instant) -> Bool {
        switch command {
        case .play: return sample.playback == .playing
        case .pause: return sample.playback == .paused || sample.playback == .stopped
        case .next, .previous:
            if sample.identity != previous.identity || (sample.playback == .stopped && previous.playback != .stopped) {
                return true
            }
            if let old = previous.positionSeconds, let new = sample.positionSeconds {
                return new < 2 && old - new > 0.75
            }
            return false
        case .seek(let seconds):
            guard let duration = previous.durationSeconds, let position = sample.positionSeconds else { return false }
            let age = acceptedAt.duration(to: sample.sampledAt).components
            let elapsed = sample.playback == .playing ? max(0, Double(age.seconds) + Double(age.attoseconds) / 1e18) : 0
            let target = min(duration, max(0, seconds))
            return abs(position - min(duration, target + elapsed)) <= 1.25
        case .setFavorite(let value): return sample.options.favorite == value
        case .setShuffle(let value): return sample.options.shuffle == value
        case .setRepeat(let value): return sample.options.repeatMode == value
        case .selectOutput: return false
        }
    }

    private func publishReadback(_ sample: MediaSnapshot, detail: MusicSnapshotDetail, revision: UInt64) {
        let newerSample = state.snapshot.map { $0.sampledAt > sample.sampledAt } ?? false
        guard commandRevision == revision, !commandInFlight, !newerSample else {
            // A newer playback-only sample may still contain the old option values.
            if detail != .playback { lastOptionsRead = nil }
            if detail != .playback || (!newerSample && state.snapshot?.identity != sample.identity) {
                scheduleRefresh(after: .zero)
            }
            return
        }
        publishSample(sample, detail: detail, keepingMetadata: true)
    }

    private func publishSample(_ sample: MediaSnapshot, detail: MusicSnapshotDetail, keepingMetadata: Bool) {
        if let current = state.snapshot, current.identity == sample.identity {
            let options = detail.merging(sample.options, into: current.options)
            let metadata = keepingMetadata ? current : sample
            publish(.ready(metadata.resampled(position: sample.positionSeconds, at: sample.sampledAt,
                                               playback: sample.playback, options: options)))
        } else {
            publish(.ready(sample))
        }
    }

    private func acceptCommandError(_ error: Error) {
        switch error as? MusicEventError {
        case .processGone, .consentNeeded, .permissionDenied: accept(error)
        default: break
        }
    }

    private func scheduleRefresh(after delay: Duration) {
        guard session != nil, state != .permissionRequired, state != .consentRequired else { return }
        guard readTask == nil, authorizationTask == nil, !commandInFlight else {
            if delay == .zero { refreshPending = true }
            return
        }
        let due = ContinuousClock.now + delay
        if let deadline, deadline <= due { return }
        cancelTimer()
        deadline = due
        timer = Task { [weak self] in
            do {
                try await ContinuousClock().sleep(until: due)
            } catch { return }
            self?.beginRead()
        }
    }

    private func beginRead() {
        timer = nil
        deadline = nil
        guard let session else { return }
        refreshPending = false
        let revision = commandRevision
        let previous = state.snapshot
        let now = ContinuousClock.now
        let fullRead = lastMetadataRead.map { $0.duration(to: now) >= .seconds(10) } ?? true
        let refreshOptions = fullRead || (lastOptionsRead.map { $0.duration(to: now) >= .seconds(2) } ?? true)
        let detail: MusicSnapshotDetail = refreshOptions ? .options : .playback
        if fullRead { lastMetadataRead = now }
        if refreshOptions { lastOptionsRead = now }
        readTask = Task { [weak self, events] in
            let result: Result<MediaSnapshot?, any Error>
            do {
                result = .success(try await events.sample(session, reusing: fullRead ? nil : previous, detail: detail, afterCommand: false))
            } catch {
                result = .failure(error)
            }
            guard let self else { return }
            self.readTask = nil
            let pending = self.refreshPending
            self.refreshPending = false
            guard self.session == session, self.commandRevision == revision else {
                if fullRead { self.lastMetadataRead = nil }
                if refreshOptions { self.lastOptionsRead = nil }
                self.scheduleRefresh(after: .zero)
                return
            }
            var retrySoon = false
            var changingTracks = false
            switch result {
            case .success(let snapshot):
                self.failures = 0
                if snapshot == nil, self.state.snapshot != nil, self.emptyReads == 0 {
                    self.emptyReads += 1
                    retrySoon = true
                } else {
                    self.emptyReads = 0
                    if let snapshot {
                        let previous = self.state.snapshot
                        retrySoon = previous?.identity != snapshot.identity || previous?.playback != snapshot.playback
                        if previous?.identity != snapshot.identity {
                            self.lastOptionsRead = snapshot.sampledAt
                        }
                        if self.state.snapshot.map({ $0.sampledAt <= snapshot.sampledAt }) ?? true {
                            self.publishSample(snapshot, detail: detail, keepingMetadata: false)
                        }
                    } else if !self.commandInFlight {
                        self.publish(.noTrack)
                    }
                }
            case .failure(let error):
                if fullRead { self.lastMetadataRead = nil }
                if refreshOptions { self.lastOptionsRead = nil }
                self.emptyReads = 0
                self.accept(error)
                changingTracks = (error as? MusicEventError) == .trackChanged
            }
            let delay: Duration = if pending && self.failures == 0 { .zero }
                else if changingTracks { self.failures < 3 ? .milliseconds(45) : .milliseconds(250) }
                else if retrySoon { .milliseconds(45) }
                else { self.refreshInterval }
            if !self.commandInFlight { self.scheduleRefresh(after: delay) }
        }
    }

    private var refreshInterval: Duration {
        if failures == 1 && state.snapshot != nil { return .milliseconds(65) }
        if failures > 0 { return .seconds(3 * (1 << min(failures - 1, 3))) }
        if isExpanded { return .milliseconds(250) }
        return state.snapshot?.playback == .playing ? .seconds(1) : .seconds(2)
    }

    private func accept(_ error: any Error) {
        switch error as? MusicEventError {
        case .processGone:
            let running = runningProcess()
            if running != session?.process {
                setProcess(running)
            } else {
                failures = min(failures + 1, 4)
                publish(.unavailable("Music connection was interrupted."))
            }
        case .consentNeeded:
            publish(.consentRequired)
        case .permissionDenied:
            publish(.permissionRequired)
        case .trackChanged:
            // Skip an inconsistent sample without replacing the visible card during a track change.
            failures = min(failures + 1, 4)
            if failures >= 4 { publish(.unavailable("Music is changing tracks.")) }
        default:
            failures = min(failures + 1, 4)
            publish(.unavailable(error.localizedDescription))
        }
    }

    private func cancelTimer() {
        timer?.cancel()
        timer = nil
        deadline = nil
    }

    private func publish(_ newState: ProviderState) {
        let previous = state
        state = newState
        continuation.yield(newState)
        switch newState {
        case .ready(let snapshot) where previous.snapshot?.playback != snapshot.playback:
            logger.notice("Music playback: \(snapshot.playback.rawValue, privacy: .public)")
        case .consentRequired where previous != newState:
            logger.notice("Music Automation requires consent.")
        case .permissionRequired where previous != newState:
            logger.notice("Music Automation is denied.")
        case .closed where previous != newState:
            logger.notice("Music closed.")
        default: break
        }
    }
}
