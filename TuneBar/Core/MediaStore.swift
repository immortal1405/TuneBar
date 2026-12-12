import Foundation
import Observation

@MainActor
@Observable
final class MediaStore {
    private struct QueuedAction {
        let command: MediaCommand
        let track: TrackIdentity
        let followsTrackChanges: Bool
        let completion: CheckedContinuation<Void, Never>
    }

    private(set) var state: ProviderState
    private(set) var isSending = false
    private(set) var commandError: String?
    private(set) var actionFeedback: String?
    private(set) var startingPlayback: TrackIdentity?
    private(set) var waitingForPositionSince: ContinuousClock.Instant?
    private(set) var pendingAction: (track: TrackIdentity, command: MediaCommand)?

    private let provider: any MediaProvider
    private var observation: Task<Void, Never>?
    private var startTimeout: Task<Void, Never>?
    @ObservationIgnored private var actions: [QueuedAction] = []
    var onTrackChange: ((TrackIdentity?) -> Void)?
    var onSnapshot: ((MediaSnapshot) -> Void)?
    var onPlaybackChange: ((PlaybackState?) -> Void)?
    var onIdleChange: (() -> Void)?
    var onListeningEvent: ((ListeningEvent) -> Void)?

    init(provider: any MediaProvider, initial: ProviderState) {
        self.provider = provider
        state = initial
        if let snapshot = initial.snapshot, TimelineAnchor(snapshot: snapshot).isPlayingAtZero {
            waitingForPositionSince = snapshot.sampledAt
        }
        observation = Task { [weak self, provider] in
            for await state in await provider.updates() {
                guard let self else { return }
                let previousTrack = self.state.snapshot?.identity
                let previousPlayback = self.state.snapshot?.playback
                let wasIdle = self.state.isIdle
                if self.state != state { self.commandError = nil }
                self.state = state
                self.onListeningEvent?(.snapshot(state))
                let track = state.snapshot?.identity
                if track != previousTrack { self.onTrackChange?(track) }
                if let snapshot = state.snapshot, TimelineAnchor(snapshot: snapshot).isPlayingAtZero {
                    if track != previousTrack || self.waitingForPositionSince == nil {
                        self.waitingForPositionSince = snapshot.sampledAt
                    }
                } else {
                    self.waitingForPositionSince = nil
                }
                if let snapshot = state.snapshot { self.onSnapshot?(snapshot) }
                let playback = state.snapshot?.playback
                if self.startingPlayback != nil && (self.startingPlayback != track || playback == .playing) {
                    self.clearPlaybackStart()
                }
                if playback != previousPlayback { self.onPlaybackChange?(playback) }
                if wasIdle != state.isIdle { self.onIdleChange?() }
            }
        }
    }

    func send(_ command: MediaCommand, expectedTrack: TrackIdentity? = nil) async {
        guard let track = expectedTrack ?? state.snapshot?.identity, observation != nil else { return }
        await withCheckedContinuation { completion in
            actions.append(QueuedAction(command: command, track: track,
                                        followsTrackChanges: expectedTrack == nil && command.followsTrackChanges,
                                        completion: completion))
            guard !isSending else { return }
            isSending = true
            Task { await drainActions() }
        }
    }

    private func drainActions() async {
        while !actions.isEmpty {
            let action = actions.removeFirst()
            await perform(action)
            action.completion.resume()
        }
        isSending = false
    }

    private func perform(_ action: QueuedAction) async {
        let snapshot = await provider.currentSnapshot()
        guard observation != nil, let snapshot,
              action.track == snapshot.identity || (action.followsTrackChanges
                && action.track.sessionGeneration == snapshot.identity.sessionGeneration) else {
            actionFeedback = "The active track changed."
            return
        }
        let identity = snapshot.identity
        let command = action.command
        pendingAction = (identity, command)
        commandError = nil
        actionFeedback = nil
        switch command {
        case .seek, .next, .previous, .play, .pause:
            onListeningEvent?(.discontinuity)
        default:
            break
        }
        if case .play = command, snapshot.playback != .playing {
            clearPlaybackStart()
            startingPlayback = identity
            startTimeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                self?.clearPlaybackStart()
            }
        } else {
            clearPlaybackStart()
        }
        defer { pendingAction = nil }
        do {
            try await provider.send(command, expectedTrack: identity)
            if case .selectOutput(let output) = command {
                actionFeedback = "Music output: \(output.name)"
            }
        } catch {
            clearPlaybackStart()
            commandError = error.localizedDescription
            actionFeedback = error.localizedDescription
        }
    }

    func clearActionFeedback() { actionFeedback = nil }

    private func clearPlaybackStart() {
        startTimeout?.cancel()
        startTimeout = nil
        startingPlayback = nil
    }

    func stopObserving() {
        clearPlaybackStart()
        observation?.cancel()
        observation = nil
        for action in actions { action.completion.resume() }
        actions.removeAll()
    }
}
