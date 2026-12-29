// Copyright 2026 the SushI authors
// Portions derived from Mozc, Copyright 2010-2021 Google Inc.
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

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
  let kanji: KanjiTable
  let converter: Converter
  let predictor: Predictor
  let zeroQuery: ZeroQueryDecoder
  let usages: UsageDictionary
  let typoCorrector: TypoCorrector?
  /// The optional context-aware candidate source, when its runtime is bundled.
  var nagamochi: NagamochiProviding?
  /// The optional Swift Mitsume candidate reranker, when its model is staged.
  var mitsume: MitsumeScoring?

  init(resources: URL, userDictionaryURL: URL, learningURL: URL) {
    learning = LearningStore(fileURL: learningURL)
    romajiTableURL = resources.appendingPathComponent("romanji-hiragana.tsv")
    userDictionary = UserDictionary(
      fileURL: userDictionaryURL,
      partsOfSpeech: UserPartsOfSpeech(url: resources.appendingPathComponent("user_pos.tsv")))
    let dictionary = Dictionary(url: resources.appendingPathComponent("dictionary.mzd"))
    let kanji = KanjiTable(
      url: resources.appendingPathComponent("single_kanji.tsv"),
      ruleURL: resources.appendingPathComponent("variant_rule.txt"),
      variantsURL: resources.appendingPathComponent("ivs_variants.tsv"))
    self.kanji = kanji
    converter = Converter(
      dictionary: dictionary,
      userDictionary: userDictionary,
      collocations: CollocationRewriter(
        url: resources.appendingPathComponent("collocation.txt"),
        suppressionURL: resources.appendingPathComponent("collocation_suppression.txt")),
      symbols: SymbolTable(
        url: resources.appendingPathComponent("symbol.tsv"),
        orderURL: resources.appendingPathComponent("ordering_rule.txt")),
      kanji: kanji,
      learning: learning)
    predictor = Predictor(
      converter: converter,
      singleKanji: SingleKanjiDecoder(table: kanji),
      english: dictionary.map(EnglishDecoder.init(dictionary:)))
    zeroQuery = ZeroQueryDecoder(
      rulesURL: resources.appendingPathComponent("zero_query.tsv"),
      numberURL: resources.appendingPathComponent("zero_query_number.tsv"))
    if let dictionary = dictionary {
      typoCorrector = TypoCorrector(
        converter: converter, dictionary: dictionary,
        romaji: RomajiConverter(tsvURL: romajiTableURL))
    } else {
      typoCorrector = nil
    }
    usages = UsageDictionary(
      url: resources.appendingPathComponent("usage_dict.txt"),
      inflectionURL: resources.appendingPathComponent("cforms.def"))
    nagamochi = NagamochiService(resources: resources)
    mitsume = MitsumeScorer(resources: resources)
  }
}
