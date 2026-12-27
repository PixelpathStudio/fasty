import CoreGraphics
import FastyPlatform
import Foundation
import Vision

/// Apple's on-device text recognition (Vision) over the latest captured frame. Nothing leaves
/// the Mac. Fast level: about 30–80 ms for a window; accurate: a few hundred.
public final class VisionTextReader: TextReader, @unchecked Sendable {
    private let capturer: ScreenCapturer

    public init(capturer: ScreenCapturer) {
        self.capturer = capturer
    }

    public func read(region: CGRect, accurate: Bool) async -> [SeenText]? {
        guard await capturer.isRunning, let (image, covered) = capturer.latestImage(region: region) else { return nil }
        return await Task.detached(priority: .userInitiated) {
            Self.recognise(image, covering: covered, accurate: accurate)
        }.value
    }

    static func recognise(_ image: CGImage, covering region: CGRect, accurate: Bool) -> [SeenText]? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = accurate ? .accurate : .fast
        // Names, addresses and code are not dictionary words.
        request.usesLanguageCorrection = accurate
        request.minimumTextHeight = 0
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return nil
        }
        return (request.results ?? []).compactMap { obs -> SeenText? in
            guard let top = obs.topCandidates(1).first else { return nil }
            let text = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            // Vision's box is normalised with its origin at the bottom left.
            let b = obs.boundingBox
            let frame = CGRect(x: region.minX + b.minX * region.width,
                               y: region.minY + (1 - b.maxY) * region.height,
                               width: b.width * region.width,
                               height: b.height * region.height)
            return SeenText(text: text, frame: frame, confidence: top.confidence)
        }
    }
}
