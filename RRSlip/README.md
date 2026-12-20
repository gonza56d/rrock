# RRSlip

One click slip-edits a guitar DI recording so every pick stroke sits exactly on the grid,
following [`feature_PRDs/RR_SLIP.md`](../feature_PRDs/RR_SLIP.md).

## Install

1. In REAPER open **Actions > Show action list...**
2. Click **New action > Load ReaScript...** and pick the launchers you want:
   `RRSlip_quarter.lua`, `RRSlip_eighth.lua`, `RRSlip_sixteenth.lua` (and `RRSlip.lua` if you
   want a version that follows the project grid).
3. Keep all the files of this folder together: the launchers load `RRSlip.lua`.

## Use

1. Record the DI, keep it as one item per take (run RRSlip before splitting it by hand).
2. Select the DI item(s) in the arrange view. Several items and tracks (for example the left
   and right rhythm guitars) can be selected at once.
3. Run the action for the subdivision you want the strokes on:

| Action                 | Strokes go to the nearest...                                   |
|------------------------|----------------------------------------------------------------|
| `RRSlip_quarter.lua`   | quarter note. Everything between the beats keeps its feel.     |
| `RRSlip_eighth.lua`    | eighth note.                                                   |
| `RRSlip_sixteenth.lua` | sixteenth note. The tightest option.                           |
| `RRSlip.lua`           | line of the project grid, whatever it is currently set to.     |

Undo restores the original items. A summary is printed to the ReaScript console
(`SHOW_SUMMARY = false` in the script silences it).

## What it does

1. **Finds the pick slants.** A stroke is the most prominent peak of its note: the loudest
   point within 25 ms, at least 8 dB above the average level 5 to 30 ms before it and above
   the level 3 to 6 ms before it (a spike, not a swell). The tiny click of the pick touching
   the string shortly before the slant is recognised and ignored. Positions are sample
   accurate.
2. **Measures the player's offset.** If most trusted strokes sit a similar distance from their
   grid line (a player who is consistently 40 ms late, or recording latency), that typical
   offset is taken into account when deciding which strokes belong on the grid. The strokes
   are still moved all the way onto the line.
3. **Picks the anchors.** A stroke becomes an anchor when its attack is trusted (at least
   9.5 dB above the surrounding level, not a faint ghost note) and it is close to a grid line:
   within 20% of the division and never more than 60 ms, allowing for the offset above.
   Strokes further away are a different subdivision or an intended push, so they are left as
   played and travel with the slice they belong to. That is how the subdivision choice decides
   how much "flows".
4. **Cuts and moves.** The item is cut 3 ms before each anchor and every slice is moved so its
   slant lands exactly on its grid line. Each slice gets a snap offset on the slant, so it
   snaps correctly if you drag it later.
5. **Fixes the seams.** Slices that now overlap are crossfaded over 5 ms, ending right at the
   cut so the attack is never faded. Slices that now leave a gap are extended backwards to
   reveal the sustain just before their cut, which never contains an attack, so no stroke is
   ever doubled.

Strokes are left untouched, and counted in the summary, when the attack cannot be trusted,
when another stroke sits in the audio that filling a gap would reveal, when two trusted
strokes map to the same grid line (the closest wins), or when a slice would end up shorter
than 20 ms. Items whose play rate is not 1.0 and MIDI items are skipped.

## Tuning

Everything lives in the `CONFIG` table at the top of `RRSlip.lua`:

- `MAX_SHIFT_FRACTION` / `MAX_SHIFT_SECONDS`: how far from a grid line (after the typical
  offset) a stroke may be and still be pulled onto it. `CONSENSUS` is the share of strokes
  that must agree for a typical offset to be used.
- `PRE_ATTACK`, `CROSSFADE`, `MIN_SLICE`: cut and crossfade geometry.
- `DETECT`: detection thresholds. Raise `ANCHOR_RATIO` if soft restrikes on ringing chords get
  moved when they should not; lower it if clear picks are reported as "unclear attack".
  `MIN_GAP` is the closest two strokes can be (25 ms, enough for fast tremolo picking).

## Development

The detector and the slicing planner (`Core`) have no REAPER dependency and are covered by
tests that synthesise DI-like audio and run with plain Lua:

```sh
lua RRSlip/tests/run_tests.lua
```

The suite also runs the full script against a fake `reaper` API (audio accessor, splits,
item properties, grid) to check the glue end to end.
