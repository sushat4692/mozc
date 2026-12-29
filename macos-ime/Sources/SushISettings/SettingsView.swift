// Copyright 2026 the SushI authors
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import SwiftUI

private func stateLabel(_ state: String?) -> String {
  switch state {
  case "running": return "動作中"
  case "starting": return "起動中"
  case "stopped": return "停止中"
  case "unavailable": return "利用不可"
  case "error": return "エラー"
  default: return "接続なし"
  }
}

private func stateColor(_ state: String?) -> Color {
  switch state {
  case "running": return .green
  case "starting": return .orange
  case "error": return .red
  case "stopped": return .secondary
  default: return .gray
  }
}

private struct RuntimeCard: View {
  let title: String
  let subtitle: String
  let info: RuntimeInfo?
  let isBusy: Bool
  let onStart: () -> Void
  let onStop: () -> Void

  private var state: String? { info?.state }
  private var available: Bool { info?.available ?? false }
  private var canStart: Bool {
    available && state != "running" && state != "starting"
  }
  private var canStop: Bool {
    available && state != "stopped" && state != "unavailable"
  }

  var body: some View {
    GroupBox {
      VStack(alignment: .leading, spacing: 10) {
        HStack(alignment: .firstTextBaseline) {
          VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.headline)
            Text(subtitle).font(.caption).foregroundStyle(.secondary)
          }
          Spacer()
          HStack(spacing: 6) {
            Circle().fill(stateColor(state)).frame(width: 9, height: 9)
            Text(stateLabel(state)).font(.subheadline).fontWeight(.medium)
          }
        }
        Text(info?.detail ?? "SushI 入力メソッドからの応答がありません")
          .font(.callout)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
        HStack {
          Button("起動", action: onStart).disabled(isBusy || !canStart)
          Button("停止", action: onStop).disabled(isBusy || !canStop)
          Spacer()
        }
      }
      .padding(4)
    }
  }
}

struct SettingsView: View {
  @ObservedObject var model: SettingsModel

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("LLM の起動状況").font(.title2).fontWeight(.semibold)
      Text("Mitsume と Nagamochi は SushI の入力プロセス内で動作します。状態は1秒ごとに更新されます。")
        .font(.callout)
        .foregroundStyle(.secondary)

      if let error = model.connectionError {
        Text(error)
          .font(.callout)
          .foregroundStyle(.red)
          .padding(8)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
      }
      if let error = model.actionError {
        Text(error)
          .font(.callout)
          .foregroundStyle(.red)
      }

      RuntimeCard(
        title: "Mitsume", subtitle: "文脈に応じた候補の再順位付け",
        info: model.mitsume, isBusy: model.isBusy,
        onStart: model.startMitsume, onStop: model.stopMitsume)
      RuntimeCard(
        title: "Nagamochi", subtitle: "文脈に応じた追加候補",
        info: model.nagamochi, isBusy: model.isBusy,
        onStart: model.startNagamochi, onStop: model.stopNagamochi)

      HStack {
        Button("今すぐ更新") { model.refresh() }
        Spacer()
        if let updated = model.lastUpdated {
          Text("最終更新: \(updated.formatted(date: .omitted, time: .standard))")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
    }
    .padding(20)
    .frame(minWidth: 520, idealWidth: 560, minHeight: 320, idealHeight: 360)
  }
}
