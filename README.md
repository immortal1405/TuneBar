# TuneBar

TuneBar is a free, open-source native macOS menu bar controller for Apple’s Music app (`Music.app`). It includes a circular album-art status item, a click-to-open player card with an attached Audio Output / AirPlay picker, a compact interactive player beneath the display notch, and an optional standalone desktop player window. `Music.app` remains the only playback and audio output engine.

## Features

- **Menu bar player:** 20 pt spinning album-art disc and waveform indicator; click to open the player card with artwork-derived palette, seek timeline, transport, favorite, shuffle, loop, and an attached **Audio Output** picker (Music AirPlay routes and Mac audio outputs).
- **Notch hover player:** Appears when hovering near the display notch, with smooth reveal and full playback controls.
- **Optional desktop player window:** Adaptive portrait/compact window (`Window → Player Window`) with Spacebar play/pause and an embedded Audio Output overlay.
- **Missing cover recovery:** Optional artwork lookup via Apple’s iTunes Search API, MusicBrainz, and Cover Art Archive when `Music.app` omits covers.
- **Optional scrobbling:** Local-only tracking with opt-in **ListenBrainz** (free user token) and **Last.fm** (user-supplied API credentials), durable per-account queues, and macOS Keychain storage.

## Requirements & Build

- macOS 15.4 or later
- Xcode with macOS 15.4+ SDK (Swift 6.0)

Open `TuneBar.xcodeproj` in Xcode and run the **TuneBar** scheme, or build and test from the command line:

```sh
xcodebuild -project TuneBar.xcodeproj -scheme TuneBar -configuration Debug -destination 'platform=macOS' -derivedDataPath DerivedData build
xcodebuild -project TuneBar.xcodeproj -scheme TuneBar -destination 'platform=macOS' -derivedDataPath DerivedData test
```

The Debug app is written to `DerivedData/Build/Products/Debug/TuneBar.app`.

For UI development without controlling `Music.app`, launch with synthetic playback data:

```sh
open DerivedData/Build/Products/Debug/TuneBar.app --args --preview
```

## Optional Scrobbling

- **ListenBrainz (Settings → ListenBrainz):** Paste a user token from [listenbrainz.org/settings](https://listenbrainz.org/settings/), review the CC0 public-data notice, and turn on **Enable scrobbling**. No API key or paid account is required.
- **Last.fm (Settings → Last.fm):** Enter your own API key and shared secret from [last.fm/api/account/create](https://www.last.fm/api/account/create), click **Connect to Last.fm**, approve TuneBar in your browser, return to Settings and choose **I’ve Authorized TuneBar**, then turn on **Enable scrobbling**.

Credentials are stored in your macOS Keychain and unsent plays are held in per-account local queues under `~/Library/Application Support/TuneBar/`. See [PRIVACY.md](PRIVACY.md) for full details.

## Build a Local Package

Run the tests against an optimized build, then package TuneBar:

```sh
xcodebuild -project TuneBar.xcodeproj -scheme TuneBar -configuration Release \
  -destination 'platform=macOS' -derivedDataPath DerivedData ENABLE_TESTABILITY=YES ONLY_ACTIVE_ARCH=YES test
./scripts/package-local.sh
```

The script produces `build/TuneBar-local.dmg`, `build/TuneBar-local.zip`, and SHA-256 checksums for each. Both contain an ad hoc-signed universal app (`arm64` and `x86_64`) for macOS 15.4+.

> **Gatekeeper & public distribution note:** Local packages built with ad hoc signing (`CODE_SIGN_IDENTITY=-`) are not notarized by Apple. If you download or share an ad hoc build without a Developer ID signature, macOS Gatekeeper may require explicit approval in **System Settings → Privacy & Security** (or building from source). Distributors signing with an Apple Developer ID should override `PRODUCT_BUNDLE_IDENTIFIER` and follow [Apple’s notarization workflow](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution).

## Documentation & Policies

- [Privacy policy](PRIVACY.md)
- [Contributing guide](CONTRIBUTING.md)
- [Security policy](SECURITY.md)
- [Code of conduct](CODE_OF_CONDUCT.md)
- [License](LICENSE)

## Trademarks & License

TuneBar is an independent open-source project and is not affiliated with or endorsed by Apple Inc., MetaBrainz Foundation (ListenBrainz / MusicBrainz), Cover Art Archive, or Last.fm.

Released under the [MIT License](LICENSE).
