import AppKit
import OrbitCore
import Foundation

/// Live figures for the menu bar and the main window. Everything runs off the main thread.
public final class SystemMonitor: SystemMonitoring {
    public enum MonitorError: LocalizedError, Equatable {
        case notEjectable, speedTestUnavailable(String)
        public var errorDescription: String? {
            switch self {
            case .notEjectable: "This disk cannot be ejected."
            case .speedTestUnavailable(let why): "The speed test did not finish. \(why)"
            }
        }
    }

    private let readsBluetooth: Bool, runner: CommandRunning, dryRun: Bool, speedServer: URL

    /// - Parameter readsBluetooth: also list Bluetooth devices, read from system_profiler every two minutes.
    public convenience init(readsBluetooth: Bool = true) {
        self.init(readsBluetooth: readsBluetooth, runner: ProcessRunner(), dryRun: Orbit.isDryRun, speedServer: URL(string: "https://speed.cloudflare.com")!)
    }
    init(readsBluetooth: Bool, runner: CommandRunning, dryRun: Bool, speedServer: URL) {
        self.readsBluetooth = readsBluetooth; self.runner = runner; self.dryRun = dryRun; self.speedServer = speedServer
    }

    public func snapshots(every interval: TimeInterval) -> AsyncStream<SystemSnapshot> {
        let step = interval.isFinite ? min(max(interval, 0.5), 3600) : 2, runner = runner, bluetooth = readsBluetooth
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { c in
            let t = Task.detached(priority: .utility) {
                let s = Sampler(runner: runner, readsBluetooth: bluetooth)
                await s.prepare()
                // Rates need two readings, so the first snapshot comes after a short pause.
                try? await Task.sleep(for: .milliseconds(400))
                while !Task.isCancelled {
                    c.yield(await s.snapshot())
                    try? await Task.sleep(for: .seconds(step), tolerance: .seconds(step / 10))
                }
                c.finish()
            }
            c.onTermination = { _ in t.cancel() }
        }
    }

    public func quit(pid: Int32, force: Bool) async -> Bool {
        guard !dryRun else { return false }
        return await ProcessControl.quit(pid, force: force, wait: force ? 3 : 8)
    }

    public func eject(_ volume: URL) async throws {
        guard volume.isFileURL, volume.path.hasPrefix("/Volumes/"), VolumeReader.info(volume)?.isEjectable == true else { throw MonitorError.notEjectable }
        guard !dryRun else { return }
        try await Task.detached { try NSWorkspace.shared.unmountAndEjectDevice(at: volume) }.value
    }

    /// Uses up to about 400 MB down and 150 MB up on a fast connection. Runs only when called.
    public func speedTest() async throws -> SpeedTestResult { try await SpeedTest(server: speedServer).run() }
}

/// State between snapshots of one stream. Cheap values are read each time, costly ones on their own schedule.
actor Sampler {
    private let runner: CommandRunning, readsBluetooth: Bool
    private let processes = ProcessSampler(), responsiveness = ResponsivenessChecker(), watcher = AppFolderWatcher()
    private var cpu: [CPUTicks] = [], net: [String: InterfaceCounters] = [:], netTime = 0.0
    private var due: [Job: Double] = [:], running = Set<Job>()
    private var volumes: [VolumeInfo] = [], bluetooth: [RawDevice] = [], cabled: [RawDevice] = [], hid: [RawDevice] = []
    private var details = BatteryDetails(), systemHealth: Int?, networkName: String?
    private var stuck: [ProcessUsage] = [], pressureSince: Double?
    private var lastMemory: Int64 = 0

    private enum Job: Double, Hashable {
        case volumes = 20, wired = 30, battery = 60, network = 15, others = 10, stuck = 4, bluetooth = 120, health = 3600
    }

    init(runner: CommandRunning, readsBluetooth: Bool) { self.runner = runner; self.readsBluetooth = readsBluetooth }

    private func isDue(_ j: Job, _ now: Double) -> Bool {
        guard now >= due[j] ?? 0 else { return false }
        due[j] = now + j.rawValue
        return true
    }

    /// Runs a tool in the background so it never delays a snapshot. The result appears in a later one.
    private func background(_ j: Job, _ now: Double, _ work: @escaping @Sendable (Sampler) async -> Void) {
        guard !running.contains(j), isDue(j, now) else { return }
        running.insert(j)
        Task(priority: .utility) { await work(self); self.finished(j) }
    }
    private func finished(_ j: Job) { running.remove(j) }
    private func setOthers(_ s: String) { processes.updateOthers(s) }
    private func setBluetooth(_ d: [RawDevice]) { bluetooth = d }
    private func setHealth(_ h: Int?) { systemHealth = h ?? systemHealth }

    func prepare() {
        cpu = CPUReader.ticks(); net = NetworkReader.counters(); netTime = ProcessSampler.now()
        _ = processes.sample()
    }

    func snapshot() -> SystemSnapshot {
        let now = ProcessSampler.now(), runner = runner
        background(.others, now) { s in
            let r = await runner.run("/bin/ps", ProcessSampler.psArguments, timeout: 10)
            if r.ok { await s.setOthers(r.output) }
        }
        if readsBluetooth { background(.bluetooth, now) { s in if let d = await DeviceReader.bluetooth(runner) { await s.setBluetooth(d) } } }

        let ticks = CPUReader.ticks(), use = CPUReader.usage(from: cpu, to: ticks)
        cpu = ticks
        let counters = NetworkReader.counters(), rate = NetworkReader.rates(from: net, to: counters, seconds: now - netTime)
        net = counters; netTime = now
        if isDue(.network, now) { networkName = NetworkReader.connectionName() }
        if isDue(.volumes, now) { volumes = VolumeReader.volumes() }
        if isDue(.wired, now) { hid = DeviceReader.hid(); cabled = DeviceReader.usbPhones() }
        if isDue(.battery, now) { details = BatteryReader.registryDetails() }
        var shown = details
        shown.health = systemHealth ?? details.health
        let battery = BatteryReader.current(details: shown)
        if battery != nil { background(.health, now) { s in await s.setHealth(await BatteryReader.systemHealth(runner)) } }

        let apps = processes.sample()
        if isDue(.stuck, now) { stuck = responsiveness.check(apps.filter { $0.bundleURL != nil }) }
        let pressure = MemoryReader.pressure()
        if pressure == .normal { pressureSince = nil } else if pressureSince == nil { pressureSince = now }
        let high = pressure == .critical || pressureSince.map { now - $0 >= 30 } ?? false
        let devices = DeviceReader.merge(bluetooth: bluetooth, hid: hid, usb: cabled, volumes: volumes)
        lastMemory = MemoryReader.used() ?? lastMemory
        return SystemSnapshot(
            cpuPercent: use.total, cpuPerCore: use.cores, memoryUsed: lastMemory, memoryTotal: MemoryReader.total, swapUsed: MemoryReader.swapUsed(),
            memoryPressure: pressure, battery: battery, volumes: volumes, downloadRate: rate.down, uploadRate: rate.up, networkName: networkName,
            devices: devices, topCPU: ProcessNames.top(apps, 8) { $0.cpuPercent }, topMemory: ProcessNames.top(apps, 8) { Double($0.memoryBytes) },
            alerts: AlertBuilder.build(volumes: volumes, memoryIsHigh: high, notResponding: stuck, devices: devices, trashedApps: watcher.check()))
    }
}
