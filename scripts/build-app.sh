#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Jot"
DIST_DIR="${ROOT_DIR}/dist"
APP_BUNDLE="${DIST_DIR}/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
HELPERS_DIR="${CONTENTS_DIR}/Helpers"
FRAMEWORKS_DIR="${CONTENTS_DIR}/Frameworks"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"
MODELS_DIR="${RESOURCES_DIR}/models"

SHERPA_LIB_DIR="${ROOT_DIR}/Vendor/sherpa-onnx/lib"
SHERPA_MODEL_NAME="3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx"
SHERPA_MODEL_SRC="${ROOT_DIR}/Vendor/sherpa-onnx/models/${SHERPA_MODEL_NAME}"

CONFIGURATION="${1:-release}"

if [[ ! -f "${SHERPA_LIB_DIR}/libsherpa-onnx-c-api.dylib" || ! -f "${SHERPA_LIB_DIR}/libonnxruntime.dylib" || ! -f "${SHERPA_MODEL_SRC}" ]]; then
    echo "Voiceprint dependencies missing; running scripts/fetch-voiceprint-deps.sh..."
    "${ROOT_DIR}/scripts/fetch-voiceprint-deps.sh"
fi

echo "Building ${APP_NAME} and JotSpeakerHelper (${CONFIGURATION})..."
cd "${ROOT_DIR}"
swift build -c "${CONFIGURATION}"

BIN_DIR="$(swift build -c "${CONFIGURATION}" --show-bin-path)"
EXECUTABLE_PATH="${BIN_DIR}/MeetingFocusTodoApp"
HELPER_PATH="${BIN_DIR}/JotSpeakerHelper"

if [[ ! -f "${EXECUTABLE_PATH}" || ! -f "${HELPER_PATH}" ]]; then
    echo "Error: build outputs missing in ${BIN_DIR}" >&2
    exit 1
fi

rm -rf "${APP_BUNDLE}" "${DIST_DIR}/MeetingFocusTodo.app"
mkdir -p "${MACOS_DIR}" "${HELPERS_DIR}" "${FRAMEWORKS_DIR}" "${MODELS_DIR}"

cp "${EXECUTABLE_PATH}" "${MACOS_DIR}/MeetingFocusTodoApp"
chmod +x "${MACOS_DIR}/MeetingFocusTodoApp"

cp "${HELPER_PATH}" "${HELPERS_DIR}/JotSpeakerHelper"
chmod +x "${HELPERS_DIR}/JotSpeakerHelper"

cp "${ROOT_DIR}/Resources/Info.plist" "${CONTENTS_DIR}/Info.plist"

if [[ -f "${ROOT_DIR}/Resources/AppIcon.icns" ]]; then
    cp "${ROOT_DIR}/Resources/AppIcon.icns" "${RESOURCES_DIR}/AppIcon.icns"
fi

# Bundle original FP32 3D-Speaker CAM++ (sherpa-onnx + onnxruntime) for ephemeral JotSpeakerHelper
cp "${SHERPA_LIB_DIR}/libonnxruntime.dylib" "${FRAMEWORKS_DIR}/libonnxruntime.dylib"
cp "${SHERPA_LIB_DIR}/libsherpa-onnx-c-api.dylib" "${FRAMEWORKS_DIR}/libsherpa-onnx-c-api.dylib"
cp "${SHERPA_MODEL_SRC}" "${MODELS_DIR}/${SHERPA_MODEL_NAME}"

echo "Signing bundled voiceprint dylibs, helper, and ${APP_BUNDLE} with ad-hoc signature..."
codesign --force --sign - "${FRAMEWORKS_DIR}/libonnxruntime.dylib"
codesign --force --sign - "${FRAMEWORKS_DIR}/libsherpa-onnx-c-api.dylib"
codesign --force --sign - "${HELPERS_DIR}/JotSpeakerHelper"
codesign --force --deep --sign - --identifier "com.local.MeetingFocusTodo" "${APP_BUNDLE}"
codesign --verify --deep --strict "${APP_BUNDLE}"

echo "Built standalone app bundle: ${APP_BUNDLE}"
du -sh "${APP_BUNDLE}"
