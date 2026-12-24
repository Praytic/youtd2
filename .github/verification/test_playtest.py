import os
from subprocess import CompletedProcess
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from playtest import markers, run_engine
from playtest_trace import read_log, replay

# A short, complete single-player trace for exercising the adapter. Only
# unit tests set LastWave to 1. Nightly runs use the production full length.
TRACE = """buff_applied caster_uid=1 target_uid=1 buff_type=a level=0 time=-1 result=created
host_state_changed tick=0 host_state=0 lagging_count=0 lagging_player_ids=
timeslots_acked tick=0 player_id=0 acked_count=0 acked_ticks=
action_appended tick=0 player_id=0 action_type=8 slot_length=1
action_appended tick=0 player_id=0 action_type=9 slot_length=2
action_appended tick=0 player_id=0 action_type=2 slot_length=3
timeslot_sealed tick=0 action_count=3 actions=0:0:8,1:0:9,2:0:2
timeslots_delivered tick=1 player_id=0 batch_count=1 batch_ticks=0
timeslots_received tick=0 player_id=0 batch_count=1 batch_ticks=0
tick_executed tick=0 action_count=3 actions=0:0:8,1:0:9,2:0:2 paused=false
checksum_sent tick=0 checksum=700d3812a2a58e193edbd03e193de0ac
checksums_verified tick=0 mismatch_found=false desynced_count=0 desynced_player_ids= indicator_player_id=-1
wave_started player_id=0 level=1 source=first dropped=false
creep_spawned player_id=0 level=1 creep_index=0 creep_count=1
creep_killed player_id=0 level=1 bounty=4 lives_after=100
wave_income_paid player_id=0 level=1 upkeep=22 interest=4 gold_centi=9000->11600
game_won level=1 lives=100 finished_before=false
local_game_outcome_observed player_id=0 team_id=0 outcome=won finished=true neverending=false
creep_removed level=1 alive_count=0 wave_state=3
"""
CONSOLE = "PLAYTEST_STARTED seed=42973 towers=21 waves=120\nPLAYTEST_FINISHED outcome=won\n"
JAR = os.environ.get("TLA2TOOLS_JAR")


class PlaytestTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.trace = self.root / "sim_trace.log"

    def parse(self, data=TRACE, verdict="won"):
        self.trace.write_text(data)
        return read_log(self.trace, verdict)

    def test_bot_must_start_and_finish_exactly_once(self):
        self.assertEqual(markers(CONSOLE), (42973, 21, "won"))
        for text in ("", CONSOLE * 2, CONSOLE.replace("21", "0"), CONSOLE.replace("120", "2")):
            with self.assertRaises(ValueError):
                markers(text)

    def test_missing_bot_and_inconsistent_game_events(self):
        records, summary = self.parse()
        self.assertEqual(summary["lines"], len(TRACE.splitlines()))
        self.assertEqual(records[-1][1:], ("creep_removed", 1, 0, 3))
        for old, new in (("action_type=8", "action_type=5"), ("paused=false", "paused=true"),
                         ("batch_ticks=0", "batch_ticks=1"), ("mismatch_found=false", "mismatch_found=true"),
                         ("->11600", "->11601"), ("outcome=won", "outcome=lost"),
                         ("creep_spawned", "creep_spawn_failed"), ("buff_applied", "bad_event"),
                         ("time=-1", "time=1.2.3"), ("level=1 bounty", "level=2 bounty")):
            with self.subTest(old=old), self.assertRaises(ValueError):
                self.parse(TRACE.replace(old, new))
        for data in ("", TRACE[:-1], TRACE.split("game_won")[0]):
            with self.assertRaises(ValueError):
                self.parse(data)

    def test_leak_can_deal_zero_damage(self):
        leak = ("lives_changed amount=-0 lives=100->100 finished=false\n"
                "creep_leaked player_id=0 level=1 damage_to_portal=0 lives_after=100\n")
        child = "child_creep_created player_id=0 level=1 kind=broody\n"
        self.parse(TRACE.replace("wave_income_paid", child + leak + "wave_income_paid"))

    def test_extra_kill_requires_a_child(self):
        kill = "creep_killed player_id=0 level=1 bounty=4 lives_after=100\n"
        child = "child_creep_created player_id=0 level=1 kind=gravid\n"
        self.parse(TRACE.replace(kill, kill + child + kill))
        with self.assertRaisesRegex(ValueError, "invalid creep outcome"):
            self.parse(TRACE.replace(kill, kill * 2))

    @unittest.skipUnless(JAR, "set TLA2TOOLS_JAR to run TLC")
    def test_tlc_requires_complete_wave_and_consistent_removal(self):
        records, _ = self.parse()
        replay(records, Path(JAR), self.root, 1)
        for broken in (records[:-1], records[:2] + records[3:], records + records[-1:]):
            with self.assertRaisesRegex(ValueError, "TLC failed near raw line"):
                replay(broken, Path(JAR), self.root, 1)
        with self.assertRaisesRegex(ValueError, "TLC failed"):
            replay(records, Path(JAR), self.root)  # Early victory in a 120-wave game.

    @unittest.skipUnless(JAR, "set TLA2TOOLS_JAR to run TLC")
    def test_loss_can_interrupt_spawning(self):
        data = TRACE.split("wave_income_paid")[0].replace("creep_count=1", "creep_count=3")
        data += """creep_removed level=1 alive_count=0 wave_state=1
creep_spawned player_id=0 level=1 creep_index=1 creep_count=3
game_lost level=1 lives=0 finished_before=false
creep_removed level=1 alive_count=0 wave_state=1
local_game_outcome_observed player_id=0 team_id=0 outcome=lost finished=true neverending=false
lives_changed amount=-110 lives=100->0 finished=true
creep_leaked player_id=0 level=1 damage_to_portal=110 lives_after=0
"""
        with self.assertRaisesRegex(ValueError, "missing leak"):
            self.parse(data.split("creep_leaked")[0], "lost")
        records, _ = self.parse(data, "lost")
        replay(records, Path(JAR), self.root)

    def project(self):
        root = Path(tempfile.mkdtemp(dir=self.root))
        source = root / "checkout"
        config = source / "assets/secrets/secrets.csv"
        config.parent.mkdir(parents=True)
        config.write_text("key,value\nsocket.server_key,x\nice.username,y\nice.credential,z\n")
        work = root / "work"
        output = root / "output"
        output.mkdir()
        work.mkdir()
        return source, work, output

    @patch("playtest.subprocess.run")
    def test_runner_isolation_and_engine_errors(self, run):
        source, work, output = self.project()
        run.return_value.returncode = 0
        run.return_value.stdout = (CONSOLE + "SCRIPT ERROR: test-private-data").encode()
        with self.assertRaisesRegex(ValueError, "asset check failed"):
            run_engine(Path(__file__), source, output, work)
        self.assertNotIn("test-private-data", (output / "engine.log").read_text())
        self.assertFalse((source / "override.cfg").exists())
        self.assertFalse((source / "nightly_driver.gd").exists())

    @patch("playtest.subprocess.run")
    def test_only_known_shutdown_resource_can_warn(self, run):
        leak = ("ERROR: 1 resources still in use at exit.\n"
                "   at: clear (core/io/resource.cpp:599)\n"
                "Resource still in use: res://src/towers/event.gd (GDScript)\n")
        for console in (CONSOLE + leak, leak + CONSOLE, CONSOLE + leak.replace("event", "other"),
                        CONSOLE + "SCRIPT ERROR: broken\n" + leak, CONSOLE + leak * 2):
            with self.subTest(console=console):
                source, work, output = self.project()
                run.side_effect = [CompletedProcess([], 0, b""), CompletedProcess([], 0, b""),
                                   CompletedProcess([], 0, console.encode())]
                if console == CONSOLE + leak:
                    self.assertEqual(run_engine(Path(__file__), source, output, work)[2], "won")
                    self.assertIn("Warning:", (output / "engine.log").read_text())
                else:
                    with self.assertRaisesRegex(ValueError, "PlaytestBot failed"):
                        run_engine(Path(__file__), source, output, work)

    @patch("playtest.subprocess.run")
    def test_game_runs_only_in_copy_and_keeps_recording(self, run):
        source, work, output = self.project()

        def execute(args, cwd, env, **kwargs):
            self.assertEqual(cwd, work / "game")
            self.assertNotIn("RCLONE_CONF", env)
            if "--import" in args:
                self.assertFalse((cwd / "override.cfg").exists())
                return CompletedProcess(args, 0, b"")
            self.assertIn("config/run_auto_playtest_bot=true", (cwd / "override.cfg").read_text())
            self.assertTrue((cwd / "nightly_driver.gd").is_file())
            log = Path(env["XDG_DATA_HOME"]) / "godot/app_userdata/YouTD 2/sim_trace.log"
            log.parent.mkdir(parents=True)
            log.write_text(TRACE)
            return CompletedProcess(args, 0, CONSOLE.encode())

        run.side_effect = execute
        self.assertEqual(run_engine(Path(__file__), source, output, work), (42973, 21, "won"))
        self.assertEqual((output / "sim_trace.log").read_text(), TRACE)
        self.assertFalse((source / "override.cfg").exists())
        self.assertFalse((source / "nightly_driver.gd").exists())
