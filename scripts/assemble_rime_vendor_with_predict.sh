#!/bin/bash
# Assemble a full 13-framework vendor zip:
#   baseline 12 frameworks (byte-identical to the pinned octagram baseline) +
#   newly built librime-predict.xcframework
#
# Does not publish a GitHub Release; prints the archive path and SHA-256 so a
# human/agent can upload and then update config/rime-vendor-manifest.env.
set -euo pipefail

readonly ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly BUILD_ENV="${ROOT}/config/rime-predict-vendor-build.env"
readonly VENDOR_DIR="${ROOT}/Packages/RimeBridge/Vendor"
readonly DEFAULT_PLUGIN_XCF="${ROOT}/.build/predict-phase1a/out/librime-predict.xcframework"
readonly DEFAULT_OUT_DIR="${ROOT}/.build/predict-phase1a/out"

# shellcheck source=../config/rime-predict-vendor-build.env
source "${BUILD_ENV}"

OUT_DIR="${PREDICT_OUT_DIR:-${DEFAULT_OUT_DIR}}"
mkdir -p "${OUT_DIR}"
OUT_DIR="$(cd "${OUT_DIR}" && pwd)"
# Honour the same output root as the build script unless a path is passed.
PLUGIN_XCF="${1:-${OUT_DIR}/${PLUGIN_XCFRAMEWORK_NAME}}"

if [[ ! -d "${PLUGIN_XCF}" ]]; then
  printf 'Missing plugin XCFramework: %s\n' "${PLUGIN_XCF}" >&2
  printf 'Build it first: bash scripts/build_rime_predict_plugin.sh\n' >&2
  exit 1
fi

if [[ ! -f "${VENDOR_DIR}/.rime-vendor-receipt" ]]; then
  printf 'Baseline vendor receipt missing; refuse to assemble without provenance.\n' >&2
  exit 1
fi

# shellcheck disable=SC1091
source "${ROOT}/config/rime-vendor-manifest.env"
if [[ "${RIME_VENDOR_VERSION}" != "${BASELINE_RIME_VENDOR_VERSION}" ]]; then
  printf 'Working tree vendor pin is %s, expected baseline %s while assembling.\n' \
    "${RIME_VENDOR_VERSION}" "${BASELINE_RIME_VENDOR_VERSION}" >&2
  exit 1
fi

stage="${OUT_DIR}/vendor-stage"
rm -rf "${stage}"
mkdir -p "${stage}"

# Copy baseline frameworks unchanged.
for fw in "${RIME_VENDOR_FRAMEWORKS[@]}"; do
  if [[ ! -d "${VENDOR_DIR}/${fw}" ]]; then
    printf 'Missing baseline framework: %s\n' "${fw}" >&2
    exit 1
  fi
  ditto "${VENDOR_DIR}/${fw}" "${stage}/${fw}"
done

ditto "${PLUGIN_XCF}" "${stage}/librime-predict.xcframework"

# Provenance notice for the extended artifact.
cat >"${stage}/THIRD_PARTY_PREDICT_NOTICE.txt" <<EOF
librime-predict (predict / continuation RIME module)
Source: ${PREDICT_GIT_URL}
Commit: ${PREDICT_GIT_COMMIT}
Root LICENSE: BSD-3-Clause (Copyright (c) 2023, RIME Developers)
Baseline ABI vendor: ${BASELINE_RIME_VENDOR_VERSION}
  SHA-256: ${BASELINE_RIME_VENDOR_ARCHIVE_SHA256}
librime peer commit: ${LIBRIME_GIT_COMMIT}
EOF

# Contract check: exactly 13 frameworks + one provenance receipt at the root.
framework_count="$(find "${stage}" -maxdepth 1 -type d -name '*.xcframework' | wc -l | tr -d ' ')"
if [[ "${framework_count}" != "13" ]]; then
  printf 'Expected 13 frameworks in staging, found %s\n' "${framework_count}" >&2
  exit 1
fi

archive="${OUT_DIR}/${OUTPUT_RIME_VENDOR_ARCHIVE_NAME}"
rm -f "${archive}"
# Archive framework directories at the zip root (ensure_rime_vendor contract).
(
  cd "${stage}"
  zip -qry "${archive}" .
)

sha="$(shasum -a 256 "${archive}" | awk '{ print $1 }')"
printf 'version=%s\n' "${OUTPUT_RIME_VENDOR_VERSION}" >"${OUT_DIR}/assemble-receipt.env"
printf 'archive=%s\n' "${archive}" >>"${OUT_DIR}/assemble-receipt.env"
printf 'sha256=%s\n' "${sha}" >>"${OUT_DIR}/assemble-receipt.env"
printf 'frameworks=%s\n' "${framework_count}" >>"${OUT_DIR}/assemble-receipt.env"
printf 'baseline_version=%s\n' "${BASELINE_RIME_VENDOR_VERSION}" >>"${OUT_DIR}/assemble-receipt.env"
printf 'baseline_sha256=%s\n' "${BASELINE_RIME_VENDOR_ARCHIVE_SHA256}" >>"${OUT_DIR}/assemble-receipt.env"

printf 'Assembled archive:\n  %s\nSHA-256:\n  %s\n' "${archive}" "${sha}"
printf 'Next: publish as a GitHub Release asset named %s, then update config/rime-vendor-manifest.env\n' \
  "${OUTPUT_RIME_VENDOR_ARCHIVE_NAME}"
