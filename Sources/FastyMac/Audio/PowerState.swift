import Foundation
import IOKit.ps

/// Battery and Low Power Mode (plan phase 6): in Low Power Mode, or under 20 % on battery, smart
/// listening decides on the Mac ("Just talk" on this Mac) instead of streaming to the judge.
public struct PowerState: Sendable, Equatable {
    public var isLowPowerMode: Bool
    /// 0…100, nil without a battery.
    public var batteryPercent: Int?
    public var onBattery: Bool

    public init(isLowPowerMode: Bool, batteryPercent: Int?, onBattery: Bool) {
        self.isLowPowerMode = isLowPowerMode
        self.batteryPercent = batteryPercent
        self.onBattery = onBattery
    }

    public var prefersLocal: Bool {
        Self.prefersLocal(lowPower: isLowPowerMode, percent: batteryPercent, onBattery: onBattery)
    }

    public static func prefersLocal(lowPower: Bool, percent: Int?, onBattery: Bool) -> Bool {
        if lowPower { return true }
        guard onBattery, let percent else { return false }
        return percent < 20
    }

    public static func current() -> PowerState {
        var percent: Int?
        var battery = false
        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] {
            for source in list {
                guard let d = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                      (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
                if let cur = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 {
                    percent = cur * 100 / max
                }
                battery = (d[kIOPSPowerSourceStateKey] as? String) == kIOPSBatteryPowerValue
            }
        }
        return PowerState(isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled, batteryPercent: percent, onBattery: battery)
    }
}
