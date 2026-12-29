#!/usr/bin/env bash
# Copyright 2026 the SushI authors
#
# Licensed under the BSD 3-Clause License. See the LICENSE file.
# SPDX-License-Identifier: BSD-3-Clause

set -euo pipefail

# Copy a built llama-server, its dylibs and the pinned nagamochi model into
# macos-ime/build/nagamochi, where build.sh finds them. The model is not in
# Git; verify its exact identity before bundling it.
#
# Usage: macos-ime/scripts/stage-nagamochi.sh <llama.cpp/build/bin> <model-Q5_K_M.gguf>

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IME_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
BIN_DIR="${1:-}"
MODEL="${2:-}"
DEST="${IME_DIR}/build/nagamochi"
EXPECTED_SHA256="bac5d6a0e9dd3a110c51b242eb9239f278e1bf8a5747a8611de8b0af9743c05c"

if [[ -z "${BIN_DIR}" || -z "${MODEL}" || ! -x "${BIN_DIR}/llama-server" || ! -f "${MODEL}" ]]; then
  echo "usage: $0 <llama.cpp/build/bin> <model-Q5_K_M.gguf>" >&2
  exit 1
fi

actual="$(shasum -a 256 "${MODEL}" | awk '{print $1}')"
if [[ "${actual}" != "${EXPECTED_SHA256}" ]]; then
  echo "model SHA-256 mismatch: ${actual}" >&2
  exit 1
fi

rm -rf "${DEST}"
mkdir -p "${DEST}"
cp "${BIN_DIR}/llama-server" "${DEST}/"
cp -P "${BIN_DIR}"/*.dylib "${DEST}/"
cp "${MODEL}" "${DEST}/model-Q5_K_M.gguf"

# Make the bundle self-contained: no build-directory or Homebrew paths.
if otool -L "${DEST}/llama-server" | grep -E '^[[:space:]]+(/opt/homebrew|/usr/local|/Users/)' >/dev/null; then
  echo "llama-server has an external non-system dependency:" >&2
  otool -L "${DEST}/llama-server" >&2
  exit 1
fi
for file in "${DEST}/llama-server" "${DEST}"/*.dylib; do
  [[ -L "${file}" ]] && continue
  while IFS= read -r rpath; do
    [[ -z "${rpath}" || "${rpath}" == "@executable_path" ]] && continue
    install_name_tool -delete_rpath "${rpath}" "${file}" 2>/dev/null || true
  done < <(otool -l "${file}" | awk '/LC_RPATH/{getline; getline; sub(/^[ \t]*path /, ""); sub(/ \(offset.*/, ""); print}')
  install_name_tool -add_rpath "@executable_path" "${file}" 2>/dev/null || true
  codesign --force --sign - "${file}" >/dev/null 2>&1 || true
done

echo "staged ${DEST}"
