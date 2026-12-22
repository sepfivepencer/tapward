import Foundation

/// One kind of agent log: where its files live and how to read a line.
public struct LogSource {
    public let id: String
    public let agent: String
    public let parse: (String, inout ParseContext) -> [TimelineEvent]
    /// Log files changed since the given time.
    public let discover: (Date) -> [URL]

    public init(id: String, agent: String, parse: @escaping (String, inout ParseContext) -> [TimelineEvent],
                discover: @escaping (Date) -> [URL]) {
        self.id = id
        self.agent = agent
        self.parse = parse
        self.discover = discover
    }
}

public enum LogSources {
    static func modified(_ u: URL) -> Date {
        ((try? FileManager.default.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date) ?? .distantPast
    }

    static func jsonl(in dir: URL, since: Date) -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])) ?? []
        return items.filter { $0.pathExtension == "jsonl" && modified($0) >= since }
    }

    /// The logs tapward knows how to read. `home` is a parameter so tests can point it elsewhere.
    public static func standard(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                extraFreefallDirs: [URL] = []) -> [LogSource] {
        let claudeRoot = home.appendingPathComponent(".claude/projects")
        let codexRoot = home.appendingPathComponent(".codex/sessions")
        let freefallDirs = [home.appendingPathComponent(".freefall/runs")] + extraFreefallDirs
        let computerMCP = home.appendingPathComponent(".local/state/computer-mcp/audit.jsonl")

        return [
            LogSource(id: "claude-code", agent: ClaudeCodeParser.agentName, parse: ClaudeCodeParser.parse) { since in
                let projects = (try? FileManager.default.contentsOfDirectory(
                    at: claudeRoot, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
                return projects.flatMap { jsonl(in: $0, since: since) }
            },
            LogSource(id: "codex", agent: CodexParser.agentName, parse: CodexParser.parse) { since in
                // Codex files sit in a folder per day: walk the days from `since` to today.
                let f = DateFormatter()
                f.locale = Locale(identifier: "en_US_POSIX")
                f.dateFormat = "yyyy/MM/dd"
                var out: [URL] = []
                var day = Calendar.current.startOfDay(for: since)
                while day <= Date() {
                    out += jsonl(in: codexRoot.appendingPathComponent(f.string(from: day)), since: since)
                    guard let next = Calendar.current.date(byAdding: .day, value: 1, to: day) else { break }
                    day = next
                }
                return out
            },
            LogSource(id: "freefall", agent: FreefallParser.agentName, parse: FreefallParser.parse) { since in
                freefallDirs.flatMap { jsonl(in: $0, since: since) }
            },
            LogSource(id: "computer-mcp", agent: ComputerMCPParser.agentName, parse: ComputerMCPParser.parse) { since in
                FileManager.default.fileExists(atPath: computerMCP.path) && modified(computerMCP) >= since ? [computerMCP] : []
            },
        ]
    }
}
