import AppKit
import SwiftUI
import TapwardCore
import TapwardMac

/// `tapward --snapshot out.png`: draws the main window with demo data into a PNG, in a window
/// placed off screen, so the layout can be checked without opening anything on your screen.
enum Snapshot {
    static func render(to path: String, width: CGFloat = 1280, height: CGFloat = 800) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let model = AppModel(engine: nil)
        model.loadDemo()
        let hosting = NSHostingView(rootView: MainView(model: model).frame(width: width, height: height))
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: width, height: height),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "tapward"
        window.contentView = hosting
        window.orderFrontRegardless()
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        for _ in 0..<8 {
            hosting.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        }
        let view = window.contentView?.superview ?? hosting
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            print("could not render")
            exit(1)
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { exit(1) }
        do {
            try png.write(to: URL(fileURLWithPath: path))
            print("wrote \(path) (\(Int(view.bounds.width))×\(Int(view.bounds.height)) pt)")
            exit(0)
        } catch {
            print("could not write \(path): \(error)")
            exit(1)
        }
    }
}

extension AppModel {
    /// A made-up session with every kind of row, for the snapshot and for trying the window.
    func loadDemo() {
        let t0 = Date().addingTimeInterval(-9 * 60)
        func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }
        var n = 0
        func ev(_ s: Double, _ layer: Layer, _ actor: ActorKind, _ agent: String?, _ kind: String, app: String? = nil,
                _ summary: String, risk: String? = nil, conf: Confidence, reason: String, gui: Bool = false,
                count: Int = 1, detail: [String: String] = [:]) -> TimelineEvent {
            n += 1
            return TimelineEvent(id: "demo-\(n)", time: at(s), layer: layer, actor: actor, agent: agent, kind: kind,
                                 app: app, summary: summary, detail: detail, risk: risk, confidence: conf,
                                 reason: reason, gui: gui, count: count)
        }
        let cc = "Claude Code", gpt = "ChatGPT（含 Skydive）"
        let ccLog = "Claude Code 自己的会话记录写着这一步"
        let project = ["项目": "tapward", "分支": "v1-app"]
        let events = [
            ev(0, .log, .you, cc, "prompt", "对 Claude Code 说：把 README 的安装步骤改成用 Homebrew", conf: .certain, reason: "Claude Code 的会话记录", detail: project),
            ev(6, .log, .agent, cc, "tool_call", "读取文件：~/code/tapward/README.md", conf: .certain, reason: ccLog, detail: project),
            ev(19, .log, .agent, cc, "tool_call", "修改文件：~/code/tapward/README.md", conf: .certain, reason: ccLog, detail: project),
            ev(31, .log, .agent, cc, "tool_call", "运行：swift build -c release", conf: .certain, reason: ccLog, detail: project),
            ev(58, .log, .agent, "Codex", "session", "开始会话：landing-page", conf: .certain, reason: "Codex 的会话记录"),
            ev(64, .log, .agent, "Codex", "tool_call", "运行：npm test -- --watch=false", conf: .certain, reason: "Codex 自己的会话记录写着这一步"),
            ev(90, .log, .agent, cc, "tool_call", app: "Finder", "电脑操作 · left_click · Finder · 打开“下载”文件夹 · (412, 230)", conf: .certain, reason: ccLog, gui: true),
            ev(91, .ui, .agent, cc, "ui_change", app: "Finder", "切换到窗口：窗口 “下载”", conf: .likely, reason: "没有看到键鼠输入，但 Claude Code 的日志在 0.8 秒前记了一次界面操作：电脑操作 · left_click · Finder", gui: true),
            ev(140, .input, .agent, gpt, "click", app: "Mail", "ChatGPT（含 Skydive） 模拟点击 2 次 → Mail", conf: .likely, reason: "发送进程是 ChatGPT：程序模拟的输入，属于 ChatGPT（含 Skydive）", gui: true, count: 2, detail: ["发送进程": "ChatGPT（pid 812）", "来源状态": "hid（硬件）"]),
            ev(141, .input, .agent, gpt, "keys", app: "Mail", "ChatGPT（含 Skydive） 模拟打字（46 次按键）→ Mail", conf: .likely, reason: "发送进程是 ChatGPT：程序模拟的输入，属于 ChatGPT（含 Skydive）", gui: true, count: 46),
            ev(149, .ui, .agent, gpt, "ui_change", app: "Mail", "内容变了：文本区域 ×46", conf: .likely, reason: "40 毫秒前有一次由 ChatGPT（pid 812）模拟的键鼠输入", gui: true, count: 46),
            ev(152, .ui, .agent, gpt, "ui_change", app: "Mail", "选了菜单项：菜单项 “Send”", risk: "可能无法撤回：send", conf: .likely, reason: "120 毫秒前有一次由 ChatGPT（pid 812）模拟的键鼠输入", gui: true, detail: ["通知": "AXMenuItemSelected", "元素": "AXMenuItem"]),
            ev(200, .log, .agent, "freefall", "tool_call", "开始任务", conf: .certain, reason: "freefall 自己的运行日志", gui: true),
            ev(203, .log, .agent, "freefall", "tool_call", "click #12 “新建便笺”", conf: .certain, reason: "freefall 自己的运行日志", gui: true),
            ev(207, .log, .agent, "freefall", "tool_call", "安全规则拦下一步 type [卡号]（private field）", risk: "freefall 拦下了这一步", conf: .certain, reason: "freefall 自己的运行日志", gui: true),
            ev(232, .ui, .unclaimed, nil, "ui_change", app: "备忘录", "内容变了：文本区域 ×6", conf: .unknown, reason: "没有键鼠输入，也没有 agent 认领。可能是 agent 直接用辅助功能操作，也可能是 App 自己在更新", gui: true, count: 6),
            ev(300, .input, .you, nil, "keys", app: "Safari", "你在 Safari 打字（38 次按键）", conf: .likely, reason: "发送进程为 0、来源是硬件状态：真实的键盘鼠标", gui: true, count: 38),
            ev(380, .log, .agent, cc, "tool_call", "运行：git push origin v1-app", risk: "推送代码", conf: .certain, reason: ccLog, detail: project),
        ]
        ingest(events)
        var s = Engine.Status()
        s.inputOn = true
        s.uiOn = true
        s.running = [cc, gpt, "Codex"]
        s.lastLog = [cc: at(380), "Codex": at(64)]
        status = s
        selection = events[11].id
    }
}
