// Copyright 2026 the SushI authors
// Portions derived from Mozc, Copyright 2010-2021 Google Inc.
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import SwiftUI

/// The user dictionary editor. It is a separate app because an input method
/// cannot reliably type into its own windows.
@main
struct DictionaryApp: App {
  private final class Delegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
      return true
    }
  }

  @NSApplicationDelegateAdaptor private var delegate: Delegate
  @StateObject private var model = DictionaryModel(
    fileURL: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
      "Library/Application Support/SushI/user_dictionary.tsv"),
    partsOfSpeech: PartOfSpeechList(
      url: Bundle.main.url(forResource: "user_pos", withExtension: "tsv")))

  var body: some Scene {
    Window("ユーザー辞書", id: "dictionary") {
      DictionaryView(model: model)
    }
    .defaultSize(width: 680, height: 440)
  }
}
