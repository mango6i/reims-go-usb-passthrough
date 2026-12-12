#!/bin/sh
set -eu

if [ "$#" -ne 2 ] || [ "$(uname -s)" != Darwin ]; then
    echo "Usage on macOS: sh build.sh REIMS_GUEST_VOLUME NEW_OUTPUT.dmg" >&2
    exit 2
fi

src=$1
out=$2
case "$out" in
    *.dmg) ;;
    *) echo "Output must end in .dmg" >&2; exit 2 ;;
esac
if [ -e "$out" ] || [ -L "$out" ]; then
    echo "Output already exists: $out" >&2
    exit 2
fi
app_src=$(CDPATH='' cd "$(dirname "$0")" && pwd -P)
out_dir=$(CDPATH='' cd "$(dirname "$out")" && pwd -P)
stage=$(mktemp -d "$out_dir/.reims-guest-app.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

image="$stage/image"
app="$image/USB直通助手.app"
mkdir "$image"
/usr/bin/osacompile -s -o "$app" "$app_src/ReimsGuestAssistant.applescript"
resources="$app/Contents/Resources/ReimsScripts"
mkdir "$resources"
# Carry only redistributable scripts. Install uses the selected VM's existing
# config or REIMSTOOLS at run time.
cp "$src/guest-tools.sh" "$src/Install-Reims-Tools.command" "$app_src/diagnose.sh" "$app_src/iphone-session.sh" "$app_src/check-update.sh" "$resources/"
cp "$src/LICENSE.txt" "$image/"
ln -s /Applications "$image/Applications"

iconset="$stage/USBPassthrough.iconset"
avatar="$app_src/assets/author-avatar.png"
icon="$stage/USBPassthrough.png"
/usr/bin/osascript -l JavaScript "$app_src/render-app-icon.js" "$avatar" "$icon"
mkdir "$iconset"
for size in 16 32 128 256 512; do
    retina=$((size * 2))
    /usr/bin/sips -s format png -z "$size" "$size" "$icon" --out "$iconset/icon_${size}x${size}.png" >/dev/null
    /usr/bin/sips -s format png -z "$retina" "$retina" "$icon" --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
# Replace the script applet's default resource so Launch Services can use the
# custom icon before the app has run, including for a pinned Dock shortcut.
/usr/bin/iconutil -c icns "$iconset" -o "$stage/applet.icns"
cp "$stage/applet.icns" "$app/Contents/Resources/applet.icns"

/usr/bin/plutil -replace CFBundleIdentifier -string org.reimsgo.guest-assistant "$app/Contents/Info.plist"
/usr/bin/plutil -replace CFBundleName -string 'USB直通助手' "$app/Contents/Info.plist"
/usr/bin/plutil -replace CFBundleDisplayName -string 'USB直通助手' "$app/Contents/Info.plist"
# The applet template can name a default asset catalog icon on recent macOS.
# Remove that key so Finder and Dock use the bundled ICNS file at all times.
if /usr/bin/plutil -extract CFBundleIconName raw "$app/Contents/Info.plist" >/dev/null 2>&1; then
    /usr/bin/plutil -remove CFBundleIconName "$app/Contents/Info.plist"
fi
/usr/bin/plutil -replace CFBundleIconFile -string applet.icns "$app/Contents/Info.plist"
/usr/bin/plutil -replace CFBundleShortVersionString -string 1.6 "$app/Contents/Info.plist"
/usr/bin/plutil -replace CFBundleVersion -string 7 "$app/Contents/Info.plist"
/usr/bin/codesign --force --sign - --timestamp=none "$app"
/usr/bin/codesign --verify --strict "$app"
/usr/bin/hdiutil create -quiet -format UDZO -volname 'USB直通助手' -srcfolder "$image" "$stage/guest.dmg"
/usr/bin/hdiutil verify "$stage/guest.dmg"
# The preliminary check cannot protect against a second build finishing
# first. Link the verified image to the exact destination on the same volume.
# Never fall back to replacing an existing file or moving into a directory.
if ! /usr/bin/osascript -l JavaScript -e '
ObjC.import("Foundation");
function run(args) {
    if (!$.NSFileManager.defaultManager.linkItemAtPathToPathError(args[0], args[1], null)) {
        throw Error("Could not link the verified image");
    }
}
' "$stage/guest.dmg" "$out_dir/${out##*/}"; then
    echo "Could not save the DMG. Choose an unused path on a volume supporting hard links: $out" >&2
    exit 1
fi
printf '%s\n' "$out"

