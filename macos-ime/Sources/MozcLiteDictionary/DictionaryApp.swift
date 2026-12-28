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
      "Library/Application Support/MozcLite/user_dictionary.tsv"),
    partsOfSpeech: PartOfSpeechList(
      url: Bundle.main.url(forResource: "user_pos", withExtension: "tsv")))

  var body: some Scene {
    Window("ユーザー辞書", id: "dictionary") {
      DictionaryView(model: model)
    }
    .defaultSize(width: 680, height: 440)
  }
}
