# YouTD2 TLA+ specification

Built incrementally, one verified slice at a time, following the smart casual verification method (Howard et al., NSDI '25). Scope order is the riskiest core first: lockstep, economy, waves, then tower lifecycle, session lifecycle, and a client-visible consistency spec. Trace validation ties the spec to the game through the SimBus simulation event bus.

This file describes the spec as it stands. It is stable documentation: it is not appended to as work lands, it keeps no per-slice log, and its headers carry no dates or commit hashes. Findings are recorded in the modules and in the findings configs, and are referred to by commit hash, never by short labels.

## Modules

- `Lockstep.tla` / `Lockstep.cfg` / `LockstepGameOver.cfg` / `LockstepGameOverPause.cfg`, scope item 1: deterministic simulation step and serialized player actions. Host-sequenced timeslots (`src/game_scene/game_host.gd`), client tick gating and slot execution (`src/game_scene/game_client.gd`), serialized action dictionaries (`src/actions/action.gd`). Checked properties: desync safety (clients at the same tick executed the same actions, ran the same number of simulation updates, and agree on pause state; a slower client's applied sequence is a prefix of a faster one's), exactly-once and in-tick-order application, host action accounting, sealed-slot immutability, append-only applied sequences, and the end of the match (updates run until every team has finished, a win leaves its extra updates, nothing is simulated afterwards, and all clients stop at the same tick). Every deviation from textbook lockstep found in the code is enumerated in the module header.

- `Economy.tla` / `Economy.cfg` (build mode) / `EconomyRandom.cfg` (random mode), scope item 2: economy invariants. Per-player gold (centiunits in code), tomes, food and food cap, tower stash, element research, wave income, shared team lives; build/upgrade/sell/transform at fixed prices with the code's verify-vs-execute asymmetries. Checked properties: balances never negative (by silent clamping, not by checks), no tower-transaction cycle creates gold, because gold plus owned-tower cost value never exceeds starting gold plus external credits, tome conservation, the maintained food counter equals the sum over owned towers, stash conservation in random mode, and 0 lives implies game finished. Deviations are enumerated in the module header. Amounts are scaled down about 10x so TLC can exhaust the space and reach the clamps; one player is modeled because player economies interact only through shared lives (ownership checks), and two players exploded past exhaustive bounds.

- `Waves.tla` / `Waves.cfg` / `WavesFindings.cfg`, scope item 3: wave and creep lifecycle. Per-player wave state machines (`src/creeps/wave.gd`, `wave_spawner.gd`, `creep_spawner.gd`), team level/lives/win/lose and autospawn timer (`src/player/team.gd`), manual start gating (`src/actions/action_start_next_wave.gd`), portal damage and bounty (`src/creeps/creep.gd`, `src/unit/unit.gd`). Checked properties: every spawned registered creep is accounted for exactly once (alive/killed/leaked/removed-by-lose), Spawned/Finished waves spawned their full composition, waves start in level order, lives equal starting lives minus portal damage floored at 0, wave income is paid exactly once for waves finishing before the team finished and never for waves finishing after, bounty equals registered kills paid to the creep owner, and win/lose/finished consistency. Deviations are enumerated in the module header. `WavesFindings.cfg` checks two textbook expectations the code does not meet and is expected to fail with counterexamples; do not treat its failure as a regression.

- `Towers.tla` / `Towers.cfg` / `TowersFindings.cfg`, scope item 4: tower and buff lifecycle. One build slot (build/upgrade/transform/sell, level inheritance, fresh triggers buff, attack cooldown; items, buff groups, and buffs on the tower itself are enumerated but not modeled), one creep receiving an aura effect type, two normal buff types, and stacking-disabled duplicate instances, all inside the client's tick phase order (actions, timers, creeps, projectiles, towers). Checked properties: incremental modifier total equals the sum over active buffs, every created buff instance is active or cleaned up exactly once, buff-list order is exactly the active stacking types, remaining duration stays within the original, aura/permanent buffs are never purgable, buffs recorded as cast by the slot tower belong to its current generation, level is inherited across replacement, and expiry happens in the timers phase before towers act. Deviations are enumerated in the module header. `TowersFindings.cfg` checks four textbook expectations the code does not meet and is expected to fail with counterexamples; do not treat its failure as a regression.

- `Session.tla` / `Session.cfg` / `SessionOnline.cfg` / `SessionFindings.cfg`, scope item 5: multiplayer session lifecycle. Lobby (LAN ENet in `setup_lan_game.gd`, Nakama lobby and game matches in `setup_online_game.gd`), the host-built sorted peer list carried by the `start_game` RPC, the roster built from it in `game_scene.gd`, lagging-player waits and the manual ENet-only drop (`game_host.gd` / `game_client.gd` / `player_manager.gd`), plus `Player.drop()`. Checked properties: the host is in the lobby and in every roster, the roster is frozen at start and drawn from the lobby, an online game starts with exactly the lobby snapshot taken when start was pressed, the drop set only grows and never intersects the lagging set, every undropped peer holds the host's exact drop view, nobody is ever dropped in a Nakama session, and no drop is applied after the host is lost. Deviations are enumerated in the module header. `SessionFindings.cfg` checks one textbook expectation the code does not meet and is expected to fail with a counterexample; do not treat its failure as a regression.

- `Consistency.tla` / `Consistency.cfg` / `ConsistencyFindings.cfg`, scope item 6: client-visible consistency. The deliberately high-level second spec of the smart casual method: only what a player can observe on their own client (executed action effects and chat, pause state, the lagging-player indicator, drop views, the host-only desync indicator, the win/lose outcome), modeled as per-client snapshots of the deterministic state of the sealed action prefix, with no host queues or network state. Checked properties: every observation equals the deterministic state and pause state of the prefix it claims, clients observing the same prefix in the same divergence state agree, execution and observation are monotonic, drop and lagging views never invent entries, and the desync indicator exists only on the authority client and exactly when a checksum check found a mismatch. Deviations are enumerated in the module header. `ConsistencyFindings.cfg` checks three textbook expectations the code does not meet and is expected to fail with counterexamples; do not treat its failure as a regression.

- `EconomyTrace.tla` / `EconomyTrace.cfg` / `EconomyTraceRandom.cfg` / `EconomyTraceBad.cfg`, scope item 7: trace validation for the economy. A separate trace spec reuses the Economy actions, each gated on one preprocessed line of one player's trace log (economy actions executed or rejected, wave income paid), with silent steps for external gold and tome changes that no economy line records and assertions on the balances each line carries before and after. The bounded check reports a deadlock if a branch stops before consuming every line; the sample traces in the build and random configs validate, and the bad config, whose second build line carries the wrong gold after, is expected to fail with a deadlock on that line. Deviations between the log and the design spec are enumerated in the module header.

- `LockstepTrace.tla` / `LockstepTrace.cfg` / `LockstepTraceBad.cfg` / `LockstepTraceGameOver.cfg` / `LockstepTraceGameOverBad.cfg` / `LockstepTraceLoss.cfg` / `LockstepTraceLossBad.cfg` / `LockstepTraceLossAfterWin.cfg` / `LockstepTraceLossAfterWinBad.cfg`, scope item 7: trace validation for the lockstep core. A separate trace spec reuses the Lockstep actions, each gated on one preprocessed line of the host process trace log (actions appended or dropped, timeslots sealed, batches delivered, received and acked, turn ticks executed, checksums sent, host state changes, the simulation stopped by the end of the match), with silent steps for the work that one process log does not record and assertions on the state each line implies. The bounded check reports a deadlock if a branch stops before consuming every line; the sample trace in the main config validates, and the bad config, whose executed line swaps the two sealed actions, is expected to fail with a deadlock on that line. The two game over configs do the same for a finished match: the sample log validates, and the bad one, which stops the simulation one tick late, is expected to fail with a deadlock. The four loss configs cover a defeat and a loss of the last lives during the grace period after a win; their bad logs stop the simulation one tick early. Deviations between the log and the design spec are enumerated in the module header.

- `TowersTrace.tla` / `TowersTrace.cfg` / `TowersTraceBad.cfg`, scope item 7: trace validation for the tower and buff lifecycle. A separate trace spec reuses the Towers actions, each gated on one preprocessed record of a tower and buff trace log (tower built and sold, stacking-disabled instances added and removed with the unit buff list and map sizes after each change, aura decisions merged with their tick completion lines, the timer processing of a tick, buff applications created, and purges merged with their selection lines), with silent steps for the phase and tick advances no log line records, each bounded by the tick and phase the next record carries, and assertions on the state each record implies. The bounded check reports a deadlock if a branch stops before consuming every record; the sample trace in the main config validates, and the bad config, whose sell record claims the tower is still in the slot after the sell, is expected to fail with a deadlock on that record. Deviations between the log and the design spec are enumerated in the module header.

- `Parasite.tla` and `ParasiteTrace.tla` cover Slumbering Parasite in `src/towers/tower_behaviors/afflicted_obelisk.gd`. Tower family 121 uses abilities 103 through 106. Two hits one second apart refresh one visual buff. Each hit adds its own Nature vulnerability for three seconds. The Decay attack uses the current attack damage before removing the bonus from the original hit. A target queued for deletion skips both operations.

  The design checks all four tiers and both hit levels from 1 through 30. The target remains valid or becomes invalid just before either timeout. The Towers job runs the skill separately and saves its replay under `parasite/`. The fixture drives the damage signal and manual timers in Godot. It records the Nature multiplier in basis points and observes attack requests with fixed critical rolls. It leaves damage resolution, visual expiry and caster removal outside the check. The bad trace removes both bonuses at the first timeout and stops at record 4.

- `WavesTrace.tla` / `WavesTrace.cfg` / `WavesTraceBad.cfg`, scope item 7: trace validation for the wave and creep lifecycle. A separate trace spec reuses the Waves actions, each gated on one preprocessed record of a team trace log (waves started per player, creeps spawned and failing to spawn, creeps killed and leaked with the removal cluster merged into one record, child creeps merged into the death that created them), with silent steps for the start cooldown expiring and for player drops, and assertions on the state each record implies. The bounded check reports a deadlock if a branch stops before consuming every record; the sample trace in the main config validates, and the bad config, whose last kill record claims a creep is still alive after it, is expected to fail with a deadlock on that record. Deviations between the log and the design spec are enumerated in the module header.

- `SessionTrace.tla` / `SessionTrace.cfg` / `SessionTraceOnline.cfg` / `SessionTraceBad.cfg`, scope item 7: trace validation for the session lifecycle. A separate trace spec reuses the Session actions, each gated on one preprocessed record of a merged multi-process trace log (host state lines split into one waiting record per lagging player, lagging lists received by clients, local game outcome lines), with silent steps for the lobby, transfer and game start that no line records and for the drop that no line names, each bounded by the record that can first observe its effect, and assertions on the state each record implies. The bounded check reports a deadlock if a branch stops before consuming every record; the sample traces in the local and online configs validate, and the bad config, whose first received lagging list names the wrong peer, is expected to fail with a deadlock on that record. Deviations between the log and the design spec are enumerated in the module header.

- `ConsistencyTrace.tla` / `ConsistencyTrace.cfg` / `ConsistencyTraceBad.cfg`, scope item 7: trace validation for the client-visible consistency spec. A separate trace spec reuses the Consistency actions, each gated on one preprocessed record of a merged multi-process trace log (actions appended or dropped, slots sealed, ticks executed with the observation snapshot they make possible, checksums verified, local game outcomes observed, host waiting and lagging lists received), with composed steps for the disconnect and the observation a record implies and asserting stutters for repeated lagging sends, and assertions on the state each record implies. The bounded check reports a deadlock if a branch stops before consuming every record; the sample trace in the main config validates, and the bad config, whose outcome record claims a loss after a win line, is expected to fail with a deadlock on that record. Deviations between the log and the design spec are enumerated in the module header.

- `ArcaneBook.tla` / `ArcaneBook.cfg` and `ArcaneBookTrace.tla` / `ArcaneBookTrace.cfg` / `ArcaneBookTraceBad.cfg`: Arcane Book of Power (item 2006) knowledge tome award. The book grants eight tomes, capped by the real player balance limit. The smoke scenario runs three consecutive consumes using production methods, crossing the cap and consuming at the cap, checks both clamp events, and replays the exact before/after values. Ownership and item removal are outside this slice.

## Continuous verification

The Verify workflow checks pull requests and pushes to main. The nightly run starts at 09:17 UTC and runs the full suite without cached results. A manual run verifies the selected revision and cannot publish. Set `Verification` as a required status check on main to block a merge after a failed job.

Run from the repository root with Python 3.11 or later, Java 21, Godot 4.3 and the TLA+ tools 1.7.4 jar. Keep the logs outside the game directory.

```sh
export TLA2TOOLS_JAR=/path/to/tla2tools.jar
python3 -m unittest discover -s .github/verification -p 'test_*.py'
python3 .github/verification/coverage_check.py
for family in ArcaneBook Consistency Economy Lockstep Session Towers Waves; do
  python3 .github/verification/simulate.py --family "$family" --godot godot \
    --jar "$TLA2TOOLS_JAR" --output "../replay/$family" || exit 1
done
python3 .github/verification/tlc.py --jar "$TLA2TOOLS_JAR" --logs ../tlc-logs --timeout 1200
```

Use `--family Lockstep` to run a single family. The runner separates findings by invariant. A negative example must fail at the expected record or property. A timeout, tool error or unexpected pass fails the job. A successful main push saves result keys. Each key covers the effective config, local dependencies, expected outcome, runner, workflow and toolchain. A miss starts from the initial states. The game trace always runs again.

### Coverage review

[coverage.json](coverage.json) maps scripts to selected properties and recorder events. Paths omit the initial `src/` and final `.gd`. The shared scripts serve all models. An entry describes partial coverage. Keep missing behaviors visible in the limits and list scripts with no mapping under `unmodeled`.

Run `python3 .github/verification/coverage_check.py --base origin/main` after committing a change. For each affected family, update its model, trace module or replay test. If behavior did not change, record a reason for review under `rationales`. Use the full path as the key and an object with `sha256` and `reason` as the value. The checker prints the required digest. Stale entries and unrelated edits cannot satisfy this check. A reviewer still needs to judge the behavior.

### Runtime scope

Each family runs in a fresh Godot project. The project loads the game's SimBus, trace recorder and selected methods from the checked-out revision. Fixtures supply the scene, inputs and services that need assets or a network. The scenarios exercise small parts of a match. They do not run the full game, connect to a server or load player data.

| Family | Scenario | Limits |
| --- | --- | --- |
| Consistency | Two clients execute the same upgrade action. The host collects and compares both checksums. | One process. Each client hashes its list of actions. |
| Economy | Build two towers, reject a third for lack of gold, sell one, collect income and research an element. | Build mode. The three tower prices come from the game table. |
| Lockstep | Append two actions, seal and deliver a turn, execute it, acknowledge it and drop an action during a wait. | One local client. The fixture supplies lag and action effects. |
| Session | Detect a late peer and show the wait. In the LAN run, receive a drop and resume. In the online run, keep waiting. | Fixed roster and contact times. The model supplies the lobby steps. |
| Towers | Build and sell a tower, apply duplicate buffs and an aura, purge two debuffs in order and remove the aura on sale. | Two ticks, one target and fixed tower prices. |
| Waves | Start a wave for two players, leak one creep, kill seven and win after the timer starts the second wave. | Fixed paths and groups of two creeps. One leak costs one model life. |

The Economy adapter counts ten gold as one model unit and checks the remainder before replay. It shifts the initial tome balance by 20 and maps the wave award from eight to two and the first research cost from 20 to two. The recorded tower tome cost stays at four.

Each parser checks the event sequence and maps the observed values to its trace module. Missing records, engine errors and failed replays fail verification. The workflow runs all six jobs in parallel on every PR, main push, manual run and nightly run. These jobs always record new traces. Only the separate model checks use cached results.

Download the family artifact, such as `economy-<sha>`, for `sim_trace.log`, the Godot and TLC output in `tlc.log`, and the model files. Session puts its second replay in `online/`. To repeat a completed conversion, run `java -cp "$TLA2TOOLS_JAR" tlc2.TLC Replay` in the extracted directory with an absolute jar path. A failure before conversion can leave only the log files.

### Event coverage

Six extra cases run alongside the seven base runs. Each case has its own directory in the family artifact.

| Case | Required evidence |
| --- | --- |
| Economy/clamp | A gold and tome request past each limit, with the resulting balance visible in the next action |
| Waves/child | A child creep appears and dies without changing the registered wave count |
| Waves/failed | A missing creep scene produces a failed spawn while the other player keeps spawning |
| Waves/loss | A fatal leak ends the game and removes the remaining creeps |
| Consistency/desync | Two ENet peers send different checksums for the same turn and both receive the notification |
| Session/outcome | The local team reports its loss. A remote loss produces no local observation. |

The aggregate check reads the fresh logs from all six jobs. Every signal declared in `sim_bus.gd` must appear at least once. The job summary lists each signal and the cases that emitted it. This measures event types. It does not measure source lines or every possible argument.

The adapters check raw values that the bounded models omit. For example, the clamp case checks exact caps and replays the resulting purchases. The desync case replays the common turn through TLC. The adapter checks the mismatch, indicator and both notifications because the model cannot express an injected divergence. Only the two negative cases accept their exact expected engine diagnostics.

### Nightly release

Every scheduled run on main plays a full match after the six verification jobs pass. It needs the `RCLONE_GDRIVE_CONF` secret for `gdrive:assets`, even when publishing is off. Pull requests never load these assets. Use only assets and client settings approved for distribution. The game expects a `key,value` header and three client settings in `assets/secrets/secrets.csv`.

The runner opens the title screen in a temporary copy and starts a single-player game in Build mode on Beginner. It uses seed 42973 and the full 120-wave setting. The game starts its own PlaytestBot with random items. The driver checks that the bot built towers, selects a builder and votes to start. A loss can end the match early. A win requires the final wave. A timeout or missing result fails the run.

Python checks each event, including turn delivery and execution, checksum results, income and portal damage. TLC replays wave starts, spawns, removals, payouts and the outcome against [PlaytestTrace](playtest/PlaytestTrace.tla). This replay checks wave accounting. It does not model every item, spell or multiplayer interaction.

Godot 4.3 can retain `src/towers/event.gd` after the match. The runner reports a warning only for that exact shutdown diagnostic after a terminal result. Other engine errors during play fail the job.

The `playtest-<sha>` artifact keeps the trace, event counts, engine diagnostics and TLC replay for seven days. `lines.json` maps each replay record to its line in `sim_trace.log`. A failed run can leave partial results. To repeat the match on Linux with the assets in place, use Godot 4.3 and a new output directory outside the checkout.

```sh
python3 -B .github/verification/playtest.py --godot /path/to/godot \
  --jar "$TLA2TOOLS_JAR" --output ../fresh-playtest
```

Publishing stays off until the repository variable `YOUTD2_NIGHTLY_RELEASES` is `true`. A failed playtest blocks export and publication. The build fetches the pinned engine, templates and WebRTC extension.

After verification, the scheduled run identifies a candidate by its main commit and asset digest. An existing public release for that candidate skips export. The package job checks the Windows, Linux, macOS and web archives. The publish job checks their hashes and the current main revision before publishing a nightly prerelease. An interrupted draft can be retried.

## Running TLC

TLC needs a Java runtime and tla2tools.jar from the TLA+ tools release:

```
cd spec
java -jar tla2tools.jar -config Lockstep.cfg Lockstep.tla
```

`Lockstep.cfg` bounds: 2 clients (with client symmetry), turn length 3 (multiplayer), ticks 0-3 (slots at 0 and 3, free-run ticks 1-2), 2 action ids with Normal/Pause/Unpause kinds. The host may start, stop for lag, and resume at any point; slot batches and acks act on the current queue/last-received snapshot, which over-approximates reliable-RPC delay and resend duplication (never loss). At these bounds TLC passes: 492,680 distinct states, depth 25. Larger bounds (more ticks, actions, clients) explode combinatorially under exhaustive checking and are future simulation-mode work, per the method's bounded-plus-simulation pairing.

`LockstepGameOver.cfg` bounds: 2 clients and 2 teams (with symmetry for both), turn length 2, ticks 0-3, 1 action id, 1 extra update after a win (scaled down from 180), and every combination of the updates after which each team finishes and runs out of lives. `Lockstep.cfg` keeps one team which never finishes, so its state space does not grow. At these bounds TLC passes: 3,681,360 distinct states, depth 24. `LockstepGameOverPause.cfg` has 1 team, turn length 1, ticks 0-2 and 2 action ids, so that a pause and an unpause fit into the updates after a win: 15,322,880 distinct states, depth 22.

`Economy.cfg` / `EconomyRandom.cfg` bounds: 1 player, gold 10/18 cap, tomes 7/12 (build) or 5/10 (random), food cap 4/6 max, lives 3, 1 wave payout, bounty budget 2 (build) or 1 (random), stash 1 copy of each of 4 tower kinds, no extra rolls in the random config (roll is stash+1 and was cut for state space). At these bounds TLC passes in both modes: build mode 2,318,976 distinct states, depth 32; random mode 1,674,912 distinct, depth 31. Larger bounds (2 players, more waves/bounty/rolls) explode combinatorially and are future simulation-mode work.

`Waves.cfg` bounds: 2 players (with player symmetry), 2 waves, 2 creeps per wave, lives 2 (scaled from 100; a final-wave leak deals all of it, as the final boss deals 100), up to 2 unregistered creeps alive per player, autospawn on. At these bounds TLC passes: 64,977 distinct states, depth 25. `WavesFindings.cfg` at the same bounds violates its no-creeps-after-finish invariant after 183 distinct states. In that trace a wave finishes and pays income with a gravid child still alive. With that invariant removed, it violates its won-and-not-lost invariant after 4,169 distinct states. In that trace the game is won, then earlier creeps leak and the game is lost as well. A 3-wave variant at the same other bounds did not finish within 280 seconds, so larger wave counts are simulation-mode territory.

`Towers.cfg` bounds: ticks 0-1 with the five tick phases, 2 tower generations, at most 3 buff instances created, levels/tiers/families 1-2, durations -1 (permanent), 0 (invalid), 1-2 ticks. External casters are family 1. The second normal buff type is a plain purgable buff carrying only buff-list order. Ghost counters that neither guard actions nor appear in the invariants are excluded by a TLC view. At these bounds TLC passes: 3,175,447 distinct states, depth 28. `TowersFindings.cfg` at the same bounds violates its duplicate-map invariant after 81 distinct states. In that trace two duplicate instances are added, one is removed, and the buff map entry is erased while the other instance is still active. Checked individually, the other three findings also fail. The aura in-range invariant fails after 229,300 distinct states, when an aura takes over an effect by level without tracking the creep and the permanent effect stays after the creep leaves range. The purge-most-recent invariant fails after 3,123 distinct states, when purge removes the first of two purgable buffs. The no-zero-apply invariant fails after 1,741 distinct states, when a permanent buff is upgraded by a zero-duration application. Larger bounds (more ticks, generations, created instances, full parameter space for both normal types) explode combinatorially and are future simulation-mode work.

## Findings configs

Configs whose names end in `Findings` check textbook expectations the code does not meet. They are expected to fail, and the counterexample TLC prints is the record of the finding. A failing findings config is not a regression; a passing one means the code changed and the spec needs a fresh look.
