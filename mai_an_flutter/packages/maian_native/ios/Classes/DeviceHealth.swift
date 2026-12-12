import Darwin
import Foundation
import UIKit

/// The iOS side of `deviceHealth` (FletAudioServicePlugin.kt on Android):
/// battery, storage, memory and the device, for the Mac Companion's Health
/// page and "analyse on the Mac while charging". Same keys as Android; the
/// ones iOS cannot read (battery temperature, health, cycles, charger type)
/// are left out. Read on demand, no permissions.
enum DeviceHealth {
  @MainActor
  static func read() -> [String: Any] {
    var out: [String: Any] = [:]
    let device = UIDevice.current
    let wasMonitoring = device.isBatteryMonitoringEnabled
    device.isBatteryMonitoringEnabled = true
    if device.batteryLevel >= 0 {
      out["battery_level"] = Int((device.batteryLevel * 100).rounded())
    }
    switch device.batteryState {
    case .charging, .full: out["charging"] = true
    case .unplugged: out["charging"] = false
    default: break
    }
    device.isBatteryMonitoringEnabled = wasMonitoring

    let home = URL(fileURLWithPath: NSHomeDirectory())
    if let v = try? home.resourceValues(forKeys: [
      .volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey,
    ]) {
      if let free = v.volumeAvailableCapacityForImportantUsage { out["storage_free"] = free }
      if let total = v.volumeTotalCapacity { out["storage_total"] = Int64(total) }
    }

    let info = ProcessInfo.processInfo
    out["mem_total"] = Int64(info.physicalMemory)
    // What this app may still allocate: the closest iOS has to availMem.
    // Zero where iOS doesn't say (the simulator): left out, not reported.
    let available = os_proc_available_memory()
    if available > 0 { out["mem_free"] = Int64(available) }
    out["power_save"] = info.isLowPowerModeEnabled
    // Android's PowerManager.THERMAL_STATUS_* scale (0 none … 4 critical).
    out["thermal"] = switch info.thermalState {
    case .nominal: 0
    case .fair: 1
    case .serious: 3
    case .critical: 4
    @unknown default: 0
    }
    out["model"] = modelName()
    out["manufacturer"] = "Apple"
    return out
  }

  /// "iPhone 16 Pro Max": what the Mac shows ("Send to …"), as Android's
  /// Build.MODEL. Falls back to UIDevice.model ("iPhone") for unknown ids.
  static func modelName() -> String {
    name(for: identifier()) ?? UIDevice.current.model
  }

  /// The hardware id ("iPhone17,2"); the simulated one in the simulator.
  static func identifier() -> String {
    if let sim = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] {
      return sim
    }
    var system = utsname()
    uname(&system)
    return withUnsafeBytes(of: &system.machine) { raw in
      String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
    }
  }

  static func name(for identifier: String) -> String? { names[identifier] }

  private static let names: [String: String] = [
    "iPhone11,2": "iPhone XS", "iPhone11,4": "iPhone XS Max", "iPhone11,6": "iPhone XS Max",
    "iPhone11,8": "iPhone XR",
    "iPhone12,1": "iPhone 11", "iPhone12,3": "iPhone 11 Pro", "iPhone12,5": "iPhone 11 Pro Max",
    "iPhone12,8": "iPhone SE (2nd generation)",
    "iPhone13,1": "iPhone 12 mini", "iPhone13,2": "iPhone 12", "iPhone13,3": "iPhone 12 Pro",
    "iPhone13,4": "iPhone 12 Pro Max",
    "iPhone14,2": "iPhone 13 Pro", "iPhone14,3": "iPhone 13 Pro Max", "iPhone14,4": "iPhone 13 mini",
    "iPhone14,5": "iPhone 13", "iPhone14,6": "iPhone SE (3rd generation)",
    "iPhone14,7": "iPhone 14", "iPhone14,8": "iPhone 14 Plus",
    "iPhone15,2": "iPhone 14 Pro", "iPhone15,3": "iPhone 14 Pro Max",
    "iPhone15,4": "iPhone 15", "iPhone15,5": "iPhone 15 Plus",
    "iPhone16,1": "iPhone 15 Pro", "iPhone16,2": "iPhone 15 Pro Max",
    "iPhone17,1": "iPhone 16 Pro", "iPhone17,2": "iPhone 16 Pro Max",
    "iPhone17,3": "iPhone 16", "iPhone17,4": "iPhone 16 Plus", "iPhone17,5": "iPhone 16e",
    "iPhone18,1": "iPhone 17 Pro", "iPhone18,2": "iPhone 17 Pro Max",
    "iPhone18,3": "iPhone 17", "iPhone18,4": "iPhone Air", "iPhone18,5": "iPhone 17e",
    "iPhone19,2": "iPhone 18 Pro",
  ]
}
