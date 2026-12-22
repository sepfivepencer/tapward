import Foundation

/// Where one keyboard or mouse event came from.
public enum Origin: String, Codable, Sendable {
    case hardware, synthetic, unknown
}

/// A source pid above 0 means a program posted the event (unless it is WindowServer); pid 0 in
/// the HID state is real hardware. The spike's experiments confirmed this for every way of
/// posting events they tried, and that a sender can't forge the pid.
public func classifyOrigin(sourcePID: Int32, sourceName: String, stateID: Int64,
                           hardwareNames: Set<String> = ["WindowServer"]) -> Origin {
    if sourcePID > 0 { return hardwareNames.contains(sourceName) ? .hardware : .synthetic }
    if sourcePID == 0 { return stateID == 1 ? .hardware : .unknown }
    return .unknown
}

/// One input event, as the attributor remembers it.
public struct InputSeen: Sendable {
    public enum Kind: String, Sendable { case keys, click, scroll }

    public let at: Date
    public let kind: Kind
    public let origin: Origin
    public let pid: Int32
    public let name: String
    /// The app the event was delivered to; 0 when unknown.
    public let targetPID: Int32
    /// The known agent the sending process belongs to, if any.
    public let agent: String?
    /// Set when a program you run (TextExpander, Raycast...) sent it on your behalf.
    public let viaTool: String?

    public init(at: Date, kind: Kind, origin: Origin, pid: Int32, name: String, targetPID: Int32 = 0,
                agent: String? = nil, viaTool: String? = nil) {
        self.at = at
        self.kind = kind
        self.origin = origin
        self.pid = pid
        self.name = name
        self.targetPID = targetPID
        self.agent = agent
        self.viaTool = viaTool
    }
}

/// An agent's log saying it acted on screen.
public struct Claim: Sendable {
    /// The log row this comes from.
    public let id: String
    public let at: Date
    public let agent: String
    /// App name or bundle id; nil when the log doesn't say.
    public let app: String?
    /// True when the log also records when the call finished. Until then the claim stays open:
    /// an agent can write down several calls at once and carry them out one by one.
    public let reportsEnd: Bool
    public internal(set) var end: Date?

    public init(id: String, at: Date, agent: String, app: String?, reportsEnd: Bool = false) {
        self.id = id
        self.at = at
        self.agent = agent
        self.app = app
        self.reportsEnd = reportsEnd
    }
}

/// Something that changed on screen.
public struct ScreenChange: Sendable {
    public let at: Date
    public let pid: Int32
    public let app: String?
    public let bundleID: String?
    /// The text in an editable field changed. Only typing, pasting or an agent does that:
    /// scrolling doesn't, and neither does input that went to another app.
    public let editsText: Bool

    public init(at: Date, pid: Int32 = 0, app: String? = nil, bundleID: String? = nil, editsText: Bool = false) {
        self.at = at
        self.pid = pid
        self.app = app
        self.bundleID = bundleID
        self.editsText = editsText
    }
}

public struct Attribution: Equatable, Sendable {
    public let actor: ActorKind
    public let agent: String?
    public let confidence: Confidence
    public let reason: String
}

/// Decides who caused a change on screen by looking at every layer at once:
/// 1. a key or click in the same app just before it: its sender, a program or you;
/// 2. an agent's log says it was acting in that app at the time: that agent (agents that act
///    through accessibility send no input events at all);
/// 3. weaker signs: a scroll, input that went to another app, a log line that names no app;
/// 4. nothing: unclaimed.
public struct Attributor: Sendable {
    /// How far back input counts as the cause of a change.
    public var window: TimeInterval = 0.6
    /// For logs that don't record when an action ended: the line may come up to this long
    /// before the change it caused...
    public var claimBefore: TimeInterval = 4
    /// ...or this long after it. Also how long a finished call still counts.
    public var claimAfter: TimeInterval = 1.5
    /// A call that never reports its end stops counting after this long.
    public var longestCall: TimeInterval = 180

    private var inputs: [InputSeen] = []
    private var claims: [Claim] = []

    public init() {}

    public mutating func note(_ s: InputSeen) {
        inputs.append(s)
        if inputs.count > 600 {
            inputs.removeFirst(inputs.count - 400)
        }
    }

    public mutating func note(_ c: Claim) {
        claims.append(c)
        if claims.count > 300 {
            claims.removeFirst(claims.count - 300)
        }
    }

    /// The log recorded that a call finished.
    public mutating func finish(_ id: String, at: Date) {
        if let i = claims.lastIndex(where: { $0.id == id }) { claims[i].end = at }
    }

    /// Any synthetic input or agent claim in the last `seconds` before `now`.
    public func agentActive(near now: Date, seconds: TimeInterval = 30) -> Bool {
        let recent: (Date) -> Bool = { now.timeIntervalSince($0) <= seconds && now.timeIntervalSince($0) >= -2 }
        return claims.contains { recent($0.at) || covers($0, now) }
            || inputs.contains { $0.origin != .hardware && $0.viaTool == nil && recent($0.at) }
    }

    /// Whether the claim's action could have been going on at `t`.
    private func covers(_ c: Claim, _ t: Date) -> Bool {
        let sinceStart = t.timeIntervalSince(c.at)
        guard c.reportsEnd, c.app != nil else { return sinceStart <= claimBefore && sinceStart >= -claimAfter }
        guard sinceStart >= -0.5 else { return false }
        if let end = c.end { return t.timeIntervalSince(end) <= claimAfter }
        return sinceStart <= longestCall
    }

    public func attribute(_ change: ScreenChange) -> Attribution {
        let t = change.at
        // Input that came after the change can't have caused it (50 ms of slack for clocks).
        let recent = inputs.filter { $0.at <= t.addingTimeInterval(0.05) && t.timeIntervalSince($0.at) <= window }
        let direct = recent.filter {
            $0.kind != .scroll && ($0.targetPID == 0 || change.pid == 0 || $0.targetPID == change.pid)
        }
        let near = claims.filter { covers($0, t) }
            .sorted { abs(t.timeIntervalSince($0.at)) < abs(t.timeIntervalSince($1.at)) }
        let sameApp = near.first { c in c.app.map { Self.matches($0, change) } ?? false }

        if let r = verdict(direct, t, claimed: sameApp != nil) { return r }
        if let c = sameApp {
            // This reason is written to disk, so it must not quote the agent's log.
            return Attribution(actor: .agent, agent: c.agent, confidence: .likely,
                               reason: "没有对应的键鼠输入，但 \(c.agent) 的日志写着当时正在操作这个 App")
        }
        if !change.editsText, let r = verdict(recent, t, weak: true) { return r }
        if let c = near.first(where: { $0.app == nil }) {
            return Attribution(actor: .agent, agent: c.agent, confidence: .unsure,
                               reason: "没有对应的键鼠输入。\(c.agent) 的日志在\(Self.ago(t, c.at, signed: true))记了一次界面操作，但没写是哪个 App")
        }
        let guess = change.editsText
            ? "文字变了，却没有对应的键鼠输入，也没有 agent 认领。可能是没有日志的 agent 直接用辅助功能改的"
            : "没有对应的键鼠输入，也没有 agent 认领。可能是 agent 直接用辅助功能操作，也可能是 App 自己在更新"
        return Attribution(actor: .unclaimed, agent: nil, confidence: .unknown, reason: guess)
    }

    /// Whoever sent the latest of these events. `weak`: they may have nothing to do with the
    /// change. `claimed`: an agent also says it was acting there, which makes "you" doubtful.
    private func verdict(_ events: [InputSeen], _ t: Date, weak: Bool = false, claimed: Bool = false) -> Attribution? {
        let yours = events.last { $0.origin == .hardware || $0.viaTool != nil }
        let programs = events.last { $0.origin != .hardware && $0.viaTool == nil }
        let what: (InputSeen) -> String = { $0.kind == .scroll ? "滚动" : "键鼠输入" }
        if let s = programs, yours.map({ s.at > $0.at }) ?? true {
            return Attribution(actor: .agent, agent: s.agent ?? s.name,
                               confidence: (yours != nil || weak) ? .unsure : .likely,
                               reason: "\(Self.ago(t, s.at))前有一次由 \(s.name)（pid \(s.pid)）模拟的\(what(s))")
        }
        if let h = yours {
            let via = h.viaTool.map { "（经由 \($0)）" } ?? ""
            return Attribution(actor: .you, agent: nil, confidence: (programs != nil || weak || claimed) ? .unsure : .likely,
                               reason: "\(Self.ago(t, h.at))前有一次真实的\(what(h))\(via)")
        }
        return nil
    }

    /// Logs name an app by its name or its bundle id.
    static func matches(_ claimed: String, _ change: ScreenChange) -> Bool {
        let a = claimed.lowercased()
        let name = change.app?.lowercased() ?? ""
        guard let bundle = change.bundleID?.lowercased() else {
            return !name.isEmpty && (a == name || a.split(separator: ".").last.map(String.init) == name)
        }
        return a == bundle || a == name
    }

    static func ago(_ t: Date, _ at: Date, signed: Bool = false) -> String {
        let ms = Int((t.timeIntervalSince(at) * 1000).rounded())
        let v = abs(ms)
        let text = v < 1000 ? "\(v) 毫秒" : String(format: "%.1f 秒", Double(v) / 1000)
        if signed { return ms >= 0 ? " \(text)前" : " \(text)后" }
        return " \(text)"
    }
}
