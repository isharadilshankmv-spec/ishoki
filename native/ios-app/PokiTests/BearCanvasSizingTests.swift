import QuartzCore
import SwiftUI
import XCTest
@testable import Poki

@MainActor
@Observable
private final class PortraitSizing {
    var side: CGFloat = 80
    var scale: CGFloat = 2
}

@MainActor
private struct SizingPortrait: View {
    var sizing: PortraitSizing

    var body: some View {
        ModelBear(act: .ready, side: sizing.side, live: false) { Color.clear }
            .frame(width: sizing.side, height: sizing.side)
            .environment(\.displayScale, sizing.scale)
            .environment(\.bearOutfitPreview, true)
    }
}

@MainActor
final class BearCanvasSizingTests: XCTestCase {
    func testExistingCanvasUpdatesResolutionWhenPortraitSizeOrDisplayScaleChanges() async throws {
        try XCTSkipIf(Bundle.main.url(forResource: "PokiBear", withExtension: "usdz") == nil,
                      "Ishoki ships no 3D bear (Poki/Bear/BearAssets.md); the flat pictures show instead")
        try XCTSkipIf(UIAccessibility.isReduceMotionEnabled,
                      "The bare bear intentionally has no Metal canvas with Reduce Motion enabled")
        let sizing = PortraitSizing()
        let host = TestWindowHost()
        defer { host.hide() }
        let window = try host.show(SizingPortrait(sizing: sizing), accessibilityEnabled: false)

        func canvas(in view: UIView) -> UIView? {
            if view.layer is CAMetalLayer { return view }
            return view.subviews.lazy.compactMap { canvas(in: $0) }.first
        }
        await TestWindowHost.settleAsync(for: 20) { canvas(in: window) != nil || BearModel.shared.failed }
        let original = try XCTUnwrap(canvas(in: window), "The bundled bear must create its actual Metal canvas")
        let layer = try XCTUnwrap(original.layer as? CAMetalLayer)
        XCTAssertEqual(layer.drawableSize, CGSize(width: 160, height: 160))

        for (side, scale) in [(CGFloat(176), CGFloat(2)), (144, 3), (80, 2)] {
            sizing.side = side
            sizing.scale = scale
            let expected = CGSize(width: side * scale, height: side * scale)
            await TestWindowHost.settleAsync { layer.drawableSize == expected }
            XCTAssertTrue(canvas(in: window) === original, "Resizing should preserve the existing canvas")
            XCTAssertEqual(layer.drawableSize, expected)
        }
    }
}
