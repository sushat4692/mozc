// Copyright 2026 the SushI authors
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import SwiftUI

@main
struct SettingsApp: App {
  private final class Delegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
      return true
    }
  }

  @NSApplicationDelegateAdaptor private var delegate: Delegate
  @StateObject private var model = SettingsModel()

  var body: some Scene {
    Window("SushI 設定", id: "settings") {
      SettingsView(model: model)
    }
    .defaultSize(width: 560, height: 360)
  }
}
