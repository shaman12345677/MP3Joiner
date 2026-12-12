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
#   SKIP_NOTARIZE=1     — jen codesign; asset BEZ „-notarized“; SHA256SUMS se merge (nesmaže notarizované hashe)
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
REPO="shaman12345677/MP3Joiner"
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

# DMG je volitelný — selhání podpisu nesmí zablokovat upload notarizovaného ZIPu.
DMG_PATH=""
if command -v hdiutil >/dev/null; then
  echo "==> hdiutil DMG (best-effort)"
  TMP_DMG="$(mktemp -d)/MP3Joiner"
  CANDIDATE="${DIST_DIR}/${DMG_NAME}"
  mkdir -p "${TMP_DMG}"
  cp -R "${APP_PATH}" "${TMP_DMG}/"
  ln -sf /Applications "${TMP_DMG}/Applications"
  if hdiutil create -volname "MP3Joiner" -srcfolder "${TMP_DMG}" -ov -format UDZO "${CANDIDATE}" \
    && codesign --force --timestamp --sign "${IDENTITY}" "${CANDIDATE}"; then
    DMG_PATH="${CANDIDATE}"
  else
    echo "Varování: DMG create/codesign selhalo — pokračuji jen se ZIPem." >&2
    rm -f "${CANDIDATE}"
  fi
fi

echo "==> SHA256SUMS (merge s existujícím release, ať SKIP_NOTARIZE nesmaže notarizované hashe)"
SUMS_PATH="${DIST_DIR}/SHA256SUMS"
NEW_SUMS="$(mktemp)"
(
  cd "${DIST_DIR}"
  shasum -a 256 "${ZIP_NAME}" > "${NEW_SUMS}"
  if [[ -n "${DMG_PATH}" && -f "${DMG_PATH}" ]]; then
    shasum -a 256 "${DMG_NAME}" >> "${NEW_SUMS}"
  fi
)

EXISTING_SUMS="$(mktemp)"
: > "${EXISTING_SUMS}"
if [[ -n "${GITHUB_TOKEN:-}" ]]; then
  echo "Varování: GITHUB_TOKEN je v env — unset před gh." >&2
  unset GITHUB_TOKEN
fi
unset GH_TOKEN || true

if ! command -v gh >/dev/null; then
  echo "gh CLI chybí — nainstaluj GitHub CLI a přihlas se: gh auth login" >&2
  exit 1
fi

REMOTE_HAS_SUMS=0
RELEASE_EXISTS=0
if gh release view "${TAG}" --repo "${REPO}" >/dev/null 2>&1; then
  RELEASE_EXISTS=1
fi

if [[ "${RELEASE_EXISTS}" -eq 1 ]]; then
  # Seznam assetů musí projít — při chybě NEhádej „žádné SUMS“ (to by clobber smazal hashe).
  ASSET_LIST="$(mktemp)"
  if ! gh release view "${TAG}" --repo "${REPO}" --json assets \
    --jq '.assets[].name' > "${ASSET_LIST}"; then
    echo "Chyba: nejde načíst assety release ${TAG} — upload přerušen (ochrana SHA256SUMS)." >&2
    rm -f "${ASSET_LIST}"
    exit 1
  fi
  if grep -qx 'SHA256SUMS' "${ASSET_LIST}"; then
    REMOTE_HAS_SUMS=1
  fi
  rm -f "${ASSET_LIST}"

  if [[ "${REMOTE_HAS_SUMS}" -eq 1 ]]; then
    # Bez úspěšného downloadu NEclobberuj — jinak zmizí notarizované hashe.
    if ! gh release download "${TAG}" --repo "${REPO}" --pattern SHA256SUMS \
      --dir "${DIST_DIR}" --clobber; then
      echo "Chyba: release má SHA256SUMS, ale stáhnout se nepovedlo — upload přerušen." >&2
      exit 1
    fi
    if [[ ! -s "${SUMS_PATH}" ]]; then
      echo "Chyba: stažený SHA256SUMS je prázdný — upload přerušen." >&2
      exit 1
    fi
    mv "${SUMS_PATH}" "${EXISTING_SUMS}"
  fi
fi

# Merge: zachovej řádky z existujícího SUMS, jejichž filename není v NEW_SUMS; pak přidej NEW.
python3 - "${EXISTING_SUMS}" "${NEW_SUMS}" "${SUMS_PATH}" <<'PY'
import sys
from pathlib import Path

existing_path, new_path, out_path = map(Path, sys.argv[1:])

def parse(path: Path) -> dict[str, str]:
    result: dict[str, str] = {}
    if not path.is_file() or path.stat().st_size == 0:
        return result
    for raw in path.read_text(encoding="utf-8", errors="replace").splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split()
        if len(parts) < 2:
            continue
        digest, name = parts[0].lower(), parts[1].lstrip("*")
        if len(digest) == 64:
            result[name] = digest
    return result

merged = parse(existing_path)
merged.update(parse(new_path))  # nové hashe přepíší jen stejná jména
lines = [f"{digest}  {name}\n" for name, digest in sorted(merged.items())]
out_path.write_text("".join(lines), encoding="utf-8")
print(out_path.read_text(encoding="utf-8"), end="")
PY
rm -f "${NEW_SUMS}" "${EXISTING_SUMS}"

echo "==> GitHub release ${TAG}"
if ! gh release view "${TAG}" --repo "${REPO}" >/dev/null 2>&1; then
  gh release create "${TAG}" \
    --repo "${REPO}" \
    --title "MP3Joiner ${VERSION}" \
    --notes "Autoupdate: macOS arm64 build + SHA256SUMS (Gatekeeper: jen -notarized asset)."
fi

# Po merge: pokud remote měl SUMS, výsledek musí obsahovat aspoň jeden dřívější notarizovaný hash
# NEBO jen naše nové soubory při prvním uploadu — už ověřeno výše přes REMOTE_HAS_SUMS + download.
if [[ "${REMOTE_HAS_SUMS}" -eq 1 && ! -s "${SUMS_PATH}" ]]; then
  echo "Chyba: po merge je SHA256SUMS prázdný — upload přerušen." >&2
  exit 1
fi

UPLOAD_FILES=("${ZIP_PATH}" "${SUMS_PATH}")
if [[ -n "${DMG_PATH}" && -f "${DMG_PATH}" ]]; then
  UPLOAD_FILES+=("${DMG_PATH}")
fi

gh release upload "${TAG}" "${UPLOAD_FILES[@]}" \
  --repo "${REPO}" \
  --clobber

echo "Hotovo. Release: https://github.com/${REPO}/releases/tag/${TAG}"
echo "Ověř v appce: menu → Zkontrolovat aktualizace… (běžící app musí být < ${VERSION})."
