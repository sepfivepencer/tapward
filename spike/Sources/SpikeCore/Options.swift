import Foundation

/// Where an event tap sits in the macOS event pipeline.
/// hid: right after the hardware (HID) layer. session: where most apps' input
/// enters the login session. annotated: after the window server has decided
/// which app gets the event.
public enum TapLocation: String, CaseIterable, Equatable {
    case hid, session, annotated
}

public struct WatchOptions: Equatable {
    /// App to watch with the accessibility (AX) observer, by name or bundle id.
    public var appName: String?
    /// Or the same by process id.
    public var pid: Int32?
    public var taps: [TapLocation] = [.session]
    public var noTap = false
    /// Also report mouse moves and drags (very noisy).
    public var includeMoves = false
    /// Print the characters of key events. Off by default: this is a key logger.
    public var showKeys = false
    public var json = false
    /// Ask Electron / Chrome apps to expose their full AX tree.
    public var enhancedAX = false
    /// Also subscribe to noisy AX notifications (layout, created, destroyed, moved...).
    public var allNotifications = false
    /// How far back (ms) an input event counts as the cause of a UI change.
    public var windowMs = 500
    /// Source process names whose events count as real hardware input.
    public var hardwareNames: [String] = ["WindowServer"]

    public init() {}
}

public struct PostTypeOptions: Equatable {
    public var text = ""
    public var delay: Double = 3
    /// Global post level. Ignored when a target app/pid is given.
    public var level: TapLocation = .hid
    /// Post straight to one app (CGEventPostToPid), like many background agents.
    public var toApp: String?
    public var toPID: Int32?
    /// Use a private event source instead of the HID system state source.
    public var privateSource = false
    /// Try to forge the source-pid field (to see if the field can be faked).
    public var spoofPID: Int32?

    public init() {}
}

public struct AXInsertOptions: Equatable {
    public var appName: String?
    public var pid: Int32?
    public var text = ""
    public var delay: Double = 3

    public init() {}
}

public enum Command: Equatable {
    case help
    case check
    case watch(WatchOptions)
    case postType(PostTypeOptions)
    case postAXInsert(AXInsertOptions)
}

public enum ParseError: Error, CustomStringConvertible, Equatable {
    case unknown(String)
    case missingValue(String)
    case badValue(String, String)
    case missing(String)

    public var description: String {
        switch self {
        case .unknown(let a): return "unknown argument: \(a)"
        case .missingValue(let f): return "\(f) needs a value"
        case .badValue(let f, let v): return "bad value for \(f): \(v)"
        case .missing(let what): return "missing \(what)"
        }
    }
}

/// Small cursor over the argument list.
struct ArgReader {
    private var args: [String]
    private var index = 0

    init(_ args: [String]) { self.args = args }

    mutating func next() -> String? {
        guard index < args.count else { return nil }
        defer { index += 1 }
        return args[index]
    }

    mutating func value(for flag: String) throws -> String {
        guard let v = next() else { throw ParseError.missingValue(flag) }
        return v
    }

    mutating func int(for flag: String) throws -> Int32 {
        let v = try value(for: flag)
        guard let n = Int32(v) else { throw ParseError.badValue(flag, v) }
        return n
    }

    mutating func double(for flag: String) throws -> Double {
        let v = try value(for: flag)
        guard let n = Double(v), n >= 0 else { throw ParseError.badValue(flag, v) }
        return n
    }
}

extension Command {
    public static let usage = """
    tapward-spike: which process sent each click/key, and what changed in one app's UI.

    USAGE
      tapward-spike check
          Show which permissions this terminal has.

      tapward-spike watch [--app NAME | --pid PID] [options]
          Listen-only. Prints every key/mouse event with its source process,
          and (with --app/--pid) every UI change in that app with a guess of who caused it.
          --tap LIST          hid,session,annotated or all (default: session)
          --no-tap            only watch the app's UI, no event tap
          --moves             also print mouse moves and drags (noisy)
          --keys              print typed characters (off by default)
          --json              one JSON object per line
          --enhanced          ask Electron/Chrome apps to expose full UI tree
          --all-notes         also noisy UI notifications (layout, created, moved...)
          --window MS         input this recent counts as the cause (default 500)
          --hardware-names L  comma list of source names that mean real hardware
                              (default: WindowServer)
          Ctrl-C prints a summary table.

      tapward-spike post type --text TEXT [options]      (a fake agent, for tests)
          --delay SEC         wait before typing (default 3)
          --level hid|session global post level (default hid)
          --to-app NAME       post straight to one app (CGEventPostToPid)
          --to-pid PID        same, by pid
          --private-source    use a private event source
          --spoof-pid PID     try to forge the source-pid field

      tapward-spike post ax-insert (--app NAME | --pid PID) --text TEXT [--delay SEC]
          Insert text at the focused field through accessibility only (no key events).
    """

    public static func parse(_ args: [String]) throws -> Command {
        guard let first = args.first else { return .help }
        let rest = Array(args.dropFirst())
        switch first {
        case "help", "-h", "--help":
            return .help
        case "check":
            if let extra = rest.first { throw ParseError.unknown(extra) }
            return .check
        case "watch":
            return .watch(try parseWatch(rest))
        case "post":
            guard let sub = rest.first else { throw ParseError.missing("post subcommand (type or ax-insert)") }
            let subArgs = Array(rest.dropFirst())
            switch sub {
            case "type": return .postType(try parsePostType(subArgs))
            case "ax-insert": return .postAXInsert(try parseAXInsert(subArgs))
            default: throw ParseError.unknown(sub)
            }
        default:
            throw ParseError.unknown(first)
        }
    }

    static func parseTaps(_ raw: String) throws -> [TapLocation] {
        if raw == "all" { return TapLocation.allCases }
        var result: [TapLocation] = []
        for part in raw.split(separator: ",") {
            guard let t = TapLocation(rawValue: String(part).trimmingCharacters(in: .whitespaces)) else {
                throw ParseError.badValue("--tap", raw)
            }
            if !result.contains(t) { result.append(t) }
        }
        if result.isEmpty { throw ParseError.badValue("--tap", raw) }
        return result
    }

    static func parseWatch(_ args: [String]) throws -> WatchOptions {
        var o = WatchOptions()
        var r = ArgReader(args)
        while let a = r.next() {
            switch a {
            case "--app": o.appName = try r.value(for: a)
            case "--pid": o.pid = try r.int(for: a)
            case "--tap": o.taps = try parseTaps(try r.value(for: a))
            case "--no-tap": o.noTap = true
            case "--moves": o.includeMoves = true
            case "--keys": o.showKeys = true
            case "--json": o.json = true
            case "--enhanced": o.enhancedAX = true
            case "--all-notes": o.allNotifications = true
            case "--window":
                let n = try r.int(for: a)
                guard n > 0 else { throw ParseError.badValue(a, String(n)) }
                o.windowMs = Int(n)
            case "--hardware-names":
                o.hardwareNames = try r.value(for: a).split(separator: ",").map {
                    String($0).trimmingCharacters(in: .whitespaces)
                }
            default: throw ParseError.unknown(a)
            }
        }
        if o.appName != nil && o.pid != nil { throw ParseError.badValue("--app/--pid", "give only one") }
        if o.noTap && o.appName == nil && o.pid == nil {
            throw ParseError.missing("--app or --pid (with --no-tap there is nothing else to watch)")
        }
        return o
    }

    static func parsePostType(_ args: [String]) throws -> PostTypeOptions {
        var o = PostTypeOptions()
        var r = ArgReader(args)
        var sawText = false
        while let a = r.next() {
            switch a {
            case "--text": o.text = try r.value(for: a); sawText = true
            case "--delay": o.delay = try r.double(for: a)
            case "--level":
                let v = try r.value(for: a)
                guard let t = TapLocation(rawValue: v), t != .annotated else { throw ParseError.badValue(a, v) }
                o.level = t
            case "--to-app": o.toApp = try r.value(for: a)
            case "--to-pid": o.toPID = try r.int(for: a)
            case "--private-source": o.privateSource = true
            case "--spoof-pid": o.spoofPID = try r.int(for: a)
            default: throw ParseError.unknown(a)
            }
        }
        if !sawText || o.text.isEmpty { throw ParseError.missing("--text") }
        if o.toApp != nil && o.toPID != nil { throw ParseError.badValue("--to-app/--to-pid", "give only one") }
        return o
    }

    static func parseAXInsert(_ args: [String]) throws -> AXInsertOptions {
        var o = AXInsertOptions()
        var r = ArgReader(args)
        while let a = r.next() {
            switch a {
            case "--app": o.appName = try r.value(for: a)
            case "--pid": o.pid = try r.int(for: a)
            case "--text": o.text = try r.value(for: a)
            case "--delay": o.delay = try r.double(for: a)
            default: throw ParseError.unknown(a)
            }
        }
        if o.text.isEmpty { throw ParseError.missing("--text") }
        if o.appName == nil && o.pid == nil { throw ParseError.missing("--app or --pid") }
        if o.appName != nil && o.pid != nil { throw ParseError.badValue("--app/--pid", "give only one") }
        return o
    }
}
