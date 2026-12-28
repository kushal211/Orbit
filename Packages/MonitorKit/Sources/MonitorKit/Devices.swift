import OrbitCore
import Foundation
import IOKit

struct RawDevice: Equatable {
    var address: String?
    var name: String
    var battery: Int?
    var kind: ConnectedDevice.Kind
}

enum DeviceReader {
    static func kind(name: String, hint: String = "") -> ConnectedDevice.Kind {
        let n = (name + " " + hint).lowercased()
        func has(_ w: String...) -> Bool { w.contains { n.contains($0) } }
        if has("trackpad") { return .trackpad }
        if has("mouse") { return .mouse }
        if has("keyboard") { return .keyboard }
        if has("airpods", "headphone", "headset", "earbud", "buds", "beats") { return .headphones }
        if has("iphone", "ipad", "ipod", "phone") { return .phone }
        return .other
    }

    /// Devices that report a battery through the HID registry, such as Magic Mouse and Magic Keyboard.
    static func hid() -> [RawDevice] {
        var it: io_iterator_t = 0, out: [RawDevice] = []
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleDeviceManagementHIDEventService"), &it) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(it) }
        while case let s = IOIteratorNext(it), s != 0 {
            defer { IOObjectRelease(s) }
            func get(_ k: String) -> Any? { IORegistryEntryCreateCFProperty(s, k as CFString, nil, 0)?.takeRetainedValue() }
            guard let b = BatteryReader.percent(get("BatteryPercent")), let n = get("Product") as? String else { continue }
            out.append(RawDevice(address: get("DeviceAddress") as? String ?? get("SerialNumber") as? String, name: n, battery: b, kind: kind(name: n)))
        }
        return out
    }

    /// iPhone and iPad on a cable. Their battery is not readable without pairing, so it stays nil.
    static func usbPhones() -> [RawDevice] {
        var it: io_iterator_t = 0, out: [RawDevice] = []
        guard let m = IOServiceMatching("IOUSBHostDevice") as NSMutableDictionary? else { return [] }
        m["idVendor"] = 0x05ac; m["idProduct"] = "*"
        guard IOServiceGetMatchingServices(kIOMainPortDefault, m, &it) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(it) }
        while case let s = IOIteratorNext(it), s != 0 {
            defer { IOObjectRelease(s) }
            func get(_ k: String) -> String? { IORegistryEntryCreateCFProperty(s, k as CFString, nil, 0)?.takeRetainedValue() as? String }
            guard let n = get("USB Product Name"), ["iPhone", "iPad", "iPod"].contains(where: n.hasPrefix) else { continue }
            out.append(RawDevice(address: get("USB Serial Number"), name: n, battery: nil, kind: .phone))
        }
        return out
    }

    /// Bluetooth through system_profiler: IOBluetooth would make macOS ask the user for permission.
    static func bluetooth(_ runner: CommandRunning) async -> [RawDevice]? {
        let r = await runner.run("/usr/sbin/system_profiler", ["SPBluetoothDataType", "-json"], timeout: 20)
        return r.ok ? parseBluetooth(r.output) : nil
    }

    static func parseBluetooth(_ json: String) -> [RawDevice] {
        guard let o = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { return [] }
        var out: [RawDevice] = []
        for c in o["SPBluetoothDataType"] as? [[String: Any]] ?? [] {
            for d in c["device_connected"] as? [[String: Any]] ?? [] {
                for (name, v) in d {
                    let p = v as? [String: Any] ?? [:]
                    // For earbuds, the lower side matters. The case is only used when nothing else is known.
                    let sides = ["device_batteryLevelLeft", "device_batteryLevelRight"].compactMap { BatteryReader.percent(p[$0]) }
                    let b = BatteryReader.percent(p["device_batteryLevelMain"]) ?? BatteryReader.percent(p["device_batteryLevel"]) ?? sides.min()
                        ?? BatteryReader.percent(p["device_batteryLevelCase"])
                    out.append(RawDevice(address: p["device_address"] as? String, name: name, battery: b, kind: kind(name: name, hint: p["device_minorType"] as? String ?? "")))
                }
            }
        }
        return out.sorted { $0.name < $1.name }
    }

    /// One row per device: Bluetooth names win, HID fills in a fresher battery level, external disks come last.
    static func merge(bluetooth: [RawDevice], hid: [RawDevice], usb: [RawDevice], volumes: [VolumeInfo]) -> [ConnectedDevice] {
        func key(_ a: String?) -> String? { a.map { $0.lowercased().filter { $0.isLetter || $0.isNumber } }.flatMap { $0.isEmpty ? nil : $0 } }
        var all = bluetooth
        for h in hid + usb {
            let i = all.firstIndex { key($0.address) != nil && key($0.address) == key(h.address) }
                ?? all.firstIndex { $0.name == h.name || ($0.battery == nil && $0.kind == h.kind && h.kind != .other && h.battery != nil) }
            if let i { all[i].battery = h.battery ?? all[i].battery } else { all.append(h) }
        }
        var seen = Set<String>()
        return all.compactMap { d in
            let id = "device:" + (key(d.address) ?? d.name)
            return seen.insert(id).inserted ? ConnectedDevice(id: id, name: d.name, kind: d.kind, batteryPercent: d.battery) : nil
        } + volumes.filter(\.isEjectable).map { ConnectedDevice(id: "drive:" + $0.url.path, name: $0.name, kind: .drive, volumeURL: $0.url) }
    }
}
