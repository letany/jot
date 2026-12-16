#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
VENDOR_DIR="${ROOT_DIR}/Vendor/sherpa-onnx"
LIB_DIR="${VENDOR_DIR}/lib"
INCLUDE_DIR="${VENDOR_DIR}/include/sherpa-onnx/c-api"
MODEL_DIR="${VENDOR_DIR}/models"

SHERPA_VERSION="v2.0.4"
SHERPA_ARCHIVE="sherpa-onnx-${SHERPA_VERSION}-osx-arm64-shared-no-tts-lib.tar.bz2"
SHERPA_URL="https://github.com/k2-fsa/sherpa-onnx/releases/download/${SHERPA_VERSION}/${SHERPA_ARCHIVE}"
HEADER_URL="https://raw.githubusercontent.com/k2-fsa/sherpa-onnx/${SHERPA_VERSION}/sherpa-onnx/c-api/c-api.h"

MODEL_NAME="3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx"
MODEL_URL="https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/${MODEL_NAME}"

mkdir -p "${LIB_DIR}" "${INCLUDE_DIR}" "${MODEL_DIR}"

if [[ ! -f "${LIB_DIR}/libsherpa-onnx-c-api.dylib" ]]; then
    echo "Downloading ${SHERPA_ARCHIVE}..."
    TMP_DIR="$(mktemp -d)"
    trap 'rm -rf "${TMP_DIR}"' EXIT
    curl -fL --retry 3 --connect-timeout 15 -o "${TMP_DIR}/${SHERPA_ARCHIVE}" "${SHERPA_URL}"
    tar -xjf "${TMP_DIR}/${SHERPA_ARCHIVE}" -C "${TMP_DIR}"
    EXTRACTED_DIR="${TMP_DIR}/sherpa-onnx-${SHERPA_VERSION}-osx-arm64-shared-no-tts-lib"
    cp -a "${EXTRACTED_DIR}/lib/." "${LIB_DIR}/"
    echo "Installed sherpa-onnx dylibs into ${LIB_DIR}"
else
    echo "sherpa-onnx dylibs already present in ${LIB_DIR}"
fi

if [[ ! -f "${INCLUDE_DIR}/c-api.h" ]]; then
    echo "Downloading c-api.h (${SHERPA_VERSION})..."
    curl -fL --retry 3 --connect-timeout 15 -o "${INCLUDE_DIR}/c-api.h.tmp" "${HEADER_URL}"
    mv "${INCLUDE_DIR}/c-api.h.tmp" "${INCLUDE_DIR}/c-api.h"
    echo "Installed c-api.h into ${INCLUDE_DIR}"
else
    echo "c-api.h already present in ${INCLUDE_DIR}"
fi

if [[ ! -f "${MODEL_DIR}/${MODEL_NAME}" ]]; then
    echo "Downloading ${MODEL_NAME}..."
    curl -fL --retry 3 --connect-timeout 15 -o "${MODEL_DIR}/${MODEL_NAME}.tmp" "${MODEL_URL}"
    mv "${MODEL_DIR}/${MODEL_NAME}.tmp" "${MODEL_DIR}/${MODEL_NAME}"
    echo "Installed speaker verification model: ${MODEL_DIR}/${MODEL_NAME}"
else
    echo "Speaker verification model already present: ${MODEL_DIR}/${MODEL_NAME}"
fi
