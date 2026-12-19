import ApplicationServices
import SpikeCore

extension TapLocation {
    var cg: CGEventTapLocation {
        switch self {
        case .hid: return .cghidEventTap
        case .session: return .cgSessionEventTap
        case .annotated: return .cgAnnotatedSessionEventTap
        }
    }
}

/// One listen-only event tap. It never changes or blocks events: the callback
/// always passes the event on untouched.
final class EventTapper {
    let location: TapLocation
    private var port: CFMachPort?
    /// Called for every event this tap sees.
    var onEvent: ((CGEventType, CGEvent, TapLocation) -> Void)?
    /// Called when macOS switched the tap off (it is switched back on).
    var onDisabled: ((CGEventType, TapLocation) -> Void)?

    init(location: TapLocation) {
        self.location = location
    }

    static func mask(includeMoves: Bool) -> CGEventMask {
        var types: [CGEventType] = [
            .keyDown, .keyUp, .flagsChanged,
            .leftMouseDown, .leftMouseUp,
            .rightMouseDown, .rightMouseUp,
            .otherMouseDown, .otherMouseUp,
            .scrollWheel,
        ]
        if includeMoves {
            types += [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        }
        return types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
    }

    /// Returns false if macOS refused to create the tap (usually: no Input
    /// Monitoring permission, or the HID tap needs more rights).
    func start(mask: CGEventMask) -> Bool {
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let port = CGEvent.tapCreate(
            tap: location.cg,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: eventTapCallback,
            userInfo: refcon
        ) else {
            return false
        }
        self.port = port
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        return true
    }

    fileprivate func handle(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let port = port { CGEvent.tapEnable(tap: port, enable: true) }
            onDisabled?(type, location)
            return
        }
        onEvent?(type, event, location)
    }
}

/// C callback for CGEvent.tapCreate. It must not capture anything, so the
/// EventTapper comes back through the refcon pointer.
private func eventTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                              refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    if let refcon = refcon {
        let tapper = Unmanaged<EventTapper>.fromOpaque(refcon).takeUnretainedValue()
        tapper.handle(type: type, event: event)
    }
    return Unmanaged.passUnretained(event)
}
