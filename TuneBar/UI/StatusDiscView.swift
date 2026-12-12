import AppKit
import QuartzCore

@MainActor
final class StatusDiscView: NSView {
    static let diameter: CGFloat = 20
    private let picture = CALayer()
    private let spindle = CALayer()
    private var displayedImage: CGImage?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        isHidden = true
        setAccessibilityElement(false)
        layer?.cornerRadius = Self.diameter / 2
        layer?.borderWidth = 0.75
        layer?.masksToBounds = true
        picture.contentsGravity = .resizeAspectFill
        layer?.addSublayer(picture)
        spindle.cornerRadius = 2
        layer?.addSublayer(spindle)
        updateColor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Status disc is created in code.") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        picture.bounds = bounds
        picture.position = CGPoint(x: bounds.midX, y: bounds.midY)
        spindle.bounds = CGRect(x: 0, y: 0, width: 4, height: 4)
        spindle.position = picture.position
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColor()
    }

    func setImage(_ image: CGImage?, trackIsLoaded: Bool, keepPrevious: Bool = false) {
        let previous = displayedImage
        let image = trackIsLoaded ? (image ?? (keepPrevious ? previous : nil)) : nil
        isHidden = !trackIsLoaded
        spindle.isHidden = image != nil
        guard previous !== image else { return }
        displayedImage = image
        if previous != nil, image != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.22
            fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            picture.add(fade, forKey: "discArtwork")
        }
        picture.contents = image
    }

    func setSpinning(_ spinning: Bool) {
        let animationKey = "discRotation"
        let rotationKey = "transform.rotation.z"
        let existing = picture.animation(forKey: animationKey)
        if spinning && !isHidden && displayedImage != nil {
            guard existing == nil else { return }
            let angle = picture.value(forKeyPath: rotationKey) as? Double ?? 0
            let spin = CABasicAnimation(keyPath: rotationKey)
            spin.fromValue = angle
            spin.toValue = angle + 2 * Double.pi
            spin.duration = 12
            spin.repeatCount = .infinity
            spin.timingFunction = CAMediaTimingFunction(name: .linear)
            picture.add(spin, forKey: animationKey)
        } else if existing != nil {
            let angle = picture.presentation()?.value(forKeyPath: rotationKey) as? Double ?? 0
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            picture.setValue(angle, forKeyPath: rotationKey)
            picture.removeAnimation(forKey: animationKey)
            CATransaction.commit()
        }
    }

    func stopArtworkTransition() {
        picture.removeAnimation(forKey: "discArtwork")
    }

    private func updateColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.38).cgColor
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.16).cgColor
            spindle.backgroundColor = NSColor.labelColor.withAlphaComponent(0.55).cgColor
        }
    }
}
