# TuneBar

TuneBar is a native macOS menu bar controller for Apple's Music app. It includes a circular album-art status item, a click-to-open player, and a compact interactive player beneath the display notch. Music.app handles playback and audio output.

## Project status

TuneBar runs as a native menu bar app and reads playback from Music.app. With Music open, click TuneBar's music-note icon and choose **Connect to Music** if prompted. After allowing Automation, click the album-art disc for the player card, or hover just beneath a display notch for the compact player. The card includes shuffle, loop, and an output menu with Music and AirPlay routes plus connected Mac devices. Right-click the status item for Settings, Open Music, and Quit.

Open `TuneBar.xcodeproj` in Xcode and run the shared **TuneBar** scheme on My Mac, or build and test from the command line:

```sh
xcodebuild -project TuneBar.xcodeproj -scheme TuneBar -configuration Debug -destination 'platform=macOS' -derivedDataPath DerivedData build
xcodebuild -project TuneBar.xcodeproj -scheme TuneBar -destination 'platform=macOS' -derivedDataPath DerivedData test
```

The Debug build appears at `DerivedData/Build/Products/Debug/TuneBar.app`.

For development, launch the app with `--preview` to use synthetic data. Its **Settings** window lets you switch between preview states.

## Optional Last.fm scrobbling

Open **Settings → Last.fm** and enter your own API key and shared secret. Choose **Connect to Last.fm**, approve TuneBar in your browser, then return to Settings and choose **I’ve Authorized TuneBar**. Turn on **Enable scrobbling** when you’re ready to share listening activity. TuneBar keeps credentials in Keychain and keeps unsent plays in a local queue for the connected account. [Create a Last.fm API account](https://www.last.fm/api/account/create)

## Build a local package

Run the shared test scheme against an optimized build, then package TuneBar:

```sh
xcodebuild -project TuneBar.xcodeproj -scheme TuneBar -configuration Release \
  -destination 'platform=macOS' -derivedDataPath DerivedData ENABLE_TESTABILITY=YES ONLY_ACTIVE_ARCH=YES test
./scripts/package-local.sh
```

The script writes `build/TuneBar-local.dmg`, `build/TuneBar-local.zip`, and a SHA-256 checksum for each. Both contain the same ad hoc-signed app for Apple Silicon and Intel Macs running macOS 15.4 or later. Open the DMG and drag TuneBar onto the Applications shortcut to install it. These packages are for local use. [Apple’s Developer ID and notarization workflow](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) covers public distribution.

- [Implementation plan](plan.md)
- [Architecture](architecture.md)
- [UI specification](ui/README.md)
- [Last.fm specification](lastfm.md)
- [Verification log](docs/verification.md)
