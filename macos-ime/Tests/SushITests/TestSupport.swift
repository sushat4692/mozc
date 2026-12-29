// Copyright 2026 the SushI authors
// Portions derived from Mozc, Copyright 2010-2021 Google Inc.
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import Foundation
import XCTest

@testable import SushI

enum TestData {
  static let imeDirectory = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  static let dictionaryDirectory = imeDirectory.deletingLastPathComponent()
    .appendingPathComponent("src/data/dictionary_oss")

  /// A resource folder like the one in the app bundle.
  static let resources: URL = {
    let fm = FileManager.default
    let folder = fm.temporaryDirectory.appendingPathComponent("SushITests-\(UUID())")
    try! fm.createDirectory(at: folder, withIntermediateDirectories: true)
    for source in [
      imeDirectory.appendingPathComponent("build/dictionary.mzd"),
      imeDirectory.appendingPathComponent("build/user_pos.tsv"),
      imeDirectory.appendingPathComponent("Resources/romanji-hiragana.tsv"),
      dictionaryDirectory.appendingPathComponent("collocation.txt"),
      dictionaryDirectory.appendingPathComponent("collocation_suppression.txt"),
      imeDirectory.appendingPathComponent("build/zero_query.tsv"),
      imeDirectory.appendingPathComponent("build/zero_query_number.tsv"),
      imeDirectory.appendingPathComponent("Resources/ivs_variants.tsv"),
      imeDirectory.appendingPathComponent("Resources/Usage/usage_dict.txt"),
      dictionaryDirectory.appendingPathComponent("../single_kanji/single_kanji.tsv").standardized,
      dictionaryDirectory.appendingPathComponent("../single_kanji/variant_rule.txt").standardized,
      dictionaryDirectory.appendingPathComponent("../rules/cforms.def").standardized,
      dictionaryDirectory.appendingPathComponent("../symbol/symbol.tsv").standardized,
      dictionaryDirectory.appendingPathComponent("../symbol/ordering_rule.txt").standardized,
    ] {
      try! fm.createSymbolicLink(
        at: folder.appendingPathComponent(source.lastPathComponent), withDestinationURL: source)
    }
    return folder
  }()

  static func engine(userDictionary: String = "") -> Engine {
    let url = resources.appendingPathComponent("user-\(UUID()).tsv")
    try! userDictionary.write(to: url, atomically: true, encoding: .utf8)
    return Engine(resources: resources, userDictionaryURL: url,
      learningURL: resources.appendingPathComponent("learning-\(UUID()).tsv"))
  }
}

extension Converter {
  /// The text shown right after pressing Space.
  func top(_ reading: String) -> String {
    return convert(reading).map { $0.candidates[0] }.joined()
  }

  func candidates(_ reading: String) -> [String] {
    return convert(reading, fixedLengths: [reading.unicodeScalars.count])[0].candidates
  }
}
