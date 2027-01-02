> Historical Tana measurements. Re-run benchmarks and live measurements before making Tana2D performance claims.

# Performance and animation verification

The optimization constraint is unchanged behavior: keep the dynamic strip,
animations, live overview content, geometry, gestures, stacking, and recovery.
No frame-rate limit, shorter animation, static screenshot, or removal of visual
effects was used as a speedup.

## Tana2D 0.7.0 with many windows

The renderer reads visible native frames in a single background request. It
waits up to 1 ms before deferring to completion and rejects stale results.
Window ordering checks run off the event loop. A newer desktop listing takes
precedence over a late result. Input gets priority over layout saves and
reconciliation, with a 250 ms bound on deferral. A pan prepares windows up
to three frames ahead in the direction of travel, capped at 240 points.
During motion, the manager limits detailed label work and restores it at rest.
A spatial index narrows snapping candidates. Fast passes avoid magnetic docking.

On the development Mac on 2026-12-17, `make bench` completed 10,000 sparse
snap proposals over 256 peers in 147.93 ms. The tile benchmark completed
50,000 preview iterations in 15.015 ms and 50,000 held-snap iterations in
15.336 ms. These are isolated routines. Overall frame delivery also depends
on macOS, the helper, display configuration and application response times.

For live measurements, run `tana2d -m strip pacing` after using the desktop.
Check late ticks, dropped frames, the slowest section and the event counts.
A development run with 28 windows still saw an occasional 109 ms frame
during navigation. An idle session gives little information about dragging.

## Measured CPU work

Run `make bench` on macOS with the Xcode command-line tools. The benchmark uses
an optimized build and reports the median of five runs. These measurements
compare CPU routines, not end-to-end latency or compositor frame delivery.

Measured on the development Mac on 2026-10-12:

| Workload | Reference | Optimized | Ratio |
| --- | ---: | ---: | ---: |
| 300,000 standard easing evaluations | 91.358 ms | 1.531 ms | 59.67× |
| 16 independent columns, repeated layouts | 5.943 ms | 2.752 ms | 2.16× |
| 64 independent columns, repeated layouts | 18.030 ms | 2.820 ms | 6.39× |
| 256 independent columns, repeated layouts | 74.001 ms | 3.183 ms | 23.25× |
| 1,024 independent columns, repeated layouts | 257.158 ms | 3.118 ms | 82.48× |

Layout workloads process approximately 200,000 items in total per run. The large
counts are scaling tests, not a claim about typical desktop window counts.
Small strips retain the simpler allocation-free layout. The indexed layout
includes allocation cost in the timing and falls back if allocation fails.

The fixed easing curve uses bounded Newton inversion instead of 56 bisection
steps. Its output matches the reference within 1e-12 in dense and randomized
checks. Arbitrary curves retain the general evaluator. Indexed layout matches
the scan implementation exactly across randomized columns, interleaved rows,
invalid weights, extreme dimensions, and invalid identities.

Small helper writes now attempt the nonblocking send before polling. The
transport regression verifies zero readiness polls on a writable socket and
bounded timeout under backpressure, alongside partial reads, EOF/ACK, fragmented
handshakes, and descriptor cleanup.

## Review passes

1. **Math and transport:** optimized fixed-curve inversion, indexed larger
   column layouts, and removed the redundant writable-socket readiness poll.
2. **Animation and repeated work:** added the missing interactive transitions;
   eliminated duplicate display-bound reads within layout/preview operations,
   redundant enhanced-UI guards around AX frame calls, and preview path/region
   allocation when only opacity is changing.
3. **Dynamic scrolling:** corrected movement-notification invalidation that
   turned pans into resizes; preserved each window's last submitted viewport
   offset when retargeting; grouped pan moves for compositor submission. The
   production renderer passes 80 simulated gesture frames with delayed
   notifications and zero AX resize calls. The user confirmed smooth physical
   scrolling on the installed correction.
4. **Final review:** checked rendering, retargeting, gestures, reconciliation,
   overview, transport, persistence, and rename compatibility. No further
   actionable speedup was found that had evidence of benefit while preserving
   the current behavior. This is a bounded review result, not a proof that the
   application cannot be optimized further.

## Evidence and remaining limits

`make test` includes the production layout, renderer, floating transitions, and
close behavior against deterministic OS stubs under ASan/UBSan. It covers dynamic
stack changes, late movement notifications, resize reversals, new windows,
helper failure, canceled transitions, and refused closes.

`tests/live_animation_check.py` observed five intermediate WindowServer frames
for each fixture float/fill/restore/retile transition and exact restoration.
`tests/live_overview_check.py` passed transform, grid, border, and cancellation
checks. Physical scrolling was confirmed by the user. Screenshot inspection of
the new overview highlight was blocked by a local ScreenCaptureKit error.

Accessibility sizing remains application-dependent and can stall the serialized
renderer; CPU microbenchmarks do not remove that platform constraint. The
manager releases compositor suppression before any AX sizing call. Performance
with unresponsive applications, multiple displays, wake, and Dock restart still
requires separate live acceptance testing.

## Frame pacing pass (2026-10-12)

The earlier passes measured how long a frame takes to compute. That number was
already small and did not explain a swipe that sometimes lagged, so this pass
measured pacing instead: when frames are drawn, what delays them, and how
evenly the strip advances. `strip pacing` reports tick latency, dropped frames
and the cost of every event-loop handler; `strip frame-log` returns the camera
position of recent frames next to the swipe reports that drove them. Each frame
is `[time, x, tick ms, latency ms, y, zoom]`; the last two show pinch pacing.
`pacing-reset` clears both.

All figures are from the development Mac (60 Hz built-in display) with the
user's own windows, driven by synthetic three-finger swipes posted as Dock
gesture events with accurate timestamps. Physical swipes were not measured.

| Finding | Before | After |
| --- | --- | --- |
| Per-frame step of a steady held swipe, standard deviation over mean, reports every 11 ms | 0.33 | 0.10 |
| Same, reports every 13.5 ms | 0.34 | 0.10 |
| Housekeeping sweep on the frame thread during a swipe | 2 to 3 ms, ten times a second, up to 10 ms | does not run while frames are drawn |
| Housekeeping sweep with the desktop at rest | about 3% of one core | twice a second |
| Frame thread scheduling priority | 31 (default) | 46 (user-interactive) |
| Stall when focus follows a swipe | 8 to 16 ms | 5 to 9 ms |
| Overview opening, frames over 8 ms of about 310 | 40 to 58 | 1 to 11 |

What changed:

- **Held swipes are drawn where the fingers are at the frame.** Finger reports
  and display refreshes are not in step, so a frame followed one report, two,
  or none, and a steady swipe advanced 16, 48, 16, 48 points. Each frame now
  carries the strip on from a line fitted through the last 50 ms of reports,
  for at most 12 ms past the newest. Speeds are measured between the reports'
  own timestamps rather than the times this process got to them. The overview
  gesture is resampled the same way.
- **The frame thread runs at user-interactive priority** and the process opts
  out of App Nap.
- **Helper commands of a frame are handed over together and awaited once.**
  Eight sequential moves cost a median 0.82 ms against the live helper; the
  same eight pipelined cost 0.38 ms. An overview frame sends two per card.
- **The housekeeping sweep waits while frames are drawn**, runs at 10 Hz for a
  second afterwards (when a correction can be needed) and at 2 Hz at rest.
  WindowServer already reports ordering changes as they happen.
- **Blocking Accessibility round trips left the frame thread.** A window's
  title is fetched when something asks for it, not on every title change, and
  an activation Tana requested no longer asks the application which window it
  focused.
- **The usable-screen rectangle is cached** until the display, Dock or menu bar
  reports a change, and is never refreshed mid-swipe.
- **Saving the layout writes on its own queue**, not at the end of every glide.
- **The overview's scrim is faded by the helper on its own clock.** Setting the
  blurred window's opacity from this process every frame, to follow the
  fingers, was the cause of nearly all slow overview frames: with the scrim
  disabled the same test showed none. The scrim now fades in once when the
  overview opens and out when it closes; it no longer tracks the fingers.
  The outline and captions are drawn at the cards' resting places and shown as
  the cards arrive, instead of being redrawn under every frame of the flight.
- **Opening the overview no longer waits for the main thread** to raise the
  overlay, and the overlay's windows are built at startup.
- **The frame clock stops while a native fullscreen Space is in front**, and
  the idle fallback timer runs at 10 Hz instead of 60 Hz.

Not improved: each card of the overview still costs two helper commands per
frame, each of which is three WindowServer round trips inside Dock. Removing
that needs a new helper opcode and a reinstall of the scripting addition.

## Border, hover and sweep pass (2026-10-18)

Measured on the development Mac (60 Hz) with `tests/live_performance.py` and a
fixture variant whose twelve windows all differ in size, plus a scripted sweep
of the pointer across nine visible fixture windows at 120 Hz (three runs each).
Physical trackpad and mouse input were not measured.

| Finding | Before | After |
| --- | --- | --- |
| Slowest frame when focus moves between equal-size windows | 35 to 38 ms | 0.3 to 0.4 ms |
| Border work on the frame thread when focus moves to a new size | 7 ms paint plus a ~30 ms update-suspended, synchronous helper batch | 0.02 to 2 ms; the paint (25 to 140 ms of WindowServer waits) runs on its own queue |
| Pointer-move handling during a fast sweep, mean per event | 2.6 to 4.5 ms | 0.8 ms (after the first sweep) |
| Event-loop stalls over 2 ms per sweep | 144 to 184 | 16 to 23 (after the first sweep) |
| Settled-window bounds check in the housekeeping sweep, 28 windows | 6.8 ms (two round trips each) | one 0.5 ms query plus the order check |

What changed:

- **The outline is a cache of rings.** Three rings of four strip surfaces are
  kept, each drawn for one size; focus returning to a size already drawn
  paints nothing. A new size is painted on a background queue into a ring
  that is not on screen, while the ring on screen is stretched to the new
  window as it already was through a zoom. Finishing a paint waits for
  WindowServer to take the surface (`SLSConnectionSynchronizeSLSCATransaction`
  under `CGContextEndTransparencyLayer`), which is what made focus changes and
  fast hovering drop frames.
- **Rings swap by alpha inside the frame's helper transaction** when the
  helper supports it (0.5.7). Before, a repaint suspended screen updates and
  waited for the helper's reply. Older helpers keep the ordered swap.
  `strip profile` reports `border_atomic`.
- **The popup focus guard reads on-screen windows with one batched query**
  instead of a description dictionary per window, and keeps a negative answer
  for one frame. It ran on most pointer moves that crossed into another window.
- **The housekeeping sweep reads settled windows' bounds in one query**; the
  batched bounds equal `SLSGetWindowBounds` for transformed windows too.

The first sweep after a restart still shows the old pointer-move cost while
caches and surfaces warm up. With JankyBorders (`borders`) running, Tana2D
enumerates the whole window list every half second to keep its outlines
hidden; on the development Mac `borders` has since been stopped and removed
from login.

## Pinch, multi-app hover and drag pass (2026-10-18)

Same machine and method. The pinch was replayed as 120 Hz magnification
events; hover swept the pointer across twelve fixture windows owned by four
different applications; drags were held title-bar drags at 100%.

| Finding | Before | After |
| --- | --- | --- |
| First frames of a pinch out of 100% | jumped ~7% past the fingers, then stood still for 2-5 frames (frame gaps up to 90 ms) | follows the fingers from the first frame |
| Application switch while hover crosses apps, per switch | 7 to 10 ms | 0.05 to 0.2 ms |
| Window-focused handling per hover handoff | 1.7 to 2.7 ms | 0.02 to 0.4 ms |
| Dropped frames per multi-app sweep | 7 to 22 | 0 to 1 |
| Frame tick during a 100% title-bar drag, mean | 5.6 ms | 1.5 to 2.9 ms |
| Tana2D CPU at rest | | 0.5% of a core |

What changed:

- **A gesture's speed is read from three reports spread over 20 ms.** The
  first reports of a pinch or swipe often arrive within a millisecond of each
  other; a line through two of them read as a huge speed, so the first frame
  was drawn far ahead and the next ones waited for the fingers to catch up.
  Pinch sensitivity is now `pinchGain` (default 1.35).
- **Popup guard over our own WindowServer connection.** The public
  on-screen window list looked up the server's port on every call.
- **Focus handoffs Tana2D asked for skip the "did the old window close?"
  round trip**, and a window's layer is not set again within two seconds of
  setting it, which waited for Dock's reply on every focus change.
- **Displayed frames come from one batched query** (`SLSWindowIteratorGet-
  ScreenRect`, equal to CGWindowList's bounds for transformed windows), and a
  drag reads native and displayed bounds together.
- **At 100%, native placement reads every window's bounds once per frame**
  rather than up to three times; a settled window already in place is not
  measured again.
- **Smaller ones:** the visible-Space check is cached until a Space or
  display change; the hidden camera panel is not relabelled on every percent
  of a pinch; the Dock badge poll asks LaunchServices about each process once.

## Focus intent, overlay, helper and drag pass (2026-10-19)

Same machine. CPU is summed over every process during the run; hover used
four fixture applications; the helper is 0.5.8.

| Finding | Before | After |
| --- | --- | --- |
| Application switches, fast sweep across 12 windows (3 s) | 24 to 25 | 0 to 5 |
| Application switches, quick back-and-forth between two windows (3 s) | 20 | 1 to 2 |
| WindowServer during that sweep | 68 to 70% | 17 to 30% |
| BiomeAgent / WindowManager / MenuBarAgent during it | 29% / 21% / 15% | 5% / under 5% / 5% |
| Pointer parked on a window until it has focus | immediate | 16 to 22 ms median, 47 ms worst |
| Frame tick during a 100% title-bar drag, worst | 25 to 35 ms (first drag after launch up to 500 ms once) | 11 to 18 ms, no dropped frames |

What changed:

- **Hover focus follows intent** (`hwm_focus_intent_sample`). Every focus
  change activates an application, and macOS reacts system-wide: both
  windows redraw, WindowServer and Dock switch the front application, and
  the menu bar, usage logging and window services all run. Focus now moves
  once the pointer slows below 450 points a second over a window (speed
  along its path, so a reversal is not mistaken for a stop), stops (looked
  at again 40 ms after the last movement), or stays 0.8 s; and at most once
  every 150 ms. Pending focus (camera rest, landing windows) waits the same way.
- **The feedback overlay leaves the screen when it shows nothing.** It is a
  full-screen panel above every window; ordered in while empty it cost a
  full-screen composite whenever anything beneath redrew.
- **The snap preview paints off the frame thread** into the one of two
  surfaces not on screen, like the outline.
- **The helper reads every record's native bounds in one query** (0.5.8)
  instead of one synchronous request per moving window per frame.
- **At 100% a drag no longer waits for Dock's reply every frame**: only the
  renderer's own projections are settled before native placement. A drag's
  frame does not sample the surface again right after its pointer event did.
- **Pinch:** the lead is dropped within a frame when the fingers lift.
- **JankyBorders discovery** reads only on-screen windows of the `borders`
  process, in one query.

Checked and left alone: windows parked off screen by a transform report
themselves occluded to their applications (so they throttle); Tana2D's
outline made no measurable difference to WindowServer (42.7% with it on or
off); panning at 100% with native placement cost the same as at 60%.
WindowServer's remaining load at rest comes from the applications on screen.

## Pan and pinch under load (2026-10-19)

Read from the code and the live counters of the installed build (`strip
pacing` and `strip profile` after an ordinary session); nothing here was
measured under a loaded CPU, which is where the user feels it. The counters
showed the batch release, the hand-over of a frame to Dock's helper, peaking
at 18.8 ms, and the housekeeping event running ten times a second on the
frame thread throughout a gesture, each time waiting for Dock's reply first.

What changed:

- **A frame no longer waits for Dock to acknowledge the previous one.** The
  tick settled on the previous frame's reply before it began, so every frame
  was tied to when Dock's helper thread got the CPU; under load that wait was
  most of a refresh and the tick missed its vsync. Two frames may now be
  awaiting their reply at once; replies that have arrived are read without
  waiting (`hwm_sa_ready`). With two outstanding the next frame is not queued
  up behind them: its records are carried into the following frame, a newer
  record for a window replacing the carried one, so when the helper catches
  up it applies where the windows are now rather than a backlog. Anything
  that reads geometry (`scripting_addition_settle`, `hwm_batch_settle`, any
  ordinary command) still waits for every reply and applies carried records
  first. `tests/test_sa_batch_barrier.py` covers the in-flight limit, the
  carry and merge, and a refused frame surfacing at the next end.
- **Ticks of a held pan or pinch do not settle at all**, unless something is
  pointer-owned (a drag, a resize, an edge); the renderer settles itself at
  the two places a frame reads geometry, an application's own move or
  resize. The housekeeping sweep settles only once it has decided to ask
  WindowServer anything, and a title change, which reads no geometry, never
  does.
- **The prediction horizon follows the display.** A frame is shown at the
  vsync the clock named, a whole refresh after the tick. The fixed 12 ms
  horizon covered that on a 120 Hz panel but left a 60 Hz panel's frames
  drawn for a moment 5 to 10 ms before they appeared, so the strip trailed
  the fingers by that much. The horizon is now one refresh plus 4 ms, between
  12 and 22 ms (`hwm_held_lead_max`), for the pan, the pinch and the overview
  gesture alike.
- **Dock's helper thread runs at user-interactive priority** (helper 0.5.9).
  It applies every frame, and at the default priority a busy CPU ran it
  late with the frames queued behind it. The multitouch callback thread,
  which delivers every pan report, is raised the same way: at the default
  priority its reports arrived late and bunched, which the pan's speed
  estimate read as steps.

Not changed: each frame still opens a new connection to the helper; the
connect itself does not wait for the helper, so a persistent connection
would save only the accept wake-up.

## Pinch from the contacts (2026-10-19)

The pinch no longer comes from the system's gesture recogniser. That
recogniser reports a magnify only when the two fingers move against each
other; a natural pinch, with the thumb resting or both fingers drifting the
same way as they part, it reported as a scroll, and the plane did not zoom.
The zoom is now the change in the two fingers' separation, read from the raw
contacts the three-finger pan already uses (`plane_pinch.h`), which a shared
drift does not touch. A pair is undecided until its separation has changed
by about 2 mm with little shared travel, or by about 3 mm while still at
least a third of that travel; it then zooms, catching up on the change so
far. A pair that travels 3 mm with its separation steady is a scroll until
it lifts. While the contacts zoom, the recogniser's scroll stream for the
same fingers (and its momentum) is dropped, and its magnify events are
ignored while two fingers are down; a replayed magnify with no fingers down
still zooms, so the live tests are unchanged. Pinch reports now reach the
loop at the trackpad's report rate with the device clock mapped as the pan's
is, rather than through the recogniser's start-up hysteresis.

## Pinch or scroll (2026-10-19)

Two complaints with the contact pinch above: a two-finger scroll in an
application sometimes turned into a zoom part-way, and a pinch had to be
close to anti-parallel to zoom at all. Both came from the way a pair was
decided. A scroll was only latched once it had travelled 3 mm with the
separation within 30% of that, so a scroll whose fingers parted a little
more than that stayed undecided and zoomed as soon as the spread reached
3 mm, however far along it was. And fingers settling as they land shift the
pair a millimetre or two with no spread, which was enough to latch the pair
as a scroll before the pinch had started; the pinch then did nothing until
the fingers lifted.

A pair is now decided once, when its spread (change in separation) and
travel (movement of the midpoint) together reach about 3 mm: a zoom if the
spread is at least half the travel, otherwise a scroll, and either holds
until the fingers lift. A spread of 1.6 mm with little travel still zooms
at once. A thumb that rests, or drifts along at a third of the index
finger's speed, is a zoom; fingers that part at under half the speed they
scroll at are a scroll. While a pair is undecided, fingers that hold still
within 0.16 mm for 100 ms are measured afresh from where they rest, so the
landing settle and any pause before the gesture do not count. The unit
test (`plane_pinch_test`) covers the settle, the rest, the drifting thumb
and a diverging scroll.

When the zoom engages after the application has already received the
scroll's first events, the first dropped event is turned into the gesture's
end with no movement rather than dropped outright, so the application does
not wait for an end that never comes.

## Scroll read as a pinch (2026-10-19, later)

A two-finger scroll in an application still zoomed the plane now and then.
The pair was judged on its motion since the rest as a whole, so anything
that parted the fingers early stayed in the ratio: a scroll in which one
finger sets off a few millimetres before the other is, until the second
finger moves, exactly a thumb-anchored pinch (along the fingers' own line,
as in a horizontal scroll, 2 mm of lead is a spread of 2 mm against 1 mm
of travel), and a fingertip whose contact grows as it lands shifts a
millimetre or two along that line. Either reached the decision point with
the spread at half the travel and zoomed, swallowing the scroll.

Three changes in `plane_pinch.h`, with the thresholds unchanged:

- **Recent motion must agree.** The spread has to be at least half the
  travel over the latest 1.6 mm of motion (or the latter half of it, when
  there is less) as well as since the rest. Once the trailing finger catches
  up the recent motion is all travel, and the pair stops reading as a pinch.
- **Confirmation.** The pair zooms only after it has read as a pinch for
  40 ms without a break. A scroll's lead is over within that; a pinch goes
  on. Fingers moving against each other, each by at least a quarter of the
  spread, cannot be a scroll's lead, so that pair keeps the early 1.6 mm
  path and confirms in 20 ms.
- **Catch-up paid out.** The spread accrued before the pair engaged used to
  arrive in one step, which with the confirmation would have been a jump of
  ×1.3-1.6 at ordinary pinch speeds. It is now paid out over 60 ms on top of
  the fingers' own motion; a lift mid-way drops what is left.

A pair is latched as a scroll when it reaches the decision point reading
as a scroll both overall and recently; an ambiguous pair stays undecided,
scrolling the application, until the motion settles it. What this costs a
pinch, at 125 Hz, from a sweep of the recogniser (`first step` is the first
frame's zoom, after the payout):

| Pattern | 2 cm/s | 5 cm/s | 10 cm/s | 20 cm/s |
|---|---|---|---|---|
| Fingers against each other | 2.1 mm, 104 ms | 2.8 mm, 56 ms | 4.0 mm, 40 ms | 6.4 mm, 32 ms |
| Thumb resting | 3.7 mm, 184 ms | 5.2 mm, 104 ms | 7.2 mm, 72 ms | 11 mm, 56 ms |
| Thumb drifting along at a third | 2.7 mm, 272 ms | 3.6 mm, 144 ms | 4.4 mm, 88 ms | 6.4 mm, 64 ms |

The unit test adds a leading finger in a fast, a slow and a diagonal
scroll, a landing shift, a closing pinch, a pinch that stops before its
confirmation (it still zooms) and the payout.

### Second pass

Scrolls still zoomed now and then. Three more changes:

- **Share raised to 1.** The spread must at least match the travel, overall
  and recently. A thumb that rests, or drifts along at under a third of the
  index finger's speed, still zooms; two fingers moving the same way at
  different speeds (one at twice the other's: share 0.63) are now a scroll.
- **Confirmation 60 ms** (30 ms for fingers moving against each other),
  and each finger must move at least 30% of the spread to count as against
  the other.
- **The system's recogniser as a shortcut.** macOS reports a magnify only
  when the fingers move against each other, which a scroll never does. A
  magnify event arriving while a pair is undecided (`hwm_contact_pinch_system`)
  makes the contacts zoom on the next frame, with no confirmation, so a
  clean pinch is as quick as it ever was. A pair already latched as a scroll
  ignores it.

Each decision is logged with the distances involved, never the positions:
`/usr/bin/log show --last 10m --predicate 'process == "tana2d" AND
eventMessage CONTAINS "pinch"'` lists `zoom` and `scroll` lines with the
spread, travel, recent spread and travel in millimetres and which tests
passed, so the next complaint can be read against the actual gesture.

Cost to a pinch the system does not report, at 125 Hz:

| Pattern | 2 cm/s | 5 cm/s | 10 cm/s | 20 cm/s |
|---|---|---|---|---|
| Fingers against each other | 2.2 mm, 112 ms | 3.2 mm, 64 ms | 4.8 mm, 48 ms | 8.0 mm, 40 ms |
| Thumb resting | 4.2 mm, 208 ms | 6.4 mm, 128 ms | 9.6 mm, 96 ms | 16 mm, 80 ms |
| Thumb drifting along at a quarter | 3.3 mm, 272 ms | 4.6 mm, 152 ms | 6.7 mm, 112 ms | 11 mm, 88 ms |

## WindowServer pass (2026-10-19)

The question this pass answered: why WindowServer sits at 30-40% while the
plane pans, and what would bring it under 5%. Measured on the development
Mac (M5, macOS 27.2 beta, 2560x1664 panel in the 1710x1112 scaled mode,
60 Hz) with `top` sampling WindowServer once a second, pans driven as
`strip pan` glides every 0.27 s, and a standalone microbenchmark
(`wsbench`, not part of the tree) that creates its own CGS windows and sends
one WindowServer operation per window per frame. Samples taken while the
display was asleep read 1-3% for everything and were discarded; the display
sleeps after about twenty idle minutes and the lock is immediate, so a
measuring session needs `caffeinate -d`.

| Scenario, display on | WindowServer |
| --- | ---: |
| Camera on an empty plane region, nothing moving | 1% |
| 12 fixture windows on screen at rest, any zoom | 2% |
| One 400x300 CGS window moved per frame, nothing else on screen | 16-21% |
| One screen-sized window moved per frame | 24% |
| 12 windows moved per frame: move, transform or locked bounds, shadows on or off | 22-30% |
| One window repainting at 10 Hz, no motion | 7% |
| One window repainting at 60 Hz, no motion | 18% |
| Tana2D pan, 12 fixtures, 100% (native-ride records) | 22% |
| Tana2D pan, 12 fixtures, 70% (locked-bounds records) | 22-28% |
| Tana2D pan, the user's real windows, 100%, 90% and 56% | 22-27% |
| The user's real windows at rest, any one of them alone on screen | 10-12% |

What it means:

- **The cost is per composited frame, not per window.** WindowServer spends
  3-6 ms of CPU on every frame in which anything on screen changed. At 60
  frames a second that is 16-24% before the plane moves a single window, and
  the same whether one tiny window or twelve move. Shadows, the choice of
  move versus transform versus locked bounds, the three operations the
  native-ride record sends, and zoom scale made no measurable difference.
- **Each additional window moved per frame adds about 0.55%.** A pan of
  three visible windows plus the four strips of the focus ring costs some 4%
  on top of the floor.
- **The floor is a property of this Mac and OS, not of Tana2D.** Reduce
  Transparency changed nothing (18.6% against 19.3%). Stopping sketchybar
  and its 17 bar windows changed nothing (16.2% against 16.4%). The native
  1280x832 (2x) display mode was worse, 30% for one moving window; Apple's
  default 1470x956 scaled mode read 21%; the 1710x1112 mode in use is the
  cheapest of the three.
- **Rest costs come from the applications.** Twelve static fixture windows
  cost nothing at rest; any one of the user's real windows alone on screen
  held WindowServer at 10-12%, which is the compositor following that
  application's own repaints or CoreAnimation animations. Earlier in the
  session, with a terminal animating a spinner and all five windows visible
  zoomed out, rest read 37%.

Consequences for the 5% target: at 60 frames a second the compositor floor
alone is three to four times that figure, so no change inside Tana2D can
bring a pan under 5% on this machine. What the pass changed is the one
WindowServer round trip per frame that could go: a frame of native moves and
alphas (a pan at 100%) no longer asks WindowServer for every window's bounds
first (helper 0.5.10); only scaled records need the native size. Folding the
focus ring's four strips into one surface would save another 1.5% but
reintroduces the window-sized repaint and reshape cost that the strips were
introduced to avoid, and was not done.

## Idle, pan and input-latency pass (2026-11-07)

Measured on the development Mac (M5 MacBook Air, macOS 27.2, 60 Hz) against
the user's own windows, with Instruments' Time Profiler attached to the
installed app (`xcrun xctrace record --template 'Time Profiler' --attach`),
which counts only time on the CPU; `sample` also counts time spent waiting.
Pans were 30 `strip pan` glides of ±160/±60 points, 0.27 s apart, at 100% from
the same camera position. These are single runs on a live desktop: the window
set changed a little between them, and a terminal spinner was running.

| Finding | Before | After |
| --- | --- | --- |
| Tana2D CPU during the scripted pan | 1.31% | 0.97% |
| Time Profiler samples per frame drawn | 0.40 | 0.30 |
| Main-thread samples during the pan (11 s) | 33 | 6 |
| Dock CPU during the pan | 0.79% | 0.62% |
| Housekeeping event at rest, mean | 0.84 ms | 0.14 ms |
| Tana2D CPU at rest | 0.2% | 0.1% |
| Context switches at rest | ~75/s | ~50/s |

What changed:

- **The event tap no longer waits on applications.** Move, resize and title
  notifications name an element, and the window id was asked of the
  application synchronously, on the main thread that also runs the event tap
  every key and pointer event on the system passes through. At 100% every
  window the plane carries reports a move on every frame of a pan; one slow
  application stalled all input for up to the 1 s Accessibility timeout. The
  id is now remembered per element for a second (dropped when the element is
  destroyed), and an unknown element is asked about on a serial queue chosen
  by process. Window focus keeps its synchronous lookup, since its order
  against other events matters.
- **A frame's reply from the helper is read in one syscall.** Checking
  readiness, waiting and reading took two `poll`s and a `recv`; a reply that
  has arrived (by the next frame it nearly always has) is now read with one
  non-blocking `recv`, and the connection no longer reads back flags a new
  socket does not have. Per frame the transport measured 37.5 µs before and
  32.5 µs after in a standalone benchmark.
- **The housekeeping sweep asks about fewer windows.** Every window was asked
  whether it was ordered in (two WindowServer round trips each, twice a
  second). WindowServer's list of the plane's Space, which the sweep already
  reads, holds only ordered-in windows (checked live: 25 listed, all ordered
  in; the 5 more listed with ordered-out windows included were all ordered
  out). Only windows missing from it are asked.
- **Hover reads the visible frame from a cache.** `NSScreen.visibleFrame`
  decodes a WindowServer reply on every call (17 to 29 µs), and hover asked on
  every pointer move; in an idle profile with some pointer movement it was 12
  of the 14 hover samples. It is kept like the usable screen rectangle: until
  a display, Dock or menu-bar event, or for two seconds.
- **The menu-bar backdrop fades in its own layer.** Its window alpha was
  animated by AppKit on its own threads, a WindowServer transaction a frame,
  each time a window passed under the menu bar. The render server now animates
  the backdrop layer's opacity, with the same linear 0.15 s fade. Faded out,
  the panel stays ordered in, invisible, for two seconds, so the next window
  to arrive does not order it in again; its filters are rebuilt only when the
  menu bar's appearance changes.

Pan speed follows the zoom (see the README): 1.55 times the fingers' travel at
100%, 1.17 at 50%, 0.89 at 25%, times `swipeGain`; workspace scrolls follow the
same curve from 1.25.

Not changed: an attention outline (an application with a new Dock badge that
does not have focus) breathes at display rate for as long as it is shown. A
standalone breathing outline took WindowServer from 11-17% to 30% at rest;
capped at 30 fps it read 24%. Capping it would change the animation's frame
rate, so it was left as it is.

### Kept-open helper connection (helper 0.5.12, 2026-11-08)

Each frame was a new connection to the Dock helper: connect, accept, send,
reply, and a close on both sides. A helper reporting
`OSAX_ATTRIB_PLANE_STREAM` now keeps one connection open per manager thread
after a `SA_OPCODE_PLANE_STREAM` hello. Plane and input-shape packets go over
it, each answered with one byte as before. Ordinary commands still use a
connection each. The helper serves kept-open connections on its one existing
thread, polling them with the listening socket, so no two commands run at once
in Dock. A packet already written to one goes before any connection made after
it. Anything that cannot be answered with one byte is refused there and not
run. At most eight are kept; a further hello is refused and that thread uses a
connection per frame, asking again after a second. A reply that never comes
closes the connection, so a late reply is never read as a later frame's. A
Dock restart closes it too, and the next frame opens a new one. Every accepted
socket now sets `SO_NOSIGPIPE`: replying to a manager that had already given
up raised SIGPIPE in Dock (`tests/test_sa_stream_server.py` died of it
without the flag).

Transport alone, against the live helper, the same refused packet 3000 times
1 ms apart: Tana2D 49 → 26 µs of CPU per packet, Dock 37 → 23 µs, round trip
median 70 → 39 µs (p99 92 → 58 µs). In the app, 60 pan glides at 100%
(17.7 s, about 1050 frames), three runs each, measured just after launch with
CPU from `proc_pid_rusage`, same windows and camera:

| | Connection per frame | Kept open |
| --- | --- | --- |
| Tana2D CPU during the pan | 1.50-1.57% | 1.18-1.19% |
| Dock CPU during the pan | 1.00-1.04% | 0.93-0.95% |

These runs used a different window set from the table above, and more
precise CPU counters, so their absolute numbers are not comparable with it.
Restarting Dock mid-session reopened the connection with no failed moves or
dropped frames, and left no extra sockets open in the manager.

## Smoothness and stall pass (2026-11-12)

Measured on the development Mac (macOS 27.2, 60 Hz), on the user's windows.
Pans are the scripted 100% glides from the 2026-11-07 pass (`strip pan` ±160/±60,
0.27 s apart). Stalls are from `strip pacing`, which now names the slowest
part of an event (see "Naming stalls" below).

### The hop at the end of a pan

At 100% a window rides on WindowServer moves while the camera moves and is
placed through Accessibility at whole points once it rests. Every one of the
user's windows had a world position ending in .5. While riding, they moved on
the display's half-point pixel grid; at rest they were put on `round(world)`.
So about 0.1 s after a pan stopped, every window hopped one point (seen live:
860 then 861). The renderer now moves a scale-1 window by the same whole-point
offset during motion that it rests at, phased in while a zoom lands on 100%.
After the change, glides end on the frame they rest at (16, 17, 18, 19: no
late step). `tests/strip_runtime_test.m` has a half-point case that fails
without it.

### Held three-finger pans

The camera of a held pan is where the fingers are plus a lead, predicted from
a straight line through the last 50 ms of trackpad reports. Replaying pans
through that code showed three kinds of step the eye reads as judder:

- when the fingers stopped, the prediction ran on and then snapped back about
  15 points in one frame;
- sensor noise near a stop gave several small back-steps;
- the first frames of a pan jumped double.

`hwm_pan_present` (src/plane_pan_resample.h) now sits between the prediction
and the camera:

- The camera only moves the way the fingers are going.
- A correction against that direction is carried, and paid back at a third of
  the fingers' travel.
- A resting hand holds still (steps of 0.6 point or less).
- The lead is trusted only from a fit of four or more reports over at least
  20 ms.

`tests/plane_pan_resample_test.c` replays a stop, a cruise, a resting hand, a
turn back and an uneven hand at 90 and 120 Hz report rates; it fails with the
old pass-through. This is checked offline only: no tool here can produce
three-finger input.

### Menu focus check without Accessibility

Focus that follows a gesture is held back while a menu is open. The check
asked each tracked menu for its role, its window and whether that window was
ordered in: two Accessibility round trips a menu, each allowed 0.1 s, on the
thread that draws frames. The user's session had a 498 ms stall with the
pointer moving during motion. The check now reads only the process
(`AXUIElementGetPid`, which is local, and `kill(pid, 0)`) and one WindowServer
window list, cached for 0.25 s. `tests/menu_focus_guard_test.m` checks one
window list per check and that a missed close is cleared.

### Window open and close

The user's own session recorded WINDOW_CREATED at up to 687 ms (one stall of
320 ms during motion) and WINDOW_DESTROYED at up to 949 ms, 147 ms on average.
A probe app whose main thread sleeps for 400 ms after showing or closing its
window reproduced both:

| Worst event, 3 runs | Before | Where | After |
| --- | --- | --- | --- |
| Opening, app busy | 429 ms | 427 ms in `ax_window_id` | 22 ms, 21 of them adding notifications |
| Closing, app busy | 402 ms | 402 ms in `window_unobserve` | 14 ms, 12 of them `window_release` |
| Opening, app idle | 24 ms | `window_create`, about 11 round trips | 2 to 16 ms |

- **The new window's id is asked off the frame thread.** It is asked on the
  per-application serial queue that already answers move and resize
  notifications, and `WINDOW_CREATED` carries the answer.
- **A new window's attributes are read in one round trip.** Position, size,
  role, subrole, title, parent, modal, minimized and fullscreen now come from
  one `AXUIElementCopyMultipleAttributeValues` call. The two settable checks
  remain, and are skipped when that read timed out. Against the 14 windows
  open at the time, the old reads and the batched read gave identical
  answers; per window, 0.8 to 1.8 ms before and 0.27 ms batched.
- **A closed window's notifications are removed with a 10 ms timeout.**
  Tested directly, a destroyed window's element answers every removal with
  `kAXErrorInvalidUIElement`, even from an idle application (0.6 ms). Only
  the first removal waits for the application, so the removals need nothing
  from it. A per-element timeout does bound `AXObserverRemoveNotification`. A
  window whose application does not answer in time is parked, not freed: its
  registrations name it as their context. Its `id_ptr` is cleared, so a late
  notification is ignored as a queued one is, and the removal is asked again
  at the next release, or the window is freed once its process has gone.
- **A new window is admitted once its application has settled it, without
  asking on the frame thread.** 20 ms after the announcement, the
  application is asked on its own queue whether the window is modal. A
  prompt answer (under 4 ms) means its main thread is idle and has run the
  setup it had queued. A slow one waits another 20 ms, up to ten times.
  `WINDOW_ADMIT` now costs 2 to 5 ms on the frame thread, all of it placing
  the tile. Opening to tile took 6 to 26 ms, against 30 to 49 ms with the
  50 ms hold this replaced. See VERIFICATION.md, 2026-11-12.

Still synchronous on the frame thread: adding a new window's three
notifications, `application_observe` at launch (36 to 53 ms for the probe),
asking which window an application has focused, and the fullscreen probe.

After these changes, 40 scripted pan glides (730 frames) dropped no frame;
the slowest named part of any frame was the state save, at 1 ms.

### Naming stalls

`EVENT_SECTION(name, ...)` (vendor/yabai/src/event_loop.c) times leaf work
inside an event. `strip pacing` reports:

- the slowest section of the worst stall (`stall_section`, `stall_section_ms`);
- the slowest section of the worst frame (`tick_section`, `tick_section_ms`);
- per event type, `max_section` and `max_section_ms`.

Sections cover the parts of a frame (render, preview, border, labels,
underlap, batch release, reveals, fullscreen probe, feedback, state save and
others), window open, close and application launch, pointer focus, and the
menu and popup checks. `strip transport` now also counts helper waits outside
deferred frame replies (`command_wait_total_ms`, `command_wait_max_ms`):
ordinary commands, which share one 250 ms deadline a batch, unbatched
commands, and handing a frame over.

One frame in an earlier benchmark took 491 ms, inside the part of the frame
that releases the helper batch. Nothing then counted those waits. It has not
come back in about 4,200 frames of benchmark since: no frame dropped, the
worst frame 7 to 9 ms (underlap, render or state save), and helper waits at
most 1 ms. If it returns, `tick_section` and `command_wait_max_ms` will say
whether it was the helper.

## Tiling and snapping pass (2026-12-05)

Found by reading the code against the user's report that tiling and
snapping "can become laggy" and that tiling "can kick out some windows far
away". None of it has been measured live yet.

- **Docking seams paint a strip, not a window.** The seam surface was the
  docked window plus a margin. A window sliding along a neighbour it only
  partly shares an edge with changes the seam's length every frame, and each
  change was a full Retina repaint of that surface plus WindowServer taking
  it (window-sized paints cost about 25 ms, and as long again for
  WindowServer: see plane_border.m). Now the surface covers only the seams,
  so a single seam is a strip about 12 points wide. A seam that only moves
  still paints nothing.
- **The tile preview is rounded from the block, not the camera.** Zoomed
  out, a camera between points (an edge pan) made columns and gaps take
  turns gaining a point, and each such frame repainted the screen-sized
  preview and restarted its spring. Only the block's corner follows the
  camera now.
- **The other side is painted ahead.** Once an offer is on screen, the
  arrangement the pointer is nearest to choosing next (for a pair, the other
  side) is painted into the spare surface. Choosing it is an alpha swap,
  where the first switch to each side used to wait for a full-screen paint.
- **Covered windows move only as far as they must**
  (`hwm_plane_nearest_free`). Making room tried only places beside other
  windows, so with those taken a window could be sent past whole rows of
  neighbours. It now goes to the free place nearest where it was, a gap clear
  of everything; a vertical move counts a quarter more than a sideways one, so
  rows tend to stay rows.
- **Zoomed out, a new pair forms where it covers least**
  (`hwm_plane_split_row_x`). The block still holds the whole target, level
  with its top, but slides along the row toward open plane instead of always
  centring on the target and covering neighbours on both sides. At 100% the
  block is the screen in view, as before.

## Drag and tile CPU measurements, 2026-12-11

The table gives median CPU time for the entire workload across nine runs,
alternating which build ran first. Both builds used the same optimized
Clang harness. The baseline was the working tree before this pass, including
its pending changes. Run `make bench` to repeat the workloads on the current
tree.

| Workload | Before | After |
| --- | ---: | ---: |
| 50,000 simulated drag frames holding a snap | 37.927 ms | 14.711 ms |
| 50,000 simulated tile previews with an adjacent choice | 36.008 ms | 15.392 ms |
| 10,000 sparse snap decisions with 256 peers | 158.07 ms | 147.62 ms |
| 10 snap decisions with 256 peers stacked in two positions | 11.46 ms | 0.13 ms |

The first two workloads use four windows with simulated OS calls and no
painting. The last two exercise the geometry routine directly. The stacked
case stresses repeated proposals. Each peer still counts toward contacts
and can remain the preferred edge. These timings exclude physical input
latency, application resizing and compositor delivery.

A moving frame now scores the drag once. A still frame continues sampling
for a tile offer, including when AppKit stops moving a projected window.
Pointer history keeps enough elapsed time to measure speed at 1–8 kHz.
The adjacent preview reuses the projected columns and swaps two labels.
The tile-screen command walks the view once to select its members.

The previously running build's cumulative `strip pacing` counters recorded
a 407.7 ms menu-bar underlap section and a 502.1 ms window-order event.
Their causes remain unconfirmed. Future captures distinguish
`underlap_query` from `underlap_apply`, and `order_labels`, `order_query`
and `order_apply` from each other.
