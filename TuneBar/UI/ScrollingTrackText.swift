import SwiftUI

struct TrackTextScroll {
    static let gap: CGFloat = 28
    static let speed: CGFloat = 20
    static let startDelay: Duration = .seconds(2)

    static func distance(textWidth: CGFloat, availableWidth: CGFloat, reduceMotion: Bool) -> CGFloat? {
        guard !reduceMotion, availableWidth > 0, textWidth > availableWidth + 1 else { return nil }
        return textWidth + gap
    }
}

struct ScrollingTrackText: View {
    let value: String
    let font: Font
    var isActive = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var textWidth: CGFloat = 0
    @State private var availableWidth: CGFloat = 0
    @State private var offset: CGFloat = 0

    private struct ScrollRun: Equatable {
        let value: String
        let distance: CGFloat?
    }

    var body: some View {
        let distance = TrackTextScroll.distance(
            textWidth: textWidth, availableWidth: availableWidth, reduceMotion: reduceMotion || !isActive
        )
        label
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded(.down) } action: { availableWidth = $0 }
            .opacity(distance == nil ? 1 : 0)
            .overlay(alignment: .leading) {
                label
                    .fixedSize()
                    .hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { textWidth = $0 }
            }
            .overlay(alignment: .leading) {
                if distance != nil {
                    HStack(spacing: TrackTextScroll.gap) {
                        label.fixedSize()
                        label.fixedSize()
                    }
                    .environment(\.layoutDirection, .leftToRight)
                    .fixedSize()
                    .offset(x: -offset)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .clipped()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(value)
            .help(value)
            .task(id: ScrollRun(value: value, distance: distance)) { await scroll(distance) }
    }

    private var label: some View {
        Text(value)
            .font(font)
            .lineLimit(1)
    }

    private func scroll(_ distance: CGFloat?) async {
        resetOffset()
        guard let distance else { return }
        let duration = Double(distance / TrackTextScroll.speed)
        let clock = ContinuousClock()
        do {
            while !Task.isCancelled {
                try await clock.sleep(for: TrackTextScroll.startDelay)
                withAnimation(.timingCurve(0.20, 0, 0.80, 1, duration: duration)) { offset = distance }
                try await clock.sleep(for: .seconds(duration))
                resetOffset()
            }
        } catch {
            return
        }
    }

    private func resetOffset() {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) { offset = 0 }
    }
}
