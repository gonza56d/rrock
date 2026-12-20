-- RRSlip tests. Run with plain Lua from anywhere:
--   lua RRSlip/tests/run_tests.lua
-- Exits with status 1 when a test fails.

local here = (arg and arg[0] or ""):match("^(.*)[/\\]") or "."
local SCRIPT = here .. "/../RRSlip.lua"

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

local function near(actual, expected, tol, what)
  if type(actual) ~= "number" or math.abs(actual - expected) > tol then
    failed = failed + 1
    print(string.format("  FAIL %s: %s expected %s (±%s), got %s",
      current, what or "", tostring(expected), tostring(tol), tostring(actual)))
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

---------------------------------------------------------------------------
-- synthetic DI guitar
---------------------------------------------------------------------------
local SR = 48000

-- plucks: list of { t = seconds, amp = 0..1, f = Hz, decay = seconds, attack = seconds, spike = 0..1 }
-- A pick attack is modelled as a short bright spike (the pick leaving the string) on top of
-- the sustained tone. Consecutive plucks use different pitches so they do not phase-cancel.
local PITCHES = { 110, 146.83, 196, 123.47, 164.81 }
local function make_signal(plucks, extra)
  local seed = 12345
  return function(t)
    local v = 0
    for i, p in ipairs(plucks) do
      local dt = t - p.t
      if dt >= 0 then
        local f = p.f or PITCHES[(i - 1) % #PITCHES + 1]
        local attack = p.attack or 0.001
        local ramp = dt < attack and dt / attack or 1
        local amp = p.amp or 0.5
        local env = amp * ramp * math.exp(-dt / (p.decay or 0.4))
        v = v + env * (math.sin(2 * math.pi * f * dt) + 0.5 * math.sin(4 * math.pi * f * dt)
          + 0.25 * math.sin(6 * math.pi * f * dt)) / 1.75
        local spike = p.spike or 2.5
        if dt < 0.010 then v = v + amp * spike * math.exp(-dt / 0.002) end
      end
      -- the pick touching the string shortly before the slant: a small click
      local blip = p.blip or 0
      local db = t - (p.t - (p.blip_lead or 0.020))
      if blip > 0 and db >= 0 and db < 0.004 then
        v = v + (p.amp or 0.5) * blip * math.sin(2 * math.pi * 900 * db) * math.exp(-db / 0.001)
      end
    end
    if extra then v = v + extra(t) end
    seed = (seed * 1103515245 + 12345) % 2147483648
    return v + (seed / 2147483648 - 0.5) * 2e-4
  end
end

local function render(signal, seconds, channels)
  channels = channels or 1
  local frames = math.floor(seconds * SR)
  local samples = {}
  for i = 0, frames - 1 do
    local v = signal(i / SR)
    for c = 1, channels do samples[i * channels + c] = (c == 1) and v or v * 0.5 end
  end
  return samples, frames
end

local function envelope_of(samples, frames, channels)
  local follower = Core.Envelope.new(SR, channels or 1, CONFIG.DETECT.HOP)
  -- feed in uneven chunks to exercise chunk boundaries
  local offset, chunk = 0, 7001
  while offset < frames do
    local n = math.min(chunk, frames - offset)
    local part = {}
    local ch = channels or 1
    for i = 1, n * ch do part[i] = samples[offset * ch + i] end
    follower:feed(part, n)
    offset = offset + n
  end
  return follower:finish()
end

local function detect(plucks, seconds, extra)
  local samples, frames = render(make_signal(plucks, extra), seconds)
  local env, at = envelope_of(samples, frames)
  return Core.detect_onsets(env, at, CONFIG.DETECT.HOP, SR, CONFIG.DETECT)
end

---------------------------------------------------------------------------
-- Envelope
---------------------------------------------------------------------------
test("envelope: peak per hop, chunk boundaries, uneven tail", function()
  local follower = Core.Envelope.new(1000, 1, 0.004) -- hop = 4 samples
  follower:feed({ 0.1, -0.5, 0.2, 0.0, 0.3 }, 5)
  follower:feed({ -0.9, 0.1, 0.2, 0.05 }, 4)
  local env, at = follower:finish()
  eq(#env, 3, "hops")
  near(env[1], 0.5, 1e-12, "hop 1")
  near(env[2], 0.9, 1e-12, "hop 2 spans the two chunks")
  near(env[3], 0.05, 1e-12, "partial last hop")
  eq(at[1], 1, "peak frame of hop 1")
  eq(at[2], 1, "peak frame of hop 2 (second frame of the hop)")
  eq(at[3], 0, "peak frame of hop 3")
end)

test("envelope: multi-channel takes the loudest channel", function()
  local follower = Core.Envelope.new(1000, 2, 0.002)
  follower:feed({ 0.1, -0.7, 0.2, 0.1, 0.3, 0.0, -0.4, 0.1 }, 4)
  local env = follower:finish()
  eq(#env, 2, "hops")
  near(env[1], 0.7, 1e-12, "right channel peak")
  near(env[2], 0.4, 1e-12, "left channel peak")
end)

---------------------------------------------------------------------------
-- Onset detection
---------------------------------------------------------------------------
test("detect: plucks are found on their slant within 0.3 ms and trusted", function()
  local times = { 0.1, 0.6, 1.1, 1.35, 1.6 }
  local plucks = {}
  for _, t in ipairs(times) do plucks[#plucks + 1] = { t = t } end
  local onsets, peak = detect(plucks, 2.0)
  eq(#onsets, #times, "count")
  for i, t in ipairs(times) do
    near(onsets[i] and onsets[i].t, t, 0.0011, "onset " .. i)
    eq(onsets[i] and onsets[i].confident, true, "confident " .. i)
  end
  eq(peak > 1.0 and peak < 2.0, true, "item peak is the slant, above the 0.5 sustain")
end)

test("detect: the slant is found, not the pick-contact blip before it", function()
  -- blips 20 ms before the slant (inside the local-maximum window) and, as in real palm-muted
  -- recordings, 30 ms before it out of silence (a separate small peak)
  for _, lead in ipairs({ 0.020, 0.030 }) do
    local times = { 0.3, 0.55, 0.8, 0.925, 1.05 }
    local plucks = {}
    for _, t in ipairs(times) do plucks[#plucks + 1] = { t = t, decay = 0.04, blip = 0.15, blip_lead = lead } end
    local onsets = detect(plucks, 1.5)
    eq(#onsets, #times, "count: blips are not strokes (lead " .. lead .. ")")
    for i, t in ipairs(times) do
      near(onsets[i] and onsets[i].t, t, 0.0011, "slant " .. i)
      eq(onsets[i] and onsets[i].confident, true, "confident " .. i)
    end
  end
  -- a real quick double stroke of similar level is kept
  local pair = detect({ { t = 0.3, amp = 0.4, decay = 0.04 }, { t = 0.34, amp = 0.5, decay = 0.04 } }, 0.8)
  eq(#pair, 2, "double stroke kept")
end)

test("detect: a restrike over a ringing note is found, trusted only when clearly louder", function()
  -- a loud note still ringing (~0.4) when another string is struck softly, then hard
  local onsets = detect({
    { t = 0.1, amp = 0.5, decay = 2.0, f = 110 },
    { t = 0.5, amp = 0.15, f = 146.83 },            -- peak ~0.65 vs base ~0.23: ratio ~2.8
    { t = 1.0, amp = 0.5, decay = 2.0, f = 110 },
    { t = 1.4, amp = 0.8, f = 146.83 },             -- peak ~2 vs ~0.4: ratio ~5
  }, 2.0)
  eq(#onsets, 4, "count")
  eq(onsets[2] and onsets[2].confident, false, "soft restrike detected but not trusted")
  eq(onsets[2] and onsets[2].ratio < CONFIG.DETECT.ANCHOR_RATIO, true, "soft restrike ratio below anchor ratio")
  eq(onsets[4] and onsets[4].confident, true, "hard restrike trusted")
  near(onsets[4] and onsets[4].t, 1.4, 0.0011, "hard restrike position")
end)

test("detect: a volume swell is not a stroke", function()
  local onsets = detect({ { t = 0.2, amp = 0.5, attack = 0.080, spike = 0 }, { t = 0.9 } }, 1.5)
  eq(#onsets, 1, "only the pick")
  near(onsets[1] and onsets[1].t, 0.9, 0.0011, "pick position")
  eq(onsets[1] and onsets[1].confident, true, "pick trusted")
end)

test("detect: strokes closer than MIN_GAP collapse into the louder one", function()
  local onsets = detect({ { t = 0.2, amp = 0.3 }, { t = 0.22, amp = 0.5 }, { t = 0.5 } }, 1.0)
  eq(#onsets, 2, "count")
  near(onsets[1].t, 0.22, 0.0011, "louder of the pair")
  near(onsets[2].t, 0.5, 0.0011, "second")
end)

test("detect: sustained beating and very low notes do not retrigger", function()
  local beating = function(t)
    if t < 0.1 then return 0 end
    local dt = t - 0.1
    return 0.3 * (math.sin(2 * math.pi * 110 * dt) + math.sin(2 * math.pi * 112 * dt)) / 2
  end
  local onsets = detect({}, 3.0, beating)
  eq(#onsets, 1, "only the start of the beating pair")
  local low = detect({ { t = 0.1, f = 46, decay = 3.0, amp = 0.8 } }, 3.0)
  eq(#low, 1, "only the start of the low note")
end)

test("detect: silence and faint noise give nothing; faint strokes are not trusted", function()
  local onsets = detect({}, 1.0)
  eq(#onsets, 0, "noise only")
  -- a palm-muted loud note (gone by 0.7 s), then a stroke 40 dB quieter
  local faint = detect({ { t = 0.2, amp = 0.5, decay = 0.05 }, { t = 0.7, amp = 0.5 * 10 ^ (-36 / 20) } }, 1.2)
  eq(#faint, 2, "faint stroke detected")
  eq(faint[2] and faint[2].confident, false, "faint stroke not trusted")
end)

test("detect: tremolo picking at 16 notes per second is resolved", function()
  local plucks = {}
  for i = 0, 15 do plucks[#plucks + 1] = { t = 0.1 + i * 0.0625, amp = 0.5, decay = 0.05 } end
  local onsets = detect(plucks, 1.3)
  eq(#onsets, 16, "count")
  for i, p in ipairs(plucks) do near(onsets[i] and onsets[i].t, p.t, 0.0011, "stroke " .. i) end
end)

---------------------------------------------------------------------------
-- Planning
---------------------------------------------------------------------------
-- constant 120 BPM, 4/4: quarter = 0.5 s
local function grid_for(division_qn, bpm)
  local qps = (bpm or 120) / 60
  return function(t)
    local qn = t * qps
    local measure_start = math.floor(qn / 4) * 4
    local steps = math.floor((qn - measure_start) / division_qn + 0.5)
    local grid_qn = measure_start + steps * division_qn
    return grid_qn / qps, division_qn / qps
  end
end

local function onset(t, confident, peak)
  return { t = t, confident = confident ~= false, peak = peak or 1 }
end

local ITEM = { position = 10, length = 3, startoffs = 0.2, rate = 1 }
local XF, PRE = CONFIG.CROSSFADE, CONFIG.PRE_ATTACK

-- checks geometry invariants: every anchor lands on its grid line, fades meet, no content invented
local function check_geometry(plan, item)
  local slices = plan.slices
  for j, s in ipairs(slices) do
    local nxt = slices[j + 1]
    if s.anchor then
      near(s.source_start + (s.anchor.grid - s.position), s.anchor.t, 1e-9, "slice " .. j .. " attack on grid")
      near(s.snap_offset, s.anchor.grid - s.position, 1e-9, "slice " .. j .. " snap offset")
    end
    if nxt then
      local s_end = s.position + s.length
      near(nxt.position, s_end - XF, 1e-9, "slice " .. j .. " crossfade overlap")
      eq(s.fade_out, XF, "slice " .. j .. " fade out")
      eq(nxt.fade_in, XF, "slice " .. (j + 1) .. " fade in")
      local nxt_source_end_of_prev = s.source_start + s.length
      near(nxt_source_end_of_prev <= nxt.cut + 1e-9 and 1 or 0, 1, 0, "slice " .. j .. " never plays past its cut")
    end
    eq(s.length > CONFIG.MIN_SLICE - 1e-9, true, "slice " .. j .. " long enough")
    eq(s.source_start >= item.position - item.startoffs / item.rate - 1e-9, true, "slice " .. j .. " within source")
  end
  eq(slices[1].fade_in, nil, "head keeps its fade in")
  eq(slices[#slices].fade_out, nil, "last keeps its fade out")
end

test("plan: late and early strokes move to quarter notes with crossfades", function()
  local onsets = { onset(10.512), onset(10.992), onset(11.5), onset(12.03) }
  local plan, stats = Core.plan(ITEM, onsets, grid_for(1), CONFIG)
  eq(stats.anchors, 4, "anchors")
  eq(stats.off_grid, 0, "off grid")
  near(stats.max_shift, 0.03, 1e-9, "max shift")
  local s = plan.slices
  eq(#s, 5, "head + 4 slices")
  -- head
  near(s[1].position, 10, 1e-9, "head position")
  near(s[1].length, (10.512 - PRE) - 0.012 - 10, 1e-9, "head ends at the moved cut (overlap case)")
  -- slice 2: stroke 12 ms late -> moved 12 ms earlier
  near(s[2].delta, -0.012, 1e-9, "delta 2")
  near(s[2].position, s[1].position + s[1].length - XF, 1e-9, "slice 2 start")
  near(s[2].source_start, s[2].position + 0.012, 1e-9, "slice 2 source")
  -- slice 3: stroke 8 ms early -> moved later -> a gap that is filled from before the cut
  near(s[3].delta, 0.008, 1e-9, "delta 3")
  local cut3 = 10.992 - PRE
  near(s[2].position + s[2].length, cut3 - 0.012, 1e-9, "slice 2 ends at its original (moved) end")
  near(s[3].position, cut3 - 0.012 - XF, 1e-9, "slice 3 starts early to fill the gap")
  near(s[3].source_start, s[3].position - 0.008, 1e-9, "slice 3 reveals sustain before the cut")
  -- last slice
  near(s[5].position + s[5].length, 13 - 0.03, 1e-9, "item end moves with the last slice")
  check_geometry(plan, ITEM)
end)

test("plan: strokes far from the grid are left as played and travel with their slice", function()
  -- quarter grid: an eighth note (250 ms away) and a sixteenth (125 ms away) must not move
  local onsets = { onset(10.5), onset(10.75), onset(11.0), onset(11.125), onset(11.51) }
  local plan, stats = Core.plan(ITEM, onsets, grid_for(1), CONFIG)
  eq(stats.anchors, 3, "anchors")
  eq(stats.off_grid, 2, "off grid")
  eq(#plan.slices, 4, "head + 3")
  near(plan.slices[4].delta, -0.01, 1e-9, "late stroke moved")
  check_geometry(plan, ITEM)
end)

test("plan: untrusted strokes never become anchors", function()
  local plan, stats = Core.plan(ITEM, { onset(10.51, false), onset(11.0) }, grid_for(1), CONFIG)
  eq(stats.unsure, 1, "unsure")
  eq(stats.anchors, 1, "anchors")
  eq(#plan.slices, 2, "head + 1")
end)

test("plan: no trusted stroke near the grid means no plan", function()
  local plan, stats = Core.plan(ITEM, { onset(10.75), onset(11.25, false) }, grid_for(1), CONFIG)
  eq(plan, nil, "nil plan")
  eq(stats.off_grid, 1, "off grid")
  eq(stats.unsure, 1, "unsure")
end)

test("plan: max shift is a fraction of the division, capped in seconds", function()
  -- 60 BPM quarter = 1 s: fraction gives 200 ms, cap gives 60 ms -> 70 ms is off grid
  local _, slow = Core.plan(ITEM, { onset(11.07) }, grid_for(1, 60), CONFIG)
  eq(slow.off_grid, 1, "slow tempo: cap applies")
  local _, slow_ok = Core.plan(ITEM, { onset(11.05) }, grid_for(1, 60), CONFIG)
  eq(slow_ok.anchors, 1, "slow tempo: 50 ms is fine")
  -- 240 BPM sixteenth = 62.5 ms: fraction gives 12.5 ms -> 15 ms is off grid
  local _, fast = Core.plan(ITEM, { onset(10.5 + 0.015) }, grid_for(0.25, 240), CONFIG)
  eq(fast.off_grid, 1, "fast tempo: fraction applies")
  local _, fast_ok = Core.plan(ITEM, { onset(10.5 + 0.010) }, grid_for(0.25, 240), CONFIG)
  eq(fast_ok.anchors, 1, "fast tempo: 10 ms is fine")
end)

test("plan: a stroke right before a gap-filling cut is not revealed twice", function()
  -- anchor at 11.0 needs to move +25 ms after a previous anchor at -15 ms: it would reveal
  -- 30 ms before its cut, where an (off-grid) ghost stroke sits -> skip it
  local onsets = { onset(10.515), onset(10.965), onset(10.975) }
  local plan, stats = Core.plan(ITEM, onsets, grid_for(1), CONFIG)
  eq(stats.crowded, 1, "crowded")
  eq(stats.anchors, 1, "anchors")
  eq(#plan.slices, 2, "head + 1")
  -- a quiet pick-contact blip there is harmless
  local _, stats_blip = Core.plan(ITEM, { onset(10.515), onset(10.965, false, 0.1), onset(10.975) }, grid_for(1), CONFIG)
  eq(stats_blip.crowded, 0, "blip ignored")
  eq(stats_blip.anchors, 2, "both anchors")
  -- the same stroke with nothing before it is fine
  local plan2, stats2 = Core.plan(ITEM, { onset(10.515), onset(10.975) }, grid_for(1), CONFIG)
  eq(stats2.anchors, 2, "anchors without the ghost")
  check_geometry(plan2, ITEM)
end)

test("plan: a consistently late player is still on the grid", function()
  -- eighth grid at 120 BPM (limit 50 ms): every stroke 45-75 ms late
  local onsets = {}
  for i = 0, 7 do onsets[#onsets + 1] = onset(10 + i * 0.25 + 0.045 + (i % 3) * 0.015) end
  local plan, stats = Core.plan(ITEM, onsets, grid_for(0.5), CONFIG)
  near(stats.offset, -0.06, 1e-9, "median offset")
  eq(stats.anchors, 8, "all strokes anchored")
  eq(stats.off_grid, 0, "none off grid")
  near(stats.max_shift, 0.075, 1e-9, "largest move")
  check_geometry(plan, ITEM)
  -- without consensus (strokes spread over the whole division) the plain limit applies
  local spread = { onset(10.0), onset(10.25 + 0.1), onset(10.5 - 0.12), onset(10.75 - 0.09), onset(11.0 + 0.04) }
  local _, s2 = Core.plan(ITEM, spread, grid_for(0.5), CONFIG)
  eq(s2.offset, 0, "no consensus")
  eq(s2.anchors, 2, "only the strokes within the limit")
end)

test("consensus offset", function()
  eq(Core.consensus_offset({ -0.05, -0.04 }, { 0.05, 0.05 }, 0.6), 0, "too few")
  near(Core.consensus_offset({ -0.05, -0.04, -0.06, 0.2 }, { 0.05, 0.05, 0.05, 0.05 }, 0.6), -0.045, 1e-12, "even count: mean of the middle two")
  eq(Core.consensus_offset({ -0.05, 0.2, 0.1, -0.2, 0.0 }, { 0.05, 0.05, 0.05, 0.05, 0.05 }, 0.6), 0, "no agreement")
end)

test("plan: two trusted strokes on one grid line keep the closest", function()
  local onsets = { onset(10.99), onset(11.02), onset(11.5) }
  local plan, stats = Core.plan(ITEM, onsets, grid_for(1), CONFIG)
  eq(stats.duplicate, 1, "duplicate")
  eq(stats.anchors, 2, "anchors")
  near(plan.slices[2].anchor.t, 10.99, 1e-9, "closest kept")
  -- order of arrival does not matter
  local _, stats2 = Core.plan(ITEM, { onset(10.98), onset(10.995), onset(11.5) }, grid_for(1), CONFIG)
  eq(stats2.duplicate, 1, "duplicate, later one closer")
end)

test("plan: a stroke at the very start moves the head instead of cutting", function()
  local item = { position = 10, length = 3, startoffs = 0.2, rate = 1 }
  local onsets = { onset(10.008), onset(10.51) }
  local plan, stats = Core.plan(item, onsets, grid_for(1), CONFIG)
  eq(stats.anchors, 2, "anchors")
  eq(#plan.slices, 2, "head + 1")
  near(plan.slices[1].delta, -0.008, 1e-9, "head delta")
  near(plan.slices[1].position, 9.992, 1e-9, "head moved")
  near(plan.slices[1].source_start, 10, 1e-9, "head content unchanged")
  near(plan.slices[1].snap_offset, 0.008, 1e-9, "head snap offset on the attack")
  check_geometry(plan, item)
end)

test("plan: never reveal audio before the source start", function()
  local item = { position = 10, length = 3, startoffs = 0.0, rate = 1 }
  -- stroke 30 ms late right after the item start: it moves earlier (overlap case), head is 27 ms
  local plan = Core.plan(item, { onset(10.03), onset(10.54) }, grid_for(1), CONFIG)
  check_geometry(plan, item)
  -- stroke 40 ms into the item, 20 ms early: filling its gap would need 25 ms before its cut,
  -- more than the 37 ms head... fine; but with a 20 ms head the reveal is clamped to the source
  local short = { position = 10.46, length = 3, startoffs = 0.0, rate = 1 }
  local plan2 = Core.plan(short, { onset(10.48), onset(11.5) }, grid_for(1), CONFIG)
  eq(plan2.slices[2].source_start >= 10.46 - 1e-9, true, "slice within source")
  eq(plan2.slices[1].length >= CONFIG.MIN_SLICE, true, "head kept")
  check_geometry(plan2, short)
end)

test("plan: slices too close to the previous cut are skipped", function()
  local onsets = { onset(10.5), onset(10.512) } -- second is 12 ms after the first, same grid line though
  local _, stats = Core.plan(ITEM, onsets, grid_for(1), CONFIG)
  eq(stats.duplicate, 1, "same grid line is caught first")
  -- sixteenth grid at 240 BPM: lines every 62.5 ms. Shift of +12 then -12: slice would be 62.5-24 = 38 ms, fine
  local g = grid_for(0.25, 240)
  local _, s2 = Core.plan(ITEM, { onset(10.5 - 0.012), onset(10.5625 + 0.012) }, g, CONFIG)
  eq(s2.anchors, 2, "two anchors")
  -- MIN_SLICE guard with a tiny division: a 12 ms grid, strokes pulled towards each other
  local tiny = function(t) return math.floor(t / 0.012 + 0.5) * 0.012, 0.012 end
  local _, s3 = Core.plan(ITEM, { onset(10.5 - 0.002), onset(10.512 + 0.002) }, tiny, CONFIG)
  eq(s3.anchors, 1, "second anchor skipped")
  eq(s3.too_close, 1, "too close")
end)

test("plan: a stroke in the last milliseconds of the item is left alone", function()
  local item = { position = 10, length = 1.508, startoffs = 0, rate = 1 }
  local plan, stats = Core.plan(item, { onset(10.5), onset(11.503) }, grid_for(1), CONFIG)
  eq(stats.anchors, 1, "anchors")
  eq(stats.too_close, 1, "end stroke skipped")
  eq(#plan.slices, 2, "head + 1")
  check_geometry(plan, item)
end)

test("summary text and division names", function()
  eq(Core.division_name(1), "quarter notes", "quarter")
  eq(Core.division_name(0.5), "eighth notes", "eighth")
  eq(Core.division_name(0.25), "sixteenth notes", "sixteenth")
  eq(Core.division_name(1 / 3), "0.333333 quarter notes", "triplet")
  local totals = { items = 2, detected = 10, anchors = 6, off_grid = 2, unsure = 1, crowded = 0,
                   too_close = 0, duplicate = 1, max_shift = 0.0234, offset = -0.031, skipped = { "play rate is not 1.0" } }
  eq(Core.format_summary(totals, 0.5),
    "RRSlip (eighth notes): 2 items, 10 pick strokes detected, 6 moved to the grid (max 23 ms).\n"
    .. "Strokes were typically 31 ms late.\n"
    .. "Untouched: 2 off the grid (left as played), 1 with an unclear attack, 1 sharing a grid line with a closer stroke.\n"
    .. "Skipped item: play rate is not 1.0.\n", "summary")
  totals.offset = 0
  eq(Core.format_summary(totals, 1):match("typically"), nil, "no offset line when there is none")
end)

---------------------------------------------------------------------------
-- Integration against a fake `reaper` API
---------------------------------------------------------------------------
local function fake_item(opts)
  return {
    pos = opts.pos, len = opts.len, fadein = 0.01, fadeout = 0.01, snapoffs = 0,
    take = { startoffs = opts.startoffs or 0, rate = opts.rate or 1, is_midi = opts.is_midi,
             src = { channels = opts.channels or 1, len = opts.source_len or 60 },
             signal = opts.signal },
  }
end

local function fake_reaper(opts)
  local log = { splits = {}, console = {}, boxes = {}, undo = {}, items = {} }
  for _, it in ipairs(opts.selected or {}) do log.items[#log.items + 1] = it end
  local r = {}
  function r.CountSelectedMediaItems(_) return #(opts.selected or {}) end
  function r.GetSelectedMediaItem(_, i) return opts.selected[i + 1] end
  function r.GetActiveTake(item) return item.take end
  function r.TakeIsMIDI(take) return take.is_midi == true end
  function r.GetMediaItemInfo_Value(item, key)
    local map = { D_POSITION = "pos", D_LENGTH = "len", D_FADEINLEN = "fadein", D_FADEOUTLEN = "fadeout", D_SNAPOFFSET = "snapoffs" }
    return item[map[key]]
  end
  function r.SetMediaItemInfo_Value(item, key, value)
    local map = { D_POSITION = "pos", D_LENGTH = "len", D_FADEINLEN = "fadein", D_FADEOUTLEN = "fadeout", D_SNAPOFFSET = "snapoffs" }
    item[map[key]] = value
  end
  function r.GetMediaItemTakeInfo_Value(take, key)
    return ({ D_STARTOFFS = take.startoffs, D_PLAYRATE = take.rate })[key]
  end
  function r.SetMediaItemTakeInfo_Value(take, key, value)
    if key == "D_STARTOFFS" then take.startoffs = value elseif key == "D_PLAYRATE" then take.rate = value end
  end
  function r.GetMediaItemTake_Source(take) return take.src end
  function r.GetMediaSourceNumChannels(src) return src.channels end
  function r.SplitMediaItem(item, position)
    log.splits[#log.splits + 1] = position
    local right = {
      pos = position, len = item.pos + item.len - position, fadein = 0, fadeout = item.fadeout, snapoffs = 0,
      take = { startoffs = item.take.startoffs + (position - item.pos) * item.take.rate, rate = item.take.rate,
               src = item.take.src, signal = item.take.signal },
    }
    item.len = position - item.pos
    item.fadeout = 0
    log.items[#log.items + 1] = right
    return right
  end
  function r.new_array(size)
    local arr = {}
    for i = 1, size do arr[i] = 0 end
    arr.clear = function() for i = 1, size do arr[i] = 0 end end
    arr.table = function(offset, count)
      offset, count = offset or 1, count or size
      local t = {}
      for i = 1, count do t[i] = arr[offset + i - 1] end
      return t
    end
    return arr
  end
  function r.CreateTakeAudioAccessor(take) return { take = take } end
  function r.DestroyAudioAccessor(_) end
  function r.GetAudioAccessorSamples(acc, sr, ch, start, frames, buf)
    local take = acc.take
    for i = 0, frames - 1 do
      local v = take.signal(take.startoffs + start + i / sr) -- signal is in source time
      for c = 1, ch do buf[i * ch + c] = v end
    end
    return 1
  end
  function r.GetSetProjectGrid(_, _) return 1, opts.grid or 0.25, 0, 0 end -- whole-note fraction
  function r.TimeMap2_timeToQN(_, t) return t * 2 end          -- 120 BPM
  function r.TimeMap2_QNToTime(_, qn) return qn / 2 end
  function r.TimeMap_QNToMeasures(_, qn)
    local m = math.floor(qn / 4)
    return m + 1, m * 4, m * 4 + 4
  end
  function r.Undo_BeginBlock() log.undo[#log.undo + 1] = "begin" end
  function r.Undo_EndBlock(desc, flags) log.undo[#log.undo + 1] = "end:" .. desc .. ":" .. flags end
  function r.PreventUIRefresh(_) end
  function r.UpdateArrange() end
  function r.ShowConsoleMsg(msg) log.console[#log.console + 1] = msg end
  function r.ShowMessageBox(msg, title, kind) log.boxes[#log.boxes + 1] = { msg = msg, title = title, kind = kind } end
  return r, log
end

local function run_script_with(opts, division_global)
  local r, log = fake_reaper(opts)
  _G.reaper = r
  _G.RRSLIP_DIVISION_QN = division_global
  local ok, err = pcall(dofile, SCRIPT)
  _G.reaper = nil
  _G.RRSLIP_DIVISION_QN = nil
  if not ok then error(err) end
  return log
end

-- item at project 10.0 s (QN 20, a downbeat at 120 BPM), source offset 0.2 s.
-- Strokes in project time: 10.512 (late), 10.992 (early), 11.5 (exact), 12.03 (late),
-- 12.375 (a sixteenth: off any quarter/eighth grid), 12.75 (an eighth: off the quarter grid).
local STROKES = { 10.512, 10.992, 11.5, 12.03, 12.375, 12.75 }

local function di_item()
  local plucks = {}
  for _, t in ipairs(STROKES) do plucks[#plucks + 1] = { t = t - 10 + 0.2, amp = 0.5, decay = 0.25, blip = 0.15 } end
  return fake_item({ pos = 10, len = 3.4, startoffs = 0.2, signal = make_signal(plucks) })
end

local function attack_time(piece, stroke_source_time)
  -- project time at which the given source time plays in this piece
  return piece.pos + (stroke_source_time - piece.take.startoffs)
end

test("integration: quarter-note launcher slices and aligns the strokes", function()
  local item = di_item()
  local log = run_script_with({ selected = { item } }, 1)
  eq(#log.boxes, 0, "no dialog")
  eq(#log.splits, 4, "four cuts (the off-grid strokes are not cut)")
  eq(#log.items, 5, "five pieces")
  local tol = 0.0011
  -- each anchored piece plays its stroke on the grid
  local expected_grid = { 10.5, 11.0, 11.5, 12.0 }
  for j = 1, 4 do
    local piece = log.items[j + 1]
    local stroke_src = STROKES[j] - 10 + 0.2
    near(attack_time(piece, stroke_src), expected_grid[j], tol, "piece " .. (j + 1) .. " stroke on grid")
    near(piece.snapoffs, expected_grid[j] - piece.pos, tol, "piece " .. (j + 1) .. " snap offset")
    near(piece.fadein, XF, 1e-9, "piece " .. (j + 1) .. " fade in")
  end
  -- the off-grid strokes travelled with the last piece (delta -30 ms)
  local last = log.items[5]
  near(attack_time(last, 12.375 - 10 + 0.2), 12.375 - 0.03, tol, "sixteenth moved with its slice")
  near(attack_time(last, 12.75 - 10 + 0.2), 12.75 - 0.03, tol, "eighth moved with its slice")
  -- crossfades meet
  for j = 1, 4 do
    near(log.items[j + 1].pos, log.items[j].pos + log.items[j].len - XF, 1e-9, "crossfade " .. j)
    near(log.items[j].fadeout, XF, 1e-9, "fade out " .. j)
  end
  near(log.items[1].fadein, 0.01, 1e-9, "head keeps its fade in")
  near(last.fadeout, 0.01, 1e-9, "last keeps its fade out")
  eq(log.undo[1], "begin", "undo begin")
  eq(log.undo[2], "end:RRSlip: pick strokes to quarter notes:-1", "undo end")
  eq(log.console[1]:match("^RRSlip %(quarter notes%): 1 item, 6 pick strokes detected, 4 moved to the grid %(max 30 ms%)%."), 
     "RRSlip (quarter notes): 1 item, 6 pick strokes detected, 4 moved to the grid (max 30 ms).", "summary")
  eq(log.console[1]:match("2 off the grid") ~= nil, true, "summary lists off-grid strokes")
end)

test("integration: without a launcher the project grid (eighth notes) is used", function()
  local item = di_item()
  local log = run_script_with({ selected = { item }, grid = 0.125 })
  eq(#log.splits, 5, "the eighth-note stroke is now cut too")
  local piece = log.items[6]
  near(attack_time(piece, 12.75 - 10 + 0.2), 12.75, 0.0011, "eighth on its line")
  eq(log.undo[2], "end:RRSlip: pick strokes to eighth notes:-1", "undo text")
end)

test("integration: nothing selected shows a message box", function()
  local log = run_script_with({ selected = {} }, 1)
  eq(#log.boxes, 1, "message box")
  eq(log.boxes[1].title, "RRSlip", "title")
  eq(#log.undo, 0, "no undo block")
end)

test("integration: MIDI items and stretched items are skipped and reported", function()
  local midi = fake_item({ pos = 10, len = 1, is_midi = true, signal = function() return 0 end })
  local stretched = fake_item({ pos = 20, len = 1, rate = 1.1, signal = function() return 0 end })
  local log = run_script_with({ selected = { midi, stretched, di_item() } }, 1)
  eq(#log.splits, 4, "only the DI item is cut")
  eq(log.console[1]:match("Skipped item: not an audio item%.") ~= nil, true, "midi reported")
  eq(log.console[1]:match("Skipped item: play rate is not 1%.0%.") ~= nil, true, "rate reported")
end)

test("integration: stereo source is analysed", function()
  local item = di_item()
  item.take.src.channels = 2
  local log = run_script_with({ selected = { item } }, 1)
  eq(#log.splits, 4, "four cuts")
end)

print(string.format("%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
