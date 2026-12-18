import Foundation
import Testing
@testable import TuneBar

struct CatalogArtworkTests {
    @Test
    func matchingExcludesOtherAlbumsAndArtistsAndPrefersStandardEditions() throws {
        let payload = Data("""
        {
          "releases": [
            {"id": "11111111-0000-0000-0000-000000000000", "title": "Test Album", "disambiguation": "remix",
             "artist-credit": [{"name": "Example Band"}]},
            {"id": "22222222-0000-0000-0000-000000000000", "title": "Test Album",
             "artist-credit": [{"name": "Other Artist"}]},
            {"id": "33333333-0000-0000-0000-000000000000", "title": "Test Album (Deluxe)",
             "artist-credit": [{"name": "Example Band"}]},
            {"id": "44444444-0000-0000-0000-000000000000", "title": "Test Album", "disambiguation": "explicit",
             "artist-credit": [{"name": "Example Band"}]}
          ]
        }
        """.utf8)

        let releases = try CatalogArtwork.matchingReleases(in: payload, artist: "example band", album: "Test  Album")
        #expect(releases.map(\.uuidString) == [
            "44444444-0000-0000-0000-000000000000",
            "11111111-0000-0000-0000-000000000000"
        ])
        #expect(try CatalogArtwork.matchingReleases(in: payload, artist: "Example Band", album: "Test Album - Single") == releases)
    }

    @Test
    func storefrontRequiresTheSameSongArtistAndEdition() throws {
        let payload = Data("""
        {"results":[
          {"trackName":"Track","artistName":"Artist","collectionName":"Different Album","artworkUrl100":"https://is1.mzstatic.com/wrong.jpg"},
          {"trackName":"Track","artistName":"Artist","collectionName":"Track - Single","artworkUrl100":"https://is1.mzstatic.com/right.jpg"}
        ]}
        """.utf8)
        let artwork = try CatalogArtwork.matchingStorefrontArtwork(in: payload, artist: "Artist", album: "Track - Single", title: "Track")
        #expect(artwork?.lastPathComponent == "right.jpg")

        let thumb = try #require(URL(string: "https://is1-ssl.mzstatic.com/image/thumb/a/100x100bb.jpg"))
        #expect(CatalogArtwork.preferredStorefrontArtworkURL(thumb).lastPathComponent == "600x600bb.jpg")
    }
}
