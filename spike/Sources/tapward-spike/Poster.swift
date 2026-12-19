import AppKit
import ApplicationServices
import SpikeCore

/// Tag put on every event the fake agent posts ("tapw" in ASCII), to see if
/// such a tag survives to the listener.
let spikeUserData: Int64 = 0x7461_7077

/// `tapward-spike post ...`: a small, controllable fake agent for the tests.
enum Poster {
    static func countdown(_ seconds: Double, what: String) {
        guard seconds > 0 else { return }
        print("\(what) in \(seconds)s. Click into the target window now if needed.")
        Thread.sleep(forTimeInterval: seconds)
    }

    static func type(_ o: PostTypeOptions) {
        if !CGPreflightPostEventAccess() {
            _ = CGRequestPostEventAccess()
            fputs("error: this terminal may not post events yet. Grant Accessibility in System Settings > "
                  + "Privacy & Security > Accessibility, quit and reopen the terminal, then try again.\n", stderr)
            exit(1)
        }
        let targetPID = resolveTarget(appName: o.toApp, pid: o.toPID)
        let names = ProcessNames()
        let how: String
        if let pid = targetPID {
            how = "straight to \(names.name(pid)) (pid \(pid)) with CGEventPostToPid"
        } else {
            how = "globally at the \(o.level.rawValue) level"
        }
        let sourceKind = o.privateSource ? "private" : "hid system state"
        countdown(o.delay, what: "Typing \"\(o.text)\" \(how), source \(sourceKind),")

        let source = CGEventSource(stateID: o.privateSource ? .privateState : .hidSystemState)
        var posted = 0
        for unit in Array(o.text.utf16) {
            for down in [true, false] {
                // virtualKey 0 plus a unicode string: the app receives the string.
                guard let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { continue }
                var u = unit
                event.keyboardSetUnicodeString(stringLength: 1, unicodeString: &u)
                event.setIntegerValueField(.eventSourceUserData, value: spikeUserData)
                if let fake = o.spoofPID {
                    event.setIntegerValueField(.eventSourceUnixProcessID, value: Int64(fake))
                }
                if let pid = targetPID {
                    event.postToPid(pid)
                } else {
                    event.post(tap: o.level.cg)
                }
                posted += 1
                usleep(15_000)
            }
        }
        print("Posted \(posted) key events. My pid was \(getpid()) (\(names.chain(getpid()))).")
        if let fake = o.spoofPID { print("Tried to forge the source pid as \(fake).") }
        print("user_data tag on each event: 0x" + String(spikeUserData, radix: 16))
    }

    static func axInsert(_ o: AXInsertOptions) {
        let trusted = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        guard trusted else {
            fputs("error: this terminal needs Accessibility. Grant it in System Settings > Privacy & Security > "
                  + "Accessibility, quit and reopen the terminal, then try again.\n", stderr)
            exit(1)
        }
        guard let pid = resolveTarget(appName: o.appName, pid: o.pid) else { exit(2) }
        countdown(o.delay, what: "Inserting \"\(o.text)\" through accessibility (no key events)")

        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.0)
        var focusedRaw: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(app, "AXFocusedUIElement" as CFString, &focusedRaw)
        guard err == .success, let focused = focusedRaw else {
            fputs("error: could not read the focused element (AXError \(err.rawValue)). "
                  + "Click into a text field in that app first.\n", stderr)
            exit(1)
        }
        let element = focused as! AXUIElement
        let info = describe(element)
        // Setting the selected text replaces the selection, or inserts at the caret.
        let setErr = AXUIElementSetAttributeValue(element, "AXSelectedText" as CFString, o.text as CFString)
        if setErr == .success {
            print("Inserted into \(info.role) of pid \(pid). My pid was \(getpid()).")
        } else {
            fputs("error: the app refused (AXError \(setErr.rawValue)) on \(info.summary). "
                  + "Try TextEdit with a new document.\n", stderr)
            exit(1)
        }
    }
}

/// `tapward-spike check`
enum Permissions {
    static func report() {
        let names = ProcessNames()
        let me = getpid()
        print("This program runs as pid \(me): \(names.chain(me))")
        print("macOS gives the permissions to the terminal app that started it (shown in the chain above).")
        print("")
        print("Input Monitoring (needed for event taps):  \(CGPreflightListenEventAccess() ? "yes" : "NO")")
        print("Accessibility (needed for UI watch and post): \(AXIsProcessTrusted() ? "yes" : "NO")")
        print("May post events:                              \(CGPreflightPostEventAccess() ? "yes" : "NO")")
        print("")
        print("Change them in System Settings > Privacy & Security. Quit and reopen the terminal after a change.")
    }
}
