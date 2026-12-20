# RRSLIP

Rapidly perform slip editing for guitar DI tracks.

### Problem facing 

Manually editing each guitar DI track to have pick strokes exactly in the bars take a lot of time.

### Problem solution

This plugin must work on the selected `.wav` files in the track, performing cut and slip editing having the pick stroke exactly in the bars.
This plugin must have different versions (actions) so we can decide if we want to only place in the bars exactly by quarter note, or eight, or sixteenth. In this way the user can decide how much to adjust and how much to "let flow".
If the plugin script can't detect the exact place of the pick attack, don't touch that part (don't cut and edit the complicated part, but do so with the parts it can do it).
