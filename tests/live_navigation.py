"""Integration tests against the running manager. Uses three throwaway windows."""
import json
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / 'build/Tana2DFixture.app'
WM = ROOT / 'build/tana2d'


def cmd(*args):
    return subprocess.check_output([str(WM), '-m', 'strip', *map(str, args)], text=True)


def state():
    return json.loads(cmd('status'))


def inventory():
    return json.loads(cmd('windows'))['windows']


def world():
    return {w['id']:w['world'] for w in state()['windows']}


def act(*args):
    cmd(*args)
    time.sleep(.75)


def show(wid):
    output = subprocess.check_output([sys.executable, str(ROOT / 'scripts/tana2d-agent.py'),
                                      'reveal', str(wid)], text=True)
    assert json.loads(output)['id'] == wid
    time.sleep(.2)


def compare(before, after):
    for wid, rect in before.items():
        assert wid in after, wid
        assert all(abs(value-after[wid][k]) < 1.1 for k,value in rect.items()), (wid,rect,after[wid])


def test():
    initial = state()
    assert initial['ready'] and initial['backend'] and not initial['paused']
    assert not any(w['app']=='Tana2DFixture' or w['selected'] for w in inventory())
    assert all(w['world']['x']+w['world']['width']<9000 or w['world']['x']>18000
               or w['world']['y']+w['world']['height']<9000 or w['world']['y']>18000 for w in initial['windows'])
    camera = initial['camera']
    started = world()
    bookmark = 'Tana2D-test-' + str(time.time_ns())
    subprocess.run(['open', str(APP)], check=True)
    try:
        for _ in range(60):
            fixtures = [w['id'] for w in inventory() if w['app']=='Tana2DFixture']
            if len(fixtures)==3:
                break
            time.sleep(.1)
        a,b,c = fixtures
        time.sleep(.5)
        for wid, x in zip(fixtures, (10000,10600,15000)):
            cmd('place',wid,x,10000,500,400)
        act('camera',9700,9700)
        assert any(w['id']==c and not w['on_screen'] for w in inventory())
        show(c)
        print('Offscreen reveal verified',flush=True)
        goal = state()['camera']
        act('save-place:'+bookmark)
        act('camera', 9700,9700)
        act('view-back')
        assert state()['camera']==goal, (state()['camera'],goal)
        act('view-forward')
        assert state()['camera']['x']==9700
        act('visit-place:'+bookmark)
        assert state()['camera']==goal
        print('History and saved views verified',flush=True)
        show(a)
        baseline = {i:r for i,r in world().items() if i in fixtures}
        act('summon:'+str(c))
        assert world()[c]['x']<12000
        act('return-window')
        compare(baseline,world())
        print('Summon and return verified',flush=True)
        show(a)
        act('maximize')
        assert world()[a]['width']>900
        act('maximize')
        compare(baseline,world())
        print('Maximize and restore verified',flush=True)
        for wid in (a,b):
            show(wid)
            cmd('mark-window')
        assert set(w['id'] for w in inventory() if w['selected'])=={a,b}
        act('group-windows')
        act('move-right')
        shifted = world()
        assert shifted[a]['x'] != baseline[a]['x']
        assert shifted[a]['x'] - baseline[a]['x'] == shifted[b]['x'] - baseline[b]['x']
        act('undo')
        compare(baseline,world())
        act('tile-marked')
        assert abs(world()[a]['width']-world()[b]['width'])<2 and world()[a]['width']>550
        act('group-windows')
        act('clear-marks')
        assert not any(w['selected'] for w in inventory())
        print('Selection, grouping and tile verified',flush=True)
    finally:
        cmd('remove-place:'+bookmark)
        subprocess.run([str(APP / 'Contents/MacOS/plane_fixture'),'quit'])
        time.sleep(.5)
        if state()['camera']['scale']!=camera['scale']:
            act('zoom',camera['scale'])
        act('camera',camera['x'],camera['y'])
        compare(started,world())


if __name__ == '__main__':
    test()
