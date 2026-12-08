#!/bin/bash
# Build the host `build_predict` tool from the pinned librime + librime-predict
# trees. The output binary turns a `key<TAB>value<TAB>weight` stream into a
# read-only `predict.db` (Rime::Predict/1.0).
#
# Pins (must match config/rime-predict-vendor-build.env):
#   librime 1300e568967feeeedd72028c7cb5ef9151f7fb37
#   librime-predict 920bd41ebf6f9bf6855d14fbe80212e54e749791 (BSD-3-Clause)
#
# Usage: build_predict_db_tool.sh <output-binary> [work-dir]
set -euo pipefail

readonly ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly OUTPUT="${1:?usage: build_predict_db_tool.sh <output-binary> [work-dir]}"
readonly WORK_DIR="${2:-${ROOT}/.build/predict-db-tool}"
readonly LIBRIME_GIT_URL="https://github.com/rime/librime.git"
readonly LIBRIME_GIT_COMMIT="1300e568967feeeedd72028c7cb5ef9151f7fb37"
readonly PREDICT_GIT_URL="https://github.com/rime/librime-predict.git"
readonly PREDICT_GIT_COMMIT="920bd41ebf6f9bf6855d14fbe80212e54e749791"

log() { printf '[predict-db-tool] %s\n' "$*" >&2; }

checkout() {
  # $1 url, $2 commit, $3 destination
  local url="$1" commit="$2" dest="$3"
  if [[ -d "${dest}/.git" ]]; then
    git -C "${dest}" fetch --depth 1 origin "${commit}"
    git -C "${dest}" checkout --force "${commit}"
  else
    rm -rf "${dest}"
    git clone --filter=blob:none "${url}" "${dest}"
    git -C "${dest}" checkout --force "${commit}"
  fi
  local got
  got="$(git -C "${dest}" rev-parse HEAD)"
  [[ "${got}" == "${commit}" ]] || {
    printf 'commit mismatch: expected %s got %s\n' "${commit}" "${got}" >&2
    exit 1
  }
}

mkdir -p "${WORK_DIR}"
readonly WORK_DIR_ABS="$(cd "${WORK_DIR}" && pwd)"
checkout "${LIBRIME_GIT_URL}" "${LIBRIME_GIT_COMMIT}" "${WORK_DIR_ABS}/librime"
git -C "${WORK_DIR_ABS}/librime" submodule sync --recursive
git -C "${WORK_DIR_ABS}/librime" submodule update --init --depth 1 --recursive
checkout "${PREDICT_GIT_URL}" "${PREDICT_GIT_COMMIT}" "${WORK_DIR_ABS}/librime/plugins/predict"

grep -q 'BSD 3-Clause License' "${WORK_DIR_ABS}/librime/plugins/predict/LICENSE" || {
  printf 'pinned predict LICENSE is not BSD-3-Clause\n' >&2
  exit 1
}

BUILD_DIR="${WORK_DIR_ABS}/build"
rm -rf "${BUILD_DIR}"
mkdir -p "${BUILD_DIR}"

BOOST_ARG=""
if [[ -d /opt/homebrew/include/boost ]]; then
  BOOST_ARG="-DBoost_INCLUDE_DIR=/opt/homebrew/include"
else
  # Host lacks Boost headers: use the same pinned tarball as the plugin build.
  BOOST_VERSION="1.91.0"
  BOOST_DIRNAME="boost_1_91_0"
  BOOST_URL="https://archives.boost.io/release/1.91.0/source/boost_1_91_0.tar.bz2"
  BOOST_SHA256="de5e6b0e4913395c6bdfa90537febd9028ea4c0735d2cdb0cd9b45d5f51264f5"
  if [[ ! -d "${WORK_DIR_ABS}/${BOOST_DIRNAME}/boost" ]]; then
    curl --fail --location --retry 3 \
      --output "${WORK_DIR_ABS}/${BOOST_DIRNAME}.tar.bz2" "${BOOST_URL}" >&2
    got_sha="$(shasum -a 256 "${WORK_DIR_ABS}/${BOOST_DIRNAME}.tar.bz2" | awk '{print $1}')"
    [[ "${got_sha}" == "${BOOST_SHA256}" ]] || { printf 'Boost SHA mismatch\n' >&2; exit 1; }
    tar -xjf "${WORK_DIR_ABS}/${BOOST_DIRNAME}.tar.bz2" -C "${WORK_DIR_ABS}"
  fi
  BOOST_ARG="-DBoost_INCLUDE_DIR=${WORK_DIR_ABS}/${BOOST_DIRNAME}"
fi

log "Configuring host build"
cmake -S "${WORK_DIR_ABS}/librime" -B "${BUILD_DIR}" \
  -DCMAKE_BUILD_TYPE=Release \
  -DBUILD_TOOLS=ON \
  -DBUILD_TEST=OFF \
  -DBUILD_DATA=OFF \
  -DBUILD_SAMPLE=OFF \
  -DBUILD_SHARED_LIBS=OFF \
  ${BOOST_ARG:+"$BOOST_ARG"} >&2

log "Building build_predict"
cmake --build "${BUILD_DIR}" --target build_predict --parallel >&2

BINARY="$(find "${BUILD_DIR}" -type f -name 'build_predict' -perm -111 -print -quit)"
[[ -n "${BINARY}" ]] || {
  printf 'build_predict binary not found under %s\n' "${BUILD_DIR}" >&2
  exit 1
}
mkdir -p "$(dirname "${OUTPUT}")"
cp -f "${BINARY}" "${OUTPUT}"
chmod +x "${OUTPUT}"
shasum -a 256 "${OUTPUT}"