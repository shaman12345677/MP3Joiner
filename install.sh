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

# Povol jen jednoduché tagy typu v1.0.2 / 1.0.2
if ! [[ "${LATEST_VERSION}" =~ ^v?[0-9]+(\.[0-9]+){1,3}$ ]]; then
  echo "Chyba: podezřelý tag release: ${LATEST_VERSION}" >&2
  exit 1
fi

VERSION_NUMBER="${LATEST_VERSION#v}"
echo "Nejnovější verze: ${LATEST_VERSION}"

DOWNLOAD_URL="https://github.com/${REPO}/releases/download/${LATEST_VERSION}/${APP_NAME}-${VERSION_NUMBER}.zip"
ZIP_PATH="${DOWNLOAD_DIR}/${APP_NAME}-${VERSION_NUMBER}.zip"
EXTRACT_DIR="${DOWNLOAD_DIR}/${APP_NAME}-${VERSION_NUMBER}-extract"

echo "Stahuji z: ${DOWNLOAD_URL}"
curl -fsSL -o "${ZIP_PATH}" "${DOWNLOAD_URL}"

# Ověř, že jsme dostali ZIP (ne HTML chybovou stránku)
if ! file "${ZIP_PATH}" | grep -qi 'zip'; then
  echo "Chyba: stažený soubor nevypadá jako ZIP." >&2
  exit 1
fi

rm -rf "${EXTRACT_DIR}"
mkdir -p "${EXTRACT_DIR}"
echo "Rozbaluji do ${EXTRACT_DIR}..."
unzip -o "${ZIP_PATH}" -d "${EXTRACT_DIR}" >/dev/null

APP_PATH="$(find "${EXTRACT_DIR}" -name "${APP_NAME}.app" -type d | head -n1 || true)"
if [[ -z "${APP_PATH}" ]]; then
  echo "Chyba: v archivu chybí ${APP_NAME}.app" >&2
  exit 1
fi

# Odmítni Zip Slip mimo extract dir
case "$(cd "$(dirname "${APP_PATH}")" && pwd)/$(basename "${APP_PATH}")" in
  "${EXTRACT_DIR}"/*) ;;
  *)
    echo "Chyba: cesta aplikace opouští cílový adresář." >&2
    exit 1
    ;;
esac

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
