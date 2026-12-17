# YouTD2 GDScript Style and Architecture Patterns

This document records how this codebase is actually written, so that every contributor, human or AI, writes code that belongs here. The machine-enforceable part lives in `gdstyle.toml` at the repository root and is enforced by the pre-commit hook in `.githooks/`; this document is the part a linter cannot check, plus the reasoning behind the config. It was produced on 2026-11-04 from a measured analysis of the repository: 735 GDScript files, about 79,900 lines, 972 scenes, Godot 4.3. Where a number is given, it is that measurement, not an aspiration.

## The gate, in one paragraph

Every commit that touches `.gd` files is formatted and linted by gdstyle (`.githooks/pre-commit`, one-time setup: `git config core.hooksPath .githooks` or `sh tools/setup_hooks.sh`). Error-severity findings in `gdstyle.toml` block the commit; warnings are printed and are an advisory ratchet, do not add new ones in code you touch. The hook checks only the files in the commit, so legacy debt never blocks unrelated work. Vendored code (`addons/`, the Nakama SDK) is excluded everywhere: it is generated upstream code, not house style.

## Code style (measured, then mandated)

- Indentation is tabs (707 files tabs, 10 legacy files spaces, none mixed). Strings use double quotes (about 96% of quote characters). Boolean operators are the word forms `and` / `or` / `not`; the `!` / `&&` forms are JASS-era heritage and the formatter converts them when a file is touched. Members are separated by two blank lines. Single-line dictionaries are written with inner spaces: `{ key = value }`.
- Line length limit is 120, not the customary 100: at 100 the codebase has 1,699 over-long lines, at 120 it has 786, and the remainder are mostly data, per-tier stat dictionaries and translation strings that cannot be wrapped mechanically. Length is therefore a warning, not an error.
- Naming: classes `PascalCase`, functions and variables `snake_case`, signals `snake_case`, scalar constants `SCREAMING_SNAKE_CASE`, enum members `SCREAMING_SNAKE_CASE`, node references match their PascalCase scene node names, files `snake_case`. Conformance is already 96-100% on all of these, so they are errors in the config. Two soft spots stay warnings: dictionary/table constants and scene-preload constants are snake_case by long habit (75 cases), and five behavior files carry grandfathered hyphenated names that mirror in-game tower names (`grab-o-bot.gd`, `never-ending_keg.gd`, `mana-touched_drake.gd`, `creep_manashield+.gd`, `creep_semi-mechanical.gd`), do not rename them casually, data refers to them.

## Class and method building principles

- One class per file, and the file name is the snake_case id of its content. This is the organizational unit of the whole game: 214 tower behavior files in `src/towers/tower_behaviors/`, 140 item behavior files in `src/items/item_behaviors/`, one builder per file in `src/builders/instances/`, one enum per file in `src/enums/`.
- Behaviors are built by the Template Method pattern. The base classes (`TowerBehavior`, `ItemBehavior`, `Builder`, `Mission`) own the lifecycle and call override hooks in a fixed order; a subclass fills in only the hooks it needs. For towers the order is: `init()` receives the owner and loads the tier stats, `load_triggers()` runs next, `tower_init()` after that, and `on_create()` last. The hooks a subclass may override are `get_tier_stats()`, `load_triggers()`, `tower_init()`, `on_create()`, `on_damage()` and their siblings, `src/towers/tower_behavior_template.gd` is the canonical skeleton for a new tower.
- Never use `_init()` for behavior setup. It runs before the owner object exists; the base classes document this explicitly. Construction-time wiring belongs in `init(...)`.
- Empty hook bodies containing only `pass` are correct and intentional in base classes. Do not delete them and do not flag them, they are the override points of the lifecycle.
- Files are organized internally by banner sections (`### Public ###`, `### Private ###`), with variables and methods grouped per section. That layout, not the canonical Godot member order, is the ordering standard here, which is why the member-order lint rule is off.
- Enums use the wrapper-class pattern: a `class_name` class extending Node, one inner enum always named `enm`, and static dictionaries mapping values to strings and back (`Element.enm.ICE`, `AttackType.enm.DECAY`). New enumerations follow the same shape; do not introduce bare enums with invented names.
- Methods are small by house standard (median 7 lines, 95th percentile 34). The config budgets, all warnings: function body 60 lines, parameters 5, local variables 15, branches 8, returns 6, nesting depth 4, class variables 15, public methods 20, file length 2,000 lines (the largest first-party file, `src/unit/unit.gd`, is 1,917).

## Event handling

There are exactly three event channels, and choosing the right one is an architecture decision, not a preference.

1. Gameplay events (damage dealt, kills, casts, item pickups) go through the trigger system: a `BuffType` created for triggers receives handler Callables (`triggers.add_event_on_damage(on_damage)`), and each handler receives a single `Event` object to read its data from. Handlers are named `on_<event>`. This is how all 214 tower behaviors react to the game; do not invent per-tower signal sets for gameplay events.
2. Cross-cutting game and UI events go through the `EventBus` autoload's signals (a request to quit to title, an item starting to fly to the stash). Producers call `EventBus.some_event.emit(...)`; consumers connect in `_ready()`.
3. Local events between a node and its direct parent or children use the node's own Godot signals.

Signal mechanics are uniform across the codebase: connections use Callable syntax (201 uses, string-based `connect("...")` exactly zero, never introduce it), emission is `signal.emit()` (193 places; the legacy `emit_signal()` survives in 25 places and should be converted when touched). Signals are declared `snake_case` and, on the EventBus, usually past-tense event names.

## Scenes versus scripts

Scenes are thin wiring shells: the median scene has 1 node and the 95th percentile has 7. All logic lives in scripts. The practical rules that follow from the measurements (only 138 of 735 scripts are referenced by any scene):

- A script gets a scene when it needs node composition (a tower's visual tree, a UI panel) or editor-wired `@export` references. The scene exists to serve the script, never the other way round.
- Behavior, data, and utility classes are pure scripts. Tower and item behaviors are instantiated from game data by the engine core; they are never placed into scenes by hand.
- UI structure that repeats (buttons, panels) is composed in scenes under `src/ui/`; one-off layout assembled in code is acceptable for dev tools only.
- `@export var _sprite` and its siblings, an underscore-private variable exported so the editor can wire a scene-owned node into the script, are the standard bridge between scene and script (463 uses). The underscore marks it private to the script; the export is editor plumbing, not public API. This is why the corresponding lint rule is off.

## Dependency injection and shared services

- Dependencies arrive as arguments. A behavior receives its owner through `init(tower)`; factories and constructors take the acting object as a context parameter (`BuffType.new("id", ..., self)`, `Autocast.make(id, self)`, `ProjectileType.create(path, ..., self)`). Objects do not reach out and find their owner.
- Shared services are the autoload singletons: `Globals`, `Preloads`, `Utils`, `Effect`, `ElapsedTimer`, and the `EventBus`. `Utils` (841 references) and `Effect` (409) are the workhorses. Pure, stateless functions also live as static functions on named classes (`UtilsStatic`, and the `*Properties` data classes such as `TowerProperties`).
- Node references are wired once, `@export` for editor wiring, `@onready var x = $Path` for scene children, and then used as plain variables. Looking nodes up inside `_process` or `_physics_process` is an error-level lint violation: the game simulates on a fixed tick and per-frame lookups are a real cost (exactly one legacy case exists).
- `preload()` (61 uses) is preferred over `load()` (33) for anything known at authoring time, and preloading the same path twice in one file is an error: one canonical preload per path.

## DRY, SOLID, and the data split

- Single responsibility is structural here: one tower, item, builder, or enum per file, and shared mechanics are factored into the base classes and the composed engine objects (`BuffType`, `Modifier`, `ProjectileType`, `Autocast`) rather than copied between subclasses. Inheritance is one level deep in practice, a behavior extends its base class and composes engine objects; deep hierarchies do not exist and must not be introduced.
- Data is separated from behavior. Numbers live in per-tier stat dictionaries returned by `get_tier_stats()` and in the CSV-backed `*Properties` classes; behavior code reads them through accessors (`_stats`, `TowerProperties`). New balance numbers go into the data structures, never as literals scattered through logic, a duplicate key in a stat dictionary silently overwrites a value, which is why duplicate dictionary keys are an error-level rule.
- Determinism is a design constraint of the engine (fixed-tick simulation, serialised actions): behavior code must not depend on wall-clock time, OS state, or unseeded randomness. This is a review rule, no linter can check it, and it outranks style.
- Async is used deliberately (`await` appears 482 times, mostly on timers and network results). An `await` or an allocation (`.new()`) inside a loop is a warning-level review flag: inside the tick path both serialise or allocate per iteration, and the reviewer should be able to see the justification.

## Typing

Type every variable and every parameter, measured conformance is 91% of variables and 96% of parameters, including typed collections (`Array[int]`, `Array[PackedStringArray]`). Return types are required on new public methods of base classes and shared services; legacy code is only 36% typed on returns, so this is enforced by review, not by the linter (gdstyle's single type-hint rule cannot express "variables and parameters yes, returns gradually"). Do not remove existing type hints when editing.

## Known legacy debt (measured with this config, 2026-11-04)

With `gdstyle.toml` as shipped, the whole repository reports 3,928 errors and 1,152 warnings. Of the errors, 3,900 are pure formatting (trailing whitespace 1,469, `!`/`&&` operators 1,148, dictionary brace spacing 1,084, space indentation 87, and smaller classes) and are removed mechanically by one `gdstyle fmt` pass, verified on samples: formatting takes a file's diagnostics to zero errors, leaving only warnings. The remaining 29 errors are real code spots: 13 function names and 10 variable names off-convention, 2 enum members, 1 class name, 2 self-assignments, and 1 node lookup inside a process function. Warnings are dominated by 786 lines over 120 characters, most of them data.

## Rollout

1. Land `gdstyle.toml`, `.githooks/`, `tools/setup_hooks.sh`, `.pre-commit-config.yaml`, and this document. Every contributor runs the setup once.
2. Make one dedicated formatting commit: `gdstyle fmt` over the whole repo, committed alone so the diff is reviewable as pure formatting. Do not mix it with code changes.
3. Fix the 29 non-formatting errors in a second, small commit (renames via `gdstyle check --unsafe-fix` where safe, it follows renames into other scripts and scene wiring, otherwise by hand).
4. From then on the hook holds the line on every touched file. Optionally add a CI job running `gdstyle check` on changed files with the same config; the exit code is already meaningful (1 exactly when an error-severity finding exists).

## Instructions for AI contributors

Run the hook's two commands on every file you create or edit before presenting the change: `gdstyle fmt <files>` then `gdstyle check <files>`. Zero errors is required; do not add warnings. Follow the architecture sections above as hard rules, Template Method hooks instead of `_init`, the trigger/Event system for gameplay events, init-argument injection instead of lookups, data into stat dictionaries and Properties classes instead of literals. Where a rule genuinely cannot apply to a specific line, suppress that line only, with `# gdstyle:ignore` and a comment saying why; file-wide suppression (`# gdstyle:ignore-file`) requires the owner's approval.

## AI-authorship check

A GitHub Actions check scores every pull request's added GDScript and Markdown lines for deviation from the measured house style toward generic AI-generated text (`.github/workflows/ai-authorship-check.yml`, script `.github/scripts/ai_authorship_check.py`). The check fails when the score exceeds 90 out of 100. The calibration is the codebase itself, measured on 2026-12-16. Em and en dashes, curly quotes, the ellipsis character and emoji appear exactly zero times in `src/`, `tools/` and the README. A list of generic AI-fluff words (`delve, leverage, seamless, robust, comprehensive, crucial, furthermore, moreover, additionally, utilize, facilitate, streamline, enhance, elegant, intuitive` and their kin) also appears zero times. Comments are 15.4% of lines and average 2.7 lines per block. House markers are everywhere: NOTE tags on 18% of comment lines, "because" explanations, references to the original game and JASS, and Public/Private banner sections. The score combines foreign typography, foreign vocabulary, generic explanatory templates, over-documentation relative to those measurements, uniform prose rhythm, and the absence of house markers in a large change, minus relief for house markers present. Small changes are evidence-gated and cannot be rejected: authorship cannot be judged on a handful of lines. The score is a heuristic, not a probability, no detector can certify who wrote code, and it is deliberately hard to reach: exceeding 90 requires all of the foreign signals at once. Code that follows this document scores low no matter who or what wrote it. A maintainer can override a false positive by applying the `ai-check-override` label.

## Documentation shape and Vale rules

The documentation itself was measured on 2026-12-16, because future documentation has to fit the shape that already exists. Comments are 15.4% of lines and 61% of files carry at least one. A comment block averages 2.7 lines and about 16 words, the median block is 2 lines, and the 95th percentile is 6 lines. A comment line averages 41 characters and the 95th percentile is 60, so comments wrap into short lines instead of running wide. Documentation sits above the function or member it describes. Trailing comments are almost nonexistent. File structure is marked with 25-hash banner sections (Public, Private, Built-in, Callbacks), 840 banner rule lines in total, and Godot doc comments with a double hash appear zero times. NOTE tags sit on 18% of comment lines and always carry a colon, TODO appears 6 times and also always carries a colon, and FIXME does not appear at all. Function documentation is verb-led (Returns, Modifies, Check). Comments explain why: the word because appears 291 times, JASS 285 times and original 430 times, because behavior is ported from the original game and the comment records the reason. Typography is plain ASCII, with zero em dashes, curly quotes, ellipsis characters or emoji, spelling is US, and Markdown documentation is 25 short README files, most under 50 words.

The Vale style in `styles/YouTD2/` encodes that shape, and `.vale.ini` at the repo root wires it to Markdown and GDScript files. Error-level rules cover patterns with zero occurrences in the existing documentation: foreign typography, the AI-fluff vocabulary list, NOTE or TODO without a colon, double-hash doc comments, malformed banners and repeated words in Markdown. Warning-level rules cover patterns that are rare but present: generic explanatory templates, non-US spelling, comment lines over 120 characters and Markdown sentences over 45 words. The whole repository passes with zero errors today, so a failure always means new prose that does not fit the house shape. Run it locally with `vale README.md docs src tools`, and the same command runs in CI on every pull request. Third-party text stays out of scope: `assets/LICENSE.md` and `addons/` are not linted.
