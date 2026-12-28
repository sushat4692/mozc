import Foundation

/// Simple TSV-based user dictionary.
///
/// File: ~/Library/Application Support/MozcLite/user_dictionary.tsv
/// Format: reading<TAB>surface (lines starting with `#` are ignored)
final class UserDictionary {
  let fileURL: URL
  private var entries: [String: [String]] = [:]
  private var lastModification: Date?

  static var defaultFileURL: URL {
    let base =
      FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
    return base.appendingPathComponent("MozcLite", isDirectory: true)
      .appendingPathComponent("user_dictionary.tsv")
  }

  init(fileURL: URL = UserDictionary.defaultFileURL) {
    self.fileURL = fileURL
    ensureFileExists()
    reload()
  }

  func ensureFileExists() {
    let fm = FileManager.default
    let dir = fileURL.deletingLastPathComponent()
    if !fm.fileExists(atPath: dir.path) {
      try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    if !fm.fileExists(atPath: fileURL.path) {
      let header = "# reading\tvalue\n# Example: もずく\tMozcLite\n"
      try? header.write(to: fileURL, atomically: true, encoding: .utf8)
    }
  }

  private func modificationDate() -> Date? {
    return (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.modificationDate])
      as? Date
  }

  func reloadIfNeeded() {
    let current = modificationDate()
    if current != lastModification {
      reload()
    }
  }

  func reload() {
    lastModification = modificationDate()
    var loaded: [String: [String]] = [:]
    guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else {
      entries = [:]
      return
    }
    for rawLine in text.split(whereSeparator: \.isNewline) {
      let line = String(rawLine)
      if line.isEmpty || line.hasPrefix("#") { continue }
      let cols = line.split(separator: "\t", omittingEmptySubsequences: false)
      guard cols.count >= 2 else { continue }
      let reading = Kana.toHiragana(String(cols[0]))
      let surface = String(cols[1])
      guard !reading.isEmpty, !surface.isEmpty else { continue }
      var values = loaded[reading] ?? []
      if !values.contains(surface) {
        values.append(surface)
      }
      loaded[reading] = values
    }
    entries = loaded
  }

  func lookup(reading: String) -> [String] {
    return entries[reading] ?? []
  }

  func predict(prefix: String) -> [(reading: String, surface: String)] {
    return entries.filter { $0.key.hasPrefix(prefix) }
      .sorted { ($0.key.count, $0.key) < ($1.key.count, $1.key) }
      .flatMap { entry in entry.value.map { (entry.key, $0) } }
  }

  func add(reading rawReading: String, surface rawSurface: String) {
    let reading = Kana.toHiragana(rawReading)
    let surface = rawSurface
    guard !reading.isEmpty, !surface.isEmpty else { return }
    var values = entries[reading] ?? []
    if values.contains(surface) { return }
    values.append(surface)
    entries[reading] = values

    ensureFileExists()
    let line = "\(reading)\t\(surface)\n"
    if let handle = try? FileHandle(forWritingTo: fileURL) {
      defer { try? handle.close() }
      _ = try? handle.seekToEnd()
      try? handle.write(contentsOf: Data(line.utf8))
    }
    reload()
  }
}
