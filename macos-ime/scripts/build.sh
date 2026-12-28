#!/usr/bin/env bash
set -euo pipefail

# Build MozcLite.app (a minimal Swift InputMethodKit IME) using data from
# the parent mozc repository.
#
# Usage: macos-ime/scripts/build.sh [--rebuild-dict]

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IME_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
REPO_ROOT="$(cd "${IME_DIR}/.." && pwd)"
BUILD_DIR="${IME_DIR}/build"
APP_DIR="${BUILD_DIR}/MozcLite.app"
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
  "${BIN_DIR}/mozc-dict" "${DICT_SRC}" "${DICT_OUT}"
fi

echo "==> assembling ${APP_DIR}"
rm -rf "${APP_DIR}"
mkdir -p "${CONTENTS}/MacOS" "${CONTENTS}/Resources"
cp "${BIN_DIR}/MozcLite" "${CONTENTS}/MacOS/MozcLite"
cp "${IME_DIR}/Info.plist" "${CONTENTS}/Info.plist"
cp "${IME_DIR}/Resources/romanji-hiragana.tsv" "${CONTENTS}/Resources/"
cp "${IME_DIR}/Resources/hiragana-katakana.tsv" "${CONTENTS}/Resources/"
cp "${IME_DIR}/Resources/hiragana.tiff" "${CONTENTS}/Resources/"
cp "${IME_DIR}/Resources/product_icon.icns" "${CONTENTS}/Resources/"
cp -R "${IME_DIR}/Resources/English.lproj" "${CONTENTS}/Resources/"
cp -R "${IME_DIR}/Resources/Japanese.lproj" "${CONTENTS}/Resources/"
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

# The user dictionary editor, opened from the input menu.
EDITOR_APP="${CONTENTS}/Helpers/MozcLiteDictionary.app"
mkdir -p "${EDITOR_APP}/Contents/MacOS" "${EDITOR_APP}/Contents/Resources"
cp "${BIN_DIR}/MozcLiteDictionary" "${EDITOR_APP}/Contents/MacOS/"
cp "${IME_DIR}/Resources/Dictionary/Info.plist" "${EDITOR_APP}/Contents/"
cp "${IME_DIR}/Resources/product_icon.icns" "${BUILD_DIR}/user_pos.tsv" \
  "${EDITOR_APP}/Contents/Resources/"

# InputMethodKit / LaunchServices expects a signed bundle (ad-hoc is enough
# for local development), with Info.plist bound into the signature.
codesign --force --deep --sign - "${APP_DIR}"

echo "==> built ${APP_DIR}"
