#!/usr/bin/env bash
# Install (or update) the sdtv AppImage for the current user.
#
# Usage:
#   ./tool/install-appimage.sh                # install newest dist/sdtv-*.AppImage
#   ./tool/install-appimage.sh --build        # run tool/package-appimage.sh first
#   ./tool/install-appimage.sh PATH.AppImage  # install a specific file
#   ./tool/install-appimage.sh --rollback     # swap back to the previous AppImage
#   ./tool/install-appimage.sh --uninstall    # remove app, menu entry and icons
#
# The AppImage always lands at ~/Applications/sdtv.AppImage (override with
# SDTV_APPIMAGE_DIR), so the menu entry and any Steam shortcut keep working
# across updates. The one it replaces is kept as sdtv.AppImage.prev.
#
# Your data lives outside the AppImage and is never touched:
#   ~/.local/share/org.wangcow.SDTV/   playlists, logins, favorites, progress
#   ~/.cache/sdtv/art/                 artwork cache
#   ~/.config/sdtv/sdtv.env            overrides
# Before each update the settings file is backed up next to itself
# (shared_preferences.json.bak-<time>, newest 5 kept, mode 600: it holds
# provider logins).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_ID=org.wangcow.SDTV
DEST_DIR="${SDTV_APPIMAGE_DIR:-${HOME}/Applications}"
DEST="${DEST_DIR}/sdtv.AppImage"
DATA_HOME="${XDG_DATA_HOME:-${HOME}/.local/share}"
DESKTOP="${DATA_HOME}/applications/${APP_ID}.desktop"
ICON_PNG="${DATA_HOME}/icons/hicolor/256x256/apps/${APP_ID}.png"
ICON_SVG="${DATA_HOME}/icons/hicolor/scalable/apps/${APP_ID}.svg"
PREFS="${DATA_HOME}/${APP_ID}/shared_preferences.json"

usage() { sed -n '2,22p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

refresh_menus() {
  command -v update-desktop-database >/dev/null 2>&1 \
    && update-desktop-database -q "${DATA_HOME}/applications" 2>/dev/null || true
  command -v gtk-update-icon-cache >/dev/null 2>&1 \
    && gtk-update-icon-cache -q -t "${DATA_HOME}/icons/hicolor" 2>/dev/null || true
}

# A running AppImage is mounted at /tmp/.mount_sdtv*; its binary is
# <mount>/usr/bin/sdtv.
ensure_not_running() {
  if pgrep -f '\.mount_sdtv[^/]*/usr/bin/sdtv' >/dev/null 2>&1; then
    echo "error: sdtv is running. Quit it first, then run this again." >&2
    exit 1
  fi
}

backup_prefs() {
  [[ -f "${PREFS}" ]] || return 0
  local bak
  bak="${PREFS}.bak-$(date +%Y%m%d-%H%M%S)"
  cp -p "${PREFS}" "${bak}"
  chmod 600 "${bak}"
  echo "Settings backed up: ${bak}"
  # Keep the newest 5.
  # shellcheck disable=SC2012
  ls -1t "${PREFS}".bak-* 2>/dev/null | tail -n +6 | while read -r old; do
    rm -f -- "${old}"
  done
}

install_menu_entry() {
  mkdir -p "$(dirname "${DESKTOP}")" "$(dirname "${ICON_PNG}")" "$(dirname "${ICON_SVG}")"
  install -m644 "${ROOT}/branding/${APP_ID}-256.png" "${ICON_PNG}"
  install -m644 "${ROOT}/branding/${APP_ID}.svg" "${ICON_SVG}"
  sed -e "s|^Exec=.*|Exec=\"${DEST}\"|" \
      -e '/^X-AppImage-/d' \
      "${ROOT}/tool/appimage/${APP_ID}.desktop" > "${DESKTOP}.tmp"
  mv -f "${DESKTOP}.tmp" "${DESKTOP}"
  refresh_menus
}

BUILD=0
MODE=install
SRC=""
for arg in "$@"; do
  case "${arg}" in
    --build) BUILD=1 ;;
    --rollback) MODE=rollback ;;
    --uninstall) MODE=uninstall ;;
    -h|--help) usage; exit 0 ;;
    -*) echo "error: unknown option: ${arg}" >&2; exit 2 ;;
    *) SRC="${arg}" ;;
  esac
done

case "${MODE}" in
  uninstall)
    ensure_not_running
    rm -f -- "${DEST}" "${DEST}.prev" "${DESKTOP}" "${ICON_PNG}" "${ICON_SVG}"
    refresh_menus
    echo "Removed sdtv from ${DEST_DIR} and the app menu."
    echo "Your data was kept: ${DATA_HOME}/${APP_ID}/, ~/.cache/sdtv/, ~/.config/sdtv/"
    exit 0
    ;;
  rollback)
    if [[ ! -f "${DEST}.prev" ]]; then
      echo "error: no previous AppImage at ${DEST}.prev" >&2
      exit 1
    fi
    ensure_not_running
    mv -f "${DEST}" "${DEST}.rollback-tmp"
    mv -f "${DEST}.prev" "${DEST}"
    mv -f "${DEST}.rollback-tmp" "${DEST}.prev"
    echo "Swapped: ${DEST} is now the previous build (run --rollback again to undo)."
    echo "Settings are not rolled back. If needed, restore one of:"
    ls -1t "${PREFS}".bak-* 2>/dev/null | head -5 | sed 's/^/  /' || true
    exit 0
    ;;
esac

if [[ "${BUILD}" == "1" ]]; then
  if [[ -n "${SRC}" ]]; then
    echo "error: --build and a PATH are mutually exclusive" >&2
    exit 2
  fi
  "${ROOT}/tool/package-appimage.sh"
fi

if [[ -z "${SRC}" ]]; then
  # Newest build in dist/.
  SRC="$(ls -1t "${ROOT}"/dist/sdtv-*-x86_64.AppImage 2>/dev/null | head -1 || true)"
  if [[ -z "${SRC}" ]]; then
    echo "error: no dist/sdtv-*-x86_64.AppImage; run with --build or ./tool/package-appimage.sh" >&2
    exit 1
  fi
fi
if [[ ! -f "${SRC}" ]]; then
  echo "error: not found: ${SRC}" >&2
  exit 1
fi

ensure_not_running
mkdir -p "${DEST_DIR}"
backup_prefs

if [[ -f "${DEST}" ]]; then
  mv -f "${DEST}" "${DEST}.prev"
  echo "Previous AppImage kept: ${DEST}.prev"
fi
# Copy then rename, so the final path never holds a half-written file.
install -m755 "${SRC}" "${DEST}.new"
mv -f "${DEST}.new" "${DEST}"
install_menu_entry

echo ""
echo "Installed: ${DEST}  (from $(basename "${SRC}"))"
echo "Menu:      ${DESKTOP}"
if ! command -v mpv >/dev/null 2>&1 \
   && ! flatpak info io.mpv.Mpv >/dev/null 2>&1 \
   && ! flatpak info org.mpv.Mpv >/dev/null 2>&1; then
  echo ""
  echo "note: mpv not found. sdtv needs it to play video:"
  echo "      flatpak install flathub io.mpv.Mpv   (or Bazaar / Discover)"
fi
