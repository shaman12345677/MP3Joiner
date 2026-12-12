#!/bin/bash
# MP3Joiner Download Script
# Stáhne nejnovější verzi z GitHub Releases a ověří základní integritu.
# Nespouštějte přes `curl | bash` — stáhněte skript, prohlédněte ho a spušťte lokálně.

set -euo pipefail

REPO="shaman12345677/MP3Joiner"
APP_NAME="MP3Joiner"
DOWNLOAD_DIR="${HOME}/Downloads"
EXPECTED_TEAM_ID="5VL45NGMHA"

echo "MP3Joiner Downloader"
echo "===================="

mkdir -p "$DOWNLOAD_DIR"

echo "Kontroluji nejnovější verzi..."
API_JSON="$(curl -fsSL "https://api.github.com/repos/${REPO}/releases/latest")"
LATEST_VERSION="$(printf '%s' "$API_JSON" | grep -m1 '"tag_name"' | cut -d'"' -f4 || true)"

if [[ -z "${LATEST_VERSION}" ]]; then
  echo "Chyba: nepodařilo se zjistit tag nejnovějšího release." >&2
  exit 1
fi

if ! [[ "${LATEST_VERSION}" =~ ^v?[0-9]+(\.[0-9]+){1,3}$ ]]; then
  echo "Chyba: podezřelý tag release: ${LATEST_VERSION}" >&2
  exit 1
fi

VERSION_NUMBER="${LATEST_VERSION#v}"
echo "Nejnovější verze: ${LATEST_VERSION}"

# Zkus obě konvenci názvů (workflow používá verzi bez 'v'; starší release mohou mít tag v názvu).
CANDIDATES=(
  "${APP_NAME}-${VERSION_NUMBER}.zip"
  "${APP_NAME}-${LATEST_VERSION}.zip"
)

ZIP_PATH=""
DOWNLOAD_URL=""
for ASSET in "${CANDIDATES[@]}"; do
  URL="https://github.com/${REPO}/releases/download/${LATEST_VERSION}/${ASSET}"
  echo "Zkouším: ${URL}"
  if curl -fsSL -o "${DOWNLOAD_DIR}/${ASSET}" "${URL}"; then
    ZIP_PATH="${DOWNLOAD_DIR}/${ASSET}"
    DOWNLOAD_URL="${URL}"
    break
  fi
  rm -f "${DOWNLOAD_DIR}/${ASSET}"
done

if [[ -z "${ZIP_PATH}" ]]; then
  echo "Chyba: nepodařilo se stáhnout ZIP asset pro ${LATEST_VERSION}." >&2
  exit 1
fi

EXTRACT_DIR="${DOWNLOAD_DIR}/${APP_NAME}-${VERSION_NUMBER}-extract"
echo "Staženo: ${DOWNLOAD_URL}"

if ! file "${ZIP_PATH}" | grep -qi 'zip'; then
  echo "Chyba: stažený soubor nevypadá jako ZIP." >&2
  exit 1
fi

rm -rf "${EXTRACT_DIR}"
mkdir -p "${EXTRACT_DIR}"
echo "Bezpečně rozbaluji do ${EXTRACT_DIR}..."
# Odmítni abs/.. cesty a symlinky PŘED zápisem; extract entry-by-entry.
python3 - "${ZIP_PATH}" "${EXTRACT_DIR}" <<'PY'
import os, sys, zipfile
src, dest = sys.argv[1], sys.argv[2]
os.makedirs(dest, exist_ok=True)
with zipfile.ZipFile(src) as zf:
    for info in zf.infolist():
        name = info.filename.replace("\\", "/")
        parts = [p for p in name.split("/") if p not in ("", ".")]
        if name.startswith("/") or any(p == ".." for p in parts):
            raise SystemExit(f"unsafe path: {name}")
        mode = (info.external_attr >> 16) & 0o170000
        if mode == 0o120000:
            raise SystemExit(f"symlink forbidden: {name}")
    root = os.path.realpath(dest)
    for info in zf.infolist():
        target = os.path.realpath(os.path.join(dest, info.filename))
        if not (target == root or target.startswith(root + os.sep)):
            raise SystemExit(f"escape: {info.filename}")
        if info.is_dir() or info.filename.endswith("/"):
            os.makedirs(target, exist_ok=True)
            continue
        os.makedirs(os.path.dirname(target), exist_ok=True)
        with zf.open(info, "r") as src_f, open(target, "wb") as out_f:
            out_f.write(src_f.read())
        # Obnov Unix mode (včetně executable bitu pro Contents/MacOS).
        perm = (info.external_attr >> 16) & 0o7777
        if perm:
            os.chmod(target, perm)
PY

APP_PATH="$(find "${EXTRACT_DIR}" -name "${APP_NAME}.app" -type d | head -n1 || true)"
if [[ -z "${APP_PATH}" ]]; then
  echo "Chyba: v archivu chybí ${APP_NAME}.app" >&2
  exit 1
fi

if command -v codesign >/dev/null 2>&1; then
  echo "Ověřuji podpis..."
  codesign --verify --deep --strict "${APP_PATH}"
  TEAM_LINE="$(codesign -dv --verbose=2 "${APP_PATH}" 2>&1 | grep 'TeamIdentifier=' || true)"
  if [[ "${TEAM_LINE}" != "TeamIdentifier=${EXPECTED_TEAM_ID}" ]]; then
    echo "Chyba: neočekávaný Team ID (${TEAM_LINE:-chybí})." >&2
    exit 1
  fi
  if command -v spctl >/dev/null 2>&1; then
    spctl --assess --type execute --verbose "${APP_PATH}" || {
      echo "Varování: Gatekeeper assessment selhalo — aplikaci neinstalujte, pokud neočekáváte unsigned build." >&2
      exit 1
    }
  fi
else
  echo "Varování: codesign není k dispozici — podpis neověřen." >&2
fi

echo "Hotovo."
echo "Aplikace: ${APP_PATH}"
echo "1. Přetáhněte ${APP_NAME}.app do /Applications"
echo "2. Spusťte aplikaci"
echo "Požadavek: macOS 14+, FFmpeg (brew install ffmpeg)"
