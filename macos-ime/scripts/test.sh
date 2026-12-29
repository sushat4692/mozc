#!/usr/bin/env bash
# Copyright 2026 the SushI authors
# Portions derived from Mozc, Copyright 2010-2021 Google Inc.
#
# Licensed under the BSD 3-Clause License. See the LICENSE file.
# SPDX-License-Identifier: BSD-3-Clause

set -euo pipefail

# Run the tests against the data in macos-ime/build. Nothing is installed, no
# window is shown and the user's dictionary is not touched.
#
# Usage: macos-ime/scripts/test.sh [swift test arguments]

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IME_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

if [[ ! -f "${IME_DIR}/build/user_pos.tsv" || ! -f "${IME_DIR}/build/zero_query.tsv" ]]; then
  "${SCRIPT_DIR}/build.sh"
fi
# Optimized, because the accuracy test converts hundreds of sentences.
swift test -c release -Xswiftc -enable-testing \
  --package-path "${IME_DIR}" --scratch-path "${IME_DIR}/.build/tests" "$@"
