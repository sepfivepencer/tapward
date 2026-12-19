import Foundation
import SpikeCore

// Print each line right away, also when piped into `tee`.
setvbuf(stdout, nil, _IOLBF, 0)

let command: Command
do {
    command = try Command.parse(Array(CommandLine.arguments.dropFirst()))
} catch {
    fputs("error: \(error)\n\n\(Command.usage)\n", stderr)
    exit(2)
}

switch command {
case .help:
    print(Command.usage)
case .check:
    Permissions.report()
case .watch(let options):
    let watcher = Watcher(options: options)
    watcher.run()
case .postType(let options):
    Poster.type(options)
case .postAXInsert(let options):
    Poster.axInsert(options)
}
