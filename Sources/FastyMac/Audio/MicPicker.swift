import CoreAudio
import Foundation

/// An audio input device.
public struct InputDevice: Sendable, Equatable {
    public enum Transport: String, Sendable, Equatable {
        case builtIn, bluetooth, usb, other

        init(_ raw: UInt32) {
            switch raw {
            case kAudioDeviceTransportTypeBuiltIn: self = .builtIn
            case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: self = .bluetooth
            case kAudioDeviceTransportTypeUSB: self = .usb
            default: self = .other
            }
        }

        /// The voice profile's mic kind (same names as `Ear.micKind`).
        public var micKind: String {
            switch self {
            case .builtIn: "built-in"
            case .bluetooth: "headset"
            case .usb: "usb"
            case .other: "other"
            }
        }
    }

    public var id: AudioDeviceID
    public var name: String
    public var uid: String
    public var transport: Transport

    public init(id: AudioDeviceID, name: String, uid: String, transport: Transport) {
        self.id = id
        self.name = name
        self.uid = uid
        self.transport = transport
    }
}

/// Which microphone Fasty opens (plan 5.1). Opening a Bluetooth headset's microphone switches it
/// to the low-quality call profile and spoils music, so while a headset only plays, Fasty uses
/// the Mac's built-in microphone. The headset's mic is used when chosen in Settings, or on a call.
public enum MicPicker {
    /// Every device with input channels.
    public static func inputDevices() -> [InputDevice] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.filter(hasInput).map(device)
    }

    public static func builtInInput() -> InputDevice? {
        inputDevices().first { $0.transport == .builtIn }
    }

    public static func defaultInput() -> InputDevice? {
        let id: AudioDeviceID = AudioActivity.property(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice, AudioDeviceID(0))
        return id == 0 ? nil : device(id)
    }

    public static func defaultOutputTransport() -> InputDevice.Transport? {
        let id: AudioDeviceID = AudioActivity.property(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, AudioDeviceID(0))
        guard id != 0 else { return nil }
        return InputDevice.Transport(AudioActivity.property(id, kAudioDevicePropertyTransportType, UInt32(0)))
    }

    /// The decision, from the current devices: whether to open the built-in mic rather than the default.
    public static func shouldUseBuiltIn(useHeadsetMic: Bool, inCall: Bool) -> Bool {
        shouldUseBuiltIn(defaultInput: defaultInput()?.transport, defaultOutput: defaultOutputTransport(),
                         hasBuiltIn: builtInInput() != nil, useHeadsetMic: useHeadsetMic, inCall: inCall)
    }

    /// The decision table. Built-in when the mic that would open is a Bluetooth headset's (or the
    /// default input is unknown while a headset plays), unless you chose the headset's mic or are on
    /// a call. A USB or other wired mic you chose as default is kept.
    public static func shouldUseBuiltIn(defaultInput: InputDevice.Transport?, defaultOutput: InputDevice.Transport?, hasBuiltIn: Bool,
                                        useHeadsetMic: Bool, inCall: Bool) -> Bool {
        guard hasBuiltIn, !useHeadsetMic, !inCall else { return false }
        switch defaultInput {
        case .bluetooth: return true
        case nil: return defaultOutput == .bluetooth
        case .builtIn, .usb, .other: return false
        }
    }

    /// The device to give `Ear.preferredInputDevice`: the built-in mic when the table says so, else
    /// nil (the system default).
    public static func preferredInput(useHeadsetMic: Bool, inCall: Bool) -> AudioDeviceID? {
        shouldUseBuiltIn(useHeadsetMic: useHeadsetMic, inCall: inCall) ? builtInInput()?.id : nil
    }

    static func hasInput(_ id: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration, mScope: kAudioObjectPropertyScopeInput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return false }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return false }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.contains { $0.mNumberChannels > 0 }
    }

    static func device(_ id: AudioDeviceID) -> InputDevice {
        InputDevice(id: id, name: string(id, kAudioObjectPropertyName) ?? "Microphone", uid: string(id, kAudioDevicePropertyDeviceUID) ?? "",
                    transport: InputDevice.Transport(AudioActivity.property(id, kAudioDevicePropertyTransportType, UInt32(0))))
    }

    static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr, let v = value else { return nil }
        return v.takeRetainedValue() as String
    }
}
