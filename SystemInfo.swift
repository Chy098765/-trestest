import Foundation
import Darwin
import Metal
#if os(macOS)
import AppKit
import IOKit
import IOKit.ps
#else
import UIKit
#endif

/// Reads real hardware and OS statistics. Works on macOS, iPhone and iPad; values a platform
/// does not offer are returned as null and the page shows them as unavailable.
final class SystemInfo {
    static let shared = SystemInfo()
    private var prevTicks: (busy: UInt64, total: UInt64)?
    private var prevNet: (rx: UInt64, tx: UInt64, t: TimeInterval)?

    // MARK: helpers
    private func sysString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        return String(cString: buf)
    }
    private func sysInt(_ name: String) -> Int? {
        var v: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname(name, &v, &size, nil, 0) == 0 ? Int(v) : nil
    }
    private func orNull(_ v: Int?) -> Any { v.map { $0 as Any } ?? NSNull() }

    // MARK: static values
    func staticInfo() -> [String: Any] {
        #if os(macOS)
        let osName = "macOS"
        let model = sysString("hw.model") ?? "Mac"
        let chip = sysString("machdep.cpu.brand_string") ?? "Apple silicon"
        #else
        let osName = UIDevice.current.userInterfaceIdiom == .pad ? "iPadOS" : "iOS"
        let model = sysString("hw.machine") ?? UIDevice.current.model
        let chip = "Apple silicon"
        #endif
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return [
            "cpu": chip,
            "model": model,
            "os": "\(osName) \(v.majorVersion).\(v.minorVersion)",
            "cores": ProcessInfo.processInfo.processorCount,
            "physical": sysInt("hw.physicalcpu") ?? ProcessInfo.processInfo.processorCount,
            "perf": orNull(sysInt("hw.perflevel0.physicalcpu")),
            "eff": orNull(sysInt("hw.perflevel1.physicalcpu")),
            "gpu": MTLCreateSystemDefaultDevice()?.name ?? "GPU",
            "refreshHz": 0, // 0 makes the page measure the refresh rate itself
        ]
    }

    // MARK: live values
    func live() -> [String: Any] {
        var bat = battery()
        let onBattery = (bat.removeValue(forKey: "onBattery") as? Bool) ?? false
        return [
            "load": cpuLoad(),
            "ram": memory(),
            "bat": bat,
            "disk": disk(),
            "net": network(),
            "onBattery": onBattery,
            "thermal": thermal(),
            "uptime": ProcessInfo.processInfo.systemUptime,
        ]
    }

    private func cpuLoad() -> Double {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS,
              let info = info else { return 0 }
        var busy: UInt64 = 0, total: UInt64 = 0
        for i in 0..<Int(count) {
            let b = Int(CPU_STATE_MAX) * i
            func tick(_ s: Int32) -> UInt64 { UInt64(UInt32(bitPattern: info[b + Int(s)])) }
            let u = tick(CPU_STATE_USER), s = tick(CPU_STATE_SYSTEM), n = tick(CPU_STATE_NICE), idle = tick(CPU_STATE_IDLE)
            busy += u + s + n
            total += u + s + n + idle
        }
        vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: info)),
                      vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.stride))
        defer { prevTicks = (busy, total) }
        guard let p = prevTicks, total > p.total, busy >= p.busy else { return 0 }
        return 100 * Double(busy - p.busy) / Double(total - p.total)
    }

    private func memory() -> [String: Any] {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let capacity = Int(count)
        let ok = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        let page = Double(getpagesize())
        let total = Double(ProcessInfo.processInfo.physicalMemory)
        var used = total / 2
        if ok == KERN_SUCCESS {
            // Same grouping Activity Monitor uses: app memory + wired + compressed.
            used = (Double(stats.internal_page_count) - Double(stats.purgeable_count)
                    + Double(stats.wire_count) + Double(stats.compressor_page_count)) * page
        }
        var swapUsed = 0.0, swapTotal = 0.0
        #if os(macOS)
        var sw = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &sw, &size, nil, 0) == 0 {
            swapUsed = Double(sw.xsu_used)
            swapTotal = Double(sw.xsu_total)
        }
        #endif
        return ["total": total, "used": min(used, total), "swapUsed": swapUsed, "swapTotal": swapTotal]
    }

    private func thermal() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    private func disk() -> Any {
        let url = URL(fileURLWithPath: "/")
        guard let v = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]),
              let total = v.volumeTotalCapacity, let free = v.volumeAvailableCapacityForImportantUsage, total > 0
        else { return NSNull() }
        let used = Double(total) - Double(free)
        return ["used": used, "size": Double(total), "use": 100 * used / Double(total)]
    }

    private func network() -> [String: Any] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return ["rx": 0, "tx": 0] }
        defer { freeifaddrs(list) }
        var rx: UInt64 = 0, tx: UInt64 = 0
        var p = list
        while let a = p {
            let i = a.pointee
            if let addr = i.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK),
               let name = String(validatingUTF8: i.ifa_name), !name.hasPrefix("lo"), let data = i.ifa_data {
                let d = data.assumingMemoryBound(to: if_data.self).pointee
                rx += UInt64(d.ifi_ibytes)
                tx += UInt64(d.ifi_obytes)
            }
            p = i.ifa_next
        }
        let now = ProcessInfo.processInfo.systemUptime
        defer { prevNet = (rx, tx, now) }
        guard let prev = prevNet, now > prev.t, rx >= prev.rx, tx >= prev.tx else { return ["rx": 0, "tx": 0] }
        let dt = now - prev.t
        return ["rx": Double(rx - prev.rx) / dt, "tx": Double(tx - prev.tx) / dt]
    }

    // MARK: battery
    private func battery() -> [String: Any] {
        var out: [String: Any] = ["has": false, "pct": 0, "charging": false, "mins": 0,
                                  "cycles": NSNull(), "health": NSNull(), "onBattery": false]
        #if os(macOS)
        guard let snap = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snap)?.takeRetainedValue() as? [CFTypeRef] else { return out }
        if let type = IOPSGetProvidingPowerSourceType(snap)?.takeUnretainedValue() as String? {
            out["onBattery"] = (type == kIOPSBatteryPowerValue)
        }
        for ps in sources {
            guard let d = IOPSGetPowerSourceDescription(snap, ps)?.takeUnretainedValue() as? [String: Any],
                  (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
            let cur = d[kIOPSCurrentCapacityKey] as? Int ?? 0
            let mx = max(1, d[kIOPSMaxCapacityKey] as? Int ?? 100)
            let charging = d[kIOPSIsChargingKey] as? Bool ?? false
            let mins = (charging ? d[kIOPSTimeToFullChargeKey] : d[kIOPSTimeToEmptyKey]) as? Int ?? -1
            out["has"] = true
            out["pct"] = Double(cur) * 100 / Double(mx)
            out["charging"] = charging
            out["mins"] = max(0, mins)
        }
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        if svc != 0 {
            var props: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(svc, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
               let p = props?.takeRetainedValue() as? [String: Any] {
                if let c = p["CycleCount"] as? Int { out["cycles"] = c }
                let design = p["DesignCapacity"] as? Int ?? 0
                let raw = (p["AppleRawMaxCapacity"] as? Int) ?? (p["NominalChargeCapacity"] as? Int) ?? 0
                if design > 0 && raw > 0 { out["health"] = min(100, raw * 100 / design) }
            }
            IOObjectRelease(svc)
        }
        #else
        let dev = UIDevice.current
        dev.isBatteryMonitoringEnabled = true
        if dev.batteryLevel >= 0 {
            out["has"] = true
            out["pct"] = Double(dev.batteryLevel) * 100
            out["charging"] = (dev.batteryState == .charging)
            out["onBattery"] = (dev.batteryState == .unplugged)
        }
        #endif
        return out
    }
}
