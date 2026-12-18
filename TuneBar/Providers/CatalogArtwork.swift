import Foundation

actor CatalogArtwork {
    private var nextSearch = ContinuousClock.now
    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 25
        configuration.httpAdditionalHeaders = [
            "User-Agent": "TuneBar/0.1 (https://github.com/immortal1405/TuneBar)"
        ]
        session = URLSession(configuration: configuration)
    }

    func cover(artist: String, album: String, title: String? = nil) async throws -> Data? {
        guard let url = Self.searchURL(artist: artist, album: album),
              let base = URL(string: "https://coverartarchive.org/release") else { return nil }
        if let title, let cover = try? await storefrontCover(artist: artist, album: album, title: title) {
            return cover
        }
        try Task.checkCancellation()
        guard let data = try await search(url) else {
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

    private func storefrontCover(artist: String, album: String, title: String) async throws -> Data? {
        guard !title.isEmpty, title.count <= 256 else { return nil }
        let region = Locale.current.region?.identifier.lowercased() ?? "us"
        for country in region == "us" ? ["us"] : [region, "us"] {
            try Task.checkCancellation()
            var components = URLComponents(string: "https://itunes.apple.com/search")
            components?.queryItems = [
                URLQueryItem(name: "term", value: "\(artist) \(title)"),
                URLQueryItem(name: "country", value: country),
                URLQueryItem(name: "entity", value: "song"),
                URLQueryItem(name: "limit", value: "12")
            ]
            guard let url = components?.url,
                  let data = try await fetch(url, mimePrefix: "application/json", limit: 512 * 1024),
                  let art = try Self.matchingStorefrontArtwork(in: data, artist: artist, album: album, title: title) else { continue }
            let preferred = Self.preferredStorefrontArtworkURL(art)
            for candidate in preferred == art ? [art] : [preferred, art] {
                if let image = try await fetch(candidate, mimePrefix: "image/", limit: 1024 * 1024),
                   ArtworkDecoder.canRead(image) {
                    return image
                }
            }
        }
        return nil
    }

    static func matchingStorefrontArtwork(in data: Data, artist: String, album: String, title: String) throws -> URL? {
        let response = try JSONDecoder().decode(StorefrontResponse.self, from: data)
        for result in response.results {
            guard normalized(result.artistName ?? "") == normalized(artist),
                  normalized(result.trackName ?? "") == normalized(title),
                  normalized(result.collectionName ?? "") == normalized(album),
                  let url = result.artworkUrl100, url.scheme == "https",
                  let host = url.host, host.hasSuffix(".mzstatic.com") else { continue }
            return url
        }
        return nil
    }

    static func preferredStorefrontArtworkURL(_ url: URL) -> URL {
        let name = url.lastPathComponent
        guard name == "100x100bb.jpg" || name == "100x100bb.png" else { return url }
        let upgraded = name.replacingOccurrences(of: "100x100bb", with: "600x600bb")
        return url.deletingLastPathComponent().appending(path: upgraded)
    }

    private struct StorefrontResponse: Decodable {
        let results: [Song]

        struct Song: Decodable {
            let artistName: String?
            let trackName: String?
            let collectionName: String?
            let artworkUrl100: URL?
        }
    }

    private func search(_ url: URL) async throws -> Data? {
        for attempt in 0..<2 {
            let searchTime = max(.now, nextSearch)
            nextSearch = searchTime + .milliseconds(1_100)
            try await ContinuousClock().sleep(until: searchTime)
            try Task.checkCancellation()
            do {
                return try await fetch(url, mimePrefix: "application/json", limit: 512 * 1024)
            } catch SearchError.busy where attempt == 0 {
                try await Task.sleep(for: .seconds(2))
            }
        }
        return nil
    }

    private enum SearchError: Error { case busy }

    private func fetch(_ url: URL, mimePrefix: String, limit: Int) async throws -> Data? {
        let request = URLRequest(url: url, timeoutInterval: mimePrefix == "image/" ? 20 : 5)
        let (bytes, response) = try await session.bytes(for: request)
        if mimePrefix == "application/json", let status = (response as? HTTPURLResponse)?.statusCode,
           status == 429 || status == 503 {
            throw SearchError.busy
        }
        let compatibleMIME = response.mimeType?.hasPrefix(mimePrefix) == true
            || (url.host == "itunes.apple.com" && mimePrefix == "application/json" && response.mimeType == "text/javascript")
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              response.url?.scheme == "https", response.expectedContentLength <= Int64(limit),
              compatibleMIME else { return nil }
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
        let title = releaseTitle(album)
        let release = title == album ? "release:\(quoted(album))"
            : "(release:\(quoted(album)) OR release:\(quoted(title)))"
        let query = "\(release) AND artist:\(quoted(artist)) AND status:official AND format:\"Digital Media\""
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

    private static func releaseTitle(_ value: String) -> String {
        value.replacingOccurrences(of: #"\s+[-–—]\s+(single|ep)$"#, with: "",
                                   options: [.regularExpression, .caseInsensitive])
    }

    static func matchingReleases(in data: Data, artist: String, album: String) throws -> [UUID] {
        let exact = normalized(album)
        let base = normalized(releaseTitle(album))
        let matches = try JSONDecoder().decode(SearchResponse.self, from: data).releases.filter {
            (normalized($0.title) == exact || normalized($0.title) == base)
                && normalized($0.artistCredit.map { $0.name + ($0.joinphrase ?? "") }.joined()) == normalized(artist)
        }
        let standard = ["", "explicit", "clean"]
        // Keep service order among editions with the same priority.
        let preferred = matches.filter { standard.contains(normalized($0.disambiguation ?? "")) }
        let variants = matches.filter { !standard.contains(normalized($0.disambiguation ?? "")) }
        return (preferred.filter { normalized($0.title) == exact }
            + preferred.filter { normalized($0.title) != exact } + variants).map(\.id)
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
