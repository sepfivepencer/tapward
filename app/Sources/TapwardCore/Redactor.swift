import CryptoKit
import Foundation

/// Keeps secrets and typed text out of the timeline and out of the files tapward writes.
///
/// The approach follows agent360dev/computerMCP's audit log (MIT): text an agent types is
/// never kept verbatim, only its length and a salted fingerprint, and the salt lives only in
/// memory, so the fingerprint shows that two actions typed the same thing in one run and
/// never what it was.
public enum Redactor {
    private static let salt: [UInt8] = (0..<16).map { _ in UInt8.random(in: .min ... .max) }

    /// "12 字 #a1b2c3d4"
    public static func fingerprint(_ text: String) -> String {
        var h = SHA256()
        h.update(data: Data(salt))
        h.update(data: Data(text.utf8))
        let hex = h.finalize().map { String(format: "%02x", $0) }.joined()
        return "\(text.count) 字 #\(hex.prefix(8))"
    }

    private static func rx(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern)
    }

    /// Patterns for secrets that turn up in commands, URLs and prompts.
    private static let rules: [(NSRegularExpression, String)] = [
        (rx(#"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?(?:-----END [A-Z ]*PRIVATE KEY-----|$)"#), "[私钥]"),
        (rx(#"\b(?:sk|pk|rk)-[A-Za-z0-9_\-]{16,}"#), "[密钥]"),
        (rx(#"\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{20,}|\bgithub_pat_[A-Za-z0-9_]{20,}"#), "[GitHub 令牌]"),
        (rx(#"\bAKIA[0-9A-Z]{16}\b"#), "[AWS 密钥]"),
        (rx(#"\bxox[abposr]-[A-Za-z0-9\-]{10,}"#), "[Slack 令牌]"),
        (rx(#"\bAIza[0-9A-Za-z_\-]{30,}"#), "[Google 密钥]"),
        (rx(#"\beyJ[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}"#), "[JWT]"),
        (rx(#"(?i)\bbearer\s+[A-Za-z0-9._\-+/=]{12,}"#), "Bearer [令牌]"),
        (rx(#"(?i)\b(password|passwd|pwd|secret|token|api[_-]?key|access[_-]?key)(\s*[=:]\s*)("[^"]*"|'[^']*'|\S+)"#), "$1$2[已隐藏]"),
        (rx(#"://[^/\s:@]+:[^/\s@]+@"#), "://[账号]@"),
        (rx(#"\b[A-Za-z0-9+=_\-]{48,}\b"#), "[长串]"),
    ]
    private static let cardLike = rx(#"\b(?:\d[ -]?){12,18}\d\b"#)

    /// Replaces secrets with labels such as [密钥].
    public static func scrub(_ text: String) -> String {
        var s = text
        for (re, template) in rules {
            s = re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: template)
        }
        // Card numbers: only digit runs that pass the Luhn check, so timestamps and ids survive.
        let ns = s as NSString
        var out = ""
        var last = 0
        for m in cardLike.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let digits = ns.substring(with: m.range).filter(\.isNumber)
            guard luhn(digits) else { continue }
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last)) + "[卡号]"
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out
    }

    static func luhn(_ digits: String) -> Bool {
        let d = digits.compactMap(\.wholeNumberValue)
        guard (13...19).contains(d.count) else { return false }
        var sum = 0
        for (i, x) in d.reversed().enumerated() {
            if i % 2 == 1 {
                let y = x * 2
                sum += y > 9 ? y - 9 : y
            } else {
                sum += x
            }
        }
        return sum % 10 == 0
    }

    /// One line, at most `max` characters.
    public static func clip(_ s: String, _ max: Int = 140) -> String {
        let one = s.replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ⏎ ")
            .replacingOccurrences(of: "\t", with: " ")
        let squeezed = one.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        return squeezed.count <= max ? squeezed : String(squeezed.prefix(max - 1)) + "…"
    }

    /// The form every free-text field takes before it reaches the timeline.
    public static func safe(_ s: String, _ max: Int = 140) -> String {
        clip(scrub(s), max)
    }
}
