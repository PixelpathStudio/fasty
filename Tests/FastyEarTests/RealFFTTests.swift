import Foundation
import Testing
@testable import FastyEar

@Suite("Real FFT")
struct RealFFTTests {
    @Test func roundTripAndKnownBins() {
        var f = RealFFT(n: 512)
        var re = [Float](repeating: 0, count: 257), im = re
        // A cosine at bin 5 with amplitude 1: the true DFT has n/2 at bins 5 and n-5.
        let x = (0..<512).map { Float(cos(2 * Double.pi * 5 * Double($0) / 512)) + 0.25 }
        f.transform(x, re: &re, im: &im)
        #expect(abs(re[5] - 256) < 0.01)
        #expect(abs(re[0] - 128) < 0.01)
        #expect(abs(re[6]) < 0.01 && abs(im[5]) < 0.01)
        var back = [Float](repeating: 0, count: 512)
        f.inverse(re: re, im: im, into: &back)
        #expect(zip(x, back).map { abs($0 - $1) }.max()! < 1e-4)
        // The Nyquist bin.
        let alt = (0..<512).map { Float($0 % 2 == 0 ? 1 : -1) }
        f.transform(alt, re: &re, im: &im)
        #expect(abs(re[256] - 512) < 0.01)
    }
}
