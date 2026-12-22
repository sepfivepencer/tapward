import Foundation

/// Reads only the lines added to a file since the last call, keeping an unfinished
/// last line until its newline arrives.
public final class FileTailer {
    private var offsets: [String: UInt64] = [:]
    private var partial: [String: Data] = [:]
    /// On first sight a file is read from the start, or from this many bytes before its end.
    public var maxInitialBytes: UInt64 = 16_000_000

    public init() {}

    public func knows(_ url: URL) -> Bool {
        offsets[url.path] != nil
    }

    public func readNewLines(_ url: URL) -> [String] {
        let path = url.path
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = (attrs[.size] as? NSNumber)?.uint64Value else { return [] }
        var dropFirstLine = false
        if offsets[path] == nil {
            if size > maxInitialBytes {
                offsets[path] = size - maxInitialBytes
                dropFirstLine = true  // it starts mid-line
            } else {
                offsets[path] = 0
            }
        }
        var offset = offsets[path] ?? 0
        if size < offset {  // truncated or replaced
            offset = 0
            partial[path] = nil
        }
        guard size > offset, let handle = try? FileHandle(forReadingFrom: url) else {
            offsets[path] = offset
            return []
        }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: offset)) != nil else { return [] }
        let data = (try? handle.read(upToCount: Int(size - offset))) ?? Data()
        offsets[path] = offset + UInt64(data.count)

        let buffer = (partial[path] ?? Data()) + data
        let pieces = buffer.split(separator: 0x0A, omittingEmptySubsequences: false)
        var lines: [String] = []
        for piece in pieces.dropLast() where !piece.isEmpty {
            lines.append(String(decoding: piece, as: UTF8.self))
        }
        if let last = pieces.last, !last.isEmpty {
            partial[path] = Data(last)
        } else {
            partial[path] = nil
        }
        if dropFirstLine, !lines.isEmpty {
            lines.removeFirst()
        }
        return lines
    }
}
