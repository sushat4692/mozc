#!/usr/bin/env bash
# Copyright 2026 the SushI authors
# Portions derived from Mozc, Copyright 2010-2021 Google Inc.
#
# Licensed under the BSD 3-Clause License. See the LICENSE file.
# SPDX-License-Identifier: BSD-3-Clause

set -euo pipefail

# Build SushI.app (a minimal Swift InputMethodKit IME) using data from
# the parent mozc repository.
#
# Usage: macos-ime/scripts/build.sh [--rebuild-dict]

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IME_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
REPO_ROOT="$(cd "${IME_DIR}/.." && pwd)"
BUILD_DIR="${IME_DIR}/build"
APP_DIR="${BUILD_DIR}/SushI.app"
CONTENTS="${APP_DIR}/Contents"
DICT_OUT="${BUILD_DIR}/dictionary.mzd"
DICT_SRC="${REPO_ROOT}/src/data/dictionary_oss"

REBUILD_DICT=0
if [[ "${1:-}" == "--rebuild-dict" ]]; then
  REBUILD_DICT=1
fi

echo "==> swift build (release)"
swift build -c release --package-path "${IME_DIR}"

BIN_DIR="$(swift build -c release --package-path "${IME_DIR}" --show-bin-path)"

if [[ ${REBUILD_DICT} -eq 1 || ! -f "${DICT_OUT}" || ! -f "${BUILD_DIR}/user_pos.tsv" \
  || ! -f "${BUILD_DIR}/zero_query.tsv" || ! -f "${BUILD_DIR}/zero_query_number.tsv" ]]; then
  echo "==> compiling dictionary from ${DICT_SRC}"
  mkdir -p "${BUILD_DIR}"
  "${BIN_DIR}/sushi-dict" "${DICT_SRC}" "${DICT_OUT}"
fi

# Compile the Icon Composer document into an .icns fallback and Assets.car
# (which carries the light/dark/tinted appearances on recent macOS).
ICON_DIR="${BUILD_DIR}/icon"
rm -rf "${ICON_DIR}"
mkdir -p "${ICON_DIR}"
if ! xcrun actool "${IME_DIR}/Resources/SushI.icon" \
  --compile "${ICON_DIR}" \
  --platform macosx --minimum-deployment-target 13.0 \
  --app-icon SushI \
  --output-partial-info-plist "${ICON_DIR}/icon-info.plist" \
  --output-format human-readable-text > "${BUILD_DIR}/actool.log" 2>&1; then
  cat "${BUILD_DIR}/actool.log" >&2
  exit 1
fi
if [[ ! -f "${ICON_DIR}/SushI.icns" ]]; then
  cat "${BUILD_DIR}/actool.log" >&2
  echo "failed to compile SushI.icon" >&2
  exit 1
fi

echo "==> assembling ${APP_DIR}"
rm -rf "${APP_DIR}"
mkdir -p "${CONTENTS}/MacOS" "${CONTENTS}/Resources"
cp "${BIN_DIR}/SushI" "${CONTENTS}/MacOS/SushI"
cp "${IME_DIR}/Info.plist" "${CONTENTS}/Info.plist"
cp "${IME_DIR}/Resources/romanji-hiragana.tsv" "${CONTENTS}/Resources/"
cp "${IME_DIR}/Resources/hiragana-katakana.tsv" "${CONTENTS}/Resources/"
cp "${IME_DIR}/Resources/hiragana.tiff" "${IME_DIR}/Resources/direct.tiff" "${CONTENTS}/Resources/"
cp "${ICON_DIR}/SushI.icns" "${ICON_DIR}/Assets.car" "${CONTENTS}/Resources/"
cp -R "${IME_DIR}/Resources/English.lproj" "${CONTENTS}/Resources/"
cp -R "${IME_DIR}/Resources/Japanese.lproj" "${CONTENTS}/Resources/"
cp "${IME_DIR}/LICENSE" "${CONTENTS}/Resources/LICENSE.txt"
cp "${IME_DIR}/THIRD_PARTY_NOTICES.md" "${CONTENTS}/Resources/THIRD_PARTY_NOTICES.txt"
cp "${DICT_OUT}" "${CONTENTS}/Resources/dictionary.mzd"
cp "${BUILD_DIR}/user_pos.tsv" "${CONTENTS}/Resources/"
cp "${DICT_SRC}/collocation.txt" "${DICT_SRC}/collocation_suppression.txt" \
  "${BUILD_DIR}/zero_query.tsv" "${BUILD_DIR}/zero_query_number.tsv" \
  "${CONTENTS}/Resources/"
cp "${REPO_ROOT}/src/data/single_kanji/"{single_kanji.tsv,variant_rule.txt} \
  "${REPO_ROOT}/src/data/rules/cforms.def" "${IME_DIR}/Resources/ivs_variants.tsv" \
  "${IME_DIR}/Resources/Usage/usage_dict.txt" "${CONTENTS}/Resources/"
cp "${IME_DIR}/Resources/Usage/LICENSE" "${CONTENTS}/Resources/usage_dict_LICENSE"
cp "${REPO_ROOT}/src/data/symbol/"{symbol.tsv,ordering_rule.txt} "${CONTENTS}/Resources/"

# Optional nagamochi runtime. It is not stored in Git; stage it separately with
# scripts/stage-nagamochi.sh. Without it, SushI simply adds no model candidate.
NAGAMOCHI_DIR="${NAGAMOCHI_RUNTIME_DIR:-${BUILD_DIR}/nagamochi}"
if [[ -f "${NAGAMOCHI_DIR}/llama-server" && -f "${NAGAMOCHI_DIR}/model-Q5_K_M.gguf" ]]; then
  mkdir -p "${CONTENTS}/Resources/Nagamochi"
  cp -R "${IME_DIR}/Resources/Nagamochi/." "${CONTENTS}/Resources/Nagamochi/"
  cp -R "${NAGAMOCHI_DIR}/." "${CONTENTS}/Resources/Nagamochi/"
fi

# Optional Swift Mitsume scorer model. It is not stored in Git; stage it with
# scripts/stage-mitsume.sh. Without it, SushI skips Mitsume reranking.
MITSUME_DIR="${BUILD_DIR}/mitsume"
if [[ -f "${MITSUME_DIR}/config.json" && -f "${MITSUME_DIR}/vocab.json" \
  && -f "${MITSUME_DIR}/model.safetensors" ]]; then
  mkdir -p "${CONTENTS}/Resources/Mitsume"
  cp "${MITSUME_DIR}/config.json" "${MITSUME_DIR}/vocab.json" \
    "${MITSUME_DIR}/model.safetensors" "${CONTENTS}/Resources/Mitsume/"
  cp -R "${IME_DIR}/Resources/Mitsume/Licenses" "${CONTENTS}/Resources/Mitsume/"
fi

# The user dictionary editor and LLM settings apps, opened from the input menu.
EDITOR_APP="${CONTENTS}/Helpers/SushIDictionary.app"
mkdir -p "${EDITOR_APP}/Contents/MacOS" "${EDITOR_APP}/Contents/Resources"
cp "${BIN_DIR}/SushIDictionary" "${EDITOR_APP}/Contents/MacOS/"
cp "${IME_DIR}/Resources/Dictionary/Info.plist" "${EDITOR_APP}/Contents/"
cp "${ICON_DIR}/SushI.icns" "${BUILD_DIR}/user_pos.tsv" \
  "${EDITOR_APP}/Contents/Resources/"
cp "${IME_DIR}/LICENSE" "${IME_DIR}/THIRD_PARTY_NOTICES.md" \
  "${EDITOR_APP}/Contents/Resources/"

SETTINGS_APP="${CONTENTS}/Helpers/SushISettings.app"
mkdir -p "${SETTINGS_APP}/Contents/MacOS" "${SETTINGS_APP}/Contents/Resources"
cp "${BIN_DIR}/SushISettings" "${SETTINGS_APP}/Contents/MacOS/"
cp "${IME_DIR}/Resources/Settings/Info.plist" "${SETTINGS_APP}/Contents/"
cp "${ICON_DIR}/SushI.icns" "${SETTINGS_APP}/Contents/Resources/"
cp "${IME_DIR}/LICENSE" "${IME_DIR}/THIRD_PARTY_NOTICES.md" \
  "${SETTINGS_APP}/Contents/Resources/"

# InputMethodKit / LaunchServices expects a signed bundle (ad-hoc is enough
# for local development), with Info.plist bound into the signature.
codesign --force --deep --sign - "${APP_DIR}"

echo "==> built ${APP_DIR}"
