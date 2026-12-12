import CryptoKit
import Foundation

struct LastFMKeys: Codable, Equatable, Sendable {
    let key: String
    let secret: String
}

struct LastFMSession: Codable, Equatable, Sendable {
    let name: String
    let key: String
}

enum LastFMError: Error, Equatable {
    case retry(Date?)
    case sessionRevoked
    case authorizationPending
    case rejected(String)
    case uncertain

    var message: String {
        switch self {
        case .retry: "Last.fm is temporarily unavailable."
        case .sessionRevoked: "Last.fm authorization expired. Reconnect to resume."
        case .authorizationPending: "Approve TuneBar in your browser, then try again."
        case .rejected(let reason): reason
        case .uncertain: "The delivery result is unknown."
        }
    }
}

struct LastFMClient: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    private static let endpoint = URL(string: "https://ws.audioscrobbler.com/2.0/")!
    let transport: Transport

    init(transport: @escaping Transport = Self.send) {
        self.transport = transport
    }

    func token(keys: LastFMKeys) async throws -> String {
        struct Reply: Decodable { let token: String }
        let response = try await request("auth.getToken", keys: keys)
        guard let reply = try? JSONDecoder().decode(Reply.self, from: response), !reply.token.isEmpty else {
            throw LastFMError.rejected("Last.fm returned an invalid authorization token.")
        }
        return reply.token
    }

    func session(keys: LastFMKeys, token: String) async throws -> LastFMSession {
        struct Reply: Decodable { let session: LastFMSession }
        let response = try await request("auth.getSession", keys: keys, fields: ["token": token])
        guard let reply = try? JSONDecoder().decode(Reply.self, from: response),
              !reply.session.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !reply.session.key.isEmpty else {
            throw LastFMError.rejected("Last.fm returned an invalid session.")
        }
        return reply.session
    }

    static func authorizationURL(keys: LastFMKeys, token: String) -> URL {
        var url = URLComponents(string: "https://www.last.fm/api/auth/")!
        url.queryItems = [URLQueryItem(name: "api_key", value: keys.key), URLQueryItem(name: "token", value: token)]
        return url.url!
    }

    func nowPlaying(_ track: ScrobbleTrack, keys: LastFMKeys, session: LastFMSession) async throws {
        let response = try await request("track.updateNowPlaying", keys: keys, fields: fields(track, session), write: true)
        struct Reply: Decodable { let nowplaying: Acknowledgement }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: response) else { throw LastFMError.uncertain }
        try reply.nowplaying.validate()
    }

    func scrobble(_ play: Scrobble, keys: LastFMKeys, session: LastFMSession) async throws {
        var parameters = fields(play.track, session)
        parameters["timestamp"] = String(play.timestamp)
        let response = try await request("track.scrobble", keys: keys, fields: parameters, write: true)
        struct Reply: Decodable {
            struct Plays: Decodable {
                let scrobble: Acknowledgement
                let attributes: Attributes

                enum CodingKeys: String, CodingKey {
                    case scrobble
                    case attributes = "@attr"
                }
            }
            struct Attributes: Decodable {
                let accepted: Int

                enum CodingKeys: String, CodingKey { case accepted }

                init(from decoder: any Decoder) throws {
                    let values = try decoder.container(keyedBy: CodingKeys.self)
                    if let count = try? values.decode(Int.self, forKey: .accepted) {
                        accepted = count
                    } else if let count = Int(try values.decode(String.self, forKey: .accepted)) {
                        accepted = count
                    } else {
                        throw LastFMError.uncertain
                    }
                }
            }
            let scrobbles: Plays
        }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: response) else { throw LastFMError.uncertain }
        try reply.scrobbles.scrobble.validate()
        guard reply.scrobbles.attributes.accepted == 1 else { throw LastFMError.uncertain }
    }

    private struct Acknowledgement: Decodable {
        struct Ignored: Decodable {
            let code: Int

            enum CodingKeys: String, CodingKey { case code }

            init(from decoder: any Decoder) throws {
                let values = try decoder.container(keyedBy: CodingKeys.self)
                if let code = try? values.decode(Int.self, forKey: .code) {
                    self.code = code
                } else if let code = Int(try values.decode(String.self, forKey: .code)) {
                    self.code = code
                } else {
                    throw LastFMError.uncertain
                }
            }
        }
        let ignoredMessage: Ignored

        func validate() throws {
            switch ignoredMessage.code {
            case 0: return
            case 3: throw LastFMError.rejected("Last.fm rejected a listening timestamp that was too old.")
            case 4: throw LastFMError.rejected("Last.fm rejected a listening timestamp that was too new.")
            case 5: throw LastFMError.rejected("Last.fm ignored the play because the daily limit was reached.")
            default: throw LastFMError.rejected("Last.fm ignored a track (code \(ignoredMessage.code)).")
            }
        }
    }

    private func fields(_ track: ScrobbleTrack, _ session: LastFMSession) -> [String: String] {
        var result = ["artist": track.artist, "track": track.title, "duration": String(track.duration), "sk": session.key]
        if let album = track.album, !album.isEmpty { result["album"] = album }
        return result
    }

    static func signature(_ fields: [String: String], secret: String) -> String {
        let excluded = ["format", "callback", "api_sig"]
        let input = fields.keys.sorted().filter { !excluded.contains($0) }
            .map { $0 + fields[$0, default: ""] }.joined() + secret
        return Insecure.MD5.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func formEncode(_ fields: [String: String]) -> String {
        func encode(_ value: String) -> String {
            value.addingPercentEncoding(withAllowedCharacters: CharacterSet(
                charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~"
            )) ?? ""
        }
        return fields.keys.sorted().map { "\(encode($0))=\(encode(fields[$0, default: ""]))" }.joined(separator: "&")
    }

    private func request(_ method: String, keys: LastFMKeys, fields: [String: String] = [:], write: Bool = false) async throws -> Data {
        try Task.checkCancellation()
        var parameters = fields
        parameters["method"] = method
        parameters["api_key"] = keys.key
        parameters["api_sig"] = Self.signature(parameters, secret: keys.secret)
        parameters["format"] = "json"
        let encoded = Self.formEncode(parameters)
        var request = URLRequest(url: Self.endpoint, timeoutInterval: 15)
        if write {
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(encoded.utf8)
        } else {
            var url = URLComponents(url: Self.endpoint, resolvingAgainstBaseURL: false)!
            url.percentEncodedQuery = encoded
            request.url = url.url
        }
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport(request)
        } catch {
            try Task.checkCancellation()
            if let code = (error as? URLError)?.code,
               [.notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed].contains(code) {
                throw LastFMError.retry(nil)
            }
            throw write ? LastFMError.uncertain : LastFMError.retry(nil)
        }
        try Task.checkCancellation()
        struct Failure: Decodable { let error: Int }
        let retryDate = Self.retryDate(response.value(forHTTPHeaderField: "Retry-After"))
        if response.statusCode == 408 || response.statusCode == 429 || (500...599).contains(response.statusCode) {
            throw LastFMError.retry(retryDate)
        }
        if let failure = try? JSONDecoder().decode(Failure.self, from: data) {
            switch failure.error {
            case 9: throw LastFMError.sessionRevoked
            case 14: throw LastFMError.authorizationPending
            case 15: throw LastFMError.rejected("The authorization token expired. Start Connect again.")
            case 8, 11, 16, 29: throw LastFMError.retry(retryDate)
            default: throw LastFMError.rejected("Last.fm rejected the request (code \(failure.error)).")
            }
        }
        guard (200...299).contains(response.statusCode) else {
            throw LastFMError.rejected("Last.fm returned HTTP \(response.statusCode).")
        }
        return data
    }

    static func retryDate(_ value: String?, now: Date = .now) -> Date? {
        guard let value else { return nil }
        if let seconds = Double(value), seconds.isFinite, seconds >= 0, seconds <= Double(Int32.max) {
            return now.addingTimeInterval(seconds)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
        return formatter.date(from: value)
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
