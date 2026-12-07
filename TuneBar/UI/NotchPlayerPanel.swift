import AppKit
import Observation
import SwiftUI

struct NotchPlacement: Equatable {
    static let panelSize = CGSize(width: 314, height: 128)
    static let shoulderWidth: CGFloat = 17
    static let topBleed: CGFloat = 1
    let trigger: CGRect
    let panel: CGRect
    let topInset: CGFloat

    var windowFrame: CGRect {
        CGRect(x: panel.minX, y: panel.minY, width: panel.width, height: panel.height + Self.topBleed)
    }

    init?(screen: CGRect, visible: CGRect, topInset: CGFloat, left: CGRect?, right: CGRect?) {
        guard topInset > 0, let left, let right, !left.isEmpty, !right.isEmpty,
              right.minX > left.maxX else { return nil }
        let safeTop = screen.maxY - topInset
        // Suppress hover when the menu bar is hidden and its area belongs to the active Space.
        guard visible.maxY <= safeTop + 2 else { return nil }
        let center = (left.maxX + right.minX) / 2
        self.topInset = topInset
        let notchWidth = right.minX - left.maxX
        let windowWidth = Self.panelSize.width + 2 * Self.shoulderWidth
        trigger = CGRect(x: left.maxX, y: safeTop, width: notchWidth, height: topInset)
        panel = PlayerPlacement.frame(
            leadingX: center - windowWidth / 2, top: screen.maxY,
            size: CGSize(width: windowWidth, height: Self.panelSize.height + topInset),
            visibleFrame: visible
        )
    }
}

enum PlayerPreferences {
    static let notchHoverKey = "notchHoverEnabled"
}

@MainActor
final class NotchPlayerPanel {
    private final class Window: NSPanel {
        override var canBecomeKey: Bool { true }
        var onEscape: (() -> Void)?

        override func keyDown(with event: NSEvent) {
            if event.keyCode == 53 {
                onEscape?()
            } else {
                super.keyDown(with: event)
            }
        }
    }

    private var timer: Timer?
    private var lastPointer: CGPoint?
    private var window: Window?
    private var windowPlacement: NotchPlacement?
    private var reveal: NotchReveal?
    private var closingTask: Task<Void, Never>?
    private var pending: (placement: NotchPlacement, enteredAt: ContinuousClock.Instant)?
    private var shownAt: NotchPlacement?
    private var leftAt: ContinuousClock.Instant?
    private var blockedUntilExit = false
    private var clickPlayerOpen = false
    private var trackReady = false
    private var sessionAvailable = true
    private var displaysAwake = true
    var isEnabled = UserDefaults.standard.object(forKey: PlayerPreferences.notchHoverKey) as? Bool ?? true {
        didSet { updateSampling() }
    }
    var onVisibilityChange: (Bool) -> Void = { _ in }
    var content: (() -> PlayerView?)?
    var isVisible: Bool { shownAt != nil }

    func setTrackReady(_ ready: Bool) {
        trackReady = ready
        updateSampling()
    }

    func setClickPlayerOpen(_ open: Bool) {
        clickPlayerOpen = open
        updateSampling()
    }

    func setSessionAvailable(_ available: Bool) {
        sessionAvailable = available
        updateSampling()
    }

    func setDisplaysAwake(_ awake: Bool) {
        displaysAwake = awake
        updateSampling()
    }

    func resetContext() {
        blockedUntilExit = true
        lastPointer = nil
        hide()
        updateSampling()
    }

    private func updateSampling() {
        guard isEnabled, trackReady, !clickPlayerOpen, sessionAvailable, displaysAwake,
              NSScreen.screens.contains(where: { $0.safeAreaInsets.top > 0 }) else {
            timer?.invalidate()
            timer = nil
            lastPointer = nil
            hide()
            return
        }
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.016, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.samplePointer() }
        }
        self.timer = timer
        timer.tolerance = 0.002
        RunLoop.main.add(timer, forMode: .common)
        samplePointer()
    }

    private func samplePointer() {
        let pointer = NSEvent.mouseLocation
        guard pointer != lastPointer || pending != nil || leftAt != nil else { return }
        lastPointer = pointer
        movePointer(to: pointer, over: Self.placement(at: pointer), at: .now)
    }

    func movePointer(to pointer: CGPoint, over target: @autoclosure () -> NotchPlacement?, at now: ContinuousClock.Instant) {
        if let shownAt {
            if shownAt.trigger.contains(pointer) || shownAt.panel.contains(pointer) {
                leftAt = nil
            } else if let leftAt {
                if leftAt.duration(to: now) >= .milliseconds(110) { hide(animated: true) }
            } else {
                leftAt = now
            }
            return
        }

        guard let placement = target(), placement.trigger.contains(pointer) else {
            pending = nil
            blockedUntilExit = false
            return
        }
        guard !blockedUntilExit else { return }
        if let pending, pending.placement == placement {
            if pending.enteredAt.duration(to: now) >= .milliseconds(30) { show(at: placement) }
        } else {
            pending = (placement, now)
        }
    }

    private static func placement(at pointer: CGPoint) -> NotchPlacement? {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) else { return nil }
        return NotchPlacement(
            screen: screen.frame, visible: screen.visibleFrame, topInset: screen.safeAreaInsets.top,
            left: screen.auxiliaryTopLeftArea, right: screen.auxiliaryTopRightArea
        )
    }

    private func show(at placement: NotchPlacement) {
        if let window, windowPlacement == placement, let reveal {
            closingTask?.cancel()
            closingTask = nil
            window.ignoresMouseEvents = false
            reveal.isOpen = true
            shownAt = placement
            pending = nil
            onVisibilityChange(true)
            return
        }
        guard let content = content?() else { return }
        closeWindow()
        let reveal = NotchReveal()
        let window = Window(contentRect: placement.windowFrame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        let host = NSHostingView(rootView: NotchPresentation(content: content, placement: placement, reveal: reveal))
        host.sizingOptions = []
        window.contentView = host
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.level = .popUpMenu
        window.animationBehavior = .none
        window.collectionBehavior = [.moveToActiveSpace, .transient, .fullScreenNone, .canJoinAllApplications]
        window.isReleasedWhenClosed = false
        window.becomesKeyOnlyIfNeeded = true
        window.onEscape = { [weak self] in self?.resetContext() }
        self.window = window
        self.windowPlacement = placement
        self.reveal = reveal
        shownAt = placement
        pending = nil
        window.setFrame(placement.windowFrame, display: true)
        window.orderFrontRegardless()
        onVisibilityChange(true)
    }

    private func hide(animated: Bool = false) {
        pending = nil
        leftAt = nil
        let wasShown = shownAt != nil
        shownAt = nil
        guard let window else { return }
        if wasShown { onVisibilityChange(false) }
        if animated, let reveal, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            window.ignoresMouseEvents = true
            reveal.isOpen = false
            closingTask = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(190)) } catch { return }
                self?.closeWindow()
            }
        } else {
            closeWindow()
        }
    }

    private func closeWindow() {
        closingTask?.cancel()
        closingTask = nil
        window?.close()
        window = nil
        windowPlacement = nil
        reveal = nil
    }
}

@MainActor @Observable
private final class NotchReveal {
    var isOpen = true
}

private struct NotchPresentation: View {
    private static let surfaceBlack = Color(nsColor: NSColor(deviceRed: 0, green: 0, blue: 0, alpha: 1))
    let content: PlayerView
    let placement: NotchPlacement
    let reveal: NotchReveal
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var ready = false

    var body: some View {
        let contentLift = min(5, placement.topInset)
        let visible = reveal.isOpen && (ready || reduceMotion)
        content
            .offset(y: visible ? 0 : -12)
            .opacity(visible ? 1 : 0)
            .padding(.top, placement.topInset - contentLift + NotchPlacement.topBleed)
            .padding(.bottom, contentLift)
            .padding(.horizontal, NotchPlacement.shoulderWidth)
            .environment(\.colorScheme, .dark)
            .background(Self.surfaceBlack)
            .clipShape(NotchSurface(reveal: visible ? 1 : 0))
            .animation(reduceMotion ? nil : .easeOut(duration: reveal.isOpen ? 0.18 : 0.16), value: visible)
            .task {
                guard !reduceMotion else { ready = true; return }
                do { try await Task.sleep(for: .milliseconds(10)) } catch { return }
                ready = true
            }
    }
}

struct NotchSurface: Shape {
    var reveal: CGFloat

    var animatableData: CGFloat {
        get { reveal }
        set { reveal = newValue }
    }

    func path(in bounds: CGRect) -> Path {
        let height = bounds.height * min(1, max(0, reveal))
        guard height > NotchPlacement.topBleed else { return Path() }
        let rect = CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: height)
        let shoulderWidth = NotchPlacement.shoulderWidth
        let left = rect.minX + shoulderWidth
        let right = rect.maxX - shoulderWidth
        let shoulder = rect.minY + min(20, height * 0.55)
        let radius = max(0, min(33, rect.maxY - shoulder))
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: right, y: shoulder),
                          control: CGPoint(x: right, y: rect.minY + 1))
        path.addLine(to: CGPoint(x: right, y: rect.maxY - radius))
        path.addQuadCurve(to: CGPoint(x: right - radius, y: rect.maxY),
                          control: CGPoint(x: right, y: rect.maxY))
        path.addLine(to: CGPoint(x: left + radius, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: left, y: rect.maxY - radius),
                          control: CGPoint(x: left, y: rect.maxY))
        path.addLine(to: CGPoint(x: left, y: shoulder))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.minY),
                          control: CGPoint(x: left, y: rect.minY + 1))
        path.closeSubpath()
        return path
    }
}
