# Shared by the packaging and release verification scripts.
# Only detach an image mounted at our private mount point. A failed attach
# can leave the directory empty or remove it entirely.
eject_release_image() (
    [ -d "$1" ] || exit 0
    [ ! -L "$1" ] || exit 1
    here=$(/usr/bin/stat -f %d "$1") || exit 1
    parent=$(/usr/bin/stat -f %d "$(dirname -- "$1")") || exit 1
    [ "$here" != "$parent" ] || exit 0
    /usr/sbin/diskutil eject "$1" >/dev/null || { echo "Could not unmount $1" >&2; exit 1; }
)

# Inspect each slice without running the packaged code or requiring Rosetta.
check_macho() (
    executable=$1
    expected=$2
    archs=$(/usr/bin/lipo -archs "$executable") || exit 1
    [ -n "$archs" ] || exit 1
    for arch in $archs; do
        metadata=$(xcrun vtool -arch "$arch" -show "$executable") || exit 1
        # LC_SOURCE_VERSION omits trailing zero components after the minor.
        if ! printf '%s\n' "$metadata" | awk -v expected="$expected" '
            $1=="cmd" { command=$2 }
            command=="LC_BUILD_VERSION" && $1=="platform" { mac=$2=="MACOS" }
            command=="LC_BUILD_VERSION" && $1=="minos" { minos=$2=="14.0" }
            command=="LC_SOURCE_VERSION" && $1=="version" {
                split(expected, required, /[.]/)
                n=split($2, actual, /[.]/)
                version=(n>=2 && n<=5)
                for(i=1;i<=5;i++) if(actual[i]+0 != required[i]+0) version=0
            }
            END { exit !(mac && minos && version) }
        '; then
            printf '%s\n' "Expected a macOS 14.0 deployment target and source version $expected in $executable ($arch). Rebuild before packaging." >&2
            exit 1
        fi
    done
)

check_distribution_signing() (
    codesign_command=${TANA2D_CODESIGN:-/usr/bin/codesign}
    "$codesign_command" --verify --deep --strict --all-architectures "$1" || exit 1
    for binary in "$1" "$1/Contents/Helpers/tana2d-window-helper"; do
        for arch in arm64 x86_64; do
            details=$("$codesign_command" --display --arch "$arch" --verbose=4 "$binary" 2>&1) || exit 1
            if ! printf '%s\n' "$details" | grep -q '^Authority=Developer ID Application:' ||
               ! printf '%s\n' "$details" | grep -q '^CodeDirectory .*flags=.*runtime' ||
               ! printf '%s\n' "$details" | grep -q '^Timestamp=.'; then
                printf '%s\n' "A timestamped Developer ID Application signature with hardened runtime is required for $binary ($arch)." >&2
                exit 1
            fi
        done
    done
)

# A disk image has a separate signature and ticket. Hardened runtime flags
# apply to the code within the image.
check_distribution_image() (
    codesign_command=${TANA2D_CODESIGN:-/usr/bin/codesign}
    "$codesign_command" --verify --strict -R '=identifier "dev.tana2d.manager.dmg"' "$1" || exit 1
    details=$("$codesign_command" --display --verbose=4 "$1" 2>&1) || exit 1
    if ! printf '%s\n' "$details" | grep -q '^Authority=Developer ID Application:' ||
       ! printf '%s\n' "$details" | grep -q '^Timestamp=.'; then
        printf '%s\n' "The disk image needs a timestamped Developer ID Application signature." >&2
        exit 1
    fi
)
