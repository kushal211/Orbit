import OrbitCore
import Foundation
import IOKit.ps
import Testing
@testable import MonitorKit

@Suite struct ReaderTests {
    @Test func cpuUsageHandlesCounterWrap() {
        let a = [CPUTicks(busy: .max - 9, idle: 100), CPUTicks(busy: 0, idle: 0)], b = [CPUTicks(busy: 20, idle: 170), CPUTicks(busy: 0, idle: 100)]
        let u = CPUReader.usage(from: a, to: b)
        #expect(u.cores == [30, 0]); #expect(u.total == 15)
        #expect(CPUReader.usage(from: [], to: b).cores.isEmpty)
    }
    @Test func realCPUAndMemoryAreSane() {
        #expect(CPUReader.ticks().count == ProcessInfo.processInfo.processorCount)
        let used = MemoryReader.used() ?? 0
        #expect(used > 1_000_000_000 && used <= MemoryReader.total)
    }
    @Test func onlyPhysicalPortsCount() {
        for n in ["en0", "en12", "pdp_ip0"] { #expect(NetworkReader.isPhysical(n)) }
        for n in ["lo0", "utun3", "ipsec0", "ppp0", "bridge0", "awdl0", "llw0", "ap1", "vmenet0", "en", "feth0"] { #expect(!NetworkReader.isPhysical(n)) }
        #expect(!NetworkReader.counters().isEmpty)
    }
    @Test func networkRates() {
        let a = ["en0": InterfaceCounters(received: 1000, sent: 50)], b = ["en0": InterfaceCounters(received: 3000, sent: 150), "en9": InterfaceCounters(received: 9_999_999, sent: 1)]
        let r = NetworkReader.rates(from: a, to: b, seconds: 2)
        #expect(r.down == 1000 && r.up == 50)
        #expect(NetworkReader.delta(UInt64(UInt32.max) - 99, 100) == 200)
        #expect(NetworkReader.delta(5000, 10) == 0)
        #expect(NetworkReader.delta(1 << 40, 10) == 0)
    }
    @Test func batteryParsing() {
        let d: [String: Any] = [kIOPSTypeKey: kIOPSInternalBatteryType, kIOPSCurrentCapacityKey: 53, kIOPSMaxCapacityKey: 100, kIOPSIsChargingKey: false, kIOPSPowerSourceStateKey: kIOPSBatteryPowerValue, kIOPSTimeToEmptyKey: -1]
        let b = BatteryReader.parse(d, details: BatteryDetails(health: 96, cycles: 7, temperature: nil))
        #expect(b == BatteryInfo(percent: 53, isCharging: false, isPluggedIn: false, minutesLeft: nil, healthPercent: 96, cycles: 7))
        #expect(BatteryReader.parse([kIOPSTypeKey: kIOPSUPSType, kIOPSCurrentCapacityKey: 5, kIOPSMaxCapacityKey: 100], details: BatteryDetails()) == nil)
        #expect(BatteryReader.parseSystemHealth(#"{"SPPowerDataType":[{"sppower_battery_health_info":{"sppower_battery_health_maximum_capacity":"96%"}}]}"#) == 96)
        #expect(BatteryReader.parseSystemHealth("nonsense") == nil)
    }
    @Test func bluetoothParsingAndMerging() {
        let json = #"{"SPBluetoothDataType":[{"device_connected":[{"Pods":{"device_address":"AA:BB:CC:00:11:22","device_batteryLevelLeft":"80%","device_batteryLevelRight":"72%","device_batteryLevelCase":"10%","device_minorType":"Headphones"}},{"My Mouse":{"device_address":"AA:BB:CC:00:11:33","device_minorType":"Mouse"}}],"device_not_connected":[{"Old":{"device_address":"1"}}]}]}"#
        let bt = DeviceReader.parseBluetooth(json)
        #expect(bt.map(\.name) == ["My Mouse", "Pods"]); #expect(bt[1].battery == 72)
        let drive = VolumeInfo(url: URL(fileURLWithPath: "/Volumes/X"), name: "X", totalBytes: 10, freeBytes: 5, isInternal: false, isEjectable: true)
        let all = DeviceReader.merge(bluetooth: bt, hid: [RawDevice(address: "aa-bb-cc-00-11-33", name: "Magic Mouse", battery: 12, kind: .mouse)], usb: [], volumes: [drive])
        #expect(all.map(\.name) == ["My Mouse", "Pods", "X"]); #expect(all[0].batteryPercent == 12); #expect(all[2].kind == .drive)
        #expect(DeviceReader.parseBluetooth("{}").isEmpty)
    }
    @Test func processGrouping() {
        let g = ProcessNames.group([
            RawProcess(pid: 9, path: "/Applications/Web.app/Contents/Frameworks/H.app/Contents/MacOS/H", cpuPercent: 10, memory: 100),
            RawProcess(pid: 20, path: "/Applications/Web.app/Contents/MacOS/Web", cpuPercent: 5, memory: 50),
            RawProcess(pid: 30, path: "/Users/a/.local/share/tool/versions/2.1.3", cpuPercent: 1, memory: 7),
        ]) { _ in "Web" }.sorted { $0.pid < $1.pid }
        #expect(g.map(\.pid) == [20, 30]); #expect(g[0].cpuPercent == 15 && g[0].memoryBytes == 150); #expect(g[1].name == "tool")
        #expect(g[0].bundleURL?.path == "/Applications/Web.app")
    }
    @Test func psParsing() {
        let r = ProcessSampler.parsePS("  1     0   1:42.18  23680 /sbin/launchd\n 77 88 2-03:01:42.50 10 /System/A B.app/x\nbad\n")
        #expect(r.count == 2); #expect(abs(r[0].cpu - 102.18) < 0.001); #expect(r[1].path == "/System/A B.app/x"); #expect(r[1].cpu == 183702.5)
    }
    @Test func busyProcessIsMeasured() async throws {
        // A child of the test that uses one core for about a second.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/yes"); p.standardOutput = FileHandle.nullDevice
        try p.run(); defer { p.terminate() }
        let s = ProcessSampler()
        _ = s.sample(); try await Task.sleep(for: .seconds(1))
        let mine = s.sample().first { $0.pid == p.processIdentifier }
        #expect(mine?.name == "yes"); #expect((40...110).contains(mine?.cpuPercent ?? 0))
    }
    @Test func alerts() {
        func v(_ free: Int64, inside: Bool) -> VolumeInfo { VolumeInfo(url: URL(fileURLWithPath: "/"), name: "D", totalBytes: 500_000_000_000, freeBytes: free, isInternal: inside, isEjectable: !inside) }
        let d = [ConnectedDevice(id: "a", name: "A", kind: .mouse, batteryPercent: 15), ConnectedDevice(id: "b", name: "B", kind: .mouse, batteryPercent: 16), ConnectedDevice(id: "c", name: "C", kind: .other)]
        let a = AlertBuilder.build(volumes: [v(1, inside: true), v(1, inside: false), v(30_000_000_000, inside: true)], memoryIsHigh: true, notResponding: [], devices: d, trashedApps: [])
        #expect(a.map(\.id) == ["memory", "disk:/", "battery:a"])
    }
    @Test func appMovedToTrashIsNoticedButUpdatesAreNot() throws {
        let t = try TempFolder(), fm = FileManager.default
        let apps = try t.folder("Apps"), trash = try t.folder("FakeTrash")
        for n in ["One", "Two", "Three"] { _ = try t.folder("Apps/\(n).app") }
        let w = AppFolderWatcher(roots: [apps.path]) { $0.contains("/FakeTrash/") }
        #expect(w.check().isEmpty)
        try fm.moveItem(at: apps.appending(path: "One.app"), to: trash.appending(path: "One.app"))
        try fm.moveItem(at: apps.appending(path: "Two.app"), to: apps.appending(path: "Renamed.app"))
        try fm.moveItem(at: apps.appending(path: "Three.app"), to: trash.appending(path: "Three.app"))
        #expect(w.check().isEmpty)
        // An updater puts the new version in place before the next check.
        _ = try t.folder("Apps/Three.app")
        #expect(w.check().map(\.lastPathComponent) == ["One.app"])
        #expect(w.check().count == 1)
        try fm.moveItem(at: trash.appending(path: "One.app"), to: apps.appending(path: "One.app"))
        #expect(w.check().isEmpty)
    }
}
