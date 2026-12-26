import os
from pathlib import Path
import unittest

from lockstep_replay import check_trace
from network_scenario import outcome, session


LAN = """host_state_changed tick=0 host_state=1 lagging_count=1 lagging_player_ids=2
lagging_players_received tick=0 player_id=1 lagging_count=1 lagging_player_names=Peer2
host_state_changed tick=0 host_state=0 lagging_count=0 lagging_player_ids=
lagging_players_received tick=0 player_id=1 lagging_count=0 lagging_player_names=
""".splitlines()

LOSS = LAN + """game_lost level=1 lives=0 finished_before=false
lives_changed amount=-100 lives=100->0 finished=true
game_lost level=1 lives=0 finished_before=false
local_game_outcome_observed player_id=1 team_id=1 outcome=lost finished=true neverending=false
lives_changed amount=-100 lives=100->0 finished=true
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

    def test_outcome_requires_the_local_team_to_finish(self):
        records = outcome(LOSS)
        self.assertEqual(session(LAN), records[:-1])
        self.assertIn('event |-> "game_lost"', records[-1])
        observed = LOSS[7]
        for old, new in (("player_id=1", "player_id=2"), ("team_id=1", "team_id=2"),
                         ("outcome=lost", "outcome=won"), ("finished=true", "finished=false"),
                         ("neverending=false", "neverending=true")):
            with self.subTest(field=old), self.assertRaises(ValueError):
                outcome(LOSS[:7] + [observed.replace(old, new)] + LOSS[8:])
        for lines in (LOSS[:7] + LOSS[8:], LOSS[:5] + [observed] + LOSS[5:], LOSS[:-1],
                      LOSS[:6] + [observed, LOSS[6]] + LOSS[8:]):
            with self.subTest(lines=lines), self.assertRaises(ValueError):
                outcome(lines)

    @unittest.skipUnless(os.getenv("TLA2TOOLS_JAR"), "set TLA2TOOLS_JAR to run TLC")
    def test_lan_outcome_ends_session(self):
        trace = "<<" + ",\n".join(outcome(LOSS)) + ">>"
        self.assertIn("Model checking completed. No error has been found.",
                      check_trace("Session", trace, Path(os.environ["TLA2TOOLS_JAR"])))

    @unittest.skipUnless(os.getenv("TLA2TOOLS_JAR"), "set TLA2TOOLS_JAR to run TLC")
    def test_online_cannot_drop_and_resume(self):
        trace = "<<" + ",\n".join(session(LAN)) + ">>"
        with self.assertRaisesRegex(ValueError, "deadlock at record 3"):
            check_trace("Session", trace, Path(os.environ["TLA2TOOLS_JAR"]), online=True)
