import AppKit
import Darwin

/// Turns a pid into a readable name, and finds its parent processes.
/// Results are cached; pids can be reused, which is fine for a short spike run.
final class ProcessNames {
    private var nameCache: [pid_t: String] = [:]

    func name(_ pid: pid_t) -> String {
        if pid == 0 { return "(pid 0)" }
        if pid < 0 { return "(none)" }
        if let cached = nameCache[pid] { return cached }
        let result = lookupName(pid)
        nameCache[pid] = result
        return result
    }

    private func lookupName(_ pid: pid_t) -> String {
        if let app = NSRunningApplication(processIdentifier: pid), let n = app.localizedName {
            return n
        }
        // Command-line tools and helpers have no NSRunningApplication.
        var pathBuf = [CChar](repeating: 0, count: 4096)
        if proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count)) > 0 {
            let path = pathBuf.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
            return (path as NSString).lastPathComponent
        }
        var nameBuf = [CChar](repeating: 0, count: 256)
        if proc_name(pid, &nameBuf, UInt32(nameBuf.count)) > 0 {
            return nameBuf.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        }
        return "?(exited)"
    }

    /// Parent pid, or nil when the parent is launchd (pid 1) or unknown.
    func parent(_ pid: pid_t) -> pid_t? {
        guard pid > 1 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        let got = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
        guard got == size else { return nil }
        let pp = pid_t(info.pbi_ppid)
        return pp > 1 ? pp : nil
    }

    /// "Helper(512) < Claude(500)": the process, then its parents.
    /// Helps when an agent posts events from a helper process.
    func chain(_ pid: pid_t, depth: Int = 3) -> String {
        guard pid > 0 else { return name(pid) }
        var parts = ["\(name(pid))(\(pid))"]
        var current = pid
        for _ in 0..<depth {
            guard let p = parent(current) else { break }
            parts.append("\(name(p))(\(p))")
            current = p
        }
        return parts.joined(separator: " < ")
    }
}

/// Find a running app by its name ("TextEdit") or bundle id ("com.apple.TextEdit").
func findApp(_ nameOrBundle: String) -> NSRunningApplication? {
    let key = nameOrBundle.lowercased()
    return NSWorkspace.shared.runningApplications.first {
        $0.localizedName?.lowercased() == key || $0.bundleIdentifier?.lowercased() == key
    }
}

/// Resolve --app / --pid into a pid, or exit with a message.
func resolveTarget(appName: String?, pid: Int32?) -> pid_t? {
    if let pid = pid { return pid_t(pid) }
    guard let appName = appName else { return nil }
    guard let app = findApp(appName) else {
        fputs("error: no running app named \"\(appName)\". Open it first, or use --pid.\n", stderr)
        exit(1)
    }
    return app.processIdentifier
}
