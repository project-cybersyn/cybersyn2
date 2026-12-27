# AGENTS.md

This file provides repository-specific guidance for coding agents working in this
workspace.

## Repository Overview

- Purpose: Cybersyn 2, a Factorio train logistics mod ecosystem.
- Primary code lives in `mods/`.
- Documentation site lives in `site/` (Docusaurus).
- Multiple closely related mods are maintained together (core + plugins/tools).

## Project Areas

### 1) Factorio mods (`mods/`)

- Main mod: `mods/cybersyn2/`
- Related mods/plugins:
  - `mods/cybersyn2-manager/`
  - `mods/cybersyn2-plugin-prod-trains/`
  - `mods/cybersyn2-plugin-space-elevator/`
  - `mods/cybersyn2-save-recovery/`
- Mods are implemented in Lua utilizing the Factorio API.
- Reusable shared Lua library code is in `mods/cybersyn2/lib/core`. New code should try to re-use methods from libraries when appropriate.

When changing mod code:

- Keep save compatibility in mind.
- If a change can break existing saves, add/update migration scripts under the
  affected mod's `migrations/` directory.
- If a change affects user-visible behavior, update docs in `site/docs/`.
- Respect each mod's global table conventions (for example, `_G.cs2`, `_G.mgr`)
  and avoid introducing new top-level globals.

### 2) Documentation site (`site/`)

- Docusaurus app and docs content are under `site/`.
- Source docs are Markdown in `site/docs/`.
- Do not hand-edit generated output in `site/build/`.

## Validation and Quality Checks

Run relevant checks for changed areas before finishing:

### Lua / mod changes

- Format with an installed `stylua` or the VS Code StyLua extension (repo has
  `stylua.toml`, tabs + 80 columns).
- Do not run Selene; it is obsolete for this repository.
- Do not run LuaLS; this repository uses EmmyLua for Lua analysis.
- Check affected files through VS Code Problems diagnostics, which include
  diagnostics published by the EmmyLua language server.
- Run `emmylua_check . --severity error` from the repository root. Omitting
  `--config` makes the checker load both `.emmyrc.json` and `.luarc.json`.
- For `stylua` and `emmylua_check`, reuse globally installed tools or available
  VS Code extensions. If a tool is unavailable, offer to install it globally or
  skip its check; if installation is not possible or the user declines, skip
  the check and report that it was skipped. VS Code Problems diagnostics do not
  replace the repository-wide `emmylua_check` command.
- Do not compile or install separate private copies of these tools for each
  agent run.
- Do not modify either EmmyLua configuration file as part of validation.
- Keep EmmyLua compatibility in mind (avoid patterns that break static analysis
  or completion).
- Use headless Factorio for main-mod tests instead of a standalone Lua
  interpreter. The test mod lives in `tests/cybersyn2-headless/`; it runs only
  with a test argument and can access Cybersyn internals through the test-only
  bootstrap in `control.lua`. The runner selects suites via
  `--test-arg`/`script.test_arg`, advances real ticks, and signals completion
  with `script.finish_test`.
- Use the official test runner rather than ad hoc test scripts. Run all
  main-mod suites and runner tests from the repository root with Node.js,
  Factorio 2.1, and a checkout of the `0-things` dependency:

  ```powershell
  node tests\run.js
  ```

  The runner discovers Factorio in Steam libraries and defaults to a sibling
  `0-things` checkout. Use `--factorio <install-directory-or-executable>` and
  `--things <mod-directory>` to override those paths. Supply one or more
  selectors to run only those suites: `order-needs`, `station-topology`,
  `pure-doctor`, `pure-station-topology`, `pure-volatile-inventory`, or
  `runner`. Append `:test-name` to select a case. Use `--ticks <number>` to
  change the default tick limit of 300. For example:

  ```powershell
  node tests\run.js pure-doctor:command_rejects_unknown_arguments_without_running_repairs
  ```

  The runner isolates Factorio's mod and user directories, checks the exit
  code and explicit completion marker, and treats tick-limit expiry as failure
  even though Factorio itself exits successfully. Run
  `node tests\run.js --help` for usage.
- The `pure-*` suites retain the original Lua fixtures and Factorio API mocks.
  Their loader stages production sources in the temporary test mod so Factorio
  can run each fixture in its own mock environment without `loadfile`. The
  other suites exercise actual Factorio runtime objects. The shared core
  submodule tests are outside this suite.
- Test mocks must not be indexed as types. The local `.emmyrc.json` should list
  `"tests"` and `"mods/cybersyn2/lib/core/tests"` in `workspace.ignoreDir`.

### Docs/site changes

Run from `site/`:

```powershell
npm install
npm run typecheck
npm run build
```

Use `npm run start` for local interactive docs preview.

## Editing Scope and Safety

- Make focused, minimal changes tied to the request.
- Do not refactor unrelated files in broad sweeps.
- Preserve existing style and file organization.
- Avoid changing licensing/authorship files unless asked.

## Pull Request Readiness

Before considering work complete:

- Code is formatted/typechecked for affected areas.
- Migrations are included when needed for save compatibility.
- Docs are updated for user-visible changes.
- Draft changelog entries in the affected mod's `changelog.txt` for all
  user-visible code changes, including bug fixes, and whenever otherwise
  requested. Follow the existing changelog format.
