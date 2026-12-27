import CoreGraphics
import CoreImage
import CoreMedia
import CoreText
import FastyPlatform
import Foundation
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

/// Continuous capture of one display with ScreenCaptureKit (plan 5.1). Keeps only the latest
/// complete frame and where the picture changed between recent frames; encodes on demand.
///
/// "Changed" is found by comparing each frame's picture with the one before it (a coarse grid,
/// `ScreenChange`), never taken from the system's changed rectangles: in the first real session
/// those said the whole display changed on every frame (SECOND_RUN_PLAN A1). The system's
/// rectangles are only counted against the comparison, and a disagreement that lasts is a fault.
public final class ScreenCapturer: NSObject, ScreenSource, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private struct Change {
        var at: MonoInstant
        var rects: [CGRect]
    }

    private struct State {
        var stream: SCStream?
        var displayID: UInt32?
        var displayFrame: CGRect = .zero
        var latest: CVPixelBuffer?
        var latestInfo: FrameInfo?
        var sequence = 0
        var changes: [Change] = []
        var pointer: CGPoint?
        var grid: ScreenGrid?
        var excludedBundles: Set<String> = []
        var running = false
        /// Fasty's own windows (global points), and when they were last read.
        var ownWindows: [CGRect] = []
        var ownWindowsAt: MonoInstant?
        /// The self-check: frames since `checkFrom`, how many the system called changed, and how
        /// many of those showed the same picture as the frame before.
        var checkFrom: MonoInstant?
        var framesChecked = 0
        var systemQuietButChanged = 0
        var faults: [String] = []
        /// For the bench: every pixel of the previous frame, to say whether the picture really differs.
        var previousPixels: [UInt8]?
    }

    private let state = Locked(State())
    private let queue = DispatchQueue(label: "dev.fasty.capture", qos: .userInteractive)
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false, .cacheIntermediates: false])
    public var onStop: (@Sendable (String) -> Void)?

    public override init() {
        super.init()
    }

    public var isRunning: Bool { state.current.running }

    public func start(displayID: UInt32?) async throws {
        let wanted = displayID ?? CGMainDisplayID()
        if state.current.running, state.current.displayID == wanted { return }
        await stop()
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == wanted }) ?? content.displays.first else {
            throw NSError(domain: "Fasty", code: 1, userInfo: [NSLocalizedDescriptionKey: "no display to capture"])
        }
        let filter = makeFilter(display: display, content: content)
        let bounds = CGDisplayBounds(display.displayID)
        let scale = displayScale(display.displayID)
        let config = SCStreamConfiguration()
        config.width = Int(bounds.width * scale)
        config.height = Int(bounds.height * scale)
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.queueDepth = 3
        // The cursor is shown (plan 5.1): the model sees where the pointer is. Where it is drawn
        // is left out of every comparison (`ScreenChange.pointerBox`).
        config.showsCursor = true
        config.capturesAudio = false
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        state.withLock {
            $0.stream = stream
            $0.displayID = display.displayID
            $0.displayFrame = bounds
            $0.running = true
            $0.latest = nil
            $0.changes = []
            $0.grid = nil
            $0.previousPixels = nil
            $0.checkFrom = nil
        }
    }

    public func stop() async {
        let stream = state.withLock { s -> SCStream? in
            let st = s.stream
            s.stream = nil
            s.running = false
            s.latest = nil
            return st
        }
        try? await stream?.stopCapture()
    }

    private func makeFilter(display: SCDisplay, content: SCShareableContent) -> SCContentFilter {
        let excluded = state.current.excludedBundles
        let own = ProcessInfo.processInfo.processIdentifier
        let apps = content.applications.filter { $0.processID == own || excluded.contains($0.bundleIdentifier) }
        return SCContentFilter(display: display, excludingApplications: apps, exceptingWindows: [])
    }

    public func setExclusions(bundleIDs: Set<String>) async throws {
        state.withLock { $0.excludedBundles = bundleIDs }
        guard let stream = state.current.stream, let id = state.current.displayID else { return }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == id }) else { return }
        try await stream.updateContentFilter(makeFilter(display: display, content: content))
    }

    private func displayScale(_ id: CGDirectDisplayID) -> CGFloat {
        guard let mode = CGDisplayCopyDisplayMode(id), mode.width > 0 else { return 2 }
        return CGFloat(mode.pixelWidth) / CGFloat(mode.width)
    }

    // MARK: SCStreamOutput

    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid else { return }
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let info = attachments.first,
              let rawStatus = info[.status] as? Int,
              let status = SCFrameStatus(rawValue: rawStatus) else { return }
        guard status == .complete, let pixels = sampleBuffer.imageBuffer else { return }
        let now = MonoInstant.now
        // What the system says changed: counted against the comparison below, used for nothing else.
        let systemPixelRects: [CGRect]? = (info[.dirtyRects] as? [NSDictionary]).map { list in
            list.compactMap { CGRect(dictionaryRepresentation: $0 as CFDictionary) }
        }
        let pointer = CGEvent(source: nil)?.location
        let exact = exactComparison
        let (frame, ownAt) = state.withLock { ($0.displayFrame, $0.ownWindowsAt) }
        let w = CVPixelBufferGetWidth(pixels)
        let h = CVPixelBufferGetHeight(pixels)
        // Read from the frame: the grid, and for the bench every pixel.
        var grid: ScreenGrid?
        var allPixels: [UInt8]?
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        if let base = CVPixelBufferGetBaseAddress(pixels) {
            let p = UnsafePointer(base.assumingMemoryBound(to: UInt8.self))
            let row = CVPixelBufferGetBytesPerRow(pixels)
            grid = ScreenGrid.sample(bgra: p, width: w, height: h, bytesPerRow: row, frame: frame)
            if exact {
                // Each row without its padding, which is not part of the picture.
                var all = [UInt8](repeating: 0, count: w * 4 * h)
                all.withUnsafeMutableBytes { out in
                    for y in 0..<h { memcpy(out.baseAddress! + y * w * 4, p + y * row, w * 4) }
                }
                allPixels = all
            }
        }
        CVPixelBufferUnlockBaseAddress(pixels, .readOnly)
        // Fasty's own windows are left out by where they are, read a few times a second.
        var own: [CGRect]?
        if ownAt.map({ seconds(from: $0, to: now) > 0.4 }) ?? true { own = Self.ownWindowRects(display: frame) }
        var signal: FrameSignal?
        state.withLock { s in
            if let own {
                s.ownWindows = own
                s.ownWindowsAt = now
            }
            let sx = s.displayFrame.width > 0 ? s.displayFrame.width / CGFloat(w) : 1
            let sy = s.displayFrame.height > 0 ? s.displayFrame.height / CGFloat(h) : 1
            let systemRects = systemPixelRects?.map {
                CGRect(x: s.displayFrame.minX + $0.minX * sx, y: s.displayFrame.minY + $0.minY * sy,
                       width: $0.width * sx, height: $0.height * sy)
            }
            s.sequence += 1
            s.latest = pixels
            s.latestInfo = FrameInfo(sequence: s.sequence, displayID: s.displayID ?? 0, capturedAt: now,
                                     displayFrame: s.displayFrame, pixelWidth: w, pixelHeight: h)
            var changed: [CGRect] = []
            var gridDiffers = false
            if let grid, let before = s.grid {
                let ignoring = [pointer, s.pointer].compactMap { $0 }.map(ScreenChange.pointerBox) + s.ownWindows
                changed = ScreenChange.regions(from: before, to: grid, ignoring: ignoring)
                gridDiffers = !changed.isEmpty || !ScreenChange.regions(from: before, to: grid).isEmpty
                if !changed.isEmpty {
                    s.changes.append(Change(at: now, rects: changed))
                    if s.changes.count > 240 { s.changes.removeFirst(s.changes.count - 240) }
                }
                Self.check(&s, systemSaysChanged: systemRects.map { !$0.isEmpty }, pictureChanged: gridDiffers, now: now)
            }
            var pixelsDiffer: Bool?
            if let allPixels {
                if let before = s.previousPixels, before.count == allPixels.count {
                    pixelsDiffer = before.withUnsafeBytes { a in allPixels.withUnsafeBytes { b in memcmp(a.baseAddress, b.baseAddress, allPixels.count) != 0 } }
                }
                s.previousPixels = allPixels
            }
            if grid != nil { s.grid = grid }
            s.pointer = pointer
            if onFrame != nil {
                signal = FrameSignal(sequence: s.sequence, at: now, systemRects: systemRects, changed: changed, gridDiffers: gridDiffers,
                                     pixelsDiffer: pixelsDiffer, pointer: pointer)
            }
        }
        if let signal { onFrame?(signal) }
    }

    /// Called with what every frame said (`fasty-bench screen-signal`). Set before `start`.
    public var onFrame: (@Sendable (FrameSignal) -> Void)?
    /// Also compare every pixel of each frame with the frame before (the bench only: it copies
    /// the whole frame). Set before `start`.
    public var exactComparison = false

    /// How long the self-check counts before it judges.
    static let checkSeconds = 10.0

    /// The signal checks itself (SECOND_RUN_PLAN G3): over each ten seconds, a frame the system
    /// called unchanged whose picture differed from the one before is recorded as a fault: the
    /// comparison may be seeing change that is not there. The opposite (the system says changed,
    /// the picture is the same) is the system's normal noise, measured on 25 Dec as 42 of 63
    /// frames on a still screen; it is why nothing reads its rectangles, and it is not a fault.
    private static func check(_ s: inout State, systemSaysChanged: Bool?, pictureChanged: Bool, now: MonoInstant) {
        guard let from = s.checkFrom else { s.checkFrom = now; return }
        s.framesChecked += 1
        if let systemSaysChanged {
            if !systemSaysChanged, pictureChanged { s.systemQuietButChanged += 1 }
        }
        guard seconds(from: from, to: now) >= checkSeconds else { return }
        if s.systemQuietButChanged > 0 {
            s.faults.append("the system reported no change on \(s.systemQuietButChanged) of \(s.framesChecked) frames whose picture differed from the frame before")
        }
        if s.faults.count > 20 { s.faults.removeFirst(s.faults.count - 20) }
        s.checkFrom = now
        s.framesChecked = 0
        s.systemQuietButChanged = 0
    }

    public func takeFaults() async -> [String] {
        state.withLock { s in
            let f = s.faults
            s.faults = []
            return f
        }
    }

    /// Fasty's own windows on this display (global points). A window that covers the whole
    /// display is its transparent, click-through layer for marks: leaving that out would leave
    /// out everything, so only the windows smaller than the display count.
    static func ownWindowRects(display: CGRect) -> [CGRect] {
        let own = ProcessInfo.processInfo.processIdentifier
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        return list.compactMap { w -> CGRect? in
            guard (w[kCGWindowOwnerPID as String] as? Int).map(pid_t.init) == own,
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.01,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary, let bounds = CGRect(dictionaryRepresentation: dict),
                  bounds.intersects(display) else { return nil }
            let shown = bounds.intersection(display)
            if shown.width * shown.height >= 0.9 * display.width * display.height { return nil }
            return bounds
        }
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        state.withLock {
            $0.running = false
            $0.stream = nil
        }
        onStop?(error.localizedDescription)
    }

    // MARK: Queries

    public func latestInfo() async -> FrameInfo? { state.current.latestInfo }

    /// Where the picture changed between frames since an instant (`ScreenChange`): the one
    /// source for every check.
    public func changes(since: MonoInstant) async -> [ChangedRegion] {
        state.current.changes.filter { $0.at > since }.flatMap { c in c.rects.map { ChangedRegion(rect: $0, at: c.at) } }
    }

    /// The picture of a part of the screen in the latest frame, kept coarsely.
    public func picture(of region: CGRect) async -> PictureSnapshot? {
        let (buffer, frame, pointer) = state.withLock { ($0.latest, $0.displayFrame, $0.pointer) }
        guard let buffer, frame.width > 0, frame.height > 0 else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        return PictureSnapshot.sample(bgra: UnsafePointer(base.assumingMemoryBound(to: UInt8.self)), width: CVPixelBufferGetWidth(buffer),
                                      height: CVPixelBufferGetHeight(buffer), bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                      displayFrame: frame, region: region, pointer: pointer)
    }

    /// The latest frame cropped to `region` (global points), at full pixel resolution, and the
    /// region it really covers (clipped to the display). For text recognition.
    public func latestImage(region: CGRect) -> (image: CGImage, region: CGRect)? {
        let (buffer, frame) = state.withLock { ($0.latest, $0.displayFrame) }
        guard let buffer, frame.width > 0 else { return nil }
        let pw = CGFloat(CVPixelBufferGetWidth(buffer))
        let ph = CGFloat(CVPixelBufferGetHeight(buffer))
        let clipped = region.intersection(frame)
        guard !clipped.isNull, clipped.width > 4, clipped.height > 4 else { return nil }
        let local = clipped.offsetBy(dx: -frame.minX, dy: -frame.minY)
        let sx = pw / frame.width
        let sy = ph / frame.height
        let crop = CGRect(x: local.minX * sx, y: ph - local.maxY * sy, width: local.width * sx, height: local.height * sy).integral
        let image = CIImage(cvPixelBuffer: buffer).cropped(to: crop)
        guard let cg = ciContext.createCGImage(image, from: crop, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) else { return nil }
        return (cg, clipped)
    }

    /// Whether a region of the latest frame is one flat colour, read along 24 rows and 32 columns
    /// of pixels across it, so a stroke of any direction longer than the gap between them is
    /// crossed. The pointer or a faint grid can make an empty area read as not blank; it is then
    /// shown in a picture, which costs a picture and hides nothing.
    public func isBlank(region: CGRect) async -> Bool? {
        let (buffer, frame) = state.withLock { ($0.latest, $0.displayFrame) }
        guard let buffer, frame.width > 0, frame.height > 0 else { return nil }
        let r = region.insetBy(dx: 8, dy: 8).intersection(frame)
        guard !r.isNull, r.width > 16, r.height > 16 else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer), row = CVPixelBufferGetBytesPerRow(buffer)
        let p = base.assumingMemoryBound(to: UInt8.self)
        let sx = CGFloat(w) / frame.width, sy = CGFloat(h) / frame.height
        let x0 = max(0, Int((r.minX - frame.minX) * sx)), x1 = min(w - 1, Int((r.maxX - frame.minX) * sx))
        let y0 = max(0, Int((r.minY - frame.minY) * sy)), y1 = min(h - 1, Int((r.maxY - frame.minY) * sy))
        guard x1 > x0, y1 > y0 else { return nil }
        let reference = (y0 + (y1 - y0) / 2) * row + (x0 + (x1 - x0) / 2) * 4
        let (b, g, red) = (Int(p[reference]), Int(p[reference + 1]), Int(p[reference + 2]))
        var read = 0, different = 0
        func look(_ x: Int, _ y: Int) {
            let o = y * row + x * 4
            read += 1
            if abs(Int(p[o]) - b) > 10 || abs(Int(p[o + 1]) - g) > 10 || abs(Int(p[o + 2]) - red) > 10 { different += 1 }
        }
        for i in 0..<24 { let y = y0 + (y1 - y0) * (2 * i + 1) / 48; for x in x0...x1 { look(x, y) } }
        for i in 0..<32 { let x = x0 + (x1 - x0) * (2 * i + 1) / 64; for y in y0...y1 { look(x, y) } }
        return different * 2000 <= read
    }

    public func encodeLatest(region: CGRect?, fit: CGSize, format: ImageFormat) async throws -> EncodedImage {
        try await encodeLatest(region: region, fit: fit, format: format, marks: [])
    }

    /// The latest frame, cropped and scaled, with Fasty's own marks drawn onto it afterwards
    /// (SMART_DESIGN_PLAN 5.3). The marks live in Fasty's own windows, which the stream's filter
    /// leaves out: they are never captured and never count as a change of the screen.
    public func encodeLatest(region: CGRect?, fit: CGSize, format: ImageFormat, marks: [StageMark]) async throws -> EncodedImage {
        let (buffer, frame) = state.withLock { ($0.latest, $0.displayFrame) }
        guard let buffer else {
            throw NSError(domain: "Fasty", code: 2, userInfo: [NSLocalizedDescriptionKey: "no frame captured yet"])
        }
        var image = CIImage(cvPixelBuffer: buffer)
        let pw = CGFloat(CVPixelBufferGetWidth(buffer))
        let ph = CGFloat(CVPixelBufferGetHeight(buffer))
        // The part of the screen the picture shows, in global points.
        var shown = frame
        if let region, frame.width > 0 {
            let sx = pw / frame.width
            let sy = ph / frame.height
            let local = region.offsetBy(dx: -frame.minX, dy: -frame.minY).intersection(CGRect(origin: .zero, size: frame.size))
            if !local.isNull, local.width > 1, local.height > 1 {
                shown = local.offsetBy(dx: frame.minX, dy: frame.minY)
                // Core Image's origin is bottom-left.
                let crop = CGRect(x: local.minX * sx, y: ph - local.maxY * sy, width: local.width * sx, height: local.height * sy)
                image = image.cropped(to: crop).transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
            }
        }
        let extent = image.extent
        let scale = min(fit.width / extent.width, fit.height / extent.height, 1)
        if scale < 1 {
            let f = CIFilter(name: "CILanczosScaleTransform")!
            f.setValue(image, forKey: kCIInputImageKey)
            f.setValue(scale, forKey: kCIInputScaleKey)
            f.setValue(1.0, forKey: kCIInputAspectRatioKey)
            image = f.outputImage ?? image
        }
        let outRect = CGRect(x: 0, y: 0, width: floor(extent.width * scale), height: floor(extent.height * scale))
        guard let rendered = ciContext.createCGImage(image, from: outRect, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) else {
            throw NSError(domain: "Fasty", code: 3, userInfo: [NSLocalizedDescriptionKey: "could not render the frame"])
        }
        let cg = StageRenderer.draw(marks, on: rendered, showing: shown)
        let data = NSMutableData()
        let type = format == .png ? UTType.png.identifier : UTType.jpeg.identifier
        guard let dest = CGImageDestinationCreateWithData(data, type as CFString, 1, nil) else {
            throw NSError(domain: "Fasty", code: 4, userInfo: [NSLocalizedDescriptionKey: "could not encode the frame"])
        }
        let props: [CFString: Any] = format == .jpeg ? [kCGImageDestinationLossyCompressionQuality: 0.82] : [:]
        CGImageDestinationAddImage(dest, cg, props as CFDictionary)
        CGImageDestinationFinalize(dest)
        return EncodedImage(data: data as Data, mimeType: format == .png ? "image/png" : "image/jpeg", width: cg.width, height: cg.height)
    }
}
