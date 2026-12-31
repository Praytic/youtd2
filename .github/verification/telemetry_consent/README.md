# Telemetry consent pilot

Run the settings scene with Godot 4.3.

```sh
godot --path .github/verification/telemetry_consent
```

Diagnostics and gameplay each start disabled. The scene has its own Godot user data directory and stores each grant in a separate versioned config file. Changing a setting takes effect in the running scene. A gameplay grant applies when the next solo match starts. Switching the setting off discards pending records in that category immediately. Multiplayer gameplay capture is always disabled.

The Godot test harness supplies synthetic counters and fixture IDs. Each channel holds at most eight waiting records and one mock request in flight. The mock sink keeps its last 32 records in memory. The JavaScript probe models a deferred diagnostics adapter using an injected local mock factory. Its factory is first called on a valid, consented send. The pilot runs outside the game project and the production web shell.

Run the local checks from the repository root with Godot 4.3 and Node installed.

```sh
python3 -m unittest discover -s .github/verification -p test_telemetry_consent.py -v
```
