import AppKit
import ApplicationServices

/// Watches accessibility notifications on its own thread: always from the front app, and also
/// from background apps an agent is working in (agents often act without bringing an app to
/// the front). Based on the Freefall prototype's AXEvents.
///
/// It reads only an element's role and title, never its value, and nothing at all from a
/// password field.
public final class UIMonitor {
    public struct App: Equatable, Sendable {
        public let pid: pid_t
        public let name: String
        public let bundleID: String?
    }

    public struct Change: Sendable {
        public let time: Date
        public let app: App
        public let notification: String
        public let role: String
        public let title: String
    }

    static let notifications: [String] = [
        kAXValueChangedNotification, kAXFocusedUIElementChangedNotification, kAXFocusedWindowChangedNotification,
        kAXWindowCreatedNotification, kAXTitleChangedNotification, kAXMenuItemSelectedNotification,
        kAXSheetCreatedNotification, kAXSelectedChildrenChangedNotification, "AXLoadComplete",
    ]
    /// Roles whose changes are motion, not actions.
    static let ignoredRoles: Set<String> = ["AXScrollBar", "AXValueIndicator", "AXProgressIndicator",
                                            "AXBusyIndicator", "AXLevelIndicator", "AXSplitter", "AXGrowArea"]

    private let lock = NSLock()
    private var buffer: [Change] = []
    private var frontApp: App?
    private var backgroundPIDs: Set<pid_t> = []
    private var watched: [pid_t: App] = [:]
    private var runLoop: CFRunLoop?
    private var observers: [pid_t: AXObserver] = [:]  // used on the monitor's thread only
    private var token: NSObjectProtocol?
    public private(set) var started = false

    public init() {}

    /// Must be called on the main thread (it registers for app-switch notifications).
    public func start() {
        guard !started else { return }
        started = true
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.25)  // a hung app can't stall us
        let ready = DispatchSemaphore(value: 0)
        let t = Thread { [self] in
            runLoop = CFRunLoopGetCurrent()
            RunLoop.current.add(NSMachPort(), forMode: .default)  // keeps the loop alive before any observer
            ready.signal()
            CFRunLoopRun()
        }
        t.name = "tapward.ui"
        t.start()
        ready.wait()
        token = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: nil
        ) { [weak self] note in
            if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                self?.setFront(app)
            }
        }
        if let front = NSWorkspace.shared.frontmostApplication { setFront(front) }
    }

    /// The front app (or the last one, while tapward itself is in front).
    public var front: App? {
        lock.lock()
        defer { lock.unlock() }
        return frontApp
    }

    /// Background apps to watch as well as the front one.
    public func watchInBackground(_ pids: Set<pid_t>) {
        lock.lock()
        let changed = pids != backgroundPIDs
        backgroundPIDs = pids
        lock.unlock()
        if changed { update() }
    }

    private func setFront(_ app: NSRunningApplication) {
        guard app.processIdentifier != getpid() else { return }
        lock.lock()
        frontApp = Self.describe(app)
        lock.unlock()
        update()
    }

    private static func describe(_ app: NSRunningApplication) -> App {
        App(pid: app.processIdentifier,
            name: app.localizedName ?? app.bundleIdentifier ?? "pid \(app.processIdentifier)",
            bundleID: app.bundleIdentifier)
    }

    /// Brings the observers in line with the front app and the background list.
    private func update() {
        guard let rl = runLoop else { return }
        CFRunLoopPerformBlock(rl, CFRunLoopMode.defaultMode.rawValue) { [weak self] in self?.sync() }
        CFRunLoopWakeUp(rl)
    }

    private func sync() {
        lock.lock()
        var wanted: [pid_t: App] = [:]
        if let f = frontApp { wanted[f.pid] = f }
        let background = backgroundPIDs
        lock.unlock()
        for pid in background where pid != getpid() && wanted[pid] == nil {
            if let app = NSRunningApplication(processIdentifier: pid) { wanted[pid] = Self.describe(app) }
        }
        for (pid, observer) in observers where wanted[pid] == nil {
            CFRunLoopRemoveSource(runLoop, AXObserverGetRunLoopSource(observer), .defaultMode)
            observers[pid] = nil
        }
        lock.lock()
        watched = wanted
        lock.unlock()
        for pid in wanted.keys where observers[pid] == nil {
            var created: AXObserver?
            guard AXObserverCreate(pid, uiObserverCallback, &created) == .success, let obs = created else { continue }
            let element = AXUIElementCreateApplication(pid)
            let refcon = Unmanaged.passUnretained(self).toOpaque()
            for note in Self.notifications {
                _ = AXObserverAddNotification(obs, element, note as CFString, refcon)
            }
            CFRunLoopAddSource(runLoop, AXObserverGetRunLoopSource(obs), .defaultMode)
            observers[pid] = obs
        }
    }

    fileprivate func handle(_ element: AXUIElement, _ notification: String) {
        let time = Date()
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success else { return }
        lock.lock()
        let known = watched[pid]
        lock.unlock()
        guard let app = known else { return }
        let role = Self.string(element, kAXRoleAttribute) ?? ""
        guard !Self.ignoredRoles.contains(role) else { return }
        let subrole = Self.string(element, kAXSubroleAttribute) ?? ""
        let secure = role == "AXSecureTextField" || subrole == "AXSecureTextField"
        let title = secure ? "" : (Self.string(element, kAXTitleAttribute) ?? Self.string(element, kAXDescriptionAttribute) ?? "")
        let change = Change(time: time, app: app, notification: notification,
                            role: secure ? "AXSecureTextField" : role, title: title)
        lock.lock()
        if buffer.count < 5_000 { buffer.append(change) }
        lock.unlock()
    }

    public func drain() -> [Change] {
        lock.lock()
        defer { lock.unlock() }
        let out = buffer
        buffer.removeAll(keepingCapacity: true)
        return out
    }

    static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let s = value as? String, !s.isEmpty else { return nil }
        return s
    }
}

private func uiObserverCallback(_ observer: AXObserver, _ element: AXUIElement, _ notification: CFString,
                                _ refcon: UnsafeMutableRawPointer?) {
    guard let refcon else { return }
    Unmanaged<UIMonitor>.fromOpaque(refcon).takeUnretainedValue().handle(element, notification as String)
}
