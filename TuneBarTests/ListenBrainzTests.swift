import Foundation
import os
import Testing
@testable import TuneBar

struct ListenBrainzTests {
    private static let token = "11111111-2222-3333-4444-555555555555"
    private static let creds = ListenBrainzCredentials(username: "ExampleUser", token: token)

    @Test
    func validateTokenSanitizesAndParsesRepliesAndErrors() async throws {
        let http = MockListenBrainzHTTP(replies: [
            .response(#"{"code":200,"message":"Token valid.","valid":true,"user_name":" ExampleUser "}"#),
            .response(#"{"code":200,"message":"Token invalid.","valid":false}"#),
            .response("", 401),
            .response("", 429, ["X-RateLimit-Reset-In": "42", "Retry-After": "10"])
        ])
        let client = ListenBrainzClient(transport: http.send, clientVersion: "0.1")

        await #expect(throws: ListenBrainzError.rejected("Enter a valid ListenBrainz user token.")) {
            try await client.validateToken("   \n ")
        }
        await #expect(throws: ListenBrainzError.rejected("Enter a valid ListenBrainz user token.")) {
            try await client.validateToken("bad token with spaces")
        }
        #expect(await http.requests.isEmpty)

        let username = try await client.validateToken("  \(Self.token)\n ")
        #expect(username == "ExampleUser")
        let req = try #require(await http.requests.first)
        #expect(req.url?.absoluteString == "https://api.listenbrainz.org/1/validate-token")
        #expect(req.httpMethod == "GET")
        #expect(req.value(forHTTPHeaderField: "Authorization") == "Token \(Self.token)")

        await #expect(throws: ListenBrainzError.tokenInvalid) {
            try await client.validateToken(Self.token)
        }
        await #expect(throws: ListenBrainzError.tokenInvalid) {
            try await client.validateToken(Self.token)
        }
        do {
            _ = try await client.validateToken(Self.token)
            Issue.record("Expected HTTP 429 to report retry date")
        } catch let ListenBrainzError.retry(date) {
            #expect((date?.timeIntervalSinceNow ?? 0) > 35)
        }
    }

    @Test
    func clientSubmitsJsonPayloadsAndHandlesServerResponses() async throws {
        let http = MockListenBrainzHTTP(replies: [
            .response(#"{"status":"ok"}"#, 200, ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset-In": "15"]),
            .response(#"{"status":"ok"}"#),
            .response(#"{"unexpected":true}"#),
            .response(#"{"code":400,"error":"Invalid timestamp"}"#, 400),
            .response("", 401),
            .failure(.cannotFindHost),
            .failure(.timedOut)
        ])
        let client = ListenBrainzClient(transport: http.send, clientVersion: "0.2")
        let play = try samplePlay()

        let reset = try await client.nowPlaying(play.track, token: Self.token)
        #expect((reset?.timeIntervalSinceNow ?? 0) > 10)
        try await client.submitListen(play, token: Self.token)

        let requests = await http.requests
        #expect(requests.count == 2)
        let nowPlayingReq = requests[0]
        #expect(nowPlayingReq.url?.absoluteString == "https://api.listenbrainz.org/1/submit-listens")
        #expect(nowPlayingReq.httpMethod == "POST")
        #expect(nowPlayingReq.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(nowPlayingReq.value(forHTTPHeaderField: "Authorization") == "Token \(Self.token)")

        let npJson = try #require(nowPlayingReq.httpBody.flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        #expect(npJson["listen_type"] as? String == "playing_now")
        let npPayload = try #require((npJson["payload"] as? [[String: Any]])?.first)
        #expect(npPayload["listened_at"] == nil)

        let singleJson = try #require(requests[1].httpBody.flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        #expect(singleJson["listen_type"] as? String == "single")
        let singlePayload = try #require((singleJson["payload"] as? [[String: Any]])?.first)
        #expect(singlePayload["listened_at"] as? Int == 1_700_000_000)
        let meta = try #require(singlePayload["track_metadata"] as? [String: Any])
        #expect(meta["artist_name"] as? String == "Artist")
        #expect(meta["track_name"] as? String == "Song")
        #expect(meta["release_name"] as? String == "Album")
        let info = try #require(meta["additional_info"] as? [String: Any])
        #expect(info["duration_ms"] as? Int == 60_000)
        #expect(info["submission_client"] as? String == "TuneBar")
        #expect(info["submission_client_version"] as? String == "0.2")

        await #expect(throws: ListenBrainzError.uncertain) {
            try await client.submitListen(play, token: Self.token)
        }
        await #expect(throws: ListenBrainzError.rejected("Invalid timestamp")) {
            try await client.submitListen(play, token: Self.token)
        }
        await #expect(throws: ListenBrainzError.tokenRevoked) {
            try await client.submitListen(play, token: Self.token)
        }
        await #expect(throws: ListenBrainzError.retry(nil)) {
            try await client.submitListen(play, token: Self.token)
        }
        await #expect(throws: ListenBrainzError.uncertain) {
            try await client.submitListen(play, token: Self.token)
        }
    }

    @Test
    func connectValidatesStoresTokenAndSupportsCancellation() async throws {
        let fixture = try ServiceFixture(replies: [
            .held,
            .response(#"{"code":200,"message":"Token valid.","valid":true,"user_name":"ExampleUser"}"#)
        ])
        defer { fixture.cleanUp() }

        let canceledTask = Task { await fixture.service.connect(token: Self.token) }
        await fixture.http.waitForHold()
        await fixture.service.cancelConnect()
        await fixture.http.release(.response(#"{"code":200,"valid":true,"user_name":"LateUser"}"#))
        #expect(await canceledTask.value == false)
        #expect(fixture.credentials.withLock { $0 } == nil)

        #expect(await fixture.service.connect(token: "  \(Self.token)  "))
        await fixture.waitForStatus { $0.account == "ExampleUser" && !$0.enabled && $0.configured }
        #expect(fixture.credentials.withLock { $0 } == Self.creds)
    }

    @Test
    func optInSendsOneNowPlayingAndOneQualifiedListen() async throws {
        let fixture = try ServiceFixture(
            replies: [.response(#"{"status":"ok"}"#), .response(#"{"status":"ok"}"#)],
            connected: true
        )
        defer { fixture.cleanUp() }

        await fixture.service.load()
        await fixture.service.receive(.snapshot(.ready(snapshot(at: fixture.clock.origin, position: 0, duration: 60))))
        #expect(await fixture.http.requests.isEmpty)

        await fixture.service.setEnabled(true)
        for seconds in stride(from: 0, through: 36, by: 3) {
            fixture.clock.set(seconds)
            await fixture.service.receive(.snapshot(.ready(snapshot(at: fixture.clock.origin + .seconds(seconds),
                                                                   position: Double(seconds), duration: 60))))
            if seconds == 0 { await fixture.http.waitForRequests(1) }
        }
        await fixture.waitForStatus { $0.lastSubmission != nil && $0.pending == 0 }
        #expect(await fixture.http.requests.count == 2)

        await fixture.service.setEnabled(false)
        await fixture.service.receive(.snapshot(.ready(snapshot(at: fixture.clock.origin + .seconds(36), position: 0,
                                                               duration: 60, identity: "another"))))
        #expect(await fixture.http.requests.count == 2)
    }

    @Test
    func pendingQueueSurvivesRestartAndIsolatesAccounts() async throws {
        let fixture = try ServiceFixture(replies: [.response(#"{"status":"ok"}"#)], connected: true)
        defer { fixture.cleanUp() }
        var disk = ScrobbleOutbox(file: fixture.file)
        let active = try samplePlay()
        let foreign = try samplePlay()
        try disk.enqueue(active, account: "exampleuser")
        try disk.enqueue(active, account: "exampleuser")
        try disk.enqueue(foreign, account: "another-user")

        await fixture.service.load()
        #expect(await fixture.http.requests.isEmpty)
        await fixture.service.setEnabled(true)
        await fixture.waitForStatus { $0.lastSubmission != nil && $0.pending == 0 }
        try disk.load()
        #expect(disk.entries.map(\.play) == [foreign])
        #expect(await fixture.http.requests.count == 1)
    }

    @Test
    func competingCopyCannotModifySharedListenBrainzState() async throws {
        let fixture = try ServiceFixture(replies: [], connected: true)
        defer { fixture.cleanUp() }
        var disk = ScrobbleOutbox(file: fixture.file)
        let play = try samplePlay()
        try disk.enqueue(play, account: "exampleuser")
        try disk.update(ScrobbleOutbox.Entry(play: play, account: "exampleuser", uncertain: true))
        await fixture.service.load()
        await fixture.service.setEnabled(true)

        let other = fixture.makeService()
        await other.restoreIfEnabled()
        var statuses = other.updates.makeAsyncIterator()
        let blocked = await statuses.next()
        #expect(blocked?.notice?.contains("another running copy") == true)
        #expect(blocked?.lockedByOtherInstance == true)
        #expect(blocked?.enabled == false)

        await fixture.service.setEnabled(false, keepPending: true)
        fixture.clock.set(5)
        await other.receive(.snapshot(.ready(snapshot(at: fixture.clock.monotonic, position: 5, duration: 60))))
        await other.clearPending()
        await other.setNowPlaying(false)
        try disk.load()
        #expect(disk.entries.map(\.play) == [play])
        #expect(fixture.credentials.withLock { $0 } != nil)
        #expect(UserDefaults(suiteName: fixture.suite)?.object(forKey: "listenBrainzSendNowPlaying") == nil)
        #expect(await fixture.http.requests.isEmpty)
    }

    @Test
    func rateLimitAndUncertainDeliveryRequireWaitOrExplicitRetry() async throws {
        let fixture = try ServiceFixture(replies: [
            .response("", 429, ["X-RateLimit-Reset-In": "180"]),
            .failure(.timedOut),
            .response(#"{"status":"ok"}"#)
        ], connected: true)
        defer { fixture.cleanUp() }
        var disk = ScrobbleOutbox(file: fixture.file)
        try disk.enqueue(samplePlay(), account: "exampleuser")
        await fixture.service.load()
        await fixture.service.setEnabled(true)
        await fixture.waitForStatus { $0.notice?.contains("temporarily unavailable") == true }
        try disk.load()
        let pending = try #require(disk.entries.first)
        #expect(pending.attempts == 1 && !pending.uncertain)
        #expect(pending.eligibleAt.timeIntervalSinceNow > 170)

        await fixture.service.retryPending()
        #expect(await fixture.http.requests.count == 1)

        fixture.clock.advanceWall(to: pending.eligibleAt.addingTimeInterval(1))
        await fixture.service.retryPending()
        await fixture.waitForStatus { $0.uncertain == 1 }
        await fixture.service.retryPending()
        #expect(await fixture.http.requests.count == 2)

        await fixture.service.retryUncertain()
        await fixture.waitForStatus { $0.pending == 0 && $0.lastSubmission != nil }
        #expect(await fixture.http.requests.count == 3)
    }

    @Test
    func revokedTokenStopsSharingAndRetainsPendingForReconnect() async throws {
        let fixture = try ServiceFixture(replies: [
            .response("", 401),
            .response(#"{"code":200,"valid":true,"user_name":"ExampleUser"}"#),
            .response(#"{"status":"ok"}"#)
        ], connected: true)
        defer { fixture.cleanUp() }
        var disk = ScrobbleOutbox(file: fixture.file)
        let play = try samplePlay()
        try disk.enqueue(play, account: "exampleuser")

        await fixture.service.load()
        await fixture.service.setEnabled(true)
        await fixture.waitForStatus { !$0.enabled && $0.account == nil && $0.notice?.contains("Reconnect") == true }
        try disk.load()
        #expect(disk.entries.first?.uncertain == false)
        #expect(fixture.credentials.withLock { $0 } == nil)

        #expect(await fixture.service.connect(token: "99999999-8888-7777-6666-555555555555"))
        await fixture.service.setEnabled(true)
        await fixture.waitForStatus { $0.pending == 0 && $0.lastSubmission != nil }
        #expect(await fixture.http.requests.count == 3)
    }

    @Test
    func disconnectDuringSendClearsOnlyThatAccountsQueue() async throws {
        let fixture = try ServiceFixture(replies: [.held], connected: true)
        defer { fixture.cleanUp() }
        var disk = ScrobbleOutbox(file: fixture.file)
        try disk.enqueue(samplePlay(), account: "exampleuser")
        let foreign = try samplePlay()
        try disk.enqueue(foreign, account: "different")

        await fixture.service.load()
        await fixture.service.setEnabled(true)
        await fixture.http.waitForHold()
        await fixture.service.disconnect()
        await fixture.http.release(.response(#"{"status":"ok"}"#))
        await fixture.waitForStatus { !$0.enabled && $0.account == nil }
        try disk.load()
        #expect(disk.entries.map(\.play) == [foreign])
        #expect(fixture.credentials.withLock { $0 } == nil)
    }

    private func samplePlay() throws -> Scrobble {
        let track = try #require(ScrobbleTrack(snapshot(at: .now, position: 0, duration: 60)))
        return Scrobble(id: UUID(), track: track, timestamp: 1_700_000_000)
    }

    private func snapshot(at time: ContinuousClock.Instant, position: Double, duration: Double?,
                          state: PlaybackState = .playing, artist: String? = "Artist", identity: String = "track") -> MediaSnapshot {
        MediaSnapshot(identity: TrackIdentity(sessionGeneration: 1, itemKey: identity), title: "Song",
                      artist: artist, album: "Album", durationSeconds: duration, positionSeconds: position,
                      sampledAt: time, playback: state, capabilities: MediaCapabilities(
                        canPlay: true, canPause: true, canNext: true, canPrevious: true, canSeek: true))
    }

    private struct ServiceFixture {
        let clock = TestListenBrainzClock()
        let file: URL
        let suite = "TuneBar.ListenBrainzTests.\(UUID())"
        let http: MockListenBrainzHTTP
        let credentials: OSAllocatedUnfairLock<ListenBrainzCredentials?>
        let service: ListenBrainzService

        init(replies: [MockListenBrainzHTTP.Reply], connected: Bool = false) throws {
            let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            file = folder.appending(path: "outbox.json")
            let store = OSAllocatedUnfairLock(initialState: connected ? creds : nil)
            credentials = store
            let http = MockListenBrainzHTTP(replies: replies)
            self.http = http
            let clock = clock
            service = ListenBrainzService(
                client: ListenBrainzClient(transport: http.send, clientVersion: "0.1"),
                keychain: ListenBrainzKeychain(load: { store.withLock { $0 } },
                                               save: { saved in store.withLock { $0 = saved } }),
                file: file, defaultsSuite: suite, monotonic: { clock.monotonic },
                wall: { clock.wall }, jitter: { 1 }, minimumRequestSpacing: 0
            )
        }

        func waitForStatus(_ predicate: (ListenBrainzStatus) -> Bool) async {
            for await status in service.updates {
                if predicate(status) { return }
            }
        }

        func makeService() -> ListenBrainzService {
            ListenBrainzService(
                client: ListenBrainzClient(transport: http.send, clientVersion: "0.1"),
                keychain: ListenBrainzKeychain(load: { credentials.withLock { $0 } },
                                               save: { saved in credentials.withLock { $0 = saved } }),
                file: file, defaultsSuite: suite, monotonic: { clock.monotonic },
                wall: { clock.wall }, jitter: { 1 }, minimumRequestSpacing: 0
            )
        }

        func cleanUp() {
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }
    }
}

private final class TestListenBrainzClock: Sendable {
    let origin = ContinuousClock.now
    let wallOrigin = Date(timeIntervalSince1970: 1_700_000_000)
    private let time = OSAllocatedUnfairLock(initialState: (seconds: 0, wallOverride: Optional<Date>.none))
    var monotonic: ContinuousClock.Instant { origin + .seconds(time.withLock { $0.seconds }) }
    var wall: Date { time.withLock { $0.wallOverride ?? wallOrigin.addingTimeInterval(Double($0.seconds)) } }

    func set(_ seconds: Int) { time.withLock { $0.seconds = seconds } }
    func advanceWall(to date: Date) { time.withLock { $0.wallOverride = date } }
}

private actor MockListenBrainzHTTP {
    enum Reply: Sendable {
        case response(String, Int = 200, [String: String] = [:])
        case failure(URLError.Code)
        case held
    }

    private var replies: [Reply]
    private var held: CheckedContinuation<Reply, Never>?
    private(set) var requests = [URLRequest]()

    init(replies: [Reply]) { self.replies = replies }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        guard !replies.isEmpty else {
            Issue.record("Unexpected ListenBrainz request")
            throw URLError(.badServerResponse)
        }
        var reply = replies.removeFirst()
        if case .held = reply { reply = await withCheckedContinuation { held = $0 } }
        switch reply {
        case .response(let body, let status, let headers):
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status,
                                                  httpVersion: "HTTP/1.1", headerFields: headers)!)
        case .failure(let code): throw URLError(code)
        case .held: throw URLError(.badServerResponse)
        }
    }

    func waitForHold() async {
        while held == nil, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
    }

    func waitForRequests(_ count: Int) async {
        while requests.count < count, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
    }

    func release(_ reply: Reply) {
        held?.resume(returning: reply)
        held = nil
    }
}
