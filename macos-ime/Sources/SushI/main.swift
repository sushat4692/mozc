// Copyright 2026 the SushI authors
// Portions derived from Mozc, Copyright 2010-2021 Google Inc.
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import Cocoa
import InputMethodKit

let connectionName =
  (Bundle.main.infoDictionary?["InputMethodConnectionName"] as? String)
  ?? "SushI_1_Connection"
let bundleIdentifier = Bundle.main.bundleIdentifier ?? "im.sush.inputmethod.SushI"

// IMKServer retains itself internally while running, but keep a strong
// reference for the lifetime of the process.
let server = IMKServer(name: connectionName, bundleIdentifier: bundleIdentifier)
_ = server

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
app.run()
