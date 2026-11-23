import Foundation
import Testing
@testable import prodline

@Suite("Accent brightness")
struct AccentSliderTests {
    @Test func brightnessRunsFromBlackThroughTheColorToWhite() {
        let hue = 0.33
        #expect(AccentSlider.color(at: hue, light: 0) == AccentSlider.color(at: hue))
        #expect(AccentSlider.color(at: hue, light: 1) == 0xFFFFFF)
        #expect(AccentSlider.color(at: hue, light: -1) == 0x000000)
    }

    @Test func positionFindsTheSliderSpotAgain() {
        for (hue, light) in [(0.1, 0.0), (0.6, 0.5), (0.85, -0.45)] {
            let p = AccentSlider.position(of: AccentSlider.color(at: hue, light: light), hue: 0)
            #expect(abs(p.light - light) < 0.03)
            #expect(abs(p.hue - hue) < 0.02)
        }
    }

    @Test func greysKeepTheHueAlreadyPicked() {
        #expect(AccentSlider.position(of: 0xFFFFFF, hue: 0.42).hue == 0.42)
        #expect(AccentSlider.position(of: 0x000000, hue: 0.42) == (hue: 0.42, light: -1))
    }

    @Test func nearWhiteMarksStayVisible() {
        #expect(Accent(hex: 0xFFFFFF).isNearWhite)
        #expect(!Accent(hex: 0x58CC02).isNearWhite)
    }
}
