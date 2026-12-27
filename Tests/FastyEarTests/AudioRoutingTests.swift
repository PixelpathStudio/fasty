@testable import FastyEar
import AVFoundation
// CallDetector, MicPicker and PowerState live in FastyMac. These tests compile only when Package.swift
// gives FastyEarTests the "FastyMac" dependency and defines FASTY_EAR_TESTS_MAC (`canImport` alone is
// not enough: the module is found in the build folder but is not linked).
#if FASTY_EAR_TESTS_MAC
@testable import FastyMac
import FastyPlatform
import Testing

@Suite("Audio routing")
struct AudioRoutingTests {
    @Test func callDetection() {
        // Another app holding the mic is always treated as a call (also Apple dictation).
        #expect(CallDetector.isCall(otherAppRecording: true, frontBundleID: nil, windowTitle: nil))
        #expect(CallDetector.isCall(otherAppRecording: true, frontBundleID: "com.tinyspeck.slackmacgap", windowTitle: "general"))
        // Meeting sites in a browser, even with the mic muted.
        #expect(CallDetector.isCall(otherAppRecording: false, frontBundleID: "com.google.Chrome", windowTitle: "Meet - abc-defg-hij"))
        #expect(CallDetector.isCall(otherAppRecording: false, frontBundleID: "com.apple.Safari", windowTitle: "Weekly sync - Google Meet"))
        #expect(CallDetector.isCall(otherAppRecording: false, frontBundleID: "company.thebrowser.Browser", windowTitle: "Microsoft Teams meeting"))
        #expect(CallDetector.isCall(otherAppRecording: false, frontBundleID: "com.microsoft.edgemac", windowTitle: "Webex | Meeting"))
        // Meeting apps' call windows.
        #expect(CallDetector.isCall(otherAppRecording: false, frontBundleID: "us.zoom.xos", windowTitle: "Zoom Meeting"))
        #expect(CallDetector.isCall(otherAppRecording: false, frontBundleID: "com.microsoft.teams2", windowTitle: "Meeting with Ana | Microsoft Teams"))
        // Not calls.
        #expect(!CallDetector.isCall(otherAppRecording: false, frontBundleID: "com.google.Chrome", windowTitle: "YouTube"))
        #expect(!CallDetector.isCall(otherAppRecording: false, frontBundleID: "com.google.Chrome", windowTitle: "Meeting notes - Google Docs"))
        #expect(!CallDetector.isCall(otherAppRecording: false, frontBundleID: "us.zoom.xos", windowTitle: "Zoom Workplace"))
        #expect(!CallDetector.isCall(otherAppRecording: false, frontBundleID: "com.microsoft.teams2", windowTitle: "Chat | Microsoft Teams"))
        #expect(!CallDetector.isCall(otherAppRecording: false, frontBundleID: "com.tinyspeck.slackmacgap", windowTitle: "Huddle"))
        #expect(!CallDetector.isCall(otherAppRecording: false, frontBundleID: "com.apple.FaceTime", windowTitle: "FaceTime"))
        #expect(!CallDetector.isCall(otherAppRecording: false, frontBundleID: "com.apple.Notes", windowTitle: "Google Meet ideas"))
        #expect(!CallDetector.isCall(otherAppRecording: false, frontBundleID: nil, windowTitle: nil))
    }

    @Test func micDecisionTable() {
        typealias T = InputDevice.Transport
        func pick(_ input: T?, _ output: T?, builtIn: Bool = true, headset: Bool = false, call: Bool = false) -> Bool {
            MicPicker.shouldUseBuiltIn(defaultInput: input, defaultOutput: output, hasBuiltIn: builtIn, useHeadsetMic: headset, inCall: call)
        }
        // AirPods only playing: the built-in mic, so music keeps its quality.
        #expect(pick(.bluetooth, .bluetooth))
        #expect(pick(nil, .bluetooth))
        // Chosen in Settings, or on a call: the headset's mic.
        #expect(!pick(.bluetooth, .bluetooth, headset: true))
        #expect(!pick(.bluetooth, .bluetooth, call: true))
        // No built-in mic (a Mac mini): nothing else to use.
        #expect(!pick(.bluetooth, .bluetooth, builtIn: false))
        // Wired or USB mics you chose are kept; the built-in default needs no change.
        #expect(!pick(.usb, .bluetooth))
        #expect(!pick(.builtIn, .bluetooth))
        #expect(!pick(.builtIn, .builtIn))
        #expect(!pick(nil, .builtIn))
        #expect(InputDevice.Transport.bluetooth.micKind == "headset")
        #expect(InputDevice.Transport.builtIn.micKind == "built-in")
    }

    @Test func powerRule() {
        #expect(PowerState.prefersLocal(lowPower: true, percent: 90, onBattery: false))
        #expect(PowerState.prefersLocal(lowPower: false, percent: 19, onBattery: true))
        #expect(!PowerState.prefersLocal(lowPower: false, percent: 20, onBattery: true))
        #expect(!PowerState.prefersLocal(lowPower: false, percent: 10, onBattery: false))
        #expect(!PowerState.prefersLocal(lowPower: false, percent: nil, onBattery: false))
    }

    @Test func callNote() {
        #expect(AudioActivity(otherAppRecording: true).reason == "Another app is using the mic")
    }
}
#endif

@Suite("Who counts as using audio")
struct AudioActivityFilterTests {
    @Test func siriListeningIsNotAnotherAppRecording() {
        #expect(!AudioActivity.countsAsRecording("com.apple.CoreSpeech"))
        #expect(AudioActivity.countsAsRecording("us.zoom.xos"))
        #expect(AudioActivity.countsAsRecording(nil))
    }

    @Test func aSilentChannelIsNotPlaying() {
        #expect(!AudioActivity.countsAsPlaying("com.anthropic.claudefordesktop.helper"))
        #expect(AudioActivity.countsAsPlaying("com.google.Chrome.helper"))
        #expect(AudioActivity.countsAsPlaying("com.apple.WebKit.GPU"))
    }
}

@Suite("Echo cancellation's many channels")
struct ManyChannelTests {
    @Test func nineChannelsBecomeOne() throws {
        let layout = try #require(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 9))
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44100, interleaved: false, channelLayout: layout)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
        buffer.frameLength = 512
        let data = try #require(buffer.floatChannelData)
        for i in 0..<512 { data[0][i] = Float(i) / 512 }
        // Channels past the first carry something else: they are not mixed in.
        for i in 0..<512 { data[3][i] = 1 }
        let out = Ear.monoSamples(buffer)
        #expect(out.count == 512)
        #expect(out[256] == 0.5)
        // The microphone's callback makes the same mono, through the hand-off.
        let handoff = AudioHandoff(sampleRate: 44100)
        Ear.copy(buffer, AVAudioTime(hostTime: 4242), Ear.MicLayout(format), into: handoff)
        let pieces = handoff.drainNow()
        #expect(pieces.count == 1)
        #expect(pieces.first?.samples == out)
        #expect(pieces.first?.hostTime == 4242)
    }
}

@Suite("The Mac's sound, for hours")
struct SystemSoundForHoursTests {
    @inline(never) static func depth() -> UInt {
        var x: UInt8 = 0
        return withUnsafePointer(to: &x) { UInt(bitPattern: $0) }
    }

    /// Each piece of sound once went one wrapping deeper than the last: after a minute of sound
    /// the worker's stack was full and Fasty crashed.
    @Test("A piece of sound is delivered as shallow after 4,000 others as the first")
    func delivery() {
        final class Seen: @unchecked Sendable { var at: [UInt] = [] }
        let seen = Seen()
        let tap = SystemAudioTap()
        tap.setSampleSink { _, _, _ in seen.at.append(Self.depth()) }
        for _ in 0..<4000 { SystemAudioTap.deliver([0], 1, 48000, to: tap.sinks) }
        #expect(seen.at.count == 4000)
        #expect(seen.at.first == seen.at.last, "the stack grows with every piece of sound")
    }
}
