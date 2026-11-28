import Foundation
import IOKit
import IOKit.ps
import CoreGraphics

public enum PowerState {
    public static var sleepDisabled: Bool? {
        rootValue("SleepDisabled") as? Bool
    }

    public static var lidClosed: Bool? { rootValue("AppleClamshellState") as? Bool }

    private static func rootValue(_ key: String) -> Any? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        return IORegistryEntryCreateCFProperty(service, key as CFString, nil, 0)?.takeRetainedValue()
    }

    public static var externalDisplayCount: Int? {
        var displays = [CGDirectDisplayID](repeating: 0, count: 32)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(32, &displays, &count) == .success else { return nil }
        return displays.prefix(Int(count)).filter { CGDisplayIsBuiltin($0) == 0 }.count
    }

    public struct Battery: Sendable {
        public let percent: Int
        public let onBattery: Bool
    }

    public static var battery: Battery? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in sources {
            guard let data = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  data[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = data[kIOPSCurrentCapacityKey] as? Int,
                  let maximum = data[kIOPSMaxCapacityKey] as? Int, maximum > 0 else { continue }
            return Battery(percent: current * 100 / maximum,
                           onBattery: data[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue)
        }
        return nil
    }

    public static func setSleepDisabled(_ enabled: Bool) throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        task.arguments = ["-a", "disablesleep", enabled ? "1" : "0"]
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try task.run()
        let timeout = DispatchWorkItem {
            if task.isRunning { task.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 3, execute: timeout)
        task.waitUntilExit()
        timeout.cancel()
        guard task.terminationStatus == 0 else { throw LidError("macOS refused the sleep setting.") }
        for _ in 0..<20 {
            if sleepDisabled == enabled { return }
            Thread.sleep(forTimeInterval: 0.05)
        }
        throw LidError("The sleep setting did not change. Closed-lid mode is unavailable on this macOS version.")
    }
}

public struct LidError: Error, LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
