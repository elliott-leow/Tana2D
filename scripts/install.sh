#!/bin/sh
# Build and install Tana2D without sudo.
set -eu
usage() { printf '%s\n' 'usage: scripts/install.sh [--destination PATH] [--no-build] [--no-open]'; }
script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd); root_dir=$(CDPATH= cd -- "$script_dir/.." && pwd)
destination=/Applications/Tana2D.app; no_build=0; no_open=0
while [ "$#" -gt 0 ]; do case "$1" in --destination) [ "$#" -ge 2 ] || { usage >&2; exit 64; }; destination=$2; shift 2 ;; --no-build) no_build=1; shift ;; --no-open) no_open=1; shift ;; -h|--help) usage; exit 0 ;; *) usage >&2; exit 64 ;; esac; done
case "$destination" in *.app) ;; *) printf '%s\n' 'install.sh: destination must end in .app' >&2; exit 64 ;; esac
package_script=${TANA2D_PACKAGE_SCRIPT:-"$script_dir/package.sh"}; app_source=${TANA2D_APP_SOURCE:-"$root_dir/build/Tana2D.app"}; open_command=${TANA2D_OPEN_COMMAND:-open}
if [ "$no_build" -eq 1 ]; then "$package_script" --no-build; else "$package_script"; fi
if [ -L "$app_source" ] || [ ! -d "$app_source" ] || [ ! -x "$app_source/Contents/MacOS/tana2d" ]; then printf '%s\n' "install.sh: packaged app is incomplete or symlinked: $app_source" >&2; exit 1; fi
parent_dir=$(CDPATH= cd -- "$(dirname -- "$destination")" 2>/dev/null && pwd) || { printf '%s\n' "install.sh: destination folder does not exist or is inaccessible: $(dirname -- "$destination")" >&2; exit 1; }
if [ "$parent_dir" = / ]; then printf '%s\n' 'install.sh: refusing a root-level app destination.' >&2; exit 64; fi
if [ ! -w "$parent_dir" ]; then printf '%s\n' "install.sh: cannot write to $parent_dir. Copy build/Tana2D.app there in Finder or choose --destination in a writable folder." >&2; exit 1; fi
destination="$parent_dir/$(basename -- "$destination")"
if [ -L "$destination" ]; then printf '%s\n' "install.sh: refusing symlink destination: $destination" >&2; exit 1; fi
if [ -e "$destination" ]; then
    info_plist="$destination/Contents/Info.plist"
    existing_identifier=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$info_plist" 2>/dev/null || true)
    case "$existing_identifier" in dev.tana2d.manager) ;; *) printf '%s\n' "install.sh: refusing to replace an unrelated app at $destination" >&2; exit 1 ;; esac
fi
stage_dir=$(mktemp -d "$parent_dir/.Tana2D.install.XXXXXX"); backup="$stage_dir/previous.app"; installed=0; pids=
cleanup() {
    if [ "$installed" -eq 0 ] && [ -e "$backup" ] && [ ! -e "$destination" ]; then
        if ! mv "$backup" "$destination"; then printf '%s\n' "install.sh: restore failed; previous app remains at $backup" >&2; return; fi
        printf '%s\n' "install.sh: previous app restored at $destination" >&2
        if [ -n "$pids" ] && [ "$no_open" -eq 0 ] && ! "$open_command" "$destination"; then
            printf '%s\n' "install.sh: could not restart the previous app. Open $destination manually." >&2
        fi
    fi
    if [ "$installed" -eq 0 ] && [ -e "$backup" ]; then
        printf '%s\n' "install.sh: previous app remains at $backup; destination is occupied." >&2; return
    fi
    rm -rf "$stage_dir"
}; trap cleanup EXIT; trap 'exit 1' HUP INT TERM
cp -R "$app_source" "$stage_dir/Tana2D.app"
# The app handles SIGTERM as a graceful shutdown and restores its windows.
# Target only a process owned by this user whose executable is this bundle;
# the shared message socket could belong to a different checkout.
processes() {
    listing=$(ps -axo pid=,uid=,comm=) || return 1
    printf '%s\n' "$listing" | awk -v uid="$(id -u)" -v executable="$destination/Contents/MacOS/tana2d" '
        { pid=$1; owner=$2; sub(/^[[:space:]]*[0-9]+[[:space:]]+[0-9]+[[:space:]]+/, ""); if ($0 == executable) { if (owner != uid) { print "install.sh: destination is running as another user; quit it and retry." > "/dev/stderr"; failed=1 } else print pid } } END { if (failed) exit 1 }
    '
}
if [ -e "$destination" ]; then
    pids=$(processes) || { printf '%s\n' 'install.sh: cannot inspect running processes; quit Tana2D and retry.' >&2; exit 1; }
    for pid in $pids; do
        # Recheck immediately before signalling, in case it has already exited.
        current=$(processes) || { printf '%s\n' 'install.sh: cannot inspect running processes; retry.' >&2; exit 1; }
        if ! printf '%s\n' "$current" | grep -Fx -- "$pid" >/dev/null; then continue; fi
        if ! "${TANA2D_KILL_COMMAND:-/bin/kill}" -TERM "$pid"; then
            printf '%s\n' "install.sh: could not stop Tana2D at $destination; quit it and retry." >&2; exit 1
        fi
    done
    i=0
    while :; do
        remaining=$(processes) || { printf '%s\n' 'install.sh: cannot inspect running processes; retry.' >&2; exit 1; }
        [ -z "$remaining" ] && break
        if [ "$i" -ge 50 ]; then printf '%s\n' "install.sh: Tana2D at $destination did not quit; quit it and retry." >&2; exit 1; fi
        sleep .1; i=$((i+1))
    done
fi
if [ -e "$destination" ]; then mv "$destination" "$backup"; fi
if ! mv "$stage_dir/Tana2D.app" "$destination"; then printf '%s\n' "install.sh: could not replace $destination." >&2; exit 1; fi
if [ "$no_open" -eq 0 ] && ! "$open_command" "$destination"; then
    printf '%s\n' "install.sh: could not open $destination." >&2
    # On a first install keep the signed app available for manual launch.
    # On upgrade the EXIT handler can now put the previous bundle back.
    if [ -e "$backup" ]; then mv "$destination" "$stage_dir/failed.app"; fi
    exit 1
fi
if [ "$no_open" -eq 0 ] && [ -n "$pids" ] && [ -e "$backup" ]; then
    # Launch Services can accept an update that immediately exits. Only
    # require a persistent process when replacing an already running copy.
    # The message socket may belong to a different installation or to setup.
    previous=; stable=0; attempts=0
    while [ "$attempts" -lt 24 ]; do
        current=$(processes) || {
            printf '%s\n' 'install.sh: cannot check the new process. Keeping both copies.' >&2
            exit 1
        }
        if [ -n "$current" ] && [ "$current" = "$previous" ]; then
            stable=$((stable+1))
            [ "$stable" -lt 4 ] || break
        else
            stable=0
        fi
        previous=$current; attempts=$((attempts+1))
        sleep .15
    done
    if [ "$stable" -lt 4 ]; then
        # Do not replace a bundle that may still be in use.
        current=$(processes) || { printf '%s\n' 'install.sh: process check failed. Keeping both copies.' >&2; exit 1; }
        if [ -n "$current" ]; then
            printf '%s\n' 'install.sh: new process is unstable. Keeping both copies.' >&2
        else
            printf '%s\n' 'install.sh: new app did not stay open. Rolling back.' >&2
            mv "$destination" "$stage_dir/failed.app"
        fi
        exit 1
    fi
fi
installed=1; rm -rf "$backup"; printf '%s\n' "installed $destination"
# A normal launch applies these once during startup. Do not run two
# preference writers concurrently on a clean install.
case "$no_open:$destination" in
    1:/Applications/*.app|1:"$HOME"/Applications/*.app)
        if ! "$destination/Contents/MacOS/tana2d" --apply-desktop-preferences; then
            printf '%s\n' "install.sh: could not update desktop preferences. Retry in Tana2D Settings." >&2
        fi ;;
esac
