import AppKit

if AgentHookEvent.runCommand(CommandLine.arguments) { exit(0) }

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.setActivationPolicy(.accessory)
application.run()
