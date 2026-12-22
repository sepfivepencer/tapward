import ApplicationServices
import Foundation

/// A listen-only event tap on its own thread.
///
/// The callback only copies a few numbers into a buffer and returns at once: macOS switches a
/// tap off when its callback is slow, and while it is off your keystrokes queue up and arrive
/// in a burst later (screenpipe's code documents the same problem). It never reads which key
/// was pressed or what was typed.
///
/// It listens at the annotated session location, after the window server has decided which app
/// gets each event. The spike's experiments showed why: events posted straight to one app
/// (CGEventPostToPid), as background agents do, appear there and nowhere earlier.
public final class InputMonitor {
    public struct Sample: Sendable {
        public let time: Date
        public let type: UInt32
        public let sourcePID: Int32
        public let targetPID: Int32
        public let stateID: Int64
        public let userData: Int64
    }

    /// Put on tapward's own test event ("tapw").
    public static let selfTestTag: Int64 = 0x7461_7077

    /// Called once per sending process, off the tap's thread and right away: a helper that
    /// sends a few keys can be gone half a second later, and then nobody can tell whose it was.
    public var onNewSender: ((Int32) -> Void)?

    private let lock = NSLock()
    private let senderQueue = DispatchQueue(label: "tapward.senders", qos: .userInitiated)
    private var seenSenders: Set<Int32> = []  // used on the tap's thread only
    private var buffer: [Sample] = []
    private var port: CFMachPort?
    private var thread: Thread?
    public private(set) var running = false

    public init() {}

    /// Returns false when macOS refuses the tap (no Input Monitoring permission).
    @discardableResult
    public func start() -> Bool {
        guard !running else { return true }
        let ready = DispatchSemaphore(value: 0)
        var ok = false
        let t = Thread { [self] in
            let types: [CGEventType] = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
            let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
            guard let port = CGEvent.tapCreate(tap: .cgAnnotatedSessionEventTap, place: .tailAppendEventTap,
                                               options: .listenOnly, eventsOfInterest: mask,
                                               callback: inputTapCallback,
                                               userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
                ready.signal()
                return
            }
            self.port = port
            ok = true
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            CGEvent.tapEnable(tap: port, enable: true)
            ready.signal()
            CFRunLoopRun()
        }
        t.name = "tapward.input"
        t.qualityOfService = .userInteractive
        t.start()
        thread = t
        ready.wait()
        running = ok
        return ok
    }

    fileprivate func handle(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            return
        }
        let s = Sample(time: Date(), type: type.rawValue,
                       sourcePID: Int32(truncatingIfNeeded: event.getIntegerValueField(.eventSourceUnixProcessID)),
                       targetPID: Int32(truncatingIfNeeded: event.getIntegerValueField(.eventTargetUnixProcessID)),
                       stateID: event.getIntegerValueField(.eventSourceStateID),
                       userData: event.getIntegerValueField(.eventSourceUserData))
        if s.sourcePID > 0, seenSenders.insert(s.sourcePID).inserted, let onNewSender {
            senderQueue.async { onNewSender(s.sourcePID) }
        }
        lock.lock()
        if buffer.count < 20_000 { buffer.append(s) }
        lock.unlock()
    }

    public func drain() -> [Sample] {
        lock.lock()
        defer { lock.unlock() }
        let out = buffer
        buffer.removeAll(keepingCapacity: true)
        return out
    }

    /// "keys", "click" or "scroll".
    public static func kind(_ type: UInt32) -> String {
        switch type {
        case CGEventType.keyDown.rawValue: return "keys"
        case CGEventType.scrollWheel.rawValue: return "scroll"
        default: return "click"
        }
    }

    /// Posts one harmless event (a scroll of zero) tagged as tapward's, to check that the tap
    /// sees synthetic input and names the right sender.
    @discardableResult
    public static func postSelfTestEvent() -> Bool {
        guard let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 0, wheel2: 0, wheel3: 0) else {
            return false
        }
        e.setIntegerValueField(.eventSourceUserData, value: selfTestTag)
        e.post(tap: .cgSessionEventTap)
        return true
    }
}

private func inputTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                              refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    if let refcon {
        Unmanaged<InputMonitor>.fromOpaque(refcon).takeUnretainedValue().handle(type, event)
    }
    return Unmanaged.passUnretained(event)
}
