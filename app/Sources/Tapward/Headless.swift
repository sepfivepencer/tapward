import AppKit
import Foundation
import TapwardCore
import TapwardMac

/// `tapward --headless`: the same engine, printed to the terminal. For testing and scripts.
///
///   --seconds N        stop after N seconds (default 10)
///   --history-hours H  how far back to read agents' logs (default 24)
///   --no-logs / --no-input / --no-ui   switch a layer off
///   --store DIR        keep the record in DIR instead of ~/Library/Application Support/tapward
///   --no-store         keep no record
///   --selftest         post one harmless tagged event and check the tap names its sender
///   --show-history N   print the newest N history rows (default 5)
enum Headless {
    static func run(_ args: [String]) -> Never {
        func value(_ flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        setvbuf(stdout, nil, _IOLBF, 0)
        var options = Engine.Options()
        options.readLogs = !args.contains("--no-logs")
        options.watchInput = !args.contains("--no-input")
        options.watchUI = !args.contains("--no-ui")
        if let h = value("--history-hours").flatMap(Double.init) { options.historyHours = h }
        if let dir = value("--store") { options.storeDirectory = URL(fileURLWithPath: dir) }
        if args.contains("--no-store") { options.storeDirectory = nil }
        let seconds = value("--seconds").flatMap(Double.init) ?? 10
        let showHistory = value("--show-history").flatMap(Int.init) ?? 5

        let engine = Engine(options: options)
        engine.onHistory = { events in
            var byAgent: [String: Int] = [:]
            var byLayer: [String: Int] = [:]
            for e in events {
                byAgent[e.actorLabel, default: 0] += 1
                byLayer[e.layer.rawValue, default: 0] += 1
            }
            print("history: \(events.count) events")
            print("  by who:   " + byAgent.sorted { $0.value > $1.value }.map { "\($0.key)=\($0.value)" }.joined(separator: "  "))
            print("  by layer: " + byLayer.sorted { $0.value > $1.value }.map { "\($0.key)=\($0.value)" }.joined(separator: "  "))
            print("  risky:    \(events.filter { $0.risk != nil }.count)")
            for e in events.suffix(showHistory) { print("  " + line(e)) }
            print("live:")
        }
        engine.onEvents = { events in
            for e in events { print(line(e)) }
        }
        engine.start()
        let s = engine.currentStatus
        print("tapward headless  input=\(s.inputOn ? "on" : "off")  ui=\(s.uiOn ? "on" : "off")  logs=\(options.readLogs ? "on" : "off")  record=\(s.storePath ?? "none")")

        if args.contains("--selftest") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { engine.postSelfTest() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            let st = engine.currentStatus
            print("running agents: " + (st.running.isEmpty ? "-" : st.running.sorted().joined(separator: ", ")))
            if args.contains("--selftest") {
                let r = engine.selfTestResult()
                if let after = r.seenAfter {
                    print(String(format: "selftest: PASS  tap saw the tagged event %.0f ms after posting, sender %@",
                                 after * 1000, r.sender ?? "?"))
                } else {
                    print("selftest: FAIL  the tap did not see the tagged event")
                }
            }
            if let dir = options.storeDirectory {
                let file = dir.appendingPathComponent(EventStore.fileName(for: Date()))
                let v = EventStore.verify(file)
                var problems: [String] = []
                if let n = v.firstBrokenLine { problems.append("BROKEN at line \(n)") }
                if v.missingLines > 0 { problems.append("\(v.missingLines) lines MISSING from the end") }
                if !v.hasAnchor, v.lines > 0 { problems.append("no anchor file, so lines cut from the end can't be noticed") }
                print("record: \(v.lines) lines, " + (problems.isEmpty ? "intact" : problems.joined(separator: "; ")))
            }
            exit(0)
        }
        RunLoop.main.run()
        exit(0)
    }

    static let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm:ss"
        return f
    }()

    static func line(_ e: TimelineEvent) -> String {
        var s = "\(clock.string(from: e.time)) [\(e.layer.rawValue)] \(e.actorLabel)"
        if let app = e.app { s += " · \(app)" }
        s += " · \(e.summary)"
        if let r = e.risk { s += "  ⚠︎ \(r)" }
        s += "  (\(e.confidence.rawValue))"
        return s
    }
}
