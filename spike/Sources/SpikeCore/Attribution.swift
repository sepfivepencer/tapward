import Foundation

/// The kCGEventSourceStateID field of an event, in words.
/// 1 = HID system state (what real hardware uses, but agents can use it too),
/// 0 = combined session state, anything else = a private event source.
public enum SourceState: Equatable {
    case hidSystem
    case combinedSession
    case privateSource(Int64)

    public init(rawStateID: Int64) {
        switch rawStateID {
        case 1: self = .hidSystem
        case 0: self = .combinedSession
        default: self = .privateSource(rawStateID)
        }
    }

    public var label: String {
        switch self {
        case .hidSystem: return "hid"
        case .combinedSession: return "combined"
        case .privateSource(let id): return "private(\(id))"
        }
    }
}

/// Our guess about where one input event came from.
public enum Origin: String, Equatable {
    case hardware, synthetic, unknown
}

/// Guess whether an event came from real hardware or was posted by a program.
/// This is exactly what the spike has to check on a real Mac: the rule below is
/// a starting point, not a fact. Use --hardware-names if your own typing shows
/// a different source name.
public func classifyOrigin(sourcePID: Int32, sourceName: String, stateID: Int64,
                           hardwareNames: [String]) -> Origin {
    if sourcePID > 0 {
        return hardwareNames.contains(sourceName) ? .hardware : .synthetic
    }
    if sourcePID == 0 {
        return SourceState(rawStateID: stateID) == .hidSystem ? .hardware : .unknown
    }
    return .unknown
}

/// The last input event we saw of one kind (hardware or synthetic).
public struct InputSeen: Equatable {
    public let at: Date
    public let kind: String
    public let pid: Int32
    public let name: String
    public let origin: Origin

    public init(at: Date, kind: String, pid: Int32, name: String, origin: Origin) {
        self.at = at
        self.kind = kind
        self.pid = pid
        self.name = name
        self.origin = origin
    }
}

/// Who probably caused a UI change.
public struct AttributionGuess: Equatable {
    /// "you", "agent:<process name>" or "no-input"
    public let who: String
    /// "likely", "unsure" or "unknown"
    public let confidence: String

    public init(who: String, confidence: String) {
        self.who = who
        self.confidence = confidence
    }

    public var label: String { "\(who) (\(confidence))" }
}

/// Fallback attribution: look at what input happened just before a UI change.
/// - Only real hardware input recently: probably you.
/// - Only synthetic input recently: probably that process.
/// - Both: whichever came last, but unsure.
/// - Neither: the change came without input the tap could see (an AX action,
///   an event posted straight to the app, or the app updating itself).
public func guessCause(now: Date, lastHardware: InputSeen?, lastSynthetic: InputSeen?,
                       windowMs: Int) -> AttributionGuess {
    let window = Double(windowMs) / 1000.0
    func recent(_ s: InputSeen?) -> InputSeen? {
        guard let s = s else { return nil }
        let age = now.timeIntervalSince(s.at)
        return (age >= 0 && age <= window) ? s : nil
    }
    let hw = recent(lastHardware)
    let syn = recent(lastSynthetic)
    switch (hw, syn) {
    case (nil, nil):
        return AttributionGuess(who: "no-input", confidence: "unknown")
    case (.some, nil):
        return AttributionGuess(who: "you", confidence: "likely")
    case (nil, .some(let s)):
        return AttributionGuess(who: "agent:\(s.name)", confidence: "likely")
    case (.some(let h), .some(let s)):
        if s.at > h.at {
            return AttributionGuess(who: "agent:\(s.name)", confidence: "unsure")
        }
        return AttributionGuess(who: "you", confidence: "unsure")
    }
}

/// Age of a past event as short text, like "40ms" or "3.2s", or "-" if none.
public func ageText(now: Date, _ seen: InputSeen?) -> String {
    guard let seen = seen else { return "-" }
    let ms = Int((now.timeIntervalSince(seen.at) * 1000).rounded())
    if ms < 1000 { return "\(ms)ms" }
    if ms < 60_000 { return String(format: "%.1fs", Double(ms) / 1000) }
    return "\(ms / 60_000)m"
}
