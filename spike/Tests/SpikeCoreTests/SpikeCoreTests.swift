import Foundation
import Testing
@testable import SpikeCore

// Swift Testing instead of XCTest: Swift Testing ships with the Command Line
// Tools, so `swift test` works without Xcode.

struct OptionsTests {
    @Test func noArgsIsHelp() throws {
        #expect(try Command.parse([]) == .help)
    }

    @Test func watchDefaults() throws {
        guard case .watch(let o) = try Command.parse(["watch"]) else { Issue.record("not watch"); return }
        #expect(o.taps == [.session])
        #expect(!o.showKeys)
        #expect(o.windowMs == 500)
        #expect(o.hardwareNames == ["WindowServer"])
    }

    @Test func watchFlags() throws {
        let args = ["watch", "--app", "TextEdit", "--tap", "all", "--keys", "--json", "--window", "800",
                    "--hardware-names", "WindowServer, hidd"]
        guard case .watch(let o) = try Command.parse(args) else { Issue.record("not watch"); return }
        #expect(o.appName == "TextEdit")
        #expect(o.taps == [.hid, .session, .annotated])
        #expect(o.showKeys)
        #expect(o.json)
        #expect(o.windowMs == 800)
        #expect(o.hardwareNames == ["WindowServer", "hidd"])
    }

    @Test func tapList() throws {
        #expect(try Command.parseTaps("hid,session,hid") == [.hid, .session])
        #expect(throws: (any Error).self) { try Command.parseTaps("nope") }
    }

    @Test func watchRejectsBoth() {
        #expect(throws: (any Error).self) { try Command.parse(["watch", "--app", "A", "--pid", "3"]) }
        #expect(throws: (any Error).self) { try Command.parse(["watch", "--no-tap"]) }
    }

    @Test func postType() throws {
        let args = ["post", "type", "--text", "hi", "--to-app", "TextEdit", "--private-source", "--spoof-pid", "0"]
        guard case .postType(let o) = try Command.parse(args) else { Issue.record("not post type"); return }
        #expect(o.text == "hi")
        #expect(o.toApp == "TextEdit")
        #expect(o.privateSource)
        #expect(o.spoofPID == 0)
        #expect(o.level == .hid)
    }

    @Test func postTypeNeedsText() {
        #expect(throws: (any Error).self) { try Command.parse(["post", "type"]) }
        #expect(throws: (any Error).self) { try Command.parse(["post", "type", "--text", "a", "--level", "annotated"]) }
    }

    @Test func axInsert() throws {
        guard case .postAXInsert(let o) = try Command.parse(["post", "ax-insert", "--pid", "42", "--text", "x"])
        else { Issue.record("not ax-insert"); return }
        #expect(o.pid == 42)
        #expect(throws: (any Error).self) { try Command.parse(["post", "ax-insert", "--text", "x"]) }
    }

    @Test func unknownArguments() {
        #expect(throws: (any Error).self) { try Command.parse(["bogus"]) }
        #expect(throws: (any Error).self) { try Command.parse(["watch", "--bogus"]) }
    }
}

struct AttributionTests {
    let hw = ["WindowServer"]

    @Test func sourceStates() {
        #expect(SourceState(rawStateID: 1) == .hidSystem)
        #expect(SourceState(rawStateID: 0) == .combinedSession)
        #expect(SourceState(rawStateID: 77).label == "private(77)")
    }

    @Test func origins() {
        #expect(classifyOrigin(sourcePID: 0, sourceName: "(pid 0)", stateID: 1, hardwareNames: hw) == .hardware)
        #expect(classifyOrigin(sourcePID: 0, sourceName: "(pid 0)", stateID: 5, hardwareNames: hw) == .unknown)
        #expect(classifyOrigin(sourcePID: 300, sourceName: "WindowServer", stateID: 1, hardwareNames: hw) == .hardware)
        #expect(classifyOrigin(sourcePID: 512, sourceName: "Claude", stateID: 1, hardwareNames: hw) == .synthetic)
    }

    func seen(_ msAgo: Double, _ origin: Origin, now: Date, name: String = "x") -> InputSeen {
        InputSeen(at: now.addingTimeInterval(-msAgo / 1000), kind: "keyDown", pid: 1, name: name, origin: origin)
    }

    @Test func guesses() {
        let now = Date()
        #expect(guessCause(now: now, lastHardware: nil, lastSynthetic: nil, windowMs: 500).who == "no-input")
        #expect(guessCause(now: now, lastHardware: seen(100, .hardware, now: now), lastSynthetic: nil,
                           windowMs: 500) == AttributionGuess(who: "you", confidence: "likely"))
        #expect(guessCause(now: now, lastHardware: seen(2000, .hardware, now: now),
                           lastSynthetic: seen(50, .synthetic, now: now, name: "Agent"), windowMs: 500)
                == AttributionGuess(who: "agent:Agent", confidence: "likely"))
        #expect(guessCause(now: now, lastHardware: seen(300, .hardware, now: now),
                           lastSynthetic: seen(50, .synthetic, now: now, name: "Agent"), windowMs: 500)
                == AttributionGuess(who: "agent:Agent", confidence: "unsure"))
        #expect(guessCause(now: now, lastHardware: seen(900, .hardware, now: now), lastSynthetic: nil,
                           windowMs: 500).who == "no-input")
    }

    @Test func ageTexts() {
        let now = Date()
        #expect(ageText(now: now, nil) == "-")
        #expect(ageText(now: now, seen(40, .hardware, now: now)) == "40ms")
        #expect(ageText(now: now, seen(3200, .hardware, now: now)) == "3.2s")
    }
}

struct TallyTests {
    @Test func renderTable() {
        var t = Tally()
        t.add(row: "key  you", column: "session")
        t.add(row: "key  you", column: "session")
        t.add(row: "click  agent", column: "hid")
        let text = t.render(columns: ["hid", "session"], rowHeader: "row")
        let lines = text.split(separator: "\n").map(String.init)
        #expect(lines.count == 4)
        #expect(lines[2].hasPrefix("key  you"))
        #expect(lines[2].hasSuffix("2"))
        #expect(lines[3].contains("1"))
    }

    @Test func clipText() {
        #expect(clip("a\nb") == "a⏎b")
        #expect(clip(String(repeating: "x", count: 50), 10).count == 10)
    }
}
