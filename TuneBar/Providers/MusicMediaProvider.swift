import AppKit
import OSLog

@MainActor
final class MusicMediaProvider: MediaProvider {
    private let logger = Logger(subsystem: "local.tunebar.app", category: "Music")
    private let events: any MusicEvents
    private let stream: AsyncStream<ProviderState>
    private let continuation: AsyncStream<ProviderState>.Continuation
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var musicHint: NSObjectProtocol?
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
    private var isExpanded = false
    private var failures = 0
    private var emptyReads = 0

    init(events: any MusicEvents = NativeMusicEvents()) {
        self.events = events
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
            Task { @MainActor in self?.setProcess(MusicProcess.running) }
        }
        let terminated = workspace.addObserver(forName: NSWorkspace.didTerminateApplicationNotification,
                                                object: nil, queue: .main) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let pid = app.processIdentifier
            Task { @MainActor in
                guard let self, self.session?.process.pid == pid else { return }
                self.setProcess(nil)
                if let replacement = MusicProcess.running, replacement.pid != pid {
                    self.setProcess(replacement)
                }
            }
        }
        let wake = workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.setProcess(MusicProcess.running)
                if self.state.snapshot != nil { self.publish(.connecting) }
                self.scheduleRefresh(after: .zero)
            }
        }
        observers = [(workspace, launched), (workspace, terminated), (workspace, wake)]
        musicHint = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.Music.playerInfo"), object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.scheduleRefresh(after: .zero) }
        }
        setProcess(MusicProcess.running)
    }

    func stopMonitoring() {
        for (center, observer) in observers { center.removeObserver(observer) }
        observers.removeAll()
        if let musicHint { DistributedNotificationCenter.default().removeObserver(musicHint) }
        musicHint = nil
        setProcess(nil)
        readTask?.cancel()
        authorizationTask?.cancel()
        continuation.finish()
    }

    func setProcess(_ process: MusicProcess?) {
        guard session?.process != process else { return }
        cancelTimer()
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
            if !observers.isEmpty { setProcess(MusicProcess.running) }
            scheduleRefresh(after: .zero)
        }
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
        guard let session, let snapshot = state.snapshot, snapshot.identity == expectedTrack, !commandInFlight else {
            throw MusicEventError.trackChanged
        }
        if case .seek(let seconds) = command, !snapshot.canSeek || !seconds.isFinite {
            throw MusicEventError.unsupported
        }
        cancelTimer()
        commandInFlight = true
        commandRevision &+= 1
        var refreshed = false
        defer {
            commandInFlight = false
            scheduleRefresh(after: refreshed ? refreshInterval : .zero)
        }
        guard !Task.isCancelled else {
            throw MusicEventError.trackChanged
        }
        let seekDuration = snapshot.durationSeconds
        do {
            try await events.send(command, track: expectedTrack, session: session)
            if case .seek(let seconds) = command, let seekDuration {
                try await confirmSeek(to: min(seekDuration, max(0, seconds)), track: expectedTrack, session: session)
                refreshed = true
                return
            }
            if let (setting, matches) = confirmation(for: command) {
                for delay in [Duration.zero, .milliseconds(65), .milliseconds(110)] {
                    if delay != .zero { try await Task.sleep(for: delay) }
                    let snapshot = try await events.readAfterCommand(session)
                    guard self.session == session else { throw MusicEventError.trackChanged }
                    guard let snapshot else { continue }
                    guard snapshot.identity == expectedTrack else { throw MusicEventError.trackChanged }
                    if matches(snapshot.options) {
                        publish(.ready(snapshot))
                        refreshed = true
                        return
                    }
                }
                throw MusicEventError.settingUnconfirmed(setting)
            }
            switch command {
            case .play, .pause, .next, .previous:
                refreshed = try await confirmTransport(command, from: snapshot, session: session)
            case .selectOutput(let output):
                try await confirmOutput(output, session: session)
            default:
                break
            }
            guard self.session == session else { throw MusicEventError.trackChanged }
        } catch {
            guard self.session == session else { throw MusicEventError.trackChanged }
            if let error = error as? MusicEventError {
                switch error {
                case .processGone, .consentNeeded, .permissionDenied: accept(error)
                default: break
                }
            }
            throw error
        }
    }

    private func confirmTransport(_ command: MediaCommand, from previous: MediaSnapshot,
                                  session: MusicSession) async throws -> Bool {
        let changesTrack: Bool
        let delays: [Duration]
        switch command {
        case .next, .previous:
            changesTrack = true
            delays = [.zero, .milliseconds(65), .milliseconds(125), .milliseconds(300)]
        case .play:
            changesTrack = false
            delays = [.zero, .milliseconds(65), .milliseconds(150), .milliseconds(300), .milliseconds(650), .milliseconds(800)]
        default:
            changesTrack = false
            delays = [.zero, .milliseconds(65), .milliseconds(150), .milliseconds(300)]
        }
        var latest: MediaSnapshot?
        for delay in delays {
            if delay != .zero { try await Task.sleep(for: delay) }
            guard self.session == session else { throw MusicEventError.trackChanged }
            let sample: MediaSnapshot?
            do {
                sample = try await events.readAfterCommand(session)
            } catch MusicEventError.trackChanged {
                continue
            }
            guard self.session == session else { throw MusicEventError.trackChanged }
            guard let sample else { continue }
            latest = sample
            let confirmed: Bool
            switch command {
            case .play: confirmed = sample.playback == .playing
            case .pause: confirmed = sample.playback == .paused || sample.playback == .stopped
            default:
                let restarted = if let old = previous.positionSeconds, let new = sample.positionSeconds {
                    new < 2 && old - new > 0.75
                } else { false }
                confirmed = sample.identity != previous.identity || restarted
                    || (sample.playback == .stopped && previous.playback != .stopped)
            }
            if confirmed {
                publish(.ready(sample))
                return true
            }
        }
        if let latest { publish(.ready(latest)) }
        // A skip at the end of a queue can leave the current track unchanged.
        if changesTrack { return false }
        throw MusicEventError.playbackUnconfirmed
    }

    private func confirmOutput(_ output: MusicOutput, session: MusicSession) async throws {
        for delay in [Duration.zero, .milliseconds(65), .milliseconds(180), .milliseconds(400), .milliseconds(650)] {
            if delay != .zero { try await Task.sleep(for: delay) }
            guard self.session == session else { throw MusicEventError.trackChanged }
            let choices = try await events.outputs(session)
            guard self.session == session else { throw MusicEventError.trackChanged }
            if choices.contains(where: { $0.id == output.id && $0.name == output.name && $0.selected }) { return }
        }
        throw MusicEventError.outputUnconfirmed
    }

    private func confirmSeek(to target: Double, track: TrackIdentity, session: MusicSession) async throws {
        let acceptedAt = ContinuousClock.now
        var latest: MediaSnapshot?
        for delay in [Duration.zero, .milliseconds(100), .milliseconds(270), .milliseconds(500)] {
            if delay != .zero { try await Task.sleep(for: delay) }
            guard self.session == session else { throw MusicEventError.trackChanged }
            let snapshot = try await events.readAfterCommand(session)
            guard self.session == session else { throw MusicEventError.trackChanged }
            guard let snapshot else { continue }
            guard snapshot.identity == track else {
                publish(.ready(snapshot))
                throw MusicEventError.trackChanged
            }
            latest = snapshot
            guard let position = snapshot.positionSeconds else { continue }
            let age = acceptedAt.duration(to: snapshot.sampledAt).components
            let elapsed = snapshot.playback == .playing ? max(0, Double(age.seconds) + Double(age.attoseconds) / 1e18) : 0
            let projected = min(snapshot.durationSeconds ?? .infinity, target + elapsed)
            if abs(position - projected) <= 1.25 {
                publish(.ready(snapshot))
                return
            }
        }
        if let latest { publish(.ready(latest)) }
        throw MusicEventError.seekUnconfirmed
    }

    private func confirmation(for command: MediaCommand) -> (String, (MusicOptions) -> Bool)? {
        switch command {
        case .setFavorite(let value): ("Favorite", { $0.favorite == value })
        case .setShuffle(let value): ("Shuffle", { $0.shuffle == value })
        case .setRepeat(let mode): ("Loop", { $0.repeatMode == mode })
        default: nil
        }
    }

    private func scheduleRefresh(after delay: Duration) {
        guard session != nil, state != .permissionRequired, state != .consentRequired else { return }
        guard readTask == nil, authorizationTask == nil, !commandInFlight else {
            refreshPending = true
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
        let revision = commandRevision
        readTask = Task { [weak self, events] in
            let result: Result<MediaSnapshot?, any Error>
            do {
                result = .success(try await events.read(session))
            } catch {
                result = .failure(error)
            }
            guard let self else { return }
            self.readTask = nil
            let pending = self.refreshPending
            self.refreshPending = false
            guard self.session == session, self.commandRevision == revision else {
                self.scheduleRefresh(after: .zero)
                return
            }
            var retrySoon = false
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
                    }
                    self.publish(snapshot.map(ProviderState.ready) ?? .noTrack)
                }
            case .failure(let error):
                self.emptyReads = 0
                self.accept(error)
                retrySoon = (error as? MusicEventError) == .trackChanged && self.failures < 3
            }
            let delay = retrySoon || (pending && self.failures == 0) ? .milliseconds(65) : self.refreshInterval
            if !self.commandInFlight { self.scheduleRefresh(after: delay) }
        }
    }

    private var refreshInterval: Duration {
        if failures == 1 && state.snapshot != nil { return .milliseconds(65) }
        if failures > 0 { return .seconds(3 * (1 << min(failures - 1, 3))) }
        if isExpanded { return .milliseconds(450) }
        return state.snapshot?.playback == .playing ? .seconds(3) : .seconds(5)
    }

    private func accept(_ error: any Error) {
        switch error as? MusicEventError {
        case .processGone where session?.process.isRunning() != true:
            let running = MusicProcess.running
            setProcess(running?.isRunning() == true ? running : nil)
        case .consentNeeded:
            publish(.consentRequired)
        case .permissionDenied:
            publish(.permissionRequired)
        case .trackChanged:
            // Skip an inconsistent sample without replacing the visible card during a track change.
            failures = min(failures + 1, 4)
            if failures >= 3 { publish(.unavailable("Music is changing tracks.")) }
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
