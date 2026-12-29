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

  let resourcesURL: URL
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
  private var mitsumeError: String?

  init(resources: URL, userDictionaryURL: URL, learningURL: URL) {
    resourcesURL = resources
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
    if MitsumeScorer.hasModel(resources: resources) {
      do {
        mitsume = try MitsumeScorer(
          directory: resources.appendingPathComponent("Mitsume", isDirectory: true))
        mitsumeError = nil
      } catch {
        mitsume = nil
        mitsumeError = "モデルの読み込みに失敗しました"
      }
    } else {
      mitsume = nil
      mitsumeError = nil
    }
    if Bundle.main.bundleIdentifier == "im.sush.inputmethod.SushI" {
      LLMControlServer.shared.start(engine: self)
    }
  }

  var mitsumeRuntimeInfo: LLMRuntimeInfo {
    if mitsume != nil {
      return LLMRuntimeInfo(
        state: .running, available: true,
        detail: mitsume is MitsumeScorer ? "mitsume-v1-nano" : "テスト用スコアラ")
    }
    guard MitsumeScorer.hasModel(resources: resourcesURL) else {
      return LLMRuntimeInfo(state: .unavailable, available: false, detail: "モデルファイルがありません")
    }
    if let mitsumeError {
      return LLMRuntimeInfo(state: .error, available: true, detail: mitsumeError)
    }
    return LLMRuntimeInfo(state: .stopped, available: true, detail: "停止中")
  }

  var nagamochiRuntimeInfo: LLMRuntimeInfo {
    if let nagamochi { return nagamochi.runtimeInfo }
    guard NagamochiService.hasRuntime(resources: resourcesURL) else {
      return LLMRuntimeInfo(state: .unavailable, available: false, detail: "ランタイムがありません")
    }
    return LLMRuntimeInfo(state: .stopped, available: true, detail: "停止中")
  }

  var llmStatus: LLMStatusPayload {
    return LLMStatusPayload(mitsume: mitsumeRuntimeInfo, nagamochi: nagamochiRuntimeInfo)
  }

  func startMitsume() {
    guard mitsume == nil, MitsumeScorer.hasModel(resources: resourcesURL) else { return }
    do {
      mitsume = try MitsumeScorer(
        directory: resourcesURL.appendingPathComponent("Mitsume", isDirectory: true))
      mitsumeError = nil
    } catch {
      mitsume = nil
      mitsumeError = "モデルの読み込みに失敗しました"
    }
  }

  func stopMitsume() {
    mitsume = nil
    mitsumeError = nil
  }

  func startNagamochi() {
    if let nagamochi {
      nagamochi.start()
      return
    }
    guard NagamochiService.hasRuntime(resources: resourcesURL),
      let service = NagamochiService(resources: resourcesURL)
    else { return }
    nagamochi = service
    service.start()
  }

  func stopNagamochi() {
    nagamochi?.stop()
  }
}
