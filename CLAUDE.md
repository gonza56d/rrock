# RRock

RRock is a library of REAPER plugins (ReaScripts written in Lua) that make music production
fast without losing quality or realism. Its owner is a guitarist who produces short videos
(reels/shorts) and needs professional-sounding backing tracks in as little time as possible.
Each plugin removes one tedious, time-consuming production step with a single click.

## Mandatory context for every feature

Every feature in this repository exists to serve the general purpose described below.
It is imported into every session; whenever you design, implement, review or change a feature,
check that the work stays aligned with it (one click, saves time, keeps a realistic result,
runs locally inside REAPER):

@feature_PRDs/RR_GENERAL_PURPOSE.md

Each feature also has its own PRD in `feature_PRDs/` (for example `feature_PRDs/RR_VELOCITY.md`).
Before working on a feature, read its PRD and `feature_PRDs/RR_GENERAL_PURPOSE.md`. If a request
conflicts with either document, say so before building.

## Repository layout

- `README.md`: user-facing overview and installation instructions.
- `feature_PRDs/`: product requirement documents. `RR_GENERAL_PURPOSE.md` applies to all features.
- `RRVelocity/`: one-click realistic velocities for drum MIDI notes.
- `RRSlip/`: one-click slip editing of guitar DI items (pick attacks onto the grid), with
  launcher actions per subdivision.
- Each plugin lives in its own folder named after it.

## Conventions for plugins

- One self-contained ReaScript per plugin: `<Plugin>/<Plugin>.lua`. Users install it by loading
  that single file in REAPER (Actions > Show action list > New action > Load ReaScript).
  When a PRD asks for several variants (actions) of a plugin, add thin launcher files
  `<Plugin>/<Plugin>_<variant>.lua` that set a global and `dofile` the main script, as
  `RRSlip/RRSlip_eighth.lua` does. Never duplicate logic across variants.
- Target REAPER's embedded Lua (5.3/5.4 compatible). Do not use external Lua libraries.
- Keep user-tunable settings in a clearly marked `CONFIG` table at the top of the script.
- Keep the music logic in a pure `Core` section with no `reaper.*` calls, so it can be tested
  without REAPER. When the script is loaded without a `reaper` global it must return its module
  table instead of running, which is how the tests load it.
- Wrap all project changes in an undo block and avoid UI refreshes while processing.
- Each plugin has `tests/run_tests.lua`, runnable with plain Lua: `lua <Plugin>/tests/run_tests.lua`.
  Run the tests after every change to the plugin.
- Default behaviour must be one click with no dialogs on success. Only report problems
  (for example no MIDI item selected) with a message box.
- Every plugin is listed in the root `README.md` with a short description and a
  **How to use** section (install, what to select, what happens). Keep it in sync when a plugin
  is added or its usage changes. Detailed rules and configuration go in `<Plugin>/README.md`.
