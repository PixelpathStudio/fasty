import AppKit
import SwiftUI
import Testing
@testable import FastyUI

@Suite("The round icon is the opposite of the appearance")
@MainActor
struct PuckColourTests {
    /// The colour at the icon's edge, inside the border, where only the circle shows.
    func edge(_ scheme: ColorScheme) -> (r: Double, g: Double, b: Double)? {
        let model = AppModel(settings: AppSettings())
        let view = FastyPuck(model: model, hovering: false)
            .environment(\.colorScheme, scheme)
            .padding(8)
            .background(scheme == .dark ? Color.black : Color.white)
        let r = ImageRenderer(content: view)
        r.scale = 2
        guard let cg = r.cgImage, let rep = Optional(NSBitmapImageRep(cgImage: cg)) else { return nil }
        // 8 pt padding + 5 pt into the circle, on its horizontal middle.
        guard let c = rep.colorAt(x: Int((8 + 5) * 2), y: Int((8 + FastyPuck.size / 2) * 2))?.usingColorSpace(.deviceRGB) else { return nil }
        return (Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent))
    }

    @Test func blackInLightModeWhiteInDarkMode() throws {
        let light = try #require(edge(.light))
        let dark = try #require(edge(.dark))
        #expect(light.r < 0.15 && light.g < 0.15 && light.b < 0.15, "light mode circle: \(light)")
        #expect(dark.r > 0.9 && dark.g > 0.9 && dark.b > 0.9, "dark mode circle: \(dark)")
    }

    @Test func faceSchemeIsTheOpposite() {
        #expect(FastyPuck.faceScheme(for: .light) == .dark)
        #expect(FastyPuck.faceScheme(for: .dark) == .light)
    }
}
