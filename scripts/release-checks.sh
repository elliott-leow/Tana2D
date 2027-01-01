# Shared by the package, release and extracted ZIP checks. Inspect each slice
# without running the packaged code or requiring Rosetta on an Apple Silicon Mac.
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
