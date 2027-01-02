---
name: factorio-factr
description: Write and run Factorio mod unit tests, regressions, and headless integration tests via npx.
---

# Factorio mod testing

Requires Node.js 22.18+ and installed Factorio 2.1+ with headless testing support.
Inspect existing tests, mod APIs, dependencies, and supported game versions first.

## Run
```sh
npx factorio-factr --tests-path ./tests
npx factorio-factr --tests-path ./tests --tests-filter 'suite*/test*' --output tap
```

- --factorio-path "/path/to/factorio": executable override; otherwise auto-detected.
- --tests-filter (alias --test-filter): suite glob or suite-glob/test-glob;
  selects directories, not expanded scenario names.
- --jobs: positive integer or cores; default 2. --output: spec (default) or raw tap.
- --timeout <milliseconds>: positive integer up to 2147483647; limits each Factorio
  subprocess, not preparation/hooks. Unlimited if omitted; independent of ticks.
- Exit 0 means pass; nonzero means test/runner failure. Runner errors go to stderr.
- npx factorio-factr --help lists options; --agent-skill prints this guide.

## Layout
```text
tests/                      --tests-path root
  smoke/                    suite
    item-registration/      test
      test.json             required, strict JSON
      control.lua           optional test scenario
      hooks.mjs             optional Node.js before/after hooks
    saved-world/            another test
      test.json
      saves/sample.zip      optional save
```

Discovery requires root/suite/test/test.json, without extra suite nesting.
Names derive from directories. JSON must have no comments or trailing commas.

## Minimal test
tests/smoke/item-registration/test.json:

```json
{"mods": {"base": true, "my-mod": true}, "ticks": 600}
```

Adjacent control.lua (replace mod/prototype names with real ones from the mod):
```lua
script.on_event(defines.events.on_tick, function()
  assert(prototypes.item["my-mod-item"], "Missing my-mod-item")
  script.finish_test(true)
end)
```

## Granular Lua tests with FUnit
Use [FUnit](https://mods.factorio.com/mod/funit) when one Factorio run should
contain multiple named Lua tests. Install FUnit 2.1.0 (Factorio 2.1.24+) and
the tested mod in the selected mods directory, then enable their dependencies.
Example test.json (replace my-mod with the actual mod name):
```json
{"mods": {"base": true, "funit": true, "my-mod": true}, "ticks": 600}
```

Adjacent control.lua (replace the prototype with one provided by the mod):
```lua
local test_runner = require("__funit__.test_runner")
test_runner.register("my-mod")
test_runner.report("my-mod")
test_runner.test("item exists", function()
  test_runner.assert(prototypes.item["my-mod-item"], "Missing my-mod-item")
end)
test_runner.test("base item exists", function()
  test_runner.assert(prototypes.item["iron-plate"], "Missing iron-plate")
end)
```

FUnit runs the tests and calls script.finish_test; do not call it separately.
Use before_each/after_each for fixtures and after_n_ticks_do for asynchronous
actions. The optional arg in test.json selects test names separated by |.
FACTR does not expose --instrument-mod: requiring the runner directly does not
enable FUnit's automatic mod-event mocking. See FUnit's docs for manual mocking.

Add hooks.mjs beside test.json to replace the run result with individual FUnit
results from script-output/funit-report-my-mod.json:
```js
export async function after(ctx) {
  return ctx.toFUnitTests();
}
```
An absent output directory, invalid report, or zero total results fails the hook;
do not suppress those errors. FUnit case names are
parent-test-name/report-filename/funit-test-name. Ensure the tick limit allows
the suite to finish and write its report.

## Modes and configuration
- With control.lua, omit scenario and save from test.json; including either is an
  error. Only control.lua is copied into a temporary mod's scenario, not adjacent
  helpers/assets.
- Otherwise set exactly one field: "scenario": "my-mod/test-*" matches directories
  in the installed mod's scenarios folder; "save": "saves/*.zip" matches files
  relative to the test directory. Each match runs separately. Basic and single-save
  names are suite/test; multiple saves use suite/test/filename (basenames can repeat).
  Scenario names are suite/test/mod/scenario. ZIP mods require exact scenarios,
  e.g. my-mod/test-basic; unpack the mod for globbing. Saves need their own test logic.
- Each run has isolated config, mod list, settings, and writable data; user
  settings/mod selections are not inherited. Put the current checkout and
  dependencies in the selected install's mods directory; prefer folders/links
  over stale ZIPs. FACTR downloads neither mods nor Factorio. Do not overwrite
  installations without consent.
- mods: map of info.json mod names to true, false, or version strings. Include
  required built-ins (base), the tested mod, and dependencies. Scenario mods are
  auto-enabled unless explicitly disabled; list them for clarity.
- ticks: nonnegative --test-ticks limit; without it a test can run indefinitely.
  arg: string passed as --test-arg, readable as script.test_arg.
- maxOutputBytes: optional positive safe integer in test.json; combined stdout/
  stderr cap, default 16777216 (16 MiB). Overflow kills Factorio and fails, retaining
  the captured prefix; after may override. Does not bound the logfile on disk.
- settings: [{scope, name, value}]; scopes: startup, runtime-global,
  runtime-per-user. Value: {type, value}; types: bool, string, number, int (decimal
  string), color ({r,g,b,a} numbers), or none (omit value).
- configIni: section/key maps with string, boolean, or null values.
  Never override path.read-data or path.write-data.

## Node.js hooks
Add hooks.mjs beside test.json with async before(ctx) and/or after(ctx) exports;
no package.json is needed. Hooks run per resolved test.

- Setup: before copies fixtures from the test directory into the cleanroom data
  directory with await ctx.copyFileToDataDir(src, dest).
- Inspection: after runs before cleanup. ctx.result.name identifies the test;
  ctx.result.ran indicates launch;
  ctx.result.passed is the initial outcome. Use await ctx.readLog() for Factorio's
  log, ctx.readStdout() for captured stdout, and await ctx.readScriptOutput(file)
  for files your Lua test writes under script-output. Files may be absent on failure.
- Decisions: return undefined to preserve the outcome, {passed: false} to reject,
  or {passed: true} to accept a Factorio failure. Throwing/rejecting fails the test;
  overrides cannot hide preparation, hook, or cleanup errors.
- Return {replaceWith: [{...ctx.result, name: ctx.result.name + '/part', passed: true}]}
  to replace the original outcome with one or more complete TestResults. Lists may
  be nested but must be nonempty and acyclic; each replacement controls its outcome.

```js
// hooks.mjs; Lua must write script-output/result.txt.
export async function before(ctx) {
  await ctx.copyFileToDataDir('blueprint-storage-2.dat', 'blueprint-storage-2.dat');
}
export async function after(ctx) {
  if (!ctx.result.ran) return;
  const report = await ctx.readScriptOutput('result.txt');
  if (report.trim() !== 'PASS') return { passed: false };
}
```

Use these documented context methods; testing internals are unstable regardless
of semver. Never log to stdout (it corrupts TAP); use stderr. Inspect artifacts
before cleanup removes them.

## Test design and pitfalls
- Assert observable behavior and edge cases, not just startup. Arrange needed
  surfaces/entities/forces/inventories; use deterministic inputs and game ticks,
  not wall-clock delays, connected players, or interactive UI.
- Test pure Lua code via require("__my-mod__.scripts.scriptUnderTest"); keep integration
  tests separate where useful. Shared helpers/assets belong in an enabled mod or
  mod scenario. Mods have separate Lua state: use gameplay or existing remote
  interfaces, not another mod's storage or requiring its control.lua.
- Call script.finish_test(true) only after assertions pass; assert/error or
  script.finish_test(false) fails. FACTR follows Factorio's exit status.
  Reaching ticks can succeed WITHOUT finish_test(true): it is NOT a failing
  timeout. Async tests need a tick watchdog that errors before the outer limit;
  never swallow failures or silently exhaust the limit.
- Run focused tests, then suite/full runs; verify regressions catch the original
  bug. Check exit status/diagnostics; report unavailable Factorio as untested.
