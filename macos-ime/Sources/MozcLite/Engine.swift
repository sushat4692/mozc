import Foundation

/// Conversion data shared by every input controller in the process.
final class Engine {
  /// Replaced by tests.
  static var shared = Engine(
    resources: Bundle.main.resourceURL ?? URL(fileURLWithPath: "/dev/null"),
    userDictionaryURL: UserDictionary.defaultFileURL,
    learningURL: LearningStore.defaultFileURL)

  let romajiTableURL: URL
  let userDictionary: UserDictionary
  let learning: LearningStore
  let converter: Converter
  let predictor: Predictor

  init(resources: URL, userDictionaryURL: URL, learningURL: URL) {
    learning = LearningStore(fileURL: learningURL)
    romajiTableURL = resources.appendingPathComponent("romanji-hiragana.tsv")
    userDictionary = UserDictionary(
      fileURL: userDictionaryURL,
      partsOfSpeech: UserPartsOfSpeech(url: resources.appendingPathComponent("user_pos.tsv")))
    converter = Converter(
      dictionary: Dictionary(url: resources.appendingPathComponent("dictionary.mzd")),
      userDictionary: userDictionary,
      collocations: CollocationRewriter(
        url: resources.appendingPathComponent("collocation.txt")),
      symbols: SymbolTable(
        url: resources.appendingPathComponent("symbol.tsv"),
        orderURL: resources.appendingPathComponent("ordering_rule.txt")),
      learning: learning)
    predictor = Predictor(converter: converter)
  }
}
