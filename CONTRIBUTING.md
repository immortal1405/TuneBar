# Contributing to TuneBar

Contributions, bug reports, and improvements are welcome.

## Requirements

- macOS 15.4 or later
- Xcode with macOS 15.4+ SDK (`SWIFT_VERSION = 6.0`)

## Building and Running Tests

```sh
xcodebuild -project TuneBar.xcodeproj -scheme TuneBar -configuration Debug -destination 'platform=macOS' -derivedDataPath DerivedData build
xcodebuild -project TuneBar.xcodeproj -scheme TuneBar -destination 'platform=macOS' -derivedDataPath DerivedData test
```

You can also run TuneBar with synthetic playback data for UI work without controlling `Music.app`:

```sh
open DerivedData/Build/Products/Debug/TuneBar.app --args --preview
```

## Guidelines

- **No third-party secrets or copyrighted assets:** Never commit API keys, tokens, personal logs, or copyrighted album covers/screenshots.
- **No private Apple frameworks:** Keep `Music.app` integration on public macOS APIs (Apple Events / CoreAudio / AppKit / SwiftUI).
- **Test coverage:** Add or update unit tests in `TuneBarTests/` using injected mocks/clocks—never live network requests or real credentials.
- **Keep changes focused:** Preserve existing behavior across menu bar, notch hover, desktop window, Audio Output picker, and scrobbling queues.
