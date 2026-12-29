// Copyright 2026 the SushI authors
//
// Licensed under the BSD 3-Clause License. See the LICENSE file.
// SPDX-License-Identifier: BSD-3-Clause

import Foundation

enum LLMRuntimeState: String, Codable {
  case unavailable
  case stopped
  case starting
  case running
  case error
}

struct LLMRuntimeInfo: Codable, Equatable {
  let state: LLMRuntimeState
  let available: Bool
  let detail: String
}

struct LLMStatusPayload: Codable, Equatable {
  let mitsume: LLMRuntimeInfo
  let nagamochi: LLMRuntimeInfo
}

struct LLMControlResponse: Codable {
  let ok: Bool
  let error: String?
  let mitsume: LLMRuntimeInfo?
  let nagamochi: LLMRuntimeInfo?
}
