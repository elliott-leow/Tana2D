import importlib.util
import unittest
from pathlib import Path
from unittest.mock import call, patch

spec = importlib.util.spec_from_file_location("agent", Path(__file__).resolve().parents[1] / "scripts/tana2d-agent.py")
agent = importlib.util.module_from_spec(spec)
spec.loader.exec_module(agent)


def state(**overrides):
    row = dict(id=4, pid=33, app="Firefox", title="Field notes", on_screen=True, native=True, focused=True)
    row.update(overrides)
    return dict(windows=[row], ready=True, paused=False, moving=False, zoom=1)


class AgentTests(unittest.TestCase):
    def test_search_requires_all_words(self):
        self.assertEqual(len(agent.matches(state(), "FIREfox  notes")), 1)
        self.assertFalse(agent.matches(state(), "Maps notes"))

    def test_wait_for_native_frame_and_report_visual_only(self):
        replies = [state(on_screen=False), {}, state(native=False), state(accessibility=False)]
        with patch.object(agent, "request", side_effect=replies) as req:
            result = agent.reveal(4, 1)
        self.assertEqual(req.call_args_list[1], call("reveal", 4, 33))
        self.assertTrue(result["visual_only"])

    def test_owner_change_fails_closed(self):
        with patch.object(agent, "request", side_effect=[state(), {}, state(pid=45)]):
            with self.assertRaisesRegex(RuntimeError, "disappeared"):
                agent.reveal(4, 1)

    def test_unconfirmed_focus_is_not_success(self):
        with patch.object(agent, "request", side_effect=[state(), {}, state(focused=False)]):
            with self.assertRaisesRegex(RuntimeError, "verify"):
                agent.reveal(4, 0)
