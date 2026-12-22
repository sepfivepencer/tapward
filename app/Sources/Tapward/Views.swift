import AppKit
import SwiftUI
import TapwardCore
import TapwardMac

struct MainView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        NavigationSplitView {
            SidebarView(model: model)
                .navigationSplitViewColumnWidth(min: 210, ideal: 240)
        } content: {
            EventListView(model: model)
                .navigationSplitViewColumnWidth(min: 480, ideal: 660)
        } detail: {
            if let e = model.selectedEvent {
                DetailView(event: e)
            } else {
                ContentUnavailableView("选一行看详情", systemImage: "sidebar.right",
                                       description: Text("每一行是一个动作：谁做的、在哪个 App、做了什么，以及 tapward 是怎么判断的。"))
            }
        }
    }
}

// MARK: - Sidebar

struct SidebarView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        List(selection: $model.filter) {
            Section("总览") {
                row("全部", "list.bullet.rectangle", model.count(.all)).tag(SidebarItem.all)
                row("高风险", "exclamationmark.triangle.fill", model.count(.risky), tint: .red).tag(SidebarItem.risky)
                row("无人认领", "questionmark.circle", model.count(.unclaimed), tint: .orange).tag(SidebarItem.unclaimed)
                row("你", "person.crop.circle", model.count(.you), tint: .secondary).tag(SidebarItem.you)
            }
            Section("Agent") {
                ForEach(model.agentRows) { a in
                    HStack(spacing: 8) {
                        Circle()
                            .fill(a.active ? Color.green : (a.running ? Color.secondary : Color.secondary.opacity(0.25)))
                            .frame(width: 8, height: 8)
                            .help(a.active ? "最近两分钟有动作" : (a.running ? "在运行，最近没有动作" : "没在运行"))
                        Text(a.name).lineLimit(1)
                        Spacer()
                        Text("\(a.count)").foregroundStyle(.secondary).monospacedDigit()
                    }
                    .tag(SidebarItem.agent(a.name))
                }
            }
            Section("记录") {
                statusRow("agent 日志层", on: true)
                statusRow("键鼠层", on: model.status.inputOn && !model.status.paused)
                statusRow("界面层", on: model.status.uiOn && !model.status.paused)
                if let err = model.status.storeError {
                    Label(err, systemImage: "exclamationmark.octagon").foregroundStyle(.red).font(.caption)
                }
            }
        }
        .listStyle(.sidebar)
    }

    func row(_ title: String, _ icon: String, _ n: Int, tint: Color = .accentColor) -> some View {
        HStack {
            Label(title, systemImage: icon).foregroundStyle(.primary)
                .labelStyle(TintedIcon(tint: tint))
            Spacer()
            Text("\(n)").foregroundStyle(.secondary).monospacedDigit()
        }
    }

    func statusRow(_ title: String, on: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: on ? "checkmark.circle.fill" : "minus.circle")
                .foregroundStyle(on ? Color.green : Color.secondary)
            Text(title).foregroundStyle(on ? .primary : .secondary)
        }
        .font(.callout)
    }
}

struct TintedIcon: LabelStyle {
    let tint: Color
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.foregroundStyle(tint).frame(width: 18)
            configuration.title
        }
    }
}

// MARK: - Timeline

struct EventListView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let rows = model.visible
        VStack(spacing: 0) {
            if !model.status.inputOn || !model.status.uiOn {
                PermissionBanner(model: model)
            }
            if rows.isEmpty {
                ContentUnavailableView("这里还没有动作", systemImage: "eye",
                                       description: Text("agent 一动，这里就会出现一行。"))
            } else {
                List(rows, selection: $model.selection) { e in
                    EventRow(event: e)
                }
                .listStyle(.inset)
            }
        }
        .navigationTitle(model.title)
        .navigationSubtitle("\(rows.count) 条")
        .searchable(text: $model.search, placement: .toolbar, prompt: "搜索动作、App、agent")
        .toolbar {
            ToolbarItemGroup {
                Toggle(isOn: $model.riskyOnly) {
                    Label("只看高风险", systemImage: "exclamationmark.triangle")
                }
                .help("只看可能无法撤回的动作")
                Toggle(isOn: $model.showMine) {
                    Label("显示我的操作", systemImage: "person")
                }
                .help("在「全部」里也显示你自己的键鼠和界面操作")
                Button {
                    model.togglePause()
                } label: {
                    Label(model.status.paused ? "继续记录" : "暂停记录",
                          systemImage: model.status.paused ? "play.fill" : "pause.fill")
                }
                .help("暂停 tapward 自己的键鼠和界面监听；agent 的日志照常读取")
            }
        }
    }
}

struct EventRow: View {
    let event: TimelineEvent

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(Fmt.time(event.time))
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 64, alignment: .leading)
            ActorBadge(event: event)
                .frame(width: 128, alignment: .leading)
            Image(systemName: Fmt.icon(event))
                .foregroundStyle(.secondary)
                .frame(width: 16)
                .help(Fmt.layerName(event.layer))
            VStack(alignment: .leading, spacing: 2) {
                Text(event.summary).lineLimit(2)
                HStack(spacing: 6) {
                    if let app = event.app { Text(app) }
                    Text(Fmt.layerName(event.layer))
                    Text(Fmt.confidence(event.confidence))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if let risk = event.risk {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .help(risk)
            }
        }
        .padding(.vertical, 3)
    }
}

struct ActorBadge: View {
    let event: TimelineEvent

    var body: some View {
        Text(event.actorLabel)
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .foregroundStyle(color)
            .background(color.opacity(0.14), in: Capsule())
    }

    var color: Color {
        switch event.actor {
        case .you: return .gray
        case .unclaimed: return .orange
        case .agent: return Palette.color(for: event.agent ?? "")
        }
    }
}

// MARK: - Detail

struct DetailView: View {
    let event: TimelineEvent

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    ActorBadge(event: event)
                    Image(systemName: Fmt.icon(event)).foregroundStyle(.secondary)
                    Text(Fmt.layerName(event.layer)).foregroundStyle(.secondary)
                }
                Text(event.summary)
                    .font(.title3)
                    .textSelection(.enabled)
                if let risk = event.risk {
                    Label(risk, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                }
                Divider()
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                    field("时间", Fmt.full(event.time))
                    field("谁", event.actor == .you && event.agent != nil ? "你（对 \(event.agent!)）" : event.actorLabel)
                    field("把握", Fmt.confidence(event.confidence))
                    if let reason = event.reason { field("怎么判断的", reason) }
                    if let app = event.app { field("App", app) }
                    if let session = event.session { field("会话", session) }
                    if event.count > 1 { field("合并了", "\(event.count) 次") }
                    ForEach(event.detail.keys.sorted(), id: \.self) { key in
                        field(key, event.detail[key] ?? "")
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    func field(_ key: String, _ value: String) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(key)
                .foregroundStyle(.secondary)
                .gridColumnAlignment(.trailing)
            Text(value)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Permissions banner

struct PermissionBanner: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let s = model.status
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "lock.shield")
                .font(.title2)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 6) {
                Text(!s.inputOn && !s.uiOn ? "现在只看得到 agent 自己的日志" : (s.inputOn ? "界面层没打开" : "键鼠层没打开"))
                    .font(.headline)
                Text("要看到 agent 在键鼠层和界面层做了什么，请在「系统设置 → 隐私与安全性」里给 tapward 打开「输入监控」和「辅助功能」，然后重新打开 tapward。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    if !s.inputOn {
                        Button("打开输入监控设置") {
                            Permissions.requestInputMonitoring()
                            Permissions.openSettings("Privacy_ListenEvent")
                        }
                    }
                    if !s.uiOn {
                        Button("打开辅助功能设置") {
                            Permissions.requestAccessibility()
                            Permissions.openSettings("Privacy_Accessibility")
                        }
                    }
                }
            }
            Spacer()
        }
        .padding(12)
        .background(Color.orange.opacity(0.08))
        .overlay(alignment: .bottom) { Divider() }
    }
}

// MARK: - Menu bar

struct MenuBarView: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let hour = model.lastHour
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: model.status.paused ? "pause.circle.fill" : "record.circle")
                    .foregroundStyle(model.status.paused ? Color.secondary : Color.red)
                Text(model.status.paused ? "已暂停记录" : "正在记录").font(.headline)
                Spacer()
            }
            Text("过去一小时").font(.caption).foregroundStyle(.secondary)
            if hour.agents.isEmpty {
                Text("没有 agent 动作").foregroundStyle(.secondary)
            }
            ForEach(hour.agents, id: \.name) { a in
                HStack {
                    Circle().fill(Palette.color(for: a.name)).frame(width: 7, height: 7)
                    Text(a.name)
                    Spacer()
                    Text("\(a.count)").monospacedDigit().foregroundStyle(.secondary)
                }
            }
            if hour.risky > 0 {
                Label("\(hour.risky) 个高风险动作", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            }
            Divider()
            Button("打开 tapward") {
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }
            Button(model.status.paused ? "继续记录" : "暂停记录") { model.togglePause() }
            Button("退出 tapward") { NSApp.terminate(nil) }
        }
        .padding(14)
        .frame(width: 270)
    }
}

// MARK: - Formatting

enum Palette {
    static let colors: [Color] = [.blue, .purple, .teal, .indigo, .pink, .green, .brown, .cyan, .mint]

    static func color(for name: String) -> Color {
        let h = UInt64(Stable.hash(name), radix: 16) ?? 0
        return colors[Int(h % UInt64(colors.count))]
    }
}

enum Fmt {
    private static let timeFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
    private static let dayFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "M/d HH:mm"
        return f
    }()
    private static let fullFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    static func time(_ d: Date) -> String {
        Calendar.current.isDateInToday(d) ? timeFormat.string(from: d) : dayFormat.string(from: d)
    }

    static func full(_ d: Date) -> String {
        fullFormat.string(from: d)
    }

    static func confidence(_ c: Confidence) -> String {
        switch c {
        case .certain: return "agent 自己记的"
        case .likely: return "很可能"
        case .unsure: return "不确定"
        case .unknown: return "不知道是谁"
        }
    }

    static func layerName(_ l: Layer) -> String {
        switch l {
        case .log: return "日志层"
        case .input: return "键鼠层"
        case .ui: return "界面层"
        case .system: return "tapward"
        }
    }

    static func icon(_ e: TimelineEvent) -> String {
        switch e.layer {
        case .log: return e.kind == "prompt" ? "text.bubble" : (e.gui ? "cursorarrow.rays" : "terminal")
        case .input: return e.kind == "keys" ? "keyboard" : (e.kind == "scroll" ? "scroll" : "cursorarrow.click")
        case .ui: return "macwindow"
        case .system: return "gearshape"
        }
    }
}
