#!/bin/bash
# Mac worker: build + notarizace + upload GitHub Release s SHA256SUMS.
# Spouštět na MacBooku s Xcode + přihlášeným `gh` (uživatelský účet, NE ambient GITHUB_TOKEN).
#
# Použití:
#   cd /path/to/MP3Joiner
#   git checkout cursor/security-fixes-a8d0 && git pull
#   ./scripts/mac-release-upload.sh 1.0.3
#
# Volitelné env:
#   SKIP_NOTARIZE=1     — jen codesign; asset BEZ „-notarized“ (nepíše přes notarizovaný release)
#   CODE_SIGN_IDENTITY  — default "Developer ID Application"
#   TEAM_ID             — default 5VL45NGMHA
#   APPLE_ID / APP_PASSWORD / TEAM_ID — pro notarytool (keychain profil lepší)

set -euo pipefail

VERSION="${1:-}"
if [[ -z "${VERSION}" ]]; then
  echo "Usage: $0 <version>   např. $0 1.0.3" >&2
  exit 1
fi
VERSION="${VERSION#v}"
TAG="v${VERSION}"
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${REPO_ROOT}"

IDENTITY="${CODE_SIGN_IDENTITY:-Developer ID Application}"
TEAM_ID="${TEAM_ID:-5VL45NGMHA}"
ENTITLEMENTS="${REPO_ROOT}/MP3Joiner/MP3Joiner.entitlements"
DIST_DIR="${REPO_ROOT}/dist/release-${VERSION}"
APP_PATH="${REPO_ROOT}/build/Build/Products/Release/MP3Joiner.app"

NOTARIZED=1
if [[ "${SKIP_NOTARIZE:-0}" == "1" ]]; then
  NOTARIZED=0
fi
if [[ "${NOTARIZED}" -eq 1 ]]; then
  SUFFIX="macos-arm64-notarized"
else
  SUFFIX="macos-arm64"
fi
ZIP_NAME="MP3Joiner-${VERSION}-${SUFFIX}.zip"
DMG_NAME="MP3Joiner-${VERSION}-${SUFFIX}.dmg"

echo "==> Repo: ${REPO_ROOT}"
echo "==> Verze: ${VERSION} (tag ${TAG})"
echo "==> Asset suffix: ${SUFFIX}"
echo "==> Arch: $(uname -m) (očekává se arm64)"

test -f "${ENTITLEMENTS}" || {
  echo "Chybí entitlements: ${ENTITLEMENTS}" >&2
  exit 1
}

mkdir -p "${DIST_DIR}"

echo "==> xcodebuild Release"
rm -rf "${REPO_ROOT}/build"
xcodebuild \
  -project MP3Joiner.xcodeproj \
  -scheme MP3Joiner \
  -configuration Release \
  -derivedDataPath build \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY="${IDENTITY}" \
  DEVELOPMENT_TEAM="${TEAM_ID}" \
  CODE_SIGN_ENTITLEMENTS="${ENTITLEMENTS}" \
  OTHER_CODE_SIGN_FLAGS="--timestamp" \
  build

test -d "${APP_PATH}"

echo "==> codesign --deep --options runtime --timestamp + entitlements"
codesign --force --deep --options runtime --timestamp \
  --entitlements "${ENTITLEMENTS}" \
  --sign "${IDENTITY}" \
  "${APP_PATH}"
codesign --verify --deep --strict "${APP_PATH}"

ZIP_PATH="${DIST_DIR}/${ZIP_NAME}"
echo "==> zip ${ZIP_NAME}"
ditto -c -k --keepParent "${APP_PATH}" "${ZIP_PATH}"

if [[ "${NOTARIZED}" -eq 1 ]]; then
  echo "==> notarytool submit (vyžaduje Apple ID / keychain profil)"
  if xcrun notarytool history --keychain-profile "notarytool-profile" >/dev/null 2>&1; then
    xcrun notarytool submit "${ZIP_PATH}" --keychain-profile "notarytool-profile" --wait
  elif [[ -n "${APPLE_ID:-}" && -n "${APP_PASSWORD:-}" ]]; then
    xcrun notarytool submit "${ZIP_PATH}" \
      --apple-id "${APPLE_ID}" \
      --password "${APP_PASSWORD}" \
      --team-id "${TEAM_ID}" \
      --wait
  else
    echo "Chybí notarytool credentials. Nastav keychain profil „notarytool-profile“ nebo APPLE_ID+APP_PASSWORD," >&2
    echo "nebo spusť SKIP_NOTARIZE=1 (nahraje asset BEZ -notarized; Gatekeeper update nepřijme)." >&2
    exit 1
  fi
  xcrun stapler staple "${APP_PATH}" || true
  rm -f "${ZIP_PATH}"
  ditto -c -k --keepParent "${APP_PATH}" "${ZIP_PATH}"
fi

DMG_PATH="${DIST_DIR}/${DMG_NAME}"
if command -v hdiutil >/dev/null; then
  echo "==> hdiutil DMG"
  TMP_DMG="$(mktemp -d)/MP3Joiner"
  mkdir -p "${TMP_DMG}"
  cp -R "${APP_PATH}" "${TMP_DMG}/"
  ln -sf /Applications "${TMP_DMG}/Applications"
  hdiutil create -volname "MP3Joiner" -srcfolder "${TMP_DMG}" -ov -format UDZO "${DMG_PATH}"
  codesign --force --timestamp --sign "${IDENTITY}" "${DMG_PATH}"
fi

echo "==> SHA256SUMS"
(
  cd "${DIST_DIR}"
  shasum -a 256 "${ZIP_NAME}" > SHA256SUMS
  if [[ -f "${DMG_NAME}" ]]; then
    shasum -a 256 "${DMG_NAME}" >> SHA256SUMS
  fi
  cat SHA256SUMS
)

echo "==> GitHub release ${TAG}"
if ! command -v gh >/dev/null; then
  echo "gh CLI chybí — nainstaluj GitHub CLI a přihlas se: gh auth login" >&2
  exit 1
fi

if [[ -n "${GITHUB_TOKEN:-}" ]]; then
  echo "Varování: GITHUB_TOKEN je v env — pro upload použij: gh auth login && unset GITHUB_TOKEN" >&2
  unset GITHUB_TOKEN
fi
unset GH_TOKEN || true

if ! gh release view "${TAG}" --repo shaman12345677/MP3Joiner >/dev/null 2>&1; then
  gh release create "${TAG}" \
    --repo shaman12345677/MP3Joiner \
    --title "MP3Joiner ${VERSION}" \
    --notes "Autoupdate: macOS arm64 build + SHA256SUMS (Gatekeeper: jen -notarized asset)."
fi

UPLOAD_FILES=("${DIST_DIR}/${ZIP_NAME}" "${DIST_DIR}/SHA256SUMS")
if [[ -f "${DMG_PATH}" ]]; then
  UPLOAD_FILES+=("${DMG_PATH}")
fi

# Bez --clobber na notarizované jméno při SKIP — jména se liší (viz SUFFIX).
gh release upload "${TAG}" "${UPLOAD_FILES[@]}" \
  --repo shaman12345677/MP3Joiner \
  --clobber

echo "Hotovo. Release: https://github.com/shaman12345677/MP3Joiner/releases/tag/${TAG}"
echo "Ověř v appce: menu → Zkontrolovat aktualizace… (běžící app musí být < ${VERSION})."
