import Foundation

/// Where one keyboard or mouse event came from.
public enum Origin: String, Codable, Sendable {
    case hardware, synthetic, unknown
}

/// From the spike: a source pid above 0 means a program posted the event (unless it is
/// WindowServer); pid 0 in the HID state is real hardware. The spike's experiments will
/// tell whether this holds for every agent.
public func classifyOrigin(sourcePID: Int32, sourceName: String, stateID: Int64,
                           hardwareNames: Set<String> = ["WindowServer"]) -> Origin {
    if sourcePID > 0 { return hardwareNames.contains(sourceName) ? .hardware : .synthetic }
    if sourcePID == 0 { return stateID == 1 ? .hardware : .unknown }
    return .unknown
}

/// One input event, as the attributor remembers it.
public struct InputSeen: Sendable {
    public let at: Date
    public let origin: Origin
    public let pid: Int32
    public let name: String
    /// The known agent the sending process belongs to, if any.
    public let agent: String?
    /// Set when a program you run (TextExpander, Raycast...) sent it on your behalf.
    public let viaTool: String?

    public init(at: Date, origin: Origin, pid: Int32, name: String, agent: String? = nil, viaTool: String? = nil) {
        self.at = at
        self.origin = origin
        self.pid = pid
        self.name = name
        self.agent = agent
        self.viaTool = viaTool
    }
}

/// An agent's log saying it did something on screen.
public struct Claim: Sendable {
    public let at: Date
    public let agent: String
    public let app: String?
    public let summary: String

    public init(at: Date, agent: String, app: String?, summary: String) {
        self.at = at
        self.agent = agent
        self.app = app
        self.summary = summary
    }
}

public struct Attribution: Equatable, Sendable {
    public let actor: ActorKind
    public let agent: String?
    public let confidence: Confidence
    public let reason: String
}

/// Decides who caused a change on screen by looking at every layer at once:
/// 1. synthetic input just before it: the program that sent it;
/// 2. real hardware input just before it: you;
/// 3. no input, but an agent's log claims a GUI action nearby: that agent
///    (agents that act through accessibility leave no input events at all);
/// 4. nothing: unclaimed.
public struct Attributor: Sendable {
    /// How far back input counts as the cause of a change.
    public var window: TimeInterval = 0.6
    /// A log line may come up to this long before the change it caused...
    public var claimBefore: TimeInterval = 4
    /// ...or this long after it.
    public var claimAfter: TimeInterval = 1.5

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

    /// Any synthetic input or agent claim in the last `seconds` before `now`.
    public func agentActive(near now: Date, seconds: TimeInterval = 30) -> Bool {
        let recent: (Date) -> Bool = { now.timeIntervalSince($0) <= seconds && now.timeIntervalSince($0) >= -2 }
        return claims.contains { recent($0.at) } || inputs.contains { $0.origin != .hardware && $0.viaTool == nil && recent($0.at) }
    }

    public func attribute(at t: Date, app: String?) -> Attribution {
        // Input that came after the change can't have caused it (50 ms of slack for clocks).
        func latest(_ match: (InputSeen) -> Bool) -> InputSeen? {
            inputs.last { match($0) && $0.at <= t.addingTimeInterval(0.05) && t.timeIntervalSince($0.at) <= window }
        }
        let hw = latest { $0.origin == .hardware || $0.viaTool != nil }
        let syn = latest { $0.origin != .hardware && $0.viaTool == nil }
        let claim = claims
            .filter { c in
                let dt = t.timeIntervalSince(c.at)  // positive: the log line came first
                return dt <= claimBefore && dt >= -claimAfter && Self.appMatches(c.app, app)
            }
            .min { abs(t.timeIntervalSince($0.at)) < abs(t.timeIntervalSince($1.at)) }

        if let s = syn, hw.map({ s.at > $0.at }) ?? true {
            return Attribution(actor: .agent, agent: s.agent ?? s.name, confidence: hw == nil ? .likely : .unsure,
                               reason: "\(Self.ago(t, s.at))前有一次由 \(s.name)（pid \(s.pid)）模拟的键鼠输入")
        }
        if let h = hw {
            let via = h.viaTool.map { "（经由 \($0)）" } ?? ""
            return Attribution(actor: .you, agent: nil, confidence: (syn != nil || claim != nil) ? .unsure : .likely,
                               reason: "\(Self.ago(t, h.at))前有一次真实的键鼠输入\(via)")
        }
        if let c = claim {
            return Attribution(actor: .agent, agent: c.agent, confidence: .likely,
                               reason: "没有看到键鼠输入，但 \(c.agent) 的日志在\(Self.ago(t, c.at, signed: true))记了一次界面操作：\(c.summary)")
        }
        return Attribution(actor: .unclaimed, agent: nil, confidence: .unknown,
                           reason: "没有键鼠输入，也没有 agent 认领。可能是 agent 直接用辅助功能操作，也可能是 App 自己在更新")
    }

    static func appMatches(_ a: String?, _ b: String?) -> Bool {
        guard let a = a?.lowercased(), let b = b?.lowercased(), !a.isEmpty, !b.isEmpty else { return true }
        return a == b || a.contains(b) || b.contains(a)
    }

    static func ago(_ t: Date, _ at: Date, signed: Bool = false) -> String {
        let ms = Int((t.timeIntervalSince(at) * 1000).rounded())
        let v = abs(ms)
        let text = v < 1000 ? "\(v) 毫秒" : String(format: "%.1f 秒", Double(v) / 1000)
        if signed { return ms >= 0 ? " \(text)前" : " \(text)后" }
        return " \(text)"
    }
}
