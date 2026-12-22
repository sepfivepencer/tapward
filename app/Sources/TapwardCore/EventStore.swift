import CryptoKit
import Foundation

/// tapward's own record: append-only, one JSON object per line, one file per day, owner-only.
///
/// Every line ends with `chain`: the first 16 hex of sha256(previous chain + this line), so a
/// line changed or removed later breaks the chain from there on. The idea comes from
/// agent360dev/computerMCP's audit log (MIT).
///
/// Only events that exist nowhere else are written here (what the sensors saw an agent do, and
/// unclaimed changes). Agents' own logs stay where they are, and your own typing is never written.
public final class EventStore {
    public let directory: URL
    private let lock = NSLock()
    private var currentFile: String?
    private var handle: FileHandle?
    private var lastChain = ""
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
    }

    private func open(_ name: String) throws {
        try? handle?.close()
        let url = directory.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: url.path) {
            lastChain = Self.lastChain(in: url) ?? ""
        } else {
            FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
            lastChain = ""
        }
        let h = try FileHandle(forWritingTo: url)
        try h.seekToEnd()
        handle = h
        currentFile = name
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

    static func lastChain(in url: URL) -> String? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        guard let last = text.split(separator: "\n", omittingEmptySubsequences: true).last else { return nil }
        return split(String(last))?.chain
    }

    public struct Verification: Equatable, Sendable {
        public let lines: Int
        /// The first line whose chain does not match, counted from 1. Nil when the file is intact.
        public let firstBrokenLine: Int?
    }

    /// Recomputes the chain of one day's file.
    public static func verify(_ url: URL) -> Verification {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            return Verification(lines: 0, firstBrokenLine: nil)
        }
        var previous = ""
        var n = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            n += 1
            guard let (body, chain) = split(String(line)), chain == Self.chain(previous: previous, body: body) else {
                return Verification(lines: n, firstBrokenLine: n)
            }
            previous = chain
        }
        return Verification(lines: n, firstBrokenLine: nil)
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
