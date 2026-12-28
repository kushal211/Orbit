import OrbitCore
import CoreWLAN
import Foundation
import IOKit
import IOKit.ps
import SystemConfiguration

/// Finds a function that has no public header. Callers must cope with nil.
func symbol<T>(_ name: String, as type: T.Type) -> T? {
    dlsym(UnsafeMutableRawPointer(bitPattern: -2), name).map { unsafeBitCast($0, to: type) }
}

func sysctlValue<T>(_ name: String, _ initial: T) -> T? {
    var v = initial, size = MemoryLayout<T>.size
    return withUnsafeMutablePointer(to: &v) { sysctlbyname(name, $0, &size, nil, 0) } == 0 ? v : nil
}

// MARK: CPU

struct CPUTicks: Equatable {
    var busy: UInt32, idle: UInt32
}

enum CPUReader {
    private static let host = mach_host_self()

    static func ticks() -> [CPUTicks] {
        var cores: natural_t = 0, info: processor_info_array_t?, count: mach_msg_type_number_t = 0
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cores, &info, &count) == KERN_SUCCESS, let info else { return [] }
        defer { vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: info)), vm_size_t(count) * vm_size_t(MemoryLayout<integer_t>.stride)) }
        let states = Int(CPU_STATE_MAX)
        return (0..<Int(cores)).map { c in
            func t(_ s: Int32) -> UInt32 { UInt32(bitPattern: info[c * states + Int(s)]) }
            return CPUTicks(busy: t(CPU_STATE_USER) &+ t(CPU_STATE_SYSTEM) &+ t(CPU_STATE_NICE), idle: t(CPU_STATE_IDLE))
        }
    }

    /// Percent used between two readings. The kernel counters are 32 bit and wrap.
    static func usage(from a: [CPUTicks], to b: [CPUTicks]) -> (total: Double, cores: [Double]) {
        guard a.count == b.count, !b.isEmpty else { return (0, []) }
        var busy = 0.0, all = 0.0
        let cores = zip(a, b).map { o, n -> Double in
            let u = Double(n.busy &- o.busy), t = u + Double(n.idle &- o.idle)
            busy += u; all += t
            return t > 0 ? u / t * 100 : 0
        }
        return (all > 0 ? busy / all * 100 : 0, cores)
    }
}

// MARK: Memory

enum MemoryReader {
    private static let host = mach_host_self()
    static let total = Int64(ProcessInfo.processInfo.physicalMemory)

    /// App memory + wired + compressed, the same sum as "Memory Used" in Activity Monitor.
    static func used() -> Int64? {
        var s = vm_statistics64(), n = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &s) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { host_statistics64(host, HOST_VM_INFO64, $0, &n) }
        }
        guard r == KERN_SUCCESS else { return nil }
        let app = max(0, Int64(s.internal_page_count) - Int64(s.purgeable_count))
        return (app + Int64(s.wire_count) + Int64(s.compressor_page_count)) * Int64(getpagesize())
    }

    static func swapUsed() -> Int64 { sysctlValue("vm.swapusage", xsw_usage()).map { Int64($0.xsu_used) } ?? 0 }

    static func pressure() -> SystemSnapshot.Pressure {
        switch sysctlValue("kern.memorystatus_vm_pressure_level", Int32(1)) ?? 1 {
        case 4...: .critical
        case 2...: .warning
        default: .normal
        }
    }
}

// MARK: Network

struct InterfaceCounters: Equatable { var received: UInt64, sent: UInt64 }

enum NetworkReader {
    /// Only real ports are counted. VPN tunnels (utun, ipsec, ppp) and bridges carry traffic that also crosses a real port.
    static func isPhysical(_ name: String) -> Bool {
        func numbered(_ p: String) -> Bool { name.hasPrefix(p) && name.count > p.count && name.dropFirst(p.count).allSatisfy(\.isNumber) }
        return numbered("en") || numbered("pdp_ip")
    }

    static func counters() -> [String: InterfaceCounters] {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0], size = 0
        guard sysctl(&mib, 6, nil, &size, nil, 0) == 0 else { return [:] }
        size += 4096
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 6, &buf, &size, nil, 0) == 0 else { return [:] }
        var out: [String: InterfaceCounters] = [:]
        buf.withUnsafeBytes { raw in
            var at = 0
            while at + MemoryLayout<if_msghdr>.size <= size {
                let h = raw.loadUnaligned(fromByteOffset: at, as: if_msghdr.self)
                guard h.ifm_msglen > 0 else { return }
                if Int32(h.ifm_type) == RTM_IFINFO2, at + MemoryLayout<if_msghdr2>.size <= size {
                    let m = raw.loadUnaligned(fromByteOffset: at, as: if_msghdr2.self)
                    var n = [CChar](repeating: 0, count: Int(IF_NAMESIZE) + 1)
                    if if_indextoname(UInt32(m.ifm_index), &n) != nil {
                        let name = String(cString: n)
                        if isPhysical(name) { out[name] = InterfaceCounters(received: m.ifm_data.ifi_ibytes, sent: m.ifm_data.ifi_obytes) }
                    }
                }
                at += Int(h.ifm_msglen)
            }
        }
        return out
    }

    static func rates(from a: [String: InterfaceCounters], to b: [String: InterfaceCounters], seconds: Double) -> (down: Double, up: Double) {
        guard seconds > 0 else { return (0, 0) }
        var d: UInt64 = 0, u: UInt64 = 0
        for (k, n) in b { if let o = a[k] { d += delta(o.received, n.received); u += delta(o.sent, n.sent) } }
        return (Double(d) / seconds, Double(u) / seconds)
    }

    /// Some counters are cut to 32 bits and wrap. Any other drop means the interface was reset.
    static func delta(_ old: UInt64, _ new: UInt64) -> UInt64 {
        if new >= old { return new - old }
        let wrap: UInt64 = 1 << 32
        return old < wrap && old > wrap / 4 * 3 && new < wrap / 4 ? new + wrap - old : 0
    }

    /// Wi-Fi network name when the system already lets us read it, otherwise the kind of connection, such as "Wi-Fi".
    static func connectionName() -> String? {
        guard let store = SCDynamicStoreCreate(nil, "Orbit" as CFString, nil, nil),
              let v4 = (SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString)
                  ?? SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv6" as CFString)) as? [String: Any],
              let primary = v4["PrimaryInterface"] as? String else { return nil }
        // Reading ssid() never prompts. It is nil without Location access.
        let wifi = CWWiFiClient.shared().interface()
        if wifi?.interfaceName == primary, let ssid = wifi?.ssid(), !ssid.isEmpty { return ssid }
        let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? []
        if let i = all.first(where: { SCNetworkInterfaceGetBSDName($0) as String? == primary }) {
            return SCNetworkInterfaceGetLocalizedDisplayName(i) as String?
        }
        return isPhysical(primary) ? nil : "VPN"
    }
}

// MARK: Battery

struct BatteryDetails: Equatable { var health: Int?, cycles: Int?, temperature: Double? }

enum BatteryReader {
    static func current(details: BatteryDetails) -> BatteryInfo? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for s in list {
            guard let d = IOPSGetPowerSourceDescription(blob, s)?.takeUnretainedValue() as? [String: Any],
                  let info = parse(d, details: details) else { continue }
            return info
        }
        return nil
    }

    static func parse(_ d: [String: Any], details: BatteryDetails) -> BatteryInfo? {
        guard d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType, d[kIOPSIsPresentKey] as? Bool != false,
              let now = d[kIOPSCurrentCapacityKey] as? Int, let full = d[kIOPSMaxCapacityKey] as? Int, full > 0 else { return nil }
        let charging = d[kIOPSIsChargingKey] as? Bool ?? false, plugged = d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
        let minutes = d[charging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey] as? Int
        return BatteryInfo(percent: min(100, Int((Double(now) / Double(full) * 100).rounded())), isCharging: charging, isPluggedIn: plugged,
                           minutesLeft: charging || !plugged ? minutes.flatMap { $0 > 0 ? $0 : nil } : nil,
                           healthPercent: details.health, cycles: details.cycles, temperatureC: details.temperature)
    }

    /// Cycles, temperature and an estimate of health from the battery's own registers.
    static func registryDetails() -> BatteryDetails {
        var d = BatteryDetails()
        let s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard s != 0 else { return d }
        defer { IOObjectRelease(s) }
        func get(_ k: String) -> Any? { IORegistryEntryCreateCFProperty(s, k as CFString, nil, 0)?.takeRetainedValue() }
        let data = get("BatteryData") as? [String: Any] ?? [:]
        func number(_ k: String) -> Int? { (get(k) as? Int) ?? (data[k] as? Int) }
        d.cycles = number("CycleCount")
        if let design = number("DesignCapacity"), design > 0, let full = number("NominalChargeCapacity") ?? number("AppleRawMaxCapacity"), full > 0 {
            d.health = min(100, Int((Double(full) / Double(design) * 100).rounded()))
        }
        d.temperature = number("Temperature").map { Double($0) / 100 }.flatMap { (-20...100).contains($0) ? $0 : nil } ?? sensorTemperature()
        return d
    }

    /// The health figure that System Settings shows.
    static func systemHealth(_ runner: CommandRunning) async -> Int? {
        let r = await runner.run("/usr/sbin/system_profiler", ["SPPowerDataType", "-json"], timeout: 20)
        return r.ok ? parseSystemHealth(r.output) : nil
    }
    static func parseSystemHealth(_ json: String) -> Int? {
        guard let o = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { return nil }
        for i in o["SPPowerDataType"] as? [[String: Any]] ?? [] {
            if let h = i["sppower_battery_health_info"] as? [String: Any], let p = percent(h["sppower_battery_health_maximum_capacity"]) { return p }
        }
        return nil
    }
    static func percent(_ v: Any?) -> Int? {
        let n = (v as? Int) ?? (v as? String).flatMap { Int($0.trimmingCharacters(in: CharacterSet(charactersIn: "% "))) }
        return n.flatMap { (0...100).contains($0) ? $0 : nil }
    }

    /// Newer Macs report battery temperature only through the HID sensor service.
    private static func sensorTemperature() -> Double? {
        typealias Object = AnyObject
        guard let create = symbol("IOHIDEventSystemClientCreate", as: (@convention(c) (CFAllocator?) -> Unmanaged<Object>?).self),
              let match = symbol("IOHIDEventSystemClientSetMatching", as: (@convention(c) (Object, CFDictionary) -> Int32).self),
              let services = symbol("IOHIDEventSystemClientCopyServices", as: (@convention(c) (Object) -> Unmanaged<CFArray>?).self),
              let property = symbol("IOHIDServiceClientCopyProperty", as: (@convention(c) (Object, CFString) -> Unmanaged<CFTypeRef>?).self),
              let event = symbol("IOHIDServiceClientCopyEvent", as: (@convention(c) (Object, Int64, Int32, Int64) -> Unmanaged<Object>?).self),
              let value = symbol("IOHIDEventGetFloatValue", as: (@convention(c) (Object, Int32) -> Double).self),
              let client = create(nil)?.takeRetainedValue() else { return nil }
        _ = match(client, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
        var found: [Double] = []
        for s in services(client)?.takeRetainedValue() as? [Object] ?? [] {
            guard let n = property(s, "Product" as CFString)?.takeRetainedValue() as? String, n.lowercased().contains("battery"),
                  let e = event(s, 15, 0, 0)?.takeRetainedValue() else { continue }
            let t = value(e, 15 << 16)
            if t > 0, t < 100 { found.append(t) }
        }
        return found.max()
    }
}

// MARK: Volumes

enum VolumeReader {
    static let keys: [URLResourceKey] = [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
                                         .volumeIsInternalKey, .volumeIsEjectableKey, .volumeIsRemovableKey, .volumeIsLocalKey]

    static func volumes() -> [VolumeInfo] {
        (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? [])
            .filter { $0.path == "/" || $0.path.hasPrefix("/Volumes/") }
            .compactMap(info)
    }

    static func info(_ url: URL) -> VolumeInfo? {
        guard let v = try? url.resourceValues(forKeys: Set(keys)), let total = v.volumeTotalCapacity, total > 0, let free = v.volumeAvailableCapacity else { return nil }
        let internalDisk = url.path == "/" || v.volumeIsInternal ?? false
        // Includes space macOS frees on demand, like Finder. Many external formats report 0 here.
        let important = v.volumeAvailableCapacityForImportantUsage ?? 0
        return VolumeInfo(url: url, name: v.volumeName ?? url.lastPathComponent, totalBytes: Int64(total), freeBytes: max(important, Int64(free)),
                          isInternal: internalDisk, isEjectable: url.path != "/" && (v.volumeIsEjectable == true || v.volumeIsRemovable == true || !internalDisk))
    }
}
