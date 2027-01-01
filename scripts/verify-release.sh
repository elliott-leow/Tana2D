#!/bin/sh
# Inspect the distribution ZIP or disk image without launching the app,
# installing its helper, submitting an archive or changing system preferences.
set -eu
script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root_dir=$(CDPATH= cd -- "$script_dir/.." && pwd)
. "$script_dir/release-checks.sh"
public=0
if [ "${1:-}" = --public ]; then public=1; shift; fi
[ "$#" -le 1 ] || { echo 'usage: scripts/verify-release.sh [--public] [FILE.zip|FILE.dmg]' >&2; exit 64; }
version=$(sed -n 's/^#define TANA2D_VERSION "\([0-9][0-9.]*\)"$/\1/p' "$root_dir/src/horizontal.h")
printf '%s\n' "$version" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' || exit 1
archive=${1:-"$root_dir/build/verification/Tana2D-$version.zip"}
[ -s "$archive" ] || { echo "Missing archive $archive" >&2; exit 1; }
work=$(mktemp -d "${TMPDIR:-/tmp}/tana2d-verify.XXXXXX")
mounted=
cleanup() {
    if [ -n "$mounted" ]; then
        eject_release_image "$mounted" || exit 1
    fi
    rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
case "$archive" in
    *.zip)
        format=ZIP
        /usr/bin/ditto -x -k "$archive" "$work"
        app="$work/Tana2D.app" ;;
    *.dmg)
        format=DMG
        /usr/bin/hdiutil verify "$archive" >/dev/null
        if [ "$public" -eq 1 ]; then
            TANA2D_CODESIGN=/usr/bin/codesign check_distribution_image "$archive"
            xcrun stapler validate "$archive"
            /usr/sbin/spctl --assess --type open --context context:primary-signature -vv "$archive"
        fi
        mounted="$work/image"
        mkdir "$mounted"
        if /usr/sbin/diskutil image attach -help 2>&1 | grep -q -- '--mountPoint'; then
            /usr/sbin/diskutil image attach --readOnly --nobrowse --mountPoint "$mounted" "$archive" >/dev/null
        else
            /usr/bin/hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$mounted" "$archive" >/dev/null
        fi
        [ "$(readlink "$mounted/Applications")" = /Applications ] || { echo 'Missing Applications shortcut' >&2; exit 1; }
        app="$mounted/Tana2D.app" ;;
    *) echo 'Expected a ZIP or DMG file.' >&2; exit 64 ;;
esac
contents="$app/Contents"
helper="$contents/Helpers/tana2d-window-helper"
[ -d "$app" ] && [ ! -L "$app" ] || { echo "Missing Tana2D.app in $archive" >&2; exit 1; }
/usr/bin/codesign --verify --deep --strict --all-architectures "$app"
check_value() {
    value=$(/usr/bin/plutil -extract "$1" raw -o - "$contents/Info.plist")
    [ "$value" = "$2" ] || { echo "Unexpected $1 in $archive" >&2; exit 1; }
}
check_value CFBundleIdentifier dev.tana2d.manager
check_value CFBundleExecutable tana2d
check_value CFBundleShortVersionString "$version"
check_value CFBundleVersion "$version"
check_value LSMinimumSystemVersion 14.0
for executable in "$contents/MacOS/tana2d" "$helper"; do
    [ -x "$executable" ] && [ ! -L "$executable" ] || { echo "Missing $executable" >&2; exit 1; }
    for arch in arm64 x86_64; do /usr/bin/lipo -verify_arch "$arch" "$executable"; done
    check_macho "$executable" "$version"
done
# The installer copies the helper out of the sealed bundle.
cp "$helper" "$work/window-helper"
/usr/bin/codesign --verify --strict --all-architectures -R '=identifier "dev.tana2d.window-helper"' "$work/window-helper"
for resource in SETUP.html onboarding.html settings.js settings.css Tana2D.icns THIRD-PARTY-NOTICES.txt tana2d-agent.py; do
    [ -s "$contents/Resources/$resource" ] || { echo "Missing resource $resource" >&2; exit 1; }
done
echo "Verified the Tana2D $version $format, both architectures, standalone helper and setup resources."
if [ "$public" -eq 1 ]; then
    TANA2D_CODESIGN=/usr/bin/codesign check_distribution_signing "$app"
    if [ "$format" = ZIP ]; then xcrun stapler validate "$app"; fi
    /usr/sbin/spctl --assess --type execute -vv "$app"
    echo 'The package passed Developer ID, stapled ticket and Gatekeeper checks on this Mac.'
else
    echo 'Local package check only. Use --public to check distribution signing and notarization.'
fi
