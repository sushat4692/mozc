// Copyright 2026 the SushI authors
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import AppKit
import Darwin
import Foundation

/// The context-aware candidate source backed by the local nagamochi model.
protocol NagamochiProviding: AnyObject {
  /// Starts loading the model early, without waiting for it.
  func prewarm()
  /// Explicitly starts (or restarts) the helper process.
  func start()
  /// Stops the helper process until `start()` is called again.
  func stop()
  /// Current state for the settings window.
  var runtimeInfo: LLMRuntimeInfo { get }
  /// Asks for a conversion of `reading` with `context`. `completion` is called
  /// on the main thread with nil when there is no usable result.
  func predict(
    reading: String, context: String, completion: @escaping (String?) -> Void)
}

extension NagamochiProviding {
  func start() { prewarm() }
}

/// Prompt formatting and response validation shared by the client and tests.
enum NagamochiProtocol {
  static let maxContextCharacters = 40
  static let timeout: TimeInterval = 0.25
  private static let contextMarker = "\u{EE02}"
  private static let readingMarker = "\u{EE00}"
  private static let surfaceMarker = "\u{EE01}"

  /// NFKC form used only to recognize duplicates; the displayed text is kept
  /// as the model returned it.
  static func comparisonKey(_ text: String) -> String {
    return text.precomposedStringWithCompatibilityMapping
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Returns the prompt, or nil when there is no usable left context.
  static func prompt(reading: String, context: String) -> String? {
    guard let left = normalizedContext(context),
      let kana = normalizedReading(reading)
    else { return nil }
    return contextMarker + left + readingMarker + kana + surfaceMarker
  }

  private static func normalizedContext(_ raw: String) -> String? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    let scalars = Array(trimmed.unicodeScalars)
    let tail = scalars.suffix(maxContextCharacters)
    var result = String.UnicodeScalarView()
    result.reserveCapacity(tail.count)
    for scalar in tail {
      if CharacterSet.whitespacesAndNewlines.contains(scalar) {
        result.append("\u{3000}")
      } else if isUnsafe(scalar) {
        return nil
      } else {
        result.append(scalar)
      }
    }
    let text = String(result)
    return containsSpecialToken(text) ? nil : text
  }

  private static func normalizedReading(_ raw: String) -> String? {
    let normalized = raw.replacingOccurrences(of: " ", with: "\u{3000}")
    guard !normalized.isEmpty else { return nil }
    for scalar in normalized.unicodeScalars where isUnsafe(scalar) {
      return nil
    }
    guard !containsSpecialToken(normalized) else { return nil }
    let kana = Kana.toKatakana(normalized)
    return kana.isEmpty ? nil : kana
  }

  /// Characters the reference prompt builder refuses: control characters,
  /// private-use prompt markers and lone surrogates have no place in a prompt.
  private static func isUnsafe(_ scalar: Unicode.Scalar) -> Bool {
    let value = scalar.value
    return value < 0x20 || (0x7F...0x9F).contains(value)
      || (0xD800...0xDFFF).contains(value) || (0xEE00...0xEEFF).contains(value)
  }

  private static func containsSpecialToken(_ text: String) -> Bool {
    for token in ["<s>", "</s>", "[UNK]", "[PAD]", "<unk>", "<pad>", "<|endoftext|>"]
    where text.contains(token) {
      return true
    }
    return false
  }

  /// Parses one llama-server completion response. A response that stopped at
  /// the generation limit, was truncated, or is malformed is no result.
  static func parse(response data: Data) -> String? {
    guard
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      object["truncated"] as? Bool != true,
      let stopType = object["stop_type"] as? String,
      stopType == "eos" || stopType == "word",
      let content = object["content"] as? String
    else { return nil }
    // The stop sequences include newlines and the prompt markers.
    for scalar in content.unicodeScalars {
      let value = scalar.value
      if value == 0x0A || value == 0x0D || (0xEE00...0xEE0F).contains(value) {
        return nil
      }
    }
    guard !content.contains("\u{FFFD}") else { return nil }
    let text = content.trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty ? nil : text
  }
}

/// Runs the bundled llama-server as a child process and sends one completion
/// request at a time. Any failure or timeout simply yields no candidate.
final class NagamochiService: NSObject, NagamochiProviding {
  private let directory: URL
  private let serverURL: URL
  private let modelURL: URL
  private let gpuLayers: Int
  private let startQueue = DispatchQueue(label: "im.sush.SushI.nagamochi.start")
  private let stateLock = NSLock()
  private let session: URLSession
  private var process: Process?
  private var port: UInt16?
  private var apiKey: String?
  private var isReady = false
  private var isStarting = false
  private var stoppedByUser = false
  private var lastError: String?
  private var terminateObserver: NSObjectProtocol?

  static func hasRuntime(resources: URL) -> Bool {
    let directory = resources.appendingPathComponent("Nagamochi", isDirectory: true)
    return FileManager.default.isExecutableFile(
      atPath: directory.appendingPathComponent("llama-server").path)
      && FileManager.default.fileExists(
        atPath: directory.appendingPathComponent("model-Q5_K_M.gguf").path)
  }

  var runtimeInfo: LLMRuntimeInfo {
    stateLock.lock()
    defer { stateLock.unlock() }
    if isReady {
      return LLMRuntimeInfo(
        state: .running, available: true, detail: "llama-server / nagamochi v1 Stage 2 Q5_K_M")
    }
    if isStarting {
      return LLMRuntimeInfo(state: .starting, available: true, detail: "モデルを読み込み中")
    }
    if let lastError {
      return LLMRuntimeInfo(state: .error, available: true, detail: lastError)
    }
    return LLMRuntimeInfo(
      state: .stopped, available: true, detail: stoppedByUser ? "停止中（手動）" : "停止中")
  }

  convenience init?(resources: URL, gpuLayers: Int = 99) {
    self.init(
      directory: resources.appendingPathComponent("Nagamochi", isDirectory: true),
      gpuLayers: gpuLayers)
  }

  init?(directory chosen: URL, gpuLayers: Int = 99) {
    let server = chosen.appendingPathComponent("llama-server")
    let model = chosen.appendingPathComponent("model-Q5_K_M.gguf")
    guard
      FileManager.default.isExecutableFile(atPath: server.path)
        && FileManager.default.fileExists(atPath: model.path)
    else { return nil }
    directory = chosen
    serverURL = server
    modelURL = model
    self.gpuLayers = gpuLayers
    let config = URLSessionConfiguration.ephemeral
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    config.timeoutIntervalForRequest = 1
    config.timeoutIntervalForResource = 1
    session = URLSession(configuration: config)
    super.init()
    terminateObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.willTerminateNotification, object: nil, queue: .main
    ) { [weak self] _ in self?.stop() }
  }

  deinit {
    if let terminateObserver { NotificationCenter.default.removeObserver(terminateObserver) }
    stop()
  }

  func prewarm() {
    stateLock.lock()
    if stoppedByUser || isReady || isStarting {
      stateLock.unlock()
      return
    }
    isStarting = true
    lastError = nil
    stateLock.unlock()
    startQueue.async { [weak self] in self?.startServer() }
  }

  func start() {
    stateLock.lock()
    stoppedByUser = false
    stateLock.unlock()
    prewarm()
  }

  func predict(
    reading: String, context: String, completion: @escaping (String?) -> Void
  ) {
    guard let prompt = NagamochiProtocol.prompt(reading: reading, context: context) else {
      DispatchQueue.main.async { completion(nil) }
      return
    }
    stateLock.lock()
    let ready = isReady
    let currentPort = port
    let key = apiKey
    stateLock.unlock()
    guard ready, let currentPort, let key else {
      prewarm()
      DispatchQueue.main.async { completion(nil) }
      return
    }
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let result = self?.complete(prompt: prompt, port: currentPort, key: key)
      DispatchQueue.main.async { completion(result) }
    }
  }

  func stop() {
    stateLock.lock()
    let running = process
    process = nil
    port = nil
    apiKey = nil
    isReady = false
    isStarting = false
    stoppedByUser = true
    lastError = nil
    stateLock.unlock()
    if let running, running.isRunning {
      running.terminate()
    }
  }

  private func startServer() {
    guard let port = Self.freePort() else {
      finishStart(error: "空きポートを確保できません")
      return
    }
    let key = UUID().uuidString.replacingOccurrences(of: "-", with: "")
    let child = Process()
    child.executableURL = serverURL
    child.currentDirectoryURL = directory
    child.arguments = [
      "-m", modelURL.path, "-c", "1024", "--parallel", "1", "--cache-ram", "0",
      "--host", "127.0.0.1", "--port", String(port), "--offline",
      "-ngl", String(gpuLayers), "--api-key", key, "--no-webui",
    ]
    var environment = ProcessInfo.processInfo.environment
    for key in environment.keys
    where key.hasPrefix("LLAMA_") || key.hasPrefix("GGML_") || key.hasPrefix("HF_")
      || key.hasPrefix("DYLD_") || key.hasPrefix("LD_")
    {
      environment.removeValue(forKey: key)
    }
    child.environment = environment
    child.standardInput = FileHandle.nullDevice
    child.standardOutput = FileHandle.nullDevice
    child.standardError = FileHandle.nullDevice
    child.terminationHandler = { [weak self] exited in
      guard let self else { return }
      self.stateLock.lock()
      if self.process === exited {
        self.process = nil
        self.port = nil
        self.apiKey = nil
        self.isReady = false
        self.isStarting = false
        if self.lastError == nil { self.lastError = "llama-server が終了しました" }
      }
      self.stateLock.unlock()
    }
    do {
      try child.run()
    } catch {
      finishStart(error: "llama-server を起動できません")
      return
    }
    stateLock.lock()
    process = child
    self.port = port
    apiKey = key
    stateLock.unlock()

    // Poll /health while the model loads. A request arriving meanwhile gets
    // no candidate immediately rather than waiting on startup.
    let deadline = Date().addingTimeInterval(30)
    while Date() < deadline {
      if !child.isRunning {
        finishStart(error: "llama-server が終了しました")
        return
      }
      let health = request(path: "/health", body: nil, port: port, key: key, timeout: 0.2)
      if let health,
        health.0 == 200,
        let object = try? JSONSerialization.jsonObject(with: health.1) as? [String: Any],
        object["status"] as? String == "ok"
      {
        // Warm the Metal/pipeline path with synthetic text before advertising
        // readiness, so the first real conversion is not the slow one.
        let warmup = (try? JSONSerialization.data(
          withJSONObject: Self.completionBody(prompt: "\u{EE00}ア\u{EE01}", nPredict: 1)))
          .flatMap {
            request(
              path: "/completion", body: $0, port: port, key: key, timeout: 15)
          }
        if warmup != nil, child.isRunning {
          stateLock.lock()
          if process === child {
            isReady = true
            isStarting = false
            lastError = nil
          }
          stateLock.unlock()
          return
        }
        if child.isRunning { child.terminate() }
        finishStart(error: "モデルの読み込みに失敗しました")
        return
      }
      Thread.sleep(forTimeInterval: 0.1)
    }
    if child.isRunning { child.terminate() }
    finishStart(error: "起動がタイムアウトしました")
  }

  private func finishStart(error: String? = nil) {
    stateLock.lock()
    isStarting = false
    if let error { lastError = error }
    stateLock.unlock()
  }

  private static func completionBody(prompt: String, nPredict: Int) -> [String: Any] {
    return [
      "prompt": prompt,
      "n_predict": nPredict,
      "temperature": 0.0,
      "top_k": 1,
      "stream": false,
      "cache_prompt": false,
      "stop": (0xEE00...0xEE0F).map { String(UnicodeScalar($0)!) } + ["\r", "\n"],
    ]
  }

  private func complete(prompt: String, port: UInt16, key: String) -> String? {
    guard
      let encoded = try? JSONSerialization.data(
        withJSONObject: Self.completionBody(prompt: prompt, nPredict: 64))
    else { return nil }
    guard
      let result = request(
        path: "/completion", body: encoded, port: port, key: key,
        timeout: NagamochiProtocol.timeout),
      result.0 == 200
    else { return nil }
    return NagamochiProtocol.parse(response: result.1)
  }

  /// Blocking HTTP request used only on background queues. The semaphore
  /// enforces the same deadline on both the request and the response body.
  private func request(
    path: String, body: Data?, port: UInt16, key: String, timeout: TimeInterval
  ) -> (Int, Data)? {
    guard let url = URL(string: "http://127.0.0.1:\(port)\(path)") else { return nil }
    var request = URLRequest(url: url)
    request.httpMethod = body == nil ? "GET" : "POST"
    request.timeoutInterval = timeout
    request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
    if let body {
      request.httpBody = body
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    }
    let semaphore = DispatchSemaphore(value: 0)
    var result: (Int, Data)?
    let task = session.dataTask(with: request) { data, response, _ in
      if let response = response as? HTTPURLResponse, let data {
        result = (response.statusCode, data)
      }
      semaphore.signal()
    }
    task.resume()
    if semaphore.wait(timeout: .now() + timeout) == .timedOut {
      task.cancel()
      return nil
    }
    return result
  }

  private static func freePort() -> UInt16? {
    let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    defer { Darwin.close(fd) }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = 0
    address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
    let bound = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    guard bound == 0 else { return nil }
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let named = withUnsafeMutablePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.getsockname(fd, $0, &length)
      }
    }
    guard named == 0 else { return nil }
    return UInt16(bigEndian: address.sin_port)
  }
}
