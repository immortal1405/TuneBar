import AppKit
import QuartzCore

@MainActor
final class StatusWaveformView: NSView {
    static let width: CGFloat = 22
    static let height: CGFloat = 15
    private let strokes = (0..<7).map { _ in CAShapeLayer() }
    private static let restingHeights: [Double] = [2, 4, 7, 11, 8, 5, 3]
    private var tint: TrackArtwork.RGB?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        isHidden = true
        setAccessibilityElement(false)
        for (index, stroke) in strokes.enumerated() {
            stroke.frame = CGRect(x: 0, y: 0, width: Self.width, height: Self.height)
            stroke.fillColor = nil
            stroke.lineCap = .round
            stroke.lineWidth = index == 3 ? 2 : 1.6
            stroke.path = Self.bar(at: index, height: Self.restingHeights[index])
            layer?.addSublayer(stroke)
        }
        updateColor(animated: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Status waveform is created in code.") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColor(animated: false)
    }

    func setTint(_ tint: TrackArtwork.RGB?, animate: Bool) {
        guard tint != self.tint else { return }
        self.tint = tint
        updateColor(animated: animate)
    }

    func update(_ playback: PlaybackState?, reduceMotion: Bool) {
        isHidden = playback == nil
        layer?.opacity = playback == .playing ? 1 : 0.77
        for (index, stroke) in strokes.enumerated() {
            let key = "waveformPulse"
            if playback == .playing && !reduceMotion {
                guard stroke.animation(forKey: key) == nil else { continue }
                let pulse = CAKeyframeAnimation(keyPath: "path")
                pulse.values = (0...48).map { frame in
                    let phase = Double(frame) / 48 * 2 * .pi
                    let band = Double(index)
                    let envelope = 0.56 + 0.30 * sin(2 * phase - 0.68 * band)
                    let ripple = 0.14 * cos(3 * phase + band)
                    let height = 1.5 + Self.restingHeights[index] * (envelope + ripple)
                    return Self.bar(at: index, height: height)
                }
                pulse.duration = 1.85
                pulse.calculationMode = .linear
                pulse.repeatCount = .infinity
                stroke.add(pulse, forKey: key)
            } else {
                stroke.removeAnimation(forKey: key)
            }
        }
    }

    private static func bar(at index: Int, height barHeight: Double) -> CGPath {
        let x = 2 + Double(index) * (width - 4) / Double(restingHeights.count - 1)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: x, y: (height - barHeight) / 2))
        path.addLine(to: CGPoint(x: x, y: (height + barHeight) / 2))
        return path
    }

    private func updateColor(animated: Bool) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let foreground = NSColor.labelColor
            let accent = tint.map { NSColor(srgbRed: $0.red, green: $0.green, blue: $0.blue, alpha: 1) }
            for (index, stroke) in strokes.enumerated() {
                let fromCenter = Double(abs(index - 3))
                let color = (accent?.blended(withFraction: 0.30 + 0.10 * (3 - fromCenter), of: foreground)
                             ?? foreground).withAlphaComponent(1 - 0.14 * fromCenter).cgColor
                let previous = stroke.presentation()?.strokeColor ?? stroke.strokeColor
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                stroke.strokeColor = color
                CATransaction.commit()
                if animated, let previous {
                    let transition = CABasicAnimation(keyPath: "strokeColor")
                    transition.fromValue = previous
                    transition.toValue = color
                    transition.duration = 0.48
                    transition.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    stroke.add(transition, forKey: "artworkTint")
                } else {
                    stroke.removeAnimation(forKey: "artworkTint")
                }
            }
        }
    }
}
