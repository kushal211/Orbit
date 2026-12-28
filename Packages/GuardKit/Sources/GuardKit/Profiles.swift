import Foundation
import OrbitCore

struct ConfigurationProfile: Sendable, Equatable {
    let id: String, name: String, organization: String?, scope: String, controls: [String]
}

enum ProfileCheck {
    /// nil when macOS did not give an answer.
    static func run() async -> [ConfigurationProfile]? {
        guard let r = await Tool.run("/usr/sbin/system_profiler", ["SPConfigurationProfileDataType", "-json"], timeout: 20), !r.timedOut, r.status == 0 else { return nil }
        return parse(Data(r.output.utf8))
    }

    static func parse(_ data: Data) -> [ConfigurationProfile]? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let scopes = root["SPConfigurationProfileDataType"] as? [[String: Any]] else { return nil }
        var out: [ConfigurationProfile] = []
        for s in scopes {
            let isUser = (s["_name"] as? String)?.hasPrefix("User") ?? false
            for p in s["_items"] as? [[String: Any]] ?? [] {
                let id = p["spconfigprofile_profile_identifier"] as? String ?? p["_name"] as? String ?? ""
                // macOS keeps its own Screen Time settings as a profile.
                if id.isEmpty || id.hasPrefix("com.apple.ManagedSettings") { continue }
                let types = (p["_items"] as? [[String: Any]] ?? []).compactMap { $0["_name"] as? String }
                out.append(.init(id: id, name: p["_name"] as? String ?? id, organization: p["spconfigprofile_organization"] as? String,
                                 scope: isUser ? "your account" : "the whole Mac", controls: Array(Set(types.compactMap(meaning))).sorted()))
            }
        }
        return out
    }

    static func meaning(_ type: String) -> String? {
        let t = type.lowercased()
        let table = [("proxy", "network proxy"), ("vpn", "VPN"), ("wifi", "Wi-Fi"), ("dnssettings", "DNS"), ("webcontent-filter", "web filter"), ("security.root", "trusted certificates"),
                     ("security.pem", "trusted certificates"), ("mdm", "remote management"), ("safari", "Safari settings"), ("chrome", "Chrome settings"), ("microsoft.edge", "Edge settings"),
                     ("mail", "mail accounts"), ("tcc", "privacy permissions"), ("system-extension", "system extensions"), ("applicationaccess", "restrictions"), ("loginitems", "login items")]
        return table.first { t.contains($0.0) }?.1
    }
}
