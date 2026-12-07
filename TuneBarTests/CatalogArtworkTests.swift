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
    }
}
