-- RRVelocity tests. Run with plain Lua from anywhere:
--   lua RRVelocity/tests/run_tests.lua
-- Exits with status 1 when a test fails.

local here = (arg and arg[0] or ""):match("^(.*)[/\\]") or "."
local SCRIPT = here .. "/../RRVelocity.lua"

local M = dofile(SCRIPT) -- `reaper` is nil here, so the script returns its module
local Core, CONFIG = M.Core, M.CONFIG

---------------------------------------------------------------------------
-- tiny harness
---------------------------------------------------------------------------
local passed, failed = 0, 0
local current

local function eq(actual, expected, what)
  if actual ~= expected then
    failed = failed + 1
    print(string.format("  FAIL %s: %s expected %s, got %s",
      current, what or "", tostring(expected), tostring(actual)))
  else
    passed = passed + 1
  end
end

local function test(name, fn)
  current = name
  local ok, err = pcall(fn)
  if not ok then
    failed = failed + 1
    print("  ERROR " .. name .. ": " .. tostring(err))
  end
end

-- note helper, 4/4 unless `beat` is given
local function n(pitch, qn, beat)
  return { pitch = pitch, qn = qn, beat = beat or (qn % 4) }
end

local KICK, SNARE, TOM, HH, CRASH, RIDE = 36, 38, 45, 42, 49, 51

-- Deterministic stand-ins for math.random(m, n).
local function zero() return 0 end
local function highest(_, hi) return hi end
local function lowest(lo) return lo end
-- Only move the notes that use the wider in-run range, so the rest stay exact.
local function plus5(_, hi) return hi == 5 and 5 or 0 end
local function minus5(_, hi) return hi == 5 and -5 or 0 end

-- Most tests want exact values, so the humanize offset is zero unless given.
local function compute(notes, random) return Core.compute(notes, CONFIG, random or zero) end

---------------------------------------------------------------------------
-- Core tests
---------------------------------------------------------------------------
test("rock beat: quarter kick/snare at 127, eighth hi-hats at 86 (+6 on the beat)", function()
  local notes = { n(KICK, 0), n(SNARE, 1), n(KICK, 2), n(SNARE, 3) }
  for i = 0, 7 do notes[#notes + 1] = n(HH, i * 0.5) end
  notes[#notes + 1] = n(HH, 4) -- next bar, so the 8th hi-hat has a next note
  local v = compute(notes)
  for i = 1, 4 do eq(v[i], 127, "shell " .. i) end
  for i = 5, 12, 2 do eq(v[i], 92, "on-beat hihat " .. i) end
  for i = 6, 12, 2 do eq(v[i], 86, "off-beat hihat " .. i) end
  eq(v[13], 108, "last hi-hat of the take is alone, on the beat")
end)

test("gap classes: alone / eighth / fast (crash, no accent rule)", function()
  local v = compute({ n(CRASH, 0), n(CRASH, 0.5), n(CRASH, 2) })
  eq(v[1], 101, "eighth gap")
  eq(v[2], 117, "gap of 1.5 is alone")
  eq(v[3], 117, "last note is alone")
end)

test("eighth-note triplets and sixteenths are fast", function()
  local v = compute({ n(CRASH, 0), n(CRASH, 1 / 3), n(CRASH, 2 / 3), n(CRASH, 1), n(CRASH, 1.25) })
  eq(v[1], 90, "triplet")
  eq(v[2], 90, "triplet")
  eq(v[3], 90, "triplet")
  eq(v[4], 90, "sixteenth")
  eq(v[5], 117, "last")
end)

test("dotted eighth counts as eighth", function()
  local v = compute({ n(CRASH, 0), n(CRASH, 0.75), n(CRASH, 4) })
  eq(v[1], 101, "dotted eighth")
end)

test("cymbal offsets: crash -10, ride -20, hi-hat -25 (off the beat)", function()
  local v = compute({
    n(CRASH, 0.5), n(CRASH, 1.0), n(CRASH, 1.25), n(CRASH, 4.5),
    n(RIDE, 0.25), n(RIDE, 0.75), n(RIDE, 0.875), n(RIDE, 4.5),
    n(HH, 0.25), n(HH, 0.75), n(HH, 0.875), n(HH, 4.5),
  })
  eq(v[1], 101, "crash eighth"); eq(v[2], 90, "crash fast"); eq(v[3], 117, "crash alone")
  eq(v[5], 91, "ride eighth"); eq(v[6], 80, "ride fast"); eq(v[7], 107, "ride alone")
  eq(v[9], 86, "hihat eighth"); eq(v[10], 75, "hihat fast"); eq(v[11], 102, "hihat alone")
end)

test("hi-hat and ride: +6 on every on-beat note, whatever its speed", function()
  local v = compute({
    n(HH, 0), n(HH, 0.5), n(HH, 1), n(HH, 1.25), n(HH, 1.5), n(HH, 2), n(HH, 6),
    n(RIDE, 0), n(RIDE, 0.5), n(RIDE, 1), n(RIDE, 1.25), n(RIDE, 1.5), n(RIDE, 2), n(RIDE, 6),
  })
  eq(v[1], 92, "hihat eighth on beat");   eq(v[2], 86, "hihat eighth off beat")
  eq(v[3], 81, "hihat fast on beat");     eq(v[4], 75, "hihat fast off beat")
  eq(v[5], 86, "hihat eighth off beat");  eq(v[6], 108, "hihat alone on beat")
  eq(v[7], 108, "last hihat, on beat")
  eq(v[8], 97, "ride eighth on beat");    eq(v[9], 91, "ride eighth off beat")
  eq(v[10], 86, "ride fast on beat");     eq(v[11], 80, "ride fast off beat")
  eq(v[12], 91, "ride eighth off beat");  eq(v[13], 113, "ride alone on beat")
  eq(v[14], 113, "last ride, on beat")
end)

test("hi-hat and ride accent needs no run; crash has no accent", function()
  local v = compute({ n(HH, 1), n(RIDE, 2), n(CRASH, 0), n(CRASH, 4) })
  eq(v[1], 108, "single hihat on beat 2")
  eq(v[2], 113, "single ride on beat 3")
  eq(v[3], 117, "crash on the downbeat is not accented")
end)

test("accent bonus is capped at 127", function()
  local piece = { velocities = { 125, 111, 100 } }
  eq(Core.velocity_for(piece, Core.ALONE, { bonus = 6 }), 127, "capped")
  eq(Core.velocity_for(piece, Core.FAST, { bonus = 6 }), 106, "not capped")
  eq(Core.velocity_for(piece, Core.FAST, { velocity = "alone" }), 125, "alone mode")
  eq(Core.velocity_for(piece, Core.FAST, nil), 100, "no accent")
end)

test("groups are independent: crash on 1 stays alone despite hi-hat eighths", function()
  local notes = { n(CRASH, 0), n(CRASH, 4) }
  for i = 0, 15 do notes[#notes + 1] = n(HH, i * 0.5) end
  local v = compute(notes)
  eq(v[1], 117, "crash")
  eq(v[2], 117, "crash")
end)

test("kick, snare and toms share one group", function()
  -- kick on 1, snare on the 'and' of 1: the kick is an eighth away from the snare
  local v = compute({ n(KICK, 0), n(SNARE, 0.5), n(TOM, 2), n(KICK, 4) })
  eq(v[1], 111, "kick before snare")
  eq(v[2], 127, "snare then 1.5 gap")
  eq(v[3], 127, "tom")
end)

test("simultaneous notes form one onset (no zero gap)", function()
  local v = compute({ n(KICK, 0), n(SNARE, 0), n(CRASH, 0), n(KICK, 1), n(SNARE, 1) })
  eq(v[1], 127, "kick"); eq(v[2], 127, "snare"); eq(v[3], 117, "crash")
  eq(v[4], 127, "kick"); eq(v[5], 127, "snare")
end)

test("accent: sixteenth run gets 127 on the beat, 100 elsewhere", function()
  local v = compute({ n(SNARE, 0), n(SNARE, 0.25), n(SNARE, 0.5), n(SNARE, 0.75), n(KICK, 1), n(KICK, 3) })
  eq(v[1], 127, "on beat 1 (accent)")
  eq(v[2], 100, "1e")
  eq(v[3], 100, "1&")
  eq(v[4], 100, "1a")
  eq(v[5], 127, "beat 2, alone")
  eq(v[6], 127, "beat 4")
end)

test("accent: on-beat note in the middle of a run is raised from fast to 127", function()
  local v = compute({ n(KICK, 0.75), n(KICK, 1), n(KICK, 1.25), n(KICK, 1.5) })
  eq(v[1], 100, "1a")
  eq(v[2], 127, "beat 2 accent")
  eq(v[3], 100, "2e")
  eq(v[4], 127, "last note is alone")
end)

test("accent: a run of exactly three qualifies", function()
  local v = compute({ n(KICK, 0.5), n(KICK, 1), n(KICK, 1.25), n(SNARE, 3) })
  eq(v[1], 111, "1&")
  eq(v[2], 127, "beat 2 accent")
  eq(v[3], 127, "2e: next is 1.75 away, alone")
end)

test("no accent for runs shorter than three", function()
  local v = compute({ n(KICK, 0.5), n(KICK, 1), n(SNARE, 3) })
  eq(v[1], 111, "1&")
  eq(v[2], 127, "beat 2 is alone anyway")
  local v2 = compute({ n(KICK, 0.75), n(KICK, 1), n(KICK, 2), n(KICK, 3) })
  eq(v2[1], 100, "1a fast")
  eq(v2[2], 127, "beat 2 alone (gap 1)")
end)

test("the run-of-three accent to 127 applies only to the shells group", function()
  local notes = {}
  for i = 0, 7 do notes[#notes + 1] = n(HH, i * 0.25) end
  local v = compute(notes)
  eq(v[1], 81, "hihat on beat 1 stays fast, +6")
  eq(v[5], 81, "hihat on beat 2 stays fast, +6")
  eq(v[2], 75, "off-beat hihat")
end)

test("humanize: every note gets +-3, capped at 127", function()
  local notes = {
    n(KICK, 0), n(CRASH, 0), n(CRASH, 2.5), n(CRASH, 3), n(HH, 0), n(HH, 0.5), n(HH, 4),
    n(RIDE, 1), n(KICK, 2.5), n(KICK, 3.0),
  }
  local base = { 127, 117, 101, 117, 92, 102, 108, 113, 111, 127 }
  local up, down = compute(notes, highest), compute(notes, lowest)
  for i = 1, #notes do
    eq(up[i], math.min(127, base[i] + 3), "highest, note " .. i)
    eq(down[i], base[i] - 3, "lowest, note " .. i)
  end
end)

test("humanize: off-beat notes in runs use +-5 instead of +-3, not both", function()
  local notes = { n(HH, 0), n(HH, 0.25), n(HH, 0.5), n(HH, 0.75), n(HH, 1), n(HH, 3) }
  local up, down = compute(notes, highest), compute(notes, lowest)
  eq(up[1], 84, "on beat 81+3"); eq(down[1], 78, "on beat 81-3")
  eq(up[2], 80, "off beat 75+5"); eq(down[2], 70, "off beat 75-5")
end)

test("humanize: off-beat notes of a run of three or more get the wider offset", function()
  local notes = { n(SNARE, 0), n(SNARE, 0.25), n(SNARE, 0.5), n(SNARE, 0.75), n(KICK, 1), n(KICK, 3) }
  local v, stats = compute(notes, plus5)
  eq(v[1], 127, "on beat 1 keeps the exact accent")
  eq(v[2], 105, "1e"); eq(v[3], 105, "1&"); eq(v[4], 105, "1a")
  eq(v[5], 127, "beat 2 ends the run and is alone: exact")
  eq(v[6], 127, "beat 4 alone")
  eq(stats.loose_count, 3, "three notes humanized")
  v = compute(notes, minus5)
  eq(v[2], 95, "1e minus"); eq(v[4], 95, "1a minus")
end)

test("humanize: triplets count as a run", function()
  local v = compute({ n(KICK, 0), n(KICK, 1 / 3), n(KICK, 2 / 3), n(KICK, 1), n(KICK, 3) }, plus5)
  eq(v[1], 127, "downbeat accent, exact")
  eq(v[2], 105, "second triplet note")
  eq(v[3], 105, "third triplet note")
  eq(v[4], 127, "beat 2 is alone, exact")
  local v2 = compute({ n(KICK, 1 / 3), n(KICK, 2 / 3), n(KICK, 1), n(KICK, 3) }, minus5)
  eq(v2[1], 95, "run of exactly three (two fast notes plus the one that ends it)")
  eq(v2[2], 95, "")
  eq(v2[3], 127, "last of the run")
end)

test("humanize: eighth-note runs qualify, pairs do not", function()
  local v = compute({ n(KICK, 0.5), n(KICK, 1), n(KICK, 1.5), n(KICK, 2), n(SNARE, 4) }, plus5)
  eq(v[1], 116, "1& eighth in a run of four")
  eq(v[2], 127, "beat 2 accent")
  eq(v[3], 116, "2& eighth")
  eq(v[4], 127, "beat 3 alone")
  local v2 = compute({ n(KICK, 0.5), n(KICK, 1), n(SNARE, 3) }, plus5)
  eq(v2[1], 111, "a pair is not a run: exact")
  local v3 = compute({ n(CRASH, 0.5), n(CRASH, 1), n(CRASH, 4) }, plus5)
  eq(v3[1], 101, "crash pair exact")
end)

test("humanize: applies to every group; on-beat hi-hats keep their +6 exactly", function()
  local notes = {}
  for i = 0, 7 do notes[#notes + 1] = n(HH, i * 0.5) end
  notes[#notes + 1] = n(HH, 4)
  for i = 0, 3 do notes[#notes + 1] = n(CRASH, i * 0.25) end
  notes[#notes + 1] = n(RIDE, 2); notes[#notes + 1] = n(RIDE, 2.5); notes[#notes + 1] = n(RIDE, 3)
  notes[#notes + 1] = n(RIDE, 6)
  local v = compute(notes, minus5)
  for i = 1, 8, 2 do eq(v[i], 92, "on-beat hihat " .. i) end
  for i = 2, 8, 2 do eq(v[i], 81, "off-beat hihat " .. i) end
  eq(v[9], 108, "last hihat")
  eq(v[10], 90, "crash on beat 1: fast, exact (no accent, no humanize)")
  eq(v[11], 85, "crash 1e"); eq(v[12], 85, "crash 1&"); eq(v[13], 117, "crash 1a ends the run")
  eq(v[14], 97, "ride beat 3 exact"); eq(v[15], 86, "ride 3& humanized"); eq(v[16], 113, "ride beat 4 alone")
end)

test("humanize: each note draws its own offset, including simultaneous notes", function()
  local seq, k = { -5, 3, 0, -2, 5, 1, 4, -4 }, 0
  local function next_offset(_, hi)
    if hi ~= 5 then return 0 end
    k = k + 1
    return seq[k]
  end
  local notes = { n(KICK, 0), n(KICK, 0.25), n(SNARE, 0.25), n(KICK, 0.5), n(KICK, 0.75), n(KICK, 1), n(KICK, 3) }
  local v = compute(notes, next_offset)
  local seen = {}
  for i = 2, 5 do seen[v[i]] = true end
  eq(k, 4, "four draws for four humanized notes")
  local distinct = 0
  for _ in pairs(seen) do distinct = distinct + 1 end
  eq(distinct, 4, "four different velocities from four different draws")
  eq(v[1], 127, "downbeat"); eq(v[6], 127, "beat 2 alone")
end)

test("humanize: real math.random stays within the range", function()
  local notes = {}
  for i = 0, 31 do notes[#notes + 1] = n(KICK, i * 0.25) end
  local v = compute(notes, math.random)
  local moved = 0
  for i = 1, 32 do
    if (i - 1) % 4 == 0 then
      eq(v[i] >= 124 and v[i] <= 127, true, "on-beat kick " .. i)
    elseif i == 32 then
      eq(v[i] >= 124 and v[i] <= 127, true, "last note alone")
    else
      eq(v[i] >= 95 and v[i] <= 105 and v[i] == math.floor(v[i]), true, "within 100 +-5, integer: " .. tostring(v[i]))
      if v[i] ~= 100 then moved = moved + 1 end
    end
  end
  eq(moved > 0, true, "random offsets actually change something")
end)

test("humanize: clamped to 1..127 and disabled with both ranges at 0", function()
  eq(Core.humanize(126, 5, plus5), 127, "upper clamp")
  eq(Core.humanize(3, 5, minus5), 1, "lower clamp")
  eq(Core.humanize(100, 5, function(m, n) return m + n end), 100, "range passed as -5, 5")
  local saved = CONFIG.HUMANIZE
  CONFIG.HUMANIZE = { RANGE = 0, RUN_RANGE = 0, MIN_RUN = 3 }
  local v, stats = compute({ n(SNARE, 0), n(SNARE, 0.25), n(SNARE, 0.5), n(SNARE, 0.75), n(KICK, 3) }, highest)
  CONFIG.HUMANIZE = saved
  eq(v[1], 127, "on beat exact when disabled")
  eq(v[2], 100, "off beat exact when disabled")
  eq(stats.loose_count, 2, "loose notes are still counted")
end)

test("double bass: on-beat kicks and backbeat snares at 127, other kicks 100", function()
  local notes = {}
  for i = 0, 15 do notes[#notes + 1] = n(KICK, i * 0.25) end
  notes[#notes + 1] = n(SNARE, 1)
  notes[#notes + 1] = n(SNARE, 3)
  local v = compute(notes)
  eq(v[1], 127, "kick beat 1"); eq(v[5], 127, "kick beat 2")
  eq(v[9], 127, "kick beat 3"); eq(v[13], 127, "kick beat 4")
  eq(v[2], 100, "kick 1e"); eq(v[15], 100, "kick 4&")
  eq(v[16], 127, "kick 4a is the last note of the take, so it is alone")
  eq(v[17], 127, "snare beat 2"); eq(v[18], 127, "snare beat 4")
end)

test("beat position is measure-relative, not project-relative", function()
  -- a run crossing into a new measure that starts at qn 7.5 (e.g. after a 7/8 bar)
  local v = compute({
    n(KICK, 7.0, 3.5), n(KICK, 7.25, 3.75), n(KICK, 7.5, 0), n(KICK, 7.75, 0.25),
  })
  eq(v[1], 100, "qn 7.0 is integer but not on a measure beat")
  eq(v[2], 100, "3.75")
  eq(v[3], 127, "new measure downbeat accent")
  eq(v[4], 127, "last")
end)

test("tolerance: small drift still counts", function()
  local tol = CONFIG.TOLERANCE_QN
  eq(Core.classify_gap(0.5 - tol / 2, tol), Core.EIGHTH, "slightly short eighth")
  eq(Core.classify_gap(0.5 - tol * 2, tol), Core.FAST, "clearly short of an eighth")
  eq(Core.classify_gap(1 - tol / 2, tol), Core.ALONE, "slightly short quarter")
  eq(Core.is_on_beat(1 + tol / 2, tol), true, "slightly late")
  eq(Core.is_on_beat(1 + tol * 2, tol), false, "too late")
  eq(Core.is_on_beat(0, tol), true, "downbeat")
  local v = compute({ n(KICK, 0), n(SNARE, tol / 2), n(KICK, 1) })
  eq(v[1], 127, "near-simultaneous kick is one onset")
  eq(v[2], 127, "near-simultaneous snare is one onset")
end)

test("unmapped pitches are skipped and reported", function()
  local v, stats = compute({ n(KICK, 0), n(39, 0), n(56, 1), n(56, 2) })
  eq(v[1], 127, "kick")
  eq(v[2], nil, "hand clap untouched")
  eq(v[3], nil, "cowbell untouched")
  eq(stats.unmapped_count, 3, "unmapped count")
  eq(stats.unmapped[39], 1, "clap count")
  eq(stats.unmapped[56], 2, "cowbell count")
  eq(stats.mapped_count, 1, "mapped count")
  eq(stats.per_piece.kick, 1, "per piece")
end)

test("Songsterr's Toontrack-numbered articulations follow the hi-hat and ride rules", function()
  local OPEN_HH, OPEN_HH_TIP, RIDE_BELL = 18, 17, 88
  local v = compute({
    n(OPEN_HH, 0), n(OPEN_HH, 0.5), n(OPEN_HH_TIP, 1), n(OPEN_HH, 1.5), n(OPEN_HH, 4),
    n(RIDE_BELL, 2), n(RIDE_BELL, 2.5), n(RIDE_BELL, 3), n(RIDE_BELL, 6),
  })
  eq(v[1], 92, "open hi-hat eighth on beat 1")
  eq(v[2], 86, "open hi-hat eighth off beat")
  eq(v[3], 92, "open hi-hat tip is a hi-hat too, on beat 2")
  eq(v[4], 102, "open hi-hat before a long gap is alone")
  eq(v[6], 82, "ride bell eighth on beat 3")
  eq(v[7], 76, "ride bell eighth off beat")
  eq(v[8], 98, "ride bell alone on beat 4")
  local v2 = compute({ n(42, 0), n(OPEN_HH, 0.5), n(42, 4) })
  eq(v2[1], 92, "closed and open hi-hat share the group: closed is an eighth from the open")
end)

test("ride bell: ride rule minus 15, same group and accent as the ride", function()
  local BELL = 53
  local v = compute({ n(BELL, 0), n(BELL, 0.5), n(RIDE, 1), n(BELL, 1.25), n(BELL, 1.5), n(BELL, 2), n(BELL, 6) })
  eq(v[1], 82, "bell eighth on beat 1 (+6)")
  eq(v[2], 76, "bell eighth off beat")
  eq(v[3], 86, "ride fast on beat 2: the bell an eighth later is in the same group")
  eq(v[4], 65, "bell fast off beat")
  eq(v[5], 76, "bell eighth off beat")
  eq(v[6], 98, "bell alone on beat 3")
  eq(v[7], 98, "last bell, on beat")
end)

test("every General MIDI drum pitch in the map resolves to a piece", function()
  local map = Core.build_pitch_map(CONFIG.PIECES)
  eq(map[36].name, "kick", "36"); eq(map[38].name, "snare", "38"); eq(map[37].name, "snare", "37")
  eq(map[42].name, "hihat", "42"); eq(map[46].name, "hihat", "46"); eq(map[44].name, "hihat", "44")
  eq(map[49].name, "crash", "49"); eq(map[57].name, "crash", "57"); eq(map[52].name, "crash", "china")
  eq(map[55].name, "crash", "splash"); eq(map[51].name, "ride", "51"); eq(map[53].name, "ridebell", "bell")
  eq(map[41].name, "tom", "41"); eq(map[50].name, "tom", "50")
  eq(map[17].name, "hihat", "17"); eq(map[18].name, "hihat", "18"); eq(map[88].name, "ridebell", "88")
end)

test("empty take", function()
  local v, stats = compute({})
  eq(next(v), nil, "no velocities")
  eq(stats.mapped_count, 0, "mapped")
  eq(stats.loose_count, 0, "humanized")
end)

test("summary text", function()
  local totals = { takes = 2, changed = 10, mapped_count = 12, unmapped_count = 2, loose_count = 0,
    per_piece = { kick = 5, snare = 7 }, unmapped = { [39] = 2 } }
  eq(Core.format_summary(totals, CONFIG),
    "RRVelocity: updated 10 of 12 drum notes in 2 takes (kick 5, snare 7, tom 0, hihat 0, crash 0, ride 0, ridebell 0).\n"
    .. "Left 2 notes with unmapped pitches untouched: 39 (x2).\nRandom variation: +-3.\n", "summary")
  totals.loose_count = 1
  eq(Core.format_summary(totals, CONFIG):match("[^\n]*\n$"),
    "Random variation: +-3, and +-5 on 1 off-beat note in runs.\n", "variation line")
end)

---------------------------------------------------------------------------
-- Integration tests against a fake `reaper` API
---------------------------------------------------------------------------
local PPQ = 960

local function fake_take(guid, notes)
  -- notes: { {pitch=, qn=, vel=, sel=} ... }
  local take = { guid = guid, notes = {} }
  for i, nt in ipairs(notes) do
    take.notes[i] = { sel = nt.sel or false, muted = false, start = nt.qn * PPQ,
      stop = nt.qn * PPQ + 120, chan = 9, pitch = nt.pitch, vel = nt.vel or 64 }
  end
  return take
end

local function fake_reaper(opts)
  local log = { set_notes = {}, console = {}, boxes = {}, undo = {}, sorted = {} }
  local r = {}
  function r.MIDIEditor_GetActive() return opts.editor_take and "editor" or nil end
  function r.MIDIEditor_GetTake(_) return opts.editor_take end
  function r.CountSelectedMediaItems(_) return #(opts.selected or {}) end
  function r.GetSelectedMediaItem(_, i) return opts.selected[i + 1] end
  function r.GetActiveTake(item) return item.take end
  function r.TakeIsMIDI(take) return take.is_midi ~= false end
  function r.GetSetMediaItemTakeInfo_String(take, key, _, _) return true, take.guid end
  function r.MIDI_CountEvts(take) return true, #take.notes, 0, 0 end
  function r.MIDI_GetNote(take, i)
    local nt = take.notes[i + 1]
    return true, nt.sel, nt.muted, nt.start, nt.stop, nt.chan, nt.pitch, nt.vel
  end
  function r.MIDI_GetProjQNFromPPQPos(_, ppq) return ppq / PPQ end
  function r.TimeMap_QNToMeasures(_, qn)
    local m = math.floor(qn / 4)
    return m + 1, m * 4, m * 4 + 4
  end
  function r.MIDI_SetNote(take, i, sel, muted, s, e, chan, pitch, vel, nosort)
    log.set_notes[#log.set_notes + 1] = { take = take, i = i, sel = sel, muted = muted, s = s,
      e = e, chan = chan, pitch = pitch, vel = vel, nosort = nosort }
    take.notes[i + 1].vel = vel
  end
  function r.MIDI_Sort(take) log.sorted[#log.sorted + 1] = take end
  function r.Undo_BeginBlock() log.undo[#log.undo + 1] = "begin" end
  function r.Undo_EndBlock(desc, flags) log.undo[#log.undo + 1] = "end:" .. desc .. ":" .. flags end
  function r.PreventUIRefresh(_) end
  function r.UpdateArrange() end
  function r.ShowConsoleMsg(msg) log.console[#log.console + 1] = msg end
  function r.ShowMessageBox(msg, title, kind) log.boxes[#log.boxes + 1] = { msg = msg, title = title, kind = kind } end
  function r.time_precise() return os.clock() + 1234.5678 end
  return r, log
end

local function run_script_with(opts)
  local r, log = fake_reaper(opts)
  -- Offsets are zero unless the test asks for real randomness.
  local real_random = math.random
  _G.reaper = r
  math.random = opts.random or zero
  local ok, err = pcall(dofile, SCRIPT)
  math.random = real_random
  _G.reaper = nil
  if not ok then error(err) end
  return log
end

test("integration: selected item gets velocities, undo block and summary", function()
  local take = fake_take("{A}", {
    { pitch = KICK, qn = 0, vel = 64 }, { pitch = SNARE, qn = 1, vel = 127 },
    { pitch = HH, qn = 0, vel = 64 }, { pitch = HH, qn = 0.5, vel = 64 }, { pitch = 39, qn = 2 },
  })
  local log = run_script_with({ selected = { { take = take } } })
  eq(take.notes[1].vel, 127, "kick written")
  eq(take.notes[2].vel, 127, "snare unchanged value")
  eq(take.notes[3].vel, 92, "hihat eighth on the beat")
  eq(take.notes[4].vel, 102, "last hihat, off beat")
  eq(take.notes[5].vel, 64, "unmapped untouched")
  eq(#log.set_notes, 3, "only changed notes are written")
  eq(log.set_notes[1].i, 0, "note index is zero-based")
  eq(log.set_notes[1].pitch, nil, "pitch left unchanged")
  eq(log.set_notes[1].s, nil, "position left unchanged")
  eq(log.set_notes[1].nosort, true, "noSort")
  eq(#log.sorted, 1, "MIDI_Sort called once")
  eq(log.undo[1], "begin", "undo begin")
  eq(log.undo[2], "end:RRVelocity: set drum velocities:-1", "undo end")
  eq(#log.boxes, 0, "no dialog on success")
  eq(log.console[1],
    "RRVelocity: updated 3 of 4 drum notes in 1 take (kick 1, snare 1, tom 0, hihat 2, crash 0, ride 0, ridebell 0).\n"
    .. "Left 1 note with unmapped pitches untouched: 39 (x1).\nRandom variation: +-3.\n", "summary")
end)

test("integration: a sixteenth run is humanized within range and reported", function()
  local notes = {}
  for i = 0, 7 do notes[#notes + 1] = { pitch = SNARE, qn = i * 0.25, vel = 1 } end
  local take = fake_take("{H}", notes)
  local log = run_script_with({ selected = { { take = take } }, random = math.random })
  for _, i in ipairs({ 1, 5, 8 }) do
    local v = take.notes[i].vel
    eq(v >= 124 and v <= 127, true, "note " .. i .. " within 127 -3: " .. tostring(v))
  end
  for _, i in ipairs({ 2, 3, 4, 6, 7 }) do
    local v = take.notes[i].vel
    eq(v >= 95 and v <= 105, true, "note " .. i .. " within 100 +-5: " .. tostring(v))
  end
  eq(log.console[1]:find("+-5 on 5 off-beat notes in runs.", 1, true) ~= nil, true, "summary line")
end)

test("integration: nothing selected shows a message box and writes nothing", function()
  local log = run_script_with({ selected = {} })
  eq(#log.boxes, 1, "one message box")
  eq(log.boxes[1].title, "RRVelocity", "title")
  eq(#log.set_notes, 0, "no writes")
  eq(#log.undo, 0, "no undo block")
end)

test("integration: MIDI editor take and selected items are merged without duplicates", function()
  local a = fake_take("{A}", { { pitch = KICK, qn = 0 } })
  local b = fake_take("{B}", { { pitch = SNARE, qn = 0 } })
  local audio = { guid = "{C}", notes = {}, is_midi = false }
  local log = run_script_with({ editor_take = a, selected = { { take = a }, { take = b }, { take = audio } } })
  eq(#log.sorted, 2, "two takes processed")
  eq(a.notes[1].vel, 127, "editor take")
  eq(b.notes[1].vel, 127, "selected take")
  eq(log.console[1]:match("in (%d) takes"), "2", "summary counts takes")
end)

print(string.format("%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
