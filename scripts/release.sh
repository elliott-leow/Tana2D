#!/bin/sh
# Create a drag-and-drop release artifact. ZIP is the default.
set -eu
usage() { printf '%s\n' 'usage: scripts/release.sh [--format zip|dmg] [--no-build] [--output DIR]'; }
script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd); root_dir=$(CDPATH= cd -- "$script_dir/.." && pwd)
package_script=${TANA2D_PACKAGE_SCRIPT:-"$script_dir/package.sh"}; app_source=${TANA2D_APP_SOURCE:-"$root_dir/build/Tana2D.app"}
ditto_command=${TANA2D_DITTO:-/usr/bin/ditto}; xcrun_command=${TANA2D_XCRUN:-xcrun}
format=zip; no_build=0; output_dir="$root_dir/dist"
while [ "$#" -gt 0 ]; do case "$1" in --format) [ "$#" -ge 2 ] || { usage >&2; exit 64; }; format=$2; shift 2 ;; --no-build) no_build=1; shift ;; --output) [ "$#" -ge 2 ] || { usage >&2; exit 64; }; output_dir=$2; shift 2 ;; -h|--help) usage; exit 0 ;; *) usage >&2; exit 64 ;; esac; done
case "$format" in zip|dmg) ;; *) usage >&2; exit 64 ;; esac
if [ "$no_build" -eq 1 ]; then "$package_script" --universal --no-build; else "$package_script" --universal; fi
app="$app_source"; [ -d "$app" ] || { printf '%s\n' "release.sh: missing $app" >&2; exit 1; }
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist" 2>/dev/null || true)
printf '%s\n' "$version" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' || { printf '%s\n' 'release.sh: invalid or missing bundle version.' >&2; exit 1; }
lipo_command=${TANA2D_LIPO:-/usr/bin/lipo}
for executable in "$app/Contents/MacOS/tana2d" "$app/Contents/Helpers/tana2d-window-helper"; do
    if [ ! -x "$executable" ] || ! "$lipo_command" -verify_arch arm64 "$executable" || ! "$lipo_command" -verify_arch x86_64 "$executable"; then
        printf '%s\n' "release.sh: $executable must contain arm64 and x86_64 slices." >&2; exit 1
    fi
done
mkdir -p "$output_dir"; stage_dir=$(mktemp -d "$output_dir/.Tana2D.release.XXXXXX"); trap 'rm -rf "$stage_dir"' EXIT; trap 'exit 1' HUP INT TERM
# Work on a private copy so failed notarization never alters the packaged app.
"$ditto_command" "$app" "$stage_dir/Tana2D.app"
app="$stage_dir/Tana2D.app"
if [ "${TANA2D_NOTARIZE:-0}" = 1 ]; then
    [ -n "${TANA2D_NOTARY_PROFILE:-}" ] || { printf '%s\n' 'release.sh: TANA2D_NOTARIZE=1 requires TANA2D_NOTARY_PROFILE.' >&2; exit 64; }
    . "$script_dir/release-checks.sh"
    check_distribution_signing "$app"
    # notarytool accepts an archive, not an .app directory. Staple the app
    # before producing the user-facing ZIP or DMG so either contains the ticket.
    submission_zip="$stage_dir/Tana2D-notarization.zip"
    "$ditto_command" -c -k --sequesterRsrc --keepParent "$app" "$submission_zip"
    "$xcrun_command" notarytool submit "$submission_zip" --keychain-profile "$TANA2D_NOTARY_PROFILE" --wait --output-format json > "$stage_dir/notary-result.json"
    /usr/bin/plutil -extract status raw -o - "$stage_dir/notary-result.json" | grep -qx Accepted || { printf '%s\n' 'release.sh: notarization was not accepted.' >&2; exit 1; }
    "$xcrun_command" stapler staple "$app"
    "$xcrun_command" stapler validate "$app"
fi
if [ "$format" = zip ]; then artifact="$output_dir/Tana2D-$version.zip"; "$ditto_command" -c -k --sequesterRsrc --keepParent "$app" "$stage_dir/Tana2D-$version.zip"
else artifact="$output_dir/Tana2D-$version.dmg"; "${TANA2D_DMG_SCRIPT:-$script_dir/dmg.sh}" "$app" "$stage_dir/Tana2D-$version.dmg" >/dev/null; fi
mv "$stage_dir/$(basename -- "$artifact")" "$artifact"; printf '%s\n' "created $artifact"; printf '%s\n' 'release architectures: arm64 and x86_64'
