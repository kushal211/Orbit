import OrbitCore
import Foundation
import Network
import Testing
@testable import MonitorKit

@Suite(.serialized) struct MonitorTests {
    private func monitor(dryRun: Bool = false, server: String = "http://127.0.0.1:1") -> SystemMonitor {
        SystemMonitor(readsBluetooth: false, runner: FakeRunner { _ in CommandResult(status: 1, output: "", errorText: "") }, dryRun: dryRun, speedServer: URL(string: server)!)
    }

    @Test func streamDeliversRealValuesAndStops() async {
        var got: [SystemSnapshot] = []
        for await s in monitor().snapshots(every: 0.5) { got.append(s); if got.count == 3 { break } }
        let s = got[2]
        #expect(s.cpuPerCore.count == ProcessInfo.processInfo.processorCount)
        #expect((0...100).contains(s.cpuPercent)); #expect(s.memoryUsed > 0 && s.memoryUsed < s.memoryTotal)
        #expect(s.volumes.contains { $0.url.path == "/" && !$0.isEjectable }); #expect(!s.topMemory.isEmpty)
        #expect(s.topMemory == s.topMemory.sorted { $0.memoryBytes > $1.memoryBytes })
    }

    @Test func quitOnlyTouchesTheGivenProcess() async throws {
        func sleeper() throws -> Process { let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sleep"); p.arguments = ["60"]; try p.run(); return p }
        let a = try sleeper(), b = try sleeper(), c = try sleeper()
        defer { for p in [a, b, c] where p.isRunning { p.terminate() } }
        #expect(await monitor(dryRun: true).quit(pid: a.processIdentifier, force: true) == false); #expect(a.isRunning)
        #expect(await monitor().quit(pid: a.processIdentifier, force: false))
        #expect(await monitor().quit(pid: b.processIdentifier, force: true)); #expect(c.isRunning)
        for pid: Int32 in [-1, 0, 1, getpid()] { #expect(await monitor().quit(pid: pid, force: true) == false) }
    }

    @Test func ejectRefusesOtherFolders() async {
        for p in ["/", "/Applications", "/Volumes", "/Volumes/not-there-\(UUID())"] {
            await #expect(throws: SystemMonitor.MonitorError.notEjectable) { try await monitor().eject(URL(fileURLWithPath: p)) }
        }
    }

    @Test func speedTestAgainstLocalServer() async throws {
        let s = try await LocalServer.start(); defer { s.stop() }
        var t = SpeedTest(server: URL(string: "http://127.0.0.1:\(s.port)")!)
        t.seconds = 1.6; t.downloadChunk = 2_000_000; t.uploadChunk = 1_000_000; t.downloadLimit = 60_000_000; t.uploadLimit = 30_000_000
        let r = try await t.run()
        #expect(r.downloadMbps > 1); #expect((r.uploadMbps ?? 0) > 1); #expect((r.latencyMs ?? -1) >= 0)
    }

    @Test func speedTestReportsFailure() async {
        await #expect(throws: SystemMonitor.MonitorError.self) { _ = try await monitor().speedTest() }
    }

    @Test func runnerDrainsTimesOutAndCancels() async {
        let r = ProcessRunner(), big = await r.run("/usr/bin/seq", ["1", "200000"], timeout: 20)
        #expect(big.ok); #expect(big.output.hasSuffix("200000\n"))
        #expect(await r.run("/bin/sleep", ["30"], timeout: 0.3).timedOut)
        let t = Task { await r.run("/bin/sleep", ["30"], timeout: 30) }
        try? await Task.sleep(for: .milliseconds(200)); t.cancel()
        let started = Date(); #expect(await t.value.ok == false); #expect(Date().timeIntervalSince(started) < 5)
        #expect(await r.run("/nonexistent", [], timeout: 1).ok == false)
    }
}

/// A tiny HTTP server on this Mac, so tests never use the internet.
private final class LocalServer: @unchecked Sendable {
    let listener: NWListener
    var port: UInt16 { listener.port?.rawValue ?? 0 }
    private init(_ l: NWListener) { listener = l }
    static func start() async throws -> LocalServer {
        let p = NWParameters.tcp
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let l = try NWListener(using: p), q = DispatchQueue(label: "server")
        l.newConnectionHandler = { c in c.start(queue: q); serve(c, Data()) }
        await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in
            nonisolated(unsafe) var done = false
            l.stateUpdateHandler = { s in
                switch s { case .ready, .failed: if !done { done = true; k.resume() }; default: break }
            }
            l.start(queue: q)
        }
        return LocalServer(l)
    }
    func stop() { listener.cancel() }
    private static func serve(_ c: NWConnection, _ buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { d, _, end, e in
            guard let d, e == nil else { c.cancel(); return }
            var b = buffer + d
            guard let r = b.range(of: Data("\r\n\r\n".utf8)) else { serve(c, b); return }
            let head = String(decoding: b[..<r.lowerBound], as: UTF8.self)
            func number(after k: String) -> Int { head.range(of: k, options: .caseInsensitive).map { Int(head[$0.upperBound...].drop { $0 == " " }.prefix { $0.isNumber }) ?? 0 } ?? 0 }
            let length = number(after: "content-length:"), have = b.count - b.distance(from: b.startIndex, to: r.upperBound)
            if have < length { if !end { serve(c, b) }; return }
            b = Data()
            let n = number(after: "bytes=")
            c.send(content: Data("HTTP/1.1 200 OK\r\nContent-Length: \(n)\r\n\r\n".utf8) + Data(count: n), completion: .contentProcessed { e in if e == nil { serve(c, b) } })
        }
    }
}
