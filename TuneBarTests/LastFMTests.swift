import Foundation
import os
import Testing
@testable import TuneBar

struct LastFMTests {
    private static let keys = LastFMKeys(key: String(repeating: "a", count: 32), secret: String(repeating: "b", count: 32))
    private static let session = LastFMSession(name: "ExampleUser", key: "synthetic-session")
    private static let accepted = #"{"scrobbles":{"@attr":{"accepted":"1","ignored":"0"},"scrobble":{"ignoredMessage":{"code":"0"}}}}"#
    private static let nowPlaying = #"{"nowplaying":{"ignoredMessage":{"code":"0"}}}"#

    @Test
    func signatureUsesRawUnicodeAndFormEncodingFollowsSigning() {
        let fields = ["api_key": "demo", "method": "track.scrobble", "track": "Björk & +音",
                      "format": "json", "callback": "ignored", "api_sig": "ignored"]
        #expect(LastFMClient.signature(fields, secret: "secret") == "b0fee79f9fc02daddbf4615ad14ddb4b")
        #expect(LastFMClient.formEncode(["track": "Björk & +音"]) == "track=Bj%C3%B6rk%20%26%20%2B%E9%9F%B3")
    }

    @Test
    func clientHandlesPostAcknowledgementsAndRetryAfter() async throws {
        let http = MockLastFMHTTP(replies: [
            .response(Self.accepted),
            .response(#"{"scrobbles":{"@attr":{"accepted":"0","ignored":"1"},"scrobble":{"ignoredMessage":{"code":"3"}}}}"#),
            .response(#"{"scrobbles":{"@attr":{"accepted":0},"scrobble":{"ignoredMessage":{"code":0}}}}"#),
            .response("", 429, ["Retry-After": "180"]),
            .response(#"{"error":9}"#),
            .failure(.cannotFindHost), .failure(.timedOut)
        ])
        let client = LastFMClient(transport: http.send)
        let play = try samplePlay()
        try await client.scrobble(play, keys: Self.keys, session: Self.session)
        let request = try #require(await http.requests.first)
        #expect(request.url?.absoluteString == "https://ws.audioscrobbler.com/2.0/")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")
        let body = try #require(request.httpBody.flatMap { String(data: $0, encoding: .utf8) })
        #expect(body.contains("method=track.scrobble") && body.contains("timestamp=1700000000"))
        #expect(body.contains("album=Album") && body.contains("duration=60") && !body.contains("chosenByUser"))

        await #expect(throws: LastFMError.rejected("Last.fm rejected a listening timestamp that was too old.")) {
            try await client.scrobble(play, keys: Self.keys, session: Self.session)
        }
        await #expect(throws: LastFMError.uncertain) {
            try await client.scrobble(play, keys: Self.keys, session: Self.session)
        }
        do {
            try await client.scrobble(play, keys: Self.keys, session: Self.session)
            Issue.record("Expected HTTP 429 to delay the next submission")
        } catch let LastFMError.retry(date) {
            #expect((date?.timeIntervalSinceNow ?? 0) > 170)
        }
        await #expect(throws: LastFMError.sessionRevoked) {
            try await client.scrobble(play, keys: Self.keys, session: Self.session)
        }
        await #expect(throws: LastFMError.retry(nil)) {
            try await client.scrobble(play, keys: Self.keys, session: Self.session)
        }
        await #expect(throws: LastFMError.uncertain) {
            try await client.scrobble(play, keys: Self.keys, session: Self.session)
        }
    }

    @Test
    func trackerCountsOnlyVerifiedListeningFollowingStartupAndSeeks() throws {
        let clock = TestLastFMClock()
        var tracker = ListeningTracker()
        func feed(_ second: Int, _ position: Double, state: PlaybackState = .playing) -> (Scrobble?, Scrobble?) {
            let time = clock.origin + .seconds(second)
            return tracker.receive(snapshot(at: time, position: position, duration: 60, state: state),
                                   now: time, wall: clock.wallOrigin.addingTimeInterval(Double(second)))
        }
        let first = try #require(feed(0, 10).0)
        #expect(first.timestamp == 1_700_000_000)
        #expect(feed(5, 15).1 == nil)
        #expect(feed(10, 45).1 == nil) // Forward seek.
        #expect(feed(12, 12).1 == nil) // A backward seek isn't another occurrence.
        #expect(feed(17, 17, state: .paused).1 == nil)
        #expect(feed(22, 17).1 == nil)
        #expect(feed(27, 22).1 == nil)
        tracker.interrupt() // Sleep or an explicit seek.
        #expect(feed(33, 28).1 == nil)
        #expect(feed(38, 33).1 == nil)
        #expect(feed(46, 41).1 == nil) // Too long to count.
        #expect(feed(51, 46).1 == nil)
        #expect(feed(56, 51).1 == nil)
        let qualified = try #require(feed(61, 56).1)
        #expect(qualified == first)
        tracker.markQueued(qualified.id)
        #expect(feed(62, 57).1 == nil)
        let repeatPlay = try #require(feed(67, 2).0)
        #expect(repeatPlay.id != first.id)
        #expect(feed(72, 7).1 == nil)
    }

    @Test
    func minimumDurationCapAndStaleSnapshots() {
        let clock = TestLastFMClock()
        var tracker = ListeningTracker()
        func feed(_ time: Int, _ duration: Double?, artist: String? = "Artist") -> (Scrobble?, Scrobble?) {
            let now = clock.origin + .seconds(time)
            return tracker.receive(snapshot(at: now, position: Double(time), duration: duration, artist: artist),
                                   now: now, wall: clock.wallOrigin.addingTimeInterval(Double(time)))
        }
        #expect(feed(0, 30).0 == nil)
        #expect(feed(0, nil).0 == nil)
        #expect(feed(0, 600, artist: nil).0 == nil)
        #expect(feed(0, 600).0 != nil)
        for second in stride(from: 6, through: 234, by: 6) {
            #expect(feed(second, 600).1 == nil)
        }
        let stale = snapshot(at: clock.origin + .seconds(240), position: 240, duration: 600)
        #expect(tracker.receive(stale, now: clock.origin + .seconds(247), wall: clock.wallOrigin).eligible == nil)
        #expect(feed(240, 600).1 == nil)
        #expect(feed(246, 600).1 != nil)
    }

    @Test
    func replayingTheSameTrackAfterAStopCreatesAnotherScrobble() throws {
        let clock = TestLastFMClock()
        var tracker = ListeningTracker()
        func feed(_ seconds: Int, _ position: Double, _ state: PlaybackState = .playing)
            -> (nowPlaying: Scrobble?, eligible: Scrobble?) {
            clock.set(seconds)
            return tracker.receive(snapshot(at: clock.monotonic, position: position, duration: 60, state: state),
                                   now: clock.monotonic, wall: clock.wall)
        }
        let first = try #require(feed(0, 0).nowPlaying)
        for second in stride(from: 5, through: 25, by: 5) { _ = feed(second, Double(second)) }
        #expect(feed(30, 30).eligible == first)
        tracker.markQueued(first.id)
        #expect(feed(31, 0, .stopped).nowPlaying == nil)
        let replay = try #require(feed(32, 0).nowPlaying)
        #expect(replay.id != first.id && replay.timestamp != first.timestamp)
        for second in stride(from: 5, through: 25, by: 5) { _ = feed(32 + second, Double(second)) }
        #expect(feed(62, 30).eligible == replay)
    }

    @Test
    func desktopConnectIsExplicitAndPendingAuthorizationExpires() async throws {
        let fixture = try ServiceFixture(replies: [
            .response(#"{"token":"first-token"}"#), .response(#"{"error":14}"#),
            .response(#"{"token":"second-token"}"#),
            .response(#"{"session":{"name":"FixtureAccount","key":"fixture-session"}}"#)
        ])
        defer { fixture.cleanUp() }
        let service = fixture.service
        await service.restoreIfEnabled()
        #expect(await fixture.http.requests.isEmpty)
        #expect(await service.saveKeys(Self.keys))
        let url = try #require(await service.connect())
        #expect(url.host == "www.last.fm")
        #expect(url.query?.contains("token=first-token") == true)
        await service.finishConnect()
        await fixture.waitForStatus { $0.waitingForApproval && $0.notice?.contains("Approve") == true }
        fixture.clock.set(3_601)
        await service.finishConnect()
        #expect(await fixture.http.requests.count == 2)
        await service.cancelAuthorization()
        #expect(await service.connect() != nil)
        await service.finishConnect()
        await fixture.waitForStatus { $0.account == "FixtureAccount" && !$0.enabled }
        #expect(fixture.credentials.withLock { $0?.session?.key } == "fixture-session")
        #expect(await fixture.http.requests.count == 4)
    }

    @Test
    func canceledBrowserAuthorizationDoesNotStoreLateSession() async throws {
        let fixture = try ServiceFixture(replies: [.response(#"{"token":"token"}"#), .held])
        defer { fixture.cleanUp() }
        #expect(await fixture.service.saveKeys(Self.keys))
        #expect(await fixture.service.connect() != nil)
        let completing = Task { await fixture.service.finishConnect() }
        await fixture.http.waitForHold()
        await fixture.service.cancelAuthorization()
        await fixture.http.release(.response(#"{"session":{"name":"FixtureAccount","key":"fixture-session"}}"#))
        await completing.value
        #expect(fixture.credentials.withLock { $0?.session } == nil)
    }

    @Test
    func optInSendsOneNowPlayingAndOneQualifiedScrobble() async throws {
        let fixture = try ServiceFixture(replies: [.response(Self.nowPlaying), .response(Self.accepted)], connected: true)
        defer { fixture.cleanUp() }
        let service = fixture.service
        await service.load()
        await service.receive(.snapshot(.ready(snapshot(at: fixture.clock.origin, position: 0, duration: 60))))
        #expect(await fixture.http.requests.isEmpty)
        await service.setEnabled(true)
        for seconds in stride(from: 0, through: 36, by: 3) {
            fixture.clock.set(seconds)
            await service.receive(.snapshot(.ready(snapshot(at: fixture.clock.origin + .seconds(seconds),
                                                           position: Double(seconds), duration: 60))))
            if seconds == 0 { await fixture.http.waitForRequests(1) }
        }
        await fixture.waitForStatus { $0.lastSubmission != nil && $0.pending == 0 }
        #expect(await fixture.http.requests.count == 2)
        await service.setEnabled(false)
        await service.receive(.snapshot(.ready(snapshot(at: fixture.clock.origin + .seconds(36), position: 0, duration: 60,
                                                       identity: "another"))))
        #expect(await fixture.http.requests.count == 2)
    }

    @Test
    func pendingQueueSurvivesRestartAndIsolatesAccounts() async throws {
        let fixture = try ServiceFixture(replies: [.response(Self.accepted)], connected: true)
        defer { fixture.cleanUp() }
        var disk = ScrobbleOutbox(file: fixture.file)
        let active = try samplePlay()
        let foreign = try samplePlay()
        try disk.enqueue(active, account: "exampleuser")
        try disk.enqueue(active, account: "exampleuser")
        try disk.enqueue(foreign, account: "another-user")
        var restarted = ScrobbleOutbox(file: fixture.file)
        try restarted.load()
        #expect(restarted.entries.count == 2)
        await fixture.service.load()
        #expect(await fixture.http.requests.isEmpty)
        await fixture.service.setEnabled(true)
        await fixture.waitForStatus { $0.lastSubmission != nil && $0.pending == 0 }
        try restarted.load()
        #expect(restarted.entries.map(\.play) == [foreign])
        #expect(await fixture.http.requests.count == 1)
    }

    @Test
    func competingCopyCannotSendOrModifySharedLastFMState() async throws {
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
        await other.removeKeys()
        try disk.load()
        #expect(disk.entries.map(\.play) == [play])
        #expect(fixture.credentials.withLock { $0?.session } != nil)
        #expect(UserDefaults(suiteName: fixture.suite)?.object(forKey: "lastFMSendNowPlaying") == nil)
        #expect(await fixture.http.requests.isEmpty)
    }

    @Test
    func retryAfterPersistsAndUncertainDeliveryRequiresAnExplicitRetry() async throws {
        let fixture = try ServiceFixture(replies: [
            .response("", 408, ["Retry-After": "180"]), .failure(.timedOut), .response(Self.accepted)
        ], connected: true)
        defer { fixture.cleanUp() }
        var disk = ScrobbleOutbox(file: fixture.file)
        try disk.enqueue(samplePlay(), account: "exampleuser")
        await fixture.service.load()
        await fixture.service.setEnabled(true)
        await fixture.waitForStatus { $0.notice?.contains("temporarily unavailable") == true }
        try disk.load()
        let pending = try #require(disk.entries.first)
        #expect(pending.play.timestamp == 1_700_000_000 && !pending.uncertain)
        // Retry-After uses the HTTP client's real clock while the worker's wall clock is injectable.
        #expect(pending.attempts == 1 && pending.eligibleAt.timeIntervalSinceNow > 170)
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
    func revokedSessionStopsSharingAndRetainsPendingForSameAccount() async throws {
        let fixture = try ServiceFixture(replies: [.response(#"{"error":9}"#)], connected: true)
        defer { fixture.cleanUp() }
        var disk = ScrobbleOutbox(file: fixture.file)
        try disk.enqueue(samplePlay(), account: "exampleuser")
        await fixture.service.load()
        await fixture.service.setEnabled(true)
        await fixture.waitForStatus { !$0.enabled && $0.account == nil && $0.notice?.contains("Reconnect") == true }
        try disk.load()
        #expect(disk.entries.first?.uncertain == false)
        #expect(fixture.credentials.withLock { $0?.session } == nil)
        #expect(await fixture.http.requests.count == 1)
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
        await fixture.http.release(.response(Self.accepted))
        await fixture.waitForStatus { !$0.enabled && $0.account == nil }
        try disk.load()
        #expect(disk.entries.map(\.play) == [foreign])
        #expect(fixture.credentials.withLock { $0?.session } == nil)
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
        let clock = TestLastFMClock()
        let file: URL
        let suite = "TuneBar.LastFMTests.\(UUID())"
        let http: MockLastFMHTTP
        let credentials: OSAllocatedUnfairLock<LastFMCredentials?>
        let service: LastFMService

        init(replies: [MockLastFMHTTP.Reply], connected: Bool = false) throws {
            let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            file = folder.appending(path: "outbox.json")
            let store = OSAllocatedUnfairLock(initialState: connected ? LastFMCredentials(keys: keys, session: session) : nil)
            credentials = store
            let http = MockLastFMHTTP(replies: replies)
            self.http = http
            let clock = clock
            service = LastFMService(client: LastFMClient(transport: http.send),
                                    keychain: LastFMKeychain(load: { store.withLock { $0 } },
                                                            save: { saved in store.withLock { $0 = saved } }),
                                    file: file, defaultsSuite: suite, monotonic: { clock.monotonic },
                                    wall: { clock.wall }, jitter: { 1 })
        }

        func waitForStatus(_ predicate: (LastFMStatus) -> Bool) async {
            for await status in service.updates {
                if predicate(status) { return }
            }
        }

        func makeService() -> LastFMService {
            LastFMService(client: LastFMClient(transport: http.send),
                          keychain: LastFMKeychain(load: { credentials.withLock { $0 } },
                                                  save: { saved in credentials.withLock { $0 = saved } }),
                          file: file, defaultsSuite: suite, monotonic: { clock.monotonic },
                          wall: { clock.wall }, jitter: { 1 })
        }

        func cleanUp() {
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }
    }
}

private final class TestLastFMClock: Sendable {
    let origin = ContinuousClock.now
    let wallOrigin = Date(timeIntervalSince1970: 1_700_000_000)
    private let time = OSAllocatedUnfairLock(initialState: (seconds: 0, wallOverride: Optional<Date>.none))
    var monotonic: ContinuousClock.Instant { origin + .seconds(time.withLock { $0.seconds }) }
    var wall: Date { time.withLock { $0.wallOverride ?? wallOrigin.addingTimeInterval(Double($0.seconds)) } }

    func set(_ seconds: Int) { time.withLock { $0.seconds = seconds } }
    func advanceWall(to date: Date) { time.withLock { $0.wallOverride = date } }
}

private actor MockLastFMHTTP {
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
            Issue.record("Unexpected Last.fm request")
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
