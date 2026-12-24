import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow, NSWindowDelegate {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    self.contentViewController = flutterViewController
    delegate = self
    title = "墨叶"
    let available = (screen ?? NSScreen.main)?.visibleFrame.size ?? frame.size
    let size = NSSize(width: min(1050, available.width), height: min(755, available.height - 48))
    contentMinSize = NSSize(width: min(930, size.width), height: min(665, size.height))
    setContentSize(size)
    center()

    (NSApp.delegate as? AppDelegate)?.registerDocuments(with: flutterViewController.engine.binaryMessenger)
    RegisterGeneratedPlugins(registry: flutterViewController)

    super.awakeFromNib()
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    // Route the close button through Flutter's cancellable exit request too.
    NSApp.terminate(sender)
    return false
  }
}
