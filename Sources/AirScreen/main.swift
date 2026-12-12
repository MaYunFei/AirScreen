import AppKit

// A receiver or relay can close its pipe while the GUI is writing a command.
signal(SIGPIPE, SIG_IGN)
let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.setActivationPolicy(.accessory)
application.run()
