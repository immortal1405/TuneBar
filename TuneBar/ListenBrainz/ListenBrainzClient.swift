import Foundation

struct ListenBrainzCredentials: Codable, Equatable, Sendable {
    let username: String
    let token: String
}

typealias ListenBrainzKeychain = KeychainStore<ListenBrainzCredentials>

extension KeychainStore where Value == ListenBrainzCredentials {
    static let live = Self.live(service: "local.tunebar.app.listenbrainz")
}

enum ListenBrainzError: Error, Equatable {
    case retry(Date?)
    case tokenInvalid
    case tokenRevoked
    case rejected(String)
    case uncertain

    var message: String {
        switch self {
        case .retry: "ListenBrainz is temporarily unavailable."
        case .tokenInvalid: "ListenBrainz rejected this user token. Check the token and try again."
        case .tokenRevoked: "ListenBrainz token is no longer valid. Reconnect to resume."
        case .rejected(let reason): reason
        case .uncertain: "The delivery result is unknown."
        }
    }
}

struct ListenBrainzClient: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    private static let baseURL = URL(string: "https://api.listenbrainz.org")!
    let transport: Transport
    let clientVersion: String

    init(transport: @escaping Transport = Self.send,
         clientVersion: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1") {
        self.transport = transport
        self.clientVersion = clientVersion
    }

    static func sanitizeToken(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.utf8.count <= 256,
              trimmed.unicodeScalars.allSatisfy({ scalar in
                  scalar.isASCII && scalar.value >= 0x21 && scalar.value <= 0x7E
              }) else {
            return nil
        }
        return trimmed
    }

    func validateToken(_ rawToken: String) async throws -> String {
        guard let token = Self.sanitizeToken(rawToken) else {
            throw ListenBrainzError.rejected("Enter a valid ListenBrainz user token.")
        }
        var request = URLRequest(url: Self.baseURL.appending(path: "/1/validate-token"), timeoutInterval: 15)
        request.httpMethod = "GET"
        request.setValue("Token \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await perform(request, write: false)
        if response.statusCode == 401 || response.statusCode == 403 {
            throw ListenBrainzError.tokenInvalid
        }
        if let failure = Self.transientFailure(for: response) { throw failure }
        guard (200...299).contains(response.statusCode) else {
            throw ListenBrainzError.rejected(Self.errorMessage(in: data)
                ?? "ListenBrainz returned HTTP \(response.statusCode).")
        }
        struct Reply: Decodable {
            let valid: Bool
            let userName: String?

            enum CodingKeys: String, CodingKey {
                case valid
                case userName = "user_name"
            }
        }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else {
            throw ListenBrainzError.rejected("ListenBrainz returned an invalid token response.")
        }
        guard reply.valid else { throw ListenBrainzError.tokenInvalid }
        let username = reply.userName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !username.isEmpty else {
            throw ListenBrainzError.rejected("ListenBrainz returned an invalid account name.")
        }
        return username
    }

    @discardableResult
    func nowPlaying(_ track: ScrobbleTrack, token: String) async throws -> Date? {
        try await submit(listenType: "playing_now",
                         payload: [ListenPayload(listenedAt: nil, trackMetadata: metadata(for: track))],
                         token: token)
    }

    @discardableResult
    func submitListen(_ play: Scrobble, token: String) async throws -> Date? {
        try await submit(listenType: "single",
                         payload: [ListenPayload(listenedAt: play.timestamp, trackMetadata: metadata(for: play.track))],
                         token: token)
    }

    private func submit(listenType: String, payload: [ListenPayload], token: String) async throws -> Date? {
        var request = URLRequest(url: Self.baseURL.appending(path: "/1/submit-listens"), timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("Token \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(SubmitRequest(listenType: listenType, payload: payload))

        let (data, response) = try await perform(request, write: true)
        if response.statusCode == 401 || response.statusCode == 403 {
            throw ListenBrainzError.tokenRevoked
        }
        if let failure = Self.transientFailure(for: response) { throw failure }
        guard (200...299).contains(response.statusCode) else {
            throw ListenBrainzError.rejected(Self.errorMessage(in: data)
                ?? "ListenBrainz rejected the listen (HTTP \(response.statusCode)).")
        }
        struct Reply: Decodable { let status: String? }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data), reply.status == "ok" else {
            throw ListenBrainzError.uncertain
        }
        return Self.proactiveRateLimitDate(for: response)
    }

    private func perform(_ request: URLRequest, write: Bool) async throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport(request)
        } catch {
            try Task.checkCancellation()
            if let code = (error as? URLError)?.code,
               [.notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed].contains(code) {
                throw ListenBrainzError.retry(nil)
            }
            throw write ? ListenBrainzError.uncertain : ListenBrainzError.retry(nil)
        }
        try Task.checkCancellation()
        return (data, response)
    }

    private func metadata(for track: ScrobbleTrack) -> TrackMetadata {
        let release = track.album?.trimmingCharacters(in: .whitespacesAndNewlines)
        return TrackMetadata(
            artistName: track.artist,
            trackName: track.title,
            releaseName: release?.isEmpty == false ? release : nil,
            additionalInfo: AdditionalInfo(
                durationMs: track.duration * 1_000,
                submissionClient: "TuneBar",
                submissionClientVersion: clientVersion
            )
        )
    }

    static func retryDate(from response: HTTPURLResponse, now: Date = .now) -> Date? {
        if let resetIn = response.value(forHTTPHeaderField: "X-RateLimit-Reset-In"),
           let seconds = Double(resetIn.trimmingCharacters(in: .whitespaces)),
           seconds.isFinite, seconds >= 0, seconds <= Double(Int32.max) {
            return now.addingTimeInterval(seconds)
        }
        if let reset = response.value(forHTTPHeaderField: "X-RateLimit-Reset"),
           let epoch = Double(reset.trimmingCharacters(in: .whitespaces)),
           epoch.isFinite, epoch > 0 {
            let date = Date(timeIntervalSince1970: epoch)
            if date > now { return date }
        }
        if let retryAfter = response.value(forHTTPHeaderField: "Retry-After") {
            let trimmed = retryAfter.trimmingCharacters(in: .whitespaces)
            if let seconds = Double(trimmed), seconds.isFinite, seconds >= 0, seconds <= Double(Int32.max) {
                return now.addingTimeInterval(seconds)
            }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
            if let date = formatter.date(from: trimmed) { return date }
        }
        return nil
    }

    private static func proactiveRateLimitDate(for response: HTTPURLResponse, now: Date = .now) -> Date? {
        guard let remaining = response.value(forHTTPHeaderField: "X-RateLimit-Remaining")?
                .trimmingCharacters(in: .whitespaces),
              Int(remaining) == 0 else { return nil }
        return retryDate(from: response, now: now)
    }

    private static func transientFailure(for response: HTTPURLResponse) -> ListenBrainzError? {
        guard response.statusCode == 408 || response.statusCode == 429 || (500...599).contains(response.statusCode) else {
            return nil
        }
        return .retry(retryDate(from: response))
    }

    private static func errorMessage(in data: Data) -> String? {
        struct ErrorReply: Decodable { let error: String? }
        let message = (try? JSONDecoder().decode(ErrorReply.self, from: data))?.error?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return message?.isEmpty == false ? message : nil
    }

    private struct SubmitRequest: Encodable {
        let listenType: String
        let payload: [ListenPayload]

        enum CodingKeys: String, CodingKey {
            case listenType = "listen_type"
            case payload
        }
    }

    private struct ListenPayload: Encodable {
        let listenedAt: Int?
        let trackMetadata: TrackMetadata

        enum CodingKeys: String, CodingKey {
            case listenedAt = "listened_at"
            case trackMetadata = "track_metadata"
        }
    }

    private struct TrackMetadata: Encodable {
        let artistName: String
        let trackName: String
        let releaseName: String?
        let additionalInfo: AdditionalInfo

        enum CodingKeys: String, CodingKey {
            case artistName = "artist_name"
            case trackName = "track_name"
            case releaseName = "release_name"
            case additionalInfo = "additional_info"
        }
    }

    private struct AdditionalInfo: Encodable {
        let durationMs: Int
        let submissionClient: String
        let submissionClientVersion: String

        enum CodingKeys: String, CodingKey {
            case durationMs = "duration_ms"
            case submissionClient = "submission_client"
            case submissionClientVersion = "submission_client_version"
        }
    }

    private static let urlSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForResource = 25
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }()

    private static func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await urlSession.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, response)
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
