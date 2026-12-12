import Foundation
import Observation

@MainActor
@Observable
final class MediaStore {
    private(set) var state: ProviderState
    private(set) var isSending = false
    private(set) var commandError: String?
    private(set) var actionFeedback: String?
    private(set) var startingPlayback: TrackIdentity?
    private(set) var pendingAction: (track: TrackIdentity, command: MediaCommand)?

    private let provider: any MediaProvider
    private var observation: Task<Void, Never>?
    private var startTimeout: Task<Void, Never>?
    var onTrackChange: ((TrackIdentity?) -> Void)?
    var onPlaybackChange: ((PlaybackState?) -> Void)?
    var onIdleChange: (() -> Void)?
    var onListeningEvent: ((ListeningEvent) -> Void)?

    init(provider: any MediaProvider, initial: ProviderState) {
        self.provider = provider
        state = initial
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
        guard !isSending, let identity = state.snapshot?.identity else { return }
        if let expectedTrack, identity != expectedTrack {
            actionFeedback = "The active track changed."
            return
        }
        isSending = true
        pendingAction = (identity, command)
        commandError = nil
        actionFeedback = nil
        switch command {
        case .seek, .next, .previous, .play, .pause:
            onListeningEvent?(.discontinuity)
        default:
            break
        }
        if case .play = command, state.snapshot?.playback != .playing {
            clearPlaybackStart()
            startingPlayback = identity
            startTimeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                self?.clearPlaybackStart()
            }
        } else {
            clearPlaybackStart()
        }
        defer {
            pendingAction = nil
            isSending = false
        }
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
    }
}
