"""Validate a complete single-player PlaytestBot recording and replay its waves."""
from collections import Counter, deque
import json
import math
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
MODEL = ROOT / "spec/playtest/PlaytestTrace.tla"
SIGNALS = set(re.findall(r"^signal (\w+)", (ROOT / "src/singletons/sim_bus.gd").read_text(), re.M))
LAST_WAVE = 120
PERIOD = 90
DECIMAL = r"(?:0|[1-9][0-9]*)(?:\.[0-9]+)?"


def require(condition, message):
    if not condition:
        raise ValueError(message)


class Match:
    def __init__(self):
        self.events = Counter()
        self.records = []
        self.creeps = Counter()
        self.level = self.sealed = self.executed = self.acked = self.received = 0
        self.pending = []
        self.slots = deque()
        self.batch = None
        self.checksum = None
        self.outcome = self.observation = None
        self.stop_tick = self.ticks_after_win = None
        self.submissions = []
        self.lives = 100.0
        self.late_zero_lives = False
        self.line = 0
        self.last_damage = None

    def emit(self, kind, a=0, b=0):
        self.records.append((self.line, kind, self.level, a, b))

    def consume(self, line):
        self.line += 1
        name, _, fields = line.partition(" ")
        require(name in SIGNALS and fields, "unknown or empty event")
        self.events[name] += 1

        def parse(pattern):
            match = re.fullmatch(pattern, fields)
            require(match, f"invalid {name}")
            return match.groups()

        def numbers(pattern):
            return tuple(map(int, parse(pattern)))

        if name == "aura_target_resolved":
            kind, appended = parse(r"caster_uid=\d+ target_uid=\d+ buff_type=\S+ "
                                   r"takeover_kind=(create|tier|level|none) target_appended=(true|false)")
            require((appended == "true") == (kind in ("create", "tier")), "wrong aura takeover")
        elif name == "aura_tick_completed":
            parse(r"caster_uid=\d+ buff_type=\S+ level=-?\d+ tier=-?\d+ family=-?\d+ "
                  r"in_range_count=\d+ target_count=\d+->\d+")
        elif name in ("unit_buff_added", "unit_buff_removed"):
            size, mapped = numbers(r"target_uid=\d+ buff_type=\S+ buff_list_size=(\d+) buff_map_size=(\d+)")
            require(mapped <= size, "buff map exceeds active list")
        elif name == "buff_applied":
            parse(fr"caster_uid=-?\d+ target_uid=-?\d+ buff_type=\S+ level=-?\d+ time=-?{DECIMAL} "
                  r"result=(created|replaced|invalid|discarded|refreshed|upgraded)")
        elif name == "buff_removed":
            parse(r"buff_type=\S+ target_uid=-?\d+ caster_uid=-?\d+ cause=\w+ cleanup_done_before=(true|false)")
        elif name == "buff_purge_selected":
            count, index = numbers(r"target_uid=\d+ friendly=(?:true|false) buff_count=(\d+) "
                                   r"selected_index=(-?\d+) buff_type=\S+")
            require(-1 <= index < count, "invalid buff purge index")
        elif name == "stash_changed":
            parse(r"player_id=0 tower_id=\d+ count=\d+")
        elif name == "host_state_changed":
            parse("tick=0 host_state=0 lagging_count=0 lagging_player_ids=")
            require(self.events[name] == 1 and not self.sealed, "unexpected host restart")
        elif name == "lagging_players_received":
            parse("tick=0 player_id=0 lagging_count=0 lagging_player_names=")
        elif name == "action_appended":
            tick, action, size = numbers(r"tick=(\d+) player_id=0 action_type=(\d+) slot_length=(\d+)")
            require(tick == self.sealed and size == len(self.pending) + 1, "incorrect action queue")
            self.pending.append(f"{size - 1}:0:{action}")
            self.submissions.append(action)
        elif name == "timeslot_sealed":
            slot = f"tick={self.sealed} action_count={len(self.pending)} actions={','.join(self.pending)}"
            require(fields == slot, f"incorrect seal at tick {self.sealed}")
            self.slots.append(slot)
            self.sealed += 1
            self.pending.clear()
        elif name == "timeslots_delivered":
            require(self.batch is None and self.sealed > self.received, "duplicate batch")
            self.batch = (f"player_id=0 batch_count={self.sealed - self.acked} batch_ticks="
                          + ",".join(map(str, range(self.acked, self.sealed))))
            require(fields == f"tick={self.sealed} {self.batch}", "invalid delivery")
        elif name == "timeslots_received":
            require(self.batch and fields == f"tick={self.executed} {self.batch}", "receipt differs from send")
            self.received, self.batch = self.sealed, None
        elif name == "timeslots_acked":
            count = self.received - self.acked
            ticks = ",".join(map(str, range(self.acked, self.received)))
            require(fields == f"tick={self.sealed} player_id=0 acked_count={count} acked_ticks={ticks}",
                    "acknowledgement differs from received ticks")
            self.acked = self.received
        elif name == "tick_executed":
            require(self.executed < self.received and self.slots and
                    fields == self.slots.popleft() + " paused=false", "execution differs from seal")
            require(self.checksum is None, "missing checksum verification")
            self.executed += 1
        elif name == "simulation_stopped":
            tick, ticks_after_win = numbers(r"tick=(\d+) ticks_after_win=(\d+)")
            require(self.stop_tick is None, "END-01 duplicate simulation_stopped")
            require(self.observation is not None and tick == self.executed - 1,
                    "END-01 simulation_stopped without an observed result or matching turn")
            require(self.outcome == "won" or ticks_after_win == 0, "END-01 loss counted victory updates")
            self.stop_tick, self.ticks_after_win = tick, ticks_after_win
        elif name == "checksum_sent":
            tick, = numbers(r"tick=(\d+) checksum=[0-9a-f]{32}")
            require(tick == self.executed - 1 == (self.events[name] - 1) * PERIOD, "checksum cadence")
            self.checksum = tick
        elif name == "checksums_verified":
            require(self.checksum is not None and fields == (
                f"tick={self.checksum} mismatch_found=false desynced_count=0 "
                "desynced_player_ids= indicator_player_id=-1"), "checksum mismatch or wrong tick")
            self.checksum = None
        elif name == "wave_started":
            level, source = parse(r"player_id=0 level=(\d+) source=(first|timer) dropped=false")
            require(source == ("timer" if self.level else "first"), "unexpected wave trigger")
            self.level = int(level)
            self.emit(name)
        elif name == "creep_spawned":
            index, total = numbers(fr"player_id=0 level={self.level} creep_index=(\d+) creep_count=(\d+)")
            self.creeps[self.level] += 1
            self.emit(name, index, total)
        elif name == "creep_removed":
            alive, state = numbers(fr"level={self.level} alive_count=(\d+) wave_state=([123])")
            self.emit(name, alive, state)
        elif name == "wave_income_paid":
            upkeep, interest, before, after = numbers(
                fr"player_id=0 level={self.level} upkeep=(\d+) interest=(\d+) gold_centi=(\d+)->(\d+)")
            require(after == min(99999900, before + 100 * (upkeep + interest)), "incorrect payout")
            self.emit(name)
        elif name == "balance_clamped":
            balance, requested, result = parse(r"player_id=0 balance=(gold_centi|tomes) requested=(-?\d+) clamped=(\d+)")
            cap = 99999900 if balance == "gold_centi" else 999999
            require(int(requested) != int(result) == max(0, min(cap, int(requested))), "incorrect clamp")
        elif name == "child_creep_created":
            level, = numbers(r"player_id=0 level=(\d+) kind=(?:broody|gravid|necromancer)")
            require(0 < level <= self.level, "invalid child level")
            self.creeps[level] += 1
        elif name == "lives_changed":
            amount, before, after, finished = parse(
                fr"amount=(-?{DECIMAL}) lives=({DECIMAL})->({DECIMAL}) finished=(true|false)")
            require(float(before) == self.lives and abs(max(0, self.lives + float(amount)) - float(after)) < 0.001,
                    "incorrect lives change")
            if self.outcome == "won" and self.stop_tick is None and self.lives > 0 and float(after) == 0:
                self.late_zero_lives = True
            self.lives = float(after)
            require(self.last_damage is None, "portal damage without leak")
            if amount.startswith("-"):  # A zero-damage leak is recorded as -0.
                self.last_damage = -float(amount)
            require((finished == "true") == bool(self.outcome), "wrong terminal flag")
        elif name in ("creep_killed", "creep_leaked"):
            detail = r"bounty=\d+" if name == "creep_killed" else f"damage_to_portal=({DECIMAL})"
            level, *damage, lives = parse(fr"player_id=0 level=(\d+) {detail} lives_after=({DECIMAL})")
            if damage:
                require(float(damage[0]) == self.last_damage, "leak disagrees with portal damage")
                self.last_damage = None
            require(self.creeps[int(level)] > 0 and float(lives) == self.lives, "invalid creep outcome")
            self.creeps[int(level)] -= 1
        elif name in ("game_won", "game_lost"):
            outcome = name.removeprefix("game_")
            require(self.outcome is None, f"END-01 second terminal outcome: {self.outcome} then {outcome}")
            lives, = parse(fr"level={self.level} lives=({DECIMAL}) finished_before=false")
            # A fatal leak emits game_lost before the lives_changed line.
            terminal_lives = float(lives)
            expected_lives = self.lives if outcome == "won" else 0
            require(terminal_lives == expected_lives and (outcome == "lost" or terminal_lives > 0),
                    "END-01 incorrect terminal lives")
            self.outcome = outcome
            self.emit("outcome", 1 if outcome == "won" else 2)
        elif name == "local_game_outcome_observed":
            require(self.observation is None, "END-01 duplicate local result")
            self.observation, = parse("player_id=0 team_id=0 outcome=(won|lost) finished=true neverending=false")
            require(self.observation == self.outcome, "END-01 local result disagrees with the terminal outcome")
            self.emit(name, 1 if self.observation == "won" else 2)
        else:
            raise ValueError(f"unexpected event in single-player game: {name}")

    def finish(self, verdict):
        require(self.outcome == self.observation == verdict and verdict in ("won", "lost"),
                "END-01 missing or inconsistent result")
        require(verdict != "lost" or self.lives == 0, "END-01 loss without zero lives")
        require(self.last_damage is None, "missing leak event")
        require(self.submissions == [8, 9, 2], "expected builder, wisdom and ready actions")
        require(self.sealed == self.received == self.executed > 0 and not self.pending and not self.batch,
                "incomplete turn")
        require(self.events["checksum_sent"] == self.events["checksums_verified"] ==
                (self.executed + PERIOD - 1) // PERIOD, "missing checksum")
        for name in ("host_state_changed", "timeslots_acked", "buff_applied", "creep_spawned", "creep_killed"):
            require(self.events[name], f"no {name} events")
        return {"outcome": verdict, "waves": self.level, "lines": self.line, "events": self.events,
                "replay_records": len(self.records)}

    def verify_shutdown(self, path):
        require(self.stop_tick is not None, "END-01 missing simulation_stopped")
        require(path.is_file(), "END-01 missing game-time snapshots")
        try:
            samples = json.loads(path.read_text())
        except ValueError as error:
            raise ValueError("END-01 invalid game-time snapshot file") from error
        require(isinstance(samples, list) and len(samples) >= 4 and
                len(samples) == self.executed - self.stop_tick + 1,
                "END-01 expected clock snapshots through at least two turns after the stop")
        frozen_time = None
        for tick, sample in enumerate(samples, self.stop_tick):
            require(isinstance(sample, list) and len(sample) == 2 and type(sample[0]) is int and sample[0] == tick,
                    f"END-01 missing or misplaced game-time snapshot at tick {tick}")
            time = sample[1]
            require(type(time) in (int, float) and 0 < time < math.inf,
                    f"END-01 invalid game time at tick {tick}")
            if frozen_time is None:
                frozen_time = time
            require(time == frozen_time, f"END-01 game time advanced after simulation_stopped at tick {tick}")
        return {"stop_tick": self.stop_tick, "ticks_after_win": self.ticks_after_win,
                "game_time": frozen_time, "turns_after_stop": len(samples) - 2,
                "victory": "verified" if self.outcome == "won" else "not_exercised",
                "late_zero_lives": self.late_zero_lives, "final_lives": self.lives}


def read_log(path, verdict, shutdown_path=None):
    match = Match()
    with path.open("rb") as stream:
        for raw in iter(lambda: stream.readline(65537), b""):
            try:
                require(len(raw) <= 65536 and raw.endswith(b"\n"), "truncated or oversized event")
                match.consume(raw[:-1].decode("utf-8"))
            except ValueError as error:
                raise ValueError(f"line {match.line}: {error}") from error
    summary = match.finish(verdict)
    if shutdown_path is not None:
        summary["end01"] = match.verify_shutdown(shutdown_path)
    return match.records, summary


def replay(records, jar, output, last_wave=LAST_WAVE):
    require(records, "no wave records")
    shutil.copyfile(MODEL, output / MODEL.name)
    rows = [f'[kind |-> "{kind}", level |-> {level}, a |-> {a}, b |-> {b}]'
            for _, kind, level, a, b in records]
    (output / "Replay.tla").write_text(
        "---- MODULE Replay ----\nEXTENDS PlaytestTrace\nRecorded == <<\n" + ",\n".join(rows) + "\n>>\n====\n")
    (output / "Replay.cfg").write_text(
        f"SPECIFICATION Spec\nCONSTANTS Trace <- Recorded\n LastWave = {last_wave}\nINVARIANT Accounting\n")
    (output / "lines.json").write_text(json.dumps([r[0] for r in records]))
    with tempfile.TemporaryDirectory() as tmp:
        result = subprocess.run(
            ["java", "-Xmx2g", f"-Djava.io.tmpdir={tmp}", "-XX:+UseParallelGC", "-cp",
             str(jar.resolve(strict=True)), "tlc2.TLC", "-metadir", str(Path(tmp) / "states"), "Replay"],
            cwd=output, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=300)
    (output / "tlc.log").write_text(result.stdout)
    if result.returncode or "Model checking completed. No error has been found." not in result.stdout:
        positions = re.findall(r"/\\ pos = (\d+)", result.stdout)
        pos = int(positions[-1]) if positions else None
        line = records[min(pos, len(records) - 1)][0] if pos is not None else "unknown"
        raise ValueError(f"TLC failed near raw line {line}, see tlc.log")
