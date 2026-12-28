import Foundation

/// Compares versions part by part: 1.10 is newer than 1.9, 1.0 equals 1.0.0, and 2.0b1 is older than 2.0.
enum Version {
    private enum Part: Equatable { case number(String), text(String) }

    static func compare(_ a: String, _ b: String) -> ComparisonResult {
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let r = order(i < x.count ? x[i] : nil, i < y.count ? y[i] : nil)
            if r != .orderedSame { return r }
        }
        return .orderedSame
    }
    static func isNewer(_ a: String, than b: String) -> Bool { compare(a, b) == .orderedDescending }

    private static func parts(_ raw: String) -> [Part] {
        var s = raw.trimmingCharacters(in: .whitespaces).lowercased()
        for w in ["version", "build"] where s.hasPrefix(w) { s = String(s.dropFirst(w.count)).trimmingCharacters(in: .whitespaces) }
        if s.hasPrefix("v"), s.dropFirst().first?.isNumber == true { s.removeFirst() }
        // Build notes such as "+45" or " (45)" do not change the order.
        if let i = s.firstIndex(where: { $0 == "+" || $0 == "(" }), i != s.startIndex { s = String(s[..<i]) }
        var out: [Part] = [], current = "", digits = false
        func flush() {
            guard !current.isEmpty else { return }
            if digits { let t = current.drop { $0 == "0" }; out.append(.number(t.isEmpty ? "0" : String(t))) } else { out.append(.text(current)) }
            current = ""
        }
        for c in s {
            let d = c.isASCII && c.isNumber
            guard d || c.isLetter else { flush(); continue }
            if d != digits { flush() }
            digits = d; current.append(c)
        }
        flush()
        return out
    }
    private static func order(_ a: Part?, _ b: Part?) -> ComparisonResult {
        switch (a, b) {
        case (nil, nil): .orderedSame
        case let (.number(x), .number(y)): x.count != y.count ? (x.count < y.count ? .orderedAscending : .orderedDescending) : x == y ? .orderedSame : x < y ? .orderedAscending : .orderedDescending
        case let (.text(x), .text(y)): x == y ? .orderedSame : x < y ? .orderedAscending : .orderedDescending
        // Letters mark a test version, so they come before a number and before nothing.
        case (.text, .number), (.text, nil): .orderedAscending
        case (.number, .text), (nil, .text): .orderedDescending
        case (nil, .number(let y)): y == "0" ? .orderedSame : .orderedAscending
        case (.number(let x), nil): x == "0" ? .orderedSame : .orderedDescending
        }
    }
}
