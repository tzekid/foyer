#!/usr/bin/env zsh
set -euo pipefail

SCRIPT_DIR="${0:a:h}"
PILOT_DIR="${SCRIPT_DIR:h}"
DEPS_DIR="${PILOT_DIR}/.deps"
TARGET_DIR="${DEPS_DIR}/FFmpegBuild"

PINNED_REPO="https://github.com/superuser404notfound/FFmpegBuild.git"
PINNED_TAG="4.2.2"
PINNED_SHA="1d079deaf86e1bc54e223951a77920bcb266db05"

mkdir -p "${DEPS_DIR}"

if [[ -d "${TARGET_DIR}/.git" ]]; then
    CURRENT_SHA="$(git -C "${TARGET_DIR}" rev-parse HEAD 2>/dev/null || true)"
    if [[ "${CURRENT_SHA}" == "${PINNED_SHA}" ]]; then
        echo "FFmpegBuild ${PINNED_TAG} (${PINNED_SHA}) already present."
        du -sh "${TARGET_DIR}"
        exit 0
    fi
    echo "Existing FFmpegBuild SHA '${CURRENT_SHA}' != '${PINNED_SHA}', refreshing..."
    rm -rf "${TARGET_DIR}"
fi

echo "Shallow-cloning FFmpegBuild ${PINNED_TAG} into ${TARGET_DIR}..."
git clone --depth 1 --branch "${PINNED_TAG}" --single-branch "${PINNED_REPO}" "${TARGET_DIR}"

ACTUAL_SHA="$(git -C "${TARGET_DIR}" rev-parse HEAD)"
if [[ "${ACTUAL_SHA}" != "${PINNED_SHA}" ]]; then
    echo "ERROR: Expected commit ${PINNED_SHA} for tag ${PINNED_TAG}, got ${ACTUAL_SHA}" >&2
    rm -rf "${TARGET_DIR}"
    exit 1
fi

echo "Verified FFmpegBuild ${PINNED_TAG} at ${ACTUAL_SHA}."
du -sh "${TARGET_DIR}"
