import Foundation

/// Tells your speech from speech played by the Mac (a video, music) by how closely the
/// microphone's loudness follows the system output's loudness (plan 5.1). Envelopes are
/// loudness values at a fixed rate (for example every 20 ms) over the same time span.
public enum EnvelopeCorrelation {
    /// Pearson correlation of the two envelopes, trying small lags (the room and the buffers delay
    /// the microphone by up to `maxLag` steps). 0 when either is silent.
    public static func best(mic: [Float], system: [Float], maxLag: Int = 10) -> Float {
        guard mic.count >= 10, system.count >= 10 else { return 0 }
        var best: Float = 0
        for lag in 0...maxLag {
            let n = min(mic.count - lag, system.count)
            guard n >= 10 else { break }
            let a = Array(mic[lag..<(lag + n)])
            let b = Array(system[0..<n])
            best = max(best, pearson(a, b))
        }
        return best
    }

    static func pearson(_ a: [Float], _ b: [Float]) -> Float {
        let n = Float(a.count)
        let ma = a.reduce(0, +) / n, mb = b.reduce(0, +) / n
        var num: Float = 0, da: Float = 0, db: Float = 0
        for i in 0..<a.count {
            let x = a[i] - ma, y = b[i] - mb
            num += x * y
            da += x * x
            db += y * y
        }
        guard da > 1e-9, db > 1e-9 else { return 0 }
        return num / (da.squareRoot() * db.squareRoot())
    }

}
