# Tana2D production review

The requested goal is 200 distinct workflow defects. This ledger starts with
the mouse navigation work on `fix/default-float-rejoin` after `ebda097`.
Count one underlying issue once, even if it affects multiple apps, bindings,
displays or test cases. New features, test counts and unverified reports do
not add to the total. Record the regression check alongside each fix.

## December 28, 2026

**145 distinct fixes verified by automated checks or live probes.** Physical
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

The Settings editor also checks collisions against custom exec and jump
bindings, uses the configured modifier, and exposes per-app mouse exceptions
and centering controls. These changes are outside the count above.

### Verification and remaining work

- Run `make` and `make test` in the checkout. The suite includes Objective-C
  runtime tests, C geometry and gesture tests, WebKit settings tests and
  Python tests. Several runtime targets use ASan and UBSan.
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
- A zoom sweep had 16 samples with a missing tile along the physical edge.
  After the change, all 1,293 visible samples in the follow-up sweep were
  present. These checks measure WindowServer state with synthetic input.
- The helper fade fix is covered by a deterministic mock. The signed app
  bundle includes it, but the separately installed privileged helper was
  not replaced during testing.
- Recheck with a physical wheel, fast reversals, prolonged stationary holds,
  release on another display, app-owned CAD drags, actual Docs page breaks,
  scaled and native windows, sleeping displays, and an app slow to answer
  Accessibility requests. Look for flashes in visible frames and for missed
  input. Check each display independently and restore the original view.
- Next review areas include display hot-plug and Space recovery, focus around
  popups, crash recovery, restore with closed or replaced windows, keyboard
  accessibility, and conflict handling for customized shortcuts. Track
  reproducible failures before adding them to the count.
