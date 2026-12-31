# Local Web memory investigation (developer-only)

The Sentry web events show Emscripten refusing to grow linear memory beyond
2 GiB in the observed deployed build, followed by Godot allocation failures.
This is an observed cap, not a guarantee about other builds or browsers. The stack-cookie damage and
out-of-bounds messages are downstream symptoms until proven otherwise.

Do not enable the sampler in normal exports or upload diagnostic logs to Sentry.
It is only for a disposable copy with real client assets, Godot 4.3 and matching
web extension-enabled, no-thread templates. The existing nightly native,
headless PlaytestBot is useful as a control, not as a reproduction of WASM or
WebGL memory pressure. Keep the web render loop enabled and normal tick speed.

1. Start from a fresh copy of a known Git commit. Use the existing authorized
   CI asset download and export tooling (do not collect raw secret/config files
   in diagnostic attachments). Record the exact full commit, the actual asset
   tree digest from the nightly workflow, the template version and the browser
   version. Embed a unique `diagnostic-<full commit>-<asset digest>` identifier
   in `application/config/version` of the disposable copy only. The current
   nightly short SHA and the fixed Sentry release `youtd2@0.0.1` cannot distinguish
   asset revisions and are not an exact identity of the deployed page.
2. Copy `sampler.gd.in` to `web_memory_sampler.gd` in the disposable project
   root and add `WebMemorySampler="*res://web_memory_sampler.gd"` at the end of
   its `[autoload]` section. Do not overwrite the project's existing autoloads.
   Set trace logging off, disable multiplayer, and leave gameplay untouched;
   export web using its normal preset. Before serving the local copy, remove
   the external Sentry script and initialization block from the local HTML
   shell to avoid accidental reporting. Do not edit shared staging or prod.
3. Serve the diagnostic export from a local HTTP server. Run a fresh browser
   profile through a complete normal solo game, record only lines beginning
   `WEB_MEMORY_DIAG` with Preserve log enabled, and repeat with different tower
   combinations. Run one match with a fresh tab, then another without a page
   reload in a new diagnostic session if investigating process-lifetime growth.
   This sampler intentionally finishes after the first terminal outcome; re-arm
   it in a separate experiment to instrument later matches in the same process.
4. At startup, selected waves, and especially close to failure, use Chromium
   DevTools' console utility in the game frame to inspect live WebAssembly
   memory instances without modifying the application:

       queryObjects(WebAssembly.Memory).map(m => m.buffer.byteLength)

   Verify that it returns memory instance sizes (not JS heap bytes) in the actual
   export. Do not total separate memories blindly: identify the engine's memory
   and record the instance count plus each byte length. The size of one growing
   WASM linear memory instance is itself a high-water capacity, not live allocated
   bytes. If this inspection returns nothing or fails, record WASM capacity as
   unknown. Do not infer it from JS heap, OS static bytes or GPU usage.
5. Compare the beginning of each wave, prior-wave sampled peaks at the next
   start, heartbeat near OOM, Node/resource/orphan count trends, and static or
   render memory trends (as available). Static metrics can return zero in release
   builds and become null; a zero render counter may mean headless or unsupported
   reporting. Peaks are sampled rather than continuous. No per-creep logs and no
   Sentry network upload; 600 records maximum, sampled once per second and
   heartbeat every 15 seconds. The elapsed time is monotonic real time; no player
   IDs, URLs or arbitrary game logs are in the records. When approaching 2 GiB,
   inspect the largest growing class rather than treating a cache as guilty.

Local fixture check: `python3 .github/verification/web_memory/test_sampler.py`.
The fixture verifies actual Godot script parsing/execution, wave filtering,
heartbeat/boundary emission and a hard record cap. It cannot establish whether
release web monitor values are accurate or reproduce a real game.
