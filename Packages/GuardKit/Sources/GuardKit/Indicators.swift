import Foundation

/// Exact names and places used by well-known Mac malware and adware, collected from public security reports.
/// Only an exact match counts. A match is the only thing Orbit calls a known threat.
struct ThreatFamily: Sendable {
    let name: String, summary: String
    /// Launch job labels.
    var labels: [String] = []
    /// Files and folders. "~" is the home folder.
    var paths: [String] = []
    /// Places with an ordinary name that other software uses too. They only count next to an exact match of the same family.
    var ordinaryPaths: [String] = []
    /// Apple developer teams whose certificates were used only for this family.
    var teams: [String] = []

    static let all: [ThreatFamily] = [
        .init(name: "Genieo", summary: "Adware that changes the search engine and adds ads to web pages.",
              labels: ["com.genieoinnovation.macextension", "com.genieoinnovation.macextension.client", "com.genieo.engine", "com.genieo.completer.download", "com.genieo.completer.update", "com.genieo.completer.ltvbit"],
              paths: ["/Applications/Genieo.app", "~/Library/Application Support/Genieo", "~/Library/Application Support/com.genieoinnovation.Installer"]),
        .init(name: "VSearch", summary: "Adware that adds ads and redirects searches.",
              labels: ["com.vsearch.agent", "com.vsearch.daemon", "com.vsearch.helper"], paths: ["/Library/Application Support/VSearch"]),
        .init(name: "Conduit", summary: "Adware that takes over browser search and start pages.",
              labels: ["com.conduit.loader.agent"], ordinaryPaths: ["/Library/Application Support/Conduit", "~/Library/Application Support/Conduit"]),
        .init(name: "Spigot", summary: "Adware that changes browser search settings.",
              labels: ["com.spigot.SearchProtection", "com.spigot.ApplicationManager"], ordinaryPaths: ["~/Library/Application Support/Spigot"]),
        .init(name: "Silver Sparrow", summary: "A downloader that waits for commands from a remote server.",
              labels: ["init_agent", "init_verx"], paths: ["~/Library/Application Support/agent_updater", "~/Library/Application Support/verx_updater", "/tmp/agent.sh"], teams: ["5834W6MYX3", "MSZ3ZH74RK"]),
        .init(name: "ThiefQuest", summary: "Ransomware that also steals files.",
              labels: ["com.apple.questd"], paths: ["~/Library/AppQuest", "/Library/AppQuest"]),
        .init(name: "KeRanger", summary: "Ransomware that was spread in a fake Transmission release.",
              paths: ["~/Library/.kernel_pid", "~/Library/.kernel_time", "~/Library/.kernel_complete", "~/Library/kernel_service"]),
        .init(name: "Proton", summary: "A remote access tool that steals passwords.",
              labels: ["fr.handbrake.activity_agent", "com.Eltima.UpdaterAgent"], paths: ["~/Library/RenderFiles/activity_agent.app", "/Library/.rand/updateragent.app"]),
        .init(name: "Dok", summary: "Malware that redirects web traffic to read it.", labels: ["com.apple.Safari.pac", "com.apple.Safari.proxy"]),
        .init(name: "CookieMiner", summary: "Malware that steals browser cookies and mines cryptocurrency.",
              labels: ["com.apple.rig", "com.apple.rig2", "com.proxy.initialize"]),
        .init(name: "Mshelper miner", summary: "A hidden cryptocurrency miner.",
              labels: ["com.pplauncher"], paths: ["/Library/Application Support/pplauncher", "/tmp/mshelper"]),
        .init(name: "CpuMeaner", summary: "A hidden cryptocurrency miner.",
              labels: ["com.osxext.cpucooler"], paths: ["~/Library/Application Support/CpuCooler"]),
        .init(name: "FruitFly", summary: "Spyware that can watch the screen and camera.", labels: ["com.client.client"]),
        .init(name: "Komplex", summary: "Spyware used in targeted attacks.", paths: ["/Users/Shared/.local/kextd"]),
        .init(name: "WireLurker", summary: "Malware that spreads to connected iPhones.",
              labels: ["com.apple.machook_damon", "com.apple.globalupdate"]),
        .init(name: "iWorm", summary: "A remote control backdoor.", labels: ["com.JavaW"], paths: ["/Library/Application Support/JavaW"]),
        .init(name: "AppleJeus", summary: "Malware hidden in fake cryptocurrency trading apps.",
              labels: ["org.jmttrading", "vip.unioncrypto"], paths: ["/Library/JMTTrader", "/Library/UnionCrypto"]),
        .init(name: "RustBucket", summary: "A backdoor delivered through a fake PDF viewer.", paths: ["~/Library/Metadata/System Update.app"]),
        .init(name: "CloudMensis", summary: "Spyware that copies documents and key presses.",
              paths: ["/Library/LaunchDaemons/.com.apple.WindowServer.plist", "/Library/WebServer/share/httpd/manual/WindowServer"]),
        .init(name: "DazzleSpy", summary: "Spyware spread through hacked web sites.", paths: ["~/.local/softwareupdate"]),
        .init(name: "Atomic Stealer backdoor", summary: "Keeps access to the Mac for a password stealer.", labels: ["com.finder.helper"]),
        .init(name: "3CX supply chain malware", summary: "Malware delivered through a compromised 3CX release.",
              paths: ["~/Library/Application Support/3CX Desktop App/UpdateAgent"]),
        .init(name: "Khepri backdoor", summary: "A backdoor added to pirated apps.",
              labels: ["com.apple.xssooxxagent"], paths: ["/Users/Shared/com.apple.xssooxxagent"]),
        .init(name: "Advanced Mac Cleaner", summary: "An unwanted app that shows false warnings to sell itself.",
              paths: ["/Applications/Advanced Mac Cleaner.app"]),
        .init(name: "Mac Auto Fixer", summary: "An unwanted app that shows false warnings to sell itself.", paths: ["/Applications/Mac Auto Fixer.app"]),
    ]

    static func matching(label: String?) -> ThreatFamily? { label.flatMap { l in all.first { $0.labels.contains(l) } } }
    static func matching(team: String?) -> ThreatFamily? { team.flatMap { t in all.first { $0.teams.contains(t) } } }
    /// The family whose listed file or folder is, or contains, `path`.
    static func matching(path: String, home: String) -> ThreatFamily? {
        all.first { $0.paths.contains { let p = expand($0, home); return path == p || path.hasPrefix(p + "/") } }
    }
    static func expand(_ p: String, _ home: String) -> String { p.hasPrefix("~/") ? home + p.dropFirst(1) : p }
}

/// Text in a script that is common in malware and rare in ordinary scripts. A match only means "worth checking".
enum ScriptRules {
    static func reasons(_ text: String) -> [String] {
        let t = text.prefix(200_000).lowercased()
        func has(_ p: String) -> Bool { t.range(of: p, options: .regularExpression) != nil }
        var out: [String] = []
        if has("base64\\s+(-d|--decode)[^\\n]{0,80}\\|\\s*(/bin/)?(ba|z|da)?sh\\b") || has("eval[^\\n]{0,20}base64\\s+(-d|--decode)") {
            out.append("It decodes hidden text and runs it as commands.")
        }
        if t.contains("dscl"), t.contains("-authonly") { out.append("It tests the password of your Mac account.") }
        if t.contains("hidden answer"), t.contains("password"), t.contains("osascript") || t.contains("display dialog") {
            out.append("It shows its own window asking for a password.")
        }
        if has("login\\.keychain") && has("(curl|zip|ditto)[^\\n]*") && has("(cookies|wallet|login data)") { out.append("It collects keychain, browser or wallet files.") }
        if has("xattr\\s+(-[a-z]*[cd][a-z]*)\\s+[^\\n]*") && has("curl\\s") && has("chmod\\s+[^\\n]*(\\+x|7[0-7][0-7])") {
            out.append("It downloads a program, removes its download check and makes it runnable.")
        }
        return out
    }
    /// For launch jobs, where downloading and running code in one step is unusual.
    static func launchReasons(_ text: String) -> [String] {
        var out = reasons(text)
        if text.range(of: "(curl|wget)[^\\n|]{0,300}\\|\\s*(sudo\\s+)?(/bin/)?(ba|z|da)?sh\\b", options: .regularExpression) != nil {
            out.append("It downloads commands from the internet and runs them.")
        }
        return out
    }
}

/// Vendors whose official releases always carry their own signature.
struct Vendor: Sendable {
    let prefix: String, name: String
    static let all: [Vendor] = [
        ("com.apple.", "Apple"), ("com.google.", "Google"), ("com.microsoft.", "Microsoft"), ("com.adobe.", "Adobe"), ("org.mozilla.", "Mozilla"),
        ("com.macpaw.", "MacPaw"), ("com.jetbrains.", "JetBrains"), ("com.spotify.", "Spotify"), ("com.tinyspeck.", "Slack"), ("us.zoom.", "Zoom"),
        ("com.getdropbox.", "Dropbox"), ("com.1password.", "1Password"), ("com.agilebits.", "1Password"), ("com.docker.", "Docker"), ("com.brave.", "Brave"),
        ("com.hnc.Discord", "Discord"), ("com.sublimetext.", "Sublime HQ"), ("com.parallels.", "Parallels"), ("com.vmware.", "VMware"), ("com.figma.", "Figma"),
        ("notion.id", "Notion"), ("com.readdle.", "Readdle"), ("com.fournova.", "fournova"), ("com.torusknot.", "Atlassian"), ("com.atlassian.", "Atlassian"),
        ("com.bohemiancoding.", "Sketch"), ("com.panic.", "Panic"), ("com.culturedcode.", "Cultured Code"), ("com.flexibits.", "Flexibits"), ("com.ableton.", "Ableton"),
        ("com.autodesk.", "Autodesk"), ("com.teamviewer.", "TeamViewer"), ("com.openai.", "OpenAI"), ("com.anthropic.", "Anthropic"), ("com.setapp.", "Setapp"),
        ("com.seriflabs.", "Serif"), ("com.pixelmatorteam.", "Pixelmator"), ("com.luckymarmot.", "Paw"), ("com.surteesstudios.", "Surtees Studios"), ("net.whatsapp.", "WhatsApp"),
    ].map { Vendor(prefix: $0.0, name: $0.1) }

    /// Identifiers that macOS and browsers give to small apps that are created on the Mac itself.
    private static let madeLocally = ["com.apple.scripteditor.id.", "com.apple.automator.", "com.apple.safari.webapp."]
    static func isMadeLocally(_ bundleID: String?) -> Bool { bundleID.map { b in madeLocally.contains { b.lowercased().hasPrefix($0) } } ?? false }
    static func of(_ bundleID: String?) -> Vendor? {
        guard let b = bundleID?.lowercased(), !isMadeLocally(b) else { return nil }
        return all.first { b.hasPrefix($0.prefix.lowercased()) }
    }
}
