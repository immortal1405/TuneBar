import AppKit
import SwiftUI

struct PlayerView: View {
    let store: MediaStore
    let openSettings: () -> Void
    let quit: () -> Void
    var isPreview = true
    var retry: (() -> Void)?
    var artworkStore: ArtworkStore?
    var isNotch = false

    var body: some View {
        let size = isNotch ? NotchPlacement.panelSize : PlayerPlacement.clickSize
        VStack(alignment: .leading, spacing: 12) {
            if let track = store.state.snapshot {
                trackView(track)
            } else {
                idleView
            }

            if !isNotch {
                clickFooter
            }
        }
        .padding(isNotch ? 12 : 14)
        .frame(width: size.width, height: size.height)
        .background {
            if !isNotch, let tint = artworkStore?.current?.averageColor {
                LinearGradient(
                    colors: [Color(red: tint.red, green: tint.green, blue: tint.blue).opacity(0.38), .clear],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
            }
        }
    }

    private var clickFooter: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let error = store.commandError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            HStack {
                Button("Open Music", systemImage: "arrow.up.right.square", action: openMusic)
                Spacer()
                if isPreview {
                    Text("Preview")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button("Settings", systemImage: "gearshape", action: openSettings)
                    .labelStyle(.iconOnly)
                    .help("Settings")
                Button("Quit TuneBar", systemImage: "power", action: quit)
                    .labelStyle(.iconOnly)
                    .help("Quit TuneBar")
            }
            .buttonStyle(.borderless)
        }
    }

    private var idleView: some View {
        HStack(spacing: 12) {
            Image(systemName: "music.note")
                .font(.title2)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text(store.state.musicStatus)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                if !isPreview, let label = store.state.musicAction, let retry {
                    Button(label, action: retry)
                }
            }
        }
        .frame(minHeight: 44)
    }

    private func trackView(_ track: MediaSnapshot) -> some View {
        HStack(spacing: 12) {
            artwork
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 5) {
                Text(track.title)
                    .font(.headline)
                    .lineLimit(1)
                    .help(track.title)
                let details = [track.artist, track.album].compactMap { $0 }.joined(separator: " · ")
                if !details.isEmpty {
                    Text(details)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .help(details)
                }

                if track.playback == .playing {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        timeline(track, at: .now)
                    }
                } else {
                    timeline(track, at: .now)
                }

                HStack(spacing: 16) {
                    control("Previous Track", symbol: "backward.fill", .previous, enabled: track.capabilities.canPrevious)
                    if track.playback == .playing {
                        control("Pause", symbol: "pause.fill", .pause, enabled: track.capabilities.canPause)
                    } else {
                        control("Play", symbol: "play.fill", .play, enabled: track.capabilities.canPlay)
                    }
                    control("Next Track", symbol: "forward.fill", .next, enabled: track.capabilities.canNext)
                }
                .frame(maxWidth: .infinity)
                .buttonStyle(.borderless)
                .disabled(store.isSending)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(isPreview ? "Preview track" : "Current track")
    }

    private var artwork: some View {
        let size: CGFloat = isNotch ? 86 : 92
        return ZStack {
            Rectangle().fill(.quaternary)
            if let image = artworkStore?.current?.image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "music.note")
                    .font(.title)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func timeline(_ track: MediaSnapshot, at time: ContinuousClock.Instant) -> some View {
        let anchor = TimelineAnchor(snapshot: track)
        let elapsed = anchor.elapsed(at: time)
        let remaining = anchor.remaining(at: time)
        return VStack(spacing: 3) {
            HStack {
                Text(Self.timeLabel(elapsed))
                    .frame(minWidth: 42, alignment: .leading)
                    .accessibilityLabel("Elapsed, \(Self.timeLabel(elapsed))")
                Spacer()
                if let remaining {
                    Text("−\(Self.timeLabel(remaining))")
                        .frame(minWidth: 42, alignment: .trailing)
                        .accessibilityLabel("Remaining, \(Self.timeLabel(remaining))")
                }
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)

            if let elapsed, let duration = track.durationSeconds {
                ProgressView(value: elapsed, total: duration)
                    .accessibilityLabel("Playback position")
            }
        }
    }

    private func control(_ title: String, symbol: String, _ command: MediaCommand, enabled: Bool) -> some View {
        Button {
            Task { await store.send(command) }
        } label: {
            Label(title, systemImage: symbol)
                .labelStyle(.iconOnly)
                .frame(width: 28, height: 24)
                .contentShape(Rectangle())
        }
        .help(title)
        .disabled(!enabled)
    }

    private static func timeLabel(_ seconds: Double?) -> String {
        guard let seconds, let whole = UInt64(exactly: seconds.rounded(.down)) else { return "–:––" }
        let minutes = whole / 60
        let remainder = whole % 60
        return "\(minutes):\(remainder < 10 ? "0" : "")\(remainder)"
    }

    private func openMusic() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: MusicProcess.bundleID) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
    }
}

extension ProviderState {
    var musicStatus: String {
        switch self {
        case .closed: "Music is closed"
        case .connecting: "Connecting to Music…"
        case .noTrack: "No track is loaded"
        case .consentRequired: "Allow TuneBar to read the current track and control playback in Music."
        case .permissionRequired: "Enable TuneBar → Music in System Settings → Privacy & Security → Automation, then retry."
        case let .unavailable(reason): reason
        case .ready: "Connected to Music"
        }
    }

    var musicAction: String? {
        switch self {
        case .consentRequired: "Connect to Music"
        case .permissionRequired, .unavailable: "Retry"
        default: nil
        }
    }
}
