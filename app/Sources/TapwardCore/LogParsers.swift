import Foundation

// Readers for the logs agents already write on this Mac. Field names were checked against
// real files and against jazzyalex/agent-sessions (MIT), which reads the same formats.

/// Per-file state that later lines need.
public struct ParseContext: Sendable {
    public var file: String
    public var sessionID: String?
    public var cwd: String?
    public var start: Date?
    /// GUI calls whose result hasn't been logged yet, by row id.
    public var openCalls: Set<String> = []
    /// GUI calls whose result was just logged. The engine takes these and clears the list.
    public var finishedCalls: [(id: String, at: Date)] = []

    public init(file: String) {
        self.file = file
    }

    mutating func finish(_ id: String, at: Date) {
        if openCalls.remove(id) != nil { finishedCalls.append((id, at)) }
    }

    func projectDetail() -> [String: String] {
        var d = ["来源文件": file]
        if let c = cwd {
            d["项目"] = (c as NSString).lastPathComponent
            d["目录"] = Redactor.safe(c, 200)
        }
        return d
    }
}

enum JSON {
    static func object(_ line: String) -> [String: Any]? {
        guard let data = line.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return o
    }
}

public enum Dates {
    private static let withFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let plain = ISO8601DateFormatter()

    public static func parse(_ v: Any?) -> Date? {
        if let s = v as? String { return withFraction.date(from: s) ?? plain.date(from: s) }
        if let n = v as? NSNumber {
            let x = n.doubleValue
            return Date(timeIntervalSince1970: x > 1e12 ? x / 1000 : x)
        }
        return nil
    }
}

// MARK: - Claude Code: ~/.claude/projects/<project>/<session>.jsonl

public enum ClaudeCodeParser {
    public static let agentName = "Claude Code"

    public static func parse(_ line: String, _ ctx: inout ParseContext) -> [TimelineEvent] {
        // Most lines are attachments, API records and thinking: skip them before decoding.
        guard line.contains("\"tool_use\"") || line.contains("\"type\":\"user\"") else { return [] }
        guard let o = JSON.object(line), let type = o["type"] as? String, type == "user" || type == "assistant",
              let msg = o["message"] as? [String: Any] else { return [] }
        if let s = o["sessionId"] as? String { ctx.sessionID = s }
        if let c = o["cwd"] as? String { ctx.cwd = c }
        let time = Dates.parse(o["timestamp"]) ?? Date()
        let uuid = o["uuid"] as? String ?? Stable.hash(line)
        var detail = ctx.projectDetail()
        if let b = o["gitBranch"] as? String, !b.isEmpty { detail["分支"] = b }
        if (o["isSidechain"] as? Bool) == true { detail["子任务"] = "是" }

        if type == "user" {
            if (o["isMeta"] as? Bool) == true { return [] }
            var text: String?
            if let s = msg["content"] as? String {
                text = s
            } else if let blocks = msg["content"] as? [[String: Any]] {
                let results = blocks.filter { $0["type"] as? String == "tool_result" }
                if !results.isEmpty {
                    for case let id as String in results.map({ $0["tool_use_id"] }) { ctx.finish("cc:\(id)", at: time) }
                    return []
                }
                text = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                    .joined(separator: " ")
            }
            guard let raw = text?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
                  !raw.hasPrefix("<") else { return [] }
            return [TimelineEvent(id: "cc:\(uuid)", time: time, layer: .log, actor: .you, agent: agentName,
                                  kind: "prompt", summary: "对 \(agentName) 说：" + Redactor.safe(raw, 160),
                                  detail: detail, confidence: .certain, reason: "\(agentName) 的会话记录",
                                  session: ctx.sessionID)]
        }

        guard let blocks = msg["content"] as? [[String: Any]] else { return [] }
        var out: [TimelineEvent] = []
        for (i, b) in blocks.enumerated() where b["type"] as? String == "tool_use" {
            let name = b["name"] as? String ?? "?"
            let d = ToolCalls.describe(tool: name, input: b["input"] as? [String: Any] ?? [:])
            let id = "cc:\(b["id"] as? String ?? "\(uuid)-\(i)")"
            if d.gui { ctx.openCalls.insert(id) }
            out.append(TimelineEvent(
                id: id, time: time, layer: .log, actor: .agent,
                agent: agentName, kind: "tool_call", app: d.app, summary: d.summary,
                detail: detail.merging(d.detail) { _, new in new }, risk: d.risk, confidence: .certain,
                reason: "\(agentName) 自己的会话记录写着这一步", session: ctx.sessionID, gui: d.gui))
        }
        return out
    }
}

// MARK: - Codex: ~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl

public enum CodexParser {
    public static let agentName = "Codex"
    private static let interesting = ["custom_tool_call\"", "function_call\"", "local_shell_call\"",
                                      "session_meta", "turn_context", "\"role\":\"user\""]

    public static func parse(_ line: String, _ ctx: inout ParseContext) -> [TimelineEvent] {
        // Results can be long: look at them only while a GUI call is waiting for one.
        guard interesting.contains(where: line.contains)
            || (!ctx.openCalls.isEmpty && line.contains("call_output\"")) else { return [] }
        guard let o = JSON.object(line), let type = o["type"] as? String,
              let p = o["payload"] as? [String: Any] else { return [] }
        let time = Dates.parse(o["timestamp"]) ?? Date()
        let fallbackID = "\(ctx.file)#\((o["ordinal"] as? NSNumber)?.stringValue ?? Stable.hash(line))"

        switch type {
        case "session_meta":
            ctx.sessionID = (p["id"] as? String) ?? (p["session_id"] as? String)
            if let c = p["cwd"] as? String { ctx.cwd = c }
            var detail = ctx.projectDetail()
            if let v = p["cli_version"] as? String { detail["版本"] = v }
            if let og = p["originator"] as? String { detail["启动方式"] = og }
            let project = ctx.cwd.map { "：" + ($0 as NSString).lastPathComponent } ?? ""
            return [TimelineEvent(id: "cx:\(ctx.sessionID ?? fallbackID):meta", time: time, layer: .log,
                                  actor: .agent, agent: agentName, kind: "session", summary: "开始会话" + project,
                                  detail: detail, confidence: .certain, reason: "Codex 的会话记录",
                                  session: ctx.sessionID)]
        case "turn_context":
            if let c = p["cwd"] as? String { ctx.cwd = c }
            return []
        case "response_item":
            let ptype = p["type"] as? String
            let id = "cx:" + ((p["call_id"] as? String) ?? (p["id"] as? String) ?? fallbackID)
            var detail = ctx.projectDetail()
            switch ptype {
            case "custom_tool_call", "function_call", "local_shell_call":
                let name = (p["name"] as? String) ?? "shell"
                var input: [String: Any] = [:]
                if let s = p["input"] as? String { input = ["input": s] }  // free-text tools such as exec
                if let s = p["arguments"] as? String { input = JSON.object(s) ?? ["input": s] }
                if let a = p["action"] as? [String: Any] { input = a }
                if let ns = p["namespace"] as? String { detail["命名空间"] = ns }
                let d = ToolCalls.describe(tool: name, input: input)
                if d.gui { ctx.openCalls.insert(id) }
                return [TimelineEvent(id: id, time: time, layer: .log, actor: .agent, agent: agentName,
                                      kind: "tool_call", app: d.app, summary: d.summary,
                                      detail: detail.merging(d.detail) { _, new in new }, risk: d.risk,
                                      confidence: .certain, reason: "Codex 自己的会话记录写着这一步",
                                      session: ctx.sessionID, gui: d.gui)]
            case "custom_tool_call_output", "function_call_output":
                ctx.finish(id, at: time)
                return []
            case "message":
                guard p["role"] as? String == "user", let content = p["content"] as? [[String: Any]] else { return [] }
                let text = content.compactMap { $0["text"] as? String }.joined(separator: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                // Injected context (environment, AGENTS.md) starts with a tag or a heading.
                guard !text.isEmpty, !text.hasPrefix("<"), !text.hasPrefix("#") else { return [] }
                return [TimelineEvent(id: id, time: time, layer: .log, actor: .you, agent: agentName,
                                      kind: "prompt", summary: "对 \(agentName) 说：" + Redactor.safe(text, 160),
                                      detail: detail, confidence: .certain, reason: "Codex 的会话记录",
                                      session: ctx.sessionID)]
            default:
                return []
            }
        default:
            return []
        }
    }
}

// MARK: - freefall: <runs dir>/YYYYMMDD-HHMMSS-xxxxxx.jsonl (written with --runs-dir)

public enum FreefallParser {
    public static let agentName = "freefall"
    private static let skipped: Set<String> = ["timing", "stt_early", "frames_held"]
    private static let labels: [String: String] = [
        "task_start": "开始任务", "run_done": "任务结束", "rejected": "拒绝了一步", "interrupt": "被你打断",
        "interrupt_ignored": "没理会打断", "refocus": "切换窗口", "done_check": "检查是否完成",
        "repeat_skipped": "跳过重复的一步", "after_done": "完成后又想做一步", "after_rejected": "完成后的一步被拒",
        "fast_path_fallback": "快捷路径失败", "type_too_long": "要打的字太长",
    ]
    private static let nameFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()

    /// freefall names each log after the time its session started.
    public static func startDate(fileName: String) -> Date? {
        let stem = (fileName as NSString).deletingPathExtension
        guard stem.count >= 15 else { return nil }
        return nameFormat.date(from: String(stem.prefix(15)))
    }

    /// A value that is one short code word or number ("not_in_front", 3). Sentences are left
    /// out: a reason or a summary can quote what was typed.
    static func code(_ v: Any?) -> String? {
        guard let s = ToolCalls.str(v), s.count <= 40, !s.isEmpty,
              s.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" || $0 == ".") })
        else { return nil }
        return s
    }

    public static func parse(_ line: String, _ ctx: inout ParseContext) -> [TimelineEvent] {
        guard let o = JSON.object(line), let type = code(o["type"]), !skipped.contains(type) else { return [] }
        let fileName = (ctx.file as NSString).lastPathComponent
        if ctx.start == nil { ctx.start = startDate(fileName: fileName) ?? Date() }
        if ctx.sessionID == nil { ctx.sessionID = (fileName as NSString).deletingPathExtension }
        let t = (o["t"] as? NSNumber)?.doubleValue ?? 0
        let time = (ctx.start ?? Date()).addingTimeInterval(t)
        // freefall logs whole command lines, typed text included: never show them as they are.
        let command = FreefallCommand.safe((o["line"] as? String) ?? (o["raw"] as? String) ?? "")
        let note = code(o["reason"]) ?? code(o["status"]) ?? code(o["result"]) ?? ""
        let refused = type == "rejected" || type.hasSuffix("_refused")
        var parts = [labels[type] ?? (refused ? "安全规则拦下一步" : type)]
        if !command.isEmpty { parts.append(command) }
        if !note.isEmpty { parts.append("（\(note)）") }
        var detail = ["来源文件": ctx.file, "事件": type]
        for key in ["task_id", "mode", "instant", "turns", "commands"] {
            if let v = code(o[key]) { detail[key] = v }
        }
        return [TimelineEvent(
            id: "ff:\(ctx.sessionID ?? fileName):\(Stable.hash(line))", time: time, layer: .log, actor: .agent,
            agent: agentName, kind: "tool_call", summary: parts.joined(separator: " "), detail: detail,
            risk: refused ? "freefall 拦下了这一步" : Risk.gui(command), confidence: .certain,
            reason: "freefall 自己的运行日志", session: ctx.sessionID, gui: true)]
    }
}

// MARK: - computerMCP: ~/.local/state/computer-mcp/audit.jsonl

public enum ComputerMCPParser {
    public static let agentName = "computerMCP"

    public static func parse(_ line: String, _ ctx: inout ParseContext) -> [TimelineEvent] {
        guard let o = JSON.object(line), let tool = o["tool"] as? String else { return [] }
        let time = Dates.parse(o["ts"]) ?? Date()
        let app = o["app"] as? String
        let decision = (o["decision"] as? String) ?? (o["outcome"] as? String) ?? (o["recording"] as? String) ?? ""
        let menuPath = ToolCalls.str(o["path"])
        let combo = o["combo"] as? String
        var parts = ["电脑操作", tool.replacingOccurrences(of: "computer_", with: "")]
        if let app { parts.append(app) }
        if let menuPath { parts.append(Redactor.safe(menuPath, 80)) }
        if let combo { parts.append("按键 \(combo)") }
        if !decision.isEmpty { parts.append("（\(decision)）") }
        var detail = ["来源文件": ctx.file]
        for key in ["session", "call", "client", "role", "bundleId"] {
            if let v = ToolCalls.str(o[key]) { detail[key] = Redactor.safe(v, 80) }
        }
        if let r = o["reason"] as? String { detail["原因"] = Redactor.safe(r, 160) }
        if let chain = o["kaede"] as? String { detail["日志链"] = chain }
        let refused = ["refused", "denied", "no", "blocked"].contains(decision.lowercased())
        return [TimelineEvent(
            id: "cm:\(o["kaede"] as? String ?? Stable.hash(line))", time: time, layer: .log, actor: .agent,
            agent: agentName, kind: "tool_call", app: app, summary: parts.joined(separator: " · "), detail: detail,
            risk: refused ? "computerMCP 拒绝了这一步" : Risk.gui([tool, menuPath ?? "", combo ?? ""].joined(separator: " ")),
            confidence: .certain, reason: "computerMCP 的审计日志", session: o["session"] as? String, gui: true)]
    }
}
