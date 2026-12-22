import Foundation
import Testing
@testable import TapwardCore

// Swift Testing ships with the Command Line Tools, so `swift test` works without Xcode.

struct RedactorTests {
    @Test func secretsAreReplaced() {
        let s = Redactor.scrub("curl -H 'Authorization: Bearer abcdefghijklmnop1234' https://u:pw@host/x?api_key=sk-abcdefghijklmnopqrstu")
        #expect(!s.contains("abcdefghijklmnop1234"))
        #expect(!s.contains("pw@"))
        #expect(!s.contains("sk-abcdefghijklmnopqrstu"))
        #expect(Redactor.scrub("ghp_abcdefghijklmnopqrstuvwxyz0123").contains("[GitHub 令牌]"))
        #expect(Redactor.scrub("export PASSWORD=hunter2").contains("[已隐藏]"))
    }

    @Test func onlyLuhnValidNumbersAreCards() {
        #expect(Redactor.scrub("card 4111 1111 1111 1111 ok").contains("[卡号]"))
        // A millisecond timestamp is not a card number.
        #expect(Redactor.scrub("at 1734567890123").contains("1734567890123"))
    }

    @Test func fingerprintHidesTheText() {
        let a = Redactor.fingerprint("hunter2")
        #expect(!a.contains("hunter2"))
        #expect(a == Redactor.fingerprint("hunter2"))
        #expect(a != Redactor.fingerprint("hunter3"))
        #expect(a.hasPrefix("7 字"))
    }

    @Test func clipMakesOneShortLine() {
        #expect(Redactor.clip("a\nb") == "a ⏎ b")
        #expect(Redactor.clip(String(repeating: "x", count: 50), 10).count == 10)
    }
}

struct RiskTests {
    @Test func guiWords() {
        #expect(Risk.gui("Send") != nil)
        #expect(Risk.gui("Sends the drafted reply to Pat") != nil)
        #expect(Risk.gui("点击发送") != nil)
        #expect(Risk.gui("Opens the Filters menu") == nil)
        #expect(Risk.gui("") == nil)
    }

    @Test func commandsAndCredentialFiles() {
        #expect(Risk.command("git push --force origin main") == "强制推送")
        #expect(Risk.command("git push origin main") == "推送代码")
        #expect(Risk.command("ls -la") == nil)
        #expect(Risk.command("cat ~/.ssh/id_ed25519") != nil)
        #expect(Risk.path("/Users/me/.aws/credentials") != nil)
    }
}

struct ToolCallTests {
    @Test func splitsMCPNames() {
        #expect(ToolCalls.split("mcp__Claude_Browser__computer").server == "Claude_Browser")
        #expect(ToolCalls.split("mcp__Claude_Browser__computer").tool == "computer")
        #expect(ToolCalls.split("Bash").server == nil)
        #expect(ToolCalls.split("mcp__1a59c906-04da-521d-bda7-7f71b9f9e01c__batch").server == "1a59c906")
    }

    @Test func computerUseKeepsOnlyAFingerprintOfTypedText() {
        let d = ToolCalls.describe(tool: "mcp__computer-use__app_type",
                                   input: ["app": "Mail", "text": "my secret reply", "action_summary": "Types the reply"])
        #expect(d.gui)
        #expect(d.app == "Mail")
        #expect(!d.summary.contains("my secret reply"))
        #expect(d.summary.contains("Types the reply"))
    }

    @Test func browserSendIsRisky() {
        let d = ToolCalls.describe(tool: "mcp__Claude_Browser__computer",
                                   input: ["action": "left_click", "action_summary": "Sends the drafted reply"])
        #expect(d.gui)
        #expect(d.app == nil)
        #expect(d.risk != nil)
    }

    @Test func shellAndFiles() {
        let bash = ToolCalls.describe(tool: "Bash", input: ["command": "rm -rf build"])
        #expect(bash.summary == "运行：rm -rf build")
        #expect(bash.risk == "强制删除文件")
        #expect(!bash.gui)
        let patch = ToolCalls.describe(tool: "apply_patch", input: ["input": "*** Begin Patch\n*** Update File: src/a.swift\n"])
        #expect(patch.summary == "修改文件：src/a.swift")
    }
}

struct ParserTests {
    @Test func claudeCodePromptsAndToolCalls() {
        var ctx = ParseContext(file: "/x/s.jsonl")
        let prompt = #"{"type":"user","uuid":"u1","sessionId":"S1","cwd":"/Users/me/proj","timestamp":"2026-12-21T01:02:03.456Z","message":{"role":"user","content":"fix the build"}}"#
        let call = #"{"type":"assistant","uuid":"u2","sessionId":"S1","timestamp":"2026-12-21T01:02:05.000Z","message":{"role":"assistant","content":[{"type":"thinking","thinking":""},{"type":"tool_use","id":"toolu_1","name":"Bash","input":{"command":"swift build"}}]}}"#
        let result = #"{"type":"user","uuid":"u3","timestamp":"2026-12-21T01:02:06.000Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_1","content":"ok"}]}}"#
        let meta = #"{"type":"user","uuid":"u4","isMeta":true,"message":{"role":"user","content":"<command-name>x</command-name>"}}"#
        let p = ClaudeCodeParser.parse(prompt, &ctx)
        #expect(p.count == 1)
        #expect(p[0].actor == .you)
        #expect(p[0].summary.contains("fix the build"))
        #expect(p[0].detail["项目"] == "proj")
        #expect(ctx.sessionID == "S1")
        let c = ClaudeCodeParser.parse(call, &ctx)
        #expect(c.count == 1)
        #expect(c[0].id == "cc:toolu_1")
        #expect(c[0].summary == "运行：swift build")
        #expect(c[0].confidence == .certain)
        #expect(ClaudeCodeParser.parse(result, &ctx).isEmpty)
        #expect(ClaudeCodeParser.parse(meta, &ctx).isEmpty)
        #expect(ClaudeCodeParser.parse(#"{"type":"attachment"}"#, &ctx).isEmpty)
    }

    @Test func codexSessionsCallsAndPrompts() {
        var ctx = ParseContext(file: "/x/rollout.jsonl")
        let meta = #"{"timestamp":"2026-12-21T00:24:25.100Z","type":"session_meta","payload":{"id":"T1","cwd":"/Users/me/site","cli_version":"1.2.3"}}"#
        let exec = #"{"timestamp":"2026-12-21T00:25:00.000Z","ordinal":5,"type":"response_item","payload":{"type":"custom_tool_call","call_id":"c1","name":"exec","input":"npm test"}}"#
        let fn = #"{"timestamp":"2026-12-21T00:25:10.000Z","type":"response_item","payload":{"type":"function_call","call_id":"c2","name":"shell","arguments":"{\"command\":[\"git\",\"push\"]}"}}"#
        let user = #"{"timestamp":"2026-12-21T00:24:30.000Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"add a footer"}]}}"#
        let env = #"{"timestamp":"2026-12-21T00:24:29.000Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"<environment_context>x</environment_context>"}]}}"#
        let m = CodexParser.parse(meta, &ctx)
        #expect(m.first?.kind == "session")
        #expect(ctx.cwd == "/Users/me/site")
        #expect(CodexParser.parse(exec, &ctx).first?.summary == "运行：npm test")
        let f = CodexParser.parse(fn, &ctx)
        #expect(f.first?.summary == "运行：git push")
        #expect(f.first?.risk == "推送代码")
        #expect(CodexParser.parse(user, &ctx).first?.actor == .you)
        #expect(CodexParser.parse(env, &ctx).isEmpty)
    }

    @Test func freefallRunLog() {
        var ctx = ParseContext(file: "/runs/20261221-091500-abc123.jsonl")
        let start = CodexParserTestsHelper.date("2026-12-21 09:15:00")
        let a = FreefallParser.parse(#"{"t":1.5,"type":"task_start","task_id":"t1","mode":"live"}"#, &ctx)
        #expect(a.first?.summary == "开始任务")
        #expect(a.first?.time == start.addingTimeInterval(1.5))
        let b = FreefallParser.parse(#"{"t":3.0,"type":"private_refused","line":"type 4111 1111 1111 1111"}"#, &ctx)
        #expect(b.first?.risk == "freefall 拦下了这一步")
        #expect(!(b.first?.summary.contains("4111") ?? true))
        #expect(FreefallParser.parse(#"{"t":3.1,"type":"timing","ms":12}"#, &ctx).isEmpty)
    }

    @Test func computerMCPAudit() {
        var ctx = ParseContext(file: "/x/audit.jsonl")
        let line = #"{"ts":"2026-12-21T01:00:00.000Z","session":"ab12","tool":"computer_click","app":"Mail","decision":"refused","kaede":"0123456789abcdef"}"#
        let e = ComputerMCPParser.parse(line, &ctx)
        #expect(e.first?.app == "Mail")
        #expect(e.first?.risk == "computerMCP 拒绝了这一步")
        #expect(e.first?.id == "cm:0123456789abcdef")
    }
}

enum CodexParserTestsHelper {
    static func date(_ s: String) -> Date {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.date(from: s)!
    }
}

/// No text an agent types may reach the timeline or the record.
struct TypedTextTests {
    /// Every string a row carries.
    func everything(_ e: TimelineEvent) -> String {
        ([e.id, e.agent, e.kind, e.app, e.summary, e.risk, e.reason, e.session].compactMap { $0 }
            + e.detail.flatMap { [$0.key, $0.value] }).joined(separator: "\n")
    }

    @Test(arguments: [
        #"type "hunter2 send""#, #"type #5 "hunter2 send""#, "type hunter2 send", #"TYPE "hunter2 send"#,
        #"say "hunter2 send""#, #"note "hunter2 send""#, #"done "typed hunter2""#, #"task add "hunter2""#,
        "hunter2", #"typ "hunter2""#, #"type("hunter2")"#, "press hunter2", "press h u n t e r 2 hunter2",
        "click 10 20 hunter2", #"open "mailto:a@b.co?body=hunter2""#, #"open "https://x.test/hunter2?q=hunter2""#,
    ])
    func freefallCommandsNeverShowTheText(_ command: String) throws {
        for (type, key) in [("rejected", "raw"), ("private_refused", "line"), ("refocus", "line"), ("after_done", "raw")] {
            let record: [String: Any] = ["t": 1, "type": type, key: command, "reason": "unknown text hunter2",
                                         "summary": "I typed hunter2", "status": "typed hunter2"]
            let line = String(decoding: try JSONSerialization.data(withJSONObject: record), as: UTF8.self)
            var ctx = ParseContext(file: "/runs/20261221-091500-abc123.jsonl")
            let e = try #require(FreefallParser.parse(line, &ctx).first)
            #expect(!everything(e).lowercased().contains("hunter"))
        }
    }

    @Test func freefallCommandsKeepTheirShape() {
        #expect(FreefallCommand.safe("click 10 20 right x2") == "click 10 20 right x2")
        #expect(FreefallCommand.safe("press cmd+shift+t") == "press cmd+shift+t")
        #expect(FreefallCommand.safe("press #12") == "press #12")
        #expect(FreefallCommand.safe("hold mouse left") == "hold mouse left")
        #expect(FreefallCommand.safe(#"open "Safari""#) == "open Safari")
        #expect(FreefallCommand.safe(#"open "https://example.com/a?b=c""#) == "open https://example.com")
        #expect(FreefallCommand.safe(#"type #5 "hello""#).hasPrefix("type #5 · 5 字 #"))
        #expect(FreefallCommand.safe("press 5").hasPrefix("press · 1 字"))
        #expect(FreefallCommand.safe("type 1234").hasPrefix("type · 4 字"))
    }

    @Test func freefallKeepsShortReasonCodes() {
        var ctx = ParseContext(file: "/runs/20261221-091500-abc123.jsonl")
        let e = FreefallParser.parse(#"{"t":1,"type":"refocus","line":"click 1 2","result":"not_in_front"}"#, &ctx)
        #expect(e.first?.summary == "切换窗口 click 1 2 （not_in_front）")
    }

    @Test func shortcutsAreNotTyping() {
        for s in ["cmd+s", "return", "ctrl+alt+t", "Escape", "down down return", "f5"] { #expect(KeyCombo.isShortcut(s)) }
        for s in ["a", "shift+a", "hunter2", "h i", "", "cmd+hunter2", "p a s s"] { #expect(!KeyCombo.isShortcut(s)) }
    }

    @Test func otherToolsKeepOnlyAFingerprint() {
        let calls: [(String, [String: Any])] = [
            ("mcp__computer-use__app_key", ["text": "hunter2"]),
            ("mcp__computer-use__keyboard_type", ["text": "hunter2"]),
            ("mcp__playwright__browser_type", ["text": "hunter2"]),
            ("mcp__Claude_Code_iOS_Simulator__control", ["action": "text", "text": "hunter2"]),
            ("send_message", ["body": "hunter2"]),
        ]
        for (tool, input) in calls {
            let d = ToolCalls.describe(tool: tool, input: input)
            #expect(!(d.summary + d.detail.values.joined()).contains("hunter2"), "\(tool)")
        }
        #expect(ToolCalls.describe(tool: "mcp__computer-use__app_key", input: ["text": "cmd+s"]).summary.contains("按键 cmd+s"))
    }
}

struct AttributionTests {
    let t = Date(timeIntervalSince1970: 1_000_000)

    @Test func origins() {
        #expect(classifyOrigin(sourcePID: 0, sourceName: "(pid 0)", stateID: 1) == .hardware)
        #expect(classifyOrigin(sourcePID: 0, sourceName: "(pid 0)", stateID: 5) == .unknown)
        #expect(classifyOrigin(sourcePID: 300, sourceName: "WindowServer", stateID: 1) == .hardware)
        #expect(classifyOrigin(sourcePID: 512, sourceName: "ChatGPT", stateID: 1) == .synthetic)
    }

    @Test func syntheticInputMeansTheAgent() {
        var a = Attributor()
        a.note(InputSeen(at: t.addingTimeInterval(-0.1), origin: .synthetic, pid: 812, name: "ChatGPT", agent: "ChatGPT（含 Skydive）"))
        let r = a.attribute(at: t, app: "Mail")
        #expect(r.actor == .agent)
        #expect(r.agent == "ChatGPT（含 Skydive）")
        #expect(r.confidence == .likely)
    }

    @Test func hardwareInputMeansYou() {
        var a = Attributor()
        a.note(InputSeen(at: t.addingTimeInterval(-0.2), origin: .hardware, pid: 0, name: "(pid 0)"))
        #expect(a.attribute(at: t, app: "Mail").actor == .you)
    }

    @Test func aClaimWithoutInputMeansThatAgent() {
        // Agents that act through accessibility leave no input events: only their log says so.
        var a = Attributor()
        a.note(Claim(at: t.addingTimeInterval(-1), agent: "Claude Code", app: "Finder"))
        let r = a.attribute(at: t, app: "Finder")
        #expect(r.actor == .agent)
        #expect(r.agent == "Claude Code")
        #expect(a.attribute(at: t, app: "Mail").actor == .unclaimed)  // a claim about another app doesn't count
    }

    @Test func inputAfterTheChangeDoesNotCount() {
        var a = Attributor()
        a.note(InputSeen(at: t.addingTimeInterval(0.3), origin: .hardware, pid: 0, name: "(pid 0)"))
        #expect(a.attribute(at: t, app: nil).actor == .unclaimed)
    }

    @Test func userToolsCountAsYou() {
        var a = Attributor()
        a.note(InputSeen(at: t.addingTimeInterval(-0.1), origin: .synthetic, pid: 90, name: "TextExpander", viaTool: "TextExpander"))
        #expect(a.attribute(at: t, app: nil).actor == .you)
        #expect(!a.agentActive(near: t))
    }
}

struct StoreTests {
    func event(_ i: Int) -> TimelineEvent {
        TimelineEvent(id: "e\(i)", time: Date(timeIntervalSince1970: 1_000_000 + Double(i)), layer: .ui, actor: .agent,
                      agent: "Codex", kind: "ui_change", app: "Mail", summary: "row \(i)", confidence: .likely)
    }

    func tempDir() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("tapward-test-\(UUID().uuidString)")
    }

    @Test func chainHoldsAndCatchesEdits() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try EventStore(directory: dir)
        let now = Date()
        for i in 0..<3 { try store.append(event(i), now: now) }
        let file = dir.appendingPathComponent(EventStore.fileName(for: now))
        #expect(EventStore.verify(file).intact)
        #expect(EventStore.verify(file).lines == 3)
        #expect(store.load(days: 1, now: now).map(\.id) == ["e0", "e1", "e2"])

        // A second store on the same file continues the chain.
        let again = try EventStore(directory: dir)
        try again.append(event(3), now: now)
        #expect(EventStore.verify(file).intact)

        // Change one word in line 2: the chain breaks there.
        var text = try String(contentsOf: file, encoding: .utf8)
        text = text.replacingOccurrences(of: "row 1", with: "row X")
        try text.write(to: file, atomically: true, encoding: .utf8)
        #expect(EventStore.verify(file).firstBrokenLine == 2)
    }

    /// Writes n events and returns the file, for the tests that damage it afterwards.
    func written(_ n: Int, in dir: URL, now: Date) throws -> URL {
        let store = try EventStore(directory: dir)
        for i in 0..<n { try store.append(event(i), now: now) }
        return dir.appendingPathComponent(EventStore.fileName(for: now))
    }

    func keepLines(_ n: Int, of file: URL) throws {
        let kept = EventStore.lines(of: file).prefix(n).map { $0 + "\n" }.joined()
        try kept.write(to: file, atomically: true, encoding: .utf8)
    }

    @Test func linesCutFromTheEndAreNoticed() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let now = Date()
        let file = try written(5, in: dir, now: now)
        try keepLines(3, of: file)
        let v = EventStore.verify(file)
        #expect(v.firstBrokenLine == nil)  // what is left is a valid chain...
        #expect(v.missingLines == 2)       // ...so only the anchor shows the cut
        #expect(!v.intact)

        // Writing more must not hide the gap.
        try EventStore(directory: dir).append(event(9), now: now)
        #expect(EventStore.verify(file).firstBrokenLine == 4)
    }

    @Test func aDeletedDayIsNoticed() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let now = Date()
        let file = try written(2, in: dir, now: now)
        try FileManager.default.removeItem(at: file)
        #expect(EventStore.verify(file).missingLines == 2)
        try EventStore(directory: dir).append(event(9), now: now)
        #expect(EventStore.verify(file).firstBrokenLine == 1)
    }

    @Test func anAnchorOneLineBehindIsFine() throws {
        // A crash between writing the line and the anchor.
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let now = Date()
        let file = try written(2, in: dir, now: now)
        let anchor = EventStore.anchorURL(for: file)
        let old = try Data(contentsOf: anchor)
        try EventStore(directory: dir).append(event(2), now: now)
        try old.write(to: anchor)
        #expect(EventStore.verify(file).intact)
        try EventStore(directory: dir).append(event(3), now: now)
        #expect(EventStore.verify(file).intact)
    }

    @Test func aMissingAnchorIsReported() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try written(2, in: dir, now: Date())
        try FileManager.default.removeItem(at: EventStore.anchorURL(for: file))
        #expect(!EventStore.verify(file).hasAnchor)
        #expect(!EventStore.verify(file).intact)
    }

    @Test func filesAreOwnerOnly() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try EventStore(directory: dir)
        try store.append(event(0))
        let file = dir.appendingPathComponent(EventStore.fileName(for: Date()))
        for f in [file, EventStore.anchorURL(for: file)] {
            let mode = (try FileManager.default.attributesOfItem(atPath: f.path)[.posixPermissions] as? NSNumber)?.intValue
            #expect(mode == 0o600)
        }
    }
}

struct TailerTests {
    @Test func readsOnlyFinishedNewLines() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("tail-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        try "one\ntw".write(to: file, atomically: true, encoding: .utf8)
        let t = FileTailer()
        #expect(t.readNewLines(file) == ["one"])
        let h = try FileHandle(forWritingTo: file)
        try h.seekToEnd()
        try h.write(contentsOf: Data("o\nthree\n".utf8))
        try h.close()
        #expect(t.readNewLines(file) == ["two", "three"])
        #expect(t.readNewLines(file).isEmpty)
        try "new\n".write(to: file, atomically: true, encoding: .utf8)  // replaced by a shorter file
        #expect(t.readNewLines(file) == ["new"])
    }
}
