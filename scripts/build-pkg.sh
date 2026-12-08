#!/bin/bash
# Packages the built eqMac.app and eqMac.driver into a universal macOS .pkg installer.
# Installs:
#   - /Applications/eqMac.app
#   - /Library/Audio/Plug-Ins/HAL/eqMac.driver (and restarts coreaudiod)
#
# Usage:
#   ./scripts/build-pkg.sh [version]
# Example:
#   ./scripts/build-pkg.sh v1.9.3
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PRODUCTS="$ROOT/build/Build/Products/Release"
APP_BUNDLE="$PRODUCTS/eqMac.app"
DRIVER_BUNDLE="$PRODUCTS/eqMac.driver"

TAG_VERSION="${1:-v1.9.3}"
PKG_VERSION="${TAG_VERSION#v}"
DRIVER_VERSION="$(defaults read "$DRIVER_BUNDLE/Contents/Info.plist" CFBundleVersion 2>/dev/null || echo "1.3.1")"

WORK_DIR="$ROOT/build/pkg"
OUT_PKG="$PRODUCTS/eqMac-${TAG_VERSION}.pkg"

# Verify built artifacts exist and are valid
[ -d "$APP_BUNDLE" ] || { echo "Missing $APP_BUNDLE — run ./build.sh first" >&2; exit 1; }
[ -d "$DRIVER_BUNDLE" ] || { echo "Missing $DRIVER_BUNDLE — run ./build.sh first" >&2; exit 1; }
[ -f "$APP_BUNDLE/Contents/Resources/Embedded/ui.zip" ] || { echo "Missing bundled ui.zip in $APP_BUNDLE — run ./build.sh first" >&2; exit 1; }

codesign --verify --deep --strict "$APP_BUNDLE"
codesign --verify --deep --strict "$DRIVER_BUNDLE"

rm -rf "$WORK_DIR" "$OUT_PKG"
mkdir -p "$WORK_DIR/root-app/Applications" \
         "$WORK_DIR/root-driver/Library/Audio/Plug-Ins/HAL" \
         "$WORK_DIR/scripts-driver" \
         "$WORK_DIR/resources"

# Preserve code signatures, symlinks and resource forks with ditto
ditto "$APP_BUNDLE" "$WORK_DIR/root-app/Applications/eqMac.app"
ditto "$DRIVER_BUNDLE" "$WORK_DIR/root-driver/Library/Audio/Plug-Ins/HAL/eqMac.driver"

# 1. App component package (explicit non-relocatable plist so Installer always targets /Applications)
cat >"$WORK_DIR/app-components.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<array>
  <dict>
    <key>BundleHasStrictIdentifier</key>
    <true/>
    <key>BundleIsRelocatable</key>
    <false/>
    <key>BundleIsVersionChecked</key>
    <false/>
    <key>BundleOverwriteAction</key>
    <string>upgrade</string>
    <key>RootRelativeBundlePath</key>
    <string>Applications/eqMac.app</string>
  </dict>
</array>
</plist>
EOF

pkgbuild \
  --root "$WORK_DIR/root-app" \
  --component-plist "$WORK_DIR/app-components.plist" \
  --identifier com.bitgapp.eqmac.app.pkg \
  --version "$PKG_VERSION" \
  --install-location / \
  "$WORK_DIR/eqMac-app.pkg" >/dev/null

# 2. Driver component package with preinstall/postinstall scripts
cat >"$WORK_DIR/driver-components.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<array>
  <dict>
    <key>BundleHasStrictIdentifier</key>
    <true/>
    <key>BundleIsRelocatable</key>
    <false/>
    <key>BundleIsVersionChecked</key>
    <false/>
    <key>BundleOverwriteAction</key>
    <string>upgrade</string>
    <key>RootRelativeBundlePath</key>
    <string>Library/Audio/Plug-Ins/HAL/eqMac.driver</string>
  </dict>
</array>
</plist>
EOF

cat >"$WORK_DIR/scripts-driver/preinstall" <<'EOF'
#!/bin/bash
# Quit eqMac before replacing the app and audio driver
pkill -x eqMac 2>/dev/null || true
# Remove any existing driver (including incompatible 2.x versions)
rm -rf /Library/Audio/Plug-Ins/HAL/eqMac.driver
exit 0
EOF

cat >"$WORK_DIR/scripts-driver/postinstall" <<'EOF'
#!/bin/bash
# Ensure CoreAudio HAL plugin ownership and permissions
chown -R root:wheel /Library/Audio/Plug-Ins/HAL/eqMac.driver 2>/dev/null || true
chmod -R go-w /Library/Audio/Plug-Ins/HAL/eqMac.driver 2>/dev/null || true
# Clear quarantine on installed bundles so macOS loads the ad-hoc signed app and driver
xattr -dr com.apple.quarantine /Library/Audio/Plug-Ins/HAL/eqMac.driver 2>/dev/null || true
xattr -dr com.apple.quarantine /Applications/eqMac.app 2>/dev/null || true
# Restart CoreAudio so the new driver loads immediately (launchd respawns coreaudiod)
killall coreaudiod 2>/dev/null || true
exit 0
EOF

chmod +x "$WORK_DIR/scripts-driver/preinstall" "$WORK_DIR/scripts-driver/postinstall"

pkgbuild \
  --root "$WORK_DIR/root-driver" \
  --component-plist "$WORK_DIR/driver-components.plist" \
  --scripts "$WORK_DIR/scripts-driver" \
  --identifier com.bitgapp.eqmac.driver.pkg \
  --version "$DRIVER_VERSION" \
  --install-location / \
  "$WORK_DIR/eqMac-driver.pkg" >/dev/null

# 3. Installer UI resources and distribution XML
cp "$ROOT/assets/logos/installer.png" "$WORK_DIR/resources/installer.png"
cp "$ROOT/LICENSE" "$WORK_DIR/resources/LICENSE"

cat >"$WORK_DIR/resources/welcome.html" <<EOF
<!DOCTYPE html>
<html>
<head>
<meta charset="utf-8">
<style>
  body { font-family: -apple-system, BlinkMacSystemFont, sans-serif; font-size: 13px; line-height: 1.5; color: #222; }
  h1 { font-size: 18px; margin-bottom: 8px; }
  ul { padding-left: 18px; }
  code { font-family: Menlo, monospace; font-size: 12px; }
</style>
</head>
<body>
  <h1>eqMac ${TAG_VERSION}</h1>
  <p>This installer installs eqMac (with Parametric EQ and AutoEq presets) along with its virtual Core Audio driver:</p>
  <ul>
    <li><strong>eqMac.app</strong> &rarr; <code>/Applications/eqMac.app</code></li>
    <li><strong>eqMac.driver (${DRIVER_VERSION})</strong> &rarr; <code>/Library/Audio/Plug-Ins/HAL/eqMac.driver</code></li>
  </ul>
  <p>Core Audio will briefly restart at the end of installation so the driver is ready immediately without rebooting.</p>
</body>
</html>
EOF

cat >"$WORK_DIR/distribution.xml" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
  <title>eqMac ${TAG_VERSION}</title>
  <domains enable_anywhere="false" enable_currentUserHome="false" enable_localSystem="true"/>
  <options customize="never" require-scripts="false" hostArchitectures="x86_64,arm64"/>
  <volume-check>
    <allowed-os-versions>
      <os-version min="12.0"/>
    </allowed-os-versions>
  </volume-check>
  <background file="installer.png" alignment="bottomleft" scaling="proportional"/>
  <welcome file="welcome.html"/>
  <license file="LICENSE"/>
  <choices-outline>
    <line choice="default"/>
  </choices-outline>
  <choice id="default" title="eqMac ${TAG_VERSION}">
    <pkg-ref id="com.bitgapp.eqmac.app.pkg"/>
    <pkg-ref id="com.bitgapp.eqmac.driver.pkg"/>
  </choice>
  <pkg-ref id="com.bitgapp.eqmac.app.pkg" version="${PKG_VERSION}" onConclusion="none">eqMac-app.pkg</pkg-ref>
  <pkg-ref id="com.bitgapp.eqmac.driver.pkg" version="${DRIVER_VERSION}" onConclusion="none">eqMac-driver.pkg</pkg-ref>
</installer-gui-script>
EOF

productbuild \
  --distribution "$WORK_DIR/distribution.xml" \
  --resources "$WORK_DIR/resources" \
  --package-path "$WORK_DIR" \
  "$OUT_PKG" >/dev/null

echo "Installer: $OUT_PKG"
