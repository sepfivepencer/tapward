import Foundation

/// Counts things by row and column, then prints a plain text table.
/// Used for the summary printed on Ctrl-C.
public struct Tally {
    public private(set) var counts: [String: [String: Int]] = [:]
    private var rowOrder: [String] = []

    public init() {}

    public mutating func add(row: String, column: String, by n: Int = 1) {
        if counts[row] == nil {
            counts[row] = [:]
            rowOrder.append(row)
        }
        counts[row]![column, default: 0] += n
    }

    public var isEmpty: Bool { rowOrder.isEmpty }

    public func render(columns: [String], rowHeader: String) -> String {
        let header = [rowHeader] + columns
        var lines: [[String]] = [header]
        for row in rowOrder {
            let c = counts[row] ?? [:]
            lines.append([row] + columns.map { String(c[$0] ?? 0) })
        }
        var widths = Array(repeating: 0, count: header.count)
        for line in lines {
            for (i, cell) in line.enumerated() { widths[i] = max(widths[i], cell.count) }
        }
        func pad(_ s: String, _ w: Int) -> String { s + String(repeating: " ", count: max(0, w - s.count)) }
        var out: [String] = []
        for (n, line) in lines.enumerated() {
            let row = line.enumerated().map { pad($0.element, widths[$0.offset]) }.joined(separator: "  ")
            out.append(String(row.reversed().drop(while: { $0 == " " }).reversed()))
            if n == 0 { out.append(widths.map { String(repeating: "-", count: $0) }.joined(separator: "  ")) }
        }
        return out.joined(separator: "\n")
    }
}

private let clockFormatter: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "HH:mm:ss.SSS"
    return f
}()

/// "HH:mm:ss.SSS" in local time.
public func clockText(_ date: Date) -> String {
    clockFormatter.string(from: date)
}

/// Shorten a string for one log line, and put it on one line.
public func clip(_ s: String, _ max: Int = 40) -> String {
    let one = s.replacingOccurrences(of: "\n", with: "⏎").replacingOccurrences(of: "\t", with: " ")
    if one.count <= max { return one }
    return String(one.prefix(max - 1)) + "…"
}
