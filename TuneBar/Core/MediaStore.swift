import Foundation
import Observation

@MainActor
@Observable
final class MediaStore {
    private(set) var state: ProviderState
    private(set) var isSending = false
    private(set) var commandError: String?
    private(set) var actionFeedback: String?

    private let provider: any MediaProvider
    private var observation: Task<Void, Never>?
    var onTrackChange: ((TrackIdentity?) -> Void)?
    var onPlaybackChange: ((PlaybackState?) -> Void)?

    init(provider: any MediaProvider, initial: ProviderState) {
        self.provider = provider
        state = initial
        observation = Task { [weak self, provider] in
            for await state in await provider.updates() {
                guard let self else { return }
                let previousTrack = self.state.snapshot?.identity
                let previousPlayback = self.state.snapshot?.playback
                if self.state != state { self.commandError = nil }
                self.state = state
                let track = state.snapshot?.identity
                if track != previousTrack { self.onTrackChange?(track) }
                let playback = state.snapshot?.playback
                if playback != previousPlayback { self.onPlaybackChange?(playback) }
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
        commandError = nil
        actionFeedback = nil
        defer { isSending = false }
        do {
            try await provider.send(command, expectedTrack: identity)
            if case .selectOutput(let output) = command {
                actionFeedback = "Music output: \(output.name)"
            }
        } catch {
            commandError = error.localizedDescription
            if expectedTrack != nil { actionFeedback = error.localizedDescription }
        }
    }

    func clearActionFeedback() { actionFeedback = nil }

    func stopObserving() {
        observation?.cancel()
        observation = nil
    }
}
