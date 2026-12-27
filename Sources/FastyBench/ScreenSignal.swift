import CoreGraphics
import FastyCore
import FastyMac
import FastyPlatform
import Foundation
import Synchronization

/// `fasty-bench screen-signal` (SECOND_RUN_PLAN step 0): what the capture says while nothing is
/// acted on. It uses the capturer Fasty itself uses and prints, frame by frame, the system's
/// own changed rectangles beside what comparing the pictures found, and whether any pixel of
/// the frame differs from the frame before. It shows what produces a false "changed": run it
/// once with Fasty closed and once with Fasty open and idle.
enum ScreenSignal {
    static func command(_ args: [String]) async throws -> Int32 {
        let wanted = Double(option(args, "--seconds") ?? "") ?? 10
        let quiet = args.contains("--quiet")
        guard Permissions.state(.screenRecording) == .granted else {
            throw BenchError.failed("Screen Recording is not granted to this process: the screen cannot be watched")
        }
        let capture = ScreenCapturer()
        let frames = Mutex<[FrameSignal]>([])
        capture.exactComparison = true
        capture.onFrame = { f in frames.withLock { $0.append(f) } }
        try await capture.start(displayID: nil)
        let display = await capture.latestInfo()?.displayFrame ?? CGDisplayBounds(CGMainDisplayID())
        print("watching the main display (\(Int(display.width))x\(Int(display.height)) points) for \(Int(wanted)) s; act on nothing")
        try? await Task.sleep(for: .milliseconds(Int(wanted * 1000)))
        await capture.stop()
        let faults = await capture.takeFaults()
        let all = frames.withLock { $0 }
        guard let first = all.first else {
            print("no frames arrived: the screen did not change at all, or the capture did not start")
            return 0
        }
        func show(_ rects: [CGRect]) -> String {
            rects.isEmpty ? "-" : rects.prefix(6).map { "[\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height))]" }.joined(separator: " ")
                + (rects.count > 6 ? " +\(rects.count - 6)" : "")
        }
        if !quiet {
            print("frame   ms      system rects | picture regions | any pixel differs")
            for f in all {
                let ms = Int((seconds(from: first.at, to: f.at) * 1000).rounded())
                let system = f.systemRects.map(show) ?? "(none given)"
                let differs = f.pixelsDiffer.map { $0 ? "yes" : "no" } ?? "?"
                print("\(f.sequence)\t\(ms)\t\(system) | \(show(f.changed)) | \(differs)" + (f.gridDiffers && f.changed.isEmpty ? "  (only the pointer or Fasty's own windows)" : ""))
            }
        }
        print(summary(all, display: display, seconds: wanted))
        for f in faults { print("fault: \(f)") }
        return 0
    }

    /// The summary: how many frames came, how often the system called one changed, how often it
    /// called the whole display changed, and how that compares with the pictures.
    static func summary(_ all: [FrameSignal], display: CGRect, seconds wanted: Double) -> String {
        let compared = all.filter { $0.pixelsDiffer != nil }
        let n = all.count
        let systemGiven = all.filter { $0.systemRects != nil }
        let systemChanged = all.filter { !($0.systemRects ?? []).isEmpty }
        let whole = systemChanged.filter { f in
            (f.systemRects ?? []).contains { $0.width >= display.width * 0.98 && $0.height >= display.height * 0.9 }
        }
        let pixels = compared.filter { $0.pixelsDiffer == true }
        let grid = all.filter(\.gridDiffers)
        let regions = all.filter { !$0.changed.isEmpty }
        let falseChange = compared.filter { !($0.systemRects ?? []).isEmpty && $0.pixelsDiffer == false }
        let missed = compared.filter { $0.pixelsDiffer == true && !$0.gridDiffers }
        var out = ["", "summary over \(String(format: "%.1f", wanted)) s:"]
        out.append("  frames delivered:                         \(n) (\(String(format: "%.1f", Double(n) / max(wanted, 0.1))) per second)")
        out.append("  frames with system rectangles:            \(systemGiven.count); non-empty on \(systemChanged.count); the whole display on \(whole.count)")
        out.append("  frames where a pixel really differs:      \(pixels.count) of \(compared.count) compared")
        out.append("  frames where the grid differs:            \(grid.count); after leaving out the pointer and Fasty's windows: \(regions.count)")
        out.append("  system said changed, no pixel differs:    \(falseChange.count)")
        out.append("  a pixel differs, the grid missed it:      \(missed.count) (small changes between the grid's sample points)")
        if n > 0, whole.count * 2 > n, pixels.count * 4 < compared.count {
            out.append("  => the system reports the whole display as changed on most frames while the picture is the same: its rectangles cannot be used as a change signal")
        } else if regions.isEmpty {
            out.append("  => the picture comparison saw a still screen")
        } else {
            out.append("  => the picture comparison saw change on \(regions.count) frames; see the regions above for where")
        }
        return out.joined(separator: "\n")
    }
}
