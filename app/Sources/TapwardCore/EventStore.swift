import CryptoKit
import Foundation

/// tapward's own record: append-only, one JSON object per line, one file per day, owner-only.
///
/// Every line ends with `chain`: the first 16 hex of sha256(previous chain + this line), so a
/// line changed or removed later breaks the chain from there on. Lines cut from the end leave
/// a valid chain, so a small `.anchor` file next to each day's file holds the line count and
/// the last chain value. Both ideas come from agent360dev/computerMCP's audit log (MIT).
///
/// This catches damage and casual edits. It can't stop a program running as you that rewrites
/// the record and the anchor together.
///
/// Only events that exist nowhere else are written here (what the sensors saw an agent do, and
/// unclaimed changes). Agents' own logs stay where they are, and your own typing is never written.
public final class EventStore {
    public let directory: URL
    private let lock = NSLock()
    private var currentFile: String?
    private var handle: FileHandle?
    private var anchorHandle: FileHandle?
    private var lastChain = ""
    private var lineCount = 0
    private let encoder: JSONEncoder

    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { dec in
            let s = try dec.singleValueContainer().decode(String.self)
            guard let date = EventStore.iso.date(from: s) else {
                throw DecodingError.dataCorrupted(.init(codingPath: dec.codingPath, debugDescription: "bad date \(s)"))
            }
            return date
        }
        return d
    }()
    private static let dayFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    private static let suffix = try! NSRegularExpression(pattern: #",\"chain\":\"([0-9a-f]{16})\"\}$"#)

    public init(directory: URL) throws {
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, enc in
            var c = enc.singleValueContainer()
            try c.encode(EventStore.iso.string(from: date))
        }
    }

    deinit {
        try? handle?.close()
        try? anchorHandle?.close()
    }

    public static func fileName(for date: Date) -> String {
        dayFormat.string(from: date) + ".jsonl"
    }

    public func append(_ event: TimelineEvent, now: Date = Date()) throws {
        lock.lock()
        defer { lock.unlock() }
        let name = Self.fileName(for: now)
        if name != currentFile { try open(name) }
        let body = String(decoding: try encoder.encode(event), as: UTF8.self)
        let chain = Self.chain(previous: lastChain, body: body)
        let line = String(body.dropLast()) + ",\"chain\":\"\(chain)\"}\n"
        try handle?.write(contentsOf: Data(line.utf8))
        lastChain = chain
        lineCount += 1
        // Always the same length, so it is overwritten in place. Written after the line: a crash
        // in between leaves the anchor one line behind, which verify accepts.
        try anchorHandle?.seek(toOffset: 0)
        try anchorHandle?.write(contentsOf: Data(Anchor(lines: lineCount, chain: chain).text.utf8))
    }

    private func open(_ name: String) throws {
        try? handle?.close()
        try? anchorHandle?.close()
        let url = directory.appendingPathComponent(name)
        let anchorURL = Self.anchorURL(for: url)
        let lines = Self.lines(of: url)
        lineCount = lines.count
        lastChain = lines.last.flatMap { Self.split($0)?.chain } ?? ""
        if let anchor = Anchor(contentsOf: anchorURL), !anchor.matches(lines) {
            // The end was cut or rewritten while tapward was not running. Continue from the
            // missing line, so the gap stays visible in the chain instead of being papered over.
            lastChain = anchor.chain
        }
        for u in [url, anchorURL] where !FileManager.default.fileExists(atPath: u.path) {
            FileManager.default.createFile(atPath: u.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        let h = try FileHandle(forWritingTo: url)
        try h.seekToEnd()
        handle = h
        anchorHandle = try FileHandle(forWritingTo: anchorURL)
        currentFile = name
    }

    /// How many lines a day's file should have, and the chain value of the last one.
    struct Anchor {
        let lines: Int
        let chain: String

        init(lines: Int, chain: String) {
            self.lines = lines
            self.chain = chain
        }

        init?(contentsOf url: URL) {
            guard let parts = (try? String(contentsOf: url, encoding: .utf8))?.split(whereSeparator: \.isWhitespace),
                  parts.count == 2, let n = Int(parts[0]), n > 0, parts[1].count == 16 else { return nil }
            lines = n
            chain = String(parts[1])
        }

        var text: String { String(format: "%010d ", lines) + chain + "\n" }

        func matches(_ stored: [String]) -> Bool {
            stored.count >= lines && EventStore.split(stored[lines - 1])?.chain == chain
        }
    }

    static func anchorURL(for file: URL) -> URL {
        file.deletingPathExtension().appendingPathExtension("anchor")
    }

    static func lines(of url: URL) -> [String] {
        ((try? String(contentsOf: url, encoding: .utf8)) ?? "")
            .split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    }

    static func chain(previous: String, body: String) -> String {
        SHA256.hash(data: Data((previous + body).utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// A stored line split back into the JSON that was hashed and its chain value.
    static func split(_ line: String) -> (body: String, chain: String)? {
        let ns = line as NSString
        guard let m = suffix.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (ns.substring(to: m.range.location) + "}", ns.substring(with: m.range(at: 1)))
    }

    public struct Verification: Equatable, Sendable {
        public let lines: Int
        /// The first line whose chain does not match, counted from 1.
        public let firstBrokenLine: Int?
        /// Lines cut from the end, according to the anchor.
        public let missingLines: Int
        /// Without an anchor, lines cut from the end can't be noticed.
        public let hasAnchor: Bool

        public var intact: Bool { firstBrokenLine == nil && missingLines == 0 && hasAnchor }
    }

    /// Recomputes the chain of one day's file and compares its end with the anchor.
    public static func verify(_ url: URL) -> Verification {
        let stored = lines(of: url)
        let anchor = Anchor(contentsOf: anchorURL(for: url))
        var broken: Int?
        var previous = ""
        for (i, line) in stored.enumerated() {
            guard let (body, chain) = split(line), chain == Self.chain(previous: previous, body: body) else {
                broken = i + 1
                break
            }
            previous = chain
        }
        let missing = max(0, (anchor?.lines ?? 0) - stored.count)
        if broken == nil, missing == 0, let anchor, !anchor.matches(stored) {
            broken = anchor.lines  // the end was rewritten with a chain of its own
        }
        return Verification(lines: stored.count, firstBrokenLine: broken, missingLines: missing, hasAnchor: anchor != nil)
    }

    /// Events from the last `days` files, oldest first.
    public func load(days: Int = 2, now: Date = Date()) -> [TimelineEvent] {
        var out: [TimelineEvent] = []
        for i in stride(from: days - 1, through: 0, by: -1) {
            let url = directory.appendingPathComponent(Self.fileName(for: now.addingTimeInterval(-Double(i) * 86_400)))
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
                guard let (body, _) = Self.split(String(line)),
                      let e = try? Self.decoder.decode(TimelineEvent.self, from: Data(body.utf8)) else { continue }
                out.append(e)
            }
        }
        return out
    }
}
