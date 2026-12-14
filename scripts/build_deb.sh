#!/usr/bin/env bash
#
# build_deb.sh — Build an installable .deb for Open Android DeX.
#
# Produces: open-android-dex_<VERSION>-<RELEASE>_<ARCH>.deb
#
# Requirements: dpkg-deb (dpkg-dev), bash
#
# Usage:
#   ./scripts/build_deb.sh                 # version 2.0.4-1, amd64
#   VERSION=2.0.4 RELEASE=1 ARCH=amd64 ./scripts/build_deb.sh
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="${VERSION:-2.0.4}"
RELEASE="${RELEASE:-1}"
ARCH="${ARCH:-amd64}"
PKG="open-android-dex"
STAGE="$ROOT/debian/pkg"
DEB="$ROOT/${PKG}_${VERSION}-${RELEASE}_${ARCH}.deb"

echo "[build_deb] Staging files into $STAGE ..."
rm -rf "$STAGE"
mkdir -p "$STAGE/DEBIAN" \
  "$STAGE/usr/bin" \
  "$STAGE/usr/share/$PKG" \
  "$STAGE/usr/share/applications" \
  "$STAGE/usr/share/icons/hicolor/scalable/apps" \
  "$STAGE/usr/share/pixmaps"

# --- DEBIAN/control ---------------------------------------------------------
cat > "$STAGE/DEBIAN/control" <<EOF
Package: $PKG
Version: $VERSION-$RELEASE
Section: x11
Priority: optional
Architecture: $ARCH
Maintainer: Bit-manipulators <maintainers@bit-manipulators.github.io>
Depends: python3 (>= 3.10), python3-gi, gir1.2-gtk-4.0, gir1.2-gdk-4.0,
         gir1.2-pango-1.0, adb, scrcpy
Homepage: https://github.com/Bit-manipulators/open-android-dex
Description: Open Android DeX - Android desktop workstation for Linux
 Open Android DeX transforms your Android smartphone or tablet into a
 multi-window workstation under Linux (Wayland and X11), featuring
 resizable floating windows, an interactive DeX taskbar, app drawer,
 low-latency screen streaming, and keyboard/mouse/touchpad input mapping.
 .
 An Android device with USB Debugging enabled (Android 10-16, API 29-36)
 is required for real device mirroring; use --demo to try it without a
 phone.
EOF

# --- Python package (installed alongside app.py so imports resolve) --------
cp "$ROOT/app.py" "$STAGE/usr/share/$PKG/app.py"
for m in adb_client scrcpy_client input_controller volume_control url_launcher \
         window_manager device_manager boot_manager; do
  if [ -f "$ROOT/$m.py" ]; then
    cp "$ROOT/$m.py" "$STAGE/usr/share/$PKG/$m.py"
  fi
done

# --- Assets ----------------------------------------------------------------
if [ -d "$ROOT/assets" ]; then
  cp -a "$ROOT/assets" "$STAGE/usr/share/$PKG/assets"
fi

# --- Launcher wrapper -------------------------------------------------------
cat > "$STAGE/usr/bin/open-android-dex" <<'EOF'
#!/bin/sh
exec python3 /usr/share/open-android-dex/app.py "$@"
EOF
chmod +x "$STAGE/usr/bin/open-android-dex"

# --- Desktop entry ----------------------------------------------------------
if [ -f "$ROOT/debian/open-android-dex.desktop" ]; then
  cp "$ROOT/debian/open-android-dex.desktop" \
    "$STAGE/usr/share/applications/open-android-dex.desktop"
fi

# --- Icon -------------------------------------------------------------------
if [ -f "$ROOT/assets/app_icon.png" ]; then
  cp "$ROOT/assets/app_icon.png" "$STAGE/usr/share/pixmaps/open-android-dex.png"
fi

# --- Build the .deb ---------------------------------------------------------
echo "[build_deb] Building $DEB ..."
dpkg-deb --build "$STAGE" "$DEB"
echo "[build_deb] Done: $DEB"
echo
echo "Install it with:"
echo "  sudo apt install ./$DEB"
echo "  # or:"
echo "  sudo dpkg -i $DEB && sudo apt-get install -f"
