import Foundation

/// Which layer of the Mac an event was seen on.
public enum Layer: String, Codable, CaseIterable, Sendable {
    /// The agent's own log: what it says it did (Claude Code, Codex, freefall, computerMCP).
    case log
    /// Keyboard and mouse events seen by the listen-only event tap.
    case input
    /// Accessibility notifications: something on screen changed.
    case ui
    /// tapward itself.
    case system
}

/// Who did it.
public enum ActorKind: String, Codable, Sendable {
    case agent, you, unclaimed
}

/// How sure tapward is about who did it.
public enum Confidence: String, Codable, Sendable {
    /// The agent wrote it in its own log.
    case certain
    case likely
    case unsure
    case unknown
}

/// One row of the timeline: one action, by someone, somewhere.
public struct TimelineEvent: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var time: Date
    public var layer: Layer
    public var actor: ActorKind
    /// Display name of the agent ("Claude Code", "Codex", a process name). For a prompt
    /// you typed to an agent, the agent you typed it to.
    public var agent: String?
    /// tool_call, prompt, session, keys, click, scroll, ui_change, app_update
    public var kind: String
    public var app: String?
    /// One line, already scrubbed of secrets.
    public var summary: String
    public var detail: [String: String]
    /// Set when the action may not be undoable (send, delete, pay, force push...).
    public var risk: String?
    public var confidence: Confidence
    /// How tapward decided who did it.
    public var reason: String?
    public var session: String?
    /// Whether the action touches the screen (clicks, typing, UI changes).
    public var gui: Bool
    /// How many raw events this row stands for (bursts are merged).
    public var count: Int

    public init(id: String, time: Date, layer: Layer, actor: ActorKind, agent: String? = nil,
                kind: String, app: String? = nil, summary: String, detail: [String: String] = [:],
                risk: String? = nil, confidence: Confidence, reason: String? = nil,
                session: String? = nil, gui: Bool = false, count: Int = 1) {
        self.id = id
        self.time = time
        self.layer = layer
        self.actor = actor
        self.agent = agent
        self.kind = kind
        self.app = app
        self.summary = summary
        self.detail = detail
        self.risk = risk
        self.confidence = confidence
        self.reason = reason
        self.session = session
        self.gui = gui
        self.count = count
    }

    /// "Claude Code", "你" or "无人认领".
    public var actorLabel: String {
        switch actor {
        case .agent: return agent ?? "agent"
        case .you: return "你"
        case .unclaimed: return "无人认领"
        }
    }
}

/// Short, stable ids for lines that carry none (FNV-1a, 64 bit).
public enum Stable {
    public static func hash(_ s: String) -> String {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in s.utf8 {
            h ^= UInt64(b)
            h = h &* 0x0000_0100_0000_01B3
        }
        return String(h, radix: 16)
    }
}
