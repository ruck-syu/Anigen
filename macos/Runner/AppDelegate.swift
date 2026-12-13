import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  override func applicationWillFinishLaunching(_ notification: Notification) {
    migrateSandboxDataIfNeeded()
    super.applicationWillFinishLaunching(notification)
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }

  /// Copies preferences and the saved AniList session from the legacy App
  /// Sandbox container the first time an unsandboxed build launches, so
  /// existing users keep their library, watch history, settings, and sign-in.
  private func migrateSandboxDataIfNeeded() {
    guard let bundleId = Bundle.main.bundleIdentifier, !bundleId.isEmpty else {
      return
    }
    let fm = FileManager.default
    let home = fm.homeDirectoryForCurrentUser
    let containerLib = home
      .appendingPathComponent("Library/Containers", isDirectory: true)
      .appendingPathComponent(bundleId, isDirectory: true)
      .appendingPathComponent("Data/Library", isDirectory: true)
    guard fm.fileExists(atPath: containerLib.path) else {
      return
    }

    let defaults = UserDefaults.standard
    let migrationKey = "anigen.sandbox_migrated_v1"
    if !defaults.bool(forKey: migrationKey) {
      let legacyPlist = containerLib
        .appendingPathComponent("Preferences", isDirectory: true)
        .appendingPathComponent("\(bundleId).plist")
      if let dict = NSDictionary(contentsOf: legacyPlist) as? [String: Any] {
        for (key, value) in dict where defaults.object(forKey: key) == nil {
          defaults.set(value, forKey: key)
        }
      }
      defaults.set(true, forKey: migrationKey)
      defaults.synchronize()
    }

    let legacySession = containerLib
      .appendingPathComponent("Application Support", isDirectory: true)
      .appendingPathComponent(bundleId, isDirectory: true)
      .appendingPathComponent("Anigen/Account/anilist.json")
    let targetSession = home
      .appendingPathComponent("Library/Application Support", isDirectory: true)
      .appendingPathComponent(bundleId, isDirectory: true)
      .appendingPathComponent("Anigen/Account/anilist.json")
    if fm.fileExists(atPath: legacySession.path) && !fm.fileExists(atPath: targetSession.path) {
      let targetDir = targetSession.deletingLastPathComponent()
      do {
        try fm.createDirectory(
          at: targetDir,
          withIntermediateDirectories: true,
          attributes: [.posixPermissions: 0o700]
        )
        try fm.copyItem(at: legacySession, to: targetSession)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: targetSession.path)
      } catch {
        // Non-fatal: the user can still sign in again if needed
      }
    }
  }
}
