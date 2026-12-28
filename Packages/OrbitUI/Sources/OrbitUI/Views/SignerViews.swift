import OrbitCore
import SwiftUI

/// Who an app comes from, in words and as a badge. Only what the signature proves counts as identified.
struct Signer: Equatable {
    enum Kind { case apple, appStore, identified, unknown }
    let kind: Kind
    init(_ a: InstalledApp) {
        guard let s = a.signature else {
            kind = switch a.source { case .apple: .apple; case .appStore: .appStore; case .identifiedDeveloper: .identified; case .homebrew, .unknown: .unknown }
            return
        }
        kind = s.state != .confirmed ? .unknown : a.source == .apple ? .apple : s.developer != nil ? .identified : a.source == .appStore ? .appStore : .identified
    }
    var title: String { switch kind { case .apple: "Apple"; case .appStore: "App Store"; case .identified: "Identified developer"; case .unknown: "Unknown developer" } }
    var symbol: String { switch kind { case .apple: "apple.logo"; case .appStore: "bag.fill"; case .identified: "checkmark.seal.fill"; case .unknown: "exclamationmark.triangle.fill" } }
    var tint: RGB { switch kind { case .apple: OrbitColor.rest; case .appStore: OrbitColor.segments[3]; case .identified: OrbitColor.good; case .unknown: OrbitColor.danger } }

    /// The developer line, and what it is worth.
    static func developer(_ a: InstalledApp) -> (name: String, note: String) {
        guard let s = a.signature else { return a.isSystem || a.source == .apple ? ("Apple", "Part of macOS.") : ("Unknown", "The signature was not read.") }
        switch s.state {
        case .confirmed:
            if let d = s.developer { return (d, "Apple's certificate confirms this name. Orbit did not check whether every file in the app is unchanged.") }
            return a.source == .appStore ? ("Not named in the app", "App Store apps are signed by Apple. The App Store page names the developer.") : ("Apple", "Signed by Apple.")
        case .changed(let n): return ("Unknown", (n.map { "The signature names \($0), but it" } ?? "The signature") + " does not match the app any more. The app was changed after it was signed.")
        case .unconfirmed(let n): return ("Unknown", "Signed " + (n.map { "as “\($0)” " } ?? "") + "with a certificate that does not come from Apple, so the name proves nothing. The original developer did not sign this copy in the usual way.")
        case .anonymous: return ("Unknown", "The signature holds no name, so nothing shows who made this copy.")
        case .unsigned: return ("Unknown", "The app is not signed, so nothing shows who made it.")
        }
    }
}

struct SignerBadge: View {
    let app: InstalledApp
    @Environment(\.palette) private var p
    var body: some View {
        let s = Signer(app), c = p.status(s.tint)
        HStack(spacing: 4) {
            Image(systemName: s.symbol).font(.system(size: 9, weight: .semibold)).accessibilityHidden(true)
            Text(s.title).font(.system(size: 11, weight: .medium)).fixedSize()
        }
        .foregroundStyle(c).padding(.horizontal, 7).frame(height: 18)
        .background(Capsule().fill(s.tint.color.opacity(p.isDark ? 0.14 : 0.24))).overlay(Capsule().strokeBorder(c.opacity(0.3), lineWidth: 0.75))
        .help(app.signature?.developer ?? Signer.developer(app).note)
    }
}

/// The developer block above the files of an app.
struct SignerDetails: View {
    let app: InstalledApp
    @Environment(\.palette) private var p
    var body: some View {
        let d = Signer.developer(app)
        Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 5) {
            GridRow {
                label("Developer")
                VStack(alignment: .leading, spacing: 2) {
                    Text(d.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(p.ink.color).textSelection(.enabled)
                    Text(d.note).font(.system(size: 11.5)).foregroundStyle(p.dim.color).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let t = app.signature?.team { GridRow { label("Team ID"); Text(t).font(.system(size: 12.5)).foregroundStyle(p.ink.color).textSelection(.enabled) } }
            if let b = app.bundleID { GridRow { label("Identifier"); Text(b).font(.system(size: 12.5)).foregroundStyle(p.ink.color).textSelection(.enabled) } }
            if let c = app.copyright { GridRow { label("Copyright line"); Text(c).font(.system(size: 12.5)).foregroundStyle(p.ink.color).lineLimit(3).help("Written by whoever built the app. Nobody checked it.") } }
        }
        .accessibilityElement(children: .combine)
    }
    private func label(_ t: String) -> some View { Text(t).font(.system(size: 12)).foregroundStyle(p.dim.color).padding(.top, 1).fixedSize() }
}
