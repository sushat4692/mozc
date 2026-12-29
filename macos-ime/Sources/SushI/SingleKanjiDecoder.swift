// Copyright 2026 the SushI authors
// Portions derived from Mozc, Copyright 2010-2021 Google Inc.
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import Foundation

/// Port of Mozc's prediction/single_kanji_decoder.cc.
///
/// Offers single kanji for the typed reading while predicting. Mozc runs this
/// in mixed conversion; SushI runs it for explicitly requested predictions
/// so that the three inline suggestions stay as they are.
struct SingleKanjiDecoder {
  private let table: KanjiTable

  init(table: KanjiTable) {
    self.table = table
  }

  /// Single kanji readings in Mozc's order (most common first).
  func decode(reading: String) -> [(surface: String, cost: Int)] {
    guard !reading.isEmpty else { return [] }
    return table.lookup(reading).enumerated().map { ($0.element, $0.offset) }
  }
}
