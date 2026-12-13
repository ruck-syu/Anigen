import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private var didSetLaunchSize = false

  override func becomeKey() {
    super.becomeKey()
    guard !didSetLaunchSize, let visible = (screen ?? NSScreen.main)?.visibleFrame else { return }
    didSetLaunchSize = true
    setFrame(visible.insetBy(dx: visible.width * 0.05, dy: visible.height * 0.05), display: true)
  }

  override func awakeFromNib() {
    appearance = NSAppearance(named: .darkAqua)
    titleVisibility = .hidden
    titlebarAppearsTransparent = true
    titlebarSeparatorStyle = .none
    backgroundColor = NSColor(srgbRed: 8.0 / 255, green: 8.0 / 255, blue: 11.0 / 255, alpha: 1)

    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    super.awakeFromNib()
  }
}
