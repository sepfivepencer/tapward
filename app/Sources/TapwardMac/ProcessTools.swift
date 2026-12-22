import AppKit
import ApplicationServices
import Darwin
import TapwardCore

/// pid → name and parents, and which known agent a process belongs to. From the spike.
public final class ProcessNames {
    private let lock = NSLock()
    private var cache: [pid_t: (name: String, bundle: String?)] = [:]
    private var agents: [pid_t: String?] = [:]

    public init() {}

    public func info(_ pid: pid_t) -> (name: String, bundle: String?) {
        if pid <= 0 { return (pid == 0 ? "(pid 0)" : "(none)", nil) }
        lock.lock()
        if let c = cache[pid] {
            lock.unlock()
            return c
        }
        lock.unlock()
        var result: (name: String, bundle: String?) = ("?", nil)
        if let app = NSRunningApplication(processIdentifier: pid) {
            result = (app.localizedName ?? app.bundleIdentifier ?? "?", app.bundleIdentifier)
        } else if let path = Self.path(pid) {
            result = ((path as NSString).lastPathComponent, nil)
        }
        lock.lock()
        if cache.count > 2_000 { cache.removeAll() }
        cache[pid] = result
        lock.unlock()
        return result
    }

    static func path(_ pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 else { return nil }
        return buf.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }

    public func parent(_ pid: pid_t) -> pid_t? {
        guard pid > 1 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        let pp = pid_t(info.pbi_ppid)
        return pp > 1 ? pp : nil
    }

    /// The known agent this process belongs to, looking at it and up to four parents
    /// (agents often send input from a helper process). Remembered, so the answer survives the
    /// process.
    public func agent(for pid: pid_t) -> String? {
        lock.lock()
        let known = agents[pid]
        lock.unlock()
        if let known { return known }
        let found = lookUpAgent(pid)
        lock.lock()
        if agents.count > 2_000 { agents.removeAll() }
        agents[pid] = .some(found)
        lock.unlock()
        return found
    }

    private func lookUpAgent(_ pid: pid_t) -> String? {
        var current: pid_t? = pid
        for _ in 0..<5 {
            guard let p = current else { return nil }
            let i = info(p)
            if let a = AgentCatalog.agent(forProcess: i.name, bundleID: i.bundle) { return a }
            current = parent(p)
        }
        return nil
    }
}

public enum ProcessScanner {
    /// Known agents whose app or command-line process is running now.
    public static func runningAgents() -> Set<String> {
        var found = Set<String>()
        for app in NSWorkspace.shared.runningApplications {
            if let a = AgentCatalog.agent(forProcess: app.localizedName ?? "", bundleID: app.bundleIdentifier) {
                found.insert(a)
            }
        }
        let cliNames = Dictionary(AgentCatalog.known.flatMap { k in k.processNames.map { ($0, k.name) } },
                                  uniquingKeysWith: { a, _ in a })
        var pids = [pid_t](repeating: 0, count: 8192)
        let n = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        for pid in pids.prefix(max(0, min(Int(n), pids.count))) where pid > 0 {
            if let path = ProcessNames.path(pid), let a = cliNames[(path as NSString).lastPathComponent] {
                found.insert(a)
            }
        }
        return found
    }
}

public enum Permissions {
    public static var inputMonitoring: Bool { CGPreflightListenEventAccess() }
    public static var accessibility: Bool { AXIsProcessTrusted() }

    public static func requestInputMonitoring() {
        _ = CGRequestListenEventAccess()
    }

    public static func requestAccessibility() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    /// "Privacy_ListenEvent" or "Privacy_Accessibility".
    public static func openSettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }
}
