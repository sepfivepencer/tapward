import AppKit
import ApplicationServices

/// Watches the front app's accessibility notifications on its own thread, switching apps as
/// you (or an agent) switch them. Based on the Freefall prototype's AXEvents.
///
/// It reads only an element's role and title, never its value, and nothing at all from a
/// password field.
public final class UIMonitor {
    public struct Change: Sendable {
        public let time: Date
        public let pid: pid_t
        public let app: String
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
    private var runLoop: CFRunLoop?
    private var observer: AXObserver?
    private var watchedPID: pid_t = 0
    private var watchedName = ""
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
                self?.follow(app)
            }
        }
        if let front = NSWorkspace.shared.frontmostApplication { follow(front) }
    }

    /// The app being watched now.
    public var current: (pid: pid_t, name: String) {
        lock.lock()
        defer { lock.unlock() }
        return (watchedPID, watchedName)
    }

    public func follow(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard pid != getpid(), pid != current.pid, let rl = runLoop else { return }
        let name = app.localizedName ?? app.bundleIdentifier ?? "pid \(pid)"
        CFRunLoopPerformBlock(rl, CFRunLoopMode.defaultMode.rawValue) { [weak self] in
            self?.watch(pid: pid, name: name)
        }
        CFRunLoopWakeUp(rl)
    }

    private func watch(pid: pid_t, name: String) {
        if let old = observer, let rl = runLoop {
            CFRunLoopRemoveSource(rl, AXObserverGetRunLoopSource(old), .defaultMode)
        }
        observer = nil
        lock.lock()
        watchedPID = pid
        watchedName = name
        lock.unlock()
        var created: AXObserver?
        guard AXObserverCreate(pid, uiObserverCallback, &created) == .success, let obs = created else { return }
        let appElement = AXUIElementCreateApplication(pid)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        for note in Self.notifications {
            _ = AXObserverAddNotification(obs, appElement, note as CFString, refcon)
        }
        CFRunLoopAddSource(runLoop, AXObserverGetRunLoopSource(obs), .defaultMode)
        observer = obs
    }

    fileprivate func handle(_ element: AXUIElement, _ notification: String) {
        let role = Self.string(element, kAXRoleAttribute) ?? ""
        guard !Self.ignoredRoles.contains(role) else { return }
        let subrole = Self.string(element, kAXSubroleAttribute) ?? ""
        let secure = role == "AXSecureTextField" || subrole == "AXSecureTextField"
        let title = secure ? "" : (Self.string(element, kAXTitleAttribute) ?? Self.string(element, kAXDescriptionAttribute) ?? "")
        let (pid, name) = current
        let change = Change(time: Date(), pid: pid, app: name, notification: notification,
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
