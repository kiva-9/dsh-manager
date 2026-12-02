import AppKit
import XCTest
@testable import DSHManagerUI

final class ThemeDesignTokensTests: XCTestCase {
    func testMotionTokensRespectReducedMotion() {
        XCTAssertEqual(DesignTokens.Motion.duration(0.22, reduceMotion: false), 0.22)
        XCTAssertEqual(DesignTokens.Motion.duration(0.22, reduceMotion: true), 0.06)
        XCTAssertNotNil(DesignTokens.Motion.animation(0.18, reduceMotion: false))
        XCTAssertNotNil(DesignTokens.Motion.animation(0.18, reduceMotion: true))
    }

    func testDensityAndShadowTokensMeetContract() {
        XCTAssertEqual(DesignTokens.Spacing.minimumHitTarget, 44)
        XCTAssertEqual(DesignTokens.Spacing.popoverWidth, 360)
        XCTAssertEqual(DesignTokens.Spacing.popoverMaxHeight, 600)
        XCTAssertGreaterThan(DesignTokens.Shadow.popover.radius, 0)
        XCTAssertGreaterThan(DesignTokens.Shadow.popover.y, 0)
        XCTAssertGreaterThan(DesignTokens.Shadow.sheet.radius, DesignTokens.Shadow.popover.radius)
    }

    @MainActor
    func testDynamicStatusColorHasDistinctLightAndDarkValues() throws {
        let light = try resolvedRGB(NSColor.dshStatusReady, appearance: .aqua)
        let dark = try resolvedRGB(NSColor.dshStatusReady, appearance: .darkAqua)
        XCTAssertNotEqual(light, dark)
        XCTAssertTrue(light.allSatisfy { $0 >= 0 && $0 <= 1 })
        XCTAssertTrue(dark.allSatisfy { $0 >= 0 && $0 <= 1 })
    }

    @MainActor
    private func resolvedRGB(_ color: NSColor, appearance name: NSAppearance.Name) throws -> [CGFloat] {
        let appearance = try XCTUnwrap(NSAppearance(named: name))
        var components: [CGFloat] = []
        appearance.performAsCurrentDrawingAppearance {
            let resolved = color.usingColorSpace(.sRGB)
            components = [
                resolved?.redComponent ?? -1,
                resolved?.greenComponent ?? -1,
                resolved?.blueComponent ?? -1,
                resolved?.alphaComponent ?? -1
            ]
        }
        return components
    }
}
