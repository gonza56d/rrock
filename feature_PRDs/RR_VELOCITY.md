# RRVelocity

_Rapidly set the velocity for drums MIDI notes. It helps to quickly configure the velocity of each note depending of what note it is and how close it is to the next note, resulting in a realistic execution, just a click away. Save your time!_

### Problem facing

My workflow usually goes like this:
1 - I pick the song.
2 - I download the drums MIDI from songsterr.
3 - I had to adjust the velocity of each of the drums notes, one by one, manually. This usually takes like an hour.
4 - I produce the `.wav` files from each part of the drums and I produce their sound with SuperiorDrummer 3 and other plugins.

### Problem solution

This plugin must help with the step 3. I should be able to adjust the velocity of all the notes in the MIDI track in one click.

### Recipe for the right velocity of each individual note

The result we seek is to have a blasting drums playing, that still sounds human. How? Follow these tips:
- Kick drums and snare that are played "alone" (at least a quarter note) must have the maximum velocity (127).
- Kick drums and snare that last less than a quarter note, must have 111 velocity if it is an eight note, 100 if it is triplet of eight notes or faster.
- Toms follow the same rule as kick drums and snare.
- Crashes follow the same rule as kick drums and snare, but subtract 10. (117, 101, 90).
- Rides follow the same rule as kick drums and snare, but subtract 7. (120, 104, 93).
- HiHats follow the same rule as kick drums and snare, but subtract 25. (102, 86, 75)

Exception:
- When three snares, or kicks, or toms are played together (or mixed between them), regardless of the speed of the notes, the note that is exactly in the quarter note bar must be played at 127, so we accentuate nicely. The speed for the rest in the bar are the same as the original rule.
- For hihats and rides, also accent the ones that are exactly in the bars. Accent them by adding +6 to the velocity that it would have had if it was not in the bar exactly (based on the note duration). (108, 92, 81 for hihats; 126, 110, 99 for rides).
- When running triplets or 4 notes that are eighths or faster, the notes that are not exactly in the bar must have a random +-5 of the value indicated above. The ones exactly in the bar keep their exact value.
