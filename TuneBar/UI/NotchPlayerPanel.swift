import AppKit
import SwiftUI

struct NotchPlacement: Equatable {
    static let panelSize = CGSize(width: 314, height: 128)
    let trigger: CGRect
    let panel: CGRect

    init?(screen: CGRect, visible: CGRect, topInset: CGFloat, left: CGRect?, right: CGRect?) {
        guard topInset > 0, let left, let right, !left.isEmpty, !right.isEmpty,
              right.minX > left.maxX else { return nil }
        let safeTop = screen.maxY - topInset
        // Suppress hover when the menu bar is hidden and its area belongs to the active Space.
        guard visible.maxY <= safeTop + 2 else { return nil }
        let center = (left.maxX + right.minX) / 2
        let reachBelow: CGFloat = 36
        trigger = CGRect(x: left.maxX - 4, y: safeTop - reachBelow,
                         width: right.minX - left.maxX + 8, height: topInset + reachBelow)
        panel = PlayerPlacement.frame(
            leadingX: center - Self.panelSize.width / 2, top: min(visible.maxY, safeTop) - 6,
            size: Self.panelSize, visibleFrame: visible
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
    private var window: Window?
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
        hide()
        updateSampling()
    }

    private func updateSampling() {
        guard isEnabled, trackReady, !clickPlayerOpen, sessionAvailable, displaysAwake,
              NSScreen.screens.contains(where: { $0.safeAreaInsets.top > 0 }) else {
            timer?.invalidate()
            timer = nil
            hide()
            return
        }
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.samplePointer() }
        }
        self.timer = timer
        timer.tolerance = 0.02
        RunLoop.main.add(timer, forMode: .common)
    }

    private func samplePointer() {
        let pointer = NSEvent.mouseLocation
        movePointer(to: pointer, over: Self.placement(at: pointer), at: .now)
    }

    func movePointer(to pointer: CGPoint, over target: @autoclosure () -> NotchPlacement?, at now: ContinuousClock.Instant) {
        if let shownAt {
            if shownAt.trigger.contains(pointer) || shownAt.panel.contains(pointer) {
                leftAt = nil
            } else if let leftAt {
                if leftAt.duration(to: now) >= .milliseconds(350) { hide() }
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
            if pending.enteredAt.duration(to: now) >= .milliseconds(200) { show(at: placement) }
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
        guard let content = content?() else { return }
        let window = Window(contentRect: placement.panel, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: content
            .environment(\.colorScheme, .dark)
            .background(.black, in: RoundedRectangle(cornerRadius: 19))
            .clipShape(RoundedRectangle(cornerRadius: 19)))
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.level = .floating
        window.animationBehavior = .none
        window.collectionBehavior = [.moveToActiveSpace, .transient, .fullScreenNone, .canJoinAllApplications]
        window.isReleasedWhenClosed = false
        window.becomesKeyOnlyIfNeeded = true
        window.onEscape = { [weak self] in self?.resetContext() }
        self.window = window
        shownAt = placement
        pending = nil
        window.setFrame(placement.panel, display: true)
        window.orderFrontRegardless()
        onVisibilityChange(true)
    }

    private func hide() {
        pending = nil
        leftAt = nil
        shownAt = nil
        guard let window else { return }
        self.window = nil
        window.close()
        onVisibilityChange(false)
    }
}
