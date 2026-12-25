#!/usr/bin/env python3
"""Run the bounded TLC suite and optionally reuse trusted, exact passing results."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[2]
DESIGN = {
    "ArcaneBook": ("ArcaneBook",),
    "Consistency": ("Consistency",),
    "Economy": ("Economy", "EconomyRandom"),
    "Lockstep": ("Lockstep", "LockstepGameOver", "LockstepGameOverPause"),
    "Session": ("Session", "SessionOnline"),
    "Towers": ("Towers",),
    "Waves": ("Waves",),
}
SAMPLES = {
    "ArcaneBook": ("ArcaneBookTrace",),
    "Consistency": ("ConsistencyTrace",),
    "Economy": ("EconomyTrace", "EconomyTraceRandom"),
    "Lockstep": ("LockstepTrace", "LockstepTraceGameOver", "LockstepTraceLoss", "LockstepTraceLossAfterWin"),
    "Session": ("SessionTrace", "SessionTraceOnline"),
    "Towers": ("TowersTrace",),
    "Waves": ("WavesTrace",),
}
BAD_RECORDS = {
    "ArcaneBook": 1,
    "Consistency": 6,
    "Economy": 2,
    "Lockstep": 7,
    "Session": 2,
    "Towers": 10,
    "Waves": 21,
}
# Bad configs in addition to <family>TraceBad, with the record each must fail on.
EXTRA_BAD_RECORDS = {
    "Lockstep": {
        "LockstepTraceGameOverBad": 7,
        "LockstepTraceLossBad": 7,
        "LockstepTraceLossAfterWinBad": 7,
    },
}
FINDINGS = {
    "Consistency": ("AllViewsAgreeOnDropsInv", "NoSilentDropInv", "CheckedDivergenceDetectedInv"),
    "Session": ("AllViewsAgreeInv",),
    "Towers": ("AuraInRangeInv", "PurgeMostRecentInv", "DupMapCompleteInv", "NoZeroApplyEffectInv"),
    "Waves": ("NoCreepsAfterFinishInv", "WonNotLostInv"),
}

# These message codes and severities are from the pinned TLC 2.19 -tool format.
MESSAGE = re.compile(
    r"^@!@!@STARTMSG (\d+):(\d+) @!@!@\r?\n"
    r"(.*?)^@!@!@ENDMSG \1 @!@!@$",
    re.MULTILINE | re.DOTALL,
)
INVARIANT_HEADER = re.compile(r"(?m)^[ \t]*(INVARIANTS?|PROPERT(?:Y|IES))\b")
CHECK_DEADLOCK = re.compile(r"(?m)^[ \t]*CHECK_DEADLOCK[ \t]+FALSE\b")


@dataclass(frozen=True)
class Check:
    family: str
    config: str
    module: str
    record: int | None = None
    invariant: str | None = None

    @property
    def name(self):
        if self.invariant:
            return f"{self.config}-{self.invariant}"
        return self.config

    @property
    def positive(self):
        return self.record is None and self.invariant is None


def family_suite():
    """Checks defined by the top-level family tables."""
    for family, configs in DESIGN.items():
        yield from (Check(family, name, family) for name in configs)
        trace = f"{family}Trace"
        yield from (Check(family, name, trace) for name in SAMPLES[family])
        yield Check(family, f"{trace}Bad", trace, record=BAD_RECORDS[family])
        for name, record in EXTRA_BAD_RECORDS.get(family, {}).items():
            yield Check(family, name, trace, record=record)
        for invariant in FINDINGS.get(family, ()):
            yield Check(family, f"{family}Findings", family, invariant=invariant)


def suite():
    yield from family_suite()
    # Run skill checks in the existing Towers job without multiplying
    # the lifecycle model's state space by the skill's timers.
    yield Check("Towers", "Parasite", "Parasite")
    yield Check("Towers", "ParasiteTrace", "ParasiteTrace")
    yield Check("Towers", "ParasiteTraceBad", "ParasiteTrace", record=4)


def read_configs(spec, checks):
    expected = {f"{check.config}.cfg" for check in checks}
    actual = {path.relative_to(spec).as_posix() for path in spec.rglob("*.cfg")}
    if actual != expected:
        raise ValueError(f"unclassified configs: {sorted(actual - expected)}; missing: {sorted(expected - actual)}")
    return {path: (spec / path).read_bytes() for path in sorted(expected)}


def isolated_config(check, source):
    if not check.invariant:
        return source
    config = source.decode("utf-8").replace("\r\n", "\n")
    headers = list(INVARIANT_HEADER.finditer(config))
    deadlock = CHECK_DEADLOCK.search(config)
    if len(headers) != 1 or headers[0][1] != "INVARIANTS" or not deadlock or headers[0].end() > deadlock.start():
        raise ValueError(f"{check.config}.cfg needs one INVARIANTS block followed by CHECK_DEADLOCK FALSE")
    start = headers[0].end()
    end = deadlock.start()
    names = re.sub(r"\\\*[^\n]*", "", config[start:end]).split()
    findings = [name for name in names if name != "TypeOK"]
    if sorted(findings) != sorted(FINDINGS[check.family]):
        raise ValueError(f"{check.config}.cfg findings differ from the suite: {findings}")
    selected = "".join(f"    {name}\n" for name in names if name in ("TypeOK", check.invariant))
    return (config[:start] + "\n" + selected + config[end:]).encode("utf-8")


def classify(check, status, output):
    messages = MESSAGE.findall(output)
    if len(messages) * 2 != len(re.findall(r"^@!@!@(?:STARTMSG|ENDMSG)\b", output, re.M)):
        return "incomplete TLC protocol messages"
    if not messages or messages[-1][:2] != ("2186", "0"):
        return "missing TLC completion message"
    if sum(code == "2219" and kind == "0" for code, kind, _ in messages) != 1:
        return "missing SANY completion message"

    errors = [(code, body.strip()) for code, kind, body in messages if kind in ("1", "2")]
    states = [body for code, kind, body in messages if code == "2217" and kind == "4"]
    completed = [body for code, kind, body in messages if code == "2193" and kind == "0"]
    if check.positive:
        counts = [body for code, kind, body in messages if code == "2199" and kind == "0"]
        if (
            status == 0 and not errors and not states
            and len(completed) == 1
            and completed[0].startswith("Model checking completed. No error has been found.")
            and len(counts) == 1
            and re.fullmatch(
                r"[\d,]+ states generated, [1-9][\d,]* distinct states found, 0 states left on queue\.",
                counts[0].strip(),
            )
        ):
            return None
    elif completed:
        return "TLC reported successful completion for an expected counterexample"
    elif check.record is not None:
        expected_errors = [
            ("2114", "Deadlock reached."),
            ("2121", "The behavior up to this point is:"),
        ]
        if status == 11 and errors == expected_errors and states:
            last_record = re.findall(r"^/\\ ln = (\d+)$", states[-1], re.M)
            if last_record == [str(check.record - 1)]:
                return None
            return f"expected deadlock on record {check.record}, final consumed record: {last_record}"
    elif check.invariant:
        expected_errors = [
            ("2110", f"Invariant {check.invariant} is violated."),
            ("2121", "The behavior up to this point is:"),
        ]
        if status == 12 and errors == expected_errors and states:
            return None

    return f"unexpected TLC result (exit {status}, errors {errors})"


def closure(module, modules):
    pending = [module]
    found = set()
    while pending:
        name = pending.pop()
        if name in found:
            continue
        found.add(name)
        # Local EXTENDS and INSTANCE names must appear literally in the source.
        # Include any local name mentioned in the source, even in a comment.
        names = set(re.findall(rb"[A-Za-z_][A-Za-z0-9_]*", modules[name]))
        pending.extend(candidate for candidate in modules if candidate.encode() in names and candidate not in found)
    return found


def cache_key(check, config, modules, settings):
    def digest(data):
        return hashlib.sha256(data).hexdigest()

    key = {
        "config": (check.config, digest(config)),
        "expectation": (check.record, check.invariant),
        "module": check.module,
        # Adding a local module can shadow a standard module from the jar.
        "local_modules": sorted(modules),
        "dependencies": {name: digest(modules[name]) for name in closure(check.module, modules)},
        "settings": settings,
    }
    return digest(json.dumps(key, sort_keys=True).encode())


def load_cache(path):
    if path is None:
        return {}
    try:
        data = json.loads(path.read_text())
        if isinstance(data, dict):
            return data
    except (OSError, ValueError):
        pass
    return {}


def java_environment():
    env = os.environ.copy()
    # These variables can change module resolution or JVM behavior outside the key.
    for name in ("JDK_JAVA_OPTIONS", "JAVA_TOOL_OPTIONS", "_JAVA_OPTIONS", "TLA_LIBRARY"):
        env.pop(name, None)
    env["LC_ALL"] = "C"
    return env


def run_check(check, config, modules, args, command, env, settings, prior):
    log = args.logs / f"{check.name}.log"
    key = cache_key(check, config, modules, settings)
    success = "passed"
    if check.record is not None:
        success = f"deadlocked on record {check.record} as expected"
    if check.invariant:
        success = f"violated {check.invariant} as expected"
    if prior.get(check.name) == key:
        result = f"{success} (exact trusted main result)"
        log.write_text(f"{result}\nCache key: {key}\n")
        return result, key, True

    reason = "verification inputs changed" if check.name in prior else "no trusted main result"
    print(f"{check.name}: running TLC ({reason})", flush=True)
    with tempfile.TemporaryDirectory(prefix="youtd2-tlc-") as directory:
        work = Path(directory)
        for name, source in modules.items():
            (work / f"{name}.tla").write_bytes(source)
        name = f"{check.config}.cfg"
        (work / name).write_bytes(config)
        # Each process gets its own state directory and Java tmpdir.
        full_command = [
            command[0], f"-Djava.io.tmpdir={directory}", *command[1:],
            "-metadir", "states", "-config", name, f"{check.module}.tla",
        ]
        with log.open("w") as output:
            try:
                result = subprocess.run(
                    full_command, cwd=work, env=env, stdout=output,
                    stderr=subprocess.STDOUT, timeout=args.timeout, check=False,
                )
            except subprocess.TimeoutExpired:
                output.write(f"\nTLC timed out after {args.timeout}s\n")
                return f"timed out after {args.timeout}s", None, False
            except OSError as error:
                output.write(f"\n{error}\n")
                return f"could not start TLC: {error}", None, False

    error = classify(check, result.returncode, log.read_text(errors="replace"))
    if error:
        return error, None, False
    return success, key, True


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--jar", type=Path, required=True)
    select = parser.add_mutually_exclusive_group()
    select.add_argument("--family", choices=DESIGN)
    select.add_argument("--config", help="one config name, with or without the .cfg suffix")
    parser.add_argument("--logs", type=Path, default=Path("verification-logs/tlc"))
    parser.add_argument("--cache-in", type=Path, help="JSON result manifest from a trusted main run")
    parser.add_argument("--cache-out", type=Path, help="write exact passing result keys to this JSON file")
    parser.add_argument("--jobs", type=int, default=1, help="parallel TLC processes")
    parser.add_argument("--workers", type=int, default=2, help="workers per TLC process")
    parser.add_argument("--heap-mb", type=int, default=2200, help="Java heap per TLC process")
    parser.add_argument("--timeout", type=int, default=420, help="seconds allowed per TLC process")
    args = parser.parse_args()
    if min(args.jobs, args.workers, args.heap_mb, args.timeout) < 1:
        parser.error("--jobs, --workers, --heap-mb and --timeout must be positive")

    jar = args.jar.resolve()
    spec = ROOT / "spec"
    checks = list(suite())
    try:
        configs = read_configs(spec, checks)
        if args.family:
            checks = [check for check in checks if check.family == args.family]
        if args.config:
            checks = [check for check in checks if check.config == args.config.removesuffix(".cfg")]
        if not checks:
            parser.error("no matching TLC checks")
        modules = {path.stem: path.read_bytes() for path in spec.glob("*.tla")}
        for check in checks:
            if check.module not in modules:
                raise ValueError(f"missing TLC module {check.module}.tla")
        work = [(check, isolated_config(check, configs[f"{check.config}.cfg"])) for check in checks]
        java_env = java_environment()
        java = subprocess.run(
            ["java", "-version"], env=java_env, stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT, text=True, timeout=30, check=True,
        ).stdout
        command = [
            "java", "-Dfile.encoding=UTF-8", "-XX:+UseParallelGC", f"-Xmx{args.heap_mb}m",
            "-cp", str(jar), "tlc2.TLC",
            "-tool", "-workers", str(args.workers), "-fp", "0",
        ]
        settings = {
            "jar": hashlib.sha256(jar.read_bytes()).hexdigest(),
            "runner": hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),
            "workflow": hashlib.sha256((ROOT / ".github/workflows/verify.yml").read_bytes()).hexdigest(),
            "java": java,
            "os": (platform.system(), platform.machine()),
            "command": [part for part in command if part != str(jar)],
            "timeout": args.timeout,
        }
        args.logs.mkdir(parents=True, exist_ok=True)
        prior = load_cache(args.cache_in)
        results = {}

        def execute(item):
            check, config = item
            reason, key, passed = run_check(check, config, modules, args, command, java_env, settings, prior)
            return check, reason, key, passed

        with ThreadPoolExecutor(max_workers=args.jobs) as pool:
            failed = False
            for check, reason, key, passed in pool.map(execute, work):
                print(f"{check.name}: {'PASS' if passed else 'FAIL'} - {reason}", flush=True)
                if key:
                    results[check.name] = key
                failed |= not passed
        if args.cache_out and not failed:
            args.cache_out.parent.mkdir(parents=True, exist_ok=True)
            args.cache_out.write_text(json.dumps(results, indent=2, sort_keys=True) + "\n")
        return int(failed)
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        parser.exit(1, f"TLC verification failed: {error}\n")


if __name__ == "__main__":
    raise SystemExit(main())
