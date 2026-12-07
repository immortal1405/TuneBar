import Foundation
import Testing
@testable import TuneBar

struct PlayerPlacementTests {
    @Test
    func clickPanelUsesTheAnchorDisplayAndClampsToItsEdge() {
        let size = CGSize(width: 330, height: 174)
        let display = CGRect(x: -1200, y: 180, width: 1200, height: 800)
        let centered = PlayerPlacement.click(centerX: -600, size: size, visibleFrame: display, menuBarBottom: 951)
        let right = PlayerPlacement.click(centerX: -15, size: size, visibleFrame: display, menuBarBottom: 951)

        #expect(centered.midX == -600)
        #expect(centered.maxY == 945)
        #expect(right.maxX == -6)
        #expect(display.contains(right))
    }

    @Test
    func clickPanelClearsAnAutoHiddenMenuBar() {
        let display = CGRect(x: 0, y: 0, width: 1710, height: 1112)
        let frame = PlayerPlacement.click(
            centerX: 1180, size: CGSize(width: 330, height: 174),
            visibleFrame: display, menuBarBottom: 1075
        )
        #expect(frame.midX == 1180)
        #expect(frame.maxY == 1069)
    }
}
