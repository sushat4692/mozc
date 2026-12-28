import Cocoa
import InputMethodKit

let connectionName =
  (Bundle.main.infoDictionary?["InputMethodConnectionName"] as? String)
  ?? "MozcLite_1_Connection"
let bundleIdentifier = Bundle.main.bundleIdentifier ?? "im.sush.inputmethod.MozcLite"

// IMKServer retains itself internally while running, but keep a strong
// reference for the lifetime of the process.
let server = IMKServer(name: connectionName, bundleIdentifier: bundleIdentifier)
_ = server

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
app.run()
