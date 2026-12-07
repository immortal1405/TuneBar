import AppKit
import SwiftUI
import Testing
@testable import TuneBar

struct PlayerPlacementTests {
    @Test @MainActor
    func outsideClickDismissesThePanelAndLeavesTheStatusButtonToItsToggle() throws {
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        defer { NSStatusBar.system.removeStatusItem(status) }
        let button = try #require(status.button)
        let window = try #require(button.window)
        let screen = try #require(window.screen)
        let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
        let panel = ClickPlayerPanel()
        defer { panel.dismiss() }

        panel.show(under: button, content: Text("TuneBar"))
        try #require(panel.isVisible)
        #expect(button.cell?.isHighlighted == true)
        panel.dismissForExternalClick(at: CGPoint(x: anchor.midX, y: anchor.midY))
        #expect(panel.isVisible)
        panel.dismissForExternalClick(at: CGPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY))
        #expect(!panel.isVisible)
        #expect(button.cell?.isHighlighted == false)
    }

    @Test
    func pointerActivationRecoversWhenTheStatusButtonFrameIsDisplaced() {
        let button = CGRect(x: 1160, y: 1074, width: 24, height: 38)
        #expect(PlayerPlacement.iconLeadingX(for: button, imageWidth: 18, activationPoint: nil) == 1163)
        #expect(PlayerPlacement.iconLeadingX(for: button, imageWidth: 18, activationPoint: CGPoint(x: 1164, y: 1092)) == 1163)
        #expect(PlayerPlacement.iconLeadingX(for: button, imageWidth: 18, activationPoint: CGPoint(x: 1284, y: 1092)) == 1275)
    }

    @Test
    func clickPanelUsesTheAnchorDisplayAndClampsToItsEdge() {
        let size = CGSize(width: 330, height: 174)
        let display = CGRect(x: -1200, y: 180, width: 1200, height: 800)
        let aligned = PlayerPlacement.click(leadingX: -600, size: size, visibleFrame: display, menuBarBottom: 951)
        let right = PlayerPlacement.click(leadingX: -15, size: size, visibleFrame: display, menuBarBottom: 951)

        #expect(aligned.minX == -600)
        #expect(aligned.maxY == 951)
        #expect(right.maxX == -6)
        #expect(display.contains(right))
    }

    @Test
    func clickPanelClearsAnAutoHiddenMenuBar() {
        let display = CGRect(x: 0, y: 0, width: 1710, height: 1112)
        let frame = PlayerPlacement.click(
            leadingX: 1180, size: CGSize(width: 330, height: 174),
            visibleFrame: display, menuBarBottom: 1075
        )
        #expect(frame.minX == 1180)
        #expect(frame.maxY == 1075)
    }

    @Test
    func notchTriggerOverlapsThePanelOnAnOffsetDisplay() throws {
        let screen = CGRect(x: -1710, y: 120, width: 1710, height: 1112)
        let visible = CGRect(x: -1710, y: 120, width: 1710, height: 1074)
        let left = CGRect(x: -1710, y: 1194.5, width: 751, height: 37.5)
        let right = CGRect(x: -751, y: 1194.5, width: 751, height: 37.5)
        let placement = try #require(NotchPlacement(screen: screen, visible: visible, topInset: 37.5, left: left, right: right))

        #expect(placement.trigger.midX == -855)
        #expect(placement.panel.midX == placement.trigger.midX)
        #expect(placement.trigger.intersects(placement.panel))
        #expect(visible.contains(placement.panel))
        #expect(NotchPlacement(screen: screen, visible: screen, topInset: 37.5, left: left, right: right) == nil)
        #expect(NotchPlacement(screen: screen, visible: visible, topInset: 0, left: nil, right: nil) == nil)
    }
}
