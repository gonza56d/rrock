# RRVelocity

One click sets a realistic velocity on every note of a drum MIDI item, following the recipe in
[`feature_PRDs/RR_VELOCITY.md`](../feature_PRDs/RR_VELOCITY.md).

## Install

1. In REAPER open **Actions > Show action list...**
2. Click **New action > Load ReaScript...** and pick `RRVelocity/RRVelocity.lua`.
3. Optionally assign a shortcut or add it to a toolbar.

## Use

1. Select the drum MIDI item(s) in the arrange view, or open one in the MIDI editor.
2. Run the action. Done. Undo restores the previous velocities.

A one-line summary is printed to the ReaScript console (set `SHOW_SUMMARY = false` in the
script to silence it). Notes whose pitch is not in the drum map are left untouched and listed
in that summary.

## How velocities are chosen

A note's *speed* is the distance to the next note of the same limb group, measured in
quarter notes at the project tempo. Kick, snare and toms form one group (they are played
together in fills and grooves); hi-hat, crash and ride are each their own group, so a crash
on the downbeat is not made softer by the hi-hat pattern around it.

| Speed  | Next note of the group is...        | Kick/Snare/Tom | Crash | Ride | Hi-hat |
|--------|-------------------------------------|----------------|-------|------|--------|
| alone  | a quarter note or more away         | 127            | 117   | 107  | 102    |
| eighth | an eighth note (up to a quarter)    | 111            | 101   | 91   | 86     |
| fast   | an eighth-note triplet or closer    | 100            | 90    | 80   | 75     |

The ride bell (pitches 53 and 88) is a ride hit minus 15: 92 / 76 / 65. It shares the ride's
group and accent.

The last note of a take, and notes that start together (kick + snare, crash + kick), count as
"alone" with respect to each other.

**Accents** apply to notes sitting exactly on a quarter-note beat of their measure:

- **Kick/snare/tom.** When three or more are played in a row, each closer than a quarter note
  to the next, every on-beat note of that run gets 127. A sixteenth-note fill or a double-bass
  run therefore keeps its downbeats and backbeats hitting hard while the notes in between stay
  at 100.
- **Hi-hat and ride.** Every on-beat note gets +6 over its speed-based velocity: hi-hat
  108/92/81, ride 113/97/86, ride bell 98/82/71. Crashes are not accented.

**Humanize** adds a random whole number between -3 and +3 to every velocity above, accents
included. Results are capped at 127, so notes at the maximum land between 124 and 127.
In runs of three or more close notes (a triplet, four sixteenths, a string of eighths), the
notes that are *not* exactly on a quarter-note beat use a wider -5 to +5 instead (the two are
not added together); the note that ends a run stays at -3 to +3. The offsets are drawn fresh
on every run of the action (undo and run again for a different take).

Timing uses a tolerance of a 128th note, so slightly humanised MIDI still works.

## Drum map

The default map is General MIDI plus the Toontrack (Superior Drummer 3) numbers that newer
Songsterr exports use for a few articulations:

| Piece    | MIDI pitches                                                    |
|----------|-----------------------------------------------------------------|
| kick     | 35, 36                                                          |
| snare    | 37 (side stick), 38, 40                                         |
| tom      | 41, 43, 45, 47, 48, 50                                          |
| hihat    | 42 (closed), 44 (pedal), 46 (open), 17 and 18 (open, Songsterr) |
| crash    | 49, 57, 52 (china), 55 (splash)                                 |
| ride     | 51, 59                                                          |
| ridebell | 53, 88 (Songsterr)                                              |

If a lane stays untouched after running the action, its pitch is missing from this table: the
console summary lists such pitches, and adding one to the right piece in `CONFIG.PIECES` fixes it.

Everything is editable in the `CONFIG` table at the top of `RRVelocity.lua`: pitches, groups,
velocities, the accent rule, the humanize rule (set `RANGE` and `RUN_RANGE` to 0 to disable it), the tolerance,
and `ONLY_SELECTED_NOTES` to write only the notes
selected in the MIDI editor (the analysis still looks at all notes).

## Development

The music logic (`Core`) has no REAPER dependency and is covered by tests that run with plain Lua:

```sh
lua RRVelocity/tests/run_tests.lua
```

The suite also runs the full script against a fake `reaper` API to check the REAPER glue
(take collection, note reading/writing, undo block, summary).
