import os
from pathlib import Path
import unittest

from lockstep_replay import check_trace
from network_scenario import session


LAN = """host_state_changed tick=0 host_state=1 lagging_count=1 lagging_player_ids=2
lagging_players_received tick=0 player_id=1 lagging_count=1 lagging_player_names=Peer2
host_state_changed tick=0 host_state=0 lagging_count=0 lagging_player_ids=
lagging_players_received tick=0 player_id=1 lagging_count=0 lagging_player_names=
""".splitlines()


class SessionTest(unittest.TestCase):
    def test_online_wait_and_lan_recovery(self):
        self.assertEqual(2, len(session(LAN[:2], online=True)))
        self.assertEqual(4, len(session(LAN)))
        with self.assertRaises(ValueError):
            session(LAN, online=True)
        for i in range(len(LAN)):
            with self.subTest(missing=i), self.assertRaises(ValueError):
                session(LAN[:i] + LAN[i + 1:])
        for old, new in (("Peer2", "Peer1"), ("ids=2", "ids=1"), ("player_id=1", "player_id=2")):
            with self.subTest(field=old), self.assertRaises(ValueError):
                session([line.replace(old, new) for line in LAN])

    @unittest.skipUnless(os.getenv("TLA2TOOLS_JAR"), "set TLA2TOOLS_JAR to run TLC")
    def test_online_cannot_drop_and_resume(self):
        trace = "<<" + ",\n".join(session(LAN)) + ">>"
        with self.assertRaisesRegex(ValueError, "deadlock at record 3"):
            check_trace("Session", trace, Path(os.environ["TLA2TOOLS_JAR"]), online=True)
