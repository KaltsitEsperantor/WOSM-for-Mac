import AppKit
import WOSMCore

// WOSM entry point. The macOS port launches the AppKit application; a headless
// CLI (help/import/convert) is dispatched before NSApplication starts.
if let cliExit = CLIHandler.runIfRequested(arguments: CommandLine.arguments) {
    exit(cliExit)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
