import ApplicationServices
import Foundation

/// Notifications worth seeing for "what did someone do in this app".
let basicNotifications = [
    "AXFocusedUIElementChanged",
    "AXFocusedWindowChanged",
    "AXMainWindowChanged",
    "AXWindowCreated",
    "AXWindowMiniaturized",
    "AXValueChanged",
    "AXTitleChanged",
    "AXSelectedTextChanged",
    "AXSelectedChildrenChanged",
    "AXMenuOpened",
    "AXMenuClosed",
    "AXMenuItemSelected",
    "AXApplicationActivated",
    "AXApplicationDeactivated",
]

/// Fire very often; only with --all-notes.
let noisyNotifications = [
    "AXLayoutChanged",
    "AXCreated",
    "AXUIElementDestroyed",
    "AXMoved",
    "AXResized",
    "AXWindowMoved",
    "AXWindowResized",
    "AXRowCountChanged",
]

/// A short description of one UI element, read through accessibility.
struct ElementInfo {
    var role = ""
    var subrole = ""
    var title = ""
    var value = ""

    var summary: String {
        var parts = [role.isEmpty ? "?" : role]
        if !subrole.isEmpty { parts[0] += "/" + subrole }
        if !title.isEmpty { parts.append("\"\(title)\"") }
        if !value.isEmpty { parts.append("value=\"\(value)\"") }
        return parts.joined(separator: " ")
    }
}

func axString(_ element: AXUIElement, _ attribute: String) -> String? {
    var raw: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &raw) == .success,
          let value = raw else { return nil }
    if let s = value as? String { return s }
    if let n = value as? NSNumber { return n.stringValue }
    return nil
}

func describe(_ element: AXUIElement) -> ElementInfo {
    var info = ElementInfo()
    info.role = axString(element, "AXRole") ?? ""
    info.subrole = axString(element, "AXSubrole") ?? ""
    info.title = clipLocal(axString(element, "AXTitle") ?? axString(element, "AXDescription") ?? "")
    // Never read password fields.
    if info.role != "AXSecureTextField" && info.subrole != "AXSecureTextField" {
        info.value = clipLocal(axString(element, "AXValue") ?? "")
    }
    return info
}

private func clipLocal(_ s: String) -> String {
    let one = s.replacingOccurrences(of: "\n", with: "⏎")
    return one.count <= 40 ? one : String(one.prefix(39)) + "…"
}

/// Watches one app's UI through an AXObserver.
final class AXWatch {
    let pid: pid_t
    let appElement: AXUIElement
    private var observer: AXObserver?
    /// Called for each notification: (notification name, element).
    var onChange: ((String, AXUIElement) -> Void)?

    init(pid: pid_t) {
        self.pid = pid
        self.appElement = AXUIElementCreateApplication(pid)
    }

    /// Returns the notifications that could not be added, or nil if the
    /// observer itself could not be created.
    func start(enhanced: Bool, all: Bool) -> [String]? {
        // Do not hang on a busy app.
        AXUIElementSetMessagingTimeout(appElement, 0.5)
        if enhanced {
            // Electron apps read AXManualAccessibility; Chrome reads AXEnhancedUserInterface.
            // The second one can make some apps' window animations odd while on.
            _ = AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, NSNumber(value: true))
            _ = AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, NSNumber(value: true))
        }

        var created: AXObserver?
        guard AXObserverCreate(pid, axObserverCallback, &created) == .success, let observer = created else {
            return nil
        }
        self.observer = observer

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        var failed: [String] = []
        let names = all ? basicNotifications + noisyNotifications : basicNotifications
        for name in names {
            let err = AXObserverAddNotification(observer, appElement, name as CFString, refcon)
            if err != .success && err != .notificationAlreadyRegistered {
                failed.append("\(name)(\(err.rawValue))")
            }
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        return failed
    }

    fileprivate func handle(notification: String, element: AXUIElement) {
        onChange?(notification, element)
    }
}

private func axObserverCallback(observer: AXObserver, element: AXUIElement,
                                notification: CFString, refcon: UnsafeMutableRawPointer?) {
    guard let refcon = refcon else { return }
    let watch = Unmanaged<AXWatch>.fromOpaque(refcon).takeUnretainedValue()
    watch.handle(notification: notification as String, element: element)
}
