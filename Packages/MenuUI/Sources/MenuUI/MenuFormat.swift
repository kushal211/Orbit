import OrbitCore
import Foundation

public enum MenuFormat {
    public static func percent(_ v: Double) -> String { v.isFinite ? "\(Int(min(max(v, 0), 100).rounded()))%" : "–" }
    /// Per-process CPU can pass 100% because it counts every core.
    public static func processPercent(_ v: Double) -> String {
        guard v.isFinite, v > 0 else { return "0%" }
        return v < 9.95 ? String(format: "%.1f%%", v) : "\(Int(v.rounded()))%"
    }
    /// Memory in binary units, as Activity Monitor and About This Mac show it.
    public static func memory(_ bytes: Int64) -> String { ByteCountFormatStyle(style: .memory).format(max(0, bytes)) }
    /// Whole-system memory with one decimal at most, such as "12.6 GB".
    public static func memoryShort(_ bytes: Int64) -> String { trim(Double(max(0, bytes)) / 1_073_741_824) + " GB" }
    /// "12.6 of 18 GB"
    public static func memoryPair(used: Int64, total: Int64) -> String {
        let g = 1_073_741_824.0
        return "\(trim(Double(max(0, used)) / g)) of \(trim(Double(total) / g)) GB"
    }
    private static func trim(_ v: Double) -> String {
        let s = String(format: "%.1f", v)
        return s.hasSuffix(".0") ? String(s.dropLast(2)) : s
    }
    /// Network speed in bits, from bytes per second.
    public static func rate(_ bytesPerSecond: Double) -> String {
        let bits = bytesPerSecond.isFinite ? max(0, bytesPerSecond) * 8 : 0
        if bits < 999_500 { return "\(Int((bits / 1000).rounded())) Kbps" }
        if bits < 999_500_000 { return megabits(bits / 1_000_000) }
        return String(format: "%.1f Gbps", bits / 1_000_000_000)
    }
    public static func megabits(_ mbps: Double) -> String { mbps < 9.95 ? String(format: "%.1f Mbps", max(0, mbps)) : "\(Int(mbps.rounded())) Mbps" }
    public static func duration(minutes: Int) -> String {
        let h = max(0, minutes) / 60, m = max(0, minutes) % 60
        if h == 0 { return "\(m) min" }
        return m == 0 ? "\(h) h" : "\(h) h \(m) min"
    }
    public static func temperature(_ celsius: Double, locale: Locale = .current) -> String {
        Measurement(value: celsius, unit: UnitTemperature.celsius)
            .formatted(.measurement(width: .abbreviated, usage: .person, numberFormatStyle: .number.precision(.fractionLength(0))).locale(locale))
    }
    /// "Today", "Yesterday", "5 days ago" or a date.
    public static func day(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let d = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        switch d {
        case ...0: return "Today"
        case 1: return "Yesterday"
        case 2...30: return "\(d) days ago"
        default: return date.formatted(date: .abbreviated, time: .omitted)
        }
    }
    /// "Today, 9:10"
    public static func dayAndTime(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        day(date, now: now, calendar: calendar) + ", " + date.formatted(date: .omitted, time: .shortened)
    }
    public static func count(_ n: Int, _ one: String, _ many: String) -> String { "\(n) \(n == 1 ? one : many)" }
}

public struct HistorySample: Equatable, Sendable, Identifiable {
    public var id: Date { date }
    public let date: Date
    /// 0...100
    public let cpu: Double, memory: Double
    /// Bytes per second.
    public let download: Double, upload: Double
    public init(date: Date, cpu: Double, memory: Double, download: Double, upload: Double) {
        self.date = date; self.cpu = cpu; self.memory = memory; self.download = download; self.upload = upload
    }
    init(_ s: SystemSnapshot) {
        self.init(date: s.date, cpu: s.cpuPercent, memory: s.memoryTotal > 0 ? Double(s.memoryUsed) / Double(s.memoryTotal) * 100 : 0,
                  download: s.downloadRate, upload: s.uploadRate)
    }
}

/// The last five minutes.
public struct History: Equatable, Sendable {
    public static let window: TimeInterval = 300
    public private(set) var samples: [HistorySample] = []
    public init() {}
    public mutating func append(_ s: HistorySample) {
        // A clock change can move time backwards; anything later than now is no longer meaningful.
        samples.removeAll { $0.date >= s.date || s.date.timeIntervalSince($0.date) > Self.window }
        samples.append(s)
    }
}
