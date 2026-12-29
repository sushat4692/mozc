// Copyright 2026 the SushI authors
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import XCTest

@testable import SushI

final class MitsumeScorerTests: XCTestCase {
  private static let modelDirectory = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("build/mitsume")

  private func scorer() throws -> MitsumeScorer {
    guard FileManager.default.fileExists(
      atPath: Self.modelDirectory.appendingPathComponent("model.safetensors").path)
    else {
      throw XCTSkip("Stage build/mitsume with scripts/stage-mitsume.sh to run")
    }
    return try MitsumeScorer(directory: Self.modelDirectory)
  }

  func testGoldenScores() throws {
    let scorer = try scorer()
    let cases: [(context: String, candidates: [String], expected: [Float])] = [
      (
        "", ["東京", "東条", "京都", "とうきょう"],
        [-16.369619369506836, -18.35232925415039, -16.183349609375, -18.205066680908203]
      ),
      (
        "病院で", ["医師に診てもらう", "医師に見てもらう", "石に診てもらう", "医師に診て貰う"],
        [-16.924514770507812, -21.922456741333008, -30.913604736328125, -21.394514083862305]
      ),
      (
        "川にかかる", ["橋を渡る", "箸を渡る", "端を渡る", "橋をわたる"],
        [-12.1084623336792, -27.32501792907715, -22.409542083740234, -23.173725128173828]
      ),
      (
        "ピアノを", ["弾く", "引く", "ひく", "ピアノを弾く"],
        [-4.304489612579346, -11.46495532989502, -13.328962326049805, -14.270211219787598]
      ),
      (
        "", ["今日はいい天気です", "今日は良い天気です", "きょうはいい天気です"],
        [-22.061859130859375, -23.03955078125, -31.39917755126953]
      ),
      (
        String(repeating: "あ", count: 130), ["漢字変換", "感じ変換", "かんじへんかん"],
        [-23.095571517944336, -26.26178741455078, -32.12973403930664]
      ),
      (
        "Hello ", ["テスト", "てすと", "Tesuto"],
        [-13.300602912902832, -23.869884490966797, -26.827640533447266]
      ),
      (
        "左文脈のテスト：", ["これはペンです", "これはペンだ", "此れはペンです"],
        [-25.891868591308594, -29.010156631469727, -35.22542190551758]
      ),
    ]
    for testCase in cases {
      let actual = try scorer.scores(
        context: testCase.context, candidates: testCase.candidates)
      XCTAssertEqual(actual.count, testCase.expected.count)
      for (index, pair) in zip(actual, testCase.expected).enumerated() {
        XCTAssertEqual(
          pair.0, pair.1, accuracy: 0.01,
          "context=\(testCase.context) candidate=\(testCase.candidates[index])")
      }
    }
  }
}
