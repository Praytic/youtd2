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
    matches = re.findall(
        rf"^{re.escape(declaration)}(?=\W).*?(?=^[^\s#]|\Z)", source, re.M | re.S
    )
    if len(matches) != 1:
        raise ValueError(f"Expected one declaration of {declaration}")
    return matches[0].rstrip() + "\n"


def prepare(project):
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
    shutil.copy(HERE / "smoke/scenario.gd.in", project / "scenario.gd")
    actions = (ROOT / "src/actions/action.gd").read_text()
    action = "class Action:\n" + "".join(
        "\t" + line + "\n" for name in ("Field", "Type")
        for line in re.search(rf"^enum {name} \{{.*?^\}}", actions, re.M | re.S)[0].splitlines()
    )
    host = (SCENE / "game_host.gd").read_text()
    client = (SCENE / "game_client.gd").read_text()
    host_code = (HERE / "smoke/host.gd.in").read_text() + "\n" + action
    host_code += re.search(r"^enum HostState \{.*?^\}", host, re.M | re.S)[0] + "\n"
    for name in ("receive_action", "receive_ping", "_save_timeslot",
                 "_update_state_running", "_on_alive_check_timer_timeout"):
        host_code += extract(host, "func " + name)
    (project / "host.gd").write_text(host_code)
    client_code = (HERE / "smoke/client.gd.in").read_text() + "\n" + action
    client_code += '@rpc("authority", "call_local", "reliable")\n'
    client_code += extract(client, "func receive_timeslots") + extract(client, "func _do_tick")
    (project / "client.gd").write_text(client_code)


def record(engine, output):
    output.unlink(missing_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        project = work / "project"
        prepare(project)
        result = subprocess.run(
            [engine, "--headless", "--path", str(project), "--quit-after", "120"],
            env={**os.environ, "XDG_DATA_HOME": str(work / "data")},
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=30,
        )
        print(result.stdout, end="")
        trace = work / "data/godot/app_userdata/YouTD2Trace/sim_trace.log"
        if (result.returncode or "ERROR:" in result.stdout
                or "LOCKSTEP_SCENARIO_COMPLETE" not in result.stdout.splitlines()
                or not trace.is_file() or trace.stat().st_size == 0):
            raise RuntimeError("Godot did not complete the lockstep scenario")
        output.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(trace, output)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("--godot", default="godot")
    args = parser.parse_args()
    record(args.godot, args.output)
