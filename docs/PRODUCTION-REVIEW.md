# Tana2D production review

The requested goal is 200 distinct workflow defects. This ledger starts with
the mouse navigation work on `fix/default-float-rejoin` after `ebda097`.
Count one underlying issue once, even if it affects multiple apps, bindings,
displays or test cases. New features, test counts and unverified reports do
not add to the total. Record the regression check alongside each fix.

## December 28, 2026

**23 distinct fixes verified by automated checks or live probes.** Physical
acceptance remains open. The first mouse changes are in `c5961ad`. The rest
are in the commit that adds this ledger.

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
- Recheck with a physical wheel, fast reversals, prolonged stationary holds,
  release on another display, app-owned CAD drags, actual Docs page breaks,
  scaled and native windows, sleeping displays, and an app slow to answer
  Accessibility requests. Look for flashes in visible frames and for missed
  input. Check each display independently and restore the original view.
- Next review areas include display hot-plug and Space recovery, focus around
  popups, crash recovery, restore with closed or replaced windows, keyboard
  accessibility, and conflict handling for customized shortcuts. Track
  reproducible failures before adding them to the count.
