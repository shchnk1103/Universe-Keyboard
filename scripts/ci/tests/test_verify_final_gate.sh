#!/usr/bin/env bash
set -euo pipefail

script="scripts/ci/verify_final_gate.sh"

expect_failure() {
  if bash "$script" "$@" >/dev/null 2>&1; then
    echo "expected final gate failure for: $*" >&2
    exit 1
  fi
}

# full: every heavy job succeeded
bash "$script" success success true success success success success success success >/dev/null

# docs_only: every heavy job skipped
bash "$script" success success false skipped skipped skipped skipped skipped skipped >/dev/null

expect_failure failure success true success success success success success success
expect_failure success failure true success success success success success success
expect_failure success success "" success success success success success success

# full path cannot accept skip/failure/cancel/missing on any heavy job
expect_failure success success true skipped success success success success success
expect_failure success success true success failure success success success success
expect_failure success success true success success cancelled success success success
expect_failure success success true success success success success
expect_failure success success true success success success success skipped success

# docs_only cannot accept success/failure/missing on any heavy job
expect_failure success success false success skipped skipped skipped skipped skipped
expect_failure success success false skipped skipped failure skipped skipped skipped
expect_failure success success false skipped skipped skipped skipped
expect_failure success success false skipped skipped skipped skipped skipped success

# legacy four-argument calling convention is no longer a valid matrix
expect_failure success success success true

echo "PASS final gate result matrix"

for row in \
  'keyboard_ui_only success skipped skipped success skipped success' \
  'app_only success skipped skipped success skipped success' \
  'app_sync_only success skipped skipped success success success' \
  'rimebridge_only success skipped success success skipped success' \
  'rimebridge_sync_only success skipped success success success success' \
  'keyboardcore_only success success skipped skipped skipped skipped' \
  'keyboardcore_rimebridge success success success skipped skipped skipped' \
  'keyboard_ui_keyboardcore success success skipped success skipped success' \
  'app_keyboardcore success success skipped success skipped success' \
  'keyboard_ui_rimebridge success skipped success success skipped success' \
  'localization_only success skipped skipped skipped skipped success'; do
  read -r -a fields <<< "$row"
  bash "$script" success success "${fields[@]}" >/dev/null
  for i in {1..6}; do
    modified=("${fields[@]}")
    if [[ ${modified[$i]} == success ]]; then modified[$i]=skipped; else modified[$i]=success; fi
    if bash "$script" success success "${modified[@]}" >/dev/null 2>&1; then
      echo "Unexpected pass for $row at $i" >&2
      exit 1
    fi
  done
done
