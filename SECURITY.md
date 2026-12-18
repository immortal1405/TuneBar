# Security Policy

## Reporting a Vulnerability

If you discover a security or privacy issue in TuneBar (such as credential handling, Keychain storage, Apple Event handling, or network transport), please **do not** open a public issue.

Instead, report it privately using **GitHub Security Advisories** ("Report a vulnerability" in the repository’s **Security** tab) with:

- A clear description of the issue and affected files
- Steps to reproduce or a minimal proof of concept
- macOS version and build configuration

We will acknowledge reports as soon as possible and coordinate a fix before public disclosure.

## Scope & Credential Handling

- TuneBar bundles no API keys, developer tokens, or shared secrets.
- User credentials for ListenBrainz and Last.fm are stored in the macOS Keychain and excluded from logs and outbox files.
- Automated tests must never use real credentials or send live network requests.
