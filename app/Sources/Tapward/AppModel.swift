import AppKit
import Foundation
import SwiftUI
import TapwardCore
import TapwardMac

struct TapwardApp: App {
    @StateObject private var model = AppModel.live()

    init() {
        NSApplication.shared.setActivationPolicy(.regular)
    }

    var body: some Scene {
        Window("tapward", id: "main") {
            MainView(model: model)
                .frame(minWidth: 1000, minHeight: 620)
        }
        .defaultSize(width: 1280, height: 800)

        MenuBarExtra {
            MenuBarView(model: model)
        } label: {
            Image(systemName: model.status.paused ? "pause.circle" : "eye.circle")
        }
        .menuBarExtraStyle(.window)
    }
}

enum SidebarItem: Hashable {
    case all, risky, unclaimed, you
    case agent(String)
}

struct AgentRow: Identifiable, Hashable {
    var id: String { name }
    let name: String
    let count: Int
    let active: Bool
    let running: Bool
}

/// Everything the window shows. Updated on the main thread only.
final class AppModel: ObservableObject {
    @Published private(set) var events: [TimelineEvent] = []  // oldest first
    @Published var filter: SidebarItem? = .all
    @Published var search = ""
    @Published var riskyOnly = false
    @Published var showMine = false
    @Published var selection: TimelineEvent.ID?
    @Published var status = Engine.Status()
    @Published private(set) var tick = 0

    let engine: Engine?
    private var ids = Set<String>()
    private var clock: Timer?
    static let limit = 8_000

    init(engine: Engine?) {
        self.engine = engine
        engine?.onEvents = { [weak self] in self?.ingest($0) }
        engine?.onStatus = { [weak self] in self?.status = $0 }
        // Redraw now and then so the "active" dots fade when an agent goes quiet.
        clock = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.tick += 1 }
    }

    static func live() -> AppModel {
        let model = AppModel(engine: Engine())
        model.engine?.start()
        return model
    }

    func ingest(_ new: [TimelineEvent]) {
        var copy = events
        for e in new where ids.insert(e.id).inserted {
            copy.append(e)
        }
        guard copy.count != events.count else { return }
        copy.sort { $0.time < $1.time }
        if copy.count > Self.limit {
            let drop = copy.count - Self.limit
            for e in copy.prefix(drop) { ids.remove(e.id) }
            copy.removeFirst(drop)
        }
        events = copy
    }

    func togglePause() {
        status.paused.toggle()
        engine?.setPaused(status.paused)
    }

    func matches(_ e: TimelineEvent, _ item: SidebarItem) -> Bool {
        let yourOwnInput = e.actor == .you && e.layer != .log
        switch item {
        case .all: return (!yourOwnInput || showMine) && e.kind != "app_update"
        case .risky: return e.risk != nil
        case .unclaimed: return e.actor == .unclaimed
        case .you: return e.actor == .you
        case .agent(let name): return e.agent == name && !yourOwnInput
        }
    }

    /// Newest first, at most 1,500 rows.
    var visible: [TimelineEvent] {
        let item = filter ?? .all
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        var out: [TimelineEvent] = []
        for e in events.reversed() {
            guard matches(e, item), !riskyOnly || e.risk != nil else { continue }
            if !q.isEmpty {
                let hit = e.summary.lowercased().contains(q) || (e.app?.lowercased().contains(q) ?? false)
                    || (e.agent?.lowercased().contains(q) ?? false)
                if !hit { continue }
            }
            out.append(e)
            if out.count >= 1_500 { break }
        }
        return out
    }

    var selectedEvent: TimelineEvent? {
        guard let selection else { return nil }
        return events.last { $0.id == selection }
    }

    func count(_ item: SidebarItem) -> Int {
        events.reduce(0) { $0 + (matches($1, item) ? 1 : 0) }
    }

    var agentRows: [AgentRow] {
        var counts: [String: Int] = [:]
        var lastSeen: [String: Date] = [:]
        for e in events {
            guard let a = e.agent, !(e.actor == .you && e.layer != .log) else { continue }
            counts[a, default: 0] += 1
            lastSeen[a] = max(lastSeen[a] ?? .distantPast, e.time)
        }
        for name in status.running where counts[name] == nil {
            counts[name] = 0
        }
        let now = Date()
        return counts.map { name, n in
            let recent = max(lastSeen[name] ?? .distantPast, status.lastLog[name] ?? .distantPast)
            return AgentRow(name: name, count: n, active: now.timeIntervalSince(recent) < 120,
                            running: status.running.contains(name))
        }
        .sorted { ($0.active ? 0 : 1, -$0.count, $0.name) < ($1.active ? 0 : 1, -$1.count, $1.name) }
    }

    var lastHour: (agents: [(name: String, count: Int)], risky: Int) {
        let cutoff = Date().addingTimeInterval(-3600)
        var counts: [String: Int] = [:]
        var risky = 0
        for e in events.reversed() {
            if e.time < cutoff { break }
            if e.actor == .agent, let a = e.agent { counts[a, default: 0] += 1 }
            if e.risk != nil { risky += 1 }
        }
        return (counts.sorted { $0.value > $1.value }.map { (name: $0.key, count: $0.value) }, risky)
    }

    var title: String {
        switch filter ?? .all {
        case .all: return "全部动作"
        case .risky: return "高风险动作"
        case .unclaimed: return "无人认领的界面变化"
        case .you: return "你自己的操作"
        case .agent(let name): return name
        }
    }
}
