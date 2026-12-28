import Foundation

/// Defaults that never reach the disk, so tests and screenshots leave the real preferences alone.
public final class InMemoryDefaults: UserDefaults {
    private var values: [String: Any] = [:]
    public init() { super.init(suiteName: nil)! }
    public override func object(forKey k: String) -> Any? { values[k] }
    public override func string(forKey k: String) -> String? { values[k] as? String }
    public override func data(forKey k: String) -> Data? { values[k] as? Data }
    public override func stringArray(forKey k: String) -> [String]? { values[k] as? [String] }
    public override func double(forKey k: String) -> Double { (values[k] as? NSNumber)?.doubleValue ?? 0 }
    public override func bool(forKey k: String) -> Bool { (values[k] as? NSNumber)?.boolValue ?? false }
    public override func integer(forKey k: String) -> Int { (values[k] as? NSNumber)?.intValue ?? 0 }
    public override func set(_ v: Any?, forKey k: String) { values[k] = v }
    public override func set(_ v: Int, forKey k: String) { values[k] = v }
    public override func set(_ v: Double, forKey k: String) { values[k] = v }
    public override func set(_ v: Bool, forKey k: String) { values[k] = v }
    public override func removeObject(forKey k: String) { values[k] = nil }
}
