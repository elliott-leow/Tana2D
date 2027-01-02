# Tana2D production review

## January 1, 2027

**Public release is blocked.** The local development build runs on one Apple
silicon Mac with macOS 27.3. Gatekeeper rejected the app extracted from the
development-signed ZIP. The build machine has no Developer ID Application
signing identity. A public candidate must be signed, notarized and tested
again from the downloaded artifact.

Full operation requires macOS 14 or later, Accessibility access, separate
Spaces per display and a compatible helper in Dock. The helper depends on
private macOS interfaces. A stock Mac requires a change in Recovery and a
restart. A managed Mac may prohibit the change. See [installation and
removal](INSTALL.md) before deciding whether to run this build.

### What was verified

- A clean source export of `c0d3a66` passed 87 native test commands and 38
  Python tests. The extracted ZIP and mounted plain DMG passed local signature,
  resource, version, deployment target and architecture checks for the app and
  helper. Each executable contains arm64 and x86_64 code. Only arm64 ran.
  This host rejected x86_64 execution of both the app's version command and
  a system utility with “Bad CPU type in executable.” Intel hardware and the
  Finder layout remain untested.
- On the development Mac, signed updates preserved 15 windows across two
  displays, their positions, both cameras and the user configuration. Opening,
  polling and closing Settings kept the manager lock held. The running helper
  remained at 0.5.12. The archive contains 0.5.14.
- With Firefox focused on the external display, a synthetic Control–Option–
  Command–T opened one Ghostty window there. Closing that window returned
  focus and the camera to Firefox. Opposite synthetic Command-wheel events
  moved zoom from 65% to 56.6% and back with the reverse setting enabled.
  These checks used live apps and injected events. Physical feel remains open.
- A separate display clock probe paused, resumed and rebound to the 60 Hz
  and 120 Hz displays five times each. During a 15-second idle observation of
  the installed `3197990` executable, the manager averaged 0.14% CPU with
  30 MB reported by `top` and produced no animation frames. A synthetic sweep
  of 60 pointer reports inside a focused tile reduced delayed lookups from
  ten to zero. A separate live sample recorded 743 frames, a 4.96 ms maximum
  frame time and zero estimated drops. One hit test under the pointer took
  6.97 ms. These checks cannot predict sustained load or battery use.
- WebKit tests exercised small windows, long error messages, keyboard focus,
  stale replies, failed saves and retries. A failed page load released
  shortcut recording and the native retry button restored the settings page.
  Controlled tests covered display disconnects, stuck frame callbacks, slow
  clients, failed layout writes, install rollback and rejected notarization.
  The signing and notary service responses in the release tests were simulated.

### Repeat the checks

On a Mac with the build tools installed, run the following from a clean checkout.
The package check writes under `build/verification` and does not install the app.

```sh
make -j3 all universal test
make verify-release
TANA2D_NOTARIZE=0 TANA2D_DMG_LAYOUT=plain scripts/release.sh --format dmg --no-build --output build/verification
scripts/verify-release.sh build/verification/Tana2D-0.7.0.dmg
```

Run `make test-live-clock` in a graphical session. With Tana2D running, use
`python3 tests/live_health.py` and, with managed Firefox windows open,
`python3 tests/live_firefox_recovery.py`. These default checks leave the
desktop in place. See [diagnostics](INSTALL.md#diagnose-without-moving-windows)
for prerequisites.

### Release checks still required

| Area | Evidence needed before claiming support |
| --- | --- |
| Distribution | Run `scripts/verify-release.sh --public` with the path to each finished ZIP or DMG. Confirm Gatekeeper launch from a fresh download on a clean Mac. |
| Compatibility | Exercise each supported macOS release on applicable Intel and Apple silicon hardware. Verify helper installation, compatibility after an OS update and a safe explanation on unsupported systems. |
| Setup and removal | Test fresh accounts, denied permissions, restart and login, upgrade with the bundled helper, cancellation, rollback and uninstall. Confirm that other desktop preferences survive. |
| Displays | Physically disconnect and reconnect displays, sleep and wake, change resolution and switch Spaces with fullscreen apps. Confirm each desktop stays reachable and Quit restores surviving windows. |
| Input and accessibility | Try a mouse and a trackpad with both scroll preferences. Verify ordinary app input, Google Docs page breaks, the terminal shortcut, drag release across displays and the entire setup with VoiceOver. |
| Endurance | Run a workday with busy apps, repeated window creation, switching displays and idle periods. Check responsiveness, memory growth, CPU and frame gaps against the active refresh rate. |

## December 28–30, 2026

**240 distinct fixes verified by automated checks or live probes.** Physical
acceptance remains open. The first 23 fixes landed in `c5961ad` and `de4db48`.

| ID | Failure and corrected behavior | Evidence |
| --- | --- | --- |
| 1 | Command-Shift app shortcuts opened the browser or maximized instead. Browser and maximize use Control-Option-Command bindings. | tana_config_test, settings_ui |
| 2 | Each direct pan sample could trigger a native placement, allowing AppKit to push windows back down mid-pan. Wait for release. | strip_runtime_test, live WindowServer trace |
| 3 | Crossing the menu bar or another display could switch a held window between native and transformed movement. Keep one presentation path for the grab. | strip_runtime_test, live two-window sweep |
| 4 | A rounded or interrupted camera could move the grab point. Derive the camera from the original grab and latest pointer position. | strip_runtime_test, test_middle_queue |
| 5 | Releasing before the last queued mouse report could permit early native landing or a display switch. Retain ownership through delivery. | strip_runtime_test, test_middle_queue |
| 6 | Attached dialogs could separate from a panning tile or jitter on half-point offsets. Match their owner's presentation path and pixel grid. | plane_satellite_test |
| 7 | Ending camera motion during a layout transition could jump to final tile positions. Finish projected motion on each view first. | strip_runtime_test, test_layout_and_display_boundaries |
| 8 | A tile fully beyond its display could remain visible on the next display during travel. Conceal it on crossing, including staggered screens. | plane_displays_test, strip_runtime_test |
| 9 | Revealing an oversized window repeatedly could toggle between edges. Preserve a viewport already inside the window. | plane_geometry_test |
| 10 | Wheel zoom into actual size left the pointed window off center. Center the hit window or split group at 100% when enabled. | strip_runtime_test, live zoom and extra-notch checks |
| 11 | Workspace scroll pans never invoked 2D centering. Settle an unphased burst after quiet and a phased stream after lift or momentum. | plane_gesture_test, strip_runtime_test |
| 12 | A neighboring magnetic target could steal an exactly centered landing. Keep the exact landing. | plane_geometry_test |
| 13 | Ordinary pointer motion could focus a window in after-scroll mode. Separate pointer movement from completed camera motion, including deferred focus. | menu_focus_guard_test |
| 14 | Deselecting and dissolving groups left empty registry slots occupied. Reclaim unused entries. | plane_groups_test |
| 15 | Undo could scramble surviving windows if a saved window had closed. Skip absent entries. | strip_history_test |
| 16 | Undo treated stacked windows as separate layout slots. Restore each leaf once. | strip_history_test |
| 17 | An unknown shortcut token before a valid key could silently register the wrong shortcut. Reject the malformed chord. | tana_config_test, setup_test |
| 18 | A non-string modifier setting could crash configuration reload. Diagnose it and use the default modifier. | tana_config_test |
| 19 | Multiple shortcuts for one command or jump target could overwrite one another. Retain each distinct binding. | tana_config_test |
| 20 | App width rules could leave a conflicting numeric or automatic width after a window override. Keep only the winning rule. | tana_config_test |
| 21 | A save could change permissions of an existing parent directory. Set permissions only on newly created paths. | tana_config_test |
| 22 | Saving a setting or rule could erase an existing malformed section. Refuse the save and preserve the original bytes. | tana_config_test |
| 23 | Settings writes could replace a symlink, including a dangling one. Resolve valid targets and refuse missing or unreadable targets. | tana_config_test, setup_test |
| 24 | Wheel zoom could follow inverted app scrolling. Respect device inversion and offer an override in both zoom paths. | strip_runtime_test, settings_ui, tagged live probe |
| 25 | A pause during a phased pan could trigger native placement or a display switch before lift. Retain the grab. | strip_runtime_test, plane_lifecycle_test |
| 26 | An interrupted workspace scroll could send its remaining events to the app. Consume the tail and cancel the pan. | plane_gesture_test, plane_lifecycle_test |
| 27 | A stationary middle drag could strand the newest frame behind two pending helper replies. Retry on active ticks. | test_sa_batch_barrier |
| 28 | Border refresh could issue synchronous opacity commands during a pan. Defer discovery results to release. | strip_visibility_discovery_test |
| 29 | Pending resize checks could block every frame while dragging. Reconcile after the pan. | strip_runtime_test |
| 30 | A coalesced drag could replay a click or lose the final motion. Include the mouse-up position. | strip_runtime_test |
| 31 | Continuous wheel reports with line data alone could lose vertical zoom. Fall back to line units. | strip_runtime_test |
| 32 | Click-to-enter used the global scale even when a window was displayed at a different scale. Check its drawn scale. | plane_resize_session_test |
| 33 | A cancelled native drag could count as a completed interaction. Commit history on a valid release. | plane_input_queue_test |
| 34 | Another button could reach an app before a retained left press. Replay the original press first. | plane_input_queue_test |
| 35 | Delayed focus could go to a window the cursor had left. Recheck the current hit. | menu_focus_guard_test |
| 36 | A slow popup scan could drop pending focus at the end of a pan. Retry the resting hit. | menu_focus_guard_test, popup completion review |
| 37 | A pre-menu or previous-app popup scan could release focus in a new context. Reject stale scans. | menu_focus_guard_test |
| 38 | Undo could leave a tab group active when the selected window opened after the snapshot. Reconcile column membership. | strip_workflow_runtime_test |
| 39 | Redo could disappear after undo with added or closed windows. Use the restored layout as the comparison base. | strip_history_test |
| 40 | Restored or wrapped group IDs could merge unrelated groups. Skip occupied IDs. | plane_groups_test |
| 41 | A recycled window ID could inherit an empty tab column. Retire it on final member destruction. | strip_workflow_runtime_test |
| 42 | Replacing a Space on a connected display could strand windows in the retired view. Recover replaced Spaces. | plane_displays_test |
| 43 | A stale view could take back a rehomed window. Check current ownership before transfer. | plane_displays_test |
| 44 | Failed Space transfers could corrupt local geometry and membership. Preserve the original placement. | plane_displays_place_test |
| 45 | A delayed frame read could attach to a replacement window with the same ID. Check model identity. | plane_snapshot_test |
| 46 | Invalid server rectangles could feed movement or placement. Treat nonfinite or missing frames as unavailable. | plane_snapshot_test |
| 47 | Late title updates could leave a filtered-out Overview card selected. Reconcile the visible selection. | overview_input_test |
| 48 | Return could activate an Overview window being dragged. Keep the drag in control. | overview_input_test |
| 49 | Delete could split a composed Unicode character in search. Remove a complete grapheme. | overview_input_test |
| 50 | Long titles could lose valid matches to the search length penalty. Bound matched scores. | accessibility_test |
| 51 | Keyboard selection could go offscreen on short displays. Scroll by the actual number of visible rows. | accessibility_test |
| 52 | Stale VoiceOver rows could activate replacement results. Retire obsolete accessibility elements. | accessibility_test |
| 53 | Shortcut recording dropped Fn on ordinary keys. Preserve explicit Fn. | setup_test |
| 54 | Modified Escape dismissed the recorder. Record the chord and use plain Escape to cancel. | settings_ui |
| 55 | The editor could show a different custom modifier from the runtime. Normalize aliases and fallback values. | settings_ui |
| 56 | Invalid keycodes appeared valid in the editor. Enforce the supported range during editing. | settings_ui |
| 57 | Mutating a caller's saved value could alter a configuration snapshot. Copy nested JSON on save. | tana_config_test |
| 58 | Display overrides could vanish or duplicate when UUID case changed. Match consistently on load, save and reset. | setup_test, settings_ui |
| 59 | The recorder accepted overlapping bindings where macOS supplies Fn implicitly. Detect these collisions. | setup_test, settings_ui |
| 60 | A named key and equivalent keycode could evade the editor's conflict check. Compare physical keys. | settings_ui |
| 61 | Damaged desktop preference records could crash restore. Preserve them and mark controls unavailable. | desktop_preferences_test, settings_ui |
| 62 | A second resize could overlap the previous worker restoring accessibility state. Reserve the worker until restoration ends. | plane_ax_cancel_test |
| 63 | Concurrent windows of one app could restore its enhanced UI setting too early. Share its lifetime across resize and placement jobs. | plane_ax_cancel_test, native_zoom_test |
| 64 | A resize notification could be cleared after reading old bounds at 100%. Keep sampling through its deadline. | native_zoom_test |
| 65 | Stale native measurements could override recently requested sizes. Wait for outstanding resize delivery. | native_zoom_test |
| 66 | A moved tiling target could be forced into a stale preview. Verify identity and geometry on release. | plane_tile_runtime_test |
| 67 | Late rollback could overwrite a neighbor moved or resized since tiling. Restore only unchanged participants. | plane_tile_runtime_test |
| 68 | Failed tiling could drop a full-width setting. Restore the saved flag with geometry. | plane_tile_runtime_test |
| 69 | Screen tiling could affect more windows than it could restore. Check all pushes and capacity before mutating. | plane_tile_capacity_test |
| 70 | A detached app during teardown could crash neighbor snapping. Skip invalid entries. | plane_snap_runtime_test |
| 71 | Camera movement distorted pointer speed during snapping. Sample projected screen coordinates. | plane_snap_runtime_test |
| 72 | Releasing the free-placement modifier could reject a stationary snap. Keep sampling speed while suppressed. | plane_snap_runtime_test |
| 73 | A full probe queue could let a fullscreen measurement replace tile geometry. Wait for verification. | plane_fullscreen_test |
| 74 | A scan already running when focus reset could discard a newer request. Keep later interest and rescan in its current app. | menu_focus_guard_test |
| 75 | App resize callbacks could wait for synchronous fullscreen checks during a pan. Queue the check until release. | strip_runtime_test, plane_fullscreen_test |
| 76 | A delayed fullscreen probe could apply to a replacement window. Check the object that was queued. | plane_fullscreen_test |
| 77 | A fullscreen response could incorrectly certify a newer window size. Match the measured frame before and after the request. | plane_fullscreen_test |
| 78 | A timed-out accessibility query could be cached as proof a window was windowed. Treat failed requests as unknown. | plane_fullscreen_test |
| 79 | Fullscreen recovery could starve windows after the first eight. Rotate the sweep across all candidates. | plane_fullscreen_test |
| 80 | A failed Space transfer could retile a fullscreen window where it never landed. Retain its recovery state and retry. | plane_fullscreen_test |
| 81 | An old fullscreen exit callback could reclaim a window that had already reentered fullscreen. Verify the current Space and state. | plane_fullscreen_test |
| 82 | A new process could inherit mouse and pinch exceptions from a reused process ID. Evict both caches on exit. | strip_runtime_test |
| 83 | A temporary bundle lookup failure could disable an app exception indefinitely. Cache only resolved lookups. | strip_runtime_test |
| 84 | After a timed-out native drop, a tile could stick and jump during the next pan. Retry the final frame briefly, then project the last confirmed drag position. | plane_native_drag_test, strip_runtime_test |
| 85 | A dense Overview could fail to open when fixed gaps exhausted the display. Reduce gaps to fit the available area. | overview_geometry_test |
| 86 | Old Overview accessibility cards could activate another window after a reorder. Invalidate them on layout or session changes. | overview_input_test |
| 87 | A numeric zero in a shortcut override silently disabled a binding. Report malformed input and keep its default. | tana_config_test |
| 88 | A conflicting override could lose its original shortcut despite that shortcut still being available. Preserve a free default and report the conflict. | tana_config_test |
| 89 | A delayed AppKit position correction exposed a different desktop position after middle-button release. Keep the projected image locked at the menu bar and across display seams. | native_zoom_test, live offset release |
| 90 | A position-only Accessibility move could animate the native frame for a quarter second after the pan ended. Use the shared app animation guard for position writes. | native_zoom_test |
| 91 | A window vanished with its last 28 points still visible behind the menu bar. Use physical display edges for visibility and the usable rectangle for layout. | strip_runtime_test, native_zoom_test, live zoom trace |
| 92 | A busy helper replayed an obsolete native move after a newer projection. Coalesce both as writes to one position. | test_sa_batch_barrier |
| 93 | Crossing the native origin during a grab could release a window's presentation lock. Preserve the lock unless the caller requests a reset. | test_sa_batch_barrier |
| 94 | A reveal could expose a displaced frame when the saved position matched. Check actual presentation and resend the projection before revealing. | native_zoom_test |
| 95 | Hiding outgoing tiles before taking the incoming snapshot could leave an incomplete desktop. Batch the hides with the replacements. | native_zoom_test |
| 96 | A failed reveal at native size could go idle with the window still invisible. Keep the landing active for retry. | native_zoom_test |
| 97 | Extra notches at 100% targeted a different window under a stationary mouse. Remember the original landing through one continuous wheel burst. | strip_runtime_test |
| 98 | At 100% an ongoing wheel transition could alternate between native and projected movement. Hold the projection until the last wheel sample settles. | strip_runtime_test |
| 99 | Revealing an attached panel forced a partial frame to reach the helper before the remaining tiles. Queue its native move and opacity together. | plane_visibility_failure_test |
| 100 | A failed helper batch could leave a panel's cached opacity out of sync. Retry its placement and visibility on the next render. | plane_visibility_failure_test |
| 101 | Invalid panel coordinates could overflow the legacy move command. Validate them before conversion. | plane_visibility_failure_test |
| 102 | A lost app reference during deferred visibility updates could crash the renderer. Recheck ownership before writing. | plane_visibility_failure_test |
| 103 | A queued reveal failure left the tile marked visible. Mark unsuccessful deliveries for retry. | plane_visibility_failure_test |
| 104 | A deferred reveal could target an unrelated process after window ID reuse. Match the original PID. | plane_visibility_failure_test |
| 105 | Pause could leave a tile hidden with its reveal still queued. Complete deferred reveals when restoring the desktop. | plane_visibility_failure_test |
| 106 | An attached sheet could stay linked to its previous window after reparenting. Update the association and offset. | plane_visibility_failure_test |
| 107 | An attached panel could stay transparent after the parent closed or the panel detached. Restore its own saved opacity. | plane_visibility_failure_test |
| 108 | Failed restoration of an orphaned panel discarded the only copy of its opacity. Retain the record and retry even while idle. | plane_visibility_failure_test |
| 109 | External border restoration could lose a failed write. Keep unsuccessful restores pending. | strip_visibility_discovery_test |
| 110 | Cancelling a close could show a tile that had since gone off screen. Respect its current visibility. | plane_transition_failure_test |
| 111 | A cancelled close could restore zero opacity to a visible tile. Use its current visible opacity. | plane_transition_failure_test |
| 112 | A failed final floating-window move was marked complete. Retry from the last accepted position. | plane_transition_failure_test |
| 113 | Grabbing a moving float could leave it transparent. Restore its visibility when handing off to a drag. | plane_transition_failure_test |
| 114 | An immediate opacity change during a fade could arrive separately from the frame's position. Cancel the stale writer and commit both in the helper transaction. | test_plane_fade |
| 115 | Failure to start a fade worker could strand the requested opacity. Fall back to an immediate update. | test_plane_fade |
| 116 | A failed initial opacity read could start a fade from uninitialized data. Retire the failed operation. | test_plane_fade |
| 117 | A delayed close could send typing to a hidden tab or an entirely offscreen neighbor. Require a visible selectable replacement. | strip_runtime_test |
| 118 | Layout on another display could signal removal of a still-open closing window. Verify removal in the source Space only. | strip_runtime_test |
| 119 | A delayed close handoff could override a new click or an open menu. Cancel it on intervening user input or menu activity. | strip_runtime_test |
| 120 | A close target could change ownership, become hidden, or leave the current desktop before focus was delivered. Revalidate the destination. | strip_runtime_test |
| 121 | Opening a restored tile late could overwrite its saved size with its initial native dimensions. Keep explicitly placed geometry. | strip_runtime_test |
| 122 | A missing monitor could strand a restored tile at the other display's coordinates. Use an in-view fallback at the local camera. | plane_saved_display_test |
| 123 | Restarting with a monitor unplugged could overwrite the tile's original position and size. Persist the original home until the fallback is edited. | plane_saved_display_test |
| 124 | An absent display's camera could disappear on a subsequent save. Keep the disconnected camera with its display identity. | plane_saved_display_test |
| 125 | Restoring a late window on the wrong connected display could change the tree during placement. Queue the transfer after traversal. | plane_saved_display_test |
| 126 | A monitor reconnect before its destination view existed could lose the pending recovery. Retry when the view becomes available. | plane_displays_reconnect_test |
| 127 | One failed window transfer could be abandoned after a reconnect. Retry only outstanding windows without resetting a camera the user has moved. | plane_displays_reconnect_test |
| 128 | A second unplug during recovery could drop both pending windows and recent changes. Merge the pending and current placements. | plane_displays_reconnect_test |
| 129 | A stale monitor record could make an unplug look like a successful reconnect. Verify the current topology before consuming pending records. | plane_displays_reconnect_test |
| 130 | Reconnecting could overwrite an edit made after a failed transfer. Check fallback geometry again on retry. | plane_displays_reconnect_test |
| 131 | A retired monitor could claim a window that had already moved to a different view. Check ownership during disconnect capture. | plane_displays_test |
| 132 | Overlapping Space lists made a display reorder swap camera ownership. Prefer the matching display. | plane_displays_test |
| 133 | A Space reassigned to a monitor with an unavailable UUID could keep its old monitor identity. Clear stale identity on migration. | plane_displays_test |
| 134 | Display reordering could erase navigation history. Key history by Space identity. | plane_history_test |
| 135 | Back during a transition could navigate to the same destination. Track the pending destination during navigation. | plane_history_test |
| 136 | Invalid named views could be offered or replace a valid location. Require a finite camera and positive scale. | plane_navigation_test |
| 137 | An abandoned summon could block the next summon after both windows closed. Clear the stale loan. | plane_navigation_loan_test |
| 138 | Undoing a gradient start-color change left an automatically generated end-color draft behind. Clear the generated value on revert. | settings_ui |
| 139 | Refreshing Settings interrupted hex color entry. Preserve the focused input while editing. | settings_ui |
| 140 | Choosing a display moved keyboard focus away from the selection control. Keep focus in the dropdown. | settings_ui |
| 141 | A reused label slot could show the previous window's label during painting. Check the order generation. | plane_labels_test |
| 142 | Reusing a window ID in a new process could retain the old process's icon and title. Verify the label owner. | plane_labels_test |
| 143 | Scrolling two windows quickly could turn the second window's next click into a zoom. Refresh the interaction target when the hit changes. | plane_click_scroll_test |
| 144 | Wheels reporting only line deltas did not register app interaction. Accept line input in click history. | plane_click_scroll_test |
| 145 | A stale hit outside a scaled window could capture an unrelated app click. Require containment in its published visible frame. | plane_click_scroll_test |
| 146 | A tile straddling a smaller monitor could stay at the smaller native size until its center crossed back. Restore the saved dimensions at the home display's safe origin. | native_zoom_test |
| 147 | A first pan after restart could shrink a window while its native resize was pending. Project using the actual native width and height until restoration completes. | strip_runtime_test, live first-drag replay |
| 148 | A focus callback could pull the camera back after app activation reset the input timer. Preserve recent pan intent independently of that timer. | strip_runtime_test |
| 149 | A queued pan delayed beyond the release grace interval left the final frame unprotected. Renew the guard when the matching batch lands, unless the user has already pressed again. | strip_runtime_test |
| 150 | Old trackpad momentum and end events could clear the release guard. Recognize a fresh scroll separately from a tail. | strip_runtime_test |
| 151 | An automatic camera move could start between wheel press and the drag threshold. Protect the initial hold while preserving a plain middle click. | strip_runtime_test |
| 152 | A delayed fullscreen exit could switch displays and center a tile after a pan. Restore its tile without taking the camera during a grab or release. | plane_fullscreen_test |
| 153 | Fn-wheel pan ignored drivers reporting only integral lines. Convert unphased line input to a bounded distance. | strip_runtime_test |
| 154 | Zooming out could stop before distant windows were reachable. Include eligible parked tiles when computing the zoom limit. | strip_runtime_test |
| 155 | A tile awaiting close could still be selected as the zoom target. Exclude it from selection immediately. | strip_runtime_test |
| 156 | A displaced native hit region could center the wrong tile on wheel landing or selection. Verify the scaled surface before trusting the hit. | strip_runtime_test |
| 157 | A new tile on an inactive display inherited the active display's zoom and vertical offset. Place it using the camera of the receiving display. | plane_new_window_test |
| 158 | A new tile could animate from the origin of a different camera. Start the animation from the current projection when no previous frame exists. | strip_runtime_test |
| 159 | The initial size read could undo an explicit app width. Preserve the rule for resizable windows. | plane_new_window_test |
| 160 | A closing opener could pull its new window towards a disappearing tile. Discard an invalid anchor and try the focused window. | plane_new_window_test |
| 161 | A clipped window discovered late could recenter the plane during the release interval. Allow placement without automatic follow. | plane_new_window_test |
| 162 | A new window with a recently reused ID could inherit a different app's late placement. Match process identity and consume admission marks once. | plane_new_window_test |
| 163 | A failed move from a retired display could strand its tile. Retry while the original window and placement still match. | plane_displays_rehome_test |
| 164 | A delayed macOS Space migration could leave the tile in a retired view. Reconcile ownership with the matching surviving display. | plane_displays_rehome_test |
| 165 | Loading another display could retain the previous display's wheel landing or projection deadline. Clear wheel state on load. | plane_displays_load_test |
| 166 | Switching mid-glide could restore an undrawn target and mix it with another zoom scale. Freeze the last rendered camera as a unit. | plane_displays_load_test |
| 167 | A secondary press on another display could transfer an active pan or pinch. Reject the switch and stop processing that plane press. | plane_displays_load_test |
| 168 | A display switch between final pan delivery and drawing could skip the release position. Hold ownership until the model draws that Space. | plane_displays_load_test, strip_runtime_test |
| 169 | A clipped attached panel could jump to its constrained native position after settling. Keep the projected panel locked at display boundaries. | plane_satellite_test |
| 170 | A temporary panel placement failure could drop its owner and expose it elsewhere. Keep ownership and retry with backoff. | plane_satellite_test |
| 171 | A failed panel transform reset could be marked complete. Require a confirmed handoff and retry failed resets. | plane_satellite_test |
| 172 | An acknowledged panel move could land at a different origin even within display bounds. Verify the accepted frame and hold its projection until the owner moves. | plane_satellite_test |
| 173 | A tab already revealed by the native renderer could fade in a second time on the next pan. Give the visibility transaction sole control of the reveal. | strip_runtime_test |
| 174 | A focus fade could continue hiding an offscreen tile after it returned. Leave parked and closing windows to their visibility transactions. | strip_runtime_test |
| 175 | Applying a late opacity rule could expose a hidden tab. Keep the rule until the tile is visible. | strip_runtime_test |
| 176 | A failed opacity change could be cached as successful. Schedule resynchronization and cache the acknowledged value on reveal. | strip_runtime_test |
| 177 | Reusing a follower's window ID during a grouped gesture could move or resize a replacement window. Match its original process. | plane_groups_test |
| 178 | A hidden marked window could override the visible group selection. Count only available marked members. | plane_groups_test |
| 179 | A follower hidden after a gesture began could keep moving. Recheck eligibility on each group update. | plane_groups_test |
| 180 | Undo could dissolve a saved tab group if the selected tab had closed. Recover a surviving member of that column. | strip_history_test |
| 181 | Closing an active tab could select a hidden or minimized sibling over a visible one. Prefer an available sibling. | strip_workflow_runtime_test |
| 182 | Minimizing or hiding the active tab could leave an empty column. Expose an available member without waiting for a close. | strip_workflow_runtime_test |
| 183 | A stale Accessibility title request could overwrite the title of a new window using the same ID. Associate pending reads and cached titles with the AX element. | plane_ax_title_test |
| 184 | A transient title read failure could erase a valid label. Keep the last successful value during a retry. | plane_ax_title_test |
| 185 | Settings could show an enabled switch for a malformed saved boolean. Display the effective runtime fallback. | settings_ui |
| 186 | A saved out-of-range wheel gain was shown as a usable speed. Display the actual runtime value. | settings_ui |
| 187 | Invalid gesture activation could appear to allow unmodified gestures even when Fn was required. Match the runtime mode. | settings_ui |
| 188 | Mixed-case autofocus settings could report the wrong focus policy. Normalize before selecting the menu item. | settings_ui |
| 189 | An invalid explicit border override could appear disabled or automatic while the border was active. Show the effective override. | settings_ui |
| 190 | An unreadable shortcut override could display an inactive chord. Show the default that actually handles the key. | settings_ui |
| 191 | A retired or misspelled command could consume an application shortcut without performing an action. Pass unsupported commands through. | plane_commands_test |
| 192 | A malformed parameter or embedded null could trigger a truncated or empty shortcut action. Validate command arguments and the complete encoded action. | plane_commands_test |
| 193 | Changing modifiers during arrow repeat could convert focus navigation into window movement. Limit repeats to the action that owns the original press. | plane_commands_test |
| 194 | Vertical window movement stopped after the first press even though horizontal movement repeated. Enable repeat on both axes. | plane_commands_test |
| 195 | An app key held while Overview opened could start editing its search on autorepeat. Keep repeats with the original key owner. | plane_commands_test |
| 196 | A missing key-up could leave a spring shortcut armed for the next unrelated press. End the earlier action on a fresh down. | plane_commands_test |
| 197 | Releasing any shortcut bound to Space sent a drag-overview end command. End it only for the matching drag press. | plane_commands_test |
| 198 | Command-Space could trigger a drag overview during a window move. Require unmodified Space. | plane_commands_test |
| 199 | Modified Escape could cancel a desktop drag and prevent the system shortcut. Reserve only bare Escape for cancellation. | strip_runtime_test, plane_commands_test |
| 200 | Cancelling a pending content press consumed Escape down but let the matching release reach the app. Pair both halves. | strip_runtime_test |
| 201 | A lost side-button release could swallow the end of a later app press. Retire old ownership on a new press of that button. | plane_commands_test |
| 202 | Dragging after a tab selection could send an app a drag without a down. Consume the entire tab press, including its release across mode changes. | plane_commands_test |
| 203 | A disabled event tap could leave shortcut, button and mark captures active. Reset input ownership on interruption. | plane_commands_test |
| 204 | Fn with a mouse side button could travel through workspace history while browsing. Pass modified side buttons to the application. | strip_runtime_test |
| 205 | An initial failed title fetch could leave a window unidentified for its lifetime. Keep it stale and allow one delayed retry, conditional on the same live cache entry. | plane_ax_title_test |
| 206 | A title notification arriving during an AX read could publish a superseded title. Recheck the invalidation before calling listeners. | plane_ax_title_test |
| 207 | A clipped tile could keep an expired native resize pending indefinitely, blocking idle recovery. Retire the pending flag after sampling its constrained frame. | native_zoom_test |
| 208 | A large displaced tile could overlap its expected rectangle and escape recovery. Compare displayed position and dimensions across successive idle checks. | strip_runtime_test |
| 209 | A submitted close request could blink back into view when panned offscreen and back before macOS replied. Preserve the close delay across immediate and deferred reveals. | strip_runtime_test |
| 210 | An interrupted close with Slide enabled displaced the saved tile. Move only the projection during the effect so canceling returns to the original location. | plane_transition_failure_test |
| 211 | A repeated close while the app was still replying could send a second close request and overlap the earlier restore. Wait for the response interval to end. | plane_transition_failure_test |
| 212 | Canceling a close during a focus fade could leave the window at intermediate opacity. Restore the current resting value when the manager owns opacity. | plane_transition_failure_test |
| 213 | A failed opacity update on a floating app window could leave it dimmed indefinitely. Include eligible floating windows in recovery without changing unrelated panels. | plane_transition_failure_test |
| 214 | Command-Return stopped opening a terminal on empty workspace. Let macOS and projected window geometry distinguish wallpaper from app content, and preserve the original key owner through release. | plane_desktop_shortcut_test, plane_commands_test, live keyboard probe |
| 215 | An older global terminal binding could still take Command-Return from a document. Apply the desktop restriction to this binding as well. | plane_desktop_shortcut_test |
| 216 | Launch commands stored at the root of existing configs were silently ignored. Resolve each as a fallback to settings.commands without changing the saved file. | tana_config_test, live Ghostty launch |
| 217 | A new window could pull a panned workspace back to a hidden or offscreen opener. Use a selectable opener or the current viewport. | plane_new_window_test |
| 218 | A saved openBesideCurrent preference set to false still placed new windows beside the focused tile. Respect the override. | plane_new_window_test |
| 219 | The last frame of a custom opacity restore could be accepted locally and then dropped by the helper. Keep its target through acknowledgement and retry even outside the managed dim policy. | window_transitions_retry_test |
| 220 | Moving the pointer while Ghostty was starting moved the new window and camera to a different display. Keep the Space and display from the original key press. | plane_desktop_shortcut_test, live two-display test |
| 221 | A failed launcher left a destination for the next terminal. Retire that exact request on a failed start or nonzero exit. | plane_desktop_shortcut_test |
| 222 | If the user began panning a second display during launch, the requested terminal lost its destination. Route to the requested display immediately and defer its reveal until the gesture settles. | plane_desktop_shortcut_test |
| 223 | The first middle drag or Command-wheel gesture could reach an app on the second screen while Tana2D was drawing the first. Start the gesture on the display under the press and keep a drag there through release. | plane_displays_load_test, strip_runtime_test, live launch and drag replay |
| 224 | Command-Return could miss empty wallpaper immediately after a screen crossing. Keep each visible desktop’s last projected window positions and invalidate them when its Space or bounds change. | plane_desktop_shortcut_test, live two-display test |
| 225 | After a corner pan the native midpoint could be above both displays while a corner crossed the seam. Keep the native frame on its original Space through release. | native_zoom_test, live two-display corner pan |
| 226 | A native Space scan could remove the original owner of a projected window before the other display claimed it. Keep the same owner through either scan order and retry a rejected transfer. | plane_recovery_test |
| 227 | A temporarily unordered tile could be readmitted to a different display with its original coordinates. Defer competing admissions and return it to the saved connected display. | plane_recovery_test |
| 228 | An opaque window on an inactive display could keep an old zoom transform indefinitely and be clipped out of sight. Repair it from that display’s camera without activating the display. | plane_recovery_test, strip_runtime_test |
| 229 | Clearing cached frames on resume could exclude an inactive window from every subsequent visibility check. Rebuild its presentation from the saved position and size. | plane_recovery_test |
| 230 | Pausing or quitting at overview zoom could leave attached panels transparent. Release their visibility with the main window. | plane_visibility_failure_test |
| 231 | The native display-removal scan could claim a window before Tana2D calculated a placement on the surviving screen. Reserve it for the removal handler without sending it back. | plane_recovery_test |
| 232 | The first bounds after unplug could still describe the old screen. Keep the title bar within the surviving viewport at its current zoom. | plane_displays_rehome_test |
| 233 | Windows left at a disconnected monitor’s coordinates could all land in the same spot. Use a nearby opening or stagger the title bars on a crowded screen. | plane_displays_rehome_test |
| 234 | Restarting with a monitor unplugged could erase the temporary layout even when the home layout survived. Save both and validate the temporary display on normal and late admission. | plane_saved_display_test, plane_new_window_test |
| 235 | Command-wheel zoom ignored a window wider than the viewport and explicit selections could center its title-bar controls offscreen. Align the leading edge for oversized windows and frame the selected member when a group cannot fit. | plane_geometry_test, strip_runtime_test, plane_fullscreen_test |
| 236 | At 100% on a Retina display, releasing a middle drag at a half point shifted the window as native placement took over. Use the same whole-point grid while held and after release, retaining the precise mouse delta and zoomed-out motion. | strip_runtime_test, live half-point drag and release |
| 237 | Over a window, Command-Return never opened Ghostty even when the focused app left the shortcut free. Check menu shortcuts off the event tap, honor app exceptions and keep the launch display from key-down. | plane_desktop_shortcut_test, plane_return_menu_test, signed app probe |
| 238 | Restoring an already filled window could undo an older arrangement. Stop at the matching maximize snapshot even when geometry did not change. | strip_history_test |
| 239 | A reused window ID could restore a previous process’s maximize history. Check the saved window and PID together. | strip_history_test |
| 240 | After a terminal closed, the view could travel to another terminal after keyboard focus returned to the neighboring app. Retarget the reveal and wait for the chosen window to be visible before handing it focus. | strip_runtime_test, live pre-fix focus and camera trace |

The Settings editor also checks collisions against custom exec and jump
bindings, uses the configured modifier, and exposes per-app mouse exceptions
and centering controls. These changes are outside the count above.

### Input and display ownership

[i3 scopes mouse bindings to parts of a window](https://i3wm.org/docs/userguide.html#_mouse_bindings).
[Sway respects shortcut inhibitors requested by the focused client](https://man.archlinux.org/man/sway.5.en#COMMANDS).
Tana2D uses the pointer's desktop and the visible app surfaces to route
Command-Return. Over a window the focused app's menu shortcuts and app
exceptions determine ownership. An empty desktop can launch the terminal.
Recognized Google Docs windows retain page breaks even over wallpaper.
A background repair updates the occupied area of its own display without
switching the keyboard's target.

### Verification and remaining work

- On December 30 a downstream event tap caught both Return chords over Codex
  before the change. On the first signed update, Command-Return opened one
  focused Ghostty window without moving the other twelve windows. Ghostty's
  own Command-Return still reached the downstream tap. Command-Shift-Return
  expanded the temporary window from 855 to 1,686 points. Command-Shift-keypad
  Enter restored all thirteen rectangles and the camera. Only the temporary
  terminals were closed. A close briefly focused an older Ghostty window.
  In one run Codex then had focus with the camera on that older terminal.
  The follow-up handoff fix has regression coverage for a partially visible
  and a fully displaced neighbor, plus cancellation by new input. The final
  signed build still needs that live replay and an actual Docs page break.
- Run `make` and `make test` in the checkout. The suite includes Objective-C
  runtime tests, C geometry and gesture tests, WebKit settings tests and
  Python tests. Several runtime targets use ASan and UBSan.
- During a two-display corner pan the app's projected image crossed the
  seam while its native frame stayed on the external display. The terminal
  on the laptop stayed still through 298 paired samples. This check ran on
  the initial ownership fix before the external monitor disconnected.
- The recorded failure had an opaque 352 × 210 image on one display and a
  1,758 × 1,047 native window on another. The recovery fixture checks this
  exact mismatch, a stale process ID, a failed commit and a correct retry.
- On the laptop the signed build restored ten positions within one point
  across restart, including four temporary placements. A synthetic drag
  by (−100.5, −121.5) originally shifted the top edge by one point after
  release. After the fix all 231 samples across that handoff had the same
  displayed rectangle. A second drag and return recorded 458 samples with
  constant opacity and size. Command-wheel zoom from 100% to 87% and back
  brought the oversized window's left edge from −24 to 12. These checks
  used WindowServer measurements. Physical wheel feel, visual artifacts
  between samples and a hardware reconnect still need separate checks.
- On the development Mac, tagged mouse and keyboard events were intercepted
  after the manager so application pass-through could be checked without
  editing a document. The built-in display had no tiles. The external display
  had two. A held sweep with both windows in view recorded 610 samples without
  relative drift or an abrupt jump. A separate run filtered by opacity and
  screen bounds found no jumps among 898 visible window samples. These are
  synthetic checks on a live desktop. They do not establish physical feel.
- A return-to-origin sweep missed the reported release bug. A later live
  test released at an offset on the external monitor with four tiles. The
  camera stayed fixed while one visible window moved from (899, −192) to
  (1536, 30) about 183 ms after release and returned roughly 212 ms later.
  After retaining the lock, the app's native frame still changed at 185 ms.
  Its displayed frame stayed at (899, −192). The replay recorded 2,530
  visible samples without missing tiles or relative drift over four points.
  A separate first drag after restart exposed a transient size discrepancy.
  After preserving the native size ratio during restore, a first-drag
  replay with four tiles recorded 3,800 visible samples. No expected tile
  was missing and no relative displacement exceeded four points. The
  projection stayed stable through native anchor changes after release.
  With a 120 ms stationary hold before release, a further replay recorded
  3,838 visible samples without drift or loss. All four windows kept their
  displayed position, size, opacity and onscreen state for the measured
  1.68 seconds after release. Native anchor changes continued up to 231 ms.
  A final replay with eight managed windows moved the camera 468 points
  right and 352 up, then held for 180 ms before release. Four windows were
  visible at release. Their displayed geometry and opacity stayed fixed
  for 1.68 seconds even as one native frame moved twice. The full replay
  recorded 3,728 visible window samples with no missing tile or relative
  displacement over four points. The camera returned to its starting point.
- Over an app the installed build passed Command-Return, unmodified wheel and middle
  click through to the downstream event tap. With the reverse setting,
  Command-wheel zoomed from 100% to 75.786%. The next drag moved content
  24 by 12 screen points. Reversing it and zooming to 100% placed the
  pointer's tile at its expected centered camera, including its top edge.
- Over empty laptop wallpaper, Command-Return originally produced no
  manager action. After the fix it opened one focused Ghostty window in
  the running process. Over Ghostty and Firefox a downstream tap intercepted
  the press and release before either could change app content. A separate
  replay moved the pointer to the external display 40 ms after starting
  the shortcut. Before the fix the external camera moved 1,055 points
  vertically. After the fix the laptop got the new terminal and the
  external display kept its seven windows and its camera for the three
  seconds sampled. The first interactive launch involved an OS prompt.
- A rapid display crossing followed by Command-Return initially passed
  the key through and opened no terminal. A separate launch during a
  display switch lost the next middle drag. The combined replay on the
  signed build sent the key immediately after moving to the laptop,
  then started a 36 by 24 point drag on the external display during launch.
  One terminal appeared on the laptop. The external display kept all
  eight windows, followed the full drag and held its position through
  the last sample about three seconds after the shortcut. The test
  then restored the external camera.
- A zoom sweep had 16 samples with a missing tile along the physical edge.
  After the change, all 1,293 visible samples in the follow-up sweep were
  present. These checks measure WindowServer state with synthetic input.
- The development Mac kept its installed 0.5.12 helper. It advertises
  frame opacity but lacks ordered fade cancellation. Tana2D samples tile
  dimming and closing on its display clock there, so a visibility change
  cancels the animation in the same transaction. The bundled helper
  advertises ordered fades. The batch sender and transition fixtures test
  both paths. The privileged helper was not replaced during testing.
- Recheck with a physical wheel, fast reversals, prolonged stationary holds,
  release on another display, app-owned CAD drags, actual Docs page breaks,
  scaled and native windows, sleeping displays, and an app slow to answer
  Accessibility requests. Look for flashes in visible frames and for missed
  input. Check each display independently and restore the original view.
- Next review areas include display hot-plug and Space recovery, focus around
  popups, crash recovery, restore with closed or replaced windows, keyboard
  accessibility, and conflict handling for customized shortcuts. Track
  reproducible failures before adding them to the count.
