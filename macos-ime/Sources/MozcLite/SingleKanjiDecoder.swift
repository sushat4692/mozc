import Foundation

/// Port of Mozc's prediction/single_kanji_decoder.cc.
///
/// Offers single kanji for the typed reading while predicting. Mozc runs this
/// in mixed conversion; MozcLite runs it for explicitly requested predictions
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
