# Privacy Policy

TuneBar is built to run locally on your Mac with no telemetry, analytics, or tracking SDKs.

## Local Apple Music Control

- TuneBar communicates directly with Apple’s `Music.app` on your Mac via macOS Automation (Apple Events) and system audio device APIs (CoreAudio).
- Playback metadata and artwork read from `Music.app` remain in memory on your Mac except when you explicitly opt in to the optional network features below.

## Optional Album Cover Lookup

- Controlled by **Settings → General → Look up missing album covers**.
- When enabled and `Music.app` does not provide artwork, TuneBar queries Apple’s iTunes Search API (`itunes.apple.com`), MusicBrainz (`musicbrainz.org`), and Cover Art Archive (`coverartarchive.org`) using only the current song title, artist, and album name.
- Cached covers are held only in bounded in-memory caches while TuneBar runs.

## Optional ListenBrainz Scrobbling

- Disabled by default. Requires you to supply your own ListenBrainz user token in **Settings → ListenBrainz**.
- TuneBar stores your token in the macOS Keychain (`local.tunebar.app.listenbrainz`) and stores pending listens locally in `~/Library/Application Support/TuneBar/ListenBrainz/outbox.json`.
- When enabled, TuneBar sends artist, track title, album name, duration, and listening timestamp to `api.listenbrainz.org`.
- **Public data notice:** ListenBrainz publishes submitted listening history under the CC0 public domain license. Do not connect ListenBrainz if you require private listening history.

## Optional Last.fm Scrobbling

- Disabled by default. Requires you to supply your own Last.fm API key and shared secret and complete browser authorization in **Settings → Last.fm**.
- TuneBar stores your credentials and session key in the macOS Keychain (`local.tunebar.app.lastfm`) and stores pending scrobbles locally in `~/Library/Application Support/TuneBar/LastFM/outbox.json`.
- When enabled, TuneBar sends artist, track title, album name, duration, and listening timestamp to `ws.audioscrobbler.com` according to your Last.fm account privacy settings.

## Local Preferences & Logs

- Preferences are stored locally via `UserDefaults`.
- Diagnostic messages use Apple’s unified logging (`OSLog`) without logging API keys, tokens, or session keys.
