import Foundation
import IOKit.ps

/// Environmental throttle for background indexing (PRODUCT_DECISIONS 9, SPEC 5.2).
/// Heavy work pauses within one worker cycle (well under the 10 s requirement) when
/// any condition holds, and resumes automatically when it clears.
public struct ThrottleState: Sendable, Equatable {
    public var onBatteryBelow20Percent = false
    public var lowPowerMode = false
    public var thermalSerious = false
    public var lidClosed = false
    /// Costly network only throttles model work (embedding), never plain extraction.
    public var networkCostly = false

    public var shouldPauseIndexing: Bool {
        onBatteryBelow20Percent || lowPowerMode || thermalSerious || lidClosed
    }

    public var shouldPauseModelWork: Bool {
        shouldPauseIndexing || networkCostly
    }

    /// Human-readable for the sidebar footer and Command Bar status line.
    public var pauseReason: String? {
        if lowPowerMode {
            return "Low Power Mode"
        }
        if onBatteryBelow20Percent {
            return "battery below 20%"
        }
        if thermalSerious {
            return "thermal pressure"
        }
        if lidClosed {
            return "lid closed"
        }
        return nil
    }
}

/// Reads the live environment. Everything is injectable so tests drive every branch
/// without touching real power state.
public struct ThrottleProbe: Sendable {
    public var readBatteryLevel: @Sendable () -> Int?
    public var readOnBattery: @Sendable () -> Bool
    public var readLowPowerMode: @Sendable () -> Bool
    public var readThermalState: @Sendable () -> ProcessInfo.ThermalState
    public var readLidClosed: @Sendable () -> Bool
    public var readNetworkCostly: @Sendable () -> Bool

    public init(
        readBatteryLevel: @escaping @Sendable () -> Int?,
        readOnBattery: @escaping @Sendable () -> Bool,
        readLowPowerMode: @escaping @Sendable () -> Bool,
        readThermalState: @escaping @Sendable () -> ProcessInfo.ThermalState,
        readLidClosed: @escaping @Sendable () -> Bool,
        readNetworkCostly: @escaping @Sendable () -> Bool
    ) {
        self.readBatteryLevel = readBatteryLevel
        self.readOnBattery = readOnBattery
        self.readLowPowerMode = readLowPowerMode
        self.readThermalState = readThermalState
        self.readLidClosed = readLidClosed
        self.readNetworkCostly = readNetworkCostly
    }

    public func evaluate() -> ThrottleState {
        var state = ThrottleState()
        if readOnBattery(), let level = readBatteryLevel(), level < 20 {
            state.onBatteryBelow20Percent = true
        }
        state.lowPowerMode = readLowPowerMode()
        state.thermalSerious = readThermalState().rawValue >= ProcessInfo.ThermalState.serious.rawValue
        state.lidClosed = readLidClosed()
        state.networkCostly = readNetworkCostly()
        return state
    }

    /// The production probe reads IOKit power sources, ProcessInfo and clamshell state.
    public static func system() -> ThrottleProbe {
        ThrottleProbe(
            readBatteryLevel: { SystemPowerState.batteryLevel() },
            readOnBattery: { SystemPowerState.onBattery() },
            readLowPowerMode: { ProcessInfo.processInfo.isLowPowerModeEnabled },
            readThermalState: { ProcessInfo.processInfo.thermalState },
            readLidClosed: { SystemPowerState.lidClosed() },
            readNetworkCostly: { false }  // costly-path detection lands with NWPathMonitor in the embedding phase
        )
    }
}

/// IOKit power-source and clamshell reads, isolated for testability.
enum SystemPowerState {
    static func onBattery() -> Bool {
        guard let info = powerSourceInfo() else {
            return false
        }
        // When any power source is the battery, the Mac is untethered.
        for source in info where (source["Type"] as? String) == "InternalBattery" {
            if let state = source["Power Source State"] as? String {
                return state == "Battery Power"
            }
        }
        return false
    }

    static func batteryLevel() -> Int? {
        guard let info = powerSourceInfo() else {
            return nil
        }
        for source in info where (source["Type"] as? String) == "InternalBattery" {
            if let current = source["Current Capacity"] as? Int, let max = source["Max Capacity"] as? Int, max > 0 {
                return current * 100 / max
            }
        }
        return nil
    }

    static func lidClosed() -> Bool {
        // The clamshell state lives in IOPMrootDomain; absent means open or no lid.
        let service = IORegistryEntryFromPath(kIOMainPortDefault, "IOPMrootDomain")
        guard service != 0 else {
            return false
        }
        defer { IOObjectRelease(service) }
        guard let property = IORegistryEntryCreateCFProperty(service, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0) else {
            return false
        }
        return (property.takeRetainedValue() as? Bool) ?? false
    }

    private static func powerSourceInfo() -> [[String: Any]]? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [[String: Any]] else {
            return nil
        }
        return list
    }
}
