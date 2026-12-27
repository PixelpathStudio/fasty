import Accelerate
import Foundation

/// Removes the Mac's own sound from the microphone (LISTENING_REDESIGN 3.1): a video or music
/// playing through the speakers is not heard, and you talking over it is.
///
/// The reference is what the Mac plays (`EchoReference`, from the system audio tap), lined up with
/// the microphone by host time. The canceller is of the AEC3 / Speex MDF kind:
/// - a delay estimator finds where the Mac's sound arrives in the microphone (the speaker, the
///   room and the audio buffers), from the energy envelopes of both, and shifts the reference;
/// - a partitioned-block frequency-domain adaptive filter (16 ms blocks, 16 partitions: a 256 ms
///   echo tail after the delay) models the room and subtracts its echo;
/// - the learning rate follows Valin (2007): it is the estimated share of echo left in the
///   output, bin by bin, so it drops on its own when you speak over the sound (double talk);
/// - a residual-echo suppressor takes out what the linear filter leaves, by short-time spectral
///   gains on overlapping frames that put the signal back unchanged when there is no echo.
///
/// Not thread-safe: one audio thread feeds it. Output lags input by `latency` samples.
public final class EchoCanceller {
    public static let sampleRate = 16000.0
    static let block = 256
    static let fftSize = 512
    static let partitions = 16
    /// Samples of delay the canceller adds (one block to gather, one for the overlapping frames).
    public static let latency = 2 * block
    /// The longest speaker-to-microphone delay the estimator looks for (400 ms).
    static let maxDelayFrames = 100
    static let envFrame = 64
    /// The filter starts this far before the estimated delay, for echo that arrives a bit early.
    static let preDelay = 768

    public struct Stats: Sendable, Equatable {
        /// Echo return loss enhancement of the linear filter while the Mac plays, in dB.
        public var erleDB: Double
        /// Where the Mac's sound arrives in the microphone, in ms, once found.
        public var delayMs: Double?
        public var adapted: Bool
        public var resets: Int
    }

    private let n = EchoCanceller.block
    private let bins = EchoCanceller.fftSize / 2 + 1
    private let k = EchoCanceller.partitions
    private var fft = RealFFT(n: EchoCanceller.fftSize)

    // Input gathering and output.
    private var micIn: [Float] = []
    private var refIn: [Float] = []
    private var out: [Float]
    private var outRead = 0

    // The reference, kept long enough to shift it by the estimated delay.
    private var refHistory: [Float]
    private var shift = 0
    private var prevFed = [Float](repeating: 0, count: EchoCanceller.block)

    // The adaptive filter: weights and the spectra of the last `k` reference frames (newest at `head`).
    private var wRe: [Float], wIm: [Float]
    private var xRe: [Float], xIm: [Float]
    private var head = 0
    private var constrainNext = 0

    // Learning-rate state (Speex MDF names).
    private var eh: [Float], yh: [Float]
    private var pey: Float = 1, pyy: Float = 1
    private var leak: Float = 1
    private var sumAdapt: Float = 0
    private(set) var adapted = false
    private var screwedUp = 0
    private var slowDD: Float = 0, slowEE: Float = 0
    private var resets = 0

    // Residual-echo suppressor.
    private let window: [Float]
    private var prevE = [Float](repeating: 0, count: EchoCanceller.block)
    private var prevY = [Float](repeating: 0, count: EchoCanceller.block)
    private var tail = [Float](repeating: 0, count: EchoCanceller.block)
    private var gain: [Float]

    // Delay estimator: 4 ms energy envelopes of the microphone and the unshifted reference.
    private var micEnv: [Float] = [], refEnv: [Float] = []
    private var envMicAcc: Float = 0, envRefAcc: Float = 0, envCount = 0
    private var framesSinceEstimate = 0
    private var delayFrames: Int?

    // Statistics.
    private var sdd: Double = 1e-9, see: Double = 1e-9

    // Scratch.
    private var frame: [Float], sRe: [Float], sIm: [Float], tRe: [Float], tIm: [Float], eRe: [Float], eIm: [Float]
    private var yfRe: [Float], yfIm: [Float]

    public init() {
        let z = [Float](repeating: 0, count: (EchoCanceller.fftSize / 2 + 1) * EchoCanceller.partitions)
        wRe = z; wIm = z; xRe = z; xIm = z
        let b = [Float](repeating: 0, count: EchoCanceller.fftSize / 2 + 1)
        eh = b; yh = b; gain = [Float](repeating: 1, count: b.count)
        sRe = b; sIm = b; tRe = b; tIm = b; eRe = b; eIm = b; yfRe = b; yfIm = b
        frame = [Float](repeating: 0, count: EchoCanceller.fftSize)
        // One block: a block's output is ready when its last input sample arrives. The other
        // block of `latency` comes from the overlapping frames, which emit the previous block.
        out = [Float](repeating: 0, count: EchoCanceller.block)
        refHistory = [Float](repeating: 0, count: EchoCanceller.maxDelayFrames * EchoCanceller.envFrame + 2 * EchoCanceller.block)
        let size = EchoCanceller.fftSize
        window = (0..<size).map { Float(sin(Double.pi * (Double($0) + 0.5) / Double(size))) }
    }

    public var stats: Stats {
        Stats(erleDB: 10 * log10(max(sdd, 1e-12) / max(see, 1e-12)),
              delayMs: delayFrames.map { Double($0 * EchoCanceller.envFrame) / EchoCanceller.sampleRate * 1000 },
              adapted: adapted, resets: resets)
    }

    /// Microphone and reference samples for the same moments (16 kHz, equal counts). Returns as
    /// many cleaned samples, `latency` samples later.
    public func process(mic: [Float], reference: [Float]) -> [Float] {
        precondition(mic.count == reference.count)
        micIn += mic
        refIn += reference
        var used = 0
        while micIn.count - used >= n {
            processBlock(mic: Array(micIn[used..<used + n]), ref: Array(refIn[used..<used + n]))
            used += n
        }
        if used > 0 {
            micIn.removeFirst(used)
            refIn.removeFirst(used)
        }
        let result = Array(out[outRead..<outRead + mic.count])
        outRead += mic.count
        if outRead > 4096 {
            out.removeFirst(outRead)
            outRead = 0
        }
        return result
    }

    // MARK: One block

    private func processBlock(mic d: [Float], ref x: [Float]) {
        trackDelay(mic: d, ref: x)
        // The reference as the microphone hears it: `shift` samples earlier.
        refHistory.removeFirst(n)
        refHistory += x
        let end = refHistory.count - shift
        let fed = Array(refHistory[(end - n)..<end])
        let refEnergy = fed.reduce(Float(0)) { $0 + $1 * $1 }
        let active = refEnergy / Float(n) > 1e-8

        // Newest reference spectrum, over the previous block and this one (overlap-save).
        head = (head + k - 1) % k
        for i in 0..<n { frame[i] = prevFed[i]; frame[n + i] = fed[i] }
        prevFed = fed
        fft.transform(frame, re: &sRe, im: &sIm)
        let base = head * bins
        for b in 0..<bins { xRe[base + b] = sRe[b]; xIm[base + b] = sIm[b] }

        // Echo estimate Y = Σ W·X, and the error.
        for b in 0..<bins { tRe[b] = 0; tIm[b] = 0 }
        for p in 0..<k { multiplyAdd(w: p * bins, x: ((head + p) % k) * bins, conjugateX: false, into: &tRe, &tIm) }
        fft.inverse(re: tRe, im: tIm, into: &frame)
        var y = Array(frame[n..<(2 * n)])
        var e = [Float](repeating: 0, count: n)
        var sDD: Float = 0, sEE: Float = 0, sYY: Float = 0
        for i in 0..<n {
            e[i] = d[i] - y[i]
            sDD += d[i] * d[i]; sEE += e[i] * e[i]; sYY += y[i] * y[i]
        }

        // Diverged: over half a second the output is far louder than the microphone. Start again
        // (Speex does too). Not per block: at the start of each sound the echo hasn't arrived yet.
        slowDD = 0.95 * slowDD + 0.05 * sDD
        slowEE = 0.95 * slowEE + 0.05 * sEE
        if active, slowEE > 2 * slowDD + 1e-7 {
            screwedUp += 1
            if screwedUp >= 30 { reset(); e = d; y = [Float](repeating: 0, count: n); sEE = sDD; sYY = 0 }
        } else {
            screwedUp = 0
        }

        if active {
            sdd = 0.98 * sdd + 0.02 * Double(sDD)
            see = 0.98 * see + 0.02 * Double(sEE)
            adapt(error: e, echo: y, sXX: refEnergy, sEE: sEE, sYY: sYY)
        }
        suppress(error: e, echo: y, active: active)
    }

    private func adapt(error e: [Float], echo y: [Float], sXX: Float, sEE: Float, sYY: Float) {
        // Spectra of the error and of the echo estimate, in the filter's framing.
        for i in 0..<n { frame[i] = 0; frame[n + i] = e[i] }
        fft.transform(frame, re: &eRe, im: &eIm)
        for i in 0..<n { frame[n + i] = y[i] }
        fft.transform(frame, re: &yfRe, im: &yfIm)

        // Leak: how much of the echo estimate is still in the error (Valin 2007).
        var peyNew: Float = 0, pyyNew: Float = 0
        let avg: Float = 0.35
        for b in 0..<bins {
            let rf = eRe[b] * eRe[b] + eIm[b] * eIm[b]
            let yf = yfRe[b] * yfRe[b] + yfIm[b] * yfIm[b]
            eh[b] = (1 - avg) * eh[b] + avg * rf
            yh[b] = (1 - avg) * yh[b] + avg * yf
            peyNew += (rf - eh[b]) * (yf - yh[b])
            pyyNew += (yf - yh[b]) * (yf - yh[b])
        }
        let beta0 = Float(2 * n) / Float(EchoCanceller.sampleRate), betaMax = Float(n) / 2 / Float(EchoCanceller.sampleRate)
        let alpha = min(beta0 * sYY / max(sEE, 1e-9), betaMax)
        pey = (1 - alpha) * pey + alpha * peyNew
        pyy = (1 - alpha) * pyy + alpha * pyyNew
        if pyy < 1e-9 { pyy = 1e-9 }
        pey = max(pey, 1e-9 * pyy)
        if pey > pyy { pey = pyy }
        leak = pey / pyy

        // Per-bin step: before the filter has learnt, a fixed rate scaled down by the error;
        // after, the estimated residual echo over the error, bin by bin.
        var mu = [Float](repeating: 0, count: bins)
        if !adapted {
            let rate = min(0.25, 0.25 * sXX / max(sEE, 1e-9))
            for b in 0..<bins { mu[b] = rate }
            sumAdapt += rate
            if sumAdapt > Float(k) { adapted = true }
        } else {
            var rer = (0.0001 * sXX + 3 * leak * sYY) / max(sEE, 1e-9)
            rer = min(rer, 0.5)
            for b in 0..<bins {
                let ef = eRe[b] * eRe[b] + eIm[b] * eIm[b] + 1e-9
                var r = leak * (yfRe[b] * yfRe[b] + yfIm[b] * yfIm[b])
                if r > 0.5 * ef { r = 0.5 * ef }
                r = 0.7 * r + 0.3 * rer * ef
                mu[b] = r / ef
            }
        }

        // Normalised by the reference power in the filter's memory, bin by bin.
        var power = [Float](repeating: Float(EchoCanceller.fftSize) * 1e-4, count: bins)
        xRe.withUnsafeMutableBufferPointer { xr in
            xIm.withUnsafeMutableBufferPointer { xi in
                var mags = [Float](repeating: 0, count: bins)
                for p in 0..<k {
                    let xb = ((head + p) % k) * bins
                    var split = DSPSplitComplex(realp: xr.baseAddress! + xb, imagp: xi.baseAddress! + xb)
                    vDSP_zvmags(&split, 1, &mags, 1, vDSP_Length(bins))
                    vDSP_vadd(power, 1, mags, 1, &power, 1, vDSP_Length(bins))
                }
            }
        }
        for b in 0..<bins {
            let g = mu[b] / power[b]
            eRe[b] *= g; eIm[b] *= g
        }
        // W += conj(X) · E, partition by partition.
        for p in 0..<k { updateWeights(w: p * bins, x: ((head + p) % k) * bins) }
        // Keep one partition a linear (not circular) filter each block, in turn.
        let p = constrainNext
        constrainNext = (constrainNext + 1) % k
        let wb = p * bins
        for b in 0..<bins { sRe[b] = wRe[wb + b]; sIm[b] = wIm[wb + b] }
        fft.inverse(re: sRe, im: sIm, into: &frame)
        for i in n..<(2 * n) { frame[i] = 0 }
        fft.transform(frame, re: &sRe, im: &sIm)
        for b in 0..<bins { wRe[wb + b] = sRe[b]; wIm[wb + b] = sIm[b] }
    }

    /// Short-time spectral gains on overlapping windowed frames (perfect reconstruction when all
    /// gains are 1): bins where the remaining echo dominates are turned down, never below -20 dB.
    private func suppress(error e: [Float], echo y: [Float], active: Bool) {
        let size = EchoCanceller.fftSize
        for i in 0..<n { frame[i] = prevE[i] * window[i]; frame[n + i] = e[i] * window[n + i] }
        fft.transform(frame, re: &eRe, im: &eIm)
        if active, adapted {
            for i in 0..<n { frame[i] = prevY[i] * window[i]; frame[n + i] = y[i] * window[n + i] }
            fft.transform(frame, re: &yfRe, im: &yfIm)
            let residual = max(leak, 0.05)
            for b in 0..<bins {
                let ef = eRe[b] * eRe[b] + eIm[b] * eIm[b] + 1e-10
                let r = residual * (yfRe[b] * yfRe[b] + yfIm[b] * yfIm[b])
                let target = max(0.1, 1 - 3 * r / ef)
                // Fast to turn down, slower to come back, so the gains don't flutter.
                gain[b] = target < gain[b] ? target : 0.6 * gain[b] + 0.4 * target
            }
        } else {
            for b in 0..<bins { gain[b] = min(1, 0.6 * gain[b] + 0.4) }
        }
        for b in 0..<bins { eRe[b] *= gain[b]; eIm[b] *= gain[b] }
        fft.inverse(re: eRe, im: eIm, into: &frame)
        for i in 0..<n { out.append(tail[i] + frame[i] * window[i]) }
        for i in 0..<n { tail[i] = frame[n + i] * window[n + i] }
        _ = size
        prevE = e
        prevY = y
    }

    /// acc += W_w · X_x (or conj(X_x)), over all bins, by Accelerate.
    private func multiplyAdd(w: Int, x: Int, conjugateX: Bool, into accRe: inout [Float], _ accIm: inout [Float]) {
        let count = vDSP_Length(bins)
        wRe.withUnsafeMutableBufferPointer { wr in
            wIm.withUnsafeMutableBufferPointer { wi in
                xRe.withUnsafeMutableBufferPointer { xr in
                    xIm.withUnsafeMutableBufferPointer { xi in
                        accRe.withUnsafeMutableBufferPointer { ar in
                            accIm.withUnsafeMutableBufferPointer { ai in
                                var a = DSPSplitComplex(realp: wr.baseAddress! + w, imagp: wi.baseAddress! + w)
                                var b = DSPSplitComplex(realp: xr.baseAddress! + x, imagp: xi.baseAddress! + x)
                                var c = DSPSplitComplex(realp: ar.baseAddress!, imagp: ai.baseAddress!)
                                vDSP_zvma(&a, 1, &b, 1, &c, 1, &c, 1, count)
                            }
                        }
                    }
                }
            }
        }
    }

    /// W_w += conj(X_x) · E (the scaled error spectrum in eRe/eIm), by Accelerate.
    private func updateWeights(w: Int, x: Int) {
        let count = vDSP_Length(bins)
        wRe.withUnsafeMutableBufferPointer { wr in
            wIm.withUnsafeMutableBufferPointer { wi in
                xRe.withUnsafeMutableBufferPointer { xr in
                    xIm.withUnsafeMutableBufferPointer { xi in
                        eRe.withUnsafeMutableBufferPointer { er in
                            eIm.withUnsafeMutableBufferPointer { ei in
                                var xs = DSPSplitComplex(realp: xr.baseAddress! + x, imagp: xi.baseAddress! + x)
                                var es = DSPSplitComplex(realp: er.baseAddress!, imagp: ei.baseAddress!)
                                var ws = DSPSplitComplex(realp: wr.baseAddress! + w, imagp: wi.baseAddress! + w)
                                vDSP_zvcma(&xs, 1, &es, 1, &ws, 1, &ws, 1, count)
                            }
                        }
                    }
                }
            }
        }
    }

    private func reset() {
        for i in 0..<wRe.count { wRe[i] = 0; wIm[i] = 0 }
        adapted = false
        sumAdapt = 0
        pey = 1; pyy = 1; leak = 1
        screwedUp = 0
        resets += 1
    }

    // MARK: Delay

    private func trackDelay(mic d: [Float], ref x: [Float]) {
        let f = EchoCanceller.envFrame
        for i in 0..<n {
            envMicAcc += d[i] * d[i]
            envRefAcc += x[i] * x[i]
            envCount += 1
            if envCount == f {
                micEnv.append(envMicAcc); refEnv.append(envRefAcc)
                envMicAcc = 0; envRefAcc = 0; envCount = 0
                framesSinceEstimate += 1
            }
        }
        let window = 500, lags = EchoCanceller.maxDelayFrames
        if micEnv.count > window + lags + 50 {
            micEnv.removeFirst(micEnv.count - window - lags)
            refEnv.removeFirst(refEnv.count - window - lags)
        }
        guard framesSinceEstimate >= 125, micEnv.count >= window + lags else { return }
        framesSinceEstimate = 0
        let refTail = refEnv.suffix(window + lags)
        let activeShare = Float(refTail.filter { $0 / Float(f) > 1e-8 }.count) / Float(refTail.count)
        guard activeShare > 0.5, let lag = Self.bestLag(mic: Array(micEnv.suffix(window)), ref: Array(refTail), lags: lags) else { return }
        delayFrames = lag
        let target = min(max(0, lag * f - EchoCanceller.preDelay), refHistory.count - n)
        if abs(target - shift) > n * 2 {
            shift = target
            reset()
            for i in 0..<xRe.count { xRe[i] = 0; xIm[i] = 0 }
        }
    }

    /// The lag (in envelope frames) at which the microphone's envelope best follows the
    /// reference's, or nil when nothing stands out. `ref` has `lags` more frames than `mic`, at
    /// the start: mic[t] is compared with ref[t + lags - lag].
    static func bestLag(mic: [Float], ref: [Float], lags: Int) -> Int? {
        // Log energies, floored well below the average so near-silent frames don't outweigh the
        // shape of the sound itself.
        func logs(_ v: [Float]) -> [Float] {
            let floor = max(1e-12, 1e-3 * v.reduce(0, +) / Float(max(1, v.count)))
            return v.map { log(floor + $0) }
        }
        let m = logs(mic), r = logs(ref)
        func norm(_ v: ArraySlice<Float>) -> [Float] {
            let mean = v.reduce(0, +) / Float(v.count)
            let c = v.map { $0 - mean }
            let s = (c.reduce(0) { $0 + $1 * $1 }).squareRoot()
            return s > 0 ? c.map { $0 / s } : c
        }
        let mn = norm(m[...])
        var scores: [Float] = []
        for lag in 0...lags {
            let start = lags - lag
            let rn = norm(r[start..<(start + m.count)])
            scores.append(zip(mn, rn).reduce(0) { $0 + $1.0 * $1.1 })
        }
        guard let best = scores.indices.max(by: { scores[$0] < scores[$1] }) else { return nil }
        let sorted = scores.sorted()
        let median = sorted[sorted.count / 2]
        return scores[best] > 0.35 && scores[best] - median > 0.1 ? best : nil
    }
}
