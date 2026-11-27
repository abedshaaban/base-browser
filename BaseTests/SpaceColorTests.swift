import Foundation
import SwiftUI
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

    @Test func iconsOnAPaleColorAreDark() {
        for hex in ["#7C5CFF", "#3A86FF", "#FF4FA3", "#101828"] {
            #expect(Color.onSpaceColor(hex) == .white, "\(hex)")
        }
        for hex in SpacePalette.pastels + ["#FFFFFF"] {
            #expect(Color.onSpaceColor(hex) != .white, "\(hex)")
        }
    }

    @Test func aColorCoveringTheSidebarIsNotUsedForAccents() {
        // The usual light wash: the space's color still marks its icon and the loading bar.
        let usual = SpaceTint.look(colorHex: "#7C5CFF", intensity: SpaceTint.standard, systemIsDark: false)
        #expect(usual.showsAccent("#7C5CFF"))
        // A themed sidebar, the color stronger than usual: everything is in the text color.
        #expect(!SpaceTint.look(colorHex: "#03BCFF", intensity: 1.2, systemIsDark: true).showsAccent("#03BCFF"))
        // Covered with it, the color is the sidebar's own: the text color marks them instead.
        let covered = SpaceTint.look(colorHex: "#1E8FB0", intensity: 2, systemIsDark: true)
        #expect(!covered.showsAccent("#1E8FB0"))
        // Pale amber on a light sidebar can't be seen either.
        #expect(!SpaceTint.look(colorHex: "#FFE7B8", intensity: SpaceTint.standard, systemIsDark: false).showsAccent("#FFE7B8"))
    }

    @Test func aSpaceCanAskForALightOrDarkSidebar() {
        // A deep color, at the usual tint, in a light system: Dark makes the sidebar dark.
        #expect(SpaceTint.look(colorHex: "#3B2A8C", intensity: 1, systemIsDark: false, appearance: .dark).isDark)
        #expect(!SpaceTint.look(colorHex: "#D9D0FF", intensity: 1, systemIsDark: true, appearance: .light).isDark)
        // Asked for, but unreadable on the color: the other one, as in Auto.
        #expect(!SpaceTint.look(colorHex: "#FFE7B8", intensity: 2, systemIsDark: false, appearance: .dark).isDark)
    }

    @Test func lightAndDarkMakeAColorPaleOrDeep() throws {
        let violet = try #require(SpaceColor(hex: "#7C5CFF"))
        #expect(SpaceAppearance.auto.adapted(violet) == violet)
        let pale = SpaceAppearance.light.adapted(violet)
        #expect(abs(pale.lightness - 0.84) < 0.001 && abs(pale.hue - violet.hue) < 0.001)
        #expect(abs(SpaceAppearance.dark.adapted(violet).lightness - 0.3) < 0.001)
        // Greys among the swatches stay as they are.
        #expect(SpaceColorPicker.swatch("#1A1918", in: .light).hex == "#1A1918")
        #expect(SpaceColorPicker.swatch("#7C5CFF", in: .light) == pale)
    }

    @Test func oddValuesInAThemeAreKeptInRange() {
        #expect(SpaceTheme.clampedGrain(3) == 1)
        #expect(SpaceTheme.clampedGrain(-1) == 0)
        #expect(SpaceTheme.clampedGrain(.nan) == 0)
    }
}
