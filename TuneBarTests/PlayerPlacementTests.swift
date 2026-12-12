import AppKit
import SwiftUI
import Testing
@testable import TuneBar

struct PlayerPlacementTests {
    @Test @MainActor
    func artworkDiscKeepsItsRimWhenRotationStops() throws {
        let context = try #require(CGContext(
            data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let image = try #require(context.makeImage())
        let disc = StatusDiscView()
        disc.setImage(image, trackIsLoaded: true)
        disc.setSpinning(true)
        let picture = try #require(disc.layer?.sublayers?.first)
        #expect(!disc.isHidden)
        #expect(picture.animation(forKey: "discRotation") != nil)
        disc.setSpinning(false)
        #expect(picture.animation(forKey: "discRotation") == nil)
        #expect(disc.layer?.borderWidth == 0.75)

        disc.setImage(nil, trackIsLoaded: true, keepPrevious: true)
        #expect(!disc.isHidden)
        #expect(picture.contents != nil)
        disc.setImage(nil, trackIsLoaded: true)
        #expect(!disc.isHidden)
        #expect(picture.contents == nil)
        disc.setImage(nil, trackIsLoaded: false)
        #expect(disc.isHidden)
    }

    @Test @MainActor
    func statusWaveformStaysVisibleWhenPausedAndStopsPulsing() {
        let waveform = StatusWaveformView()
        waveform.update(.playing, reduceMotion: false)
        #expect(!waveform.isHidden)
        #expect(waveform.layer?.sublayers?.allSatisfy { $0.animation(forKey: "waveformPulse") != nil } == true)

        waveform.update(.paused, reduceMotion: false)
        #expect(!waveform.isHidden)
        #expect(waveform.layer?.sublayers?.allSatisfy { $0.animation(forKey: "waveformPulse") == nil } == true)

        waveform.update(.playing, reduceMotion: true)
        #expect(!waveform.isHidden)
        #expect(waveform.layer?.sublayers?.allSatisfy { $0.animationKeys()?.isEmpty != false } == true)

        waveform.update(nil, reduceMotion: false)
        #expect(waveform.isHidden)
    }

    @Test @MainActor
    func resizingForPlaybackAndAudioOutputKeepsTheStatusAnchor() {
        let display = CGRect(x: 0, y: 0, width: 1_800, height: 1_100)
        let top: CGFloat = 1_074
        let compact = PlayerPlacement.click(leadingX: 1_200, size: PlayerPlacement.standbySize,
                                            visibleFrame: display, menuBarBottom: top)
        let player = PlayerPlacement.click(leadingX: 1_200, size: PlayerPlacement.clickSize,
                                           visibleFrame: display, menuBarBottom: top)
        let outputSize = CGSize(width: player.width, height: player.height + OutputPickerView.height + OutputPickerView.spacing)
        let expanded = PlayerPlacement.click(leadingX: 1_200, size: outputSize, visibleFrame: display, menuBarBottom: top)

        #expect(compact.minX == player.minX && expanded.minX == player.minX)
        #expect(compact.maxY == top && player.maxY == top && expanded.maxY == top)
        #expect(expanded.size == outputSize)
        #expect(compact.height < player.height)
    }

    @Test @MainActor
    func outsideClickDismissesThePanelAndLeavesTheStatusButtonToItsToggle() throws {
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        defer { NSStatusBar.system.removeStatusItem(status) }
        let button = try #require(status.button)
        let window = try #require(button.window)
        let screen = try #require(window.screen)
        let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
        let panel = ClickPlayerPanel()
        var visibility: [Bool] = []
        panel.onVisibilityChange = { visibility.append($0) }
        defer { panel.dismiss() }

        panel.show(under: button, content: Text("TuneBar"))
        try #require(panel.isVisible)
        #expect(visibility == [true])
        panel.dismissForExternalClick(at: CGPoint(x: anchor.midX, y: anchor.midY))
        #expect(panel.isVisible)
        panel.dismissForExternalClick(at: CGPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY))
        #expect(!panel.isVisible)
        #expect(visibility == [true, false])
    }

    @Test
    func pointerActivationRecoversWhenTheStatusButtonFrameIsDisplaced() {
        let button = CGRect(x: 1160, y: 1074, width: 60, height: 38)
        let disc = CGRect(x: 1167, y: 1083, width: 20, height: 20)
        #expect(PlayerPlacement.iconLeadingX(for: disc, in: button, activationPoint: nil) == 1167)
        #expect(PlayerPlacement.iconLeadingX(for: disc, in: button, activationPoint: CGPoint(x: 1211, y: 1092)) == 1167)
        #expect(PlayerPlacement.iconLeadingX(for: disc, in: button, activationPoint: CGPoint(x: 1284, y: 1092)) == 1261)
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
        #expect(placement.trigger.contains(CGPoint(x: -855, y: screen.maxY - 1)))
        #expect(!placement.trigger.contains(CGPoint(x: -855, y: screen.maxY - 37.5 - 1)))
        #expect(!placement.trigger.contains(CGPoint(x: left.maxX - 10, y: screen.maxY - 1)))
        #expect(placement.panel.midX == placement.trigger.midX)
        #expect(placement.trigger.intersects(placement.panel))
        #expect(placement.panel.maxY == screen.maxY)
        #expect(placement.windowFrame.maxY > screen.maxY)
        #expect(placement.windowFrame.minY == placement.panel.minY)
        #expect(placement.panel.maxY - placement.topInset == left.minY)
        #expect(screen.contains(placement.panel))
        #expect(NotchPlacement(screen: screen, visible: screen, topInset: 37.5, left: left, right: right) == nil)
        #expect(NotchPlacement(screen: screen, visible: visible, topInset: 0, left: nil, right: nil) == nil)
    }

    @Test
    func collapsedNotchSurfaceDrawsNoPixels() {
        let bounds = CGRect(x: 0, y: 0, width: 348, height: 167)
        #expect(NotchSurface(reveal: 0).path(in: bounds).isEmpty)
        #expect(NotchSurface(reveal: 0.5).path(in: bounds).boundingRect.height == bounds.height / 2)
        #expect(NotchSurface(reveal: 1).path(in: bounds).boundingRect == bounds)
    }
}
