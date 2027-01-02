# Install Tana2D

Tana2D is a standalone macOS app. Its window engine and window-control helper are
included. You do not need Homebrew, Python, skhd, or an installed yabai to use it.
The engine retains its MIT-licensed yabai foundation and attribution.

## Install the app

1. Open the Tana2D disk image and drag **Tana2D.app** to **Applications** (or unzip
   the app and move it there).
2. Open **Tana2D**. Setup shows one illustrated step per screen, each with one or
   two buttons, and moves on by itself as each requirement is met: move to
   Applications, allow Accessibility, the macOS Recovery change if needed, the
   helper, then a choice of trackpad or keyboard, login startup, and a short
   interactive tour. Click **Start Tana2D** at the end.

The **Copy to Applications** button verifies the staged copy before replacing a
previous installation. Quit the installed copy first. If the new one fails to
open, setup restores the previous bundle. macOS still checks downloads at launch.

Nothing is tiled until the checks pass. Setup resumes where it left off after
the Recovery restart: choosing **Shut Down** or **Restart** in setup registers
Tana2D to reopen at login, and the later login question keeps or removes that.
On Apple Silicon, **Turn On** adds the `-arm64e_preview_abi` boot argument with
administrator approval and preserves any existing boot arguments. The helper setup asks for administrator approval and
installs a root-owned copy with permission to run only its fixed helper-loading
command. No separate window manager or passwordless general shell is installed.

**The macOS security prerequisite is still real.** Full live off-screen placement,
window layers, and overview animations use a helper in Dock. On a stock Mac,
macOS blocks that helper: a one-time change in Recovery and a reboot are required.
The app explains this and includes an [offline setup guide](SETUP.html).
Tana2D never changes SIP or boot arguments automatically. Installing the app takes
two steps; a first-time Mac with the default security settings needs the additional
manual macOS steps. There is no reduced-feature mode hidden behind “Ready.”

The build targets macOS 14 or later on Apple silicon and Intel. Full operation
requires at least one connected display, Accessibility permission, **Displays
have separate Spaces**, and a compatible window helper. Keep an ordinary desktop
visible on at least one display when starting. See the [release review](PRODUCTION-REVIEW.md)
for tested configurations and remaining limitations.

Locally signed builds are for testing. Gatekeeper may block a downloaded copy.
Public distribution requires Developer ID signing and notarization.

## Build from source

Install Xcode Command Line Tools if needed (`xcode-select --install`), then from
the downloaded repository run:

```sh
./scripts/install.sh
```

This builds, packages, installs `/Applications/Tana2D.app`, and opens setup.
`--destination "$HOME/Applications/Tana2D.app"` selects another existing parent
folder. `--no-open` installs without launching or changing desktop preferences. `--no-build` reuses `build/tana2d`.
No `sudo`, package manager, or session script is needed for this step. If the
Applications folder is not writable, the script tells you to copy the built app
with Finder. Existing unrelated applications are never replaced. When updating a running copy at the destination, the installer asks it to shut down and restore its windows before replacement. It retains the previous bundle through launch and rolls back if the replacement exits immediately.

For development without installing:

```sh
make all test
scripts/package.sh
open build/Tana2D.app
```

`TANA2D_SIGN_ID` selects a signing identity; the packaging script remembers it
locally. The bundle uses `dev.tana2d.manager` so Tana2D permissions can
survive updates signed with the same identity. Fresh state lives in
`~/Library/Application Support/Tana2D`. Tana and HorizontalWM settings and layouts
are never imported automatically. Tana2D requires its own Accessibility grant.

## Everyday use and accessibility

- Open **Setup & Settings** from the command palette, reopen Tana2D, or
  right-click the Mouse Mode icon. See the [settings guide](../README.md#settings)
  for display controls, gestures and keyboard shortcuts.
- Press **Control + Option + Command + P** to open the command palette.
  Choose **Mouse Mode** there to add the workspace button to the menu bar.
- **Keyboard** in setup, or **Keyboard & VoiceOver** in Settings, turns off hover focus, reduces
  motion, disables haptics, and shows the menu bar. It keeps Spotlight and app Quit
  on their usual keys and changes the palette to **Control + Command + P**. Other
  settings, rules, and unrelated shortcuts are preserved. These preferences are
  saved in the ordinary JSON config and can be changed there.
- Custom palette rows expose labels, selection, and press actions to assistive
  technology. Camera controls use standard accessible native buttons. The UI uses native setup controls, semantic
  colors, and macOS contrast/transparency preferences. Reduce Motion is observed
  at runtime. End-to-end testing with a person using VoiceOver remains necessary.
- **Open Tana2D when I log in** uses macOS Login Items. If macOS requests approval,
  setup opens the correct settings page. Startup reloads Tana2D’s helper itself.
- **Quit Tana2D** restores eligible surviving windows to their original Space
  and size. If a Space disappeared or a transfer fails, it uses the current
  desktop when available and keeps the top of the window reachable. Windows
  in native fullscreen are left alone. A forced termination can skip restoration.
  The optional legacy migration helper below has a separate recovery journal.

The default launchers use Ghostty when installed, macOS Terminal otherwise,
and the default web browser. Set `settings.showMenuBar` to `false` to use the hidden-menu-bar
workflow. Set `settings.autofocus` to `off` to disable hover focus independently.

## Diagnose without moving windows

```sh
/Applications/Tana2D.app/Contents/MacOS/tana2d --setup-status
/Applications/Tana2D.app/Contents/MacOS/tana2d --check-backend
/Applications/Tana2D.app/Contents/MacOS/tana2d -m strip planes
/Applications/Tana2D.app/Contents/MacOS/tana2d -m strip pacing
```

With the manager running and a normal desktop on each display, the following
checks can be run from the source directory. Python 3 is only needed for the
diagnostic scripts. The Firefox check expects ordinary managed Firefox windows.

```sh
python3 tests/live_health.py
python3 tests/live_firefox_recovery.py
```

The health check compares the PID reported by the running manager with the
process holding the shared lock. It validates the camera and window geometry
on each display without reading titles. The default Firefox check compares
window inventories without moving the camera. Keep the optional `--switch`
mode for an unattended test desktop.

To view setup in a separate window, use one of these commands.

```sh
open -n /Applications/Tana2D.app --args --setup
open -n /Applications/Tana2D.app --args --setup-preview   # browse every screen; buttons do nothing
```

The setup page is `src/setup_ui/onboarding.html`. Opened directly in a browser it runs
on mock state. Select `onboarding.html?mock=fresh`, `intel`, `ready`, `settings` or `preview`.

A failed setup stays open with the next action. Another running window manager
must be quit first. Permission checks run in the launched app; calling a binary
from Terminal can inherit Terminal’s access and is not proof of the app’s grant.

Tana2D installs its own payload at `/Library/ScriptingAdditions/tana2d.osax`, uses
`/tmp/tana2d-sa_<user>.socket`, and stores the root-owned loader at
`/Library/PrivilegedHelperTools/dev.tana2d.window-helper`. The restricted sudo rule
is `/private/etc/sudoers.d/tana2d-<uid>`. These are independent of Tana’s and yabai’s files.
Dock restarts trigger a bounded automatic reconnect using Tana2D’s loader.

## Optional migration from an existing yabai session

`scripts/session.py` is retained only for existing yabai users who want a recorded
handoff and rollback. It is not part of standalone installation or startup.
After setting up Tana2D’s app permission and helper, it can snapshot the old session,
stop the recognized yabai/skhd services and Loop, and launch Tana2D:

```sh
python3 scripts/session.py start --dry-run
python3 scripts/session.py start
python3 scripts/session.py restore
```

Restoration restarts only the services it stopped and restores surviving windows
where the old manager accepts the commands. The optional script still expects the
old installation at `/opt/homebrew/bin/yabai`. Ordinary Tana2D startup never uses it.

Old development-machine launch agents are not automatically deleted. Disable an
old `dev.horizontalwm.login` launcher before enabling native Login Items to avoid
duplicate startup attempts. `scripts/login.sh` remains a compatibility wrapper
that simply opens Tana2D, without running yabai.

## macOS desktop settings

The installed app adjusts the current user’s desktop preferences once, when
window management starts. Opening or cancelling setup leaves them alone.
Wallpaper clicks reveal the desktop only in Stage Manager. On macOS 15 or later,
dragging windows to screen edges or the menu bar and holding Option while
dragging no longer invoke macOS tiling. macOS can take time to apply these changes.

In **Settings → General → macOS desktop**, use **Restore** to restore the values
saved before Tana2D changed them. If you changed a setting afterward, Restore
leaves your newer value alone. **Apply** turns off these behaviors again and
saves the current values for a later restore. Use **Restore** before removing
Tana2D if you want the previous behavior back.

## Remove Tana2D

Turn off **Open Tana2D when I log in**, then quit Tana2D. If you used the optional
migration script, restore that session first. To remove the helper too, while the
app is still installed:

```sh
sudo /Applications/Tana2D.app/Contents/MacOS/tana2d --uninstall-sa
sudo rm -f /Library/PrivilegedHelperTools/dev.tana2d.window-helper "/private/etc/sudoers.d/tana2d-$(id -u)"
```

The helper is shared by Tana2D users on the Mac; remove it only when nobody else
uses Tana2D. Then move Tana2D.app to Trash. Saved settings remain in Application
Support unless you remove them yourself. Restart to unload any helper still in
Dock; the offline guide explains how to restore normal SIP settings.

## Package a release

```sh
scripts/release.sh --format dmg
```

The result is `dist/Tana2D-0.7.0.dmg` for the current bundle version, with
Tana2D.app and an Applications shortcut. ZIP is the default format. A release
build runs `make universal` and requires arm64 and x86_64 in both the app
executable and its nested helper. `scripts/release.sh --no-build` reuses
`build/universal/tana2d` without building and applies the same architecture
checks. The packaging script checks the source version and minimum OS recorded
in every executable slice. Rebuild after changing versions or switching builds.
Normal `make all`, `scripts/package.sh`, and source installs remain host-native.
Use `scripts/package.sh --universal` to build a universal app.

Run `make verify-release` for a local check. This creates a ZIP under
`build/verification`, extracts it, and checks the app signature, both slices,
bundle metadata, setup resources and the helper signature after extraction.
It never submits the app or changes the installed copy.

For a public release use a Developer ID Application identity and a keychain
notary profile. The following command submits the signed disk image to Apple.

```sh
TANA2D_SIGN_ID='Developer ID Application: …' TANA2D_NOTARIZE=1 TANA2D_NOTARY_PROFILE='…' scripts/release.sh --format dmg
```

The [Apple packaging workflow](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution)
differs by format. For a DMG, the script signs the finished disk image, submits
it, then attaches and validates the ticket on the image. For a ZIP, it submits
a temporary archive and attaches the ticket to the app before repackaging it.
Both workflows keep the previous artifact until the new one succeeds.

The default DMG layout uses Finder to arrange the icons. For a plain disk
image without Finder automation, set `TANA2D_DMG_LAYOUT=plain`. To check
either type of local package, pass its path to `scripts/verify-release.sh`.
DMG verification mounts the volume read-only, checks the Applications
shortcut and the app, then ejects the volume.

For a public candidate, run the command for the file you intend to ship.

```sh
scripts/verify-release.sh --public dist/Tana2D-0.7.0.dmg
scripts/verify-release.sh --public dist/Tana2D-0.7.0.zip
```

These checks require timestamped Developer ID signatures, hardened runtime on
the app and helper, a stapled ticket and Gatekeeper acceptance on this Mac.
Use a clean Mac for the separate first-launch check.

Signing, notarization, installation on a clean Mac, real helper injection, login,
and physical gesture/VoiceOver use are distinct acceptance checks. See
[verification](VERIFICATION.md) for evidence and limitations.
