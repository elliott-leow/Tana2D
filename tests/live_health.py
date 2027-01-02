"""Read-only smoke check of the installed Tana2D on an unlocked desktop.

Run with each display on a normal desktop. Does not read window titles,
move windows, activate Spaces, change preferences, or reset counters.
"""
import argparse
import json
import math
from pathlib import Path
import subprocess
import sys
import time

DEFAULT_WM = Path('/Applications/Tana2D.app/Contents/MacOS/tana2d')


def check(condition, reason):
    if not condition:
        raise ValueError(reason)


def finite(value):
    return isinstance(value, (float, int)) and not isinstance(value, bool) and math.isfinite(value)


def inventory(snapshot):
    """Validate geometry, then index by ID with the owning plane and process."""
    planes = snapshot['planes']
    check(planes, 'No display planes')
    owners, displays, spaces = {}, set(), set()
    for plane in planes:
        display, space = plane['display'], plane['space']
        check(display and display not in displays, 'Missing or duplicate display ID')
        check(space and space not in spaces, 'Missing or duplicate Space ID')
        displays.add(display)
        spaces.add(space)
        camera = plane['camera']
        check(all(finite(camera[k]) for k in ('x', 'y', 'scale')) and 0 < camera['scale'] <= 1,
              f'Invalid camera on display {display}')
        for window in plane['windows']:
            wid, rect = window['id'], window['world']
            check(wid > 0 and wid not in owners and window['pid'] > 0, 'Invalid or duplicate window owner')
            check(all(finite(rect[k]) for k in ('x', 'y', 'width', 'height')) and
                  rect['width'] > 0 and rect['height'] > 0, f'Invalid geometry on display {display}')
            owners[wid] = (display, space, window['pid'])
    check(snapshot['active_space'] in spaces, 'Active Space has no plane')
    return owners


def read(wm, *args):
    reply = subprocess.run([wm, *args], text=True, capture_output=True, timeout=5)
    check(reply.returncode == 0, f'{" ".join(args)} failed (exit {reply.returncode})')
    return json.loads(reply.stdout)


def run(wm):
    access = read(wm, '--check-permissions')
    check(access['session_unlocked'] and access['accessibility'], 'Unlock the session and check Accessibility')
    backend = read(wm, '--check-backend')
    check(backend['backend'] and not backend['orphaned'], 'Window helper unavailable')

    def strip(name):
        return read(wm, '-m', 'strip', name)

    prefs = strip('config-status')
    check(not prefs['error'] and not prefs['problems'] and not prefs['shortcutConflicts'], 'Check Settings for configuration errors')
    inputs = strip('input-status')
    check(inputs['tap_enabled'] and not inputs['suspended'], 'Event tap disabled or input suspended')
    status = strip('status')
    check(status['ready'] and status['backend'] and not status['paused'], 'Manager is paused or unavailable')
    check(not status['layout_save_failed'], 'Most recent layout save failed')
    # Use a separate process. POSIX F_GETLK does not report our own locks.
    setup = read(wm, '--setup-status')
    check(status.get('pid', 0) > 1 and status['pid'] == setup['otherManagerPID'],
          'Running Tana2D does not own the shared window manager lock')
    displays = read(wm, '-m', 'query', '--displays')
    snapshot = strip('planes')
    owners = inventory(snapshot)
    planes = snapshot['planes']
    check({d['id'] for d in displays} == {p['display'] for p in planes}, 'Display inventory differs from the plane inventory')
    check(all(p['managed'] and p['visible'] for p in planes), 'Use a normal desktop on every display')
    perf = strip('pacing')
    return {'version': status['version'], 'backend': backend['version'], 'displays': len(planes),
            'tiles': len(owners), 'tiles_by_display': [len(p['windows']) for p in planes],
            'owns_lock': True, 'tap_enabled': inputs['tap_enabled'], 'input_monitoring_in_cli': access['input_monitoring'],
            'frames': perf['frames'], 'frames_dropped': perf['frames_dropped'],
            'frames_over_8ms': perf['frames_over_8ms'], 'frames_over_budget': perf.get('frames_over_budget'),
            'last_frame_budget_ms': perf.get('last_frame_budget_ms'),
            'max_frame_ms': perf['max_frame_ms'], 'move_failures': status['move_failures']}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--wm', type=Path, default=DEFAULT_WM)
    wm = parser.parse_args().wm
    for attempt in range(3):
        try:
            print(json.dumps(run(wm), sort_keys=True))
            return 0
        except (KeyError, ValueError, TypeError, OSError, subprocess.TimeoutExpired) as error:
            if attempt == 2:
                print(f'Live check failed. {error}', file=sys.stderr)
                return 1
            time.sleep(.5)


if __name__ == '__main__':
    sys.exit(main())
