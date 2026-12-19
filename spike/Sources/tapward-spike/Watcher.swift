import AppKit
import ApplicationServices
import SpikeCore

/// `tapward-spike watch`: listen-only event taps + one app's AX notifications.
final class Watcher {
    let options: WatchOptions
    let out: Output
    let names = ProcessNames()

    private var tappers: [EventTapper] = []
    private var axWatch: AXWatch?
    private var lastHardware: InputSeen?
    private var lastSynthetic: InputSeen?
    private var inputTally = Tally()
    private var axTally = Tally()
    private var chainCache: [pid_t: String] = [:]
    private var signalSource: DispatchSourceSignal?
    private var workspaceTokens: [NSObjectProtocol] = []
    private var eventCount = 0

    init(options: WatchOptions) {
        self.options = options
        self.out = Output(json: options.json)
    }

    func run() -> Never {
        out.note("tapward-spike watch  (my pid \(getpid()), started by \(names.chain(getpid())))")
        out.note("Listen-only: nothing is blocked or changed. Ctrl-C to stop and see the summary.")

        if !options.noTap { startTaps() }
        if let pid = resolveTarget(appName: options.appName, pid: options.pid) { startAX(pid: pid) }

        if tappers.isEmpty && axWatch == nil {
            out.note("Nothing to watch (no tap and no app). Run `tapward-spike check` to see permissions.")
            exit(1)
        }

        installSignalHandler()
        watchWorkspace()
        CFRunLoopRun()
        exit(0)
    }

    // MARK: - Event taps

    private func startTaps() {
        if !CGPreflightListenEventAccess() {
            out.note("Input Monitoring is not granted to this terminal yet. Asking macOS now.")
            out.note("Grant it in System Settings > Privacy & Security > Input Monitoring, then quit and reopen the terminal.")
            _ = CGRequestListenEventAccess()
        }
        let mask = EventTapper.mask(includeMoves: options.includeMoves)
        for location in options.taps {
            let tapper = EventTapper(location: location)
            tapper.onEvent = { [unowned self] type, event, loc in self.onInput(type: type, event: event, tap: loc) }
            tapper.onDisabled = { [unowned self] type, loc in
                let why = type == .tapDisabledByTimeout ? "timeout" : "user input"
                self.out.note("note: macOS switched the \(loc.rawValue) tap off (\(why)); switched it back on")
            }
            if tapper.start(mask: mask) {
                tappers.append(tapper)
                out.note("event tap on: \(location.rawValue)")
            } else {
                out.note("could not create the \(location.rawValue) tap. Check Input Monitoring"
                         + (location == .hid ? " (the hid tap may also need Accessibility)." : "."))
            }
        }
    }

    private func chain(_ pid: pid_t) -> String {
        if let c = chainCache[pid] { return c }
        let c = names.chain(pid)
        if pid > 0 { chainCache[pid] = c }
        return c
    }

    private func kindName(_ type: CGEventType) -> String {
        switch type {
        case .keyDown: return "keyDown"
        case .keyUp: return "keyUp"
        case .flagsChanged: return "flags"
        case .leftMouseDown: return "leftDown"
        case .leftMouseUp: return "leftUp"
        case .rightMouseDown: return "rightDown"
        case .rightMouseUp: return "rightUp"
        case .otherMouseDown: return "otherDown"
        case .otherMouseUp: return "otherUp"
        case .scrollWheel: return "scroll"
        case .mouseMoved: return "move"
        case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged: return "drag"
        default: return "type\(type.rawValue)"
        }
    }

    /// Group used in the summary table.
    private func group(_ type: CGEventType) -> String {
        switch type {
        case .keyDown, .keyUp, .flagsChanged: return "key"
        case .scrollWheel: return "scroll"
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged: return "move"
        default: return "click"
        }
    }

    private func onInput(type: CGEventType, event: CGEvent, tap: TapLocation) {
        let now = Date()
        eventCount += 1
        let srcPID = pid_t(truncatingIfNeeded: event.getIntegerValueField(.eventSourceUnixProcessID))
        let tgtPID = pid_t(truncatingIfNeeded: event.getIntegerValueField(.eventTargetUnixProcessID))
        let stateID = event.getIntegerValueField(.eventSourceStateID)
        let userData = event.getIntegerValueField(.eventSourceUserData)
        let srcName = names.name(srcPID)
        let state = SourceState(rawStateID: stateID)
        let origin = classifyOrigin(sourcePID: srcPID, sourceName: srcName, stateID: stateID,
                                    hardwareNames: options.hardwareNames)
        let kind = kindName(type)
        let front = NSWorkspace.shared.frontmostApplication

        var fields: [String: Any] = [
            "t": clockText(now),
            "src": "input",
            "tap": tap.rawValue,
            "kind": kind,
            "src_pid": Int(srcPID),
            "src_name": srcName,
            "src_chain": chain(srcPID),
            "state": state.label,
            "origin": origin.rawValue,
            "target_pid": Int(tgtPID),
            "target_name": names.name(tgtPID),
            "front": front?.localizedName ?? "?",
            "user_data": Int(userData),
        ]
        var detail = ""

        switch type {
        case .keyDown, .keyUp:
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            let repeated = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            fields["keycode"] = Int(code)
            fields["autorepeat"] = repeated
            detail = "key=\(code)" + (repeated ? " repeat" : "")
            if options.showKeys {
                var length = 0
                var chars = [UniChar](repeating: 0, count: 16)
                event.keyboardGetUnicodeString(maxStringLength: chars.count, actualStringLength: &length,
                                               unicodeString: &chars)
                let text = String(utf16CodeUnits: chars, count: min(length, chars.count))
                fields["chars"] = text
                detail += " chars=\"\(clip(text, 16))\""
            }
        case .flagsChanged:
            let raw = event.flags.rawValue
            fields["flags"] = Int(truncatingIfNeeded: raw)
            detail = "flags=0x" + String(raw, radix: 16)
        case .scrollWheel:
            let dy = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
            let dx = event.getIntegerValueField(.scrollWheelEventDeltaAxis2)
            fields["dy"] = Int(dy)
            fields["dx"] = Int(dx)
            detail = "dy=\(dy) dx=\(dx)"
        default:
            let p = event.location
            let button = event.getIntegerValueField(.mouseEventButtonNumber)
            let clicks = event.getIntegerValueField(.mouseEventClickState)
            fields["x"] = Double(p.x)
            fields["y"] = Double(p.y)
            fields["button"] = Int(button)
            fields["click_state"] = Int(clicks)
            detail = "at=(\(Int(p.x)),\(Int(p.y))) button=\(button) clicks=\(clicks)"
        }

        let seen = InputSeen(at: now, kind: kind, pid: srcPID, name: srcName, origin: origin)
        // Only remember events from the first tap, so one event seen by
        // several taps does not count twice.
        if tap == tappers.first?.location {
            switch origin {
            case .hardware: lastHardware = seen
            case .synthetic, .unknown: lastSynthetic = seen
            }
        }
        inputTally.add(row: "\(group(type))  \(srcName)(\(srcPID))  \(origin.rawValue)  state=\(state.label)",
                       column: tap.rawValue)

        let ud = userData == 0 ? "" : "  user_data=0x" + String(UInt64(bitPattern: userData), radix: 16)
        let human = "\(clockText(now)) [\(tap.rawValue)] \(kind.padding(toLength: 9, withPad: " ", startingAt: 0))"
            + " \(origin.rawValue.uppercased())  src=\(chain(srcPID))  state=\(state.label)"
            + "  target=\(names.name(tgtPID))(\(tgtPID))  front=\(front?.localizedName ?? "?")  \(detail)\(ud)"
        out.emit(fields, human: human)
    }

    // MARK: - Accessibility

    private func startAX(pid: pid_t) {
        // "AXTrustedCheckOptionPrompt" is the value of kAXTrustedCheckOptionPrompt.
        let trusted = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        if !trusted {
            out.note("Accessibility is not granted to this terminal yet. macOS should show a prompt.")
            out.note("Grant it in System Settings > Privacy & Security > Accessibility, then quit and reopen the terminal.")
            return
        }
        let watch = AXWatch(pid: pid)
        watch.onChange = { [unowned self] name, element in self.onAXChange(name: name, element: element) }
        guard let failed = watch.start(enhanced: options.enhancedAX, all: options.allNotifications) else {
            out.note("could not create an AX observer for pid \(pid).")
            return
        }
        axWatch = watch
        out.note("watching UI of \(names.name(pid)) (pid \(pid))")
        if !failed.isEmpty {
            out.note("these notifications could not be added (normal for some apps): \(failed.joined(separator: ", "))")
        }
    }

    private func onAXChange(name: String, element: AXUIElement) {
        let now = Date()
        let info = describe(element)
        let guess = guessCause(now: now, lastHardware: lastHardware, lastSynthetic: lastSynthetic,
                               windowMs: options.windowMs)
        let hwAge = ageText(now: now, lastHardware)
        let synAge = ageText(now: now, lastSynthetic)
        let synWho = lastSynthetic.map { "(\($0.name))" } ?? ""

        let fields: [String: Any] = [
            "t": clockText(now),
            "src": "ax",
            "notification": name,
            "role": info.role,
            "subrole": info.subrole,
            "title": info.title,
            "value": info.value,
            "last_hardware_ago": hwAge,
            "last_synthetic_ago": synAge,
            "last_synthetic_name": lastSynthetic?.name ?? "",
            "guess": guess.who,
            "confidence": guess.confidence,
        ]
        let column = guess.confidence == "unsure" ? "unsure"
            : (guess.who.hasPrefix("agent:") ? "agent" : guess.who)
        axTally.add(row: name, column: column)

        let human = "\(clockText(now)) [ax] \(name)  \(info.summary)"
            + "   hw=\(hwAge) syn=\(synAge)\(synWho)  -> \(guess.label)"
        out.emit(fields, human: human)
    }

    // MARK: - Workspace and exit

    private func watchWorkspace() {
        let center = NSWorkspace.shared.notificationCenter
        workspaceTokens.append(center.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [unowned self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let name = app?.localizedName ?? "?"
            let pid = Int(app?.processIdentifier ?? -1)
            let now = Date()
            self.out.emit(["t": clockText(now), "src": "workspace", "event": "front_app", "name": name, "pid": pid],
                          human: "\(clockText(now)) [front] now in front: \(name)(\(pid))")
        })
        workspaceTokens.append(center.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [unowned self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let watch = self.axWatch, app.processIdentifier == watch.pid else { return }
            self.out.note("the watched app quit; UI watching stopped (event taps keep running)")
            self.axWatch = nil
        })
    }

    private func installSignalHandler() {
        signal(SIGINT, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        source.setEventHandler { [unowned self] in
            self.printSummary()
            exit(0)
        }
        source.resume()
        signalSource = source
    }

    private func printSummary() {
        var text = "\n=== summary (\(eventCount) input events) ===\n"
        if inputTally.isEmpty {
            text += "No input events seen.\n"
        } else {
            text += "Input events, by source, counted per tap:\n"
            text += inputTally.render(columns: options.taps.map { $0.rawValue },
                                      rowHeader: "kind  source(pid)  origin  state") + "\n"
        }
        if axWatch != nil || !axTally.isEmpty {
            text += "\nUI changes, by guess (window \(options.windowMs)ms):\n"
            text += axTally.isEmpty ? "No UI changes seen.\n"
                : axTally.render(columns: ["you", "agent", "no-input", "unsure"], rowHeader: "notification") + "\n"
        }
        if options.json {
            fputs(text, stderr)
        } else {
            print(text)
        }
    }
}
