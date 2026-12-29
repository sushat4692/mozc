// Copyright 2026 the SushI authors
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import Darwin
import Foundation

struct RuntimeInfo: Decodable, Equatable {
  let state: String
  let available: Bool
  let detail: String
}

struct ControlResponse: Decodable {
  let ok: Bool
  let error: String?
  let mitsume: RuntimeInfo?
  let nagamochi: RuntimeInfo?
}

final class SettingsModel: ObservableObject {
  @Published var mitsume: RuntimeInfo?
  @Published var nagamochi: RuntimeInfo?
  @Published var connectionError: String?
  @Published var actionError: String?
  @Published var lastUpdated: Date?
  @Published var isBusy = false

  private let socketPath = "/tmp/SushI-control-\(getuid()).sock"
  private let queue = DispatchQueue(label: "im.sush.SushISettings.control", qos: .userInitiated)
  private var timer: Timer?

  init() {
    refresh()
    timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
      self?.refresh()
    }
  }

  deinit {
    timer?.invalidate()
  }

  func refresh() {
    send("status", reportError: false)
  }

  func startMitsume() { send("start mitsume", reportError: true) }
  func stopMitsume() { send("stop mitsume", reportError: true) }
  func startNagamochi() { send("start nagamochi", reportError: true) }
  func stopNagamochi() { send("stop nagamochi", reportError: true) }

  private func send(_ command: String, reportError: Bool) {
    if reportError {
      DispatchQueue.main.async { [weak self] in self?.isBusy = true }
    }
    let path = socketPath
    queue.async { [weak self] in
      let response = Self.request(command, socketPath: path)
      DispatchQueue.main.async {
        guard let self else { return }
        if reportError { self.isBusy = false }
        guard let response else {
          self.connectionError = "SushI 入力メソッドに接続できません"
          self.mitsume = nil
          self.nagamochi = nil
          return
        }
        self.connectionError = nil
        if response.ok {
          self.actionError = nil
          self.mitsume = response.mitsume
          self.nagamochi = response.nagamochi
          self.lastUpdated = Date()
        } else if let error = response.error {
          self.actionError = error
        }
      }
    }
  }

  private static func request(_ command: String, socketPath: String) -> ControlResponse? {
    let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    defer { Darwin.close(fd) }

    var address = sockaddr_un()
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    address.sun_family = sa_family_t(AF_UNIX)
    let pathBytes = Array(socketPath.utf8)
    let maxPath = MemoryLayout.size(ofValue: address.sun_path)
    guard pathBytes.count < maxPath else { return nil }
    withUnsafeMutableBytes(of: &address.sun_path) { raw in
      let bytes = raw.bindMemory(to: UInt8.self)
      for (index, value) in pathBytes.enumerated() { bytes[index] = value }
      bytes[pathBytes.count] = 0
    }
    let connected = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard connected == 0 else { return nil }

    var one: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    var timeout = timeval(tv_sec: 2, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

    let payload = Array((command + "\n").utf8)
    var sentOffset = 0
    while sentOffset < payload.count {
      let sent = payload.withUnsafeBytes { raw in
        Darwin.send(fd, raw.baseAddress!.advanced(by: sentOffset), payload.count - sentOffset, 0)
      }
      if sent <= 0 { return nil }
      sentOffset += sent
    }
    Darwin.shutdown(fd, SHUT_WR)

    var responseData = Data()
    var buffer = [UInt8](repeating: 0, count: 2048)
    while responseData.count < 64 * 1024 {
      let count = buffer.withUnsafeMutableBytes {
        Darwin.recv(fd, $0.baseAddress, $0.count, 0)
      }
      if count <= 0 { break }
      responseData.append(buffer, count: count)
      if responseData.contains(0x0A) { break }
    }
    return try? JSONDecoder().decode(ControlResponse.self, from: responseData)
  }
}
