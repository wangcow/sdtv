#!/usr/bin/env bash
# Runs inside the builder image (see tool/package-appimage.sh).
#   /src  repo, read-only
#   /out  dist/, writable
set -euo pipefail

: "${SDTV_BUILD:?}" "${SDTV_VERSION:?}"

WORK=/build/sdtv
APPDIR=/build/sdtv.AppDir
SRC_TOOL=/src/tool/appimage

echo "Copying working tree (without build output)…"
mkdir -p "${WORK}"
# Unanchored excludes: any path component with these names, at any depth.
tar -C /src \
  --exclude=.git --exclude=dist --exclude=build --exclude=.dart_tool \
  -cf - . | tar -C "${WORK}" -xf -

cd "${WORK}"
flutter pub get

echo "Building release… (SDTV_BUILD=${SDTV_BUILD})"
cd "${WORK}/apps/sdtv"
flutter build linux --release --dart-define="SDTV_BUILD=${SDTV_BUILD}"
BUNDLE="${WORK}/apps/sdtv/build/linux/x64/release/bundle"

echo "Assembling AppDir…"
rm -rf "${APPDIR}"
mkdir -p "${APPDIR}/usr/bin" \
         "${APPDIR}/usr/share/applications" \
         "${APPDIR}/usr/share/icons/hicolor/256x256/apps" \
         "${APPDIR}/usr/share/icons/hicolor/scalable/apps"
cp -a "${BUNDLE}/." "${APPDIR}/usr/bin/"
install -m755 "${SRC_TOOL}/AppRun" "${APPDIR}/AppRun"
install -m644 "${SRC_TOOL}/org.wangcow.SDTV.desktop" "${APPDIR}/org.wangcow.SDTV.desktop"
install -m644 "${SRC_TOOL}/org.wangcow.SDTV.desktop" "${APPDIR}/usr/share/applications/"
install -m644 /src/branding/org.wangcow.SDTV-256.png "${APPDIR}/org.wangcow.SDTV.png"
install -m644 /src/branding/org.wangcow.SDTV-256.png "${APPDIR}/usr/share/icons/hicolor/256x256/apps/org.wangcow.SDTV.png"
install -m644 /src/branding/org.wangcow.SDTV.svg "${APPDIR}/usr/share/icons/hicolor/scalable/apps/org.wangcow.SDTV.svg"
ln -sfn org.wangcow.SDTV.png "${APPDIR}/.DirIcon"
install -m644 /src/LICENSE /src/NOTICE "${APPDIR}/usr/bin/"

echo ""
echo "=== bundle libraries and what they need from the host ==="
for elf in "${APPDIR}/usr/bin/sdtv" "${APPDIR}"/usr/bin/lib/*.so; do
  echo "--- $(basename "${elf}")"
  ldd "${elf}" | grep -vE 'linux-vdso|ld-linux' | awk '{print "    " $1}' | sort -u | tr '\n' ' '
  echo ""
done
if ldd "${APPDIR}/usr/bin/sdtv" "${APPDIR}"/usr/bin/lib/*.so | grep -q 'not found'; then
  echo "error: unresolved library in bundle" >&2
  ldd "${APPDIR}/usr/bin/sdtv" "${APPDIR}"/usr/bin/lib/*.so | grep 'not found' >&2
  exit 1
fi
GLIBC_MAX="$(objdump -T "${APPDIR}/usr/bin/sdtv" "${APPDIR}"/usr/bin/lib/*.so 2>/dev/null \
  | grep -oP 'GLIBC_\K[0-9.]+' | sort -uV | tail -1)"
echo "Highest glibc symbol needed: ${GLIBC_MAX}"

OUT="/out/sdtv-${SDTV_VERSION}-x86_64.AppImage"
echo ""
echo "Packing ${OUT##*/}…"
ARCH=x86_64 VERSION="${SDTV_VERSION}" appimagetool --no-appstream "${APPDIR}" "${OUT}"
chmod +x "${OUT}"
ls -lh "${OUT}"
