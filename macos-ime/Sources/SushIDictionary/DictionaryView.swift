// Copyright 2026 the SushI authors
// Portions derived from Mozc, Copyright 2010-2021 Google Inc.
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import SwiftUI
import UniformTypeIdentifiers

final class DictionaryModel: ObservableObject {
  @Published private var list: WordList
  @Published var errorMessage: String?
  let partsOfSpeech: PartOfSpeechList

  var entries: [WordEntry] { list.entries }

  init(fileURL: URL, partsOfSpeech: PartOfSpeechList) {
    list = WordList(fileURL: fileURL)
    self.partsOfSpeech = partsOfSpeech
    reload()
  }

  func reload() {
    perform { try $0.reload() }
  }

  /// Returns nil, or why the word was not saved.
  func save(_ entry: WordEntry, replacing old: WordEntry?) -> String? {
    do {
      if let old = old {
        try list.replace(old, with: entry.normalized)
      } else {
        try list.add(entry.normalized)
      }
      return nil
    } catch {
      return error.localizedDescription
    }
  }

  func remove(_ entries: [WordEntry]) {
    perform { try $0.remove(entries) }
  }

  /// Reads a file exported by Mozc. Nothing is saved until `add`.
  func readImport(_ url: URL) -> PendingImport? {
    do {
      let file = try WordImport(contentsOf: url, partsOfSpeech: partsOfSpeech)
      try list.reload()
      return PendingImport(
        fileName: url.lastPathComponent, entries: list.newEntries(in: file.entries),
        total: file.entries.count, skippedLines: file.skippedLines)
    } catch {
      errorMessage = error.localizedDescription
      return nil
    }
  }

  func add(_ pending: PendingImport) {
    perform { try $0.add(contentsOf: pending.entries) }
  }

  func openInTextEditor() {
    let workspace = NSWorkspace.shared
    guard let editor = workspace.urlForApplication(toOpen: UTType.plainText) else { return }
    workspace.open(
      [list.fileURL], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
  }

  private func perform(_ change: (inout WordList) throws -> Void) {
    do {
      try change(&list)
    } catch {
      errorMessage = error.localizedDescription
    }
  }
}

/// What an import would do, shown before it is done.
struct PendingImport {
  let fileName: String
  let entries: [WordEntry]
  let total: Int
  let skippedLines: [Int]

  var title: String {
    return entries.isEmpty
      ? "追加する単語はありません" : "「\(fileName)」から \(entries.count) 語を追加しますか？"
  }

  var details: String {
    var parts: [String] = []
    if total > entries.count {
      parts.append("\(total - entries.count) 語は重複しているため追加しません。")
    }
    if !skippedLines.isEmpty {
      let numbers = skippedLines.prefix(5).map(String.init).joined(separator: "、")
      let more = skippedLines.count > 5 ? " など" : ""
      parts.append(
        "\(skippedLines.count) 行は形式か品詞が分からないため追加しません（\(numbers) 行目\(more)）。")
    }
    return parts.joined(separator: "\n")
  }
}

struct DictionaryView: View {
  /// The word being edited; `original` is nil for a new one.
  private struct Editing: Identifiable {
    let id = UUID()
    let original: WordEntry?
  }

  @ObservedObject var model: DictionaryModel
  @State private var selection: Set<WordEntry.ID> = []
  @State private var searchText = ""
  @State private var sortOrder: [KeyPathComparator<WordEntry>] = []
  @State private var editing: Editing?
  @State private var removing: [WordEntry] = []
  @State private var isChoosingFile = false
  @State private var pendingImport: PendingImport?

  private var visibleEntries: [WordEntry] {
    let entries =
      searchText.isEmpty
      ? model.entries
      : model.entries.filter { entry in
        [entry.reading, entry.surface, entry.partOfSpeech, entry.comment].contains {
          $0.localizedStandardContains(searchText)
        }
      }
    return sortOrder.isEmpty ? entries : entries.sorted(using: sortOrder)
  }

  /// Only words that can be seen, so that a search never hides what is removed.
  private func entries(_ ids: Set<WordEntry.ID>) -> [WordEntry] {
    return visibleEntries.filter { ids.contains($0.id) }
  }

  var body: some View {
    Table(visibleEntries, selection: $selection, sortOrder: $sortOrder) {
      TableColumn("読み", value: \.reading)
      TableColumn("単語", value: \.surface)
      TableColumn("品詞", value: \.partOfSpeech) { entry in
        Text(entry.partOfSpeech.isEmpty ? "指定なし" : entry.partOfSpeech)
          .foregroundStyle(entry.partOfSpeech.isEmpty ? .secondary : .primary)
      }
      TableColumn("コメント", value: \.comment)
    }
    .contextMenu(forSelectionType: WordEntry.ID.self) { ids in
      if ids.count == 1 { Button("編集…") { edit(ids) } }
      if !ids.isEmpty { Button("削除…", role: .destructive) { removing = entries(ids) } }
    } primaryAction: { ids in
      edit(ids)
    }
    .onDeleteCommand { removing = entries(selection) }
    .overlay {
      if visibleEntries.isEmpty {
        Text(searchText.isEmpty ? "「追加」から単語を登録できます" : "見つかりませんでした")
          .foregroundStyle(.secondary)
      }
    }
    .searchable(text: $searchText, prompt: "検索")
    .toolbar {
      Button { editing = Editing(original: nil) } label: { Label("追加", systemImage: "plus") }
        .keyboardShortcut("n")
        .help("単語を追加（⌘N）")
      Button { edit(selection) } label: { Label("編集", systemImage: "pencil") }
        .disabled(entries(selection).count != 1)
        .help("選んだ単語を編集")
      Button { removing = entries(selection) } label: { Label("削除", systemImage: "trash") }
        .disabled(entries(selection).isEmpty)
        .help("選んだ単語を削除")
      Button { isChoosingFile = true } label: {
        Label("読み込む", systemImage: "square.and.arrow.down")
      }
      .keyboardShortcut("o")
      .help("Mozc で書き出した辞書ファイル（.txt）を読み込む（⌘O）")
      Button { model.openInTextEditor() } label: {
        Label("テキストで開く", systemImage: "doc.plaintext")
      }
      .help("辞書ファイルをテキストエディタで開く")
    }
    .navigationSubtitle("\(model.entries.count) 語")
    .frame(minWidth: 560, minHeight: 320)
    .sheet(item: $editing) { editing in
      WordForm(model: model, original: editing.original)
    }
    .confirmationDialog(
      removing.count == 1
        ? "「\(removing[0].surface)」を削除しますか？" : "\(removing.count) 語を削除しますか？",
      isPresented: Binding(get: { !removing.isEmpty }, set: { if !$0 { removing = [] } })
    ) {
      Button("削除", role: .destructive) {
        model.remove(removing)
        removing = []
      }
      Button("キャンセル", role: .cancel) {}
    }
    .fileImporter(isPresented: $isChoosingFile, allowedContentTypes: [.text]) { result in
      switch result {
      case .success(let url): pendingImport = model.readImport(url)
      case .failure(let error): model.errorMessage = error.localizedDescription
      }
    }
    .alert(
      pendingImport?.title ?? "",
      isPresented: Binding(
        get: { pendingImport != nil }, set: { if !$0 { pendingImport = nil } }),
      presenting: pendingImport
    ) { pending in
      if pending.entries.isEmpty {
        Button("OK") {}
      } else {
        Button("追加") { model.add(pending) }
        Button("キャンセル", role: .cancel) {}
      }
    } message: { pending in
      Text(pending.details)
    }
    .alert(
      "ユーザー辞書",
      isPresented: Binding(
        get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })
    ) {
      Button("OK") {}
    } message: {
      Text(model.errorMessage ?? "")
    }
    .onReceive(
      NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
    ) { _ in
      model.reload()
    }
  }

  private func edit(_ ids: Set<WordEntry.ID>) {
    let chosen = entries(ids)
    if chosen.count == 1 { editing = Editing(original: chosen[0]) }
  }
}

struct WordForm: View {
  @ObservedObject var model: DictionaryModel
  let original: WordEntry?
  @State private var entry: WordEntry
  @State private var errorMessage: String?
  @FocusState private var isReadingFocused: Bool
  @Environment(\.dismiss) private var dismiss

  init(model: DictionaryModel, original: WordEntry?) {
    self.model = model
    self.original = original
    _entry = State(initialValue: original ?? WordEntry())
  }

  private var isUnknownPartOfSpeech: Bool {
    let known =
      model.partsOfSpeech.names
      + ["", PartOfSpeechList.suggestionOnly, PartOfSpeechList.suppression]
    return !known.contains(entry.partOfSpeech)
  }

  private var note: String {
    switch entry.partOfSpeech {
    case "": return "名詞として、ほかの候補より優先して出します。"
    case PartOfSpeechList.suggestionOnly: return "入力中の候補にだけ出します。"
    case PartOfSpeechList.suppression: return "この単語を候補に出さないようにします。"
    default:
      return model.partsOfSpeech.isConjugated(entry.partOfSpeech)
        ? "活用した形でも変換できます。" : "ほかの候補と同じように、文脈に合わせて出します。"
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text(original == nil ? "単語を追加" : "単語を編集").font(.headline)
      Form {
        TextField("読み", text: $entry.reading, prompt: Text("ぐぐる"))
          .focused($isReadingFocused)
        TextField("単語", text: $entry.surface, prompt: Text("ググる"))
        Picker("品詞", selection: $entry.partOfSpeech) {
          Text("指定なし").tag("")
          if isUnknownPartOfSpeech { Text(entry.partOfSpeech).tag(entry.partOfSpeech) }
          Divider()
          ForEach(model.partsOfSpeech.names, id: \.self) { Text($0).tag($0) }
          Divider()
          Text(PartOfSpeechList.suggestionOnly).tag(PartOfSpeechList.suggestionOnly)
          Text(PartOfSpeechList.suppression).tag(PartOfSpeechList.suppression)
        }
        TextField("コメント", text: $entry.comment, prompt: Text("省略できます"))
      }
      Group {
        if let message = errorMessage ?? model.partsOfSpeech.warning(for: entry.normalized) {
          Label(message, systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(.orange)
        } else {
          Text(note).foregroundStyle(.secondary)
        }
      }
      .font(.callout)
      .fixedSize(horizontal: false, vertical: true)
      HStack {
        Spacer()
        Button("キャンセル", role: .cancel) { dismiss() }
          .keyboardShortcut(.cancelAction)
        Button(original == nil ? "追加" : "保存") {
          errorMessage = model.save(entry, replacing: original)
          if errorMessage == nil { dismiss() }
        }
        .keyboardShortcut(.defaultAction)
        .disabled(!entry.canBeSaved)
      }
    }
    .padding(20)
    .frame(width: 400)
    .onAppear { isReadingFocused = true }
  }
}
