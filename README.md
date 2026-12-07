# TuneBar

TuneBar is a planned native macOS menu bar controller for Apple's Music app. The design includes a circular album-art status item, a click-to-open player, and a compact interactive player beneath the display notch. Music.app handles playback and audio output. Optional Last.fm scrobbling follows the core player.

## Project status

The Phase 1 build runs as a native menu bar preview. It uses sample playback data. Open **Settings** from the player to switch between preview states. Live Music.app integration is the next phase.

Open `TuneBar.xcodeproj` in Xcode and run the shared **TuneBar** scheme on My Mac, or build and test from the command line:

```sh
xcodebuild -project TuneBar.xcodeproj -scheme TuneBar -configuration Debug -destination 'platform=macOS' -derivedDataPath DerivedData build
xcodebuild -project TuneBar.xcodeproj -scheme TuneBar -destination 'platform=macOS' -derivedDataPath DerivedData test
```

The Debug build appears at `DerivedData/Build/Products/Debug/TuneBar.app`.

- [Implementation plan](plan.md)
- [Architecture](architecture.md)
- [UI specification](ui/README.md)
- [Last.fm specification](lastfm.md)
- [Verification log](docs/verification.md)
