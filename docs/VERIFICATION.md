# Tana2D verification

This record covers the separate Tana2D fork. Historical Tana evidence is retained
in [TANA-VERIFICATION.md](TANA-VERIFICATION.md).

## Tana2D 0.7.0 on December 17, 2026

- The production build and `make test` passed, including the native placement,
  input guard, ordering, stale snapshot, history, spatial search, grouping,
  late discovery and agent checks. `make bench` results are in
  [Performance](PERFORMANCE.md).
- With 28 tiles on one display, two Firefox documents went missing when
  Firefox returned `kAXErrorAPIDisabled` for all window queries. WindowServer
  still reported both. After recovery, restarting Tana2D preserved both
  IDs, every tile rectangle and the camera. Bringing each recovered window
  into view produced the expected 1686 by 1047 native frame. The installed
  helper switched A to B to A. The foreground process and a WindowServer
  hit test identified the intended tile. Text-field focus inside Firefox
  was unverified. Both windows were managed with normal Accessibility
  references after a Firefox relaunch. Reconnection in the same process
  has not been observed live.
- When Accessibility is unavailable the fallback handles regular Firefox
  document candidates at least 500 by 300 points. It checks ownership,
  level, parent, sticky status and fullscreen state. Without a role from
  Firefox it cannot identify every possible popup. Small windows may wait
  for Accessibility. The fallback positions windows at their native size.
  `python3 tests/live_firefox_recovery.py` compares the current inventory
  with Core Graphics. Its optional `--switch` test moves the camera.
- A separate Firefox test profile downloaded a generated file over local
  HTTP. A simulated mouse drag from the real Downloads panel delivered
  the expected file to a native receiving app. Firefox retained foreground
  focus during the transfer. The test did not change existing tile positions.
  The later Accessibility outage occurred in a different Firefox process.
  Its cause is unknown.
- `tests/live_content_drag.py` verified native file delivery and unchanged
  source and destination geometry at 100%, 40% and 70% using disposable
  fixture windows. `tests/live_navigation.py` checked offscreen reveal,
  history, saved views, summon and return, maximize and restore, group
  movement, undo and selected tiling. These tests temporarily control an
  unlocked desktop. The illustrated tour uses generated sample content.
- Physical trackpad feel, multi-display behavior in this build, every
  receiving application and automatic agent discovery remain unverified.

## Fullscreen return and one plane per display — November 20, 2026

Two causes of windows lost after native fullscreen were found in the code.
When an exit resize arrived during the exit animation, the engine tiled the
window on the Space it was on at that moment. That was often still the
fullscreen Space, which has a float view and no plane, so the window was
never managed again. Hover focus also hit-tested the plane's recorded window
frames while a fullscreen application covered them. Resting the pointer where a
plane window would be focused that window, and macOS left fullscreen to show
it. Exits are now handed to `horizontal_fullscreen_returning`, which tiles the
window only once it is on an ordinary desktop, and on its own plane. Hover does
nothing while the plane under the pointer is hidden. The sweep re-adopts any
former tile found on a plane's desktop with no plane holding it.
`plane_fullscreen_test` covers an exit seen on the fullscreen Space, an exit
onto another desktop, a window minimized meanwhile, and a window that was
already fullscreen at start (placed in view, or at its saved place).

Each display with separate Spaces now has its own plane (`plane_displays.h`,
`plane_displays.m`). `plane_displays_test` covers plane bookkeeping across
display connection, disconnection with desktops merged into a remaining
display, rearrangement, removed desktops, fullscreen at start, spanning
Spaces, and where a carried window lands. `plane_geometry_test` covers drag
edge panning that stops when the pointer crosses onto another display. With
one display the build was installed and checked live: `strip planes` reports
one live plane holding all 11 windows with the saved camera restored, and
Tana2D idled at 0.0-0.1% CPU with no frame stalls. Nothing was tested on two
physical displays (none was connected). WindowServer's handling of windows
hopping desktops mid-drag, and macOS reassigning windows that straddle
displays, are designed for, not observed.

## Native gestures excluded from pinch — October 28, 2026

Screenshot-region dragging exposed an ownership gap: raw two-finger separation
could engage zoom while a mouse button was held outside a managed window.
The touch callback now checks mouse-button state, cancels any pending pinch,
and excludes those contacts until a complete lift. Mouse down/drag events also
invalidate queued raw and system zoom samples. Rendering stops pending pinch
motion and the 100% detent when a native interaction interrupts it.

Scroll decisions survive partial lifts and contact replacement. Angular motion
that dominates separation is classified as rotation and cannot become zoom
later in the same contact sequence. System magnify hints from an earlier pair
cannot start a new pinch.

`plane_pinch_test` covers native drag cancellation before/after engagement,
partial lifts, contact replacement, clockwise/counterclockwise rotation with
separation wobble, and stale hints, alongside the existing natural-pinch cases.
`plane_multitouch_test` exercises the production callback, including button
release without a lift, missed mouse-down delivery, queued-sample invalidation,
and recovery on the next gesture. `make test` passed (including all 21 Python
tests), and the production build and installation succeeded. The installed
binary matches the signed package; runtime status reports `ready:true`,
`backend:true`, and `paused:false`. These are synthetic input tests; physical
screenshot dragging and trackpad feel still require live user verification.

## Scroll never a pinch — October 19, 2026

A two-finger scroll whose fingers set off one before the other, or whose
second fingertip shifts as it lands, read as a pinch and zoomed the plane.
The recogniser now requires the spread to match the travel in the recent
motion as well as overall, and to keep doing so for 60 ms (30 ms for fingers
moving against each other) before it zooms; the zoom accrued meanwhile is
paid out over 60 ms rather than in one step. A magnify reported by the
system's own recogniser while the pair is undecided zooms at once. Unit
tests (`tests/plane_pinch_test.c`, 15 cases) cover a leading finger in a
fast, a slow and a diagonal scroll, a landing shift, two fingers moving the
same way at different speeds (a scroll), the system hint, and that the
opposing, thumb-resting and thumb-drifting pinches still zoom within a few
millimetres. Each live decision is logged with its distances for later
checking. `make test` passes; `make all` builds clean. Feel on the trackpad
is pending the user's own use; the user reported the first pass still too
ready to zoom.

## Natural pinch — October 19, 2026

The pinch is now read from the two fingers' separation in the raw trackpad
contacts rather than from the system's magnify events, which only reported a
pinch when the fingers moved against each other. Unit tests
(`tests/plane_pinch_test.c`) cover the opposing pinch, a thumb-anchored
pinch, both fingers moving the same way at different speeds, a scroll with
drift that must never zoom (and stays locked as a scroll until it lifts), a
third finger, a replaced finger, a stale pair, another device, and the sensor
aspect. `make all` builds clean; a replayed magnify with no fingers down still
drives the zoom, so the existing live pinch checks apply unchanged. Feel on
the trackpad is pending the user's own use.

## Autofocus under load — October 18, 2026

Measured on the installed build at load averages of 270–855. A pointer move
cost 4.7 ms on the event loop on average (max 92 ms); a sample attributed most
of it to the popup guard's full window-list copy (3.5 ms each at that load,
max 21.6 ms), run on every move. An application switch after a hover focus
averaged 96–190 ms (max 755 ms): hover never recorded the window it asked
for, so the switch handler asked the application over Accessibility, a
synchronous wait on a loaded app that stalled frames and further hovers.

Now the popup and menu guards run only when a hover can change focus (or when
zoomed out, where anchoring moves the hovered window's native frame), and at
camera rest only after another window was found. The hit test walks the
displayed stack first and falls back to yabai's lookup only when that walk
finds nothing. Hover records the requested window, so the switch handler
skips the Accessibility query, and moves the focus border at once, as keyboard
navigation does. Pointer moves no longer wait for the last frame's helper
reply. `make all test` passes; live after-figures are pending pointer use on
the new build.

## Pan and pinch smoothness — October 17, 2026

Pinch zoom is now resampled at each frame's vsync, as the three-finger pan
already was: reports integrate onto the latest report, and each frame is drawn
where the fingers are at that frame (log scale, at most 12 ms ahead, bounded
by the measured rate). When reports stop the camera stays where it was last
drawn. A simulation with reports every 11 ± 4 ms at 120 Hz cut the
frame-to-frame zoom step deviation from 63% to 6% of the step. Pinch samples
use the event timestamp; three-finger reports use the trackpad's own clock,
mapped onto this process's clock by the smallest observed delay.

The event loop no longer waits for the last frame's helper reply before
every event. Touch frames, pinch samples and move echoes skip that wait; the
paths that go on to read window geometry (gesture release, four-finger
selection, a move echo at rest) settle explicitly. A reply collected after the
clock slept is still read rather than reported as a lost helper. At most one
move notification per window waits in the queue.

Helper payload 0.5.7 accepts alpha records (`OSAX_ATTRIB_PLANE_ALPHA`) in the
plane transform transaction, using `SLSTransactionSetWindowAlpha`; a running
fade still takes the value, as `do_window_opacity` does. With it, a window
coming on screen during a pan or zoom is revealed in the frame that moves it
there, without suspending screen updates. Older helpers (0.5.5, 0.5.6) remain
compatible and keep the deferred reveal. Fades now follow the clock with a
fixed 120 Hz cadence instead of counting 8 ms sleeps.

After a gesture at 100%, the clock sleeps while only AX placements are in
flight; each placement already wakes it on completion. Placements poll every
2 ms (same total wait), and the focus ring keeps its stretched outline for up
to 0.5 s while windows land. `frame-log` frames now end with camera y and zoom.

Measured and not changed: `SLSGetWindowBounds` costs about 9 µs per window
and a per-message socket connection about 4 µs, so neither the helper's
per-record bounds read nor a persistent connection was worth a protocol
change. The event tap stays on the main thread: its decisions read
`NSApp.keyWindow` and the main run loop's tracking mode.

`make all test` passes, including new tests for alpha records on the wire,
in-frame reveals without update suspension, move echoes that skip the wait
only in motion, and the waiting-only native handoff. The transaction alpha
call was verified against `SLSGetWindowAlpha` on a test window. Physical
trackpad feel and the 0.5.7 helper in Dock are not yet verified on the
installed build.

## Auto-centering, pan glide, and camera paths — October 16, 2026

At 100%, a three-finger pan release now centers a window whose centered view
is within `autoCenterDistance` (default 120) points of where the camera comes
to rest, provided the pan moved toward that view by more than 4 points.
Windows wider than the viewport have no centered view and are skipped; taller
ones are top-aligned, matching click-to-center. The decision uses world
geometry only. It does not read the pointer, change focus, move native frames,
or resize; it calls `hwm_hold_focus` like the old magnet, and the window under
the pointer is focused when the camera rests as before.

A release moving faster than 250 display points per second (measured over the
last 100 ms of samples, ignored if the fingers paused more than 60 ms before
lifting, and decayed by the gap an uneven finger lift leaves before release)
continues with that velocity on the existing critically damped
camera spring, which then decays exponentially and travels `v/omega` (a 45 ms
time constant at the default scroll speed: about 90 points for a 2000 point/s
flick). Auto-centering evaluates the
landing point, so a flick toward a window lands centered. Reduce Motion
disables the glide.

Camera transitions interpolate translation linearly in `1/scale`, which keeps
the screen point common to both ends fixed; pure translation is unchanged.
Transition time is 0.22–0.42 s depending on travel and zoom change, instead of
a fixed 0.36 s.

`make all test` passes. New tests cover the fixed point at nine progress values,
transition duration bounds, centered-view geometry, the auto-center rules
(radius, zoom, escape, touch, already centered), release velocity estimation,
and the runtime release path including glide-into-center and disabled settings.
Physical trackpad feel is not yet verified on the installed build.

## Native presentation override repair — October 14, 2026

Earlier fixture results did not establish native-drag correctness. Terminal and
Firefox accepted base-transform changes while their final compositor transform
and public displayed bounds remained at the native frame. A real CGEvent
native title-bar drag reproduced this even with the manager stopped.

Payload 0.5.2 cleared standard bounds locks. It passed an artificial lock test
but still failed the real native-drag test. It is not a complete repair.
Payload 0.5.3 sets explicit presentation bounds in a WindowServer transaction.
Returning to the native origin and scale clears those bounds and restores the
native base transform, allowing the next native drag or resize to proceed.
Native frame anchors remain unchanged during projection. Provisional transform
placement workarounds were rejected by the never-dragged-window regression.

`make all test live-tools` passes. `live_transform_transaction` verifies the
accepted-base/final-transform discrepancy and twelve corrected projections.
`live_native_projection` verifies scaled presentation before any native drag,
two actual CGEvent title-bar drags, twelve pan/nonuniform zoom targets after each,
and native resets between drags. The local mode passes; the old installed
0.5.2 helper fails the native test. The 0.5.3 app is signed and installed, with
administrator authentication pending for the helper. Foreign-window and full
manager acceptance are pending that replacement.

The border now hides after rejected batches and retries failed creation,
shaping, context acquisition, and ordering. Resize capture now retires a
missing-up predecessor without swallowing the next physical press. Focused
regressions and the full automated suite pass. Live acceptance reads the final
compositor matrix and public bounds, rather than treating a base write as proof.

Atomicity is per helper packet (up to 113 transform records); larger render
batches use multiple packets. This does not establish frame-wide atomicity for
more than 113 simultaneously dirty surfaces. Physical trackpad feel, reboot,
and multi-display behavior are not established by synthetic event tests.

Evidence: `build/terminal-cgevent-before-fix.json`,
`build/presentation-bounds-build-tests.log`, and
`build/presentation-bounds-install.log`.

## Terminal drag and palette crash repair — October 14, 2026

This repair supersedes the installed-build hash and native-drag conclusions in
the earlier audit below. Two crash reports (`tana2d-2026-10-14-191327.ips` and
`tana2d-2026-10-14-191404.ips`) show the same `NSUndefinedKeyException` in
`TanaPalette -filter`. Explicit scored-row extraction replaces recursive array
KVC. The palette open/filter regression passes; the installed palette was also
opened and filtered through its accessibility interface without a crash.

The requested round of 20 concurrent reviewers identified overlapping causes,
which were consolidated before repair:

- Native drag detection no longer waits for the SLS anchor to move. Every sync
  samples the public displayed rectangle, including when the anchor is unchanged.
  The outline uses that exact rectangle. Passive text selection does not capture
  undo, change window layers, snap, or trigger a drop layout.
- A body press is stationary unless AppKit really moved the surface. The
  displayed origin is compared, with 1.5 points of slack, against both the
  renderer's cache and a sample taken at the press, so a half-pixel rounding
  gap or an application-clamped placement no longer reads as a title-bar
  drag that then snapped the window to the pointer. Regression:
  `tests/plane_native_drag_test.m`, body selection with a stale cache.
- Native release retains ownership for the full 150 ms grace period. Missing
  displayed-frame data defers reconciliation instead of restoring stale world
  geometry. Normal title-bar presses in the top-edge band pass through to AppKit.
- Snap candidates must be visible and within a Euclidean screen-distance bound.
  Pointer generations reject competing buttons and expired samples. Pending AX
  resize requests are cancelled before drag ownership; an already issued AX call
  remains uninterruptible.
- Delayed move notifications invalidate transforms. Border style changes redraw
  cached geometry. Failed opacity changes preserve companion visibility. Overview
  and picker ownership no longer overlap. Mission Control entry retires the old
  pointer owner, even if Mission Control consumes its mouse-up.
- A live replay also exposed a zoom interruption defect: stopping an older
  animation after assigning a newer scale could overwrite the new zoom command.
  The old animation is now sampled and stopped before assigning that scale.

The snap bound is explicit: for viewport origin B, zoom s, camera C, and world
point W, define P(W) = round(B + s(W - C)), component by component. A candidate Q
is submitted only when hypot(P(Q).x - P(W).x, P(Q).y - P(W).y) <= 12. Therefore
Tana's accepted snap submission changes the rounded projected origin by at most
12 screen points, including diagonal movement and rounding. Geometry and runtime
regressions cover multiple zoom levels and boundary cases. This is a guarantee
about this acceptance rule, not a guarantee about arbitrary macOS/AppKit moves,
physical input timing, or the absence of all software defects.

Final `make all test` passed, including sanitizer-backed native regressions and
20 Python tests. The signed package and `/Applications/Tana2D.app` executable
both have SHA-256
`7bb00867f8c1235d4f6aead99858f5c81a2cede0c8cbbd7e2591ccb4297e4dc3`;
strict/deep signature verification passed. This exact installed build passed all
20 pointer replay and six snap/release cases described below. The palette was
opened, filtered to `fit`, and closed again without a crash. The released and
panned fixture screenshots were inspected; the outline follows the visible
window. All fixture windows were then closed, the original camera restored,
and all seven user windows retained their exact world geometry. The installed
manager reports `ready:true`, `backend:true`, and `paused:false`.

Logs: `build/terminal-repair-build-test.log`,
`build/terminal-repair-live-pointer.log`, `build/terminal-repair-live-snap.log`.
Reports: `build/pointer-replay-report.json`, `build/snap-release-report.json`,
`build/terminal-repair-installed-state.json`. The new overview gesture regression
was compiled but not exercised through physical desktop input. The controller
replay does not exercise real AppKit title-bar event delivery. A fresh physical
Terminal drag at 100% remains unverified on the repaired build.

## Earlier drag audit and display verification — October 14, 2026

This section supersedes earlier claims that the SLS anchor/matrix alone proves
native title-bar presentation. `CGWindowListCopyWindowInfo` supplies the public
displayed rectangle; native anchors and requested transforms can differ during
AppKit movement. The focus outline follows that displayed rectangle.

The repair separates AppKit title-bar ownership from plane-owned movement,
uses press generations and per-button queue coalescing, recovers native drags
after a disabled event tap, and invalidates transforms after failed helper
batches. Camera, zoom, navigation, and delayed focus actions respect drag/resize
ownership. Owned movement remains exact while held; adjacency snaps on release.

Five rounds used the same ten scoped auditors: snap geometry, native drag,
input queue, selection, renderer, borders, resize, camera/focus, lifecycle, and
verification. The fifth pass reported counts `0,0,0,0,0,0,0,0,1,0`, satisfying
the requested threshold of zero auditors finding more than one defect. The
remaining lifecycle finding concerned clearing the new mouse-owner fields; it
was repaired along with mismatched-button terminal-event handling. This is a
bounded audit result, not a proof that no software defect can exist.

Final source validation: `make all test` passed, including sanitizer-backed
native regressions and 20 Python tests (`build/drag-audit-final-build-test.log`).
The signed package and installed executable match SHA-256
`b4e5f2ed2751133c39516d723049a98c893c2ebef4a820327f9356af47b843ca`;
strict/deep signature verification passed. The final installed build passed all
26 live cases below: 20 pointer replay cases and six snap/release cases
(`build/pointer-replay-report.json`, `build/snap-release-report.json`, and
`build/drag-audit-final-live-{pointer,snap}.log`). Afterward, all fixture windows
were closed, the original camera and zoom were restored, and all seven user
windows retained their exact world geometry. The installed manager reports
`ready:true`, `backend:true`, and `paused:false`.

Live verification scripts:

- `tests/live_pointer_replay.py`: 20 cases across 50%, 70%, 100%, and 200% zoom.
  Normal drag, overview drag, both corner-resize directions, and programmatic
  native-bounds synchronization check public displayed bounds, native sizes,
  actual border bounds, held command guards, and unchanged free release.
- `tests/live_snap_release.py`: six cases across 50%, 100%, and 200% zoom, using
  owned and programmatic-native movement. Held geometry stays unsnapped;
  release yields a 12-world-point adjacent gap. Subsequent camera pan moves the
  displayed window and outline while preserving its world position.
- Both scripts use disposable fixture windows and production controllers. They
  do not post OS input and do not measure physical input-to-photon latency.
  Non-fixture neighbors are checked before treating the replay area as isolated.

The final replay exposed a test-fixture defect: newly allocated synthetic
CGEvents had timestamp zero, so timestamp-based ownership could resolve an older
inactive fixture press and stop automatic native sampling. Fixture events now
receive a monotonic nonzero timestamp; the production sampler remains strict.
The native replay also waits for asynchronous AppKit movement within its existing
500 ms deadline, and always writes an incomplete report after failure.

Full-desktop screenshots `build/snap-released.png` and `build/snap-panned.png`
were inspected: the focused outline matches the window, the adjacent gap is
visible, and the pair moves with the camera. The recorded title-bar automation
attempt produced no event-tap samples and no native movement, including earlier
attempts with the manager paused. Physical AppKit title-bar input therefore
remains unverified; the controller replay must not be presented as proof of it.

## Earlier checks on October 13, 2026

- `make all test` passed: 15 native test executables and 20 Python tests. The build
  retains nine warnings for unused legacy strip functions.
- Gesture tests cover 24 directions at two zoom levels, stable finger identities,
  changed contact order, finger lifts/replacements, stale frames, and independent
  devices. Screen movement follows the sensor's right/up coordinates, with the
  vertical sign converted to screen coordinates. Dock's one-axis progress no
  longer drives the camera. Raw touches stay in memory and are not logged.
- Native tests cover real initial dimensions, independent resize, zoomed edge hit
  testing, magnetic adjacency, position notifications without unnecessary resize,
  repeated absolute transforms against the helper's toggle protocol, and reset.
- Signed packaging, deep/strict signature verification, and installation at
  `/Applications/Tana2D.app` passed. The original Tana executable remains unchanged.
- Native camera controls were rendered and visually inspected; Fit all and 100%
  were also exercised against the running manager.
- Live WindowServer checks passed for signed world positions, camera movement in
  all four quadrants, inverse screen translation, zoom in/out, movement/undo,
  fit-all without rearrangement, repeated fit, and native-transform reset.
- External `borders` surfaces were observed at zero alpha while Tana2D owns the
  desktop. Tana2D draws one focused outline and restores external alpha on quit.

## Earlier repair status and unresolved behavior

A live trace reproduced the native-frame conflict: Firefox’s projected top edge
was -246 points while macOS clamped its native top edge to 38 points, producing
an approximately 284-point discrepancy. The previous renderer moved the native
frame during pan, allowing AppKit and the camera to compete over placement.

Version 0.5.1 replaces those moves with absolute compositor transforms. A helper
packet applies all window and focus-outline transforms in one transaction.
Native frames remain fixed during pan, zoom, and plane dragging; world and
displayed positions are tracked separately. A growing resize may reposition its
native anchor inside the usable screen in the same presentation batch, because
AppKit limits AX size to the space remaining after that anchor. Runtime regressions exercise 80 two-axis pan steps, an injected
native clamp, and 121 drag projections with zero native moves or pan resizes.
The helper validates packet lengths, finite transforms, and capability/version.

Camera commands now animate viewport center and logarithmic zoom together.
Command+Shift+Return animates maximize. Control+Return fits the canvas and accepts
a window click to center that window at 100% without resizing it. Escape cancels
selection. These transitions respect Reduce Motion.

The full build, 15 native test executables and 20 Python tests passed. Signed
packaging, installation, administrator helper update, and activation passed.
Version 0.5.1 is running with `ready:true`, `backend:true`, and no move failures.
The live geometry harness passed all ten checks, including fixed native anchors
during pan, zoom in/out, fit-all, undo, and maximize to the usable screen.

An additional live transaction test uses its own disposable NSWindow to verify
12 absolute projections and unchanged native anchors. This caught an incorrect
private-API return declaration: transform and commit calls do not supply a
CGError result on this Mac. Their submission is now acknowledged without treating
undefined return-register contents as an error; live geometry verifies application.

The previous interactive build reached a 51.093 ms frame and a 60 Hz display
callback. macOS reports a 60 Hz active mode and all enumerated modes report 60 Hz.
Sustained 120 fps and glitch-free physical interaction remain unverified.
Title-bar/Option-drag handoff, magnetic snapping, visual motion, and the new
click-to-center workflow still require physical acceptance of the updated backend. A 75-second passive
recording contained 1,644 samples but no camera or drag input, so it is not counted
as physical acceptance. App-targeted automation did not reach the global event tap.
The production selection handler is covered for empty space, displayed geometry,
topmost-window hits, centering at 100%, and preservation of window dimensions.
A live selection-animation sample captured 17 successive states with intermediate
zoom values and unchanged native anchors and dimensions.

`make live-tools` builds disposable fixture windows and measurement probes.
`build/live_transform_transaction` checks native transaction behavior using its own
disposable window. `python3 tests/live_plane_check.py` checks live native geometry without generating
input. It restores camera/focus and closes only its disposable fixture windows.
The optional generated-input probes do not establish physical trackpad behavior.
Older `live_*` harnesses were inherited from Tana and may assert strip behavior.

No login/reboot, VoiceOver, other-hardware, or other-macOS-version acceptance is
claimed. The MultitouchSupport bridge uses a private macOS interface.

## Project isolation

Repository: `elliott-leow/Tana2D`. Bundle identity, executable, configuration/layout
directory, IPC sockets, privileged helper, and scripting addition paths are
separate from Tana. The shared manager lock prevents simultaneous management.
Tana/HorizontalWM state is not imported. Layout version 3 ignores invalid size
caches from version 2 and recovers actual native dimensions.

## Input update on October 14, 2026

Control+Up now invokes the same selection mode as Control+Return. Four-finger
vertical swipes invoke it once per contact session; tests cover both directions,
contact reordering/replacement, stale frames, multiple devices, horizontal motion,
and finger-lift suppression. Three-finger pan release eases the camera toward the
window under the pointer, preserves zoom, and does not activate or resize it.
Empty canvas remains in place. `settings.magneticCentering` controls that behavior.

Hover focus and focus-after-scroll are off in the local configuration. Synthetic
focus-event records now use per-call buffers instead of a shared mutable buffer
across the event loop and focus queue. This removes a code-level race; it does not
establish that the user's reported phantom-key behavior was reproduced.
Command+Return opens Terminal and Command+Shift+W opens Firefox explicitly.

This update passed `make all test` (15 native executables and 20 Python tests),
signed packaging, installation, and startup. Live checks confirmed the selection
alias enters selection mode without changing world geometry, hover focus is off,
there are no shortcut conflicts or helper move failures, and the launcher actions
activate Terminal and Firefox. Physical four-finger recognition and magnetic feel
remain unverified; app-targeted automation bypasses the global input tap.


## Resize and overview follow-up on October 14, 2026

The magnetic camera adjustment now applies only within 120 display points of the
center, never exceeds 12 display points per pan release, and never opposes a pan
away from the center. Tests cover the cap and escape behavior at five zoom levels.
Four-finger up opens the chooser; down centers the active window at 100 percent.
Overview presses now wait until release to select. A movement of five display
points starts a regular plane drag, preserving world dimensions and staying in
the overview after release. Production controller tests cover click, movement
threshold, drag, zoom conversion, and unchanged native dimensions.

Live testing reproduced an app resize that changed native width while the stored
world width stayed stale. AX resize notifications can precede the WindowServer
bounds update. The renderer now samples for 150 ms after a notification, preserves
the cached projection scale while invalidating the transform, and adopts the
accepted native size without an AX resize echo. The existing idle reconciliation
also compares dimensions, covering missing or early notifications. Native edge
resize keeps the opposite edge fixed using native dimensions in world units.
The border measures the current native surface instead of an asynchronous target
size. `strip presentation-status <id>` reports the relevant geometry and pending
state without window titles or input contents.

`make all test` passes (15 native test executables and 20 Python tests). The live
geometry harness now includes four app-originated grow/shrink resizes at 100% and
50% zoom, with world/native dimensions, absolute projection, and border bounds
checked together. All 11 live checks passed; the result is recorded in
`build/plane-check.json`.

Command+Return now runs `open -na Ghostty` in both the default and local
configuration. Two live action invocations each created exactly one new Ghostty
window; only those empty test terminals were closed. The existing Firefox binding
is retained. The local pointer-focus preference is restored; content hover is a
separate app interaction and still requires a physical check after resizing.
Physical four-finger recognition, overview dragging, and magnetic feel remain
unverified by app-targeted automation, which does not enter the global event tap.


## Edge controller follow-up on October 14, 2026

The user reported that content hover still failed after a native edge resize and
that the dragged edge drifted from the pointer. The earlier geometry checks did
not establish physical correctness of that interaction.

Plain edge drags now have one owner from press through release. Tana2D consumes
the entire sequence and requests native size from pointer travel divided by zoom;
it does not also start AppKit's independent native resize loop. The opposite edge
uses the application's accepted size. Requests are coalesced on the existing AX
worker. Release waits for outstanding work; pause/removal cancel management while
still consuming the matching mouse-up. Interior clicks and modified clicks retain
their previous paths. The border explicitly disables mouse events after every
shape change, in addition to its existing ignore-events tag. The private API
returned success on a disposable window on this Mac; physical hover remains a
separate acceptance check. API declaration reference:
https://github.com/NUIKit/CGSInternal/blob/master/CGSWindow.h

`make all test` passed again: 15 native test executables and 20 Python tests.
Production controller tests cover all four edges and all four corners at 25%,
50%, 100%, and 150%; opposite-edge invariance; pointer alignment within raster and
size rounding; minimum dimensions; one undo snapshot; busy-worker release;
interior/modifier exclusions; and pause with a captured press. Logs are in
`build/edge-resize-verified.log`.

Signed packaging and installation succeeded. The temporary border-disable setting
was restored. On restart, macOS reported `sessionUnlocked:false`; Tana2D waits at
its normal startup gate. This prevented a new live harness run and physical hover
or pointer acceptance. The 11 live checks above apply to the preceding build.


## Drag responsiveness follow-up on October 14, 2026

The user reported lag in both title-bar and overview dragging. Both use the same
plane placement function. With a snap target held, that function interpolated the
entire window position, including movement parallel to the snapped edge. It now
animates only a bounded attraction toward the snap; the free axis follows the
current pointer, exact edge crossings cannot overshoot, and leaving the snap
range releases immediately.

The resize feedback change above had also introduced a synchronous WindowServer
bounds read for every tile on every feedback frame. Feedback now uses accepted
native dimensions during translation and measures only pending resizes. Unchanged
visibility no longer opens a compositor batch, external-border discovery waits
until movement stops, and overview dragging keeps the existing screen-bounds
cache valid just like ordinary dragging.

`make all test` passed (15 native executables and 20 Python tests). New production
runtime checks cover movement and reversal along a held edge, immediate escape,
120 stationary frames with zero native bounds queries or compositor batches, and
fresh feedback measurement during a pending resize. Signed installation passed.
The installed build passed all 11 live geometry checks, including four native
resizes and border alignment at full and half zoom (`build/drag-fix-live.log`).

Before the change, the user trial accumulated 322 drag ticks and 311 drag events;
the largest drag tick was 12.949 ms. The broader sample also included a 47.736 ms
frame. These are timing observations, not a controlled speed comparison. The
15-second stack sample missed the user's later drag. The post-install passive
sample contained no drag input, and the live harness validates geometry rather
than physical drag feel; no measured end-to-end latency improvement is claimed.


## Direct movement rewrite on October 14, 2026

The user rejected the preceding drag fix: both lag and snapping remained. That
fix reduced feedback work but left the movement path waiting for a display tick,
wrapped every move in global WindowServer update suppression, and retained edge
attraction. These are separate from the cached-geometry issue.

A disposable-window transport probe compared the same absolute helper transaction
with and without `SLSDisableUpdate` / `SLSReenableUpdate`. Two alternating runs of
180 updates per path measured suppression-path p95 of 5.253 / 4.722 ms and maxima
of 10.611 / 11.863 ms. Atomic transactions alone had p95 of 0.191 / 0.188 ms and
maxima of 0.256 / 0.259 ms. All returned transforms matched the requested position.
This establishes the cost of the unnecessary suppression path on this Mac; it is
not a measurement of physical input-to-photon latency. Reproduce with
`make live-tools && build/live_drag_transaction`. The probe uses only an unordered
disposable window and does not synthesize input.

Both normal and overview drag handlers now submit the latest pointer position
immediately through the same direct placement function. Overview drag events are
coalesced as normal drag events already were. The window and an existing border
are submitted in one atomic helper packet without global update suppression.
All drag magnet/spring logic is removed, and release preserves the pointer-derived
position without a settle animation. Display ticks still support edge camera
panning, but apply camera movement before calculating the held window's position.
An unchanged border does not trigger a second presentation. Helper errors remain
observable and invalidate cached presentation for retry.

The profile now reports `drag_presentations`, `drag_present_avg_ms`, and
`drag_present_max_ms` separately because direct presentations run outside the
frame tick. `make all test` passed (15 native executables and 20 Python tests).
Production tests cover 120 crossings/reversals through former snap zones at four
zooms, exact coordinates before a display tick, one atomic packet per update,
zero global suppression/native moves/AX resizes, immediate overview movement,
and unchanged coordinates on release. The installed build passed all 11 live
geometry checks again (`build/direct-drag-live.log`). The post-install 60-second passive
capture contained no drag input (`build/direct-drag-user-profile.json`), so the
new physical input path and perceived smoothness remain unconfirmed.


## Frozen cursor input corrected on October 14, 2026

The preceding direct-transaction fix did not fix physical dragging. A physical
Ghostty drag was recorded at the event tap. Its global event position advanced
from (684.4805, 62.0156) to (1008.8203, 183.6875), while
`SLSGetCurrentCursorLocation` stopped at (699.2344, 70.6914). The maximum disagreement
was 329.563 display points. Consumed drag events left the cursor query stale;
both movement and owned edge resizing were repeatedly reading that stale value.
Mouse-up formerly recomputed movement using the fresh event coordinate, causing
the apparent catch-up jump. An intermediate change that only preserved the
release position did not restore movement, and the user rejected it.

The event tap now publishes each event's global location before coalescing. Normal
dragging, overview dragging, camera-edge tracking, drag-start detection, and owned
edge resizing read this snapshot. Release commits the last displayed position,
and a release fence prevents delayed drag work from moving it afterwards. Resize
origins use the same pixel rounding during the drag and after release; the live
replay caught a half-pixel difference before this was corrected.

Below 70% zoom, a left click on a managed window is consumed through release and
centers that window at 100%. At 70% and above, normal clicks remain available.
The tap classifies a drag before coalescing, so a delayed drag or a drag returning
to its origin cannot become a center command. Drags preserve zoom. Native manager
panels and unmanaged windows remain outside this automatic selection capture.

The captured coordinates are retained as the content-free fixture
`tests/fixtures/drag_cursor_stall.json`. Production-controller regression tests
replay the frozen-cursor case at 25%, 59.474%, 70%, 100%, and 200% zoom. They check
movement before a display tick, immunity to the stale cursor on later ticks,
release stability, resizing from current event coordinates, and delayed drag/click
classification. Restoring the old cursor query independently to the drag and resize
paths makes these regressions fail (`build/cursor-stall-regression-proof.txt` and
`build/resize-cursor-stall-regression-proof.txt`). The full automated suite passed:
15 native executables, including AddressSanitizer/UndefinedBehaviorSanitizer checks,
and 20 Python tests (`build/pointer-final-tests.log`).

`tests/live_pointer_replay.py` uses the fixture-only `strip fixture-pointer`
diagnostic to replay the event locations through the installed production
controllers and check actual WindowServer geometry. This diagnostic rejects
non-fixture apps and never posts events to the system input stream. It exercises
the controller-to-compositor path, not hardware input-to-photon latency. The
opt-in `strip input-trace-start` / `strip input-trace` diagnostic records only
mouse event coordinates/deltas in an in-memory ring and is disabled by default.

The installed build passed all 16 live replay cases: normal drag, overview drag,
bottom-right resize, and top-left resize at 50%, 70%, 100%, and 200% zoom. Each
case checks 27 motion samples, native sizes, compositor positions, fixed resize
edges, and unchanged geometry at three points after release. World-coordinate
checks allow the documented displayed-origin pixel quantization; release checks
allow only 0.01 point. The fixture's asynchronous native resize must settle within
0.5 seconds for each request. No new movement failures occurred during the run.
Evidence: `build/pointer-replay-report.json`, `build/pointer-replay-live.log`.
The package signature and installed/package binary identity checks passed. The
user was away for these final automated checks; physical feel is not claimed as
user-confirmed, and the code does not establish a universal latency bound.

### Native drag ownership follow-up

The user subsequently reported border-only movement and a Firefox window that
would not move. The preceding fixture replay was insufficient to establish
native title-bar behavior. The native path now forwards the application's entire
drag stream and stops issuing competing window transforms while AppKit owns the
move. Tana follows the actual compositor origin with its model and outline.
Native bounds alone are insufficient: at 70% zoom a fixture's native origin was
(600, 450) while its displayed origin was (572, 361). Saving the native origin
would corrupt the next redraw. The native path now reads the compositor transform.

The production regression covers an independent native anchor at four zooms,
zero competing transforms during a native move, stable release, and a subsequent
forced redraw. Restoring the native-anchor assumption makes it fail
(`build/native-origin-regression-proof.txt`). The full automated suite passed
again (`build/native-owner-final-tests.log`). The installed native AppKit movement
replay passed at 50%, 70%, 100%, and 200% (`build/native-move-live.log`): the
fixture moves its own NSWindow and the production controller observes it; this
does not synthesize a physical drag or establish hardware latency.

At that earlier checkpoint, a broader replay exposed intermittent
camera/geometry differences that were still under investigation. Firefox responded to keyboard focus, but automated title-bar
dragging did not move either Firefox or the disposable fixture, including with
Tana paused. Native input behavior remained unverified; Tana was
paused temporarily to isolate the user's Firefox movement report.


### Presentation bounds and native drag repair (2026-10-14, version 0.5.3)

The preceding native-drag checkpoint is superseded by this repair. A successful
base-transform write did not necessarily change the displayed window after an
AppKit move. The helper now sets explicit presentation bounds in a WindowServer
transaction. Verification compares public displayed bounds with the final
compositor transform, rather than treating the requested base matrix as proof.
Reset clears the presentation bounds before returning a window to native control.

AppKit retains the complete native input stream. If its anchor starts moving
while the displayed surface remains locked, the manager projects the surface and
border from the captured drag coordinates. With no valid captured sample,
including event-tap recovery, native anchor deltas advance the last accepted
position. Body selections with stationary native anchors do not become drags.
The accepted window position, rather than a previous interaction's drag cache,
determines whether another projection is required.

Five challenge reviews covered foreign-window authority, border failures,
replacement presses after a missing mouse-up, packet atomicity, and reset
acknowledgements. Fixes ensure failed border creation/shape/order/transform work
retries, hide a rejected outline, preserve replacement resize capture, and retain
transform ownership until a reset is acknowledged. A live helper test passed with
ordered-out and minimized peers and rejected a stale ID without changing the
other target. Atomicity applies to each packet (at most 113 records), not an
arbitrarily large frame split into multiple packets.

The full `make all test` suite passed after the recovery fix
(`build/presentation-recovery-tests.log`). Live test results below distinguish
controller replay, generated global input, and physical-device acceptance.


Final automated coverage comprises 27 native test executables (including the
production-controller sanitizer regressions) and 20 Python tests. The installed
build passed 16 pointer-replay cases with 27 motion samples each, four
programmatic native-movement cases, and six release-snap cases. Each checks
post-release stability and relevant world, camera, displayed-surface, and border
geometry. Evidence: `build/current-pointer-replay.log`,
`build/current-native-replay.log`, and `build/current-snap-release.log`.
The programmatic fixture mode has no pointer owner: it drives native anchor
observation directly rather than injecting a stationary pointer that competes
with the AppKit move.

With the user's explicit CGEvent authorization, Terminal and Firefox passed
actual global-input native-titlebar drags, release, subsequent pan, zoom, and
public-bounds/final-matrix/border agreement. Terminal also passed a vertical-only
drag with its full-height window. The test records the global input stream and
requires native controller ownership during the move. The repeatable opt-in
entry point is `tests/live_native_app_check.py`; callers supply the target IDs
and known draggable titlebar offsets. Evidence:
`build/native-app-horizontal-check.json` and `build/native-app-check.json`.

These checks establish the measured geometry and generated-input behavior on
this Mac. They do not establish physical trackpad feel, hardware input-to-photon
latency, reboot/login persistence, multi-display behavior, or pixel-level border
appearance. The final build remains installed and enabled.


The final installed-app acceptance run passed all 14 checks with zero additional
movement failures (`build/plane-check.json`, `build/current-plane-check.log`).
Coverage includes signed placement, unbounded camera travel, final transforms,
Option and unmodified overview drags, pinch, fit-all, maximize, and four
AppKit-originated resizes with border checks. Raw contacts now own three-finger
panning; the legacy Dock companion stream is checked for suppression, not used
as a substitute for physical contact input. A prior run passed the geometry
checks but recorded one recovered backend failure; the final run after restart
passed with per-stage failure counters unchanged. No universal latency or
failure-free-under-all-loads claim follows from these measurements.

A software-update authentication dialog obscured the original centered test
coordinates. It was left untouched; the generated-pointer fixture now uses a
clear upper-left area. Final package signature verification and installed/package
binary comparison passed. Test windows were closed and camera/focus restored.


### Adjacent-window docking feedback (2026-10-14, version 0.5.4)

The old collision rule rejected every landing rectangle that overlapped another
window, including existing stacks where docking would reduce the overlap. A
real global-input fixture drag reproduced the missed snap on 0.5.3; the same
scene docks on 0.5.4. The before/after pure-geometry probe also fails/passes
respectively. Windows already stacked with the chosen neighbor do not veto docking from
either approach direction. Separate obstacles still reject new or deeper
overlaps while allowing existing overlaps to shrink. A blocked perpendicular alignment can fall back to a clear
side-to-side landing. No unrelated window is repositioned or resized.

The normal window gap is preserved, and the final movement remains bounded to
12 screen points at every zoom. An engaged neighboring edge retains priority
while it remains eligible; leaving the range releases it. Held windows retain
pointer tracking. The landing outline and bright seam show the exact target
before release, and the release commits that proposal. Engagement requests one
alignment haptic; a successful drop requests a level-change confirmation. Motion
within one target does not repeatedly trigger feedback, and the existing haptics
preference remains respected.

`src/plane_preview.m` owns one reusable, mouse-inert WindowServer surface. It
redraws only for size or docking-edge changes. Translation uses the cached
surface, stationary frames perform no geometry work, alpha writes stop after
fading, and the snap proposal is submitted without a spatial spring or waiting
for the next display tick. Production-renderer tests cover 240 translated frames
without raster/shape changes, 120 stationary frames without movement, click-through
flags, failure retry, and release fading. The four docking-edge raster variants
were rendered and inspected (`build/snap-preview-edges.png`); the interior's
9-percent alpha is asserted. A live hit test through the displayed preview
returned the managed fixture window, not the overlay. CUA's per-app screenshot
excludes separate overlay surfaces, so it was not used as pixel proof of the
composited desktop preview.

Verification completed on the installed build:

- `make all test`: 28 native executables and 20 Python tests passed.
- `tests/live_snap_feedback.py`: all four edges at 50%, 100%, and 200% zoom,
  existing-overlap recovery, and a 120-sample sliding test passed. The actual
  preview bounds match the proposed landing rectangle, engagement occurs once
  per target, release commits once, and the slide adds zero raster redraws or
  haptic engagements. No movement failures were added.
- `tests/live_native_snap_feedback.py`: real global CGEvent title-bar drags
  passed on all four sides, with a presented preview while held, native input
  ownership, and the expected final gap and feedback counters.
- The native overlapping-stack reproduction also passed after installation.

Evidence: `build/snap-feedback-tests.log`, `build/snap-feedback-live.json`,
`build/native-snap-feedback-live.json`, and
`build/native-snap-overlap-before.json` / `build/native-snap-overlap-after.json`.
The 120-sample slide took 1.044 seconds including subprocess/diagnostic overhead;
helper presentation averaged 0.121 ms (0.200 ms maximum), with zero AX resizes.
The maximum measured rendering tick in that run was 8.137 ms. These are measured
software intervals, not input-to-photon measurements or a universal FPS bound.
This session's display link reports 60 Hz. Haptic requests and their gating are
verified; the tactile sensation itself is not instrumented.


A follow-up checked the outside approach explicitly, so docking never requires
overshooting the target's edge. All 14 controller checks and all four actual
native drags passed with `--outside`; the native run also used `--stacked`.
Evidence: `build/snap-feedback-outside-live.json` and
`build/native-snap-feedback-stacked-outside-live.json`.

A second timing run recorded a 23.445 ms rendering tick. Periodic whole-desktop
border discovery was still running inside the held-drag render path; it now
waits until release. Cached companion updates continue normally. A regression
checks 240 held frames with zero desktop enumerations and a refresh after release.
In the final 120-sample repeat, presentation averaged 0.084 ms (0.209 ms maximum),
the renderer's maximum was 1.589 ms, and the complete measured rendering tick
peaked at 1.682 ms. There were zero extra preview rasterizations, haptic
engagements, AX resizes, or movement failures in the slide. The display link still
reports 60 Hz; these software timings do not establish a physical 120 FPS output.
Final package signature and installed/package identity checks passed.


### Zoomed-out hover border (0.5.5)

Reproduced the reported stale border in plane selection: WindowServer hit the
hovered fixture correctly, but `horizontal_hover_allowed` rejected all hover
while `hwm_plane_selecting` was true. Ordinary reduced zoom already allowed hover.
Plane selection now permits the existing focus-without-raise path, which updates
the border without changing the camera or ending click-to-select mode. The
separate native overview retains its own hover handling. Border raster caching
and configured appearance are unchanged.

`make all test` passed, including 20 Python checks. On the installed signed build,
`tests/live_border_hover.py` passed 24 actual CGEvent hover transitions across
three disposable windows at 10%, 25%, 50%, and 100%, in ordinary and selection
modes. Ordinary-mode zoom used generated pinch events. Each check verified focus,
selection-state preservation, unchanged camera, and alignment between the public
window rectangle and the independently measured border surface. Evidence:
`build/border-hover-live.json` and `build/border-hover-final-live.log`.
Installed/package binary identity and code-signature validation passed. These are
injected-input and WindowServer checks, not physical trackpad or screenshot QA.

### Multi-neighbor docking and render cost (0.5.6)

Docking now evaluates simultaneous compatible horizontal and vertical edges,
including a same-size window between two peers and beside a third. It preserves
the 12-screen-point radial limit, the held pointer position, the existing primary
preview seam and haptics, and the window's dimensions. Contacts require overlapping
perpendicular spans at the final landing; large world coordinates cannot inflate
the contact tolerance into a visible gap.
An exact-coordinate cache avoids scoring the same landing repeatedly when
peers are stacked. Its fixed capacity falls back to normal evaluation when full.
The 256-stacked-peer benchmark improved from 314.34 ms to 6.30 ms for ten
proposals; this is a geometry microbenchmark, not a whole-manager speedup.

Rendering changes preserve the existing drawing parameters and target geometry:

- A single helper transform packet uses its existing atomic transaction without
  a redundant global display freeze. Ordinary commands, intermediate flushes,
  capacity splits, visibility changes, and direct surface mutations retain the
  display barrier. The compiled production sender test covers these boundaries
  and a failed overflow send.
- Desktop border enumeration runs on one background worker with immutable
  id/PID publication. The render thread consumes a new result on its next frame
  and validates live ownership before changing a surface.
- Tab member collection uses one traversal; the emitted order, titles, geometry,
  and active state match the former repeated-scan output.
- Border clear and gradient rendering use one transparency-layer composite.
  The production border test compares complete bitmap pixels with the former
  direct renderer across 20 sizes and translucent gradient colors.

`make all test` passes, including 21 Python tests and the new compiled discovery,
feedback, and batching checks. `tests/live_multi_snap.py` passed four actual
CGEvent Option-drag cases: two and three contacts at 100% and 50%. Each verified
the exact landing, unchanged size, visible preview, commit counter, and public
border alignment. These tests do not establish physical haptic feel.
The final duplicate-candidate optimization subsequently passed the full suite
and geometry/runtime checks. Its installed live rerun is pending: the macOS
session became locked, and Tana's startup gate reports `sessionUnlocked:false`.
The final installed/package executable hashes match and the app signature
verifies. This is an installed build, not a verified running session after that
last replacement.

Three trials per stage used twelve disposable windows, the camera/zoom sequence
in `tests/live_performance.py`, and the built-in frame log. Aggregate event-loop
frame timings in ms:

| Stage | Before mean | After mean | Before p95 | After p95 | Before maximum | After maximum |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Pan | 5.13 | 4.85 | 8.859 | 9.662 | 24.218 | 26.020 |
| Zoom | 20.25 | 17.32 | 33.065 | 30.813 | 543.163 | 527.582 |
| Focus | 4.80 | 4.62 | 17.340 | 16.553 | 21.680 | 21.670 |

This is a modest measured improvement, not a guarantee of all-frame smoothness.
A prior candidate run had no half-second stall, but the repeat caught one in
border presentation; it remains open. Two helper failures occurred during
fixture setup, before measured stages; the failure counter stayed unchanged
through all nine measured trials and cleanup. Reports are in
`build/perf-before-valid.json`, `build/perf-final.json`, their sample traces, and
`build/multi-snap-live.json`. User window worlds, camera, and focus were restored.
Screenshot inspection failed with ScreenCaptureKit error -3811, so no screenshot
or physical trackpad verification is claimed.

The reported app-content hover mismatch is **not fixed** in this release.
`tests/live_input_projection.m` reproduces the distinction on its own NSPanel:
delivered event-local coordinates follow the transformed surface, while native
cursor polling and screen-to-window conversion use the native frame. Moving
that frame can align the polled point, but asynchronous frame updates introduce
lag, and synchronous AppKit updates clamp negative vertical origins. A prototype
that appeared correct at several positive origins failed the small-scale and
offscreen cases. None of those cursor/frame workarounds is shipped. A reliable
solution still needs presentation and application input coordinates to agree;
the passing border-focus tests above do not prove application-content hover.

### Startup after a long locked session (0.5.7)

The app remained alive overnight in setup, with no manager socket. A process
sample showed `NSApplication run` and `TanaSetup refresh:`; unified logs showed
that setup timer still running. On unlock, every setup requirement was ready,
but the window still required a manual Start click. The cause was the configured
startup path's 120-second unlock deadline, followed by a setup UI that never
automatically accepted the now-ready state.

Configured startup now waits responsively until unlock without a deadline,
then rechecks the existing requirements. Waiting polls only session state;
per-iteration autorelease pools avoid accumulating objects during a long wait.
Explicit setup/preview and missing-permission handling remain unchanged. Unified
logs now identify waiting, unlock, ready startup, and setup fallback.

The setup regression simulates 1,200 half-second polls (ten minutes locked) and
checks immediate passage when already unlocked. The production build, setup
test, eight packaging tests, and signature verification passed. The installed
0.5.7 started directly with `ready:true`, `backend:true`, `paused:false`, preserving
the current camera and window worlds. A physical lock/unlock cycle was not forced
while the user was working.

### Held multi-edge magnets (0.5.8)

Dragging now applies the compatible snap target to the held window before the
surface and border transaction. The unsnapped pointer proposal remains separate
from the presented world position, so leaving the 12-screen-point radius releases
the magnet without accumulating an offset. Native title-bar drags enter this
projection path only after observed window movement; body selections still do
not move or snap a window. Release retains the engaged target and does not score
a second snap from an already magnetized origin.

`make all test` passed, including sanitized held two/three-neighbor contact tests at
0.5x, 1x, and 2x, escape/re-entry, native settle interruption, unavailable native
presentation samples, and the cursor-stall replay with unrelated neighbors moved
out of range. Twenty-one Python checks also passed.

Installed 0.5.8 passed all four focused live two/three-neighbor cases at 0.5x
and 1x (`build/held-snap-live.log`). The broader real-CGEvent matrix passed
28 of 32 cases (`build/multi-snap-matrix.json`). Passing cases include all tested
1x/0.5x native and Option corner approaches, three-peer fits, the staggered
reported arrangement, a partly offscreen surface, fast release, and blocked or
fully offscreen negative cases. It checks the actual held target, final landing,
unchanged size, measured neighbor gaps, independently queried border/preview
bounds, and engagement/commit counters. Synthetic event timestamps are explicitly
nonzero; standard holds dwell 180 ms so the observation loop can see the final
pressed state. The two fast-release cases separately omit that dwell.

The four failures are ordinary native title-bar corner drags at 2x: WindowServer
hit testing identifies the intended fixture and input traces contain the drag
stream, but AppKit does not advance its window. No magnet engages. This remains
an interaction failure, not a passing snap test. The baseline also exhibited
this limitation. The report confirms fixture removal, restored camera/focus,
and unchanged real-window worlds after the matrix.

Application-content hover remains unresolved. The tracked own-panel diagnostic
receives all six events and shows correct delivered local coordinates but wrong
independent cursor queries after translation/scaling. Moving native anchors can
align those queries at selected points; synchronous AX moves clamp negative
vertical origins and asynchronous moves leave a cache delay. An unshipped unit-
scale-only anchor experiment was removed rather than presenting it as a general
solution. A further targeted SkyLight/SDK review found cursor warp/association
and direct-to-process event APIs, but no usable independent cursor-presentation
translation. No cursor warp bridge, app injection, app setting change, or
native-frame workaround is included in 0.5.8. These findings do not establish
that no other OS mechanism exists, and this release does not satisfy the full
requested hover behavior across zoom levels.

The final signed app was reinstalled and reported `ready:true`, `backend:true`,
`paused:false`. Installed and packaged executable SHA-256 both equal
`d26eaf1264f3f2b15a94f3f9812f62a056817d6b508320579f77cadb3a032dc8`.
The repeated matrix on that exact executable again passed 28/32 with the same
four 2x native failures; cleanup restored camera/focus and changed no user-window
world geometry. `build/held-snap-release-tests.log` records the final passing
build/test suite; `build/held-snap-release-matrix.log` records the live failures.
The matrix CLI now exits nonzero on failed cases or failed restoration.

### Native menus and transient focus (0.5.9)

Delayed camera-follow focus now records whether its request was automatic or
explicit. A native menu opening or direct pointer press cancels automatic focus
that was queued before the menu appeared. The flush, gesture-completion, and
follow-target paths also check menu/popup suppression before changing focus.
Keyboard navigation and explicit window selection retain their intent.

The front application's visible custom popups hold focus without an arbitrary
800-point size cutoff. Empty and fully transparent surfaces do not suppress
focus. A negative result is rechecked on the next possible focus change; a
positive result is reused for at most 75 ms. `strip focus-status` exposes the
menu, popup, pointer-hold, and pending-hover state for targeted diagnosis.

`make all test` passed, including the compiled production menu/popup guards and
automatic-versus-explicit queue regressions. The installed 0.5.9 live fixture
passed native root-menu/submenu holding during scroll and a WindowServer-verified
crossing onto another application's fixture. Hover resumed after dismissal.
The separate 1000-by-850 custom popup held focus after the ordinary pointer hold
was explicitly cleared, allowed direct focus to another fixture, and released
hover focus after closing. Its alpha-zero negative case also passed.

The live harness gives generated pointer events the same global cursor position,
clears the existing pointer hold through a real crossing, and remeasures targets
after camera changes. Cleanup disables autofocus while removing its own surfaces
and restores the exact configuration bytes, autofocus mode, user-window worlds,
focus, camera, and cursor. `build/menu-focus-final-pass.json` records the passing
result with all restoration checks true. The strictly verified installed
executable SHA-256 was
`9501864595c1ce86c9d8659359bbc803a5338f36c3a8ceb926ae00e6677766c3`.

This verifies menu focus protection. The application-content hover coordinate
bridge remains unshipped pending helper installation and live application
checks; the remaining 2x native-titlebar cases are not declared
fixed here.


### Camera maximum zoom (0.5.10)

The user-facing camera is now capped at 100%. Pinch gestures and named camera
actions clamp at actual size, IPC rejects zoom values above 1, and old saved
state or undo snapshots cannot restore a larger scale. Existing zoom-out and
automatic-fit ranges remain available. Fitting a small focused window keeps
it at actual size and centers it.

The full build/test suite passed, followed by sanitizer-backed geometry and
production undo tests after the final clamp adjustment. The signed installed
0.5.10 reported ready, backend available, and unpaused. Live commands for
1.001, 2, and 4 were rejected without moving the camera.
`tests/live_zoom_cap.py` passed four generated-input checks: a large positive
pinch stopped at 100%, further positive pinches kept the camera fixed, a
negative pinch zoomed out, and focused-window fit stayed at 100% with correct
centering. `build/zoom-cap-live.json` records the samples and restored user
geometry/camera.

The prior four 2x native-titlebar cases are outside the supported zoom range
after this explicit user-requested cap. They are replaced with 25% cases in
the current matrix; this does not claim their former behavior was repaired.

The updated installed-app snap matrix passed all 32 supported cases, including
held and released two-/three-neighbor contacts, native/Option drags, all four
25% native corners, fast release, blocked landing, partial-screen placement,
and offscreen-peer rejection. Each case checked unchanged dimensions and
independent presentation bounds; cleanup removed fixtures, restored focus and
camera, and changed no user-window world geometry. The report is
`build/multi-snap-matrix.json` (version 0.5.10).

### Content hover prototype and input-shape lease (unshipped)

The Firefox control explicitly aligned displayed and native frames and passed
8/8 checks. A translated scale-1 frame is not an untransformed control: its
unbridged DOM coordinates differed by exactly the displayed/native origin
offset. The prototype's per-process event mapping and tracking-event handling
then passed 32/32 Firefox cases at 100%, 75%, 50%, and 25%. Each case required a
fresh DOM mousemove, the correct target and CSS `:hover`, and client coordinates
within two native pixels. Allowing for the system's integer pointer-warp
rounding resolved five false tracking exits. The report is
`build/input-browser-quantized-hover-pass.json`.

An independent native fixture passed all 18 crossings between a 50% window and
a translated 100% window, including event coordinates, independently polled
pointer coordinates, tracking state, and the software cursor's actual displayed
position. Its arrow/I-beam bitmap, dimensions, and hotspot matched the captured
native system cursors exactly. Outside-window exit and re-entry also passed.
This required an input-shape override so AppKit's native-pointer window lookup
could find the transformed window. The report is
`build/input_virtual_cursor_owned_shape_pass.json`; this is an owned-window
prototype, not installed application behavior.

Helper 0.5.4 adds a capability-gated, acknowledged input-shape lease. The actual
socket peer owns the lease; expiry after 500ms or peer exit restores the saved
type-9 shape, including the WindowServer default. A separate 50ms cleanup
worker performs recovery. Newer application-owned shapes and replacement
window owners are preserved. Production-path sanitizer tests cover malformed
packets, framing, ownership, switching, allocation/commit/read failures,
restoration retries, expiry, death, and default/custom restoration. The batch
sender test checks framing, failed acknowledgements, and publication barriers.
The full `make all` and `make test` checks passed.

`make test-live-input-shape-service` exercises the same service against a hidden
owned WindowServer window and passed eight checks without moving the pointer,
camera, focus, or user windows. It does not verify the Dock payload's access to
foreign application windows. The protected helper was subsequently upgraded to
0.5.4 with capability `0x180`. Its actual foreign-window mutation test failed
all four cases; matching an already-existing shape succeeded, which verified
transport and reads but did not prove mutation.

The source now connects `HWMContentHover` to the manager's existing HID tap,
publishes geometry only after the presentation batch is released, and gives
the event loop the displayed pointer for focus/display decisions. Per-process
taps repair the native global and window-local hover coordinates. The cursor
panel paints the system bitmap at its native size and hotspot. Buttons,
dragging, scrolling, keyboard input, pause, overview, lifecycle cancellation,
and shutdown release the hover path. A separate ACK connection avoids touching
the render thread's mutable batch state. Capability checks keep the path off
without the matching helper. `strip content-hover-status` exposes its state.

`tests/content_hover_test.m` exercises this production event owner with native
UI/warp operations stubbed: fractional motion (including zero integer deltas),
physical display clipping and multiple displays, original-target admission,
stale queued moves, interruption barriers, failed ACK cleanup, and native entry
before HID delivery. The sanitizer-backed target is `make test-content-hover`.

The integrated component also ran against real owned windows through a private
Unix socket and the production input-shape service. The service authenticated
the child peer and restricted targets to those fixture windows. There were
18/18 passing positions at 50%/translated 100%, and 18/18 at 25%/75%, including
fresh event and independently polled coordinates, tracking state, independently
observed cursor-window placement, exact arrow/I-beam artwork, size, and hotspot.
Exit and re-entry (including the correct I-beam) passed for both runs. The
reports are `build/content-hover-owned-50-100-pass-report.json` and
`build/content-hover-owned-25-75-pass-report.json`; detailed rows are in the matching
driver logs. Both reports confirm unchanged user-window world geometry and
restored camera/focus. An initial failure exposed deferred exit ordering within
one app; another exposed repeated cursor-panel ordering. Both were corrected
before the final passing runs. These are generated-input owned-window checks,
not installed-app or ordinary physical-input verification.

Delivery-time window validation now lives in `content_hover_window.h`, shared
by the production mapper and live harness. Sanitizer-backed presentation tests
verify refreshed native/displayed frames and rejection without partial updates
when the owner PID changes, WindowServer queries fail, native dimensions are
invalid, or public presentation data disappears. A visible fixture run with
this shared validator passed its fresh-geometry and wrong-PID preflight, then
aborted on incoming input before completing its position matrix. Its cleanup
preserved user-window world geometry and left the newer camera state alone.

`make test-live-content-hover-validation` subsequently passed the actual shared
validator inside a per-process event-tap callback. It creates an invisible,
mouse-ignoring fixture window and posts only a null event to its own PID. The
callback refreshes zeroed native/displayed geometry and rejects a different
owner PID while WindowServer is routing that event. This confirms these
queries complete in the callback without moving the pointer or taking focus;
it does not verify the foreign-window input-shape mutation or full hover path.
The log is `build/live-content-hover-validation.log`.

The HID mask retains motion when focus-follows-mouse is off and includes
middle/extra-button streams. Focus mode changes update only the serialized
focus policy; they no longer tear down the shared tap. The existing focus
handler still rejects automatic focus while disabled. Mask assertions and a
production-owner middle-button test cover the hover release before native
routing; installed focus-mode and button checks remain pending.

On October 15, the user reported that pointer movement no longer felt one to
one with the trackpad and requested immediate rollback. The experimental
0.5.11 input mapper was stopped and removed from the manager. Installed 0.5.12
restores the previous mouse-event path, native cursor queries, event mask, and
focus-mode tap behavior. The inactive experimental component and its tests are
archived under `build/disabled-content-hover-source` and are not compiled into
the manager. The installed executable contains no `HWMContentHover` or
`horizontal_content_hover` symbols. All six user-window world frames were
preserved. Build, signing, and packaging checks passed; physical trackpad feel
has not been independently verified.

The protected helper remains 0.5.4 for compatibility, but the rolled-back
manager sends no input-shape requests. Application-content hover remains
unresolved, including the Firefox ChatGPT sidebar case where the pointer was
on "Choose A Fun Story" while another row highlighted. Do not re-enable the
experimental motion reconstruction to address that bug.

After rollback, a read-only probe compared window transforms with AppKit's
`convertPointFromScreen:` on an invisible, mouse-ignoring owned panel. All four
untransformed controls returned the expected point. All 32 translated/scaled
cases applied their requested displayed bounds, but none corrected AppKit's
conversion: the test covered locked bounds and base-transform flags
0, 1, 2, 4, 8, 16, and 32 at 100%, 75%, 50%, and 25%. The probe did not post
input, move the pointer, focus a window, or mutate any user window. Its source
and results are `build/native_coordinate_transform_probe.m` and
`build/native-coordinate-transform-probe.log`. This rules out those tested
transform variants as a complete hover correction; it does not rule out every
WindowServer mechanism.

The installed Firefox is 158.0. Its matching upstream
[`ScreenLocationForEvent` implementation](https://github.com/mozilla-firefox/firefox/blob/FIREFOX_158_0_RELEASE/widget/cocoa/nsCocoaUtils.mm#L170-L204)
reads the live `NSEvent.mouseLocation` for mouse-moved/entered/exited events,
then converts that screen point into the window. Inference: changing only
mouse-event coordinates cannot repair that polling path. A replacement must
also preserve the user's requested native trackpad motion. The experimental
cursor reconstruction remains removed.

A separate listen-only pointer observation tool is in
`build/live_pointer_passthrough.c`. Its timestamp-pairing attempt was
inconclusive, and no movement arrived during the revised observation. Neither
run verifies trackpad feel or the original hover bug.

The next pointer-preserving candidate moves only the app's native frame behind
fixed displayed bounds. The invisible owned-window anchor matrix passed 17/32
cases at 100%, 75%, 50%, and 25%, while preserving the displayed rectangle and
native dimensions. The other 15 cases hit AppKit's top-of-screen clamp; their
coordinate error equals the rejected native-origin displacement. Source and
results: `build/native_anchor_coordinate_probe.m` and
`build/native-anchor-coordinate-probe.log`. No pointer operation was used.
This is an incomplete candidate, not an installed fix.

System compositor zoom was inspected without enabling it. The current local
SkyLight implementation `_set_zoom_parameters_on_display` clamps factors below
1 to 1, so it cannot directly provide Tana's zoomed-out range. A newly-created,
never-shown connection-owned unmanaged Space accepted three nonidentity
transforms, but public displayed bounds did not establish their intended
composition and AppKit conversion was not corrected. That test is inconclusive
as a visible compositor implementation. It restored the previous Space list
and active Space and removed its own Space. Its files are
`build/space_coordinate_probe.m` and `build/space-coordinate-probe.log`.

`build/virtual_display_anchor_probe.m` is a concrete next experiment: create one
process-owned virtual display above the physical screen, run the same invisible
anchor matrix, remove the virtual display, and compare the original display's
ID, bounds, and pixel dimensions. It never warps/posts input or explicitly
moves a user window. It has a 20-second process deadline. Its default inspection
mode only queries classes/selectors and is verified on the current machine:
all required API methods exist and one display is online. Adding/removing a
display changes macOS display configuration and can trigger window
rearrangement, so the `--run` mode required user approval. The current 0.5.12
app and all six user-window world frames remained unchanged during the
inspection-only probes.

While awaiting approval for the virtual-display experiment, the prepared probe
was updated to require a listen-only input observer and cancel on mouse,
keyboard, modifier, or scroll activity. Cancellation clears/closes its fixture
and removes the process-owned display through the ordinary cleanup path.
An isolated cancellation check stopped the native anchor matrix after three
passing positions and correctly returned cancellation (exit 2), rather than
reporting a completed passing matrix. Its log is
`build/anchor-probe-cancel-check.log`. Recompilation and inspection-only mode
passed. Cancellation during actual display reconfiguration remains unverified.

After explicit user approval, the temporary virtual-display test ran once.
The extra display was online above the built-in display, and the invisible
native-frame matrix passed 30/32 cases. The two failures were samples 3 and 4
at 75% scale, each with about 49.13 points of native-origin/conversion error.
Displayed bounds were preserved in every sample. This is an incomplete
candidate; it does not verify the Firefox sidebar hover case or a production
fix. The test did not warp, post, or rewrite pointer input.

In-process teardown reported `removed=0` after its five-second removal wait,
so that cleanup check failed and the probe exited with status 1. A fresh
inspection after process exit found exactly one online display, the built-in
display ID 1, at bounds `(0, 0, 1710, 1112)`. No probe process remained.
The before/after manager snapshots preserve all six user-window world frames
and the camera exactly; the foreground application remained Terminal PID 702.
Tana 0.5.12 remained ready with its backend active and the experimental input
mapper disabled. Do not rely on release-in-process teardown or repeat this
experiment without first addressing its failed cleanup check.

Evidence: `build/virtual-display-anchor-run.log`,
`build/virtual-display-approved-before.json`,
`build/virtual-display-approved-after.json`,
`build/virtual-display-anchor-post-inspection.log`, and
`build/virtual-display-post-exit-configuration.json`.

### 0.6.0: workspace zoom and native application input

Zoom now has two modes. Workspace mode presents live window cards for panning,
zooming, choosing, and arranging. Choosing a card, pressing Escape/Enter, or
using the percentage button returns to a native window at 100%. All zoom levels
use the same card-selection rule; the old 70% interaction threshold is gone
from the user workflow. The panel has two buttons: Workspace and the percentage.
Existing overview commands use the workspace. The diagnostic
`overview-progress` command is retired in favor of `zoom`, `fit-all`, and
`actual-size`.

A native nonactivating surface receives workspace tracking events above the
cards. Physical mouse-moved events pass through unchanged; zoom does not warp,
rewrite, hide, or reconstruct the cursor. The previous experimental mapper is
still absent. No virtual display, Firefox injection, or display configuration
change is used by this design.

The native handoff clears compositor presentation bounds, places windows through
Accessibility, and checks the app's accepted position against both native and
public displayed bounds before permitting app input. Placements are asynchronous
and cancelable; failed handoffs keep the workspace available. Native windows do
not retain scale transforms or scaled open/close effects. Rows whose title bars
are above the live viewport remain hidden until chosen or brought into view.

Ordinary zoom preserves native sizes. Explicit layout restoration is separate:
the worker moves to a safe native origin, applies the saved size, waits for that
size to land, and then restores the intended position. It uses the existing
enhanced-Accessibility workaround during resizing. Late AX notifications cannot
replace a saved size during this handoff. This fixes the restart regression
found during implementation; Firefox's affected width was restored to 1686.

Validation of the final installed 0.6.0 build:

- `make all test` passed, including native handoff, failure, cancellation,
  safe-origin size restoration, controls, existing geometry/drag/lifecycle
  suites, and 21 Python checks. Log: `build/zoom-redesign-tests.log`.
- `tests/live_native_zoom.py` passed 24 AppKit coordinate samples across
  25%, 50%, and 75% workspace zoom, three native handoffs, a card drag, and
  native tracking/release. It used disposable windows and internal replay;
  it did not move or post the system pointer. All six user world frames were
  preserved. Report: `build/native-zoom-live-report.json`.
- A real restart preserved all six window positions and sizes and returned to
  native mode. Evidence: `build/zoom-redesign-fixed-restart-before.json` and
  `build/zoom-redesign-fixed-restart-after.json`. The final installation also
  preserved these frames (`build/zoom-redesign-final-before.json` and
  `build/zoom-redesign-final-after.json`).
- The workspace hit probe found Tana's native input surface above Firefox.
  At native 100%, Firefox's AX frame, native frame, and displayed frame all
  matched `(12, 51, 1686, 1049)` with unit scale. Evidence:
  `build/zoom-shield-hit.log` and `build/zoom-redesign-firefox-native.json`.
- Installed signing verification and `git diff --check` passed. The installed
  executable has no experimental content-hover mapper symbols.

The physical trackpad feel and the original "Choose A Fun Story" hover are
awaiting user confirmation. Geometry tests do not substitute for that physical
check. Camera controls have AppKit test coverage; the computer-use screenshot
returned a blank auxiliary surface, so it did not provide visual UI acceptance.

### 0.6.1: immediate native hover and gradual centering

Hover keeps the current zoom. Native focus and camera centering are independent:
focus uses background AX main/focused attributes immediately, while centering
requires inward pointer movement into a window whose center is within 20% of
the viewport's shorter dimension. It requires 18 points of approach over at
least 90 ms and an interior hit, and runs once per entry. Stationary pointers,
distant windows, outward movement, and fast crossings do not trigger centering.
Centering uses the existing camera animation; reduced motion disables this
automatic movement. Zoomed-out cards retain their workspace browsing behavior.

At 100%, camera movement uses actual AppKit positions. Native windows keep
receiving input during motion. A pending placement no longer puts every window
behind the workspace input surface. Mouse movement coalescing retains the newest
point and timestamp. The native hover path bypasses the old 120 ms gesture
cooldown, 350 ms focus guard, and private focus routine's 40 ms sleep. It does
not warp, reconstruct, or remap the cursor.

A press during native camera motion freezes the camera at the grabbed native
frame. Cancellation returns immediately; only this window's already issued AX
placement can require a bounded fence of up to 25 ms. Native drag movement is
measured from its press frame, so remaining camera travel or repaint lag cannot
be added to the user's movement. Shutdown separately drains pending placement
work before restoring original native geometry.

Final installed-build verification:

- `make all test` passed, including hover intent, native input during camera
  motion, per-window placement isolation, bounded cancellation, native drag
  repaint lag, existing suites, and 21 Python checks. Log:
  `build/hover-fast-tests.log`.
- `tests/live_hover_latency.py` passed. Actual AppKit key-window receipt took
  at most 5.1 ms for the internal production-handler samples. Three stationary
  OS motion events traversed the real event tap and event loop, reaching AppKit
  in 7.8–13.4 ms. The test moved the disposable row beneath the unchanged cursor;
  it performed no pointer warps. Report: `build/hover-latency-live-report.json`.
- The same run verified animated centering without a zoom change, no immediate
  camera jump, and native focus during the animation. Twelve paired AppKit and
  WindowServer frame samples settled to matching coordinates. Transient native
  repaint lag reached 9 points during motion; these are not claims of exact
  frame agreement throughout an animation.
- `tests/live_native_zoom.py` passed 24 coordinate samples, three explicit
  zoom handoffs, workspace dragging, and a native grab during camera animation.
  The latter preserved exactly 60 by 30 world points of movement. Log:
  `build/hover-native-zoom-regression.log`; report:
  `build/native-zoom-live-report.json`.
- Both live runs and the final restart preserved all six user world frames.
  Restart snapshots: `build/hover-final-before-install.json` and
  `build/hover-final-after-install.json`.

The timing samples measure software delivery and actual test-app focus, not
physical trackpad sensor latency or a universal deadline for an unresponsive
application. The original Firefox sidebar and physical trackpad feel still
require user observation. Application-content interaction remains native-size
only; hovering a zoomed-out card does not open or zoom that window.

### 0.6.3 recovery: remove the native input blocker

The attempted shared compositor camera at 100% failed live acceptance. A window
whose AppKit frame could not align kept a workspace input panel above the apps.
The user reported that both hover and content clicks stopped working. Tana2D
was stopped with SIGTERM, which removes its panels and restores native windows.
The shared-camera handoff was reverted; it is not a completed scrolling fix.

The recovery uses native AppKit placement at 100%, including camera movement.
Pending or failed placement cannot enable a global input cover. The four-panel
hole mechanism has been removed. Changing the camera at 100% also no longer
enters card-selection mode, which consumes ordinary app clicks. Native placement
completion now requires agreement between the app's AX position and native
WindowServer bounds, preventing completion from being reported before a move
lands. Regression tests cover that deferred completion and input remaining open
when another placement is pending or fails.

The recovery app is installed at `/Applications/Tana2D.app` without opening it.
Its version is 0.6.3. The native build, sanitizer tests, Python suite, signature,
and installed executable comparison passed. The installed executable was also
checked to exclude the fixture-only test build. Logs:
`build/native-input-recovery-build.log`,
`build/native-input-recovery-tests.log`, and
`build/native-input-recovery-install.log`.

Live acceptance remains incomplete. Before the session locked, the isolated
test build passed the 24 native coordinate samples, three zoom handoffs, and
workspace card drag, then failed native camera-grab preservation by 4 points
horizontally and 1 vertically. Native completion verification was tightened
after that failure; its live retest is pending. The subsequent button-click
checks could not run: macOS reported `session_unlocked:false`, fixture AX
references were unavailable, and the manager was suspended. Those attempts
are not passing tests. The isolated manager and its fixtures were stopped.

`make build/tana2d-fixture-only` builds a manager which excludes all applications
except Tana2DFixture and uses a separate temporary layout file. It must never be
installed as the ordinary manager. `strip fixture-only` identifies this build.
`tests/live_native_clicks.py` refuses the ordinary manager or a locked session.
It requires actual AppKit button actions, both at rest and during camera
movement, at the unchanged physical pointer. Its click probe refuses a hit
covered by another window. It never warps or reconstructs the pointer.

Remaining requirements: windows moving as one plane at 100%, no disappearance
at the native top-edge clamp, no flashing or jiggle, and hover plus native clicks
within the requested 50 ms. The recovered native renderer is not evidence that
these have all been solved. Keep the ordinary manager stopped until real input
acceptance can be completed on an unlocked desktop.

### 0.6.4: windows move as one plane at 100%

Reported: at 100% windows jiggled, disappeared, and did not move at once.
A frame-level probe (`desktop_motion_probe`, ~600 Hz CGWindowList sampling)
reproduced this against installed 0.6.3: during an 80x120 pan, windows drifted
up to 47 px apart, alternate frames moved different windows, two windows
faded to alpha 0 near the top edge, and one was clamped natively at y=51.
Earlier tests checked end states with fixture windows, which answer
Accessibility instantly, so they could not see this.

Causes and fixes:

- The native hover handler froze a moving camera at the hovered window's last
  frame and rendered synchronously from inside the handler. Windows sliding
  under a still pointer generate hover, so pans halted part-way and some
  windows were drawn a frame apart. Hover now never stops, steers, or renders
  the camera, and does not change focus mid-motion; the window under the
  pointer is focused once the camera rests.
- Magnetic hover/post-pan centering started camera moves from pointer motion,
  feeding the loop above. It is now off by default (`magneticCentering`).
- A momentary one- or two-finger frame ended the swipe, so the renderer began
  native placement mid-gesture and then resumed panning over windows still
  being moved. The gesture now holds through partial lifts until a full lift
  or a 200 ms stale pause.
- Only trackpad gestures cancelled in-flight native placement. Every camera
  change now does, so stale AX moves cannot land during new motion.
- Per-window origin rounding let gaps wobble by 1 px. World and camera are
  rounded separately with the same rule on the motion and native paths.
- Native handoff cleared each window's transform in its own blocking round
  trip; windows landing together now clear in one transaction.
- Starting a swipe, IPC camera changes, and state restore could enter card
  selection at 100%, where Return/Escape and clicks are consumed. Selection is
  now limited to zoomed-out workspace mode.

Test changes: `tests/live_desktop_motion.py` runs `build/tana2d-replay` (never
installed) against the real desktop and real apps, replaying three-finger
swipes through the production touch path (`strip fixture-swipe`), camera pans,
and rapid swipe bursts; only the camera changes and is restored.
`tests/live_plane_motion.py` covers the same with fixtures under the pointer and
past the top edge. Both assert per-frame relative drift, frames moving windows
by different amounts, opacity, settle time, and rest position.

Results: `make all test` passed (all suites, 21 Python checks). On the real
desktop, every pan/swipe/burst case had 0 px drift, no split frames, alpha 1,
and settled in 260-310 ms (bursts at their last swipe). Fixture motion passed
17/17. `live_pan_stability.py` passed with 0 px error, windows above the top
edge visible, and clipped-window focus in 3-7 ms. `live_native_zoom.py`,
`live_hover_latency.py` (key receipt <= 6.1 ms), and `live_native_clicks.py`
(13-41 ms, at rest and during camera motion) passed. User world frames were
preserved throughout. Installed 0.6.4 is running and passed the pan test.
Physical trackpad feel still needs the user's confirmation.

### 0.6.5: interactive zoom, hover border, smoother zoom

Requested: smoother zoom, usable applications while zoomed out, a focus
border that follows hover while zoomed out, and no workspace/100% pill.

- The camera panel is no longer shown, and the workspace input cover is gone.
  Zoomed-out windows are no longer captured as cards: presses, drags, scrolls,
  Return, and Escape reach the application. Control + Return / Control + Up
  toggles between the whole workspace and the focused window at 100%. A pure
  top-edge press is left to the title bar at every zoom; zoomed-out top
  corners remain resize handles.
- Hover focuses the window under the pointer at every zoom, so the focus
  border follows it. During a pinch or camera motion, hover waits and focuses
  the window under the pointer once the camera rests.
- Pinch stays anchored at the pointer up to 100% instead of finishing with
  an animated jump to the focused window.
- The focus border's raster size includes screen-space padding, so it changed
  on nearly every zoom frame. Each change reshaped the surface, flushed
  synchronously, and suspended screen updates. In motion, the cached outline
  is now only transformed, and it is redrawn once at rest.
- A focus change during a camera transition no longer starts a reveal pan.
  That pan stopped the transition, freezing a zoom at a fractional scale.

Measured on the installed build with seven user windows at 60 Hz, using the
replayed 30-sample pinch (`plane_gesture_probe`): before, 9–11 of 13–16 zoom
frames exceeded 8 ms, at about 35 ms each. After, a pinch draws 30 frames, of
4–10 ms during motion. One 17–35 ms tick remains about 150 ms after the pinch
ends, when the border is redrawn (and native frames are placed at 100%).

Live checks used disposable fixture windows with the ordinary manager and
did not move the pointer. At 50% and 30% zoom, a click at the stationary
pointer fired the fixture's button in 12–27 ms, with window-local coordinates
within 1.2 points of the target. Hovering a second window (moved under the
pointer, then one stationary mouse-moved event) focused it within 14–32 ms.
The border then enclosed its displayed frame with the 2-point padding. The
user's camera and focus were restored. `make all test` passed.

Not verified: physical trackpad feel, and in-app hover or context-menu
placement in applications that poll the cursor (such as Firefox) while
zoomed out. The earlier analysis above predicts offsets there.

### 0.6.5: click to zoom in below a threshold

Requested: a click on a far zoomed-out window should focus it and zoom in on
it. Below `zoomClickThreshold` (default 0.5; 0 disables) a press on a managed
window is captured again: a click focuses it and zooms to it at 100%, and a
drag moves it. At or above the threshold the application receives the click.
The sanitizer-backed runtime test covers both sides of the boundary, capture
held across a mid-press zoom change, and the disabled setting.

Live, with disposable fixtures and the stationary pointer: at 60% two clicks
reached the fixture button (19–23 ms; a third was correctly refused because
the Finder desktop window covered the point). At 30% the click did not reach
the application; the camera ended at 100% in native mode with that window
focused. The user's camera was restored and `make all test` passed.

### Docking feel and multi-edge feedback (2026-10-16)

The user reported that a window docking to the right and the bottom showed the
blue bar on only one edge. The renderer drew a seam for the primary contact only.
Separately, a corner required the combined diagonal correction to fit inside 12
screen points, so being 9 points off on both axes (12.7 diagonally) engaged just
one edge.

- Every contact now gets its own seam, drawn in the gutter between the two
  windows and spanning exactly the edge they share. Overlapping stacked neighbors
  on one edge merge into one seam. The preview no longer tints or outlines the
  held window, which already sits at its landing. Seams use the active border
  color with a soft halo. They redraw only when the contact set or shared spans
  change, so a translation still reuses the cached raster.
- Each axis is its own magnet. A candidate is accepted when each axis moves at
  most 12 screen points, measured on the rounded helper submission. This
  replaces the earlier Euclidean bound, so a corner can move up to 12 points on
  both axes at once.
- Release hysteresis: an engaged edge holds until the raw pointer proposal is
  20 screen points away, while engagement still needs 12. A pointer resting
  near the boundary no longer chatters or repeats haptics. Only axes the target
  actually moved hold, and alignment alone never keeps a magnet. A fresh target
  replaces a held one only by adding contacts.
- An engagement haptic also fires when sliding into a corner adds a contact.
- Holding Command while dragging disables docking, both live and at release.
  The renderer polls the key, so pressing or releasing it without moving updates
  the magnet.

New tests cover hold and release at 0.5x, 1x and 2x, simultaneous vertical and
horizontal seams, the 9/9-point corner, shared-span clipping, stacked-seam
merging, and Command bypass with no commit. The preview test rasterizes a corner
and checks both bars, gutter placement, and an untinted interior
(`TANA2D_RENDER_PREVIEW=1` writes `build/snap-preview-seams.png`). The state
query now reports `snapSeams`, `snapPreviewMargin` and `snapFree`. The live
feedback scripts account for the gutter margin. `make all test` passed. The
change has not yet been installed or run through the live CGEvent scripts.


### 2026-11-01: Audition and custom-role windows follow the plane

Audition's main window (2972) reported `AXLayoutArea` / `AXFloatingWindow`,
normal level, movable and resizable. It was tracked but floated and omitted
from the plane. Admission now uses movable, normal-level root-window
capabilities across creation eligibility and management. Layout persistence,
app navigation and overview use the same predicate. Custom-role managed main
windows no longer trigger the transient-popup focus hold; actual AX dialogs
retain that hold.

Validation: `make all test` passed, including the admission and popup-guard
regressions and 21 Python tests. The native-drag harness now clears modifiers
on its synthetic events so a physically held Command key cannot disable its
snap assertions. The signed app was installed and restarted; installed and
packaged executable hashes match. Live WindowServer metrics showed Audition
visible at alpha 1 before and after a camera pan, moving exactly (-140, -90)
points for a (140, 90) camera change, retaining its world frame. The camera was
restored afterward. Runtime reported ready/backend true, paused false and zero
move failures. Evidence: `build/audition-fix-build-test.log`,
`build/audition-fix-install.log`, `build/audition-fix-live-pan.json`.
This verifies real-window motion driven through IPC; physical trackpad feel
was not tested in this pass.

## 2026-11-02: Content dragging, centering, and overlap tiling

Zoomed-out body presses retain their original native event until the gesture
is known. A click still selects/enters; movement of five display points hands
the original press to AppKit before the drag. Titlebar/Fn rearrangement remains
available. Escape, interrupted presses, and later press generations cannot
turn a cancelled content gesture into a window move.

The default centering reach is now 200 display points (previously 180), with
bounded near-center crossing capture and ambiguity rejection. Escape pans,
tiny movements, and empty canvas remain free. Centering still applies at 100%.

A window overlap of at least 35% plus a 240 ms pause offers an explicit
“Release to tile” preview. It preserves native sizes and the target's position.
Side hysteresis prevents diagonal flicker; occupied or mostly offscreen
landings are excluded. Moving away, Escape, or Command declines. Offers are
committed only on normal release, after native frame settling when necessary.

Validation: `make all test` passed, including sanitized runtime/geometry,
content handoff/cancellation, overlap offer/release, preview cache tests and
21 Python tests. Preview raster output was inspected. Packaging tests now
isolate process discovery so temporary installations cannot stop the real WM.
The signed app was installed at `/Applications/Tana2D.app`; packaged/installed
executables match and strict signature verification passed.

Installed-app native acceptance passed in disposable fixture windows:
`tests/live_content_drag.py` copied a real temporary file between AppKit
windows at 40% and 70% zoom without moving/resizing either window or changing
zoom. `tests/live_overlap_tiling.py` used a native titlebar drag, observed the
fully faded-in preview while held through WindowServer metrics, and verified the
release landing, unchanged peer, and preserved dimensions. Evidence is in
`build/content-drag-report.json` and `build/overlap-tiling-report.json`.
Fixtures were closed and the camera restored. Physical one-handed trackpad
feel and behavior in third-party applications remain user acceptance.

## 2026-11-02 follow-up: Intent-aware screen sharing and vertical resizing

Overlap tiling now distinguishes two operations. At near-native zoom (95% or
higher), a substantially visible target that occupies much of the relevant
screen axis, or a pair too large to fit comfortably, proposes equal screen
halves. A pair that fits at native sizes, and zoomed-out arrangements, retain
native-size placement beside the target. Both split slots are shown before
release, with “Release to share screen”; docking says “Release to tile beside.”
The camera and zoom are preserved. Fixed-size windows are never forced into a
split, and known size limits and third-window collisions reject unsafe plans.
If a resize is refused by an app, the settled native dimensions trigger a
fallback that restores the peer and docks the held app beside it. New input
on either participant owns the geometry and cancels that reconciliation.

Vertical resize root causes: the top edge was explicitly rejected in both
input paths, and an older queued drag could overwrite the terminal mouse-up
position after release sampling. The top perimeter is now available, its
inside reach scales down with zoom to preserve titlebar interaction, and late
drag callbacks cannot roll back the released size. Top/bottom edges, all
vertical corners, opposite-edge anchoring, accepted minimum sizes and native
screen-edge growth constraints have deterministic production-path coverage.

Validation: `make all test` passed, including the intent planner, shared
production commit policy, both-slot preview/cache/raster checks, native AppKit
handoff sizing of both split apps, minimum-size fallback, cancellation, and
vertical resize ordering regressions, with address/undefined sanitizers and
21 Python tests. The preview raster was inspected. Per the user's instruction,
no UI automation, injected input, or computer-use acceptance tests were run
for this follow-up. Automated evidence verifies the implemented state and
geometry behavior; it does not establish subjective physical gesture feel.

## 2026-11-02 clarification: Overlap always means two horizontal halves

This supersedes the earlier size/zoom-based choice of split versus docking.
A deliberate overlap now offers only a two-window, side-by-side equal split.
Initial window size never substitutes native-size docking, and vertical
approaches still choose left/right halves. At 100% the split fills the usable
screen. Zoomed out, the native screen-sized pair is centered near the target;
the camera and zoom remain unchanged rather than inflating native app sizes.

Intent is inferred from actual drag movement and overlap: entering a substantial
overlap, or deliberately deepening an existing one, followed by a 240 ms pause.
Stationary existing overlaps and small adjustments do not arm the offer. Fully
stacked windows require a larger move. Continuing to move withdraws the offer;
no new offer may arm after physical release during native reconciliation.
Both final slots are previewed, and only normal release accepts them. Escape,
Command, and moving away still decline. Ordinary edge docking is separate.

Background apps retain their geometry and no longer veto the previewed pair;
the accepted pair is raised together. Known minimum sizes/fixed-size apps
suppress an impossible split. If an app refuses the requested halves, both
released frames are restored instead of substituting a different arrangement.

Validation: `make all test` passed, including small-window and reduced-zoom
split plans, both-window commit/resizing, stable side selection, pass-through,
existing-overlap adjustments, resumed movement, no post-release arming,
cancellation, minimum-size rollback, native size handoff, and the earlier
vertical-resize regressions. This includes sanitized native tests and 21 Python
tests. The optional native harness was updated but was not run. No computer-use
or injected-input tests were used for this correction.

## 2026-11-03: Three-finger speed taper and reported overlap failure

Three-finger pan gain now adds a continuous `1 + 0.20 * zoom` multiplier to
`swipeGain`: +20% at 100%, +10% at 50%, and +5% at 25%. It applies identically
to both axes, before the existing screen-to-world conversion. Finger intent,
identity tracking, resampling, and the release decay are retained. Release
velocity is measured from the resulting camera movement.

The overlap failure report exposed two rejection paths. First, a past resize
mismatch cached the whole accepted width as a supposed minimum, even when only
height differed. The planner then vetoed a half-screen split using that hint.
Only rejected width shrinkage now learns a width hint, and hints no longer
veto an explicit split; actual accepted native sizes remain authoritative.
A regression uses the reported browser/terminal proportions and stale full-width
hints and verifies that both apps can reach the equal-half commit.

Second, requiring an exact stationary pause and an extra 10% overlap increase
excluded gentle approaches that began with existing overlap. One trajectory
tracker now evaluates meaningful movement, substantial overlap, approach and
settling over 150 ms, allowing gentle ongoing motion. Nearly centered stacked
starts use a larger movement and 200 ms interval. A sustained retreat cancels
without rearming as the drag crosses the target's middle. Physical release and
native finishing both prevent new arming, while late native frames can still
withdraw a stale preview. Presentation diagnostics expose `tileReason` and
`minimumWidthHint` for read-only diagnosis.

Validation uses deterministic production-path and sanitized tests, including
zoom-dependent screen travel, equal x/y gain, the width-hint producer, the
reported pair proportions, partial-overlap approaches, fast pass-throughs,
slow retreats, side crossing, release timing and native ownership. No desktop
input, app-driving, or human-style computer-use tests are used for this pass.

## 2026-11-05: Native fullscreen, F11, and windows that belong to windows

Reported: apps could not go into fullscreen naturally; no fullscreen toggle
key; windows inside windows were tiled; a floating panel stayed fixed to the
screen instead of following its application; hover coordinates in windows
away from the centre.

**Fullscreen.** Reproduced on installed 0.6.5 with the fixture: after the green
button the window sat alone on fullscreen Space 2, but Tana2D still listed it
as a tile, `is-native-fullscreen` read false, and the tile adopted the
1710x1074 fullscreen frame as its size. The resize hook absorbs a tile's resize
notifications, the 2 Hz sweep and both renderers adopted the display-sized
frame, and the engine's own check then debounced against the cached frame.
Trackpad pans, raw pinches and pointer picking also kept acting on the hidden
plane while the fullscreen Space was in front (this Mac swipes between Spaces
with three fingers). `src/plane_fullscreen.m` now hands the tile to macOS when
its frame covers the display or it leaves the plane's Space and Accessibility
reports AXFullScreen, keeping its world rect. The renderers never adopt a
display-sized frame before that check, which runs after the frame's batch
(an Option-zoomed window is asked once and then adopted). Leaving fullscreen
re-tiles the window at the same world rect and adopts AppKit's restored size;
the Space change and the sweep catch either transition if notifications were
absorbed. While another Space covers the plane, gestures, scrolling and clicks
pass to macOS; keys still reach shortcuts. New `fullscreen` action (palette
and menu: "Enter / exit full screen"), default **F11**: F1-F20 parse as keys
and, like arrows, match with or without the Function flag a laptop adds.

**Secondary windows.** Reproduced: a fixture AXDialog, a normal-level
AXFloatingWindow panel and an attached child window all became plane tiles,
because the 2026-11-01 admission admitted any movable, normal-level root. They
are now secondary (`window_admission.h`): an AXWindow must be AXStandardWindow,
a custom role is a main window unless it says it is a dialog (Audition stays
admitted), and attached (WindowServer-parented) and AXModal windows are
secondary. AppKit attached the child's parent after Tana2D first saw it, so the
parent is read again when rules apply and in the sweep. Clearing the float flag
(an app rule, the float toggle) no longer drops a secondary window below the
tiles, and app rules apply to main windows only. `src/plane_satellite.m` keeps
each secondary window at its offset from its owner tile (its parent, else the
application's tile under it, preferring the focused one): it rides natively in
the frame's plane transaction at 100%, is transformed when zoomed out or above
the menu bar, is hidden with its owner off screen, receives an Accessibility
move at rest so AppKit agrees, and takes a new offset when dragged.

**Hover coordinates.** Measured at rest at 100% with `Tana2DFixture inspect`:
off-centre, past the right edge and past the left edge, AppKit's frame equalled
the WindowServer frame and the plane's displayed origin. With the title bar
above the menu bar (drawn at y=-119), AppKit's frame stayed clamped at y=38
while the native frame was -119: Accessibility moves cannot place a frame
there. Delivered event coordinates follow the drawn surface (2026-10 notes),
but applications that poll the cursor and convert it with their own frame are
offset in that case. This remains unsolved; the README states it.

Validation: `make all test` passed with the new `plane_fullscreen_test`
(entry, renderer probe, exit, missed exit, Space changes, toggle) and
`plane_satellite_test` (pan, zoom, hiding, user drag, top-edge transform and
retries, release, late parent), the extended admission and config tests, and
21 Python tests. Installed and live on the fixture: the dialog, panel and child
floated; a (-180,-110) camera pan moved all three AppKit frames by exactly
(180,110) with their owner; the green-button path put the window on Space 2,
untiled, and returned it to world (5236, 1043.5) 500x632 unchanged; synthetic
Fn+F11 entered and left fullscreen with no Show Desktop. The user's five real
windows stayed tiled through both installs. Physical trackpad swipes inside a
fullscreen app were not exercised.

Follow-up, same day: the window a pan rests on keeps its title bar on screen.
Chosen to match what a regular window manager guarantees (macOS never lets a
title bar under the menu bar) without anything new to learn: when a
three-finger pan comes to rest at 100% with the window it mostly shows tucked
above the menu bar by at most the auto-center reach, the camera finishes the
last stretch so its title bar sits at the viewport top
(`hwm_plane_title_reveal`, after auto-centering, under the same `autoCenter`
setting and distance). That removes the top-edge hover offset for the window
in use. A pan that pushed the plane upward is never pulled back, and a deeper
look (a tall window's lower part, the row above) stays put; there the offset
can remain. `plane_geometry_test` covers the reported two-row layout: reveal
after a downward or horizontal pan, the 13-point menu-bar clearance, the
reach limit, upward pans, the upper row approached from below, side windows,
zoomed-out cameras and empty input. Physical trackpad feel was not tested.

Follow-up: the camera sometimes jumped back briefly while panning. The settle
above also ran after a pan stopped before lifting, and after sideways glides,
pulling the camera vertically against the user's last motion and breaking
"a pan that stops before lifting stays exactly where it is". It now only
extends a release still gliding toward the title bar (camera velocity at
least 120 points/s carrying the plane down), from the glide's own landing and
in its own direction, so it can never move the camera backward, sideways or
after a stopped pan. `plane_geometry_test` adds the stopped, slow, sideways
and upward releases; all leave the camera where it was released.

### Windows under the menu bar

Reported: with the standard macOS menu bar, windows carried above its lower
edge looked cut off. Measured on macOS 27.2 (2026-11-07): the menu bar
(`Window Server | Menubar`, level 24) is transparent until a window lies
under it. Then, 0.4 s later (`tunables::animation_delay`; leaving is
immediate), it shows a capture of the wallpaper behind its items
(`MenuBarContext::perform_desktop_capture`), hiding every window below
level 24. A borderless test window at level 0 brought the capture in. AppKit
windows at levels 3, 19 and 23 did not. WindowServer's own test
(`PKGPerformBlockForMenuBarIntersections`, run from every display update)
counts a window only if it is ordered in, carries tag bit 0 (document), sits
below the menu bar's level and its screen content shape meets the menu bar
rectangle. Window level alone made no difference: a normal window moved to
level 3 or sublevel 3 still brought the capture in. A normal window whose
document tag was cleared before it moved under the menu bar did not, and nor
did an AppKit floating window lowered to level 0. Clearing the tag on a
window already under the menu bar changes nothing until the next display
update re-runs the test. Clients may change bit 0 (`set_window_list_tags`
protects only bit 32). The "Show menu bar background" preference
(`SLSMenuBarUseBlurredAppearance`) only makes the capture frosted, and the
menu bar's override alpha fades text and capture together.

Change: helper 0.5.11 accepts a document-tag record
(`HWM_PLANE_TRANSFORM_DOCUMENT`, `OSAX_ATTRIB_PLANE_DOCUMENT`) in the frame's
plane transaction (`SLSTransactionSetWindowTags`). `src/menu_bar_underlap.m`
compares the drawn rectangles of the windows Tana2D places with the menu bar,
at most ten times a second while frames are drawn, from one
`SLSWindowQueryWindows`. It clears the tag on any window under the menu bar and
restores it once the window leaves, Tana2D stops placing it, Tana2D pauses or
quits, or the menu bar is hidden. At rest it watches only the windows whose
tag it holds. A tile left with neither the document nor the floating tag by
an earlier run is adopted and restored. While any window is under the menu
bar, a panel at `NSMainMenuWindowLevel - 1`, on Tana2D's Space only, backs
it like the soft scroll edge effect under a toolbar. It is a `CABackdropLayer`
(`windowServerAware`, half-resolution sampling) with Core Animation's
`variableBlur` filter (radius 22) and a `colorMatrix`. The panel reaches 18
points below the menu bar. A smoothstep ramp keeps it whole over the top 74%
of the menu bar, then thins the blur and fades its opacity to nothing at the
panel's foot (a layer shows the ramp upright; the filter reads its mask the
other way up). The colour matrix raises saturation (1.6) and compresses
brightness: to half under light menu items (white content turns mid-grey), and
to 0.55 plus 0.45 under dark ones. Reduce Transparency compresses it to 0.2.
The appearance is read from Tana2D's status item while that is on screen, and
otherwise from the system setting: a status item that macOS keeps out of the
menu bar always reports light. Without the private classes the panel falls
back to `NSVisualEffectView` (HUD or menu material) with the same ramp as a
mask image. The panel overrides `constrainFrameRect:toScreen:`; without that,
AppKit placed it at y=38, below the menu bar.

Iterations, compared on screen over a terminal and a white test document:
a uniform material ending at the menu bar's edge left a visible line; an
alpha fade crossfaded a blurred copy over the sharp content; a saturation
filter alone tinted its whole rectangle, leaving a box edge. The progressive
blur with the opacity ramp left no edge over either. White and black sample
menu text stayed readable over the white page in both appearances. On the
real menu bar, the wallpaper's lines and a window's corner ran up into the
glass and softened gradually. A second full-width strip of the same glass
moved WindowServer from 17.4% to 17.9% CPU (10-second samples; 17.5% after).
`plane_transform_test` covers the record's encoding and validation.

Live, installed (2026-11-07): the root helper copy was still 0.5.8 from
2026-10-18. Startup reloads only that pinned copy, so the helper had to be
reinstalled with `tana2d --install-helper <uid>` as root and Dock restarted
before `--check-backend` reported attributes 3968 (0x800 set). With
ChatGPT's window drawn at y=-962..56, it alone lacked the document tag, and
the six windows clear of the menu bar kept theirs. Its lower part showed
through a dark translucent bar under white menu items, where before it was
cut off at y=38. Quitting returned every tag (the relaunch found all of them
set). At rest Tana2D used 0.2% CPU in `top`; the sweep averaged 0.49 ms.
A 5-minute monitor (20 Hz, `SLSWindowQueryWindows`) while the user worked
saw windows go under the menu bar and leave it. No window lay under the menu
bar with its document tag for longer than 0.05 s; WindowServer waits 0.4 s.
No window clear of the menu bar lacked both tags for longer than 0.06 s, and
none was left that way at the end.

The Dock restart exposed an older problem: the presentation overrides the
helper had set went with the old Dock, and every window fell back to its
native anchor at the top left. Nothing moved in the plane, so the reconnect
redrew nothing. On reconnect the tick now marks every tile's transform dirty
and every satellite's scale stale, so the next frame places them all again.

## 2026-11-10: Pointer-aimed tiling and split groups

The user reported that tiling by dragging one window over another (Firefox
and a terminal, each half the screen) was "very bad". Reading the previous
design against that goal found these causes:

- Side and intent came from the held window's outline, not the pointer. The
  side was the outline's centre relative to the target's, and intent needed a
  decreasing centre distance. Carrying a window past the target's middle
  counted as a retreat (more than 12 points beyond the closest approach), and
  the offer could not return until the window came closer than ever before.
  So a window could only land on the side it approached from; aiming for the
  far half was refused, and a regression test asserted that.
- Nothing remembered that the two windows belonged together. Every path that
  shows a window at 100% (click, Control + Option + Command + 0 or F, the
  four-finger swipe, Command-Tab reveal, keyboard navigation, auto-centring
  after a pan) centred the one half-width window. That left its partner a
  quarter-screen off the edge: the pair never filled the screen, unless it
  had been made at 100% and the camera was never moved again.
- Zoomed out, the screen-sized pair was centred on the target, both ways, and
  covered whatever windows were already there. A third window dropped on a
  pair formed a new pair over the same place, hiding the first partner.

The replacement (`plane_tile_intent.h`, `plane_tile_geometry.h`,
`plane_tile.m`, `plane_tile_commit.m`, `plane_split.m`):

- The pointer is the aim. The target is the window, or split group, under the
  pointer (world point = held origin + grab offset), and the half it is over
  is the side. Over a group, the column boundary nearest the pointer is where
  the held window joins. Member middles have 8% hysteresis; the offered
  target keeps 12 display points of extra reach.
- The offer appears after the pointer has stayed at or under 650 display
  points/s for 0.12 s over the target (speed measured over about 60 ms of
  samples, because frames resample a still pointer). Sweeps never stop that
  long. Once offered, side changes are immediate, with a haptic tick. A target
  already under the pointer at drag start needs a leave or 48 points of travel.
  Command, Escape and leaving withdraw. After button-up nothing re-plans, so
  what was shown at release is what lands.
- Groups are recognised from geometry alone. Two to four windows qualify when
  they sit at the origins of equal columns across a screen-sized block, are no
  larger than their columns, and are at least half their columns' size (for
  terminals that keep whole cells). Every 100% framing path, the pan
  auto-centre targets and a pinch detent within the auto-centre reach frame
  the group's block.
- At 100% the block is the screen in view. Zoomed out it is centred on a lone
  target with its top level with the target's, blended over 90-100% zoom. A
  group target keeps its block. A third window makes equal columns, down to a
  360-point minimum (four columns on the 1710-point panel). Dragging a member
  over its partner swaps them.
- On release, every column is assigned and other windows under the block move
  to the nearest free place (`hwm_plane_find_free`, moved to `plane_split.m`).
  If an app keeps a size larger than its column, the members return to their
  pre-drag rectangles and the displaced windows to theirs, and a HUD names the
  app. Docking magnets are suspended while an offer is shown, so the held
  window follows the pointer exactly.
- The preview draws every column. The held window's column is solid, with its
  app name and "Release to tile"; the others are dashed and named. Checked
  visually in `build/screen-share-preview.png` and `-3.png`.

Validation: `make all test` passed. That includes `plane_tile_intent_test`
(tracker timing, sweeps, slow glides, start-under rule, release latch, group
recognition with cell tolerance, column choice and hysteresis, blocks and
plans) and `plane_tile_runtime_test` (left/right halves at 25/50/100%, side
switching without a second pause, sweeps, leaving, Command/Escape, release
freeze, closing targets, make-room, refused-size rollback, third column,
member swap, group framing on click and on pan auto-centre), all with
address/undefined sanitizers. `tests/live_overlap_tiling.py` was updated for
the pointer-aimed landing but not run (it injects pointer input).

## 2026-11-12: Window names on the zoomed-out plane

Below 60% zoom every tile wears a pill near its top with its application's
icon and its title (`src/plane_labels.m`); the pills fade in over 60-50% and
`settings.windowLabels` moves or disables the threshold.

- Each pill is a click-through surface of Tana2D's own, at its window's level
  and sublevel, ordered directly above it and ordered again on every
  `SLS_WINDOW_ORDERED` (808) for that window, as yabai's insert feedback is. A
  dialog or a window in front covers the pill with the window.
- Pills move by helper transform in the frame's transaction, at scale 1: they
  keep their size on screen and are never redrawn for a pan or zoom. Painting,
  creating, shaping and ordering run on a serial queue. A new title or a
  narrower room is painted into a second face and swapped in by alpha in one
  transaction. A face that no longer fits stays up only while its replacement
  is painting.
- A pill sits below the band `hwm_plane_center_click` keeps for the title bar
  (`max(8, 32 x zoom)` points), so a click on a name selects its window. The
  four hit tests in `plane_resize.m` look through pills and the outline,
  however they are stacked.
- Titles come from the asynchronous AX cache. A title-changed notification
  expires the window's entry; nothing is polled.

Validation: `make all test` passed, including the new `plane_labels_test`
(paint and order above the window, pixels, rest, pan, fade, 808 reorder,
double-buffered title change, truncation steps, icon-only and empty rooms,
hide/retire/re-show without repaint, rejected transactions, overlay
hit-testing, deferred paints, failed paints, pool exhaustion, the non-helper
alpha path) under address/undefined sanitizers. Live on the installed build
(M5, macOS 27.2, eight windows): at 40% every visible window showed its pill.
A partly hidden window's pill was covered by the window in front. Captures
during a `strip pan 500 0` glide and at rest showed the pills in the same
place on their windows, so none trailed. Pills of windows partly off screen
stayed on the visible part and truncated as it narrowed. At rest zoomed out
the frame clock stayed idle (0 frames in 6 s) and Tana2D read 0.2% CPU.
Clicking a pill and live title updates were not exercised live.

## 2026-11-12: Hover tags and other late-settling windows no longer tile

Reproduced on the installed build before the change. AppKit gives every grey
hover tooltip a window of its own, with role `AXHelpTag`. A probe app raised one
over a floating panel. Tana2D tracked the tag as not floating, and the layout
stream listed it as a 123x20 tile at world (2971.5, -32). The tile was removed
when the tag closed. New tiles are placed beside the focused window and the
camera centres them, which is the "tiles, takes focus, goes away" report. An
`AXCreated` observer showed why it happens only sometimes. In one of four
announcements the tag was still at the normal level (0) and reached level 103
5 ms later. Admission read the level once, at the announcement, and the
custom-role rule took any non-dialog role for a main window. The same snapshot
admitted other windows an app finishes setting up late. A titled window raised
to the status level 5 ms after opening stayed a tile. A window attached to a
parent 5 ms after opening was a tile until the sweep evicted it about 0.3 s
later.

Now:
- Help tags, menus, popovers, sheets and drawers are transient surfaces
  (`window_manager_is_transient_window`). They are never tiles or satellites,
  and they are not eligible for hover focus.
- A new window becomes a tile only after it has settled (`WINDOW_ADMIT`,
  20 ms; first 50 ms, see below). Its WindowServer parent and modality are
  read again, and its level is read live. A window that turns out not to be a
  main window floats as if it had been announced that way.

Validation: `make test` passed, with new admission cases (a help tag, menu and
popover announced at the normal level; windows raised, parented or made modal
after their announcement) and a satellite case. The admission test fails
without the transient exclusion. Installed and live: six tooltip runs on the
new build left the tag floating and out of the layout every time. That
includes one run where the tag was announced at level 0. The raised window and
the late child never entered the layout. A normal window still became a tile.
Tracking to tile took 30-49 ms, against 5-7 ms before.

The hold was then cut to 20 ms: the latest setup any probe or tooltip showed
finished 5 ms after the announcement. On the 20 ms build the raised window and
the late child still never entered the layout, and a normal window still
became a tile.

A fixed hold still lost a race, though. One run of eight of the raised-window
probe became a tile. Its "5 ms" raise waited behind the probe's first draw: a
watcher saw the window at the normal level 64 ms after the announcement. A
probe built to hit this every time (it answers the manager's first questions,
is busy from 25 to 85 ms, and raises at 30 ms) became a tile in three runs of
three. Admission now waits for the application, not only for the clock
(`ax_window_admit_after`):

- 20 ms after the announcement, the application is asked, on its own queue,
  whether the window is modal.
- An answer within 4 ms means its main thread is idle and has run the setup
  it had queued, and the window is decided.
- A slower answer means it is still busy, perhaps with the window, and it is
  asked again 20 ms later, up to ten times.

On the new build, the busy probe stayed off the plane in three runs of three;
the raised window (four runs) and the late child stayed out; a normal window
still became a tile, 6 to 26 ms after Tana2D tracked it. A raise the
application itself schedules later than the hold (45 ms in the probe) is still
a tile: the application is idle when asked, and no wait shorter than its own
delay can see it. `make test` passed.

## 2026-11-20: Bug-fix pass (performance, visual, HCI)

A review of the whole tree, and of the installed build's own pacing record
(10 h up: stalls of 502 ms in `popup_focus_check`, 457 ms in `underlap`,
1248 ms in `application_observe`, 302 ms in `window_create`, about 500 ms in
window ordering and application switches), found and fixed the following.

Input and gestures:
- A two-finger scroll beside a resting thumb counted as three fingers, so it
  panned the plane and then zoomed it (two fingers moving against a still
  thumb look exactly like the thumb-anchored zoom). Contacts the system is
  scrolling an application with, while three are down, are now the
  application's until they lift, and any pan they made eases back.
- Whose a two-finger pinch is (the app's or the plane's) carried over from
  the previous gesture after a two-finger click; it is decided afresh.
- A trackpad that dropped out mid-touch locked out every other trackpad until
  relaunch; ownership now lapses after 0.3 s without reports. Trackpads are
  registered again after unlock and when one is connected, and the system
  pinch fallback honours `pinchApps`.
- The finish to 100% after pinching in was decided by the sign of the last
  noise report before the lift (about half of pinches stayed at 94%); it now
  follows the net zoom of the last 60 ms.
- With three contacts down, the system's own pinch events zoomed a second time.
- The decision log reported distances as if every trackpad were 160 mm wide
  (this one is 122 mm); it now logs the trackpad's own millimetres.

Tiling and dragging:
- Windows sliding under a still pointer during an edge pan armed the tile
  offer; at 100% the offer's haptic ticked every frame of an edge pan, and the
  zoomed-out preview restarted its animation every frame.
- A member of a screen-filling pair could not be put down anywhere else on
  screen at 100%: anywhere over its own column was "return". Return now needs
  the window brought back close to its place.
- Arrow-key navigation re-centred the single window right after framing its
  group. The edge pan stalled for 0.2 s entering a corner and ran away for
  drags begun inside the band. A drag ending at 100% left the camera between
  points (a one-pixel hop). Projected native drags scored tiling from the
  magnet-shifted position. Group recognition and rollback used the
  pixel-snapped origin (wrong by up to 0.5/zoom). Tile windows on screen did
  nothing, silently, right after a tile. Split-preview names cut mid-character
  disappeared.

Camera and focus:
- After a reboot every window sat at world (0,0) (the saved layout is per
  boot and failed silently); a grid is arranged instead, and windows the file
  does not know are placed from where they are on screen.
- The window under a still pointer took focus as the camera rested after a
  click, keyboard navigation, a close handoff or a new window. Closing a
  window handed focus to the window above or below, often off screen; it now
  goes to the most visible window, then the nearest.
- A command during a zoom transition froze the zoom part-way; it now carries
  on to its scale. Pinching or scrolling during a glide jumped ahead to the
  glide's destination. A flick that auto-centres overshot by up to 95 points.
  Undo snapped the zoom. Return to 100% on a dialog or floating window sent
  the camera to a stale or zero rectangle. Keyboard move commands stacked a
  window on its neighbour; it now trades places. Windows flew in from far away
  on resume while zoomed out. Keyboard navigation put a tall window's title
  bar under the menu bar.

Overlays:
- A window-name pill whose reorder failed (its window closing) stayed on
  screen indefinitely; a pill too wide for a narrowing window spilled over
  its neighbour; failed paints waited for unrelated input; a retitling window
  repainted without limit (now at most twice a second); a title change during
  a fetch was lost. Pausing left the outline, pills and preview on screen. A
  closing window faded back in before it closed (opacity now returns only if
  it is still there 0.3 s later).

Performance (frame thread and main thread):
- No synchronous Accessibility call is left in application switches, new
  windows' focus check, application launch's focus check, focus-change
  notifications (which also blocked the event tap on the main thread),
  floating windows' moves, or late title rules. Tooltips are no longer tracked
  as windows (about seven round trips each). WINDOW_CREATED never asks a
  window's id itself.
- Hover does no WindowServer work while the camera moves and stops its walk at
  the desktop. Hover no longer falls through to yabai's focus-follows-mouse
  (which sleeps 40 ms) while locked. yabai's fullscreen-exit wait (sleeping in
  100 ms steps) is skipped. The state snapshot no longer reads every window's
  level (6.3 ms to 2.6 ms worst frame in a scripted pan).
- The housekeeping timer runs at 4 Hz at rest instead of 10 Hz; companion
  bookkeeping no longer allocates per window per frame; parked windows of quit
  applications are freed.
- Admission: a saved app rule made every new window of that app tile before
  it settled (bypassing WINDOW_ADMIT); busy applications are waited for at
  most 300 ms.
- Config saves start from the file on disk (an unsaved-to-memory edit was
  overwritten) and no longer trigger a "Config reloaded" HUD over their own
  confirmation.

Validation: `make test` passes, with new and updated cases (edge pan corner
and in-band speed, member drop and return, delayed close opacity, label
tests). The reviewers' scratch reproductions for the orphaned and overflowing
pill, the stale pinch owner and the dropped trackpad pass. Installed and live
(macOS 27.2): idle 0.0-0.8% CPU, scripted pans and zooms with no dropped
frames and worst frame 0.5-3 ms. One 493 ms `underlap` frame was reproduced
only while `screencapture` ran: WindowServer holds queries during a capture.

Not changed: the `underlap` query still runs on the frame thread (normally
under 3 ms); `application_observe` and `window_create` still make synchronous
Accessibility calls at launch and window creation; a three-finger pinch still
keeps the small pan made before it is recognised.

## 2026-11-20: Three-finger pan intermittently choppy

Cause: the trackpad's report clock runs 0.9% slow against the host clock (a
standalone MultitouchSupport probe: 0.50 s of drift over 58 s; reports the
device spaces 8.00 ms apart arrive 8.07 ms apart). `hwm_mt_report_time` mapped
reports by the smallest delay ever seen, so mapped report times fell behind
the frame clock by up to a second, reset, and fell behind again (`strip
frame-log`: arrival minus report time read 130 ms to 950 ms). Past 50 ms the
pan resampler treated every report as stale and drew the raw report, so 124 Hz
reports sampled at 60 Hz stepped unevenly. Past 0.8 s the tick's
lost-lift check (`start - strip_last_time > .8`) ended the live pan on every
frame; the next report restarted it with no motion, so every other report was
dropped (an `m0m0m0` pattern in the frame log's input offsets), slow pans did
not move at all, the release glide lost its speed, and the restart's focus
work made 5-10 ms ticks. Two-finger pinch presentation compared the same
lagging times with the vsync and lost its prediction too.

Fix: the mapping's offset may rise toward the current delay by up to 5% of
the time between reports, enough to follow any drift and a fraction of a
millisecond per report, so a late report does not delay the ones after it.
The lost-lift check measures from when the frame thread last took a report
in, on its own clock.

Validation: a new `plane_multitouch_test` case (two minutes of reports from a
clock 0.9% slow, with late and bunched deliveries) keeps every mapped report
within 8 ms of its arrival; it fails with the slew set to zero. `make test`
passes. Live on the installed build: report lag median 0.0 ms (max 15 ms, one
bunched delivery), no dropped reports, worst tick 0.28 ms during pans (from
5-10 ms), and the 90th-percentile frame-to-frame change in pan speed 49-70%
(from 200%, which means a full stop or a reversal between frames).

## 2026-11-28: Two displays — helper disconnects, blocked start, lost windows

First run on two physical displays (built-in 1710×1112, a 1280×720 TV to its
left). Tana2D had run since 2026-11-23 and showed "Window helper
disconnected" about 25 minutes after the TV was connected.

Causes:

- Both sockets were gone from `/tmp` (`/tmp/tana2d-sa_<user>.socket` in Dock,
  `/tmp/tana2d_<user>.socket` in Tana2D), while Dock still listened on the
  helper's. What removed them was not found: macOS's nightly `tmp_cleaner`
  deletes only regular files (`find -type f`, checked against a test socket),
  and no agent transcript, repository test or launch job touched them. The
  kept-open frame connection kept panning working on one display. Moving a
  window to the other display's plane is an ordinary command, which connects
  by name; it failed, and reloading could not help, because a payload already
  in Dock is not loaded twice (four loader runs at 22:31, 8 s apart, all
  without effect).
- `tmp_cleaner` did delete the lock `/tmp/yabai_<user>.lock` (regular file,
  untouched for over three days), so a second window manager could have
  started.
- Setup still required a single display (`singleDisplay`), so with both
  connected a relaunch opened setup ("Use one display for now") instead of
  the window manager.
- Quitting returns every window to the desktop it had before Tana2D, which
  with two displays can be the other display's. The saved layout had no plane
  per window, so on the next start Firefox (saved on the TV plane) took the
  built-in plane with TV coordinates, and the terminal (saved on the built-in
  plane) was drawn 5000 points out of sight on the TV.
- Only the live plane was drawn at start: the other display showed macOS's
  frames until the pointer reached it, then everything jumped.

Fixes: the helper (0.5.13) and Tana2D's message loop look for their socket's
name every 2 s and listen under it again once it has gone (anything else
found there is left alone). The lock is touched every 6 hours and taken again
if its name goes. A helper orphaned in Dock (its name gone, Dock still bound
to it; `--check-backend` reports `"orphaned"`) is recovered by restarting
Dock: at startup, from setup's Connect, and from the running manager (at most
once every 5 minutes). The single-display requirement is gone. The layout
saves each window's plane by display UUID and puts windows back on it at
start; a window whose display is gone joins the plane it is on, from its
frame. At start every plane is made live in turn and drawn once at rest
(2 s cap), then the plane under the pointer.

Validation: `make test` passes, with new cases in `test_sa_stream_server.py`
(name removed → listening again within the check, kept-open connection
unaffected, a file renamed over the name left alone; fails with the rebind
disabled) and `test_tmp_names.py` (socket and lock names removed, aged lock
touched, lock taken by a rival meanwhile; fails with the keeper disabled).
Live: `--check-backend` reported `"orphaned":true` against the stuck Dock;
the relaunch restarted Dock once and the helper answered within a second;
the window manager started with both displays connected; deleting the
control socket and lock while running, both were back within 1.5 s; after a
full quit and restart both planes kept their windows and cameras, with the
built-in plane drawn at its 63% camera while the TV plane was live. Idle CPU
0.0%, worst frame 4.2 ms, no move failures.

Not yet verified: the 0.5.13 helper's own rebind in Dock (needs the helper
reinstalled with an administrator password), and the running manager's
automatic Dock restart.

### Firefox would not drag while zoomed out

Reported the same evening at 64% zoom. Synthetic drags (a CGEvent tool posting
at the HID tap) and `strip presentation-status` polled during each drag showed
two drag paths. A press Tana2D captures (a pan or pinch in the last 30 s, or
below 50%) is a plane drag and always worked. Any other press goes to the
application, and Tana2D waits for it to move its own window (`nativeDrag`).
Firefox's toolbar gaps drag the window at 100% (the same window points, every
time), but not while the window is drawn through a scale transform, even when
the press reaches the exact toolbar point; Ghostty's standard title bar does.
So whether Firefox dragged depended on how recently the camera had moved.

Fix: a native drag whose press is in the title-bar band (the top 32 window
points, as for pinches) is taken over by the plane once the pointer has
moved 6 points without the window following (`hwm_drag_native_takeover`;
`strip status` reports `drag_takeovers`). Below the band a window that stays
put is still a selection in its content. A zoomed-out press also waits (25 ms
at most) for a native move still in flight under the pointer
(`hwm_zoom_anchor_hover`), whose late landing otherwise read as the
application moving its window.

Live, 64%, with no camera motion in the preceding 30 s: Firefox toolbar
drags 23 of 24 moved (10 of 12 before the press-time wait), a drag in the
page left the window alone, and Ghostty's title bar still dragged natively
with no takeover. Press handling averaged 7 ms (35 ms worst).

Still open: while that native move is in flight, a zoomed-out click can reach
the application at the wrong point in the window (one miss above saw the
press 43 points from where it was aimed); hover alignment also tolerates
16 points of error.

## 2026-12-05: Windows that vanish, windows pinned to the screen, finding windows

Reported: windows sometimes disappear; some stay fixed to the screen (they do
not pan with the plane) for a long time before joining it; after long use
windows are scattered and hard to find.

Pinned to the screen. A window Tana2D misses when it opens (its app answers
Accessibility late, or announces it with an unknown subrole) is drawn by
macOS where it opened and does not pan until the housekeeping sweep adopts
it. Four things made that slow:

- The adoption backoff doubled to 60 s per window.
- A window waiting while another's question was in flight still had its
  backoff advanced, so with several missed windows some were starved.
- The sweep does not run while frames are drawn, so during long pans and
  glides nothing was adopted at all.
- Once adopted, the window was placed beside the focused window and the
  camera flew after it: it read as the window snapping away long after it
  appeared.

Fixes: the first question is asked after 0.25 s, then at most every 2 s for
the first 30 s (doubling to 60 s only after that). A waiting window keeps
its turn. While frames are drawn a light pass asks once a second, for windows
missed in the last 4 s only. Focus on an untracked window (it was clicked)
asks at once (`horizontal_window_unknown`). A late window joins the plane
where it is shown, at the nearest free place, and the camera stays unless
that place is out of view.

Vanishing. Code paths that could leave a window transparent or out of sight
with nothing at rest to redraw it, found by audit (none was reproduced live):

- A failed helper batch dropped alpha records after `strip_offscreen` had
  been updated; a Dock restart dropped them all. Both now resend every plane
  window's alpha on the next good frame (`hwm_alpha_resync_flush`).
- Around a wake or display change `hwm_screen` could cache an empty
  rectangle for 2 s, making every window "off screen". It now keeps the last
  good rectangle and asks again 0.2 s later.
- A window ordered back in was re-tiled onto the live plane rather than its
  own display's, at its old plane's coordinates.
- A tile floated by an app rule kept its plane transform, drawn wherever the
  plane last put it; the sweep now also resets any non-satellite window off
  the plane that still has one.
- A close that was cancelled restored the alpha captured when it began,
  which could be 0 mid-fade.

Two safety nets in the sweep: a window that should show but is transparent
on two sweeps 0.4 s apart gets its alpha back, and a window marked hidden
though the camera puts it on screen gets a renderer wake (at most one every
2 s). `strip status` reports both under `housekeeping`, with the adoption
counts. The first version of the second net tested the window's last drawn
frame, which a hidden window never updates: live, it fired every sweep (13
times in a few seconds) for a window above the screen. It now projects the
world position through the live camera.

Finding windows. **Find window** (Control-Option-Command-W, and the command
palette) lists every plane window, minimized and hidden ones too, as
"App — Title" with where it is from the current view ("On screen",
"↗ 1 screen", "Minimized", "Focused"), most recently focused first, then
nearest. Return shows it at 100% framing its split group, or brings it back.
**Tidy up** (Control-Option-Command-A) closes every empty stretch wider than
the window gap, on each axis separately, and moves any window more than a
quarter hidden behind another to the nearest free place; everything else
keeps its relative position and the focused window does not move
(`plane_tidy.h`). A first version reflowed rows from a shared left edge; on
the live layout (a window stacked above another on the right) it would have
carried the upper window across the plane, so it was replaced. New windows
now take the free place nearest the focused one (`hwm_plane_nearest_free`)
rather than the next free spot along the edge of the arrangement.

Validation: `make test` passes, including `plane_tidy_test` (gaps close on
both axes, columns kept, covered windows uncovered, slight overlaps kept,
idempotent, invalid input). Live on the installed build: relaunches kept all
windows at their world positions; at rest 0 frames over 15 s, CPU 0.0-0.2%,
no repairs; `strip tidy` on the already tidy layout moved nothing;
`strip goto:<id>` framed the window and kept focus; the finder showed every
window with its title and location on first open (titles fetched while the
palette was opening were dropped at first; they are now read from the cache
as it opens).

Not verified live: adoption timing against an app that announces a window
late (LateProbe `busyopen` would show it), and the vanishing fixes, whose
causes were found by reading the code rather than reproduced.

Fit to screen and pushing windows aside. **Fit to screen** (the `maximize`
action) is now on Command-Shift-Return alone, and Return that is bound to a
shortcut keeps its meaning while browsing the workspace or selecting a window
(it used to mean "actual size" whatever the modifiers). At 100% the window
fills exactly the screen in view when it is on it, so the camera stays put;
one partly off screen fills the nearest screen that holds it; zoomed out it
grows along its row toward open space (`hwm_plane_fill_block`). It used to
grow right and down from its top-left corner and cover its neighbours.

Windows in the way, of fit to screen and of a new tiled group (dragged or
Tile windows on screen), are now pushed rather than moved to the nearest
free place (`plane_push.h`). The pusher is swept from where it was to where
it goes; a window leaves by the face that meets it (the axis that comes into
contact last), only until a gap clear. One already under the pusher leaves
the shortest way out, vertical travel weighted 1.25. A pushed window pushes
what lies in its path only once the space between them is used up, keeping
the gap or any smaller offset they had, so rows shift as rows, order is kept
and stacks move together; split groups are pushed as one block. The old
nearest-free rule could send a covered window over the block or past its
neighbours, so it travelled through other windows on the way.

Validation: `make test` passes, including `plane_push_test` (row shoves,
face direction, shortest way out, stacks, nothing clear moves, and 400
random 24-window scenes: nothing left in the pusher's way, no two windows
that were apart overlapping after). A scratch stress run of 20,000 random
scenes of up to 40 windows, gaps 0/6/12, growing and appearing pushers,
found no failure. Runtime tests cover fit to screen at 100% and zoomed out,
a split group pushed as one block that is still a group after, and a tile
whose covered window shoves its neighbour and is restored by a refusal.
Live on the installed build (10 windows): fit to screen on a window docked
beside a row filled the screen in view, shoved the row left with each
window a gap from the next, nudged a window 8 points below down by 4 to
restore the gap, left the rest alone, with 0 move failures; Undo restored
every window and the camera exactly. Command-Shift-Return was not pressed
live (only the named action); the binding is covered by `tana_config_test`.
