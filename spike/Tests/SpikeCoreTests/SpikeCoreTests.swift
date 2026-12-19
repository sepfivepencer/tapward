import XCTest
@testable import SpikeCore

final class OptionsTests: XCTestCase {
    func testNoArgsIsHelp() throws {
        XCTAssertEqual(try Command.parse([]), .help)
    }

    func testWatchDefaults() throws {
        guard case .watch(let o) = try Command.parse(["watch"]) else { return XCTFail("not watch") }
        XCTAssertEqual(o.taps, [.session])
        XCTAssertFalse(o.showKeys)
        XCTAssertEqual(o.windowMs, 500)
        XCTAssertEqual(o.hardwareNames, ["WindowServer"])
    }

    func testWatchFlags() throws {
        let args = ["watch", "--app", "TextEdit", "--tap", "all", "--keys", "--json", "--window", "800",
                    "--hardware-names", "WindowServer, hidd"]
        guard case .watch(let o) = try Command.parse(args) else { return XCTFail("not watch") }
        XCTAssertEqual(o.appName, "TextEdit")
        XCTAssertEqual(o.taps, [.hid, .session, .annotated])
        XCTAssertTrue(o.showKeys)
        XCTAssertTrue(o.json)
        XCTAssertEqual(o.windowMs, 800)
        XCTAssertEqual(o.hardwareNames, ["WindowServer", "hidd"])
    }

    func testTapList() throws {
        XCTAssertEqual(try Command.parseTaps("hid,session,hid"), [.hid, .session])
        XCTAssertThrowsError(try Command.parseTaps("nope"))
    }

    func testWatchRejectsBoth() {
        XCTAssertThrowsError(try Command.parse(["watch", "--app", "A", "--pid", "3"]))
        XCTAssertThrowsError(try Command.parse(["watch", "--no-tap"]))
    }

    func testPostType() throws {
        let args = ["post", "type", "--text", "hi", "--to-app", "TextEdit", "--private-source", "--spoof-pid", "0"]
        guard case .postType(let o) = try Command.parse(args) else { return XCTFail("not post type") }
        XCTAssertEqual(o.text, "hi")
        XCTAssertEqual(o.toApp, "TextEdit")
        XCTAssertTrue(o.privateSource)
        XCTAssertEqual(o.spoofPID, 0)
        XCTAssertEqual(o.level, .hid)
    }

    func testPostTypeNeedsText() {
        XCTAssertThrowsError(try Command.parse(["post", "type"]))
        XCTAssertThrowsError(try Command.parse(["post", "type", "--text", "a", "--level", "annotated"]))
    }

    func testAXInsert() throws {
        guard case .postAXInsert(let o) = try Command.parse(["post", "ax-insert", "--pid", "42", "--text", "x"])
        else { return XCTFail("not ax-insert") }
        XCTAssertEqual(o.pid, 42)
        XCTAssertThrowsError(try Command.parse(["post", "ax-insert", "--text", "x"]))
    }

    func testUnknown() {
        XCTAssertThrowsError(try Command.parse(["bogus"]))
        XCTAssertThrowsError(try Command.parse(["watch", "--bogus"]))
    }
}

final class AttributionTests: XCTestCase {
    let hw = ["WindowServer"]

    func testSourceState() {
        XCTAssertEqual(SourceState(rawStateID: 1), .hidSystem)
        XCTAssertEqual(SourceState(rawStateID: 0), .combinedSession)
        XCTAssertEqual(SourceState(rawStateID: 77).label, "private(77)")
    }

    func testOrigin() {
        XCTAssertEqual(classifyOrigin(sourcePID: 0, sourceName: "(pid 0)", stateID: 1, hardwareNames: hw), .hardware)
        XCTAssertEqual(classifyOrigin(sourcePID: 0, sourceName: "(pid 0)", stateID: 5, hardwareNames: hw), .unknown)
        XCTAssertEqual(classifyOrigin(sourcePID: 300, sourceName: "WindowServer", stateID: 1, hardwareNames: hw), .hardware)
        XCTAssertEqual(classifyOrigin(sourcePID: 512, sourceName: "Claude", stateID: 1, hardwareNames: hw), .synthetic)
    }

    func seen(_ msAgo: Double, _ origin: Origin, now: Date, name: String = "x") -> InputSeen {
        InputSeen(at: now.addingTimeInterval(-msAgo / 1000), kind: "keyDown", pid: 1, name: name, origin: origin)
    }

    func testGuess() {
        let now = Date()
        XCTAssertEqual(guessCause(now: now, lastHardware: nil, lastSynthetic: nil, windowMs: 500).who, "no-input")
        XCTAssertEqual(guessCause(now: now, lastHardware: seen(100, .hardware, now: now), lastSynthetic: nil,
                                  windowMs: 500), AttributionGuess(who: "you", confidence: "likely"))
        XCTAssertEqual(guessCause(now: now, lastHardware: seen(2000, .hardware, now: now),
                                  lastSynthetic: seen(50, .synthetic, now: now, name: "Agent"), windowMs: 500),
                       AttributionGuess(who: "agent:Agent", confidence: "likely"))
        XCTAssertEqual(guessCause(now: now, lastHardware: seen(300, .hardware, now: now),
                                  lastSynthetic: seen(50, .synthetic, now: now, name: "Agent"), windowMs: 500),
                       AttributionGuess(who: "agent:Agent", confidence: "unsure"))
        XCTAssertEqual(guessCause(now: now, lastHardware: seen(900, .hardware, now: now), lastSynthetic: nil,
                                  windowMs: 500).who, "no-input")
    }

    func testAgeText() {
        let now = Date()
        XCTAssertEqual(ageText(now: now, nil), "-")
        XCTAssertEqual(ageText(now: now, seen(40, .hardware, now: now)), "40ms")
        XCTAssertEqual(ageText(now: now, seen(3200, .hardware, now: now)), "3.2s")
    }
}

final class TallyTests: XCTestCase {
    func testRender() {
        var t = Tally()
        t.add(row: "key  you", column: "session")
        t.add(row: "key  you", column: "session")
        t.add(row: "click  agent", column: "hid")
        let text = t.render(columns: ["hid", "session"], rowHeader: "row")
        let lines = text.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 4)
        XCTAssertTrue(lines[2].hasPrefix("key  you"))
        XCTAssertTrue(lines[2].hasSuffix("2"))
        XCTAssertTrue(lines[3].contains("1"))
    }

    func testClip() {
        XCTAssertEqual(clip("a\nb"), "a⏎b")
        XCTAssertEqual(clip(String(repeating: "x", count: 50), 10).count, 10)
    }
}
