#!/bin/zsh
# Builds the app (native arm64) into ./dist/<name>.app. Requires: Xcode command line tools, Homebrew libusb and jpeg-turbo,
# and ../sane-local from ../tools/build-sane.sh.
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
# Public app name (menu bar, About, Dock, bundle and executable names). Change it here or with FOLIO_APP_NAME.
APP_NAME=${FOLIO_APP_NAME:-Scanexus}
DISPLAY_NAME=${FOLIO_DISPLAY_NAME:-$APP_NAME}   # shown in the menu bar and About; may contain spaces
CLI_NAME="$(echo "$APP_NAME" | tr '[:upper:]' '[:lower:]' | tr -cd 'a-z0-9')-cli"
# Keep the minimum macOS in one place: Package.swift's platforms entry.
MIN_MACOS=$(sed -nE 's/.*\.macOS\("([0-9.]+)"\).*/\1/p' Package.swift | head -1)
[[ -n $MIN_MACOS ]] || { echo "ERROR: could not read the minimum macOS from Package.swift"; exit 1; }
APP="dist/$APP_NAME.app"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/DRScan "$APP/Contents/MacOS/$APP_NAME"
cp .build/release/drscan-cli "$APP/Contents/MacOS/$CLI_NAME"
cp ../branding/Folio.icns "$APP/Contents/Resources/Folio.icns"
cp -R Resources/sane.d "$APP/Contents/Resources/sane.d"
# Model profiles (the template is for contributors, not the app).
rsync -a --exclude _template ../profiles/ "$APP/Contents/Resources/profiles/"
# Licences and notices travel with the app.
mkdir -p "$APP/Contents/Resources/Licenses"
cp ../LICENSE ../THIRD-PARTY-NOTICES.md "$APP/Contents/Resources/Licenses/"
cp ../licenses/* "$APP/Contents/Resources/Licenses/"
[[ -f ../sane-local/BUILD-INFO.txt ]] && cp ../sane-local/BUILD-INFO.txt "$APP/Contents/Resources/Licenses/SANE-BUILD-INFO.txt"
# UI strings (keys = English source text). Bundle.main is the .app at runtime, so both targets find them.
for lp in Resources/*.lproj; do cp -R "$lp" "$APP/Contents/Resources/"; done
# Bundle the only non-system dylibs (libusb, libjpeg) so the app runs without Homebrew.
mkdir -p "$APP/Contents/Frameworks"
for bin in "$APP_NAME" "$CLI_NAME"; do
  for lib in $(otool -L "$APP/Contents/MacOS/$bin" | awk '/\/opt\/homebrew/ {print $1}'); do
    name=$(basename "$lib")
    [[ -f "$APP/Contents/Frameworks/$name" ]] || { cp -L "$lib" "$APP/Contents/Frameworks/$name"; chmod u+w "$APP/Contents/Frameworks/$name"; \
      install_name_tool -id "@rpath/$name" "$APP/Contents/Frameworks/$name"; }
    install_name_tool -change "$lib" "@rpath/$name" "$APP/Contents/MacOS/$bin"
  done
done
# SwiftPM adds the Homebrew library folder as an rpath for development; the bundle carries its own copies, so drop it.
for bin in "$APP_NAME" "$CLI_NAME"; do
  install_name_tool -delete_rpath /opt/homebrew/lib "$APP/Contents/MacOS/$bin" 2>/dev/null || true
done
# Record the Homebrew versions of the two bundled libraries next to the SANE build record.
{ echo; echo "bundled_libusb=$(brew list --versions libusb 2>/dev/null | tr '\n' ' ')"
  echo "bundled_libjpeg_turbo=$(brew list --versions jpeg-turbo 2>/dev/null | tr '\n' ' ')"; } >> "$APP/Contents/Resources/Licenses/SANE-BUILD-INFO.txt" 2>/dev/null || true
cat > "$APP/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>${APP_NAME}</string>
<key>CFBundleDisplayName</key><string>${DISPLAY_NAME}</string>
<key>CFBundleIdentifier</key><string>io.github.cajaledu.folio</string>
<key>CFBundleExecutable</key><string>${APP_NAME}</string>
<key>CFBundleIconFile</key><string>Folio</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleLocalizations</key><array><string>en</string><string>es</string></array>
<key>CFBundleAllowMixedLocalizations</key><true/>
<key>NSHumanReadableCopyright</key><string>MIT License. Design: Carlos (@cajaledu). Vibe-coded with Claude (Anthropic).</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.5.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>${MIN_MACOS}</string>
<key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>CFBundleDocumentTypes</key><array>
  <dict>
    <key>CFBundleTypeName</key><string>PDF or image to import as pages</string>
    <key>CFBundleTypeRole</key><string>Viewer</string>
    <key>LSHandlerRank</key><string>Alternate</string>
    <key>LSItemContentTypes</key><array>
      <string>com.adobe.pdf</string><string>public.image</string><string>public.jpeg</string><string>public.png</string>
      <string>public.heic</string><string>public.heif</string><string>public.tiff</string><string>org.webmproject.webp</string>
      <string>com.compuserve.gif</string><string>com.microsoft.bmp</string><string>public.camera-raw-image</string>
    </array>
  </dict>
</array>
<key>FolioDonationURL</key><string>${FOLIO_DONATION_URL:-}</string>
<key>FolioEdition</key><string>${FOLIO_EDITION:-}</string>
</dict></plist>
PL
codesign --force -s - "$APP"/Contents/Frameworks/*.dylib
codesign --force --deep -s - "$APP"
! otool -L "$APP"/Contents/MacOS/* "$APP"/Contents/Frameworks/* | grep -q /opt/homebrew || { echo "ERROR: Homebrew path left"; exit 1; }
echo "built $APP ($(lipo -archs "$APP/Contents/MacOS/$APP_NAME"))"
