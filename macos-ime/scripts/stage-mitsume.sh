#!/usr/bin/env bash
# Copyright 2026 the SushI authors
#
# Licensed under the BSD 3-Clause License. See the LICENSE file.
# SPDX-License-Identifier: BSD-3-Clause

set -euo pipefail

# Stage the three files needed by the Swift Mitsume scorer into
# macos-ime/build/mitsume. No lexicon.dict or english.dat is copied.
#
# Usage:
#   macos-ime/scripts/stage-mitsume.sh [local-directory]
# With no argument, download the pinned model revision from Hugging Face.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IME_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
DEST="${IME_DIR}/build/mitsume"
REVISION="5a215cb9b37b307a8c61a879e15b4e9a82296b9a"
BASE_URL="https://huggingface.co/sizumita/mitsume-v1-nano/resolve/${REVISION}"
SOURCE="${1:-}"

declare -a files=(
  "config.json 4eb058ebef9c0089b3802c73b163e7cd06eeaf9b7590e7e19475766f7349f2ca"
  "vocab.json 14cc2904402d95ee037070133d0964663d34145d189dbc9997950d4d8c577bb7"
  "model.safetensors 1033a6026f485999dbfff62eac9aed7956bcdbcb2ab6f8a6eace09eb7d6f9a79"
)

TMP="$(mktemp -d)"
trap 'rm -rf "${TMP}"' EXIT
for entry in "${files[@]}"; do
  read -r name expected <<<"${entry}"
  if [[ -n "${SOURCE}" ]]; then
    if [[ ! -f "${SOURCE}/${name}" ]]; then
      echo "missing ${SOURCE}/${name}" >&2
      exit 1
    fi
    cp "${SOURCE}/${name}" "${TMP}/${name}"
  else
    curl -L --fail --silent --show-error --max-time 180 \
      "${BASE_URL}/${name}" -o "${TMP}/${name}"
  fi
  actual="$(shasum -a 256 "${TMP}/${name}" | awk '{print $1}')"
  if [[ "${actual}" != "${expected}" ]]; then
    echo "${name} SHA-256 mismatch: ${actual}" >&2
    exit 1
  fi
done

rm -rf "${DEST}"
mkdir -p "${DEST}"
cp "${TMP}/config.json" "${TMP}/vocab.json" "${TMP}/model.safetensors" "${DEST}/"
echo "staged ${DEST}"
