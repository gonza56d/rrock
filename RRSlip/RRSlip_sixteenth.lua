-- RRSlip: move pick strokes to the nearest sixteenth note.
-- Part of RRock: https://github.com/gonza56d/rrock. Keep this file next to RRSlip.lua.
RRSLIP_DIVISION_QN = 0.25
local dir = debug.getinfo(1, "S").source:match("^@?(.*)[/\\]") or "."
dofile(dir .. "/RRSlip.lua")
