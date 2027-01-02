#!/bin/sh
# Prepare only the public preview, from the same revision linked on the page.
# Build away from the local app bundle and developer signing configuration.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$root"
ref=$(sed -n 's|.*github.com/elliott-leow/Tana2D/blob/\([0-9a-f]*\)/docs/INSTALL.md.*|\1|p' website/index.html | head -1)
[ "${#ref}" -eq 40 ] || { echo "Missing pinned source revision in website/index.html" >&2; exit 1; }
version=$(git show "$ref:src/horizontal.h" | awk '/^#define TANA2D_VERSION /{gsub(/"/,"",$3); print $3}')
file="Tana2D-$version.dmg"
grep -Fq "href=\"./$file\"" website/index.html || { echo "Update the site download for $file first" >&2; exit 1; }
work=$(mktemp -d "${TMPDIR:-/tmp}/tana2d-site.XXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
git archive "$ref" >"$work/source.tar"
tar -xf "$work/source.tar" -C "$work"
cd "$work"
export TANA2D_SIGN_ID=- TANA2D_NOTARIZE=0 TANA2D_DMG_LAYOUT=plain
scripts/release.sh --format dmg
scripts/verify-release.sh "dist/$file"
cp "dist/$file" "$root/website/$file"
shasum -a 256 "$root/website/$file"
