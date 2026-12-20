# RRock

REAPER custom plugins library that helps music production go fast without losing quality/realism.

See [`feature_PRDs/RR_GENERAL_PURPOSE.md`](feature_PRDs/RR_GENERAL_PURPOSE.md) for the purpose
behind every plugin in this library.

## Installation

Each plugin is a single ReaScript (Lua) file. In REAPER open **Actions > Show action list...**,
click **New action > Load ReaScript...** and pick the plugin's `.lua` file, for example
`RRVelocity/RRVelocity.lua`. Assign it a shortcut or toolbar button and you are set.

## List of current libraries

### [RRVelocity](RRVelocity/README.md)

Rapidly set the velocity for drums MIDI notes. It helps to quickly configure the velocity of each note depending of what note it is and how close it is to the next note, resulting in a realistic execution, just a click away. Save your time!

**How to use**

1. Load `RRVelocity/RRVelocity.lua` as an action (see Installation).
2. Select the drum MIDI item(s) in the arrange view, or open one in the MIDI editor.
3. Run the action. Every kick, snare, tom, hi-hat, crash and ride note gets its velocity set.
   A one-line summary appears in the ReaScript console. Undo restores the previous velocities.

Notes outside the General MIDI drum map are left untouched. Edit the `CONFIG` table at the top of
the script to change the drum map, the velocities or the accent rule.

### RRSlip (planned)

Rapidly make the slip editing of DI recording for guitars. Get your pick strokes at the exact bar with just one click.
