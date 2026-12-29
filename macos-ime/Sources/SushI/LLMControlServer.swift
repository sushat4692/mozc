// Copyright 2026 the SushI authors
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import AppKit
import Darwin
import Foundation

/// A small Unix-domain socket server that lets the settings helper inspect
/// and start/stop the local LLM runtimes in the running input method process.
final class LLMControlServer {
  static let shared = LLMControlServer(socketPath: defaultSocketPath)

  static var defaultSocketPath: String {
    return "/tmp/SushI-control-\(getuid()).sock"
  }

  private let socketPath: String
  private weak var engine: Engine?
  private let lock = NSLock()
  private var listenFD: Int32 = -1
  private var isStarted = false
  private var terminateObserver: NSObjectProtocol?

  init(socketPath: String) {
    self.socketPath = socketPath
  }

  func start(engine: Engine) {
    lock.lock()
    if isStarted {
      lock.unlock()
      return
    }
    self.engine = engine
    lock.unlock()

    unlink(socketPath)
    let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return }

    var address = sockaddr_un()
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    address.sun_family = sa_family_t(AF_UNIX)
    let pathBytes = Array(socketPath.utf8)
    let maxPath = MemoryLayout.size(ofValue: address.sun_path)
    guard pathBytes.count < maxPath else {
      Darwin.close(fd)
      return
    }
    withUnsafeMutableBytes(of: &address.sun_path) { raw in
      let bytes = raw.bindMemory(to: UInt8.self)
      for (index, value) in pathBytes.enumerated() { bytes[index] = value }
      bytes[pathBytes.count] = 0
    }
    let bound = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard bound == 0, Darwin.listen(fd, 8) == 0 else {
      Darwin.close(fd)
      return
    }
    chmod(socketPath, 0o600)

    lock.lock()
    listenFD = fd
    isStarted = true
    lock.unlock()

    terminateObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.willTerminateNotification, object: nil, queue: .main
    ) { [weak self] _ in self?.stop() }

    DispatchQueue.global(qos: .utility).async { [weak self] in
      self?.acceptLoop(fd: fd)
    }
  }

  func stop() {
    lock.lock()
    let fd = listenFD
    listenFD = -1
    isStarted = false
    engine = nil
    let observer = terminateObserver
    terminateObserver = nil
    lock.unlock()
    if let observer { NotificationCenter.default.removeObserver(observer) }
    if fd >= 0 { Darwin.close(fd) }
    unlink(socketPath)
  }

  private func acceptLoop(fd: Int32) {
    while true {
      var address = sockaddr_un()
      var length = socklen_t(MemoryLayout<sockaddr_un>.size)
      let client = withUnsafeMutablePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          Darwin.accept(fd, $0, &length)
        }
      }
      if client < 0 {
        if errno == EINTR { continue }
        break
      }
      handle(client: client)
      Darwin.close(client)
    }
  }

  private func handle(client: Int32) {
    var noSigPipe: Int32 = 1
    setsockopt(
      client, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe,
      socklen_t(MemoryLayout<Int32>.size))
    var command = ""
    var buffer = [UInt8](repeating: 0, count: 512)
    while command.utf8.count < 4096 {
      let count = buffer.withUnsafeMutableBytes {
        Darwin.recv(client, $0.baseAddress, $0.count, 0)
      }
      if count <= 0 { break }
      if let text = String(bytes: buffer[0..<count], encoding: .utf8) {
        command += text
      }
      if command.contains("\n") { break }
    }
    let line = command.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? command
    let response = response(for: line)
    guard var data = try? JSONEncoder().encode(response) else { return }
    data.append(0x0A)
    data.withUnsafeBytes { raw in
      guard let base = raw.baseAddress else { return }
      var offset = 0
      while offset < raw.count {
        let sent = Darwin.send(
          client, base.advanced(by: offset), raw.count - offset, 0)
        if sent <= 0 { break }
        offset += sent
      }
    }
  }

  private func response(for command: String) -> LLMControlResponse {
    let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let work: () -> LLMControlResponse = { [weak self] in
      guard let engine = self?.engine else {
        return LLMControlResponse(
          ok: false, error: "SushI is not running", mitsume: nil, nagamochi: nil)
      }
      switch trimmed {
      case "status":
        break
      case "start mitsume":
        engine.startMitsume()
      case "stop mitsume":
        engine.stopMitsume()
      case "start nagamochi":
        engine.startNagamochi()
      case "stop nagamochi":
        engine.stopNagamochi()
      default:
        return LLMControlResponse(
          ok: false, error: "unknown command", mitsume: nil, nagamochi: nil)
      }
      let status = engine.llmStatus
      return LLMControlResponse(
        ok: true, error: nil, mitsume: status.mitsume, nagamochi: status.nagamochi)
    }
    if Thread.isMainThread { return work() }
    return DispatchQueue.main.sync(execute: work)
  }
}
