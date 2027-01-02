# Tana2D

[Download the macOS preview](https://tana2d.vercel.app/) · [Setup guide](docs/INSTALL.md)

[Watch the 68-second illustrated tour](docs/video/tana2d-tour.mp4) · [Captions](docs/video/tana2d-tour.vtt) · [Keyboard shortcuts](#controls) · [Computer use](docs/COMPUTER_USE.md)

A macOS window manager with an unbounded two-dimensional workspace. Derived from
[Tana](https://github.com/elliott-leow/Tana), and inspired by DriftWM. The name comes from the Japanese word for shelf (棚 (たな))

**Experimental.** The current build requires macOS 14 or later and a compatible
helper in Dock. Review the [installation prerequisites](docs/INSTALL.md) and
[release blockers and live test results](docs/PRODUCTION-REVIEW.md) before
installing. The [verification record](docs/VERIFICATION.md) covers earlier
performance and behavior checks. This window manager includes AI-generated code.

Using a mouse? Turn on [**Mouse Mode**](#mouse-mode) in the command palette
to zoom with **⌘ + wheel** and pan by **holding the wheel and dragging**.

## Settings

Reopen Tana2D from Applications, choose **Setup & Settings** in the command
palette, or right-click the menu bar mouse icon. Press **⌘F** to find a
control or shortcut. **⌘S** applies your changes. **Revert** discards pending
edits across all sections. Login and macOS desktop controls apply immediately.

![General settings showing the focus preview, Mouse Mode, VoiceOver, login and macOS desktop options](docs/images/settings.png)

- **General** lets you try window focus on miniature windows, enable Mouse
  Mode, set login behavior and restore your [macOS desktop preferences](docs/INSTALL.md#macos-desktop-settings).
- **Navigation** controls wheel zoom, trackpad speed, momentum and how quickly
  the workspace pans when you hold a drag near an edge.
- **Displays** maps your screens. Choose **Identify displays** to match each
  number to a monitor. Select a screen to adjust its speeds and edge delay,
  or use **Move pointer here** to bring the arrow to its center. The pointer
  ring defaults to **On entry**. Choose **While moving** for extra visibility
  or **Off** to hide the ring. Restore defaults here affects only that screen.
- **Appearance** previews border colors, thickness, opacity and corner radius.
- **Shortcuts** lets you record, disable or restore an action's key combination.
- **App controls** lists exceptions for pinch, mouse input and Command + Return.

Display overrides are stored by hardware UUID in `settings.displays`. Each
screen inherits the global speeds until you customize them. Changes to screen
arrangement and resolution use **Arrange in macOS**. The **Settings file**
button opens the JSON file for advanced rules.

## Moving around the workspace

Choose **Show workspace** in the command palette to browse with one hand.
Scroll with two fingers or drag the background to pan, pinch to zoom, and click a
window to enter it. Three-finger panning and pinching also work directly,
without holding a key. Fn/🌐 activation is available as an opt-in setting.

A pinch belongs to whoever has a use for it, decided as the fingers land:

- **Three fingers** closing or parting always zoom the plane, wherever the
  pointer is. A three-finger gesture is a pan or a zoom, never both: it zooms
  once the fingers' spacing has changed by 3.5 mm and by at least 0.8 of how
  far they have travelled together, and a swipe that has travelled 5.6 mm
  stays a pan until the fingers lift.
- **Two fingers** zoom the plane too, everywhere, with one exception: over
  the content of an application that takes a pinch itself (a map, a document
  page, a canvas) the pinch is that application's, and Tana2D does not read
  those fingers at all. macOS cannot say whether what is under the pointer
  responds to a pinch, so these applications are a list: `"pinchApps"` in
  `settings`, bundle identifiers, by default Maps, Preview, Photos, Freeform,
  Google Earth, Figma and Sketch. Browsers are not on it, so a pinch over a
  web page zooms the plane. **Two-finger pinch: this app / the workspace** in
  the command palette adds or removes the focused application and saves it.
- Even over those applications the plane keeps the pinch on the title bar
  (the top 32 points, where a window is dragged from) and resize edges, and
  whenever it is zoomed out or in workspace mode, so the way back to 100%
  always works.

The two-finger pinch is read from the fingers' separation,
so the thumb may rest or both fingers drift while they part; the fingers need
not move against each other. A pair of fingers zooms once its spread has
matched its shared travel for a few hundredths of a second, both overall and
in the latest motion, so a scroll whose fingers set off one before the other
is still a scroll; a pair decided a scroll stays one until it lifts, so a
scroll in an application never turns into a zoom part-way. Clicks and drags
(including screenshot selections) exclude their contacts from zoom until
every finger lifts; rotations also stay separate from pinch zoom. A pinch the
system's own recogniser reports zooms at once.

Four more checks keep a scroll from zooming, since the fingers of a scroll
can part or close a little on their own (they curl toward each other as they
land for the next stroke, and one finger may do all the moving):

- The spread has to reach 4 mm when the fingers move against each other, and
  5.6 mm otherwise. The zoom catches up on that distance once it starts.
  These distances (and the three-finger ones above) are a share of the
  trackpad's width, quoted for a 160 mm trackpad: on a 122 mm MacBook
  trackpad they are about three quarters as long. The log reports the
  trackpad's own millimetres.
- At 100% there is nothing to zoom in to, so parting fingers never zoom and
  never take a scroll away from the application.
- Fingers that close must have started at least 30 mm apart. Two fingers
  side by side, as in a scroll, have nowhere to close to.
- Two fingers that land within a second of scrolling (including its
  momentum) need twice the spread.

Each decision is logged with its distances (`log show --predicate 'process ==
"tana2d" AND eventMessage CONTAINS "pinch"'`); `held` lines are pinches these
checks declined. Zoom stays anchored at the pointer all the way
back to **100%** and preserves every window's size. A pinch toward 100% that
comes to rest at 90% or more finishes the zoom to exactly 100% about the same
point. There are no workspace walls. A pinch zooms out until every window
fits on screen (or to 20%, whichever is further) and no further, and it comes
to rest exactly where the fingers stopped.

Clicks use recent deliberate interactions rather than hover focus alone.
After panning or pinching out, a plain click on a window's body focuses it
and returns it to 100%. A click while continuing work in the same app stays
native; native scrolling, typing, modified clicks, and explicit app activation
establish that history. Switching to another window while zoomed out selects
it. Unknown or expired history preserves native clicks above the far-view
cutoff (`"zoomClickThreshold"`, default 0.5); below it, plain body clicks select.
Title bars, native window controls and resize edges retain their own behavior
outside explicit workspace mode. Selection commits on release. Dragging
content stays native except while explicitly browsing in Mouse Mode. Recent interaction history expires after 30 seconds.

Zoomed out far enough that title bars are hard to read, every window wears
its name: a pill near its top with the application's icon and the window's
title. Below 45% the label keeps the distinguishing parts of long titles.
Below 20% it shrinks to an icon. Point to a window to see the longer title.
A small map shows the viewport during long trips and disappears when travel
stops. Names fade in below
60% and are fully shown by 50%, where a click on a window selects it; a pill
sits just below the title bar, so clicking a name enters that window. A name
stays on its window through every pan and pinch, keeps its size on screen,
and is covered by whatever covers the window, such as a dialog or another
window in front. `"windowLabels"` sets the zoom below which names show
(default 0.6); 0 turns them off.

Zoom never remaps the pointer or
changes display configuration. At 100%, once the camera rests, every visible
window's own frame matches where it is drawn, wherever it sits on screen, so
hover and clicks land where the pointer is. Some applications track hover by
polling the cursor position themselves (Firefox, for example). Their in-app
hover effects, and menus they open at the pointer, can appear offset while
zoomed out, and at 100% in a window resting with its title bar above the menu
bar: macOS will not let an application's frame go there, so
its own record stays below the menu bar while the window is drawn higher.

Hover focuses the window the pointer settles on: once it slows over a window
or stops (within a few hundredths of a second), not every window a quick
sweep passes over, and at most every 150 ms. Each focus change makes macOS
switch the front application, which costs every process involved. At 100%,
hover focus never changes zoom or moves the camera. Hover never steers the camera: while it moves, hovering does nothing,
and the window under the pointer is focused once the camera rests. All windows
move together in one compositor transaction per frame, and windows above the
top edge stay visible. Native windows keep accepting clicks during panning.

With the standard macOS menu bar showing, windows the plane carries under it
stay visible there, behind soft glass that keeps the menu bar readable. Its
blur thins out below the menu bar's lower edge, so it has no visible edge. On macOS
26 and later the menu bar would otherwise put a copy of the wallpaper behind
itself and cut those windows off. To prevent that, Tana2D removes
WindowServer's document tag from a window while the window is under the menu
bar, and gives it back once the window leaves, Tana2D pauses or Tana2D quits.
Without that tag a window counts as a floating panel to WindowServer. This
needs window helper 0.5.11 or later; with an older helper the menu bar keeps
the macOS behavior.

There is no on-screen camera panel. Use the gestures and shortcuts below or
the command palette.

## Install

```sh
make all test
./scripts/install.sh
```

The installer builds and installs `/Applications/Tana2D.app`. Open it, grant its
own Accessibility permission, and set up its bundled window helper. Quit other
window managers before starting it. The setup page checks these requirements.

Full operation requires the helper's existing macOS security prerequisites.
See [installation and setup](docs/INSTALL.md). Supported configuration is
macOS 14 or later, with one display or several (see
[Several displays](#several-displays)). Real gesture feel and login persistence
require testing on the target Mac.

## Controls

**Mod** means **Control + Option + Command**. These are the defaults.
To recover a window outside the current view, press **Mod + W**, type the
app name or title, select it and press **Return**. For keyboard-only and
shell-based workflows see [Computer use](docs/COMPUTER_USE.md).

| Input | Action |
| --- | --- |
| Mod + B or Mod + N | Go back or forward through the settled views on this display |
| Mod + D | Name and save the current view, including its zoom |
| Mod + J | Choose a saved view. Return visits it and Option + Return removes it |
| Option + Return in Find | Bring a second resizable window on this display beside the active one |
| Mod + U | Return the borrowed window and restore the original pair and view |
| Mod + M | Select or deselect the focused window |
| Shift-click in Show workspace | Add or remove a window from the selection |
| Mod + G | Group or ungroup the selection. Drag one member to move the group |
| Mod + Shift + M | Clear the selection. Groups stay together |
| Mod + Shift + E | Tile only the selected windows |
| Hold Space during a title-bar drag | Zoom out for a longer move. Release the mouse at the destination |
| Drag a shared edge and release | Resize adjacent ungrouped tiles together. Grouped windows resize as a set |

To drag a downloaded file into another app, put both windows in view and
drag the file from the Downloads panel. Tana2D holds hover focus steady
through the drop. It also pauses hover switching during typing. Move quickly
past an edge to skip a snap, or slow down beside a window to dock.

If Firefox stops responding to macOS Accessibility, Tana2D keeps eligible
document windows on the plane using their WindowServer identities. They
keep their native size. Use Firefox's own controls for operations such as
resizing or closing while this lasts. The manager periodically retries
Accessibility and reconnects to the same tiles when possible.

### Mouse Mode

Open the command palette (**Mod + P**) and choose **Mouse Mode**. This adds
a mouse icon to the menu bar and saves `settings.mouseMode` in the config
(off by default). Choose **Mouse Mode** again to remove the icon.

With Mouse Mode on, **hold Command and turn the wheel** over an app to zoom
the workspace around the pointer. **Press the wheel and drag** to pan at
any zoom. The drag moves the workspace where you pressed the wheel, even
if the pointer crosses onto a second display. A middle click with less than
five points of movement goes to the app on release. Plain scrolling, side
buttons and left drags stay with apps outside browsing.
In **Settings → App controls → Mouse controls inside these apps**, add
apps that need their own ⌘-wheel zoom or middle-button drag at normal size
(`settings.mouseApps` stores their bundle identifiers). You can still navigate
over them while browsing. Trackpad scrolling keeps its normal behavior.

Under **Settings → Navigation → Wheel zoom direction**, **Automatic** makes
rolling forward zoom in, independent of Natural Scrolling. If a mouse driver
rewrites the direction, choose **Follow scrolling** or **Reverse scrolling**.
The direction applies to both ⌘ + wheel and the browsing wheel. Turn on
**Reverse ⌘ + wheel only** to flip the direction while holding Command
and keep the browsing wheel as it is. With both reversals on, ⌘ + wheel
follows macOS scrolling again. Settings shows the resulting direction
before you save. Neither setting changes app scrolling,
trackpad gestures or dragging. In the config, set `settings.wheelZoomDirection`
to `device`, `follow` or `reverse` and `settings.invertCommandWheel` to
`true` to reverse just the Command gesture (off by default).

With **Settings → Navigation → Auto-center windows** on, zooming in to 100% centers the window or split group
under the pointer. One more zoom-in notch at 100% also centers it. Zooming
out stays anchored to the pointer. Releasing the middle button leaves the
camera where you put it.

**Click the mouse icon** to see the windows on this display. **Show workspace**
or **Mod + S** opens the same view. While browsing, the mouse icon fills in. Moving the pointer previews the workspace
without switching apps.

| While browsing | What happens |
| --- | --- |
| Drag the background or a window’s contents | Pan in any direction. The workspace follows the pointer |
| Turn the wheel | Zoom around the pointer, up to 100% |
| Mouse Back / Forward | Preview earlier or later camera locations on this display |
| Click a window | Focus it at 100% and return control to the app |
| Drag a title bar or Option-drag a window | Move the window. Its edges still resize it |
| Right-click, press Escape or click the mouse icon again | Return to the previous view. Deliberate window moves are kept |

The long hint appears on your first three visits. After
that, a shorter reminder appears. Set `wheelGain` to change wheel zoom speed.
Two-finger trackpad scrolling still pans when browsing. The palette and pause shortcuts also work while paused so you can resume.

**Quick switching** works even with Mouse Mode off. Hold **Control + Option +
Command + V** (`spring-browse`), point at a window and release V to enter it.
Escape, a quick tap or releasing over empty space takes you back.

**Dragging between apps** works on both the built-in and external displays.
Hold a file or other native drag at an edge. A blue glow builds during the
hold, then the camera pans and eases near a possible target. Leave the edge
and pause for about half a second over a partially visible or zoomed-out
destination to bring it into view. The app receives the drop. A text selection
without a macOS drag image stays in the app. The default hold is 0.18 seconds
(`edgePanDelay`, 0–0.8) and the speed multiplier is 1 (`edgePanSensitivity`,
0.25–3). Crossing to another display stops the edge pan.

### Workspace and window controls

**Command + Shift + Return** fills the screen with the focused window.
Press it again to restore the arrangement. **Command + Return** opens a
terminal over empty desktop space and in apps where the shortcut is free.
Both work with keypad Enter. Tana2D opens Ghostty if installed and uses
macOS Terminal otherwise. Both terminal shortcuts target the display under
the pointer at key-down, even if you move the mouse while the app starts.

In **Firefox**, Command + Return opens a terminal once Tana2D knows the
focused tab’s title. When the title identifies Google Docs, the shortcut
still inserts a page break, even with the pointer on wallpaper. To keep
Firefox’s own shortcuts on all pages, add Firefox to **Keep ⌘ Return in
the app** under **Settings → App controls**.

Over other windows, Tana2D checks the **focused app**’s menu shortcuts in
the background. During a first check or an incomplete read, the key stays
in the app. Other common browsers, editors and messaging apps also keep it
for commands missing from their menus.
**Control + Option + Command + T** opens a terminal even in those apps.

Use **Settings → Shortcuts** to switch the maximize, desktop terminal and
automatic in-app shortcuts independently (`maximizeReturn`, `desktopTerminal`
and `autoTerminal`). Under **App controls**, add an app to **Open a terminal
with ⌘ Return** (`terminalApps`) or **Keep ⌘ Return in the app**
(`appReturnApps`). For a short list of terminal apps, switch automatic
detection off and add only those apps. A custom binding for another action
takes priority. An older terminal binding on Command + Return follows these
rules. Choose **Use default** for **New terminal** to restore the separate
global shortcut. The terminal uses `settings.commands.terminal`, with
support for older `commands.terminal` entries. A launcher that controls an
existing app through AppleScript may request Automation access on first use.

| Input | Action |
| --- | --- |
| Command palette → Show workspace | Enter one-handed workspace browsing; choose again to return |
| Two-finger scroll or background drag in workspace mode | Pan in any direction |
| Click a window in workspace mode | Enter the window at 100% and resume native app gestures |
| Right-click in workspace mode | Return to the focused window, or to the previous view in Mouse Mode |
| F11 (Fn + F11 on a laptop) | Enter or leave native fullscreen for the focused window |
| Command + Shift + Return or Control + Option + Command + X | Maximize at 100% and move obstructing windows aside. Press again to restore the arrangement |
| Three-finger swipe | Browse the workspace in any direction, including diagonals |
| Three-finger pinch | Zoom the plane out, or back up to 100%, anywhere |
| Two-finger pinch | The same, except over the content of an application that takes a pinch itself (`pinchApps`: Maps, Preview and the like), where it is that application's |
| Control + Option + Command + Return (or S) | Zoom out to the whole workspace; press again to return to the focused window at 100% |
| Four-finger swipe down | Center the active window at 100% without resizing it |
| Four-finger swipe up | Open the same click-to-center mode |
| Command + Return or Command + keypad Enter | Open a terminal over empty desktop or when the focused app leaves the shortcut free |
| Control + Option + Command + T | Open a terminal anywhere (Ghostty or macOS Terminal) |
| Control + Option + Command + O | Open your default browser (`commands.browser` in the config runs something else instead) |
| Control + Option + Command + arrow | Focus the nearest window in that direction |
| Control + Shift + Option + Command + arrow | Move the focused window one grid step |
| Click a window after panning or pinching out | Focus it and zoom to 100%; body drags stay with the app |
| Drag a title bar, or Fn-drag a window | Follow the pointer; dock beside nearby windows, with a blue bar in the gap for every docked edge |
| Drag a window over another and pause | Tile them side by side so they fill the screen at 100%; the half of the other window the pointer is over is where the dragged one goes. Release to accept; move off, press Escape or hold Command to cancel |
| Drag a window to the edge of the screen | Push part of the window past the edge and hold briefly to pan. Pull back to stop, or take the pointer to the edge for faster travel. An edge hold takes priority over a new split. If a snap or split preview is already showing, push the pointer to the edge to pan |
| Control + Option + Command + E | Tile the windows on screen into equal columns that fill it |
| Control + Option + Command + A | Tidy up: close the empty space between scattered windows and uncover any window mostly hidden behind another. Windows keep their places relative to each other and the focused window stays put; Undo reverses it |
| Control + Option + Command + W | Find a window: type part of its app or title, press Return to fly to it at 100% (or bring it back if minimized or hidden). The list starts with the windows you used most recently, and says where each one is ("On screen", "→ 2 screens") |
| Hold Command while dragging | Place the window freely, without docking |
| Drag a window edge or corner | Resize in plane coordinates, preserving the opposite edge |
| Control + Option + Command + F | Return to the focused window at native size |
| Control + Option + Command + 0 | Return to actual size |
| Control + Option + Command + Z | Undo a move, resize or tiling change on this plane, up to 32 steps |
| Control + Option + Command + Shift + Z | Redo an arrangement change |
| Control + Option + Command + P | Open the command palette |

Find Window highlights matching windows on the current plane as you type.
The map shows matches beyond the screen. Arrow keys change the highlighted
result without switching apps. Return enters the selected window and Escape
dismisses the search. When tiling, the preview also shows neighboring windows
that will move out of the way.

In workspace mode, drag a title bar to
rearrange a window or drag its side/bottom edge to resize it. Ordinary
scrolls and rotations stay with macOS and the app;
Shift-click selects a window while browsing. Outside workspace mode, modified clicks retain their app meanings. Set `settings.gestureActivation` to `"unmodified"` (the default) for
one-handed global workspace gestures, or `"fn"` to opt into requiring Fn
outside workspace mode. Existing custom keyboard shortcuts remain configured as
written; remove an override to adopt its new default.

On first launch, windows start in a grid. Later launches in the same login session restore the saved plane for surviving windows.

You can also save an arrangement for reuse on the current plane. From the repository, run

```sh
build/tana2d -m strip layout-save "Writing"
build/tana2d -m strip layout-list
build/tana2d -m strip layout-load "Writing"
```

Loading matches windows by app, restores their positions, sizes and camera,
and opens missing apps once. It waits up to 30 seconds for new windows.
If no window matched at first, the first match brings the saved view into
focus unless you have already moved on. Existing tabs stay together. Late
windows get their own positions and do not join earlier tab groups.
Saving under the same name replaces that arrangement.
Use `build/tana2d -m strip planes` to inspect the camera and tiled window
geometry on each display without switching focus or reading window titles.

**Arrange in grid** in the command palette resets the arrangement while
keeping the workspace unbounded. New windows take the free place nearest the window in use,
filling gaps rather than extending the arrangement, without repacking existing
windows. A window Tana2D misses when it opens (some apps announce their
windows late) is picked up within about a second, sooner if it is clicked,
and joins the plane where it is shown rather than flying away. Movable, normal-level main windows join the workspace at their native size,
including fixed-size windows and applications with custom accessibility roles
such as Adobe Audition. Windows that belong to another window are never tiles:
dialogs and alerts, inspectors and utility panels, windows attached to a parent
window, and modal windows. Each floats above the plane and keeps its place
beside the window it belongs to, panning and zooming with it. Drag one to give
it a new place; the owner is its parent window, or else its application's
window under it. App rules (`appRules`) apply to main windows only. Elevated
system surfaces retain their separate behavior.

Native fullscreen works as it does without Tana2D: the green button, View >
Enter Full Screen, Control + Command + F, or **F11** (Fn + F11 on a laptop
keyboard; Tana2D takes the key before macOS's Show Desktop). The window goes to
its own Space and its tile leaves the plane until it returns, to the same place.
Leaving fullscreen by any route brings the camera back to that window at 100%.
The window rejoins its plane only once macOS has put it back on an ordinary
desktop: during the exit animation it can still be on the fullscreen Space, and
the housekeeping sweep returns any tile it finds on a plane's desktop that no
plane holds. A window that was already fullscreen when Tana2D started is
placed in view like a new window when it leaves fullscreen. While a fullscreen
application is in front, its trackpad gestures, scrolling, clicks and the
pointer are its own: swipe between Spaces, pinch to zoom the page, or open
Mission Control as usual. Hover focus is off then too, so resting the pointer
where a plane window would be never focuses it and pulls you out of
fullscreen. Change the key with `"fullscreen"` in `shortcuts`.

### Several displays

With **Displays have separate Spaces** on (the macOS default, in Desktop &
Dock settings), every display has a plane of its own: its own windows, pan and
zoom. The plane under the pointer is the live one. Gestures, shortcuts, hover
focus and new windows act on it. Moving the pointer onto another display makes
that display's plane live as soon as nothing is in progress on the current one.
A glide or zoom still running on the plane you left either finishes first or,
after a second or as soon as you start a gesture or click over the other
display, stops where it is. The plane you left stays exactly as it was. Its
camera is kept, and saved per display with the layout.

Drag a window onto another display to move it to that display's plane. It
lands under the pointer at the new zoom and slides inward at the edges.
If a resizable window is too tall or wide, only the dimension that overflows
shrinks to fit the usable screen at 100%. Move it back to a larger display
to recover its original size. A manual resize takes precedence.

While the pointer is over the other display
the window does not dock or tile against windows of the plane it came from.
Edge panning also stops on that side, since the edge leads somewhere. Command-Tab,
the Dock or an application bringing a window forward on another display makes
that display's plane live, so its camera can show the window.

A display showing a fullscreen application has no live plane. Over it,
gestures and the pointer belong to that application, as above. When a display
is disconnected, its windows join the plane of the display macOS moves them
to, where they appear on screen. Reconnecting the same monitor during the
same run restores its camera and eligible windows when the desktop can be
identified safely. Windows you moved or resized in the meantime stay put.
Windows that would lie mostly over a
neighbouring display are drawn by the plane without moving their macOS frame
there, so macOS does not hand them to that display. With separate Spaces off,
one Space spans every display and there is a single plane, as before.
`tana2d -m strip planes` prints each display's plane, its camera and whether
it is live. The display model has automated coverage. Physical disconnect and
reconnect outcomes still depend on how macOS migrates Spaces.

Camera commands animate position and zoom together. Zoom preserves native
window dimensions. Control + Option + Command + X (fit to screen) explicitly resizes
the active window to fill the screen. A window on screen at 100% fills exactly
the screen in view, so the camera stays put; one partly off it fills the
nearest screen that holds it; zoomed out, it grows along its row toward the
more open side. macOS Reduce Motion disables camera transitions.

Windows in the way of a window filling the screen, or of a new tiled group,
are pushed aside the way solid blocks would be, never lifted off to some free
place elsewhere. Each goes straight away from the edge that reaches it (one
beside the growing window goes sideways, one below it goes down) and only
until it is a window gap clear; a window that was already underneath leaves
by the shortest way out, sideways rather than vertically when the two are
close. A pushed window pushes whatever is in its path in turn, but only once
the space between them is used up, so a row shifts along as a row, windows
keep their order, and windows that overlapped move together. A tiled group is
pushed as one block. Everything moves together on one curve, so nothing
passes through anything on the way, and Undo puts it all back.

Pan speed follows the zoom: quick among full-size windows, gentler and easier
to aim across a zoomed-out plane. A three-finger pan moves the plane 1.55 times
the fingers' travel at 100%, 1.17 times at 50% and 0.89 times at 25%,
multiplied by `swipeGain`. Two-finger scrolls in workspace mode follow the same
curve from 1.25 times macOS's own scroll distance at 100%.

When the Mac is busy, the fingers' reports and their lift can reach Tana2D
together, with no frame drawn in between. The pan is then released from the
last report rather than from the frame on screen, so the distance moved, the
glide and centering are the same as on an idle Mac.

A three-finger pan that is still moving when the fingers lift carries on
briefly and eases to rest; a pan that stops before lifting stays exactly where
it is. At 100%, when a pan brings a window close to the center of the screen
(within 200 points of its centered view, moving toward it), the camera finishes
centering it. Small direct near-center passes also settle into place, including gentle overshoots. Ambiguous choices stay where released. Panning away from a centered window is never pulled back. In the same way, as
macOS keeps every title bar below the menu bar, a glide carrying the plane down
that would land with the window it shows tucked just under the menu bar
(within the same reach) carries on to bring that title bar on screen. It only
ever continues the way the glide was going: a pan stopped before lifting,
sideways and upward glides, and deeper looks stay exactly as released. Set
`"autoCenter": false` or `"panMomentum": false` to turn either off, and
`"autoCenterDistance"` (20–400 points) to change the reach. The optional
`"magneticCentering": true` setting restores a small nudge toward a nearby
window after other pans and on deliberate hover; it is off by default.

Camera transitions zoom about the one point that stays put on screen, so
zooming into a window grows it in place rather than drifting sideways. Short
hops settle faster than long trips. A command issued while the camera is
still moving (a second arrow press, or a glide interrupted by a shortcut)
keeps the part of that motion heading toward the new target, instead of
stopping and restarting.

**Show workspace** (Control + Option + Command + Return) preserves every window's world position and
uses the tight bounding rectangle of the arrangement, with a small screen margin.
**Return to window (100%)** (Control + Option + Command + 0) returns to the focused window
at **100%**.

## Separate from Tana

| Item | Tana2D |
| --- | --- |
| Application | `/Applications/Tana2D.app` |
| Executable | `build/tana2d` |
| Bundle identifier | `dev.tana2d.manager` |
| Configuration and layout | `~/Library/Application Support/Tana2D/` |
| Manager socket | `/tmp/tana2d_<user>.socket` |
| Helper socket | `/tmp/tana2d-sa_<user>.socket` |
| Privileged helper | `/Library/PrivilegedHelperTools/dev.tana2d.window-helper` |
| Scripting addition | `/Library/ScriptingAdditions/tana2d.osax` |

Tana's app, configuration, saved layouts, and helper are preserved. Tana2D does
not automatically import Tana or HorizontalWM state. The two managers share an
exclusion lock so they cannot manage windows simultaneously.

## Development

```sh
make all          # build/tana2d
make test         # geometry, runtime, configuration, setup, packaging
scripts/package.sh
open build/Tana2D.app
```

`TANA2D_SIGN_ID` selects a signing identity. Packaging remembers the selected
identity locally for subsequent builds. Run `make verify-release` to check a
local universal ZIP. See the [release instructions](docs/INSTALL.md#package-a-release)
for signing, notarizing and verifying a public ZIP or disk image.

Core code is in `src/`; the patched MIT-licensed yabai engine is in `vendor/yabai/`.
The internal `strip` command namespace and some source filenames are retained
for compatibility with that engine. They do not imply a bounded horizontal layout.

See [verification](docs/VERIFICATION.md) for the checks performed on this fork.

## License

MIT. Includes the MIT-licensed [yabai](https://github.com/asmvik/yabai) foundation.
The packaged app includes its third-party license notice.

### Content drags

A zoomed-out body press can still click to enter a window. Once it moves five
display points, the original press is handed to the application so files, text,
and tabs retain native drag-and-drop behavior. Title bars and explicit Fn-drags
move whole windows.

While dragging a file, selected text, or another item between apps, hold the
pointer near a screen edge to pan the workspace. Move back from the edge to
stop, then drop normally. Crossing onto another display stops the pan.
Selecting text by dragging does not move the camera.

### Tiling windows side by side

Drag a window by its title bar (or Fn-drag it) over another window and pause
for a moment. The screen the pair will fill appears as columns: the dragged
window's column is solid and says **Release to tile**, the other window's is
dashed and named. The pointer chooses the side: over the left half of the
other window the dragged window goes on the left, over the right half on the
right. Once the columns show, moving the pointer across the middle switches
sides at once, with a tick on the trackpad; there is no second pause.
Release to tile.

The tiled windows are a group that fills exactly one screen. At 100% the
group is the screen being looked at. Zoomed out, it forms where the other
window was, and showing either window at 100% (clicking it, Control + Option
+ Command + 0, the four-finger swipe, Command-Tab, keyboard navigation, or a
pan or pinch that comes to rest near it) frames the whole group, so both
windows fill the screen. Windows the new group would cover are pushed aside
out of its way, as for fit to screen. Zoom never changes.

Drag a third window over a group to add it as a column: the columns become
equal thirds, and the pointer chooses which boundary it joins at (up to four
columns while each stays at least 360 points wide). Drag a member over its
partner to trade places; bring it back close to its place to return it, or
put it down anywhere else to take it out of the group.
A group is recognised from the windows' own positions, so it survives undo,
relaunch and app restarts; moving or resizing a member out of its column
ends it.

**Tile windows on screen** (Control + Option + Command + E, also in the command
palette) does the same without dragging. The windows with at least a
third of their area on screen, and the focused window, become one group of up
to four equal columns in their left-to-right order, and the camera goes to
it at 100%. Undo puts them back.

To bring distant windows together, drag one toward the edge of the screen:
within 44 points of it the camera moves that way after a moment, slowly near
the inner side of the band and at up to 1500 points per second at the edge,
while the window stays in hand. This works for title-bar drags at 100% as
well as zoomed out. A drag that starts inside the band, such as on the title
bar of a window at the top of the screen, pans only when the pointer goes
further toward the edge.

Sweeping across windows never tiles: the pointer has to slow down over a
window. A window the pointer was already over when the drag began needs the
pointer to leave it or travel a little first, so nudging overlapping windows
never tiles them. Move off the window, press Escape, or hold Command to place
freely instead. Fixed-size windows are never tiled. What is shown when the
button goes up is exactly what happens. If an application then refuses to
become narrow enough, every window returns to where it was before the drag.
Ordinary edge docking is unchanged and separate: windows dock when their
edges meet, and tile only when the pointer is over another window.
