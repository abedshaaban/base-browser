import Foundation
import Testing
@testable import Base

/// A space's color: any color, picked as hue, saturation and brightness and saved as hex.
struct SpaceColorTests {
    @Test func hexReadsAsHueSaturationAndBrightness() throws {
        let red = try #require(SpaceColor(hex: "#FF0000"))
        #expect(red == SpaceColor(hue: 0, saturation: 1, brightness: 1))
        let blue = try #require(SpaceColor(hex: "0000ff"))
        #expect(abs(blue.hue - 2.0 / 3) < 0.0001)
        let grey = try #require(SpaceColor(hex: "#808080"))
        #expect(grey.saturation == 0)
        #expect(SpaceColor(hex: "#000000")?.brightness == 0)
    }

    @Test func everyPresetAndOtherColorsComeBackTheSame() {
        for hex in SpacePalette.colors + ["#000000", "#FFFFFF", "#123456", "#FEDCBA", "#00FF7F", "#4A4458"] {
            #expect(SpaceColor(hex: hex)?.hex == hex, "\(hex)")
        }
    }

    @Test func picksAreKeptInRange() {
        let color = SpaceColor(hue: 1.4, saturation: -0.2, brightness: .nan)
        #expect(color.hue == 1)
        #expect(color.saturation == 0)
        #expect(color.brightness == 0)
        // A hue of 1 is red again, as 0 is.
        #expect(SpaceColor(hue: 1, saturation: 1, brightness: 1).hex == "#FF0000")
    }

    @Test func typedHexIsReadLeniently() {
        #expect(SpaceColor.normalizedHex("#7c5cff") == "#7C5CFF")
        #expect(SpaceColor.normalizedHex(" 7C5CFF ") == "#7C5CFF")
        #expect(SpaceColor.normalizedHex("#f80") == "#FF8800")
        for wrong in ["", "#", "#12345", "#1234567", "#GGGGGG", "red", "#12 456"] {
            #expect(SpaceColor.normalizedHex(wrong) == nil, "\(wrong)")
        }
    }

    @Test func tintIntensityIsSavedOnlyWhenChanged() {
        let store = TestSupport.makeStore()
        let space = store.activeSpace
        #expect(space.tintIntensity == SpaceTint.standard)
        #expect(space.record.tintIntensity == nil)
        store.updateSpace(space) {
            $0.colorHex = "#123456"
            $0.tintIntensity = 1.6
        }
        #expect(space.record.tintIntensity == 1.6)
    }

    @Test func aCustomColorAndIntensitySurviveARelaunch() {
        let stateURL = TestSupport.temporaryDirectory().appending(path: "state.json")
        let store = TestSupport.makeStore(stateURL: stateURL)
        store.updateSpace(store.activeSpace) {
            $0.colorHex = "#123456"
            $0.tintIntensity = 1.6
        }
        store.saveNow()
        let restored = TestSupport.makeStore(stateURL: stateURL).activeSpace
        #expect(restored.colorHex == "#123456")
        #expect(restored.tintIntensity == 1.6)
    }

    @Test func intensityIsKeptInRange() {
        #expect(SpaceTint.clamped(5) == 2)
        #expect(SpaceTint.clamped(-1) == 0)
        #expect(SpaceTint.clamped(.infinity) == SpaceTint.standard)
    }

    @Test func lightnessReachesPaleAndDeepColors() {
        let pale = SpaceColor(hue: 0, hslSaturation: 1, lightness: 0.9)
        #expect(pale.hex == "#FFCCCC")
        let deep = SpaceColor(hue: 0, hslSaturation: 1, lightness: 0.25)
        #expect(deep.hex == "#800000")
        #expect(SpaceColor(hue: 0, hslSaturation: 1, lightness: 0.5).hex == "#FF0000")
        // And reads back the same way.
        #expect(abs(pale.lightness - 0.9) < 0.0001)
        #expect(abs(pale.hslSaturation - 1) < 0.0001)
        #expect(abs(deep.lightness - 0.25) < 0.0001)
    }

    @Test func luminanceRunsFromBlackToWhite() throws {
        #expect(try #require(SpaceColor(hex: "#000000")).luminance == 0)
        #expect(abs(try #require(SpaceColor(hex: "#FFFFFF")).luminance - 1) < 0.0001)
        #expect(try #require(SpaceColor(hex: "#FFE4EC")).luminance > 0.8)
    }

    @Test func theUsualTintKeepsTheSystemAppearance() {
        for hex in SpacePalette.colors + ["#FFE4EC", "#101828"] {
            for systemIsDark in [false, true] {
                let look = SpaceTint.look(colorHex: hex, intensity: SpaceTint.standard, systemIsDark: systemIsDark)
                #expect(look.isDark == systemIsDark, "\(hex) dark: \(systemIsDark)")
            }
        }
    }

    @Test func aStrongPaleColorMakesTheSidebarLightEvenInDarkMode() {
        let look = SpaceTint.look(colorHex: "#FFE4EC", intensity: 2, systemIsDark: true)
        #expect(look.opacity == SpaceTint.fullOpacity)
        #expect(!look.isDark)
        // And a strong deep one makes it dark in light mode.
        #expect(SpaceTint.look(colorHex: "#101828", intensity: 2, systemIsDark: false).isDark)
    }

    @Test func intensityScalesTheTint() {
        #expect(SpaceTint.look(colorHex: "#7C5CFF", intensity: 0, systemIsDark: false).opacity == 0)
        #expect(SpaceTint.look(colorHex: "#7C5CFF", intensity: 1, systemIsDark: false).opacity == SpaceTint.usualOpacity.light)
        #expect(SpaceTint.look(colorHex: "#7C5CFF", intensity: 1, systemIsDark: true).opacity == SpaceTint.usualOpacity.dark)
    }
}
