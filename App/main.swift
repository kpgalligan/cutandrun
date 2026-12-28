import AppKit
import MaceyKit

let app = NSApplication.shared
#if SPARKLE_UPDATER
let delegate = AppDelegate(updater: SparkleUpdater.make())
#else
let delegate = AppDelegate()
#endif
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
