import OrbitCore
import Foundation

// MARK: Xcode

extension CleanupScan {
    static let buildTools = ["xcodebuild", "swbbuildservice", "xcbbuildservice"]
    func xcode() async -> [String] {
        let app = apps["com.apple.dt.Xcode"], dev = library.sub("Developer"), root = dev.sub("Xcode"), g = "xcode"
        // Command line builds use the same folders without Xcode being open.
        let isBuilding = Self.buildTools.contains { running.isRunning(named: $0) }
        let buildNote = isBuilding ? "A build is running now. Wait until it is done." : nil
        for u in FS.folders(root.sub("DerivedData")) {
            let name = u.lastPathComponent, path = FS.plist(u.sub("info.plist"))?["WorkspacePath"] as? String
            if let path {
                let project = URL(fileURLWithPath: path)
                collector.add(u, group: g, key: "derived:" + name, title: project.deletingPathExtension().lastPathComponent, subtitle: "Build data. Xcode builds it again.", app: app, symbol: "hammer",
                              ticked: !isBuilding, note: buildNote ?? (FS.exists(project) ? nil : "The project is no longer at \(ProgressMeter.short(project))."))
            } else {
                collector.add(u, group: g, key: "derived-shared", title: "Shared build data", subtitle: "Used by all projects. Xcode builds it again.", app: app, symbol: "hammer", ticked: !isBuilding, note: buildNote)
            }
        }
        for platform in ["iOS", "watchOS", "tvOS", "visionOS"] {
            let all = FS.folders(root.sub("\(platform) DeviceSupport")).sorted { (FS.info($0.path).map(FS.modified) ?? .distantPast) > (FS.info($1.path).map(FS.modified) ?? .distantPast) }
            for (n, u) in all.enumerated() {
                collector.add(u, group: g, key: "support:" + platform, title: "\(platform) device support", subtitle: "Copied again when you connect a device", app: app, symbol: "iphone",
                              ticked: n > 0, note: n == 0 ? "Newest version, probably for a device you use now." : nil)
            }
        }
        for u in FS.folders(root.sub("Archives")).flatMap(FS.folders) where u.pathExtension == "xcarchive" {
            let info = FS.plist(u.sub("Info.plist"))
            collector.add(u, group: g, key: "archive:" + u.path.lowercased(), title: info?["Name"] as? String ?? u.deletingPathExtension().lastPathComponent,
                          subtitle: (info?["CreationDate"] as? Date).map { "Archive made \(Ages.text(since: $0))" } ?? "Archive", app: app, symbol: "archivebox",
                          ticked: false, note: "Needed to read crash reports of this release. It cannot be made again.")
        }
        for (u, title) in [(caches.sub("com.apple.dt.Xcode"), "Xcode caches"), (root.sub("UserData/Previews"), "SwiftUI previews"), (dev.sub("CoreSimulator/Caches"), "Simulator caches")] {
            collector.add(u, group: g, key: title, title: title, subtitle: "Xcode builds it again", app: app, symbol: "hammer", ticked: !isBuilding && !running.isRunning(named: "Simulator"), note: buildNote)
        }
        return await unavailableSimulators(in: dev.sub("CoreSimulator/Devices"), xcode: app)
    }

    static func unavailableSimulatorIDs(_ json: Data) -> [(id: String, name: String)]? {
        guard let root = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any], let groups = root["devices"] as? [String: [[String: Any]]] else { return nil }
        return groups.values.joined().compactMap { d in
            guard d["isAvailable"] as? Bool == false, let id = d["udid"] as? String, UUID(uuidString: id) != nil else { return nil }
            return (id, d["name"] as? String ?? "Simulator")
        }.sorted { $0.name < $1.name }
    }
    private func unavailableSimulators(in folder: URL, xcode: KnownApp?) async -> [String] {
        guard includesSystem, let xcode, FS.folders(folder).contains(where: { UUID(uuidString: $0.lastPathComponent) != nil }) else { return [] }
        let result = try? await Tool.run("/usr/bin/xcrun", ["simctl", "list", "devices", "--json"], environment: ["DEVELOPER_DIR": xcode.url.sub("Contents/Developer").path], timeout: 25)
        guard let result, result.status == 0, let list = Self.unavailableSimulatorIDs(result.output) else { return ["Xcode did not answer, so unavailable simulators are not listed."] }
        for s in list {
            collector.add(folder.sub(s.id), group: "xcode", key: "simulator:" + s.id, title: s.name, subtitle: "Simulator without an installed system version", app: xcode, symbol: "iphone.slash",
                          ticked: false, note: "Includes the apps and data inside this simulator.")
        }
        return []
    }
}

// MARK: Developer tools

extension CleanupScan {
    struct ToolCache { let id: String, title: String, paths: [String], ticked: Bool, note: String? }
    static let tools: [ToolCache] = [
        .init(id: "npm", title: "npm", paths: [".npm/_cacache", ".npm/_logs"], ticked: true, note: nil),
        .init(id: "npm", title: "npm", paths: [".npm/_npx"], ticked: false, note: "Tools started with npx may be running from here."),
        .init(id: "yarn", title: "Yarn", paths: ["Library/Caches/Yarn", ".yarn/berry/cache"], ticked: true, note: nil),
        .init(id: "pnpm", title: "pnpm", paths: ["Library/Caches/pnpm"], ticked: true, note: nil),
        .init(id: "pnpm", title: "pnpm", paths: ["Library/pnpm/store", ".pnpm-store", ".local/share/pnpm/store"], ticked: false, note: "Your projects share these files, so this may free less than shown."),
        .init(id: "bun", title: "Bun", paths: [".bun/install/cache"], ticked: true, note: nil),
        .init(id: "deno", title: "Deno", paths: ["deps", "gen", "npm", "remote"].map { "Library/Caches/deno/" + $0 }, ticked: true, note: nil),
        .init(id: "pip", title: "pip", paths: ["Library/Caches/pip", ".cache/pip"], ticked: true, note: nil),
        .init(id: "uv", title: "uv", paths: [".cache/uv", "Library/Caches/uv"], ticked: false, note: "Tools started with uvx may be running from here."),
        .init(id: "poetry", title: "Poetry", paths: ["Library/Caches/pypoetry/cache", "Library/Caches/pypoetry/artifacts"], ticked: true, note: nil),
        .init(id: "homebrew", title: "Homebrew", paths: ["Library/Caches/Homebrew"], ticked: true, note: nil),
        .init(id: "gradle", title: "Gradle", paths: [".gradle/caches", ".gradle/daemon"], ticked: true, note: nil),
        .init(id: "gradle", title: "Gradle", paths: [".gradle/wrapper/dists"], ticked: false, note: "Gradle versions your projects use. They are downloaded again when needed."),
        .init(id: "cocoapods", title: "CocoaPods", paths: ["Library/Caches/CocoaPods"], ticked: true, note: nil),
        .init(id: "cargo", title: "Cargo", paths: [".cargo/registry/cache", ".cargo/registry/src"], ticked: true, note: nil),
        .init(id: "swiftpm", title: "Swift packages", paths: ["Library/Caches/org.swift.swiftpm"], ticked: true, note: nil),
        .init(id: "go", title: "Go", paths: ["Library/Caches/go-build"], ticked: true, note: nil),
        .init(id: "composer", title: "Composer", paths: ["Library/Caches/composer", ".composer/cache"], ticked: true, note: nil),
        .init(id: "electron", title: "Electron", paths: ["Library/Caches/electron", "Library/Caches/electron-builder"], ticked: true, note: nil),
        .init(id: "node", title: "Node.js", paths: ["Library/Caches/node-gyp", "Library/Caches/typescript", "Library/Caches/node"], ticked: true, note: nil),
        .init(id: "android", title: "Android tools", paths: [".android/cache"], ticked: true, note: nil),
        .init(id: "playwright", title: "Playwright browsers", paths: ["Library/Caches/ms-playwright"], ticked: false, note: "Test browsers must be installed again by hand."),
        .init(id: "cypress", title: "Cypress", paths: ["Library/Caches/Cypress"], ticked: false, note: "The test app must be installed again by hand."),
        .init(id: "puppeteer", title: "Puppeteer browsers", paths: [".cache/puppeteer"], ticked: false, note: "Test browsers must be installed again by hand."),
    ]
    func developerTools() {
        // The Gradle daemon is a plain Java program and keeps using its cache between builds.
        let hasJava = running.isRunning(named: "java")
        for t in Self.tools {
            let busy = t.id == "gradle" && t.ticked && hasJava
            for p in t.paths {
                collector.add(home.sub(p), group: "developer", key: t.id, title: t.title, subtitle: "Downloaded or built again when needed", symbol: "terminal", ticked: t.ticked && !busy, note: busy ? "A Java program is running and may be using this." : t.note)
            }
        }
        // Real data that only happens to live in Caches.
        for p in ["Library/Caches/pypoetry", "Library/Caches/deno"] { collector.reserve(home.sub(p)) }
    }
}

// MARK: AI tools

extension CleanupScan {
    /// Only fixed cache and log folders are listed. Settings, sign-ins, sessions and history are never looked at.
    func aiTools() {
        let g = "ai-tools", symbol = "sparkles"
        func add(_ paths: [URL], _ key: String, _ title: String, app: KnownApp? = nil, busy: Bool = false, ticked: Bool = true, note: String? = nil) {
            for u in paths {
                collector.add(u, group: g, key: key, title: title, subtitle: "Caches and logs", app: app, symbol: symbol, ticked: ticked && !busy,
                              note: busy ? Collector.join("\(title) is running. Quit it before removing this.", note) : note)
            }
        }
        let claudeVersions = home.sub(".local/share/claude/versions")
        let claudeBusy = running.isRunning(named: "claude") || running.isRunning(from: claudeVersions)
        add([caches.sub("claude-cli-nodejs"), home.sub(".claude/cache"), home.sub(".claude/debug"), home.sub(".claude/statsig")], "claude-code", "Claude Code", busy: claudeBusy)
        oldVersions(in: claudeVersions, current: [home.sub(".local/bin/claude")], key: "claude-code-versions", title: "Claude Code old versions")
        oldVersions(in: support.sub("Claude/claude-code"), current: [], key: "claude-desktop-versions", title: "Claude Code versions in the Claude app", app: apps["com.anthropic.claudefordesktop"])

        let codexBusy = running.isRunning(named: "codex"), releases = home.sub(".codex/packages/standalone/releases")
        add([home.sub(".codex/cache"), home.sub(".codex/log")], "codex", "Codex", busy: codexBusy)
        oldVersions(in: releases, current: [home.sub(".codex/packages/standalone/current"), home.sub(".local/bin/codex")], key: "codex-versions", title: "Codex old versions")

        let cursor = apps.owner(of: "com.todesktop.230313mzl4w4u92") ?? apps.owner(of: "Cursor"), base = support.sub("Cursor")
        add(engineCacheFolders(in: base) + [base.sub("logs"), caches.sub("com.todesktop.230313mzl4w4u92"), caches.sub("com.todesktop.230313mzl4w4u92.ShipIt"), caches.sub("cursor-compile-cache")], "cursor", "Cursor", app: cursor)
        oldVersions(in: home.sub(".local/share/cursor-agent/versions"), current: [home.sub(".local/bin/cursor-agent"), home.sub(".local/bin/agent")], key: "cursor-versions", title: "Cursor agent old versions")

        // ~/.gemini/tmp is left out on purpose, because it holds chats and checkpoints.
        add([home.sub(".gemini/cache"), home.sub(".gemini/logs")], "gemini", "Gemini", busy: running.isRunning(named: "gemini"))
    }

    /// Lists version folders except the newest one, the one a link points to, and any that is running.
    private func oldVersions(in folder: URL, current links: [URL], key: String, title: String, app: KnownApp? = nil) {
        let all = FS.children(folder).filter { u in
            guard let c = u.lastPathComponent.first, c.isNumber, let s = FS.info(u.path) else { return false }
            return FS.isFolder(s) || FS.isFile(s)
        }
        guard all.count > 1, let newest = all.max(by: { $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedAscending }) else { return }
        let targets = links.compactMap { FS.real($0.path)?.lowercased() }
        func inUse(_ u: URL) -> Bool {
            let p = (FS.real(u.path) ?? u.path).lowercased()
            return u == newest || targets.contains { $0 == p || $0.hasPrefix(p + "/") } || running.isRunning(from: u)
        }
        for u in all where !inUse(u) {
            collector.add(u, group: "ai-tools", key: key, title: title, subtitle: "The newest version stays", app: app, symbol: "clock.arrow.circlepath", ticked: false,
                          note: "Older version. \(newest.lastPathComponent) stays installed.")
        }
    }
}

// MARK: Local models

extension CleanupScan {
    func models() {
        ollama()
        let g = "ai-models"
        for root in [home.sub(".lmstudio/models"), home.sub(".cache/lm-studio/models")] {
            for u in FS.folders(root).flatMap(FS.folders) {
                let maker = u.deletingLastPathComponent().lastPathComponent
                collector.add(u, group: g, key: "lmstudio:" + u.path.lowercased(), title: u.lastPathComponent, subtitle: "LM Studio, \(maker)", app: apps.owner(of: "LM Studio"), symbol: "brain", ticked: false, note: "Must be downloaded again to use it.")
            }
        }
        for u in FS.folders(home.sub(".cache/huggingface/hub")) {
            let parts = u.lastPathComponent.components(separatedBy: "--")
            guard parts.count >= 2, ["models", "datasets", "spaces"].contains(parts[0]) else { continue }
            collector.add(u, group: g, key: "hf:" + u.lastPathComponent, title: parts.dropFirst().joined(separator: "/"), subtitle: parts[0] == "models" ? "Hugging Face model" : parts[0] == "datasets" ? "Hugging Face dataset" : "Hugging Face space",
                          symbol: "brain", ticked: false, note: "Must be downloaded again to use it.")
        }
        for (path, title) in [(".cache/whisper", "Whisper models"), (".cache/torch/hub/checkpoints", "PyTorch model files")] {
            collector.add(home.sub(path), group: g, key: path, title: title, subtitle: "Used by Python tools", symbol: "brain", ticked: false, note: "Must be downloaded again to use it.")
        }
    }

    /// Ollama keeps a small manifest per model and shares large layers between models.
    private func ollama() {
        let root = home.sub(".ollama/models"), manifests = root.sub("manifests")
        struct Model { let manifest: URL, name: String, layers: Set<String> }
        var models: [Model] = [], isComplete = true
        for registry in FS.folders(manifests) { for space in FS.folders(registry) { for model in FS.folders(space) { for tag in FS.children(model) {
            guard let s = FS.info(tag.path), FS.isFile(s), !tag.lastPathComponent.hasPrefix(".") else { continue }
            guard let j = FS.json(tag), let list = j["layers"] as? [[String: Any]] else { isComplete = false; continue }
            var layers = Set(list.compactMap { $0["digest"] as? String })
            if let c = (j["config"] as? [String: Any])?["digest"] as? String { layers.insert(c) }
            let owner = space.lastPathComponent == "library" ? "" : space.lastPathComponent + "/"
            models.append(Model(manifest: tag, name: owner + model.lastPathComponent + ":" + tag.lastPathComponent, layers: layers))
        } } } }
        var users: [String: Int] = [:]
        for m in models { for l in m.layers { users[l, default: 0] += 1 } }
        let app = apps.owner(of: "Ollama")
        for m in models {
            let title = m.name, key = "ollama:" + m.manifest.path.lowercased()
            guard collector.add(m.manifest, group: "ai-models", key: key, title: title, subtitle: "Ollama model", app: app, symbol: "brain", ticked: false, note: "The model's list of files.") else { continue }
            for l in m.layers.sorted() {
                let blob = root.sub("blobs").appendingPathComponent(l.replacingOccurrences(of: ":", with: "-"))
                guard !l.contains("/"), FS.exists(blob) else { continue }
                if users[l] == 1, isComplete {
                    collector.add(blob, group: "ai-models", key: key, title: title, app: app, ticked: false)
                } else {
                    collector.append(PathEntry(url: blob, isSelected: false, isRemovable: false, note: "Shared with another model, so it stays."), group: "ai-models", key: key, title: title)
                }
            }
        }
    }
}
