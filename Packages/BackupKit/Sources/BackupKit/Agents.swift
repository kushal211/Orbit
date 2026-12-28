import Foundation
import OrbitCore

/// AI tools and where they keep their settings, chats, skills and logins. Paths are relative to Home.
struct Agent: Sendable {
    let id: String, title: String, paths: [String]
    /// Bundle ids of its apps, and commands in Terminal. Both write to the same files.
    var apps: [String] = [], tools: [String] = []
    /// The name in "… is open", when it differs from the title.
    var openName: String?
    var symbol = "sparkles"

    private static let support = "Library/Application Support/"
    /// Most used first. A new tool needs one line here. Ids are remembered in the settings, so they must not change.
    static let known: [Agent] = [
        Agent(id: "claude", title: "Claude", paths: [".claude", ".claude.json", support + "Claude", "claude-memory", ".claude-accounts", ".claude-accounts.sh", support + "com.claude.history-viewer"], apps: ["com.anthropic.claudefordesktop"], tools: ["claude"]),
        Agent(id: "codex", title: "ChatGPT and Codex", paths: [".codex", support + "Codex", support + "OpenAI", support + "com.openai.chat", support + "com.openai.codex", support + "com.openai.atlas"], apps: ["com.openai.codex", "com.openai.chat", "com.openai.atlas"], tools: ["codex"], openName: "ChatGPT or Codex", symbol: "chevron.left.forwardslash.chevron.right"),
        Agent(id: "gemini", title: "Gemini and Antigravity", paths: [".gemini", ".antigravity", ".antigravity-ide", support + "Antigravity", support + "Antigravity IDE"], apps: ["com.google.antigravity", "com.google.antigravity-ide"], tools: ["gemini", "agy"], openName: "Gemini or Antigravity"),
        Agent(id: "grok", title: "Grok", paths: [".grok", support + "Grok"], tools: ["grok"]),
        Agent(id: "copilot", title: "GitHub Copilot", paths: [".copilot", ".config/github-copilot"], tools: ["copilot"]),
        Agent(id: "cursor", title: "Cursor", paths: [".cursor", ".config/cursor", support + "Cursor"], apps: ["com.todesktop.230313mzl4w4u92"], tools: ["cursor-agent"], symbol: "cursorarrow"),
        Agent(id: "windsurf", title: "Windsurf", paths: [".codeium", ".windsurf", support + "Windsurf"], apps: ["com.exafunction.windsurf"]),
        Agent(id: "vscode", title: "VS Code", paths: [".vscode", ".vscode-shared", support + "Code/User", support + "Code/agentPlugins", support + "Code/agentSessionData", support + "Code/agent-host"], apps: ["com.microsoft.VSCode"], symbol: "curlybraces"),
        Agent(id: "perplexity", title: "Perplexity", paths: [support + "Perplexity", support + "ai.perplexity.mac", support + "ai.perplexity.macv3", "Library/Containers/ai.perplexity.mac"], apps: ["ai.perplexity.mac", "ai.perplexity.macv3"]),
        Agent(id: "opencode", title: "OpenCode", paths: [".opencode", ".config/opencode", ".local/share/opencode", ".local/state/opencode", support + "ai.opencode.desktop"], apps: ["ai.opencode.desktop"], tools: ["opencode"]),
        Agent(id: "openclaw", title: "OpenClaw", paths: [".openclaw", ".clawdbot", ".moltbot"], tools: ["openclaw"]),
        Agent(id: "hermes", title: "Hermes Agent", paths: [".hermes"], tools: ["hermes"]),
        Agent(id: "qwen", title: "Qwen Code", paths: [".qwen"], tools: ["qwen"]),
        Agent(id: "kimi", title: "Kimi", paths: [".kimi", ".kimi-code"], tools: ["kimi"]),
        Agent(id: "deepseek", title: "DeepSeek", paths: [".deepseek"], tools: ["deepseek"]),
        Agent(id: "mistral", title: "Mistral Vibe", paths: [".vibe"], tools: ["vibe"]),
        Agent(id: "kiro", title: "Kiro and Amazon Q", paths: [".kiro", support + "Kiro", support + "kiro-cli", ".aws/amazonq", support + "amazon-q"], apps: ["dev.kiro.desktop"], tools: ["kiro-cli", "q"], openName: "Kiro or Amazon Q"),
        Agent(id: "aider", title: "Aider", paths: [".aider", ".aider.conf.yml", ".aider.model.settings.yml", ".aider.model.metadata.json"]),
        Agent(id: "goose", title: "Goose", paths: [".config/goose", ".local/share/goose", ".local/state/goose", support + "Goose", support + "Block/goose"], tools: ["goose", "goosed"]),
        Agent(id: "amp", title: "Amp", paths: [".amp", ".config/amp", ".local/share/amp"], tools: ["amp"]),
        Agent(id: "factory", title: "Factory Droid", paths: [".factory"], tools: ["droid"]),
        Agent(id: "augment", title: "Augment", paths: [".augment"], tools: ["auggie"]),
        Agent(id: "cline", title: "Cline", paths: [".cline"]),
        Agent(id: "roo", title: "Roo Code", paths: [".roo"]),
        Agent(id: "kilo", title: "Kilo Code", paths: [".kilocode", ".kilo", ".config/kilo", ".local/share/kilo"], tools: ["kilo"]),
        Agent(id: "continue", title: "Continue", paths: [".continue"]),
        Agent(id: "junie", title: "Junie", paths: [".junie"], tools: ["junie"]),
        Agent(id: "trae", title: "Trae", paths: [".trae", ".trae-cn", support + "Trae", support + "Trae CN"]),
        Agent(id: "zed", title: "Zed", paths: [".config/zed", support + "Zed"], apps: ["dev.zed.Zed"]),
        Agent(id: "warp", title: "Warp", paths: [".warp", support + "dev.warp.Warp-Stable"], apps: ["dev.warp.Warp-Stable"]),
        Agent(id: "crush", title: "Crush", paths: [".config/crush", ".local/share/crush"], tools: ["crush"]),
        Agent(id: "openhands", title: "OpenHands", paths: [".openhands"], tools: ["openhands"]),
        Agent(id: "pi", title: "Pi", paths: [".pi"], tools: ["pi"]),
        Agent(id: "cagent", title: "Docker Agent", paths: [".cagent", ".config/cagent"], tools: ["cagent"]),
        Agent(id: "llm", title: "LLM", paths: [support + "io.datasette.llm"]),
        Agent(id: "tabnine", title: "Tabnine", paths: [".tabnine", support + "TabNine"]),
        Agent(id: "ollama", title: "Ollama", paths: [".ollama", support + "Ollama"], apps: ["com.electron.ollama"], tools: ["ollama"], symbol: "cube"),
        Agent(id: "lmstudio", title: "LM Studio", paths: [".lmstudio", ".cache/lm-studio", support + "LM Studio", support + "LM-Studio"], apps: ["ai.elementlabs.lmstudio"], symbol: "cube"),
        Agent(id: "jan", title: "Jan", paths: ["jan", support + "Jan"], apps: ["jan.ai.app"], symbol: "cube"),
        Agent(id: "anythingllm", title: "AnythingLLM", paths: [support + "anythingllm-desktop"], symbol: "cube"),
        Agent(id: "cherry", title: "Cherry Studio", paths: [".cherrystudio", support + "CherryStudio"], symbol: "cube"),
        Agent(id: "agents", title: "Agents", paths: [".agents", ".config/agents", ".skills", ".mcp"], symbol: "person.2"),
    ]

    var item: BackupItem {
        var i = BackupItem(id: id, title: title, symbol: symbol, kind: .group, paths: paths, archiveName: id == "vscode" ? "vscode-settings" : id, holdsSecrets: true)
        i.isAgent = true
        return i
    }

    // MARK: Tools that are not in the list

    static let foundPrefix = "found:"
    private static let files: Set<String> = ["mcp.json", "mcp_config.json", "mcp_settings.json", "mcp-config.json", "agents.md", "claude.md", "gemini.md"]
    private static let folders: Set<String> = ["skills", "agents", "sessions", "conversations", "chats", "transcripts", "memory", "memories", "prompts", "mcp", "subagents"]
    /// One file that only AI tools have, or two folders that they usually have.
    static func looksLikeOne(_ names: [String]) -> Bool {
        let n = Set(names.map { $0.lowercased() })
        return !n.isDisjoint(with: files) || n.intersection(folders).count >= 2
    }
    /// Hidden settings folders that look like an AI tool.
    static func others(home: String) -> [BackupItem] {
        let taken = known.flatMap(\.paths)
        func names(_ p: String) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: p)) ?? []).sorted() }
        let candidates = names(home).filter { $0.hasPrefix(".") && $0 != ".Trash" } + [".config", ".local/share"].flatMap { f in names(home + "/" + f).filter { !$0.hasPrefix(".") }.map { f + "/" + $0 } }
        var out: [BackupItem] = []
        for c in candidates where !taken.contains(where: { $0 == c || $0.hasPrefix(c + "/") || c.hasPrefix($0 + "/") }) {
            guard FileRecord(path: home + "/" + c)?.kind == .folder, looksLikeOne(names(home + "/" + c)) else { continue }
            let n = String((c as NSString).lastPathComponent.drop { $0 == "." })
            var i = BackupItem(id: foundPrefix + c, title: n.prefix(1).uppercased() + n.dropFirst(), symbol: "questionmark.folder", kind: .group, paths: [home + "/" + c], archiveName: n, holdsSecrets: true)
            i.isAgent = true; i.note = "Not a tool Orbit knows, but its files look like an AI tool."
            out.append(i)
        }
        return out
    }
}
