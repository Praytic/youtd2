import json
import os
from subprocess import CompletedProcess
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from playtest import SHUTDOWN_LOG, markers, run_engine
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
LOSS = TRACE.split("wave_income_paid")[0].replace("creep_count=1", "creep_count=3") + """\
creep_removed level=1 alive_count=0 wave_state=1
creep_spawned player_id=0 level=1 creep_index=1 creep_count=3
game_lost level=1 lives=0 finished_before=false
creep_removed level=1 alive_count=0 wave_state=1
local_game_outcome_observed player_id=0 team_id=0 outcome=lost finished=true neverending=false
lives_changed amount=-110 lives=100->0 finished=true
creep_leaked player_id=0 level=1 damage_to_portal=110 lives_after=0
"""
LATE_LEAK = TRACE.replace(
    "wave_income_paid",
    "child_creep_created player_id=0 level=1 kind=broody\nwave_income_paid",
) + """\
lives_changed amount=-110 lives=100->0 finished=true
creep_leaked player_id=0 level=1 damage_to_portal=110 lives_after=0
"""
CLOCK_SAMPLES = [[1, 7.25], [2, 7.25], [3, 7.25], [4, 7.25]]


def shutdown_trace(data, ticks_after_win):
    for tick in range(1, 4):
        data += (f"timeslots_acked tick={tick} player_id=0 acked_count=1 acked_ticks={tick - 1}\n"
                 f"timeslot_sealed tick={tick} action_count=0 actions=\n"
                 f"timeslots_delivered tick={tick + 1} player_id=0 batch_count=1 batch_ticks={tick}\n"
                 f"timeslots_received tick={tick} player_id=0 batch_count=1 batch_ticks={tick}\n"
                 f"tick_executed tick={tick} action_count=0 actions= paused=false\n")
        if tick == 1:
            data += f"simulation_stopped tick={tick} ticks_after_win={ticks_after_win}\n"
    return data


class PlaytestTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.trace = self.root / "sim_trace.log"

    def parse(self, data=TRACE, verdict="won", observe_stop=False):
        self.trace.write_text(data)
        return read_log(self.trace, verdict, self.root / SHUTDOWN_LOG if observe_stop else None)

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

    def test_terminal_and_local_results_must_be_unique_and_agree(self):
        for extra, message in (
            ("game_won level=1 lives=100 finished_before=false", "second terminal outcome: won then won"),
            ("game_lost level=1 lives=0 finished_before=true", "second terminal outcome: won then lost"),
            ("local_game_outcome_observed player_id=0 team_id=0 outcome=won finished=true neverending=false",
             "duplicate local result"),
            ("local_game_outcome_observed player_id=0 team_id=0 outcome=lost finished=true neverending=false",
             "duplicate local result"),
        ):
            with self.subTest(extra=extra), self.assertRaisesRegex(ValueError, f"END-01 {message}"):
                self.parse(shutdown_trace(TRACE, 180) + extra + "\n", observe_stop=True)
        with self.assertRaisesRegex(ValueError, "END-01 local result disagrees"):
            self.parse(TRACE.replace("outcome=won", "outcome=lost"))

    def test_end01_requires_a_stop_and_frozen_clock_on_later_turns(self):
        path = self.root / SHUTDOWN_LOG
        data = shutdown_trace(TRACE, 180)
        with self.assertRaisesRegex(ValueError, "END-01 missing simulation_stopped"):
            self.parse(TRACE, observe_stop=True)
        with self.assertRaisesRegex(ValueError, "END-01 missing game-time snapshots"):
            self.parse(data, observe_stop=True)
        path.write_text("[")
        with self.assertRaisesRegex(ValueError, "END-01 invalid game-time snapshot file"):
            self.parse(data, observe_stop=True)
        path.write_text(json.dumps(CLOCK_SAMPLES))
        _, summary = self.parse(data, observe_stop=True)
        self.assertEqual(summary["end01"]["turns_after_stop"], 2)
        self.assertFalse(summary["end01"]["late_zero_lives"])
        with self.assertRaisesRegex(ValueError, "END-01 duplicate simulation_stopped"):
            self.parse(data + "simulation_stopped tick=3 ticks_after_win=180\n", observe_stop=True)
        with self.assertRaisesRegex(ValueError, "END-01 simulation_stopped without .* matching turn"):
            self.parse(data.replace("simulation_stopped tick=1", "simulation_stopped tick=0"), observe_stop=True)
        for samples, message in (
            (CLOCK_SAMPLES[:-1], "expected clock snapshots"),
            (CLOCK_SAMPLES[:-1] + [[3, 7.25]], "missing or misplaced game-time snapshot at tick 4"),
            (CLOCK_SAMPLES[:-1] + [[4, 7.28]], "game time advanced after simulation_stopped at tick 4"),
        ):
            path.write_text(json.dumps(samples))
            with self.subTest(samples=samples), self.assertRaisesRegex(ValueError, f"END-01 {message}"):
                self.parse(data, observe_stop=True)

    def test_end01_distinguishes_a_late_fall_to_zero_from_an_early_loss(self):
        (self.root / SHUTDOWN_LOG).write_text(json.dumps(CLOCK_SAMPLES))
        _, won = self.parse(shutdown_trace(LATE_LEAK, 2), observe_stop=True)
        _, lost = self.parse(shutdown_trace(LOSS, 0), "lost", observe_stop=True)
        self.assertEqual((won["outcome"], lost["outcome"]), ("won", "lost"))
        self.assertEqual(won["end01"]["final_lives"], lost["end01"]["final_lives"])
        self.assertTrue(won["end01"]["late_zero_lives"])
        self.assertFalse(lost["end01"]["late_zero_lives"])
        self.assertEqual(won["end01"]["victory"], "verified")
        self.assertEqual(lost["end01"]["victory"], "not_exercised")
        with self.assertRaisesRegex(ValueError, "END-01 loss counted victory updates"):
            self.parse(shutdown_trace(LOSS, 1), "lost", observe_stop=True)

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
        with self.assertRaisesRegex(ValueError, "missing leak"):
            self.parse(LOSS.split("creep_leaked")[0], "lost")
        records, _ = self.parse(LOSS, "lost")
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
                    self.assertNotIn("--observe-stop", run.call_args.args[0])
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
            self.assertEqual(args[-2:], ["--", "--observe-stop"])
            log = Path(env["XDG_DATA_HOME"]) / "godot/app_userdata/YouTD 2/sim_trace.log"
            log.parent.mkdir(parents=True)
            log.write_text(TRACE)
            log.with_name(SHUTDOWN_LOG).write_text(json.dumps(CLOCK_SAMPLES))
            return CompletedProcess(args, 0, CONSOLE.encode())

        run.side_effect = execute
        self.assertEqual(run_engine(Path(__file__), source, output, work, observe_stop=True), (42973, 21, "won"))
        self.assertEqual((output / "sim_trace.log").read_text(), TRACE)
        self.assertEqual(json.loads((output / SHUTDOWN_LOG).read_text()), CLOCK_SAMPLES)
        self.assertFalse((source / "override.cfg").exists())
        self.assertFalse((source / "nightly_driver.gd").exists())
