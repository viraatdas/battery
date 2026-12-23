import BatteryCore
import Foundation
import IOKit.ps

/// Charge and power source straight from macOS: the same numbers Apple's own
/// battery icon shows, at the moment it would show them.
struct LivePower: Equatable, Sendable {
    var percent: Double
    var isCharging: Bool
    var externalPower: Bool

    static func read() -> LivePower? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }
        for source in sources {
            if let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
               let power = LivePower(description: description) {
                return power
            }
        }
        return nil
    }

    init(percent: Double, isCharging: Bool, externalPower: Bool) {
        self.percent = percent
        self.isCharging = isCharging
        self.externalPower = externalPower
    }

    /// `nil` for anything but the built-in battery — a UPS is listed here too.
    init?(description: [String: Any]) {
        guard description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
              let current = description[kIOPSCurrentCapacityKey] as? Int,
              let maximum = description[kIOPSMaxCapacityKey] as? Int, maximum > 0 else { return nil }
        self.init(
            percent: Double(current) / Double(maximum) * 100,
            isCharging: description[kIOPSIsChargingKey] as? Bool ?? false,
            externalPower: description[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
        )
    }

    /// The sampler's newest reading brought up to this moment. The draw is
    /// dropped when the power source has changed since: watts measured while
    /// charging are not a drain.
    func applied(to sample: BatterySample?) -> BatterySample {
        var updated = sample ?? BatterySample(
            timestampMs: Int64(Date().timeIntervalSince1970 * 1000),
            percent: percent, isCharging: isCharging, externalPower: externalPower,
            wattsDrawn: 0, voltageMv: 0, amperageMa: 0, cycleCount: 0, maxCapacityPct: 0
        )
        if updated.externalPower != externalPower { updated.wattsDrawn = 0 }
        updated.percent = percent
        updated.isCharging = isCharging
        updated.externalPower = externalPower
        return updated
    }
}

/// Calls back when macOS reports a power change. Nothing runs in between, which
/// is what lets the menu bar be immediate without polling for it.
@MainActor
final class LivePowerMonitor {
    private let onChange: @MainActor (LivePower?) -> Void
    private var source: CFRunLoopSource?

    init(onChange: @escaping @MainActor (LivePower?) -> Void) {
        self.onChange = onChange
        let context = Unmanaged.passUnretained(self).toOpaque()
        source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let monitor = Unmanaged<LivePowerMonitor>.fromOpaque(context).takeUnretainedValue()
            // The source is on the main run loop, so this is the main thread.
            MainActor.assumeIsolated { monitor.onChange(LivePower.read()) }
        }, context)?.takeRetainedValue()
        if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes) }
    }

    deinit {
        if let source { CFRunLoopSourceInvalidate(source) }
    }
}
