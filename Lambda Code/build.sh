#!/usr/bin/env bash
# Builds AWS Lambda deployment packages for the APRS notify functions.
#
# Produces, in ./dist:
#   APRS_notify.zip / APRS_SMS_processor.zip / APRS_watchdog.zip
#       Self-contained - handler module plus every dependency. Upload one to
#       each function and set the handler to <module>.lambda_handler.
#   aprs-dependencies-layer.zip + aprs-handlers-only.zip
#       Alternative split: publish the first as a Lambda layer, attach it to all
#       three functions, and upload the second (8 KB) as the function code.
#
# Dependencies are cross-built for the Lambda platform. twilio pulls in aiohttp,
# yarl, multidict, frozenlist, propcache and charset-normalizer, which are all
# compiled C extensions - building without the flags below on macOS or Windows
# yields a package that imports locally and fails on Lambda.

set -euo pipefail

PY_VERSION="3.12"
# Set ARCH=aarch64 to build for arm64/Graviton functions.
ARCH="${ARCH:-x86_64}"
PLATFORM="manylinux2014_${ARCH}"

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILD="${HERE}/.build"
DIST="${HERE}/dist"
MODULES=(APRS_notify APRS_SMS_processor APRS_watchdog)

rm -rf "${BUILD}" "${DIST}"
mkdir -p "${BUILD}/deps" "${DIST}"

echo "==> Installing dependencies (python${PY_VERSION}, ${PLATFORM})"
python3 -m pip install -r "${HERE}/requirements.txt" --target "${BUILD}/deps" \
    --implementation cp --python-version "${PY_VERSION}" \
    --platform "${PLATFORM}" --only-binary=:all: --quiet

echo "==> Stripping build artifacts"
find "${BUILD}/deps" -name '__pycache__' -type d -prune -exec rm -rf {} + 2>/dev/null || true
find "${BUILD}/deps" -name '*.pyc' -delete 2>/dev/null || true
rm -rf "${BUILD}/deps/bin"

echo "==> Verifying native wheels target Linux/${ARCH}"
if find "${BUILD}/deps" -name '*.dylib' -o -name '*-darwin.so' | grep -q .; then
    echo "ERROR: macOS binaries in package - the cross-build flags did not apply." >&2
    exit 1
fi
if ! find "${BUILD}/deps" -name "*.cpython-312-${ARCH}-linux-gnu.so" | grep -q .; then
    echo "ERROR: no cpython-312 Linux extensions found." >&2
    exit 1
fi

echo "==> Building self-contained function packages"
for mod in "${MODULES[@]}"; do
    stage="${BUILD}/stage_${mod}"
    rm -rf "${stage}"
    cp -a "${BUILD}/deps" "${stage}"
    cp "${HERE}/${mod}.py" "${stage}/"
    ( cd "${stage}" && zip -qr9X "${DIST}/${mod}.zip" . -x '.*' )
done

echo "==> Building layer + handlers-only packages"
rm -rf "${BUILD}/layer" "${BUILD}/thin"
mkdir -p "${BUILD}/layer/python" "${BUILD}/thin"
cp -a "${BUILD}/deps/." "${BUILD}/layer/python/"
( cd "${BUILD}/layer" && zip -qr9X "${DIST}/aprs-dependencies-layer.zip" python )
for mod in "${MODULES[@]}"; do cp "${HERE}/${mod}.py" "${BUILD}/thin/"; done
( cd "${BUILD}/thin" && zip -qr9X "${DIST}/aprs-handlers-only.zip" . )

rm -rf "${BUILD}"
echo "==> Done"
ls -lh "${DIST}"
