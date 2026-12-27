import Accelerate

/// A real FFT of fixed even length, giving the true DFT (no hidden factors) as bins 0…n/2.
/// vDSP's packed real DFT gives twice the DFT with the Nyquist bin in the DC slot's imaginary
/// part; this hides that, so the echo canceller can work with plain spectra.
struct RealFFT {
    let n: Int
    var bins: Int { n / 2 + 1 }
    private let forward: vDSP_DFT_Setup
    private let inverse: vDSP_DFT_Setup
    private var inR: [Float], inI: [Float], outR: [Float], outI: [Float]

    init(n: Int) {
        precondition(n >= 16 && n.nonzeroBitCount == 1)
        self.n = n
        forward = vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(n), .FORWARD)!
        inverse = vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(n), .INVERSE)!
        inR = [Float](repeating: 0, count: n / 2)
        inI = inR; outR = inR; outI = inR
    }

    /// x (n samples) → re, im (n/2 + 1 bins each).
    mutating func transform(_ x: [Float], re: inout [Float], im: inout [Float]) {
        let h = n / 2
        for i in 0..<h {
            inR[i] = x[2 * i]
            inI[i] = x[2 * i + 1]
        }
        vDSP_DFT_Execute(forward, inR, inI, &outR, &outI)
        re[0] = outR[0] * 0.5
        im[0] = 0
        re[h] = outI[0] * 0.5
        im[h] = 0
        for k in 1..<h {
            re[k] = outR[k] * 0.5
            im[k] = outI[k] * 0.5
        }
    }

    /// re, im (n/2 + 1 bins) → x (n samples): the exact inverse of `transform`.
    mutating func inverse(re: [Float], im: [Float], into x: inout [Float]) {
        let h = n / 2
        inR[0] = re[0] * 2
        inI[0] = re[h] * 2
        for k in 1..<h {
            inR[k] = re[k] * 2
            inI[k] = im[k] * 2
        }
        vDSP_DFT_Execute(inverse, inR, inI, &outR, &outI)
        let scale = 1 / Float(2 * n)
        for i in 0..<h {
            x[2 * i] = outR[i] * scale
            x[2 * i + 1] = outI[i] * scale
        }
    }
}
