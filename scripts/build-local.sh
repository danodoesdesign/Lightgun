#!/bin/sh
# Builds the app into build/. With --preview it builds "Lightgun Preview": its own name, ID and settings, pretend guns only.
set -eu
cd "$(dirname "$0")/.."
if [ "$#" -gt 1 ] || { [ "$#" -eq 1 ] && [ "$1" != --preview ]; }; then
  echo "Usage: sh scripts/build-local.sh [--preview]" >&2
  exit 2
fi
mode=${1:-}
sh scripts/check-barkit.sh

name=Lightgun
id=design.dano.lightgun
if [ "$mode" = --preview ]; then name="Lightgun Preview"; id=$id.preview; fi
swift build --disable-automatic-resolution -c release --product Lightgun
bin=$(swift build --disable-automatic-resolution -c release --show-bin-path)/Lightgun
new=$(mktemp -d)/app; mkdir -p "$new/Contents/MacOS" "$new/Contents/Resources"
cp "$bin" "$new/Contents/MacOS/Lightgun"; cp NOTICE "$new/Contents/Resources/NOTICE.txt"
cp LICENSE "$new/Contents/Resources/LICENSE.txt"
cp Vendor/BarKit/LICENSE "$new/Contents/Resources/BarKit-LICENSE.txt"
cp Sources/LightgunModel/Resources/Sinden.mesh Sources/LightgunModel/Resources/SindenOcclusion.png "$new/Contents/Resources/"
icon=""
if [ "$mode" != --preview ]; then   # the preview keeps the plain icon, so nobody mixes them up
  xcrun actool Icon/Lightgun.icon --compile "$new/Contents/Resources" --app-icon Lightgun --platform macosx --minimum-deployment-target 15.0 \
    --output-partial-info-plist "$new/../icon.plist" --errors --output-format human-readable-text > "$new/../icon.log" || { cat "$new/../icon.log"; exit 1; }
  [ -f "$new/Contents/Resources/Assets.car" ] && [ -f "$new/Contents/Resources/Lightgun.icns" ] || { echo "The icon didn’t build. It needs Xcode 26 or later."; exit 1; }
  icon="<key>CFBundleIconFile</key><string>Lightgun</string><key>CFBundleIconName</key><string>Lightgun</string>"
fi
cat > "$new/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Lightgun</string>
<key>CFBundleIdentifier</key><string>$id</string>
<key>CFBundleName</key><string>$name</string>
<key>CFBundleDisplayName</key><string>$name</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
$icon
<key>NSCameraUsageDescription</key><string>Lightgun looks through the gun’s camera to see where you’re aiming.</string>
</dict></plist>
P
# The simulated app has no hardware permissions to retain.
who=-
if [ "$mode" != --preview ]; then
  who=${LIGHTGUN_SIGN_IDENTITY:-}
  if [ -z "$who" ]; then
    who=$(security find-identity -v -p codesigning | sed -n 's/.*) \([0-9A-F]\{40\}\) "Apple Development.*/\1/p' | head -1)
  fi
  if [ -z "$who" ]; then
    echo "Add an Apple Development identity in Xcode, or pass --preview for simulated guns." >&2
    exit 1
  fi
fi
codesign --force --sign "$who" --identifier "$id" "$new"
codesign --verify --deep --strict "$new"
# Swap the whole bundle. Writing into a running app's files would kill it.
mkdir -p build; [ -e "build/$name.app" ] && mv "build/$name.app" "$(mktemp -d)/"
mv "$new" "build/$name.app"; echo "Built build/$name.app"
