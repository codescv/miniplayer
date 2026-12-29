// MiniPlayer ("Play") iOS entry point.

import SwiftUI

@main
struct PlayApp: App {
  init() {
    VibeDiagnosticLog.shared.installCrashHandler(storageSubdir: "MiniPlayer")
    VibeDiagnosticLog.shared.log(
      "APP",
      "launch version=\(AppInfo.version) build=\(AppInfo.build) lang=\(L10n.resolvedLanguage.rawValue)"
    )
  }

  var body: some Scene {
    WindowGroup {
      RootView()
    }
  }
}
