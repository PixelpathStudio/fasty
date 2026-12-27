import CoreGraphics
import CoreText
@testable import FastyMac
import FastyPlatform
import Foundation
import Testing

/// Apple's text recognition on a rendered image: the words, and where they are in global points.
@Suite("Text recognition")
struct VisionTextReaderTests {
    /// 800×200 pixels (a 400×100 point region at 2x), white, with one line near the top left.
    static func image(_ text: String) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: 800, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 800, height: 200))
        let font = CTFontCreateWithName("Helvetica" as CFString, 44, nil)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: CGColor(red: 0, green: 0, blue: 0, alpha: 1)]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
        // Core Graphics draws from the bottom left: y = 140 puts the line in the top third.
        ctx.textPosition = CGPoint(x: 40, y: 140)
        CTLineDraw(line, ctx)
        return ctx.makeImage()
    }

    @Test func readsTheWordsAndPlacesThemFromTheTop() throws {
        let img = try #require(Self.image("Untitled document"))
        let region = CGRect(x: 100, y: 50, width: 400, height: 100)
        let seen = try #require(VisionTextReader.recognise(img, covering: region, accurate: true))
        let hit = try #require(seen.first { $0.text.localizedCaseInsensitiveContains("Untitled document") })
        #expect(region.contains(hit.frame.center))
        // Drawn in the top third of the image, so near the top of the region in global points.
        #expect(hit.frame.midY < region.midY)
        #expect(hit.frame.minX < region.minX + 60)
    }

    @Test func aBlankImageHasNoText() throws {
        let img = try #require(Self.image(""))
        let seen = try #require(VisionTextReader.recognise(img, covering: CGRect(x: 0, y: 0, width: 400, height: 100), accurate: false))
        #expect(seen.isEmpty)
    }
}
