import CoreAudio
import Foundation

/// What other apps are doing with audio (conversation plan 4.2, section 6 rule 3): another app
/// recording (a call) or audio playing through speakers. While another app records, hands-free
/// speech is for someone else (`Gate`); sound from speakers makes it weak, because the Mac's microphone may be hearing another person or a
/// video rather than the user.
public struct AudioActivity: Sendable, Equatable {
    /// Another app has the microphone open.
    public var otherAppRecording: Bool
    /// Another app is playing sound, and the output is speakers rather than headphones.
    public var playingThroughSpeakers: Bool
    public var outputIsHeadphones: Bool
    /// The apps (bundle IDs) that have the microphone open, the Mac's own speech services left out.
    public var recordingApps: [String] = []

    public var risky: Bool { otherAppRecording || playingThroughSpeakers }

    /// Why speech may not be the user's right now, for traces.
    public var reason: String? {
        if otherAppRecording { return "Another app is using the mic" }
        if playingThroughSpeakers { return "Sound is playing" }
        return nil
    }

    public init(otherAppRecording: Bool = false, playingThroughSpeakers: Bool = false, outputIsHeadphones: Bool = false) {
        self.otherAppRecording = otherAppRecording
        self.playingThroughSpeakers = playingThroughSpeakers
        self.outputIsHeadphones = outputIsHeadphones
    }

    /// Reads the current state from Core Audio (a few property reads; cheap enough to poll each second).
    public static func current(ownPID: pid_t = getpid()) -> AudioActivity {
        var recording = false
        var playing = false
        var recordingApps: [String] = []
        for process in processes() {
            let pid: pid_t = property(process, kAudioProcessPropertyPID, pid_t(0))
            guard pid != ownPID, pid > 0 else { continue }
            let bundle = bundleID(process)
            if property(process, kAudioProcessPropertyIsRunningInput, UInt32(0)) != 0, countsAsRecording(bundle) {
                recording = true
                if let bundle, !bundle.isEmpty { recordingApps.append(bundle) }
            }
            if property(process, kAudioProcessPropertyIsRunningOutput, UInt32(0)) != 0, countsAsPlaying(bundle) { playing = true }
        }
        let headphones = outputIsHeadphones()
        var a = AudioActivity(otherAppRecording: recording, playingThroughSpeakers: playing && !headphones, outputIsHeadphones: headphones)
        a.recordingApps = recordingApps
        return a
    }

    /// The Mac's own speech services keep the microphone open all the time ("Hey Siri",
    /// dictation): they are not another app listening in.
    static let systemListeners = ["com.apple.CoreSpeech", "com.apple.corespeech", "com.apple.siri", "com.apple.Siri", "com.apple.assistant",
                                  "com.apple.speech", "com.apple.SpeechRecognitionCore", "com.apple.dictation", "com.apple.accessibility"]

    public static func countsAsRecording(_ bundle: String?) -> Bool {
        guard let b = bundle, !b.isEmpty else { return true }
        return !systemListeners.contains { b.hasPrefix($0) }
    }

    /// Many apps keep a silent sound channel open (chat apps, Electron apps): only apps that
    /// play speech-like media or calls count as playing through the speakers.
    static let mediaPlayers = ["com.apple.Safari", "com.apple.WebKit", "com.google.Chrome", "org.mozilla.firefox", "company.thebrowser",
                               "com.microsoft.edgemac", "com.brave.Browser", "com.operasoftware", "com.vivaldi", "com.apple.Music",
                               "com.apple.TV", "com.apple.podcasts", "com.apple.QuickTimePlayerX", "com.spotify.client", "org.videolan.vlc",
                               "com.colliderli.iina", "us.zoom", "com.microsoft.teams", "com.cisco.webex", "com.apple.FaceTime",
                               "com.tinyspeck.slackmacgap", "net.whatsapp.WhatsApp", "desktop.WhatsApp", "com.hnc.Discord", "tv.plex",
                               "com.netflix", "com.amazon.aiv", "com.google.android.youtube", "com.apple.avconferenced"]

    public static func countsAsPlaying(_ bundle: String?) -> Bool {
        guard let b = bundle, !b.isEmpty else { return false }
        return mediaPlayers.contains { b.hasPrefix($0) }
    }

    static func bundleID(_ process: AudioObjectID) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyBundleID, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(process, &address, 0, nil, &size, $0) }
        guard status == noErr, let v = value else { return nil }
        return v.takeRetainedValue() as String
    }

    /// Built-in output with headphones plugged in, or a Bluetooth device (most often earbuds).
    /// Anything else (built-in speakers, a display, AirPlay, USB) is treated as speakers.
    static func outputIsHeadphones() -> Bool {
        let device: AudioObjectID = property(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, AudioObjectID(0))
        guard device != 0 else { return false }
        let transport: UInt32 = property(device, kAudioDevicePropertyTransportType, UInt32(0))
        if transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE { return true }
        if transport == kAudioDeviceTransportTypeBuiltIn {
            let source: UInt32 = property(device, kAudioDevicePropertyDataSource, UInt32(0), scope: kAudioObjectPropertyScopeOutput)
            return source == fourCC("hdpn")
        }
        return false
    }

    static func fourCC(_ s: String) -> UInt32 {
        s.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
    }

    static func processes() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    static func property<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ fallback: T,
                            scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> T {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var value = fallback
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) }
        return status == noErr ? value : fallback
    }
}
