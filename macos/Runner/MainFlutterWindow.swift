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

  // A transparent title bar stops macOS acting on title bar double-clicks, so
  // do what System Settings › Desktop & Dock says ("Double-click a window's
  // title bar to") ourselves. Double-clicks on the window buttons pass through.
  override func sendEvent(_ event: NSEvent) {
    if event.type == .leftMouseUp, event.clickCount == 2,
       event.locationInWindow.y >= contentLayoutRect.maxY,
       !(contentView?.superview?.hitTest(event.locationInWindow) is NSButton) {
      switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
      case "Minimize": performMiniaturize(nil)
      case "None": break
      default: performZoom(nil)
      }
      return
    }
    super.sendEvent(event)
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
