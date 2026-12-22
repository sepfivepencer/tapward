import Foundation

/// Turns one tool call from an agent's log into a readable, scrubbed timeline row.
public enum ToolCalls {
    public struct Described {
        public var summary: String
        public var app: String?
        public var gui: Bool
        public var risk: String?
        public var detail: [String: String]
    }

    /// "mcp__Claude_Browser__computer" → ("Claude_Browser", "computer")
    public static func split(_ name: String) -> (server: String?, tool: String) {
        guard name.hasPrefix("mcp__") else { return (nil, name) }
        let rest = name.dropFirst(5)
        guard let r = rest.range(of: "__") else { return (nil, String(rest)) }
        var server = String(rest[..<r.lowerBound])
        let tool = String(rest[r.upperBound...])
        // Connector ids are UUIDs: keep the first block.
        if server.count >= 32, server.contains("-") {
            server = String(server.prefix(8))
        }
        return (server, tool)
    }

    /// Desktop computer use (clicks and typing in Mac apps).
    public static func isComputerUse(_ name: String) -> Bool {
        let n = name.lowercased()
        return n.contains("computer-use") || n.contains("computer_use") || n.contains("computeruse")
    }

    /// Browser automation that clicks or types.
    static func isBrowserAction(_ name: String) -> Bool {
        let n = name.lowercased()
        let browser = n.contains("browser") || n.contains("chrome") || n.contains("playwright")
        let acts = ["computer", "click", "type", "batch", "form", "press", "fill", "drag", "key"].contains { n.contains($0) }
        return browser && acts
    }

    /// Parameters that carry text to type or send, in tools tapward has no special case for.
    static let textKeys: Set<String> = ["text", "value", "password", "passcode", "secret", "content", "body",
                                        "message", "characters", "chars", "input_text"]

    /// Screenshots, window lists and the like: they read the screen and change nothing, so they
    /// can't be the cause of a change.
    static func onlyLooks(_ action: String) -> Bool {
        let a = action.lowercased()
        return ["screenshot", "zoom", "wait", "list_", "find", "cursor_position", "read_", "request_", "release"]
            .contains { a.contains($0) }
    }

    static func str(_ v: Any?) -> String? {
        switch v {
        case let s as String: return s
        case let n as NSNumber: return n.stringValue
        case let a as [Any]:
            let parts = a.compactMap { str($0) }
            return parts.isEmpty ? nil : parts.joined(separator: " ")
        default: return nil
        }
    }

    public static func describe(tool name: String, input: [String: Any]) -> Described {
        let (server, tool) = split(name)
        let lower = tool.lowercased()
        var d = Described(summary: "", app: nil, gui: false, risk: nil,
                          detail: ["工具": server.map { "\($0) · \(tool)" } ?? tool])

        if isComputerUse(name) || isBrowserAction(name) {
            describeGUI(&d, tool: tool, input: input, browser: !isComputerUse(name))
            d.gui = !onlyLooks(str(input["action"]) ?? tool)
            return d
        }
        switch lower {
        case "bash", "exec", "exec_command", "shell", "local_shell", "run_command", "terminal":
            let cmd = str(input["command"]) ?? str(input["cmd"]) ?? str(input["input"]) ?? ""
            d.summary = "运行：" + Redactor.safe(cmd, 160)
            d.risk = Risk.command(cmd)
            if let w = str(input["workdir"]) ?? str(input["cwd"]) {
                d.detail["目录"] = Redactor.safe(w, 200)
            }
        case "write", "edit", "multiedit", "notebookedit", "apply_patch", "str_replace_based_edit_tool", "create_file":
            let p = str(input["file_path"]) ?? str(input["path"]) ?? str(input["notebook_path"])
                ?? patchTarget(str(input["input"]) ?? str(input["patch"]) ?? "")
            let verb = (lower == "write" || lower == "create_file") ? "写入文件：" : "修改文件："
            d.summary = verb + Redactor.safe(p, 200)
            d.risk = Risk.path(p)
        case "read", "view", "cat":
            let p = str(input["file_path"]) ?? str(input["path"]) ?? ""
            d.summary = "读取文件：" + Redactor.safe(p, 200)
            d.risk = Risk.path(p)
        case "websearch", "web_search":
            d.summary = "搜索网页：" + Redactor.safe(str(input["query"]) ?? "", 140)
        case "webfetch", "web_fetch", "fetch":
            d.summary = "打开网页：" + Redactor.safe(str(input["url"]) ?? "", 160)
        default:
            let firstValues = input.keys.sorted().compactMap { k -> String? in
                guard let v = str(input[k]), !v.isEmpty else { return nil }
                return "\(k)=\(textKeys.contains(k.lowercased()) ? Redactor.fingerprint(v) : v)"
            }.prefix(2)
            let head = (server.map { "\($0) · " } ?? "") + tool
            d.summary = firstValues.isEmpty ? head : head + "：" + Redactor.safe(firstValues.joined(separator: "  "), 140)
        }
        return d
    }

    /// The file an apply_patch call touches.
    static func patchTarget(_ patch: String) -> String {
        for line in patch.split(separator: "\n").prefix(20) {
            for p in ["*** Update File: ", "*** Add File: ", "*** Delete File: ", "+++ b/", "+++ "] where line.hasPrefix(p) {
                return String(line.dropFirst(p.count))
            }
        }
        return ""
    }

    static func describeGUI(_ d: inout Described, tool: String, input: [String: Any], browser: Bool) {
        var parts = [browser ? "浏览器操作" : "电脑操作"]
        let action = str(input["action"]) ?? tool
        parts.append(action)
        if !browser, let app = str(input["app"]) ?? str(input["application"]) ?? str(input["app_name"])
            ?? str(input["bundle_id"]) ?? str(input["bundleId"]) {
            parts.append(app)
            d.app = app
        }
        let label = str(input["action_summary"]) ?? str(input["element"]) ?? str(input["description"])
        if let label {
            parts.append(Redactor.safe(label, 80))
        }
        if let c = input["coordinate"] as? [Any], c.count == 2, let x = str(c[0]), let y = str(c[1]) {
            parts.append("(\(x), \(y))")
        }
        if let url = str(input["url"]) {
            parts.append(Redactor.safe(url, 100))
        }
        let isKey = action.lowercased().contains("key") && KeyCombo.isShortcut(str(input["text"]) ?? "")
        if let text = str(input["text"]), !text.isEmpty {
            // What an agent types can be a password: keep only a fingerprint.
            parts.append(isKey ? "按键 \(Redactor.safe(text, 40))" : "输入 \(Redactor.fingerprint(text))")
        }
        var riskText = [label, isKey ? str(input["text"]) : nil].compactMap { $0 }.joined(separator: " ")
        if let actions = input["actions"] as? [[String: Any]] {
            parts.append("批量 \(actions.count) 步")
            for a in actions {
                if let i = a["input"] as? [String: Any], let s = str(i["action_summary"]) {
                    riskText += " " + s
                }
            }
        }
        d.summary = parts.joined(separator: " · ")
        d.risk = Risk.gui(riskText)
    }
}
