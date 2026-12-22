import Foundation

public struct KnownAgent: Sendable, Hashable {
    public let name: String
    public let bundleIDs: [String]
    public let processNames: [String]
}

/// Agents tapward recognises by their app or process.
public enum AgentCatalog {
    public static let known: [KnownAgent] = [
        KnownAgent(name: "ChatGPT（含 Skydive）", bundleIDs: ["com.openai.chat"], processNames: ["ChatGPT"]),
        KnownAgent(name: "Claude 桌面版", bundleIDs: ["com.anthropic.claudefordesktop"], processNames: ["Claude"]),
        KnownAgent(name: "Claude Code", bundleIDs: [], processNames: ["claude"]),
        KnownAgent(name: "Codex", bundleIDs: ["com.openai.codex"], processNames: ["codex", "Codex"]),
        KnownAgent(name: "freefall", bundleIDs: ["ai.freefall.app"], processNames: ["freefall", "Freefall"]),
        KnownAgent(name: "Freefall 原型", bundleIDs: ["local.freefall.agent"], processNames: []),
        KnownAgent(name: "Cursor", bundleIDs: ["com.todesktop.230313mzl4w4u92"], processNames: ["Cursor"]),
    ]

    /// Programs whose synthetic input is you, working through a tool you run.
    public static let userTools: Set<String> = [
        "TextExpander", "Keyboard Maestro Engine", "Keyboard Maestro", "Raycast", "Alfred", "BetterTouchTool",
        "1Password", "Hammerspoon", "Karabiner-Elements", "karabiner_grabber", "screensharingd",
        "UniversalControl", "Espanso", "espanso", "Rectangle", "Magnet",
    ]

    public static func agent(forProcess name: String, bundleID: String?) -> String? {
        if let b = bundleID, let k = known.first(where: { $0.bundleIDs.contains(b) }) { return k.name }
        return known.first(where: { $0.processNames.contains(name) })?.name
    }
}
