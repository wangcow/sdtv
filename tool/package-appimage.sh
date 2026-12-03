#!/usr/bin/env bash
# Build dist/sdtv-x86_64.AppImage in an Ubuntu 22.04 container (podman).
#
# Usage:  ./tool/package-appimage.sh            # build image if needed, package
#         ./tool/package-appimage.sh --rebuild  # rebuild the container image too
#
# The repo is mounted read-only and copied inside the container, so the host's
# build/, .dart_tool/ and pub cache are never touched. Uncommitted changes in
# the working tree ARE included; build from a clean checkout for a release.
#
# Like the Deck tarball, the AppImage does not bundle mpv, GTK or any GPU
# libraries: they come from the host. Users install mpv themselves (Flathub
# io.mpv.Mpv from Bazaar / Discover, or their distro's mpv).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FLUTTER_VERSION="$(grep -oP "flutter-version:\s*\K[0-9.]+" "${ROOT}/.github/workflows/ci.yml" || echo 3.47.6)"
IMAGE="localhost/sdtv-appimage-builder:flutter-${FLUTTER_VERSION}"

REBUILD=0
for arg in "$@"; do
  case "${arg}" in
    --rebuild) REBUILD=1 ;;
    -h|--help) sed -n '2,13p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) echo "error: unknown argument: ${arg}" >&2; exit 2 ;;
  esac
done

if ! command -v podman >/dev/null 2>&1; then
  echo "error: podman not found" >&2
  exit 1
fi

if [[ "${REBUILD}" == "1" ]] || ! podman image exists "${IMAGE}"; then
  echo "Building container image ${IMAGE} (first run downloads Flutter, ~2 GB)…"
  podman build \
    --build-arg "FLUTTER_VERSION=${FLUTTER_VERSION}" \
    -t "${IMAGE}" \
    -f "${ROOT}/tool/appimage/Containerfile" \
    "${ROOT}/tool/appimage"
fi

SDTV_BUILD="$(git -C "${ROOT}" rev-parse --short HEAD 2>/dev/null || echo nogit)"
if [[ -n "$(git -C "${ROOT}" status --porcelain 2>/dev/null)" ]]; then
  SDTV_BUILD="${SDTV_BUILD}-dirty"
fi
SDTV_BUILD="${SDTV_BUILD}-$(date -u +%Y%m%d-%H%M)"
SDTV_VERSION="$(grep -oP '^version:\s*\K[0-9.]+' "${ROOT}/apps/sdtv/pubspec.yaml")"

mkdir -p "${ROOT}/dist"

# keep-id maps the image's builder user (1000) to you, so dist/ files come
# out owned by your user. :z relabels for SELinux (Fedora / Bazzite).
podman run --rm \
  --userns=keep-id:uid=1000,gid=1000 \
  -v "${ROOT}:/src:ro,z" \
  -v "${ROOT}/dist:/out:z" \
  -e "SDTV_BUILD=${SDTV_BUILD}" \
  -e "SDTV_VERSION=${SDTV_VERSION}" \
  "${IMAGE}" \
  bash /src/tool/appimage/build-in-container.sh

echo ""
echo "AppImage: ${ROOT}/dist/sdtv-${SDTV_VERSION}-x86_64.AppImage"
echo "Run it:   ${ROOT}/dist/sdtv-${SDTV_VERSION}-x86_64.AppImage"
echo "Logs:     ~/.local/state/sdtv/"
