// Copyright 2026 the SushI authors
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import Darwin
import Foundation
import XCTest

@testable import SushI

final class LLMRuntimeTests: XCTestCase {
  private func request(_ command: String, path: String) -> LLMControlResponse? {
    let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    defer { Darwin.close(fd) }
    var address = sockaddr_un()
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    withUnsafeMutableBytes(of: &address.sun_path) { raw in
      let ptr = raw.bindMemory(to: UInt8.self)
      for (i, value) in bytes.enumerated() { ptr[i] = value }
      ptr[bytes.count] = 0
    }
    let connected = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard connected == 0 else { return nil }
    let payload = Array((command + "\n").utf8)
    _ = payload.withUnsafeBytes { Darwin.send(fd, $0.baseAddress, payload.count, 0) }
    Darwin.shutdown(fd, SHUT_WR)
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 2048)
    while true {
      let n = buffer.withUnsafeMutableBytes { Darwin.recv(fd, $0.baseAddress, $0.count, 0) }
      if n <= 0 { break }
      data.append(buffer, count: n)
      if data.contains(0x0A) { break }
    }
    return try? JSONDecoder().decode(LLMControlResponse.self, from: data)
  }

  private func fetch(_ command: String, path: String) -> LLMControlResponse? {
    let done = expectation(description: command)
    var result: LLMControlResponse?
    DispatchQueue.global(qos: .userInitiated).async {
      let response = self.request(command, path: path)
      DispatchQueue.main.async {
        result = response
        done.fulfill()
      }
    }
    wait(for: [done], timeout: 5)
    return result
  }

  func testControlServerStatusAndCommands() throws {
    let path = "/tmp/sushi-control-test-\(getpid())-\(UUID().uuidString.prefix(8)).sock"
    let engine = TestData.engine()
    let server = LLMControlServer(socketPath: path)
    server.start(engine: engine)
    defer { server.stop() }
    XCTAssertTrue(FileManager.default.fileExists(atPath: path))

    let status = try XCTUnwrap(fetch("status", path: path))
    XCTAssertTrue(status.ok)
    XCTAssertEqual(status.mitsume?.state, .unavailable)
    XCTAssertEqual(status.nagamochi?.state, .unavailable)

    let stopped = try XCTUnwrap(fetch("stop mitsume", path: path))
    XCTAssertTrue(stopped.ok)
    let unknown = try XCTUnwrap(fetch("bogus", path: path))
    XCTAssertFalse(unknown.ok)
  }
}
