import Foundation
import Observation

@MainActor @Observable
final class ListenBrainzModel {
    private(set) var status = ListenBrainzStatus()
    let service: ListenBrainzService
    private let events: AsyncStream<ListeningEvent>.Continuation
    private var listener: Task<Void, Never>?
    private var observer: Task<Void, Never>?

    init(service: ListenBrainzService = ListenBrainzService()) {
        self.service = service
        let (stream, continuation) = AsyncStream.makeStream(of: ListeningEvent.self)
        events = continuation
        listener = Task {
            await service.restoreIfEnabled()
            for await event in stream { await service.receive(event) }
        }
        observer = Task { [weak self] in
            for await status in service.updates {
                guard let self else { return }
                self.status = status
            }
        }
    }

    func receive(_ event: ListeningEvent) {
        events.yield(event)
    }

    isolated deinit {
        events.finish()
        listener?.cancel()
        observer?.cancel()
    }
}
