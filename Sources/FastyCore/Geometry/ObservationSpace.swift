import CoreGraphics
import FastyPlatform
import Foundation

/// The coordinate space the model sees for one observation (plan 5.4).
///
/// The observed display's area in global Quartz points (origin top-left of the main display,
/// y down) is scaled uniformly to fit `maxSize`. Element frames and screenshot pixels share this
/// space, so the model can mix element ids and coordinates. Every conversion goes through here.
/// Where an attached picture sits in the observation's frame (SMART_DESIGN_PLAN 5.3). A picture
/// of one window is a crop: points stay in the display's frame, and this maps a picture pixel to
/// its point exactly.
public struct PictureCrop: Sendable, Equatable {
    /// The picture's top-left pixel, as a point of the observation's frame.
    public var origin: CGPoint
    /// Picture pixels per unit of the observation's frame.
    public var scale: CGFloat
    /// The picture's size in pixels.
    public var size: CGSize

    public init(origin: CGPoint, scale: CGFloat, size: CGSize) {
        self.origin = origin
        self.scale = scale
        self.size = size
    }

    /// A picture pixel → the point of the observation's frame it shows.
    public func point(ofPixel p: CGPoint) -> CGPoint {
        CGPoint(x: origin.x + p.x / scale, y: origin.y + p.y / scale)
    }

    /// A point of the observation's frame → the picture pixel that shows it.
    public func pixel(of p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x - origin.x) * scale, y: (p.y - origin.y) * scale)
    }

    /// The part of the observation's frame the picture shows.
    public var frame: CGRect {
        CGRect(x: origin.x, y: origin.y, width: size.width / scale, height: size.height / scale)
    }

    /// As the observation's header states it: `picture=[x,y wxh] scale=s`.
    public var header: String {
        let s = abs(scale - 1) < 0.005 ? "1" : String(format: "%.3f", Double(scale))
        return "picture=[\(Int(origin.x.rounded())),\(Int(origin.y.rounded())) \(Int(size.width))x\(Int(size.height))] scale=\(s)"
    }
}

public struct ObservationSpace: Sendable, Equatable {
    public let displayID: UInt32
    /// Display bounds in global points.
    public let displayFrame: CGRect
    /// Model-space pixels per global point.
    public let scale: CGFloat
    /// Size of the model's frame.
    public let size: CGSize
    /// The attached picture's place in this frame; nil with no picture.
    public var picture: PictureCrop?

    public static let defaultMaxSize = CGSize(width: 1440, height: 900)

    public init(display: DisplayInfo, maxSize: CGSize = defaultMaxSize) {
        displayID = display.id
        displayFrame = display.frame
        let w = max(display.frame.width, 1)
        let h = max(display.frame.height, 1)
        let s = min(maxSize.width / w, maxSize.height / h, 1)
        scale = s
        size = CGSize(width: (w * s).rounded(), height: (h * s).rounded())
    }

    /// The frame of a look whose window is on no display (THIRD_RUN_PLAN F). It has no size, so
    /// it holds no point: nothing is ever placed, pictured or pressed by it.
    public static let none = ObservationSpace()

    private init() {
        displayID = 0
        displayFrame = .zero
        scale = 1
        size = .zero
    }

    /// Whether the look has a display: false for `none`.
    public var isPictured: Bool { size.width > 0 && size.height > 0 }

    public init(displayID: UInt32, displayFrame: CGRect, maxSize: CGSize = defaultMaxSize) {
        self.init(display: DisplayInfo(id: displayID, frame: displayFrame, scale: 2, isMain: true), maxSize: maxSize)
    }

    /// Model-space point → global point. Clamped to the display.
    public func toGlobal(_ p: CGPoint) -> CGPoint {
        let x = displayFrame.minX + p.x / scale
        let y = displayFrame.minY + p.y / scale
        return CGPoint(x: min(max(x, displayFrame.minX), displayFrame.maxX - 1),
                       y: min(max(y, displayFrame.minY), displayFrame.maxY - 1))
    }

    /// Global point → model-space point.
    public func toModel(_ p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x - displayFrame.minX) * scale, y: (p.y - displayFrame.minY) * scale)
    }

    /// Global rect → model-space rect, rounded to whole pixels.
    public func toModel(_ r: CGRect) -> CGRect {
        let o = toModel(r.origin)
        return CGRect(x: o.x.rounded(), y: o.y.rounded(), width: (r.width * scale).rounded(), height: (r.height * scale).rounded())
    }

    /// Whether a model-space point lies inside the frame.
    public func containsModelPoint(_ p: CGPoint) -> Bool {
        p.x >= 0 && p.y >= 0 && p.x < size.width && p.y < size.height
    }

    /// The crop of a picture of `region` (global points, inside the display) that came out
    /// `pixels` wide and high: its place and scale in this frame.
    public func crop(of region: CGRect, pixels: CGSize) -> PictureCrop {
        let r = CGRect(x: (region.minX - displayFrame.minX) * scale, y: (region.minY - displayFrame.minY) * scale,
                       width: region.width * scale, height: region.height * scale)
        return PictureCrop(origin: r.origin, scale: r.width > 0 ? pixels.width / r.width : 1, size: pixels)
    }

    /// A pixel of the attached picture → the global point it shows; nil with no picture.
    public func global(ofPicturePixel p: CGPoint) -> CGPoint? {
        picture.map { toGlobal($0.point(ofPixel: p)) }
    }
}

extension CGRect {
    public var center: CGPoint { CGPoint(x: midX, y: midY) }
}
