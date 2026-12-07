import AppKit
import QuartzCore

@MainActor
final class StatusWaveformView: NSView {
    static let width: CGFloat = 13
    static let height: CGFloat = 14
    private let bars = [5.0, 11.0, 8.0, 5.0].map { height -> CALayer in
        let bar = CALayer()
        bar.bounds = CGRect(x: 0, y: 0, width: 1.7, height: height)
        bar.cornerRadius = 0.85
        return bar
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        isHidden = true
        setAccessibilityElement(false)
        for (index, bar) in bars.enumerated() {
            bar.position = CGPoint(x: 1.1 + Double(index) * 3.6, y: Self.height / 2)
            layer?.addSublayer(bar)
        }
        updateColor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Status waveform is created in code.") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColor()
    }

    func update(_ playback: PlaybackState?, reduceMotion: Bool) {
        isHidden = playback == nil
        layer?.opacity = playback == .playing ? 0.9 : 0.65
        for (index, bar) in bars.enumerated() {
            let key = "waveformPulse"
            if playback == .playing && !reduceMotion {
                guard bar.animation(forKey: key) == nil else { continue }
                let pulse = CABasicAnimation(keyPath: "transform.scale.y")
                pulse.fromValue = 0.42
                pulse.toValue = 1
                pulse.duration = 0.28 + Double(index % 3) * 0.09
                pulse.beginTime = CACurrentMediaTime() + Double(index) * 0.07
                pulse.autoreverses = true
                pulse.repeatCount = .infinity
                pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                bar.add(pulse, forKey: key)
            } else {
                bar.removeAnimation(forKey: key)
            }
        }
    }

    private func updateColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let color = NSColor.labelColor.cgColor
            for bar in bars { bar.backgroundColor = color }
        }
    }
}
