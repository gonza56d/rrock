--[[
  RRSlip - one-click slip editing for guitar DI tracks.
  Part of RRock: https://github.com/gonza56d/rrock

  USAGE
    1. Select the DI audio item(s) in the arrange view.
    2. Run one of the actions:
         RRSlip_quarter.lua    pick strokes go to the nearest quarter note
         RRSlip_eighth.lua     pick strokes go to the nearest eighth note
         RRSlip_sixteenth.lua  pick strokes go to the nearest sixteenth note
         RRSlip.lua            pick strokes go to the project grid (whatever it is set to)
    3. Undo (Ctrl/Cmd+Z) restores the original items.

  INSTALL
    REAPER > Actions > Show action list... > New action > Load ReaScript... and pick the
    launcher(s) you want. Keep all the files of this folder together.

  HOW IT WORKS (see feature_PRDs/RR_SLIP.md)
    - Pick strokes are detected from the audio: the pick slant is the most
      prominent peak of each note, a spike that towers over the level of the
      milliseconds before it.
    - The typical offset of the strokes from the grid is measured first, so a
      player who is consistently a little late is still recognised as "on the
      grid" and pulled onto it.
    - A stroke close to a grid line (at most MAX_SHIFT_FRACTION of the division and
      MAX_SHIFT_SECONDS away) becomes an anchor: the item is cut just before the
      attack and the slice is moved so the attack sits exactly on the grid line.
      Strokes further from the grid (a different subdivision, an intended push)
      are left as played and move along with the slice they live in.
    - Overlaps between slices are crossfaded; gaps are filled by revealing the
      sustain just before the cut, so no attack is ever doubled.
    - Strokes whose attack cannot be located with confidence, strokes too close
      to another stroke, and the second of two strokes on the same grid line are
      left untouched.
]]

---------------------------------------------------------------------------
-- CONFIG - edit here
---------------------------------------------------------------------------
local CONFIG = {
  -- Grid division in quarter notes: 1 = quarter, 0.5 = eighth, 0.25 = sixteenth.
  -- nil follows the project grid. The RRSlip_*.lua launchers force a value.
  DIVISION_QN = nil,

  MAX_SHIFT_FRACTION = 0.2,   -- strokes farther than this fraction of the division from a grid line are left as played
  MAX_SHIFT_SECONDS  = 0.060, -- and a stroke is never moved more than this
  PRE_ATTACK         = 0.003, -- cut this many seconds before the pick attack
  CROSSFADE          = 0.005, -- crossfade between slices
  MIN_SLICE          = 0.020, -- never produce a slice shorter than this

  CROWD_MIN_FRACTION = 0.25,  -- filling a gap may not reveal another stroke louder than this fraction of the anchor
  CONSENSUS          = 0.6,   -- share of trusted strokes that must agree on a typical offset for it to be used

  DETECT = {
    HOP               = 0.001, -- envelope resolution (seconds)
    MIN_GAP           = 0.025, -- a stroke is the loudest point within this distance
    LOOKBACK          = 0.025, -- level before the stroke is averaged over this long...
    LOOKBACK_GUARD    = 0.005, -- ...ending this long before the peak
    PRE_FROM          = 0.006, -- the level between this long...
    PRE_TO            = 0.003, -- ...and this long before the peak must also be well below it (a spike, not a swell)
    FIRST_PEAK_WINDOW = 0.010, -- an earlier peak within this long...
    FIRST_PEAK_FRACTION = 0.5, -- ...and at least this fraction of the loudest is the real attack
    DETECT_RATIO      = 2.5,   -- peak / previous level to count as a stroke (8 dB)
    ANCHOR_RATIO      = 3.0,   -- peak / previous level to trust its position (9.5 dB)
    FLOOR_DB          = -60,   -- ignore anything below this (dBFS)...
    FLOOR_DB_REL      = -48,   -- ...or this far below the item's loudest peak
    ANCHOR_MIN_DB_REL = -30,   -- strokes quieter than this (relative to the item peak) are not trusted
    BLIP_WINDOW       = 0.045, -- a stroke followed within this long...
    BLIP_RATIO        = 2.0,   -- ...by one at least this much louder is the pick touching the string, not a stroke
  },

  ANALYSIS_SAMPLERATE = 48000, -- audio is read at this rate whatever the source
  SHOW_SUMMARY = true,         -- print a summary to the ReaScript console
}

---------------------------------------------------------------------------
-- CORE - pure logic, no reaper.* calls (unit tested in tests/run_tests.lua)
---------------------------------------------------------------------------
local Core = {}

local function db_to_amp(db) return 10 ^ (db / 20) end
local function round(x) return math.floor(x + 0.5) end

-- Peak-per-hop envelope follower. Feed interleaved sample tables in any chunk size.
Core.Envelope = {}
Core.Envelope.__index = Core.Envelope

function Core.Envelope.new(samplerate, channels, hop_seconds)
  return setmetatable({
    hop = math.max(1, round(samplerate * hop_seconds)),
    channels = channels,
    env = {}, at = {}, peak = 0, peak_at = 0, count = 0,
  }, Core.Envelope)
end

-- `env` gets the peak of each hop, `at` the frame inside the hop where it happened.
function Core.Envelope:feed(samples, frames)
  local ch, hop, env, at = self.channels, self.hop, self.env, self.at
  local peak, peak_at, count = self.peak, self.peak_at, self.count
  if ch == 1 then
    for i = 1, frames do
      local v = samples[i]
      if v < 0 then v = -v end
      if v > peak then peak, peak_at = v, count end
      count = count + 1
      if count == hop then
        env[#env + 1], at[#env + 1] = peak, peak_at
        peak, peak_at, count = 0, 0, 0
      end
    end
  else
    local idx = 1
    for _ = 1, frames do
      for c = 0, ch - 1 do
        local v = samples[idx + c]
        if v < 0 then v = -v end
        if v > peak then peak, peak_at = v, count end
      end
      idx = idx + ch
      count = count + 1
      if count == hop then
        env[#env + 1], at[#env + 1] = peak, peak_at
        peak, peak_at, count = 0, 0, 0
      end
    end
  end
  self.peak, self.peak_at, self.count = peak, peak_at, count
end

function Core.Envelope:finish()
  if self.count > 0 then
    self.env[#self.env + 1], self.at[#self.env + 1] = self.peak, self.peak_at
    self.peak, self.peak_at, self.count = 0, 0, 0
  end
  return self.env, self.at
end

-- Finds pick strokes in a peak envelope: each stroke is the most prominent peak of its
-- note, the loudest point within MIN_GAP that towers over the level before it.
--   env, at    : from Envelope:finish()
--   hop        : envelope resolution in seconds; samplerate: of the analysed audio
-- Returns onsets sorted by time: { t = seconds from the envelope start (sample accurate),
-- peak, ratio, step, confident } and the item's peak level.
function Core.detect_onsets(env, at, hop, samplerate, det)
  local n = #env
  if n == 0 then return {}, 0 end
  local W = math.max(1, round(det.MIN_GAP / hop))
  local L = math.max(1, round(det.LOOKBACK / hop))
  local G = round(det.LOOKBACK_GUARD / hop)
  local P1, P2 = round(det.PRE_FROM / hop), round(det.PRE_TO / hop)
  local F = round(det.FIRST_PEAK_WINDOW / hop)

  local item_peak = 0
  for k = 1, n do if env[k] > item_peak then item_peak = env[k] end end
  local floor_amp = math.max(db_to_amp(det.FLOOR_DB), item_peak * db_to_amp(det.FLOOR_DB_REL))
  local anchor_min = item_peak * db_to_amp(det.ANCHOR_MIN_DB_REL)
  local prefix = { [0] = 0 }
  for k = 1, n do prefix[k] = prefix[k - 1] + env[k] end

  local onsets = {}
  local k = 1
  while k <= n do
    local v = env[k]
    if v >= floor_amp * det.DETECT_RATIO then
      local is_max = true
      for j = math.max(1, k - W), math.min(n, k + W) do
        if (j < k and env[j] >= v) or (j > k and env[j] > v) then is_max = false; break end
      end
      if is_max then
        -- a note that keeps building after the pick: the first peak nearly as loud is the attack
        local top = k
        for j = math.max(1, k - F), k - 1 do
          if env[j] >= det.FIRST_PEAK_FRACTION * v then top = j; break end
        end
        local hi = math.max(0, top - 1 - G)
        local lo = math.max(0, hi - L)
        local base = hi > lo and (prefix[hi] - prefix[lo]) / (hi - lo) or 0
        if base < floor_amp then base = floor_amp end
        local pre = floor_amp
        for j = math.max(1, top - P1), math.max(1, top - P2) do
          if env[j] > pre then pre = env[j] end
        end
        local ratio, step = v / base, v / pre
        if ratio >= det.DETECT_RATIO and step >= det.DETECT_RATIO then
          onsets[#onsets + 1] = {
            t = (top - 1) * hop + (at and at[top] or 0) / samplerate,
            peak = v, ratio = ratio, step = step,
            confident = ratio >= det.ANCHOR_RATIO and step >= det.ANCHOR_RATIO and v >= anchor_min,
          }
          k = k + W
        end
      end
    end
    k = k + 1
  end
  -- the pick touching the string shortly before the slant shows up as a small stroke: drop it
  local strokes = {}
  for i, o in ipairs(onsets) do
    local nxt = onsets[i + 1]
    if not (nxt and nxt.t - o.t <= det.BLIP_WINDOW and nxt.peak >= det.BLIP_RATIO * o.peak) then
      strokes[#strokes + 1] = o
    end
  end
  return strokes, item_peak
end

-- Typical offset of trusted strokes from their nearest grid line (median), used only when
-- enough of them agree. Returns the offset, or 0 when there is no consensus.
function Core.consensus_offset(deltas, limits, share)
  if #deltas < 3 then return 0 end
  local sorted = {}
  for i, d in ipairs(deltas) do sorted[i] = d end
  table.sort(sorted)
  local mid = #sorted // 2
  local median = (#sorted % 2 == 1) and sorted[mid + 1] or (sorted[mid] + sorted[mid + 1]) / 2
  local agree = 0
  for i, d in ipairs(deltas) do
    if math.abs(d - median) <= limits[i] then agree = agree + 1 end
  end
  return (agree >= share * #deltas) and median or 0
end

-- Decides which strokes become anchors and how the item is sliced.
--   item   : { position, length, startoffs, rate } (project seconds, source seconds, play rate)
--   onsets : from detect_onsets, with t converted to project time, sorted
--   grid   : function(t) -> nearest grid time, division length in seconds at t
-- Returns plan { slices = {...}, stats = {...} } or nil, stats when nothing moves.
-- Each slice: { cut, delta, position, length, source_start, fade_in, fade_out, snap_offset }
-- where source_start is the original-timeline time that now plays at `position`.
function Core.plan(item, onsets, grid, cfg)
  local pre, xf, min_slice = cfg.PRE_ATTACK, cfg.CROSSFADE, cfg.MIN_SLICE
  local stats = { detected = #onsets, anchors = 0, off_grid = 0, unsure = 0,
                  crowded = 0, too_close = 0, duplicate = 0, max_shift = 0, offset = 0 }

  -- 1. the typical offset of the trusted strokes from the grid (a consistently late player)
  local trusted, deltas, limits = {}, {}, {}
  for i, o in ipairs(onsets) do
    if o.confident then
      local grid_t, division = grid(o.t)
      trusted[#trusted + 1] = { index = i, t = o.t, grid = grid_t, delta = grid_t - o.t, peak = o.peak }
      deltas[#deltas + 1] = grid_t - o.t
      limits[#limits + 1] = math.min(division * cfg.MAX_SHIFT_FRACTION, cfg.MAX_SHIFT_SECONDS)
    else
      stats.unsure = stats.unsure + 1
    end
  end
  local offset = Core.consensus_offset(deltas, limits, cfg.CONSENSUS)
  stats.offset = offset

  -- 2. candidates: trusted strokes near a grid line (allowing for the offset), one per grid line
  local candidates, by_grid = {}, {}
  for n, c in ipairs(trusted) do
    do
      local grid_t, delta = c.grid, c.delta
      if math.abs(delta - offset) > limits[n] then
        stats.off_grid = stats.off_grid + 1
      else
        local key = string.format("%.6f", grid_t)
        local other = by_grid[key]
        if other and math.abs(other.delta) <= math.abs(delta) then
          stats.duplicate = stats.duplicate + 1
        else
          if other then other.dropped = true; stats.duplicate = stats.duplicate + 1 end
          by_grid[key] = c
          candidates[#candidates + 1] = c
        end
      end
    end
  end

  -- 3. accept anchors in order, keeping slices long enough and never revealing another stroke
  local head = { cut = item.position, delta = 0, head = true }
  local slices = { head }
  local current = 0
  local source_start_min = item.position - item.startoffs / item.rate
  for _, c in ipairs(candidates) do
    if not c.dropped then
      local cut = c.t - pre
      local gap = c.delta - current
      local reveal = (gap > 0 and gap or 0) + xf
      local crowded = false
      for i = c.index - 1, 1, -1 do
        if onsets[i].t < cut - reveal then break end
        if (onsets[i].peak or 1) >= cfg.CROWD_MIN_FRACTION * (c.peak or 1) then crowded = true end
      end
      local prev = slices[#slices]
      local prev_start = prev.head and (item.position + prev.delta) or prev.start
      local prev_end = cut + math.min(current, c.delta)
      local room_to_end = (item.position + item.length + c.delta) - (prev_end - xf)
      if crowded then
        stats.crowded = stats.crowded + 1
      elseif room_to_end < min_slice then
        stats.too_close = stats.too_close + 1
      elseif prev_end - prev_start < min_slice then
        if #slices == 1 and not head.anchor then
          -- the stroke is at the very start of the item: move the head instead of cutting
          head.delta, head.anchor = c.delta, c
          current = c.delta
          stats.anchors = stats.anchors + 1
          if math.abs(c.delta) > stats.max_shift then stats.max_shift = math.abs(c.delta) end
        else
          stats.too_close = stats.too_close + 1
        end
      else
        local start = prev_end - xf
        if start - c.delta < source_start_min then start = source_start_min + c.delta end
        slices[#slices + 1] = { cut = cut, delta = c.delta, start = start, anchor = c }
        current = c.delta
        stats.anchors = stats.anchors + 1
        if math.abs(c.delta) > stats.max_shift then stats.max_shift = math.abs(c.delta) end
      end
    end
  end
  if stats.anchors == 0 then return nil, stats end

  -- 4. geometry
  local item_end = item.position + item.length
  for j, s in ipairs(slices) do
    local nxt = slices[j + 1]
    s.position = s.head and (item.position + s.delta) or s.start
    local finish = nxt and (nxt.cut + math.min(s.delta, nxt.delta)) or (item_end + s.delta)
    s.length = finish - s.position
    s.source_start = s.position - s.delta
    s.fade_in = (not s.head) and xf or nil
    s.fade_out = nxt and xf or nil
    s.snap_offset = s.anchor and (s.anchor.t + s.delta - s.position) or nil
    s.start = nil
  end
  return { slices = slices, stats = stats }, stats
end

function Core.division_name(division_qn)
  local names = { [1] = "quarter notes", [0.5] = "eighth notes", [0.25] = "sixteenth notes" }
  return names[division_qn] or string.format("%g quarter notes", division_qn)
end

function Core.format_summary(totals, division_qn)
  local lines = {}
  lines[#lines + 1] = string.format(
    "RRSlip (%s): %d item%s, %d pick stroke%s detected, %d moved to the grid (max %.0f ms).",
    Core.division_name(division_qn), totals.items, totals.items == 1 and "" or "s",
    totals.detected, totals.detected == 1 and "" or "s", totals.anchors, totals.max_shift * 1000)
  if math.abs(totals.offset) >= 0.0005 then
    lines[#lines + 1] = string.format("Strokes were typically %.0f ms %s.", math.abs(totals.offset) * 1000,
      totals.offset < 0 and "late" or "early")
  end
  local left = {}
  if totals.off_grid > 0 then left[#left + 1] = totals.off_grid .. " off the grid (left as played)" end
  if totals.unsure > 0 then left[#left + 1] = totals.unsure .. " with an unclear attack" end
  if totals.crowded > 0 then left[#left + 1] = totals.crowded .. " too close to another stroke" end
  if totals.too_close > 0 then left[#left + 1] = totals.too_close .. " too close to a cut or the item end" end
  if totals.duplicate > 0 then left[#left + 1] = totals.duplicate .. " sharing a grid line with a closer stroke" end
  if #left > 0 then lines[#lines + 1] = "Untouched: " .. table.concat(left, ", ") .. "." end
  for _, skipped in ipairs(totals.skipped) do lines[#lines + 1] = "Skipped item: " .. skipped .. "." end
  return table.concat(lines, "\n") .. "\n"
end

---------------------------------------------------------------------------
-- REAPER glue
---------------------------------------------------------------------------
local function collect_items()
  local items = {}
  for i = 0, reaper.CountSelectedMediaItems(0) - 1 do
    items[#items + 1] = reaper.GetSelectedMediaItem(0, i)
  end
  return items
end

local function resolve_division()
  local forced = rawget(_G, "RRSLIP_DIVISION_QN")
  if forced then return forced end
  if CONFIG.DIVISION_QN then return CONFIG.DIVISION_QN end
  local _, division = reaper.GetSetProjectGrid(0, false)
  if not division or division <= 0 then return 1 end
  return division * 4
end

local function make_grid(division_qn)
  return function(t)
    local qn = reaper.TimeMap2_timeToQN(0, t)
    local _, measure_start = reaper.TimeMap_QNToMeasures(0, qn)
    local steps = math.floor((qn - measure_start) / division_qn + 0.5)
    local grid_qn = measure_start + steps * division_qn
    local grid_t = reaper.TimeMap2_QNToTime(0, grid_qn)
    local division = reaper.TimeMap2_QNToTime(0, grid_qn + division_qn) - grid_t
    return grid_t, division
  end
end

-- Reads the take's audio through an audio accessor and returns its peak envelope.
local function read_envelope(take, length)
  local sr = CONFIG.ANALYSIS_SAMPLERATE
  local source = reaper.GetMediaItemTake_Source(take)
  local channels = source and reaper.GetMediaSourceNumChannels(source) or 1
  if not channels or channels < 1 then channels = 1 end
  local follower = Core.Envelope.new(sr, channels, CONFIG.DETECT.HOP)
  local chunk = sr // 2
  local buffer = reaper.new_array(chunk * channels)
  local accessor = reaper.CreateTakeAudioAccessor(take)
  local total = math.floor(length * sr + 0.5)
  local done = 0
  while done < total do
    local frames = math.min(chunk, total - done)
    buffer.clear()
    reaper.GetAudioAccessorSamples(accessor, sr, channels, done / sr, frames, buffer)
    follower:feed(buffer.table(), frames)
    done = done + frames
  end
  reaper.DestroyAudioAccessor(accessor)
  return follower:finish()
end

local function apply_plan(item, take, info, plan)
  local pieces = { item }
  for j = 2, #plan.slices do
    local right = reaper.SplitMediaItem(pieces[#pieces], plan.slices[j].cut)
    if not right then return false end
    pieces[#pieces + 1] = right
  end
  for j, s in ipairs(plan.slices) do
    local piece = pieces[j]
    local piece_take = reaper.GetActiveTake(piece)
    reaper.SetMediaItemInfo_Value(piece, "D_POSITION", s.position)
    reaper.SetMediaItemInfo_Value(piece, "D_LENGTH", s.length)
    reaper.SetMediaItemTakeInfo_Value(piece_take, "D_STARTOFFS",
      info.startoffs + (s.source_start - info.position) * info.rate)
    if s.fade_in then reaper.SetMediaItemInfo_Value(piece, "D_FADEINLEN", s.fade_in) end
    if s.fade_out then reaper.SetMediaItemInfo_Value(piece, "D_FADEOUTLEN", s.fade_out) end
    if s.snap_offset then reaper.SetMediaItemInfo_Value(piece, "D_SNAPOFFSET", s.snap_offset) end
  end
  return true
end

-- Returns stats for the item, or nil and a reason when it was skipped.
local function process_item(item, grid)
  local take = reaper.GetActiveTake(item)
  if not take or reaper.TakeIsMIDI(take) then return nil, "not an audio item" end
  local info = {
    position = reaper.GetMediaItemInfo_Value(item, "D_POSITION"),
    length = reaper.GetMediaItemInfo_Value(item, "D_LENGTH"),
    startoffs = reaper.GetMediaItemTakeInfo_Value(take, "D_STARTOFFS"),
    rate = reaper.GetMediaItemTakeInfo_Value(take, "D_PLAYRATE"),
  }
  if math.abs(info.rate - 1) > 1e-9 then return nil, "play rate is not 1.0" end
  if info.length <= 0 then return nil, "empty item" end

  local env, at = read_envelope(take, info.length)
  local onsets = Core.detect_onsets(env, at, CONFIG.DETECT.HOP, CONFIG.ANALYSIS_SAMPLERATE, CONFIG.DETECT)
  for _, o in ipairs(onsets) do o.t = info.position + o.t end
  local plan, stats = Core.plan(info, onsets, grid, CONFIG)
  if plan and not apply_plan(item, take, info, plan) then
    return nil, "could not split the item"
  end
  return stats
end

local function main()
  local items = collect_items()
  if #items == 0 then
    reaper.ShowMessageBox("Select the guitar DI item(s) in the arrange view and run RRSlip again.",
      "RRSlip", 0)
    return
  end
  local division_qn = resolve_division()
  local grid = make_grid(division_qn)
  local totals = { items = 0, detected = 0, anchors = 0, off_grid = 0, unsure = 0, crowded = 0,
                   too_close = 0, duplicate = 0, max_shift = 0, offset = 0, offset_items = 0, skipped = {} }

  reaper.Undo_BeginBlock()
  reaper.PreventUIRefresh(1)
  for _, item in ipairs(items) do
    local stats, reason = process_item(item, grid)
    if stats then
      totals.items = totals.items + 1
      for _, key in ipairs({ "detected", "anchors", "off_grid", "unsure", "crowded", "too_close", "duplicate" }) do
        totals[key] = totals[key] + stats[key]
      end
      if stats.max_shift > totals.max_shift then totals.max_shift = stats.max_shift end
      if stats.offset ~= 0 then
        totals.offset_items = totals.offset_items + 1
        totals.offset = totals.offset + (stats.offset - totals.offset) / totals.offset_items
      end
    else
      totals.skipped[#totals.skipped + 1] = reason
    end
  end
  reaper.PreventUIRefresh(-1)
  reaper.UpdateArrange()
  reaper.Undo_EndBlock("RRSlip: pick strokes to " .. Core.division_name(division_qn), -1)

  if CONFIG.SHOW_SUMMARY then
    reaper.ShowConsoleMsg(Core.format_summary(totals, division_qn))
  end
end

if reaper then main() end

-- Returned for the tests, ignored by REAPER.
return { Core = Core, CONFIG = CONFIG }
