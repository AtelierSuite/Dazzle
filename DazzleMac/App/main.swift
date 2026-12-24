import AppKit

let delegate = AppDelegate()
Application.shared.delegate = delegate
_ = DocumentController()
_ = NSApplicationMain(CommandLine.argc, CommandLine.unsafeArgv)
