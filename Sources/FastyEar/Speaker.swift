@preconcurrency import AVFoundation
import Accelerate
import CoreML
import FastyCore
import Foundation
import Security

// The speaker check on the Mac (docs/VOICE_PLAN.md 5.3): an embedding of each utterance compared
// with the user's enrolled voice. Only embeddings are kept, never audio.

/// Turns 16 kHz mono speech into a fixed-length, L2-normalised voice embedding.
public protocol SpeakerEmbedder: Sendable {
    /// Nil when there is under 0.8 s of voice in the samples.
    func embed(_ samples16k: [Float]) -> [Float]?
    /// Names the model: a profile made by another model is never compared with this one's.
    var id: String { get }
    /// At or above `accept`: the user. At or below `reject`: someone else.
    var accept: Float { get }
    var reject: Float { get }
}

public extension SpeakerEmbedder {
    var id: String { "spectral-v1" }
    var accept: Float { SpeakerChecker.defaultAccept }
    var reject: Float { SpeakerChecker.defaultReject }
}

public enum SpeakerEmbedders {
    /// The voice model that comes with Fasty (`Models/speaker.mlmodelc`): in the app's resources,
    /// or in the source folder this program was built in (the tests and `fasty-bench`).
    public static let modelURL: URL? = {
        let name = "speaker.mlmodelc", files = FileManager.default
        if let u = Bundle.main.url(forResource: "speaker", withExtension: "mlmodelc") { return u }
        var folder = Bundle(for: CoreMLSpeakerEmbedder.self).bundleURL
        while folder.path != "/" {
            let u = folder.appendingPathComponent("Models/\(name)")
            if files.fileExists(atPath: u.path) { return u }
            folder.deleteLastPathComponent()
        }
        return nil
    }()

    /// The voice model, or the built-in spectral embedder if this Mac cannot load it.
    public static func best() -> any SpeakerEmbedder {
        modelURL.flatMap(CoreMLSpeakerEmbedder.init(url:)) ?? SpectralSpeakerEmbedder()
    }

    /// Cosine similarity of two embeddings (both are L2-normalised, so the dot product).
    public static func similarity(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot: Float = 0
        vDSP_dotpr(a, 1, b, 1, &dot, vDSP_Length(a.count))
        let na = norm(a), nb = norm(b)
        guard na > 1e-9, nb > 1e-9 else { return 0 }
        return dot / (na * nb)
    }

    static func norm(_ v: [Float]) -> Float {
        var s: Float = 0
        vDSP_svesq(v, 1, &s, vDSP_Length(v.count))
        return s.squareRoot()
    }

    static func normalized(_ v: [Float]) -> [Float] {
        let n = norm(v)
        guard n > 1e-9 else { return v }
        return v.map { $0 / n }
    }
}

// MARK: Features

/// Log-mel filterbank on 16 kHz audio: 25 ms Hamming windows every 10 ms, 512-point FFT.
struct LogMelFrontEnd: Sendable {
    static let sampleRate: Float = 16000
    static let window = 400
    static let hop = 160
    static let fftSize = 512
    static let bins = fftSize / 2 + 1
    let bands: Int
    /// Dense triangular filters, bins × bands (row-major), for one matrix multiply per utterance.
    private let filterMatrix: [Float]
    private let hamming: [Float]

    init(bands: Int = 40, lowHz: Float = 20, highHz: Float = 7800) {
        self.bands = bands
        func mel(_ f: Float) -> Float { 2595 * log10(1 + f / 700) }
        func hz(_ m: Float) -> Float { 700 * (pow(10, m / 2595) - 1) }
        let lo = mel(lowHz), hi = mel(highHz)
        let points = (0...(bands + 1)).map { hz(lo + (hi - lo) * Float($0) / Float(bands + 1)) }
        let binHz = Self.sampleRate / Float(Self.fftSize)
        var m = [Float](repeating: 0, count: Self.bins * bands)
        for b in 0..<bands {
            let l = points[b], c = points[b + 1], r = points[b + 2]
            var any = false
            for k in 1..<Self.bins {
                let fk = Float(k) * binHz
                guard fk > l, fk < r else { continue }
                let w = fk <= c ? (fk - l) / max(c - l, 1e-3) : (r - fk) / max(r - c, 1e-3)
                if w > 0 { m[k * bands + b] = w; any = true }
            }
            // Narrow low bands may fall between bins: take the nearest bin.
            if !any { m[min(Self.bins - 1, max(1, Int((c / binHz).rounded()))) * bands + b] = 1 }
        }
        filterMatrix = m
        hamming = (0..<Self.window).map { 0.54 - 0.46 * cos(2 * Float.pi * Float($0) / Float(Self.window - 1)) }
    }

    struct Frames {
        /// count × bands, row-major, natural log.
        var mel: [Float]
        var count: Int
        var bands: Int
        /// Each frame's level in dB.
        var energyDB: [Float]
        /// Each frame's pitch in Hz, 0 when unvoiced (only when asked for).
        var pitch: [Float]
        func row(_ i: Int) -> ArraySlice<Float> { mel[(i * bands)..<((i + 1) * bands)] }
    }

    func frames(_ samples: [Float], pitch wantPitch: Bool = false) -> Frames {
        guard samples.count >= Self.window else { return Frames(mel: [], count: 0, bands: bands, energyDB: [], pitch: []) }
        let count = 1 + (samples.count - Self.window) / Self.hop
        let log2n = vDSP_Length(9)
        let half = Self.fftSize / 2
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return Frames(mel: [], count: 0, bands: bands, energyDB: [], pitch: []) }
        defer { vDSP_destroy_fftsetup(setup) }
        // Pre-emphasis over the whole signal.
        var emphasized = [Float](repeating: 0, count: samples.count)
        emphasized[0] = samples[0]
        samples.withUnsafeBufferPointer { sp in
            emphasized.withUnsafeMutableBufferPointer { ep in
                var k: Float = -0.97
                vDSP_vsma(sp.baseAddress!, 1, &k, sp.baseAddress! + 1, 1, ep.baseAddress! + 1, 1, vDSP_Length(samples.count - 1))
            }
        }
        var power = [Float](repeating: 0, count: count * Self.bins)
        var energy = [Float](repeating: 0, count: count)
        var pitch = [Float](repeating: 0, count: wantPitch ? count : 0)
        var frame = [Float](repeating: 0, count: Self.fftSize)
        var real = [Float](repeating: 0, count: half)
        var imag = [Float](repeating: 0, count: half)
        for i in 0..<count {
            let start = i * Self.hop
            var e: Float = 0
            samples.withUnsafeBufferPointer { vDSP_svesq($0.baseAddress! + start, 1, &e, vDSP_Length(Self.window)) }
            energy[i] = 10 * log10(max(e / Float(Self.window), 1e-12))
            emphasized.withUnsafeBufferPointer { ep in
                vDSP_vmul(ep.baseAddress! + start, 1, hamming, 1, &frame, 1, vDSP_Length(Self.window))
            }
            real.withUnsafeMutableBufferPointer { rp in
                imag.withUnsafeMutableBufferPointer { ip in
                    var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                    frame.withUnsafeBufferPointer { fp in
                        fp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) {
                            vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half))
                        }
                    }
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                    power.withUnsafeMutableBufferPointer { pp in
                        let row = pp.baseAddress! + i * Self.bins
                        let dc = rp[0], ny = ip[0]
                        rp[0] = 0
                        ip[0] = 0
                        vDSP_zvmags(&split, 1, row, 1, vDSP_Length(half))
                        row[0] = dc * dc
                        row[half] = ny * ny
                    }
                }
            }
        }
        // Pitch: autocorrelation of each frame without pre-emphasis, 70–400 Hz.
        if wantPitch {
            let minLag = Int(Self.sampleRate / 400), maxLag = Int(Self.sampleRate / 70)
            var ac = [Float](repeating: 0, count: maxLag + 1)
            for i in 0..<count {
                let start = i * Self.hop
                samples.withUnsafeBufferPointer { sp in
                    let base = sp.baseAddress! + start
                    var e0: Float = 0
                    vDSP_svesq(base, 1, &e0, vDSP_Length(Self.window))
                    guard e0 > 1e-6 else { return }
                    for lag in minLag...maxLag {
                        var d: Float = 0
                        vDSP_dotpr(base, 1, base + lag, 1, &d, vDSP_Length(Self.window - lag))
                        ac[lag] = d / e0
                    }
                    var best: Float = 0
                    var bestLag = 0
                    for lag in minLag...maxLag where ac[lag] > best { best = ac[lag]; bestLag = lag }
                    if best > 0.45 { pitch[i] = Self.sampleRate / Float(bestLag) }
                }
            }
        }
        // Mel energies: power (count × bins) · filters (bins × bands).
        var mel = [Float](repeating: 0, count: count * bands)
        vDSP_mmul(power, 1, filterMatrix, 1, &mel, 1, vDSP_Length(count), vDSP_Length(bands), vDSP_Length(Self.bins))
        var floor: Float = 1e-10
        vDSP_vthr(mel, 1, &floor, &mel, 1, vDSP_Length(mel.count))
        var n = Int32(mel.count)
        mel.withUnsafeMutableBufferPointer { vvlogf($0.baseAddress!, $0.baseAddress!, &n) }
        return Frames(mel: mel, count: count, bands: bands, energyDB: energy, pitch: pitch)
    }

    /// Which frames carry voice: within 35 dB of the loudest frame and above an absolute floor.
    static func voicedMask(_ energyDB: [Float]) -> [Bool] {
        guard let top = energyDB.max() else { return [] }
        return energyDB.map { $0 > top - 35 && $0 > -65 }
    }

    /// Which frames of 16 kHz samples carry voice.
    static func voiced(_ samples: [Float]) -> [Bool] {
        guard samples.count >= window else { return [] }
        let count = 1 + (samples.count - window) / hop
        var energy = [Float](repeating: 0, count: count)
        samples.withUnsafeBufferPointer { sp in
            for i in 0..<count {
                var e: Float = 0
                vDSP_svesq(sp.baseAddress! + i * hop, 1, &e, vDSP_Length(window))
                energy[i] = 10 * log10(max(e / Float(window), 1e-12))
            }
        }
        return voicedMask(energy)
    }

    static func seconds(_ frames: Int) -> Double { Double(frames) * Double(hop) / Double(sampleRate) }

    /// Seconds of voice in 16 kHz samples.
    static func voiceSeconds(_ samples: [Float]) -> Double { seconds(voiced(samples).count { $0 }) }
}

// MARK: Spectral embedder

/// The built-in embedder, no model needed: MFCC statistics of the voiced frames.
///
/// Per frame: 20 cepstral coefficients (DCT of 40 log-mel bands) and their deltas. Cepstral mean
/// normalisation removes the channel from the frame features; the embedding is then the per-utterance
/// mean of the raw cepstra (the voice's average spectral shape, kept because profiles are per
/// microphone), the standard deviation of the normalised cepstra, the standard deviation of the
/// deltas, and a histogram of the voice's pitch. Each block is liftered (higher coefficients weigh
/// more), L2-normalised and weighted, and the whole vector is L2-normalised. Far weaker than a trained
/// model; good enough to tell clearly different voices apart, and measured by spike S7.
public struct SpectralSpeakerEmbedder: SpeakerEmbedder {
    public static let coefficients = 20
    /// Minimum voiced audio for an embedding.
    public static let minimumVoice: Double = 0.8
    public struct Options: Sendable {
        // Chosen by a grid search on seven `say` voices (enrol on three sentences, score five
        // others): the mean spectral shape and pitch carry most of the identity; the spreads add
        // a little noise but keep some robustness to content. Provisional until spike S7.
        public var meanWeight: Float = 2.0
        public var stdWeight: Float = 0.5
        public var deltaWeight: Float = 0.4
        public var pitchWeight: Float = 0.6
        /// Lifter: coefficient k weighs 1 + slope · k.
        public var lifterSlope: Float = 1.0
        public init() {}
    }
    public var options: Options
    let frontEnd = LogMelFrontEnd(bands: 40)
    private let dct: [Float]

    public init(options: Options = Options()) {
        self.options = options
        let n = Self.coefficients, bands = 40
        // bands × n, row-major.
        var d = [Float](repeating: 0, count: bands * n)
        for b in 0..<bands { for k in 0..<n { d[b * n + k] = cos(Float.pi * Float(k) * (Float(b) + 0.5) / Float(bands)) } }
        dct = d
    }

    /// Pitch histogram bins: log-spaced from 70 to 400 Hz.
    static let pitchBins = 16

    public func embed(_ samples16k: [Float]) -> [Float]? {
        let f = frontEnd.frames(samples16k, pitch: options.pitchWeight > 0)
        let mask = LogMelFrontEnd.voicedMask(f.energyDB)
        let voiced = (0..<f.count).filter { mask[$0] }
        guard Double(voiced.count) * 0.01 >= Self.minimumVoice else { return nil }
        let n = Self.coefficients
        let t = f.count
        // Cepstra: mel (t × bands) · dct (bands × n).
        var cep = [Float](repeating: 0, count: t * n)
        vDSP_mmul(f.mel, 1, dct, 1, &cep, 1, vDSP_Length(t), vDSP_Length(n), vDSP_Length(f.bands))
        // Deltas over ±2 frames.
        var delta = [Float](repeating: 0, count: t * n)
        for i in 0..<t {
            let p1 = min(t - 1, i + 1), p2 = min(t - 1, i + 2), m1 = max(0, i - 1), m2 = max(0, i - 2)
            for k in 0..<n {
                delta[i * n + k] = ((cep[p1 * n + k] - cep[m1 * n + k]) + 2 * (cep[p2 * n + k] - cep[m2 * n + k])) / 10
            }
        }
        let count = Float(voiced.count)
        var mean = [Float](repeating: 0, count: n), sq = [Float](repeating: 0, count: n)
        var dmean = [Float](repeating: 0, count: n), dsq = [Float](repeating: 0, count: n)
        for i in voiced {
            for k in 0..<n {
                let c = cep[i * n + k], d = delta[i * n + k]
                mean[k] += c; sq[k] += c * c
                dmean[k] += d; dsq[k] += d * d
            }
        }
        // Cepstral mean normalisation: the spread is taken around the utterance's own mean.
        let std = (0..<n).map { k -> Float in let m = mean[k] / count; return max(0, sq[k] / count - m * m).squareRoot() }
        let dstd = (0..<n).map { k -> Float in let m = dmean[k] / count; return max(0, dsq[k] / count - m * m).squareRoot() }
        let lifter: (Int) -> Float = { 1 + options.lifterSlope * Float($0) }
        // c0 is loudness: left out of the mean block.
        let meanBlock = (1..<n).map { mean[$0] / count * lifter($0) }
        let stdBlock = (0..<n).map { std[$0] * lifter($0) }
        let deltaBlock = (0..<n).map { dstd[$0] * lifter($0) }
        var out = SpeakerEmbedders.normalized(meanBlock).map { $0 * options.meanWeight }
            + SpeakerEmbedders.normalized(stdBlock).map { $0 * options.stdWeight }
            + SpeakerEmbedders.normalized(deltaBlock).map { $0 * options.deltaWeight }
        if options.pitchWeight > 0 {
            // Soft histogram of log pitch over the voiced frames.
            var hist = [Float](repeating: 0, count: Self.pitchBins)
            let lo = log(Float(70)), hi = log(Float(400))
            for i in voiced where f.pitch[i] > 0 {
                let x = (log(f.pitch[i]) - lo) / (hi - lo) * Float(Self.pitchBins - 1)
                let b = Int(x.rounded(.down)), frac = x - Float(b)
                if b >= 0, b < Self.pitchBins { hist[b] += 1 - frac }
                if b + 1 >= 0, b + 1 < Self.pitchBins { hist[b + 1] += frac }
            }
            out += SpeakerEmbedders.normalized(hist).map { $0 * options.pitchWeight }
        }
        return SpeakerEmbedders.normalized(out)
    }
}

// MARK: Core ML embedder

/// A speaker-verification model compiled for Core ML, placed by the user at
/// `SpeakerEmbedders.modelURL`. Its input is inspected: a 1-D array takes raw 16 kHz audio, a 2-D
/// or 3-D array takes a log-mel matrix with as many bands as its smaller feature dimension. The
/// first multi-array output is the embedding. Anything unexpected makes `init` or `embed` nil.
public final class CoreMLSpeakerEmbedder: SpeakerEmbedder, @unchecked Sendable {
    private let model: MLModel
    private let inputName: String
    private let inputShape: [Int]
    private let flexible: Bool
    private let outputName: String
    private let lock = NSLock()
    private enum Layout { case audio, mel(bands: Int, framesAxisFirst: Bool) }
    private let layout: Layout
    public let id: String
    /// Provisional, from seven synthetic `say` voices with ReDimNet2-B6 (SpeakerTests): a voice's
    /// own lines scored 0.88–0.94 against its profile, other voices at most 0.66 (similar female
    /// voices). Real microphones score lower than synthetic speech, so "you" starts at 0.75 and
    /// between the two is unsure (no send, delete or pay). Spike S7 sets them from your recordings.
    public let accept: Float = CoreMLSpeakerEmbedder.defaultAccept
    public let reject: Float = CoreMLSpeakerEmbedder.defaultReject
    public static let defaultAccept: Float = 0.75
    public static let defaultReject: Float = 0.55

    public init?(url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let config = MLModelConfiguration()
        config.computeUnits = .all
        guard let model = try? MLModel(contentsOf: url, configuration: config) else { return nil }
        let inputs = model.modelDescription.inputDescriptionsByName
        guard let (name, desc) = inputs.first(where: { $0.value.type == .multiArray }),
              let constraint = desc.multiArrayConstraint else { return nil }
        let outputs = model.modelDescription.outputDescriptionsByName
        guard let out = outputs.first(where: { $0.value.type == .multiArray })?.key else { return nil }
        let shape = constraint.shape.map(\.intValue)
        // Drop leading batch/channel dimensions of size 1.
        let core = shape.drop { $0 == 1 }.map { $0 }
        self.model = model
        inputName = name
        inputShape = shape
        outputName = out
        flexible = constraint.shapeConstraint.type == .range
        // The weights' size tells models apart without reading them.
        let weights = url.appendingPathComponent("weights/weight.bin").path
        let size = (try? FileManager.default.attributesOfItem(atPath: weights)[.size] as? Int) ?? 0
        id = "coreml-\(size)"
        switch core.count {
        case 1:
            layout = .audio
        case 2:
            // The band axis is the smaller one (40, 64, 80); frames are many.
            let bands = min(core[0], core[1])
            guard bands >= 20, bands <= 128 else { return nil }
            layout = .mel(bands: bands, framesAxisFirst: core[1] == bands)
        default:
            return nil
        }
    }

    static func fill(_ x: [Float], to n: Int) -> [Float] {
        guard !x.isEmpty else { return [Float](repeating: 0, count: n) }
        if x.count >= n { let start = (x.count - n) / 2; return Array(x[start..<(start + n)]) }
        return (0..<n).map { x[$0 % x.count] }
    }

    public func embed(_ samples16k: [Float]) -> [Float]? {
        guard LogMelFrontEnd.voiceSeconds(samples16k) >= SpectralSpeakerEmbedder.minimumVoice else { return nil }
        let array: MLMultiArray
        switch layout {
        case .audio:
            let length = inputShape.last ?? samples16k.count
            let target = flexible ? samples16k.count : length
            guard let a = try? MLMultiArray(shape: inputShape.dropLast().map { NSNumber(value: $0) } + [NSNumber(value: target)], dataType: .float32) else { return nil }
            // A fixed window: short speech is repeated to fill it, long speech is centre-cropped
            // (silence padding would change the voice the model hears).
            let window = Self.fill(samples16k, to: target)
            let p = a.dataPointer.bindMemory(to: Float.self, capacity: target)
            for i in 0..<target { p[i] = window[i] }
            array = a
        case .mel(let bands, let framesFirst):
            let fr = LogMelFrontEnd(bands: bands).frames(samples16k)
            guard fr.count > 0 else { return nil }
            let mel = (0..<fr.count).map { Array(fr.row($0)) }
            let core = inputShape.drop { $0 == 1 }.map { $0 }
            let fixedFrames = framesFirst ? core[0] : core[1]
            let frames = flexible ? mel.count : fixedFrames
            let lead = Array(inputShape.prefix(inputShape.count - 2))
            let shape = lead + (framesFirst ? [frames, bands] : [bands, frames])
            guard let a = try? MLMultiArray(shape: shape.map { NSNumber(value: $0) }, dataType: .float32) else { return nil }
            for f in 0..<frames {
                for b in 0..<bands {
                    let v = f < mel.count ? mel[f][b] : 0
                    a[framesFirst ? f * bands + b : b * frames + f] = NSNumber(value: v)
                }
            }
            array = a
        }
        let result: MLFeatureProvider? = lock.withLock {
            guard let input = try? MLDictionaryFeatureProvider(dictionary: [inputName: MLFeatureValue(multiArray: array)]) else { return nil }
            return try? model.prediction(from: input)
        }
        guard let out = result?.featureValue(for: outputName)?.multiArrayValue, out.count > 0 else { return nil }
        let v = (0..<out.count).map { out[$0].floatValue }
        guard v.allSatisfy({ $0.isFinite }) else { return nil }
        return SpeakerEmbedders.normalized(v)
    }
}

// MARK: Profiles

/// The user's voice on one kind of microphone. Only the embedding is kept.
public struct VoiceProfile: Codable, Sendable, Equatable {
    public var embedding: [Float]
    /// The embedder that made it; nil in profiles saved before models had ids (the spectral one).
    public var embedder: String?
    /// How many utterances the centroid averages.
    public var count: Int
    /// "built-in", "headset", "usb" or "other".
    public var micKind: String
    public var updatedAt: Date

    public init(embedding: [Float], count: Int, micKind: String, updatedAt: Date = Date(), embedder: String? = nil) {
        self.embedding = embedding
        self.embedder = embedder
        self.count = count
        self.micKind = micKind
        self.updatedAt = updatedAt
    }
}

/// Where profiles are kept. The Keychain in the app; memory in tests.
public protocol VoiceProfileStorage: Sendable {
    func read(account: String) -> Data?
    func write(_ data: Data, account: String) -> Bool
    func delete(account: String)
}

/// Generic-password items in the login Keychain, this device only.
public struct KeychainProfileStorage: VoiceProfileStorage {
    public let service: String
    public init(service: String = "dev.fasty.Fasty") { self.service = service }

    public func read(account: String) -> Data? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account,
            kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess else { return nil }
        return out as? Data
    }

    public func write(_ data: Data, account: String) -> Bool {
        delete(account: account)
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account,
            kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    public func delete(account: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
    }
}

/// In memory, for tests and previews.
public final class MemoryProfileStorage: VoiceProfileStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]
    public init() {}
    public func read(account: String) -> Data? { lock.withLock { items[account] } }
    public func write(_ data: Data, account: String) -> Bool { lock.withLock { items[account] = data }; return true }
    public func delete(account: String) { _ = lock.withLock { items.removeValue(forKey: account) } }
}

/// One profile per microphone kind, in the Keychain under `voice-profile-<micKind>`.
public struct VoiceProfileStore: Sendable {
    public static let micKinds = ["built-in", "headset", "usb", "other"]
    let storage: any VoiceProfileStorage

    public init(storage: any VoiceProfileStorage = KeychainProfileStorage()) { self.storage = storage }

    static func account(_ micKind: String) -> String { "voice-profile-\(micKind)" }

    public func load(micKind: String) -> VoiceProfile? {
        guard let d = storage.read(account: Self.account(micKind)) else { return nil }
        return try? JSONDecoder().decode(VoiceProfile.self, from: d)
    }

    @discardableResult
    public func save(_ profile: VoiceProfile) -> Bool {
        guard let d = try? JSONEncoder().encode(profile) else { return false }
        return storage.write(d, account: Self.account(profile.micKind))
    }

    public func removeAll() {
        for k in Self.micKinds { storage.delete(account: Self.account(k)) }
    }

    /// The mic kinds that have a profile.
    public func kinds() -> [String] { Self.micKinds.filter { load(micKind: $0) != nil } }
}

// MARK: Checker

public enum SpeakerError: Error, LocalizedError, Equatable {
    case tooLittleVoice
    public var errorDescription: String? { "Not enough speech was heard. Please read the sentence again, a little louder." }
}

/// Compares an utterance with the user's profile for the microphone in use (plan 5.3).
public final class SpeakerChecker: @unchecked Sendable {
    /// Provisional thresholds, from seven synthetic `say` voices with the spectral embedder
    /// (SpeakerTests): a voice's own lines scored 0.947–0.99 against its profile; other voices at most
    /// 0.936, and similar-sounding female voices 0.85–0.93. Real microphones and rooms vary more:
    /// spike S7 sets them from the user's own recordings.
    public static let defaultAccept: Float = 0.95
    public static let defaultReject: Float = 0.93

    public let embedder: any SpeakerEmbedder
    public let store: VoiceProfileStore
    /// At or above: `.me`.
    public var acceptThreshold: Float
    /// At or below: `.other`. Between: `.unsure`.
    public var rejectThreshold: Float
    /// Adaptation averages at most this many utterances, so new speech keeps a weight of at least
    /// 1 / (cap + 1) and the profile follows a cold or a new microphone.
    public var adaptationCap = 20
    private let lock = NSLock()
    private var cache: [String: VoiceProfile] = [:]

    public init(embedder: any SpeakerEmbedder = SpeakerEmbedders.best(), store: VoiceProfileStore = VoiceProfileStore(),
                acceptThreshold: Float? = nil, rejectThreshold: Float? = nil) {
        self.embedder = embedder
        self.store = store
        self.acceptThreshold = acceptThreshold ?? embedder.accept
        self.rejectThreshold = rejectThreshold ?? embedder.reject
    }

    /// The microphone kinds with a profile this model can use.
    public func usableKinds() -> [String] { VoiceProfileStore.micKinds.filter { profile($0) != nil } }

    /// A profile this model can use (one from another model means voice setup again).
    public var hasProfile: Bool { VoiceProfileStore.micKinds.contains { profile($0) != nil } }

    func profile(_ micKind: String) -> VoiceProfile? {
        if let p = lock.withLock({ cache[micKind] }) { return p }
        // A profile made by another model can't be compared: as if there were none.
        guard let p = store.load(micKind: micKind), (p.embedder ?? "spectral-v1") == embedder.id else { return nil }
        lock.withLock { cache[micKind] = p }
        return p
    }

    /// The profile for this mic, else the others (a new mic starts from the voice you have).
    func candidates(_ micKind: String) -> [VoiceProfile] {
        if let p = profile(micKind) { return [p] }
        return VoiceProfileStore.micKinds.filter { $0 != micKind }.compactMap { profile($0) }
    }

    /// Similarity with your voice, or nil (no profile, or too little voice).
    public func score(_ samples16k: [Float], micKind: String) -> Float? {
        let profiles = candidates(micKind)
        guard !profiles.isEmpty, let e = embedder.embed(samples16k) else { return nil }
        return profiles.map { SpeakerEmbedders.similarity(e, $0.embedding) }.max()
    }

    public func classify(score: Float) -> SpeakerMatch {
        if score >= acceptThreshold { return .me }
        if score <= rejectThreshold { return .other }
        return .unsure
    }

    public func check(_ samples16k: [Float], micKind: String) -> SpeakerMatch {
        let profiles = candidates(micKind)
        guard !profiles.isEmpty else { return .unknown }
        guard let e = embedder.embed(samples16k) else { return .unsure }
        return classify(score: profiles.map { SpeakerEmbedders.similarity(e, $0.embedding) }.max() ?? 0)
    }

    /// One reading of the voice on the audio of an utterance heard so far (SECOND_RUN_PLAN 3.E):
    /// the similarity with your voice, how much voice it was made on, and the answer that much
    /// audio supports (`SpeakerEvidence`). `.unknown` with no profile; `.unsure` with too little
    /// voice to compare.
    public func reading(_ samples16k: [Float], micKind: String, voiceSeconds: Double, final: Bool) -> SpeakerReading {
        let profiles = candidates(micKind)
        guard !profiles.isEmpty else { return SpeakerReading(.unknown, voiceSeconds: voiceSeconds) }
        let score = embedder.embed(samples16k).flatMap { e in profiles.map { SpeakerEmbedders.similarity(e, $0.embedding) }.max() }
        let match = SpeakerEvidence.verdict(score: score, voiceSeconds: voiceSeconds, accept: acceptThreshold, reject: rejectThreshold, final: final)
        return SpeakerReading(match, score: score, voiceSeconds: voiceSeconds)
    }

    /// Enrolment from the readings (three of about 6 s). Replaces the profile for this mic.
    @discardableResult
    public func enrol(samples: [[Float]], micKind: String) throws -> VoiceProfile {
        let embeddings = samples.compactMap { embedder.embed($0) }
        guard embeddings.count >= max(1, samples.count - 1), let first = embeddings.first else { throw SpeakerError.tooLittleVoice }
        var sum = [Float](repeating: 0, count: first.count)
        for e in embeddings { vDSP_vadd(sum, 1, e, 1, &sum, 1, vDSP_Length(sum.count)) }
        let p = VoiceProfile(embedding: SpeakerEmbedders.normalized(sum), count: embeddings.count, micKind: micKind, embedder: embedder.id)
        store.save(p)
        lock.withLock { cache[micKind] = p }
        return p
    }

    /// Accepted push-to-talk speech moves the profile for this mic towards it. Speech that is
    /// clearly another voice is not used. A mic with no profile yet starts from the closest one.
    /// Returns whether the profile changed.
    @discardableResult
    public func adapt(samples: [Float], micKind: String) -> Bool {
        guard let e = embedder.embed(samples) else { return false }
        if let p = profile(micKind) {
            guard SpeakerEmbedders.similarity(e, p.embedding) > rejectThreshold else { return false }
            let n = Float(min(p.count, adaptationCap))
            let mixed = zip(p.embedding, e).map { ($0 * n + $1) / (n + 1) }
            let updated = VoiceProfile(embedding: SpeakerEmbedders.normalized(mixed), count: p.count + 1, micKind: micKind, embedder: embedder.id)
            store.save(updated)
            lock.withLock { cache[micKind] = updated }
            return true
        }
        let others = candidates(micKind)
        guard let best = others.max(by: { SpeakerEmbedders.similarity(e, $0.embedding) < SpeakerEmbedders.similarity(e, $1.embedding) }),
              SpeakerEmbedders.similarity(e, best.embedding) > rejectThreshold else { return false }
        let seeded = VoiceProfile(embedding: SpeakerEmbedders.normalized(zip(best.embedding, e).map { ($0 + $1) / 2 }), count: 2, micKind: micKind, embedder: embedder.id)
        store.save(seeded)
        lock.withLock { cache[micKind] = seeded }
        return true
    }

    /// Forget every profile (Settings, "Forget my voice").
    public func removeAll() {
        store.removeAll()
        lock.withLock { cache.removeAll() }
    }
}

// MARK: Enrolment

/// Voice set-up: one short passage read aloud in one go (plan 5.3). The app starts the reading,
/// feeds the Ear's 16 kHz samples (`Ear.onSamples16k`), stops it, and enrols. The recording is cut
/// into pieces, each its own sample of the voice, so the profile rests on several of them.
public final class VoiceEnrolment: @unchecked Sendable {
    /// About 25 s read aloud, with varied vowels, nasals, fricatives and plosives.
    public static let passage = "Please check my calendar for Thursday and move the budget meeting to half past four. Then open YouTube, search for the latest cricket highlights, and play the first video. The quick brown fox jumps over the lazy dog, while she sells fresh mangoes, juicy oranges and sweet grapes at the busy market every Sunday morning."
    /// Seconds of voice a profile needs.
    public static let needed = 10.0
    /// Seconds of silence after which a reading that has enough voice is over.
    public static let pause = 1.8
    /// Seconds of voice in one piece.
    static let pieceVoice = 3.0

    private let lock = NSLock()
    private var current: [Float]?
    private var reading: [Float] = []

    public init() {}

    public func startReading() { lock.withLock { current = []; reading = [] } }

    public func feed(_ samples16k: [Float]) {
        lock.withLock { current?.append(contentsOf: samples16k) }
    }

    /// How far the reading is, 0…1 of the voice it needs, and whether it ended by itself: enough
    /// voice, then a pause.
    public func progress() -> (heard: Double, over: Bool) {
        let mask = LogMelFrontEnd.voiced(lock.withLock { current ?? [] })
        let voice = LogMelFrontEnd.seconds(mask.count { $0 })
        let quiet = LogMelFrontEnd.seconds(mask.reversed().prefix { !$0 }.count)
        return (min(1, voice / Self.needed), voice >= Self.needed && quiet >= Self.pause)
    }

    /// Ends the reading. Whether it had enough voice; one that had not is dropped, to be read again.
    @discardableResult
    public func stopReading() -> Bool {
        lock.withLock {
            let samples = current ?? []
            current = nil
            guard LogMelFrontEnd.voiceSeconds(samples) >= Self.needed else { return false }
            reading = samples
            return true
        }
    }

    /// The recording in pieces with equal voice.
    static func pieces(_ samples: [Float]) -> [[Float]] {
        let mask = LogMelFrontEnd.voiced(samples)
        let voice = mask.count { $0 }
        let count = Int(LogMelFrontEnd.seconds(voice) / pieceVoice)
        guard count > 1 else { return [samples] }
        var out: [[Float]] = [], from = 0, seen = 0
        for (i, v) in mask.enumerated() where v {
            seen += 1
            guard out.count < count - 1, seen * count >= voice * (out.count + 1) else { continue }
            let to = i * LogMelFrontEnd.hop
            out.append(Array(samples[from..<to]))
            from = to
        }
        out.append(Array(samples[from...]))
        return out
    }

    /// Enrols from the reading, then forgets the audio.
    @discardableResult
    public func finish(checker: SpeakerChecker, micKind: String) throws -> VoiceProfile {
        let r = lock.withLock { defer { reading = [] }; return reading }
        return try checker.enrol(samples: Self.pieces(r), micKind: micKind)
    }

    public func reset() { lock.withLock { reading = []; current = nil } }
}

// MARK: Audio files

public enum AudioFileReader {
    /// A whole audio file as 16 kHz mono float samples (tests, bench and spikes).
    public static func samples16k(_ url: URL) throws -> [Float] {
        try AudioResampler.samples(ofFile: url, rate: 16000)
    }
}
