import AppKit
import SwiftUI

// tapward                         the app: one window for every agent, plus a menu bar item
// tapward --headless [options]    no window: print the timeline to the terminal
// tapward --snapshot out.png      render the window with demo data to a PNG
let arguments = CommandLine.arguments
if arguments.contains("--headless") {
    Headless.run(arguments)
} else if let i = arguments.firstIndex(of: "--snapshot"), i + 1 < arguments.count {
    Snapshot.render(to: arguments[i + 1])
} else {
    TapwardApp.main()
}
