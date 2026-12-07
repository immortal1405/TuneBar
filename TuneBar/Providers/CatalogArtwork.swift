import Foundation

actor CatalogArtwork {
    static let preferenceKey = "lookupMissingAlbumCovers"
    private var nextSearch = ContinuousClock.now
    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 8
        configuration.httpAdditionalHeaders = [
            "User-Agent": "TuneBar/0.1 (https://github.com/immortal1405/TuneBar)"
        ]
        session = URLSession(configuration: configuration)
    }

    func cover(artist: String, album: String) async throws -> Data? {
        guard let url = Self.searchURL(artist: artist, album: album),
              let base = URL(string: "https://coverartarchive.org/release") else { return nil }
        let searchTime = max(.now, nextSearch)
        nextSearch = searchTime + .milliseconds(1_100)
        try await ContinuousClock().sleep(until: searchTime)
        try Task.checkCancellation()
        guard let data = try await fetch(url, mimePrefix: "application/json", limit: 512 * 1024) else {
            return nil
        }
        for id in try Self.matchingReleases(in: data, artist: artist, album: album).prefix(3) {
            try Task.checkCancellation()
            let url = base.appending(path: id.uuidString.lowercased()).appending(path: "front-250")
            if let image = try await fetch(url, mimePrefix: "image/", limit: 1024 * 1024),
               ArtworkDecoder.canRead(image) {
                return image
            }
        }
        return nil
    }

    private func fetch(_ url: URL, mimePrefix: String, limit: Int) async throws -> Data? {
        let (bytes, response) = try await session.bytes(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              response.url?.scheme == "https", response.expectedContentLength <= Int64(limit),
              response.mimeType?.hasPrefix(mimePrefix) == true else { return nil }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { return nil }
            data.append(byte)
        }
        return data
    }

    private static func searchURL(artist: String, album: String) -> URL? {
        guard !normalized(artist).isEmpty, !normalized(album).isEmpty,
              artist.count <= 256, album.count <= 256 else { return nil }
        let query = "release:\(quoted(album)) AND artist:\(quoted(artist)) AND status:official AND format:\"Digital Media\""
        var components = URLComponents(string: "https://musicbrainz.org/ws/2/release/")
        components?.queryItems = [
            URLQueryItem(name: "query", value: query), URLQueryItem(name: "fmt", value: "json"),
            URLQueryItem(name: "limit", value: "20")
        ]
        return components?.url
    }

    private static func quoted(_ value: String) -> String {
        let escaped = value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    private static func normalized(_ value: String) -> String {
        value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    static func matchingReleases(in data: Data, artist: String, album: String) throws -> [UUID] {
        let matches = try JSONDecoder().decode(SearchResponse.self, from: data).releases.filter {
            normalized($0.title) == normalized(album)
                && normalized($0.artistCredit.map { $0.name + ($0.joinphrase ?? "") }.joined()) == normalized(artist)
        }
        let standard = ["", "explicit", "clean"]
        // Keep service order among editions with the same priority.
        return (matches.filter { standard.contains(normalized($0.disambiguation ?? "")) }
            + matches.filter { !standard.contains(normalized($0.disambiguation ?? "")) }).map(\.id)
    }

    private struct SearchResponse: Decodable {
        let releases: [Release]
    }

    private struct Release: Decodable {
        let id: UUID
        let title: String
        let disambiguation: String?
        let artistCredit: [Credit]

        enum CodingKeys: String, CodingKey {
            case id, title, disambiguation
            case artistCredit = "artist-credit"
        }
    }

    private struct Credit: Decodable {
        let name: String
        let joinphrase: String?
    }
}
