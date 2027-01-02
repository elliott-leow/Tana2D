import unittest

from live_firefox_recovery import unmatched
from live_health import inventory


def plane(display, wid):
    return {'display': display, 'space': 100 + display, 'camera': {'x': -12, 'y': 21, 'scale': .4},
            'windows': [{'id': wid, 'pid': 5, 'world': {'x': 1, 'y': -2, 'width': 600, 'height': 300}}]}


class LiveHealthTests(unittest.TestCase):
    def setUp(self):
        self.planes = {'active_space': 101, 'planes': [plane(1, 77), plane(2, 88)]}
        self.rows = {77: {'display': 1, 'pid': 5}, 88: {'display': 2, 'pid': 5}}

    def test_firefox_on_other_display(self):
        self.assertEqual(unmatched({77, 88, 99}, self.rows, self.planes), {99})
        self.rows[88]['display'] = 1
        self.rows[77]['pid'] += 1
        self.assertEqual(unmatched({77, 88}, self.rows, self.planes), {77, 88})

    def test_reject_invalid_geometry_and_ownership(self):
        second = self.planes['planes'][1]
        for field, key, value in [(second, 'space', 101), (second, 'display', 1), (second['camera'], 'scale', 0),
                                  (second['windows'][0], 'id', 77), (second['windows'][0]['world'], 'x', float('nan')),
                                  (self.planes, 'active_space', 0)]:
            previous = field[key]
            field[key] = value
            with self.assertRaises(ValueError):
                inventory(self.planes)
            field[key] = previous
