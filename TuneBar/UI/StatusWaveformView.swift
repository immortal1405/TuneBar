import AppKit
import QuartzCore

@MainActor
final class StatusWaveformView: NSView {
    static let width: CGFloat = 22
    static let height: CGFloat = 15
    private let strokes = [CAShapeLayer(), CAShapeLayer()]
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
            stroke.lineJoin = .round
            stroke.lineWidth = index == 0 ? 1.55 : 1.1
            stroke.opacity = index == 0 ? 1 : 0.44
            stroke.path = Self.trace(phase: Double(index), amplitude: index == 0 ? 3.2 : 2.1)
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
                stroke.removeAnimation(forKey: "waveformSettle")
                let pulse = CAKeyframeAnimation(keyPath: "path")
                pulse.values = (0...24).map { frame in
                    Self.trace(phase: Double(frame) / 24 * 2 * .pi + Double(index),
                               amplitude: index == 0 ? 4.1 : 2.6)
                }
                pulse.duration = index == 0 ? 1.1 : 1.5
                pulse.calculationMode = .linear
                pulse.repeatCount = .infinity
                stroke.add(pulse, forKey: key)
            } else if let from = stroke.presentation()?.path,
                      stroke.animation(forKey: key) != nil, playback != nil, !reduceMotion {
                stroke.removeAnimation(forKey: key)
                let settle = CABasicAnimation(keyPath: "path")
                settle.fromValue = from
                settle.toValue = stroke.path
                settle.duration = 0.20
                settle.timingFunction = CAMediaTimingFunction(name: .easeOut)
                stroke.add(settle, forKey: "waveformSettle")
            } else {
                stroke.removeAnimation(forKey: key)
                if reduceMotion || playback == nil { stroke.removeAnimation(forKey: "waveformSettle") }
            }
        }
    }

    private static func trace(phase: Double, amplitude: Double) -> CGPath {
        let path = CGMutablePath()
        for step in 0...32 {
            let fraction = Double(step) / 32
            let envelope = sin(fraction * .pi)
            let main = sin(2.15 * 2 * .pi * fraction - phase)
            let overtone = 0.22 * sin(3.5 * 2 * .pi * fraction + phase)
            let point = CGPoint(x: 1 + fraction * (width - 2),
                                y: height / 2 + amplitude * envelope * (main + overtone))
            if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }

    private func updateColor(animated: Bool) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let foreground = NSColor.labelColor
            let accent = tint.map { NSColor(srgbRed: $0.red, green: $0.green, blue: $0.blue, alpha: 1) }
            let color = (accent?.blended(withFraction: 0.36, of: foreground) ?? foreground).cgColor
            for stroke in strokes {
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
