import Foundation

enum PlayerPreference: String {
    case notchHover = "notchHoverEnabled"
    case catalogArtwork = "lookupMissingAlbumCovers"
    case totalDuration = "playerShowsTotalDuration"
    case hideWhenIdle = "hideWhenIdle"
    case openWindowOnLaunch = "openDesktopWindowOnLaunch"

    var defaultValue: Bool { self == .notchHover }

    func value(in defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: rawValue) != nil else { return defaultValue }
        return defaults.bool(forKey: rawValue)
    }
}
