import AppKit
import SwiftUI

struct PlayerView: View {
    let store: MediaStore
    let openSettings: () -> Void
    let quit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let track = store.state.snapshot {
                trackView(track)
            } else {
                idleView
            }

            if let error = store.commandError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            HStack {
                Button("Open Music", systemImage: "arrow.up.right.square", action: openMusic)
                Spacer()
                Text("Preview")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Settings", systemImage: "gearshape", action: openSettings)
                    .labelStyle(.iconOnly)
                    .help("Settings")
                Button("Quit TuneBar", systemImage: "power", action: quit)
                    .labelStyle(.iconOnly)
                    .help("Quit TuneBar")
            }
            .buttonStyle(.borderless)
        }
        .padding(14)
        .frame(width: 330)
    }

    private var idleView: some View {
        HStack(spacing: 12) {
            Image(systemName: "music.note")
                .font(.title2)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(statusText)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(minHeight: 44)
    }

    private var statusText: String {
        switch store.state {
        case .closed: "Music is closed"
        case .connecting: "Connecting to Music…"
        case .noTrack: "No track is loaded"
        case .permissionRequired: "Allow TuneBar to control Music in System Settings → Privacy & Security → Automation."
        case let .unavailable(reason): reason
        case .ready: ""
        }
    }

    private func trackView(_ track: MediaSnapshot) -> some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 10)
                .fill(.quaternary)
                .frame(width: 82, height: 82)
                .overlay {
                    Image(systemName: "music.note")
                        .font(.title)
                        .foregroundStyle(.secondary)
                }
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
        .accessibilityLabel("Preview track")
    }

    private func timeline(_ track: MediaSnapshot, at time: ContinuousClock.Instant) -> some View {
        let anchor = TimelineAnchor(snapshot: track)
        let elapsed = anchor.elapsed(at: time)
        let remaining = anchor.remaining(at: time)
        return VStack(spacing: 3) {
            HStack {
                Text(Self.timeLabel(elapsed))
                    .accessibilityLabel("Elapsed, \(Self.timeLabel(elapsed))")
                Spacer()
                if let remaining {
                    Text("−\(Self.timeLabel(remaining))")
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
        Button(title, systemImage: symbol) {
            Task { await store.send(command) }
        }
        .labelStyle(.iconOnly)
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
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Music") else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
    }
}
