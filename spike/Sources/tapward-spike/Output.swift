import Foundation

/// Prints either readable lines or one JSON object per line (--json).
final class Output {
    let json: Bool

    init(json: Bool) { self.json = json }

    /// fields must hold only String, Int, Double, Bool or NSNull values.
    func emit(_ fields: [String: Any], human: @autoclosure () -> String) {
        if json {
            guard JSONSerialization.isValidJSONObject(fields),
                  let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]),
                  let line = String(data: data, encoding: .utf8) else {
                print("{\"error\":\"could not encode event\"}")
                return
            }
            print(line)
        } else {
            print(human())
        }
    }

    /// Notes about the run itself (permissions, start, stop). Go to stderr in
    /// JSON mode so the JSON stream stays clean.
    func note(_ text: String) {
        if json {
            fputs(text + "\n", stderr)
        } else {
            print(text)
        }
    }
}
