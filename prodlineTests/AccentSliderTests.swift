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

    /// A cream card (NK-Ampel's FDF8EE) keeps its warmth on the page instead of going grey.
    @Test func nearWhiteKeepsItsHueOnThePage() {
        let cream = Accent.pageHex(0xFDF8EE)!
        #expect(cream != 0xAEAEB2)
        let (h, s, b) = Accent.hsb(cream)
        #expect(abs(h - Accent.hsb(0xFDF8EE).h) < 0.02)
        #expect(s >= 0.3 && b < 0.85)
        #expect(Accent(hex: cream).luminance > 0.3 && Accent(hex: cream).luminance < 0.6)
        #expect(Accent.pageHex(0xFFFFFF) == 0xAEAEB2) // no hue to keep
        #expect(Accent.pageHex(0x58CC02) == nil)       // ordinary colors are left alone
    }

    @Test func hsbRoundTrips() {
        for hex in [0xFDF8EE, 0x58CC02, 0xA35CFF, 0xFFC800, 0x1C1C1E, 0xD9902F] {
            let (h, s, b) = Accent.hsb(hex)
            let back = Accent.hex(h: h, s: s, b: b)
            for shift in [16, 8, 0] {
                #expect(abs((back >> shift & 0xFF) - (hex >> shift & 0xFF)) <= 1)
            }
        }
    }
}
