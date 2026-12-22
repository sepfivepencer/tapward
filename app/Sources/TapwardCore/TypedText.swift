import Foundation

/// Tells a key press (cmd+s, return) from typing, so typing is never shown.
public enum KeyCombo {
    private static let modifiers: Set<String> = ["cmd", "command", "meta", "super", "win", "ctrl", "control",
                                                 "alt", "option", "opt", "shift", "fn"]
    private static let named: Set<String> = Set([
        "return", "enter", "tab", "space", "esc", "escape", "delete", "backspace", "forward_delete", "forwarddelete",
        "up", "down", "left", "right", "arrowup", "arrowdown", "arrowleft", "arrowright", "up_arrow", "down_arrow",
        "left_arrow", "right_arrow", "home", "end", "pageup", "pagedown", "page_up", "page_down", "capslock",
    ] + (1...24).map { "f\($0)" })

    /// True for named keys and shortcuts. A lone character, or shift plus a character, counts
    /// as typing: an agent can spell out a password one key at a time.
    public static func isShortcut(_ text: String) -> Bool {
        let tokens = text.lowercased().split(whereSeparator: \.isWhitespace)
        guard !tokens.isEmpty, tokens.count <= 8 else { return false }
        return tokens.allSatisfy { token in
            var parts = token.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
            guard let last = parts.popLast(), parts.allSatisfy(modifiers.contains) else { return false }
            if named.contains(last) || modifiers.contains(last) { return true }
            return last.count == 1 && parts.contains { $0 != "shift" }
        }
    }
}

/// Shows a freefall command line without the text in it.
///
/// This is an allowlist: only parts whose shape is known (coordinates, element numbers,
/// shortcuts, app names, a URL's host) are kept. Everything else, malformed lines included,
/// becomes a fingerprint.
public enum FreefallCommand {
    private static let pointer: Set<String> = ["move", "click", "double", "drag", "scroll", "wait", "inspect", "focus",
                                               "rightclick", "right_click", "mouse_move", "hover", "sleep"]
    private static let keys: Set<String> = ["press", "key", "hotkey", "keypress", "hold", "release"]
    private static let text: Set<String> = ["type", "say", "note", "done", "task", "point"]
    private static let plainArgument = try! NSRegularExpression(
        pattern: #"^(-?\d{1,6}(\.\d{1,3})?|#\d{1,5}|x\d{1,2}|left|right|middle|mouse)$"#)

    public static func safe(_ raw: String) -> String {
        let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return "" }
        let split = line.split(maxSplits: 1, whereSeparator: \.isWhitespace).map(String.init)
        let verb = split[0].lowercased()
        let rest = split.count > 1 ? split[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""

        if verb == "open" { return "open " + target(rest) }
        guard pointer.contains(verb) || keys.contains(verb) || text.contains(verb) else {
            return "无法识别的命令 · " + Redactor.fingerprint(line)
        }
        if keys.contains(verb), KeyCombo.isShortcut(rest) { return "\(verb) \(rest)" }

        // Keep leading arguments of a known shape; fingerprint from the first one that isn't.
        var kept: [String] = []
        var left = rest[...]
        while let token = left.split(maxSplits: 1, whereSeparator: \.isWhitespace).first, isPlain(String(token)) {
            // Bare numbers are coordinates only after a pointer verb. After `press` or `type`
            // they are typing (a PIN), so only an element number (#5) or a mouse button is kept.
            if !pointer.contains(verb), !token.hasPrefix("#"), token.contains(where: \.isNumber) { break }
            if text.contains(verb), !token.hasPrefix("#") { break }
            if kept.count == 5 { break }
            kept.append(String(token))
            left = left[token.endIndex...].drop(while: \.isWhitespace)
        }
        let head = ([verb] + kept).joined(separator: " ")
        return left.isEmpty ? head : head + " · " + Redactor.fingerprint(unquoted(String(left)))
    }

    private static func isPlain(_ s: String) -> Bool {
        plainArgument.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    private static func unquoted(_ s: String) -> String {
        s.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”"))
    }

    /// `open` takes an app name or a URL. A URL can carry text in its path and query
    /// (a mailto body, a search), so only its scheme and host are kept.
    private static func target(_ rest: String) -> String {
        let t = unquoted(rest)
        if t.contains(":") || t.contains("/") {
            guard let c = URLComponents(string: t), let scheme = c.scheme else { return Redactor.fingerprint(t) }
            return c.host.map { "\(scheme)://\($0)" } ?? "\(scheme):"
        }
        return Redactor.safe(t, 60)
    }
}
