import AppKit
import TapwardCore

/// Ties the agents' logs and the Mac sensors together, decides who did each thing, and keeps
/// the record. Its work runs on one serial queue; callbacks arrive on the main queue.
public final class Engine {
    public struct Options {
        public var readLogs = true
        public var watchInput = true
        public var watchUI = true
        /// How far back to read the agents' logs at start.
        public var historyHours: Double = 24
        public var extraFreefallDirs: [URL] = []
        /// nil: keep no record on disk.
        public var storeDirectory: URL? = Engine.defaultStoreDirectory
        public var home: URL = FileManager.default.homeDirectoryForCurrentUser

        public init() {}
    }

    public struct Status: Equatable, Sendable {
        public var inputOn = false
        public var uiOn = false
        public var running: Set<String> = []
        /// Agent → time of its newest log line.
        public var lastLog: [String: Date] = [:]
        public var storePath: String?
        public var storeError: String?
        public var paused = false

        public init() {}
    }

    public static var defaultStoreDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/tapward/timeline")
    }

    /// The first batch (history from the logs and the record). When nil it goes to onEvents.
    public var onHistory: (([TimelineEvent]) -> Void)?
    public var onEvents: (([TimelineEvent]) -> Void)?
    public var onStatus: ((Status) -> Void)?

    public let options: Options
    private let queue = DispatchQueue(label: "tapward.engine", qos: .utility)
    private let sources: [LogSource]
    private let tailer = FileTailer()
    private var contexts: [String: ParseContext] = [:]
    private var files: [(source: LogSource, url: URL)] = []
    private var lastDiscovery = Date.distantPast
    private let input = InputMonitor()
    private let ui = UIMonitor()
    private let names = ProcessNames()
    private var attributor = Attributor()
    private var store: EventStore?
    private var timer: DispatchSourceTimer?
    private var status = Status()
    private var ticks = 0
    private var inputBuckets: [String: TimelineEvent] = [:]
    private var pendingUI: [String: (change: UIMonitor.Change, first: Date, last: Date, count: Int)] = [:]
    /// Apps an agent has just been working in, and until when to keep watching them.
    private var agentApps: [pid_t: Date] = [:]
    private var selfTest: (posted: Date?, seen: Date?, sender: String?) = (nil, nil, nil)

    public init(options: Options = Options()) {
        self.options = options
        sources = LogSources.standard(home: options.home, extraFreefallDirs: options.extraFreefallDirs)
    }

    /// Call on the main thread.
    public func start() {
        if let dir = options.storeDirectory {
            do {
                store = try EventStore(directory: dir)
                status.storePath = dir.path
            } catch {
                status.storeError = error.localizedDescription
            }
        }
        input.onNewSender = { [names] pid in _ = names.agent(for: pid) }
        if options.watchInput, Permissions.inputMonitoring { status.inputOn = input.start() }
        if options.watchUI, Permissions.accessibility {
            ui.start()
            status.uiOn = true
        }
        queue.async { [self] in
            var history = store?.load(days: 2) ?? []
            if options.readLogs { history += readLogs(initial: true) }
            history.sort { $0.time < $1.time }
            status.running = ProcessScanner.runningAgents()
            deliver(history, first: true)
            publishStatus()
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 0.5, repeating: 0.5)
            t.setEventHandler { [weak self] in self?.step() }
            t.resume()
            timer = t
        }
    }

    public var currentStatus: Status {
        queue.sync { status }
    }

    /// Pausing stops tapward's own sensors. The agents' logs are still read: they are the
    /// agents' records, not tapward's.
    public func setPaused(_ paused: Bool) {
        queue.async { [self] in
            status.paused = paused
            publishStatus()
        }
    }

    /// Posts one tagged, harmless event and checks that the tap sees it (see selfTestResult).
    public func postSelfTest() {
        let now = Date()
        queue.sync { selfTest = (now, nil, nil) }
        InputMonitor.postSelfTestEvent()
    }

    public func selfTestResult() -> (seenAfter: TimeInterval?, sender: String?) {
        queue.sync {
            guard let posted = selfTest.posted, let seen = selfTest.seen else { return (nil, selfTest.sender) }
            return (seen.timeIntervalSince(posted), selfTest.sender)
        }
    }

    // MARK: - The loop

    private func step() {
        ticks += 1
        let now = Date()
        let samples = input.drain()
        let changes = ui.drain()
        var out: [TimelineEvent] = []
        if !status.paused { out += processInput(samples, now: now) }
        if options.readLogs { out += readLogs(initial: false) }
        agentApps = agentApps.filter { $0.value > now }
        ui.watchInBackground(Set(agentApps.sorted { $0.value > $1.value }.prefix(4).map(\.key)))
        if !status.paused { out += processUI(changes, now: now) }
        if ticks % 6 == 0 {
            let running = ProcessScanner.runningAgents()
            if running != status.running {
                status.running = running
                publishStatus()
            }
        }
        out.sort { $0.time < $1.time }
        deliver(out, first: false)
    }

    private func readLogs(initial: Bool) -> [TimelineEvent] {
        let now = Date()
        if initial || now.timeIntervalSince(lastDiscovery) > 10 {
            lastDiscovery = now
            let hours = initial ? options.historyHours : min(options.historyHours, 6)
            let since = now.addingTimeInterval(-hours * 3600)
            var known = Set(files.map { $0.url.path })
            for s in sources {
                for u in s.discover(since) where !known.contains(u.path) {
                    files.append((s, u))
                    known.insert(u.path)
                }
            }
        }
        var out: [TimelineEvent] = []
        var changed = false
        for (source, url) in files {
            let lines = tailer.readNewLines(url)
            guard !lines.isEmpty else { continue }
            var ctx = contexts[url.path] ?? ParseContext(file: url.path)
            for line in lines {
                let events = source.parse(line, &ctx)
                for e in events {
                    // Recent GUI actions from a log are claims the attributor can match to screen changes.
                    if e.actor == .agent, abs(now.timeIntervalSince(e.time)) < 120 {
                        if e.gui {
                            attributor.note(Claim(id: e.id, at: e.time, agent: e.agent ?? source.agent, app: e.app,
                                                  reportsEnd: ctx.openCalls.contains(e.id)))
                        }
                        // A screenshot of an app comes before the first click in it: start watching then.
                        if let app = e.app, let pid = Self.pid(of: app) { watchForAgent(pid, now) }
                    }
                    if e.time > status.lastLog[source.agent] ?? .distantPast {
                        status.lastLog[source.agent] = e.time
                        changed = true
                    }
                }
                out += events
                for call in ctx.finishedCalls { attributor.finish(call.id, at: call.at) }
                ctx.finishedCalls = []
            }
            contexts[url.path] = ctx
        }
        if changed && !initial { publishStatus() }
        return out
    }

    private func processInput(_ samples: [InputMonitor.Sample], now: Date) -> [TimelineEvent] {
        let front = ui.front
        for s in samples {
            let sender = names.info(s.sourcePID)
            let origin = classifyOrigin(sourcePID: s.sourcePID, sourceName: sender.name, stateID: s.stateID)
            var agent: String?
            var via: String?
            if s.userData == InputMonitor.selfTestTag, s.sourcePID == getpid() {
                agent = "tapward 自测"
                if selfTest.seen == nil {
                    selfTest.seen = s.time
                    selfTest.sender = "\(sender.name)（pid \(s.sourcePID)）"
                }
            } else if origin != .hardware {
                if AgentCatalog.userTools.contains(sender.name) {
                    via = sender.name
                } else {
                    agent = names.agent(for: s.sourcePID)
                }
            }
            let kind = InputMonitor.kind(s.type)
            attributor.note(InputSeen(at: s.time, kind: InputSeen.Kind(rawValue: kind) ?? .click, origin: origin,
                                      pid: s.sourcePID, name: sender.name, targetPID: s.targetPID,
                                      agent: agent, viaTool: via))
            if origin != .hardware, via == nil, s.targetPID > 0 { watchForAgent(s.targetPID, now) }

            // Merge a burst into one row: same sender, same app, same kind, same 3 seconds.
            let target = s.targetPID > 0 ? names.info(s.targetPID).name : (front?.name ?? "?")
            let isYou = origin == .hardware || via != nil
            let who = isYou ? "你" : (agent ?? sender.name)
            let key = "\(who)|\(target)|\(kind)|\(Int(s.time.timeIntervalSince1970 / 3))"
            if inputBuckets[key] != nil {
                inputBuckets[key]?.count += 1
                continue
            }
            var detail = ["发送进程": "\(sender.name)（pid \(s.sourcePID)）", "来源状态": Self.stateLabel(s.stateID), "目标 App": target]
            if let via { detail["经由"] = via }
            let reason: String
            if let via {
                reason = "由 \(via) 模拟，它是你自己用的工具"
            } else {
                switch origin {
                case .hardware: reason = "发送进程为 0、来源是硬件状态：真实的键盘鼠标"
                case .synthetic: reason = "发送进程是 \(sender.name)：程序模拟的输入" + (agent.map { "，属于 \($0)" } ?? "")
                case .unknown: reason = "发送进程为 0 但不是硬件状态：来源不明"
                }
            }
            inputBuckets[key] = TimelineEvent(
                id: "in:\(UUID().uuidString)", time: s.time, layer: .input, actor: isYou ? .you : .agent,
                agent: isYou ? nil : who, kind: kind, app: target, summary: "", detail: detail,
                confidence: origin == .unknown ? .unsure : .likely, reason: reason, gui: true)
        }
        var out: [TimelineEvent] = []
        for (key, bucket) in inputBuckets where now.timeIntervalSince(bucket.time) > 3.5 {
            inputBuckets[key] = nil
            var e = bucket
            e.summary = Self.inputSummary(e)
            out.append(e)
            // Your own typing never goes to disk, and neither does tapward's self-test.
            if e.actor != .you, e.agent != "tapward 自测" { persist(e) }
        }
        return out
    }

    private func processUI(_ changes: [UIMonitor.Change], now: Date) -> [TimelineEvent] {
        for c in changes {
            let key = "\(c.app.pid)|\(c.notification)|\(c.role)|\(c.title)"
            if var p = pendingUI[key] {
                p.last = c.time
                p.count += 1
                pendingUI[key] = p
            } else {
                pendingUI[key] = (c, c.time, c.time, 1)
            }
        }
        var out: [TimelineEvent] = []
        // Wait a little before deciding, so the agents' log lines have time to arrive.
        for (key, p) in pendingUI where now.timeIntervalSince(p.last) > 1.2 || now.timeIntervalSince(p.first) > 4 {
            pendingUI[key] = nil
            let c = p.change
            let editsText = c.notification == kAXValueChangedNotification && Self.editableRoles.contains(c.role)
                && !Self.terminals.contains(c.app.bundleID ?? "")
            let a = attributor.attribute(ScreenChange(at: p.first, pid: c.app.pid, app: c.app.name,
                                                      bundleID: c.app.bundleID, editsText: editsText))
            var e = TimelineEvent(
                id: "ui:\(UUID().uuidString)", time: p.first, layer: .ui, actor: a.actor, agent: a.agent,
                kind: "ui_change", app: c.app.name, summary: Self.uiSummary(c, count: p.count),
                detail: ["通知": p.change.notification, "元素": p.change.role.isEmpty ? "?" : p.change.role],
                confidence: a.confidence, reason: a.reason, gui: true, count: p.count)
            if p.change.notification == kAXMenuItemSelectedNotification {
                e.risk = Risk.gui(p.change.title)
            }
            // Edited text nobody accounts for is never put down to the app itself: it is what an
            // agent without a log leaves behind when it types through accessibility.
            if a.actor == .unclaimed, !editsText, !attributor.agentActive(near: p.first) {
                e.kind = "app_update"
                e.reason = "附近没有任何 agent 在活动，也没有键鼠输入：多半是 App 自己在更新"
            }
            out.append(e)
            if e.actor == .agent || (e.actor == .unclaimed && e.kind == "ui_change") { persist(e) }
        }
        return out
    }

    // MARK: - Helpers

    static let editableRoles: Set<String> = ["AXTextArea", "AXTextField", "AXComboBox", "AXSearchField", "AXSecureTextField"]
    /// Their text area is the output of running commands, so it changes by itself.
    static let terminals: Set<String> = ["com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty",
                                         "dev.warp.Warp-Stable", "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm"]

    /// Keeps watching an app for two minutes after an agent last touched it.
    private func watchForAgent(_ pid: pid_t, _ now: Date) {
        guard options.watchUI, pid != getpid() else { return }
        agentApps[pid] = now.addingTimeInterval(120)
    }

    /// The running app a log refers to, by bundle id or name.
    static func pid(of app: String) -> pid_t? {
        NSWorkspace.shared.runningApplications.first {
            $0.bundleIdentifier?.lowercased() == app.lowercased() || $0.localizedName?.lowercased() == app.lowercased()
        }?.processIdentifier
    }

    private func persist(_ e: TimelineEvent) {
        do {
            try store?.append(e)
        } catch {
            if status.storeError == nil {
                status.storeError = error.localizedDescription
                publishStatus()
            }
        }
    }

    private func deliver(_ events: [TimelineEvent], first: Bool) {
        if first, let history = onHistory {
            DispatchQueue.main.async { history(events) }
            return
        }
        guard !events.isEmpty, let cb = onEvents else { return }
        DispatchQueue.main.async { cb(events) }
    }

    private func publishStatus() {
        let s = status
        guard let cb = onStatus else { return }
        DispatchQueue.main.async { cb(s) }
    }

    static func stateLabel(_ id: Int64) -> String {
        switch id {
        case 1: return "hid（硬件）"
        case 0: return "combined（合并会话）"
        default: return "private(\(id))"
        }
    }

    static func inputSummary(_ e: TimelineEvent) -> String {
        let app = e.app ?? "?"
        let n = e.count
        let what: String
        switch e.kind {
        case "keys": what = "打字（\(n) 次按键）"
        case "scroll": what = n > 1 ? "滚动 \(n) 次" : "滚动"
        default: what = n > 1 ? "点击 \(n) 次" : "点击"
        }
        if e.actor == .you { return "你在 \(app) \(what)" }
        return "\(e.agent ?? "程序") 模拟\(what) → \(app)"
    }

    static let noteLabels: [String: String] = [
        kAXValueChangedNotification: "内容变了", kAXFocusedUIElementChangedNotification: "焦点移到",
        kAXFocusedWindowChangedNotification: "切换到窗口", kAXWindowCreatedNotification: "打开新窗口",
        kAXTitleChangedNotification: "标题变成", kAXMenuItemSelectedNotification: "选了菜单项",
        kAXSheetCreatedNotification: "弹出对话框", kAXSelectedChildrenChangedNotification: "选中项变了",
        "AXLoadComplete": "页面加载完成",
    ]
    static let roleLabels: [String: String] = [
        "AXTextField": "文本框", "AXTextArea": "文本区域", "AXButton": "按钮", "AXWindow": "窗口",
        "AXMenuItem": "菜单项", "AXWebArea": "网页", "AXStaticText": "文字", "AXTable": "表格",
        "AXOutline": "列表", "AXList": "列表", "AXRow": "行", "AXCell": "单元格", "AXCheckBox": "勾选框",
        "AXRadioButton": "单选按钮", "AXPopUpButton": "弹出菜单", "AXComboBox": "组合框",
        "AXSecureTextField": "密码框", "AXLink": "链接", "AXTabGroup": "标签页", "AXGroup": "分组",
        "AXScrollArea": "滚动区域", "AXImage": "图片", "AXSearchField": "搜索框", "AXApplication": "App",
        "AXSheet": "对话框", "AXSlider": "滑块", "AXMenuBarItem": "菜单栏", "AXToolbar": "工具栏",
    ]

    static func uiSummary(_ c: UIMonitor.Change, count: Int) -> String {
        let label = noteLabels[c.notification] ?? c.notification
        let role = roleLabels[c.role] ?? (c.role.hasPrefix("AX") ? String(c.role.dropFirst(2)) : c.role)
        var s = "\(label)：\(role)"
        if !c.title.isEmpty { s += " “\(Redactor.safe(c.title, 60))”" }
        if count > 1 { s += " ×\(count)" }
        return s
    }
}
