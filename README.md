# TuneBar

TuneBar is a planned native macOS menu bar controller for Apple's Music app. The design includes a circular album-art status item, a click-to-open player, and a compact interactive player beneath the display notch. Music.app handles playback and audio output. Optional Last.fm scrobbling follows the core player.

## Project status

TuneBar runs as a native menu bar app and reads playback from Music.app. With Music open, click TuneBar's music-note icon and choose **Connect to Music** if prompted. After allowing Automation, click the album-art icon for the player card, or hover just beneath a display notch for the compact player. The card includes shuffle and loop controls, an AirPlay output picker, and a three-dot menu to add the current song to an editable playlist. Right-click the status item for Settings, Open Music, and Quit.

Open `TuneBar.xcodeproj` in Xcode and run the shared **TuneBar** scheme on My Mac, or build and test from the command line:

```sh
xcodebuild -project TuneBar.xcodeproj -scheme TuneBar -configuration Debug -destination 'platform=macOS' -derivedDataPath DerivedData build
xcodebuild -project TuneBar.xcodeproj -scheme TuneBar -destination 'platform=macOS' -derivedDataPath DerivedData test
```

The Debug build appears at `DerivedData/Build/Products/Debug/TuneBar.app`.

For development, launch the app with `--preview` to use synthetic data. Its **Settings** window lets you switch between preview states.

- [Implementation plan](plan.md)
- [Architecture](architecture.md)
- [UI specification](ui/README.md)
- [Last.fm specification](lastfm.md)
- [Verification log](docs/verification.md)
