"""Run production lockstep methods in an isolated Godot scene without game assets."""

import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
SCENE = ROOT / "src/game_scene"


def extract(source, declaration):
    # Keep whole method bodies. Renames and missing entry points must fail CI.
    # Multiline declarations can end at column zero with ), } or ].
    matches = re.findall(
        rf"^{re.escape(declaration)}(?=\W).*?(?=^[^\s#)}}\]]|\Z)", source, re.M | re.S
    )
    if len(matches) != 1:
        raise ValueError(f"Expected one declaration of {declaration}")
    return matches[0].rstrip() + "\n"


def prepare_project(project):
    singletons = project / "src/singletons"
    singletons.mkdir(parents=True)
    for name in ("sim_bus.gd", "trace_recorder.gd"):
        shutil.copy(ROOT / "src/singletons" / name, singletons / name)
    (project / "project.godot").write_text(
        'config_version=5\n[application]\nconfig/name="YouTD2Trace"\n'
        'config/trace_logging=true\nrun/main_scene="res://scenario.tscn"\n'
        '[autoload]\nSimBus="*res://src/singletons/sim_bus.gd"\n'
    )
    (project / "scenario.tscn").write_text(
        '[gd_scene load_steps=2 format=3]\n'
        '[ext_resource type="Script" path="res://scenario.gd" id="1"]\n'
        '[node name="Scenario" type="Node"]\nscript = ExtResource("1")\n'
    )


def prepare(project, network=False):
    prepare_project(project)
    if not network:
        shutil.copy(HERE / "smoke/scenario.gd.in", project / "scenario.gd")
    actions = (ROOT / "src/actions/action.gd").read_text()
    action = "class Action:\n" + "".join(
        "\t" + line + "\n" for name in ("Field", "Type")
        for line in re.search(rf"^enum {name} \{{.*?^\}}", actions, re.M | re.S)[0].splitlines()
    )
    host = (SCENE / "game_host.gd").read_text()
    client = (SCENE / "game_client.gd").read_text()
    template = "network" if network else "host"
    host_code = (HERE / f"smoke/{template}.gd.in").read_text() + "\n" + action
    host_code += re.search(r"^enum HostState \{.*?^\}", host, re.M | re.S)[0] + "\n"
    methods = ["receive_action", "_save_timeslot", "_update_state_running",
               "_on_alive_check_timer_timeout"]
    if network:
        host_code += extract(host, "const LAG_TIME_MSEC")
        methods += ["_get_player_name_list", "_get_lagging_players",
                    "receive_timeslot_checksum", "_verify_checksums"]
    else:
        methods.append("receive_ping")
    for name in methods:
        if network and name == "receive_timeslot_checksum":
            host_code += '@rpc("any_peer", "call_local", "reliable")\n'
        host_code += extract(host, "func " + name)
    (project / "host.gd").write_text(host_code)
    client_code = (HERE / "smoke/client.gd.in").read_text() + "\n" + action
    client_code += '@rpc("authority", "call_local", "reliable")\n'
    client_code += extract(client, "func receive_timeslots") + extract(client, "func _do_tick")
    if network:
        client_code += "func _update_state():\n\tpass\n"
        client_code += (HERE / "smoke/hud.gd.in").read_text()
        for name in ("set_lagging_players", "receive_drop_player_notification"):
            client_code += '@rpc("authority", "call_local", "reliable")\n'
            client_code += extract(client, "func " + name)
    else:
        client_code += (HERE / "smoke/lockstep_game_over.gd.in").read_text() + "\n"
        for name in ("TICKS_PER_SECOND", "TICKS_BEFORE_STOP_AFTER_WIN"):
            client_code += extract(client, "const " + name)
        for name in ("_game_is_stopped_by_game_over", "_all_teams_finished", "_any_team_won",
                     "_count_tick_after_game_over", "_emit_simulation_stopped", "_update_state"):
            client_code += extract(client, "func " + name)
        client_code += ('@rpc("authority", "call_local", "reliable")\n'
                        'func set_lagging_players(_names: Array):\n\tpass\n')
    (project / "client.gd").write_text(client_code)


def check_errors(stdout, expected):
    # The negative cases exercise real push_error paths. Allow only those
    # exact diagnostic lines, in order and with the expected multiplicity.
    actual = [line for line in stdout.splitlines() if "ERROR:" in line]
    return actual == ["ERROR: " + message for message in expected]


def record(engine, output, family="Lockstep", setup=prepare, expected_errors=()):
    output.unlink(missing_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        project = work / "project"
        setup(project)
        result = subprocess.run(
            [engine, "--headless", "--path", str(project), "--quit-after", "120"],
            env={**os.environ, "XDG_DATA_HOME": str(work / "data")},
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=30,
        )
        print(result.stdout, end="")
        trace = work / "data/godot/app_userdata/YouTD2Trace/sim_trace.log"
        if trace.is_file():
            output.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(trace, output)
        if (result.returncode or not check_errors(result.stdout, expected_errors)
                or f"{family.upper()}_SCENARIO_COMPLETE" not in result.stdout.splitlines()
                or not trace.is_file() or trace.stat().st_size == 0):
            raise RuntimeError(f"Godot did not complete the {family} scenario")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("--godot", default="godot")
    args = parser.parse_args()
    record(args.godot, args.output)
