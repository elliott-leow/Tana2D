"""Compare macOS and Tana2D's current Firefox document inventories.

Run on the active desktop, with normal Firefox windows and no deliberate
floats. Default mode never moves the camera. --switch also exercises visual
agent navigation between two tiles on the active plane and restores focus and camera.
Do not interact with the desktop during that optional check.
"""
import argparse
import json
from pathlib import Path
import subprocess
import time

from live_health import inventory

APP = Path('/Applications/Tana2D.app/Contents')
WM = APP / 'MacOS/tana2d'
AGENT = APP / 'Resources/tana2d-agent.py'


def strip(*args):
    return subprocess.check_output([WM, '-m', 'strip', *map(str, args)], text=True, timeout=5)


def read(command):
    return json.loads(strip(command))


def geometry():
    state = read('status')
    return state['camera'], {w['id']: w['world'] for w in state['windows']}


def candidates():
    # macOS can report an empty AXWindows array even while it is still
    # drawing the document. Ask Core Graphics separately, omitting titles.
    source = """
    import AppKit
    let pids = NSRunningApplication.runningApplications(withBundleIdentifier: "org.mozilla.firefox")
        .map { Int($0.processIdentifier) }
    let info = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String:Any]] ?? []
    for row in info {
        guard let pid = row["kCGWindowOwnerPID"] as? Int, pids.contains(pid),
              row["kCGWindowLayer"] as? Int == 0, let wid = row["kCGWindowNumber"] as? Int,
              let b = row["kCGWindowBounds"] as? [String:Double],
              (b["Width"] ?? 0) >= 500, (b["Height"] ?? 0) >= 300 else { continue }
        print(wid)
    }
    """
    return set(map(int, subprocess.check_output(['swift', '-e', source], text=True).split()))


def unmatched(ids, rows, snapshot):
    owners = inventory(snapshot)
    return {wid for wid in ids if wid not in rows or wid not in owners or
            (rows[wid]['display'], rows[wid]['pid']) != (owners[wid][0], owners[wid][2])}


def test(switch):
    # A session restore may swap a temporary startup surface for its
    # documents while the two inventories are being read.
    for _ in range(4):
        ids = candidates()
        state = read('windows')
        rows = {w['id']: w for w in state['windows'] if w['app'] == 'Firefox'}
        camera, initial = geometry()
        missing = unmatched(ids, rows, read('planes'))
        if ids and not missing and not state['moving']:
            break
        time.sleep(.6)
    assert ids, 'No eligible Firefox documents on this desktop'
    assert state['ready'] and not state['moving'] and not state['paused']
    assert not missing, f'Firefox documents missing from layout: {sorted(missing)}'
    print(f'{len(ids)} visible Firefox documents matched the layout')
    if not switch:
        return
    local = ids.intersection(initial)
    assert len(local) >= 2 and camera['scale'] == 1, 'Switch check requires two Firefox tiles on the active plane at 100%'
    first, second = sorted(local)[:2]
    restore = next((w for w in state['windows'] if w['focused']), None)
    assert restore and restore['id'] in initial, 'Focus must be on the active plane for this check'
    try:
        for wid in (first, second, first):
            reply = subprocess.check_output(['python3', AGENT, 'reveal', str(wid)], text=True)
            result = json.loads(reply)
            assert result['id'] == wid and result['pid'] == rows[wid]['pid']
            assert result['focused'] and result['on_screen'] and result['native']
            if not result['accessibility']:
                assert result['visual_only']
        print('Verified both directions at native size')
    finally:
        strip('reveal', restore['id'], restore['pid'])
        time.sleep(.8)
        strip('camera', camera['x'], camera['y'])
        time.sleep(.8)
        assert geometry() == (camera, initial), 'Inspect the layout after navigation'


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--switch', action='store_true')
    test(parser.parse_args().switch)
