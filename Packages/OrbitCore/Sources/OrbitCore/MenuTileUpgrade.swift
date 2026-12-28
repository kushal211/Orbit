import Foundation

/// Brings the saved tile settings of the menu bar panel up to date once. Both apps call it before they read them.
public enum MenuTileUpgrade {
    public static let versionKey = "menu.tilesVersion", orderKey = "menu.tileOrder", hiddenKey = "menu.hiddenTiles"
    /// Hidden until the user turns them on.
    public static let hiddenByDefault = ["updates"]

    /// Version 2 adds the Deep scan tile after Protection and hides Updates. A later choice by the user stays.
    public static func run(_ d: UserDefaults) {
        guard d.integer(forKey: versionKey) < 2 else { return }
        if var order = d.stringArray(forKey: orderKey), !order.contains("deepScan") {
            order.insert("deepScan", at: order.firstIndex(of: "protection").map { $0 + 1 } ?? 0)
            d.set(order, forKey: orderKey)
        }
        if let hidden = d.stringArray(forKey: hiddenKey) { d.set(Set(hidden).union(hiddenByDefault).sorted(), forKey: hiddenKey) }
        d.set(2, forKey: versionKey)
    }
}
