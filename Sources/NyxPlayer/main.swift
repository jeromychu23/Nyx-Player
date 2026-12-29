import AppKit

signal(SIGPIPE, SIG_IGN)
let application = NSApplication.shared
let delegate = PlayerController()
application.setActivationPolicy(.regular)
application.appearance = NSAppearance(named: .darkAqua)
application.delegate = delegate
application.run()
