#!/usr/bin/env bash
# Copyright 2026 the SushI authors
# Portions derived from Mozc, Copyright 2010-2021 Google Inc.
#
# Licensed under the BSD 3-Clause License. See the LICENSE file.
# SPDX-License-Identifier: BSD-3-Clause

set -euo pipefail

# Build and install SushI.app into ~/Library/Input Methods.
#
# After installing:
#   1. Log out and back in (or reboot) so macOS registers the input source.
#   2. Add "SushI" in System Settings > Keyboard > Input Sources.
#   3. Switch to it with the system input source shortcut (e.g. Ctrl+Space).

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IME_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
APP_DIR="${IME_DIR}/build/SushI.app"

SYSTEM_INSTALL=0
BUILD_ARGS=()
for arg in "$@"; do
  if [[ "${arg}" == "--system" ]]; then
    SYSTEM_INSTALL=1
  else
    BUILD_ARGS+=("${arg}")
  fi
done

"${SCRIPT_DIR}/build.sh" "${BUILD_ARGS[@]}"

if [[ ${SYSTEM_INSTALL} -eq 1 ]]; then
  DEST_ROOT="/Library/Input Methods"
  DEST_DIR="${DEST_ROOT}/SushI.app"
  echo "==> installing to ${DEST_DIR} (requires admin password)"
  sudo mkdir -p "${DEST_ROOT}"
  sudo rm -rf "${DEST_DIR}"
  sudo cp -R "${APP_DIR}" "${DEST_DIR}"
  sudo chown -R root:wheel "${DEST_DIR}"
  # Avoid duplicate bundle IDs, which make imklaunchagent ignore both copies.
  rm -rf "${HOME}/Library/Input Methods/SushI.app"
else
  DEST_DIR="${HOME}/Library/Input Methods/SushI.app"
  if [[ -d "/Library/Input Methods/SushI.app" ]]; then
    echo "ERROR: /Library/Input Methods/SushI.app already exists." >&2
    echo "Installing another copy with the same bundle ID makes imklaunchagent" >&2
    echo "ignore both. Update the system copy instead:" >&2
    echo "  macos-ime/scripts/install.sh --system" >&2
    echo "or remove it first:" >&2
    echo "  sudo rm -rf \"/Library/Input Methods/SushI.app\"" >&2
    exit 1
  fi
  echo "==> installing to ${DEST_DIR}"
  mkdir -p "${HOME}/Library/Input Methods"
  rm -rf "${DEST_DIR}"
  cp -R "${APP_DIR}" "${DEST_DIR}"
fi

# Restart the IME process and refresh the input-source cache without logout.
pkill -x SushI 2>/dev/null || true
killall imklaunchagent 2>/dev/null || true
killall TextInputMenuAgent 2>/dev/null || true

echo "Installed to ${DEST_DIR}."
echo "If SushI still does not appear after a few seconds, log out and back in,"
echo "then enable SushI in System Settings > Keyboard > Input Sources."
