--[[
  RRVelocity - one-click realistic velocities for drum MIDI notes.
  Part of RRock: https://github.com/gonza56d/rrock

  USAGE
    1. Select the drum MIDI item(s) in the arrange view, or open one in the MIDI editor.
    2. Run this action. Every drum note gets its velocity set according to the rules below.
    3. Undo (Ctrl/Cmd+Z) restores the previous velocities.

  INSTALL
    REAPER > Actions > Show action list... > New action > Load ReaScript... > pick this file.

  RULES (see feature_PRDs/RR_VELOCITY.md)
    A note's "speed" is the distance to the next note of the same limb group:
      alone  : next note is at least a quarter note away      -> kick/snare/tom 127
      eighth : next note is an eighth (up to a quarter) away  -> 111
      fast   : eighth-note triplet or faster                  -> 100
    Crashes use the same rule minus 10 (117/101/90), rides minus 20 (107/91/80),
    ride bell minus 35 (92/76/65), hi-hats minus 25 (102/86/75).
    Accents (notes sitting exactly on a quarter-note beat of their measure):
      - kick/snare/tom: when three or more are played in a row (closer than a
        quarter note from each other), the on-beat notes of that run get 127.
      - hi-hat and ride: every on-beat note gets +6 over its speed-based velocity.
    Humanize: every note gets a random -3..+3 on top of its velocity (never above 127).
    In runs of three or more close notes (triplets, sixteenths...), the notes that are
    not exactly on a beat get a wider random -5..+5 instead.
]]

---------------------------------------------------------------------------
-- CONFIG - edit here to adapt the script to your drum map or taste
---------------------------------------------------------------------------
local CONFIG = {
  -- Drum pieces. `notes` are MIDI pitches: the General MIDI drum map plus the
  -- Toontrack (Superior Drummer 3) numbers that newer Songsterr exports use for
  -- some articulations: 17 and 18 for the open hi-hat, 88 for the ride bell.
  -- `group` joins pieces whose notes are spaced against each other (same limbs).
  -- `velocities` are {alone, eighth, fast}.
  PIECES = {
    { name = "kick",  notes = {35, 36},                 group = "shells", velocities = {127, 111, 100} },
    { name = "snare", notes = {37, 38, 40},             group = "shells", velocities = {127, 111, 100} },
    { name = "tom",   notes = {41, 43, 45, 47, 48, 50}, group = "shells", velocities = {127, 111, 100} },
    { name = "hihat", notes = {42, 44, 46, 17, 18},     group = "hihat",  velocities = {102, 86,  75}  },
    { name = "crash", notes = {49, 52, 55, 57},         group = "crash",  velocities = {117, 101, 90}  },
    { name = "ride",  notes = {51, 59},                 group = "ride",   velocities = {107, 91,  80}  },
    { name = "ridebell", notes = {53, 88},              group = "ride",   velocities = {92,  76,  65}  },
  },

  -- Accents for notes sitting exactly on a quarter-note beat, per group.
  --   min_run : the note must belong to a run of at least this many consecutive
  --             close notes (closer than a quarter note). 1 = every on-beat note.
  --   velocity: "alone" sets the piece's alone velocity (the maximum).
  --   bonus   : added to the speed-based velocity instead (capped at 127).
  ACCENTS = {
    shells = { min_run = 3, velocity = "alone" },
    hihat  = { min_run = 1, bonus = 6 },
    ride   = { min_run = 1, bonus = 6 },
  },

  -- Humanize. Every note gets a random whole number in -RANGE..+RANGE added to the
  -- velocity the rules above give it (the result is capped at 127).
  -- Inside runs of close notes (eighths or faster, at least MIN_RUN onsets in a row:
  -- a triplet, four sixteenths...), notes that are not exactly on a quarter-note beat
  -- use RUN_RANGE instead of RANGE (the two are not added together).
  -- Set both ranges to 0 to get the exact velocities.
  HUMANIZE = { RANGE = 3, RUN_RANGE = 5, MIN_RUN = 3 },

  -- Timing tolerance in quarter notes (1/32 = a 128th note). Notes closer than
  -- this are treated as simultaneous, and "on the beat" allows this much drift.
  TOLERANCE_QN = 1 / 32,

  -- When true, only selected notes are written (all notes are still analysed).
  ONLY_SELECTED_NOTES = false,

  -- Print a one-line summary to the ReaScript console after running.
  SHOW_SUMMARY = true,
}

---------------------------------------------------------------------------
-- CORE - pure logic, no reaper.* calls (unit tested in tests/run_tests.lua)
---------------------------------------------------------------------------
local Core = {}

Core.ALONE, Core.EIGHTH, Core.FAST = 1, 2, 3

-- pitch -> piece table
function Core.build_pitch_map(pieces)
  local map = {}
  for _, piece in ipairs(pieces) do
    for _, pitch in ipairs(piece.notes) do
      map[pitch] = piece
    end
  end
  return map
end

-- gap is the distance (in quarter notes) to the next onset of the same group
function Core.classify_gap(gap, tol)
  if gap >= 1.0 - tol then return Core.ALONE end
  if gap >= 0.5 - tol then return Core.EIGHTH end
  return Core.FAST
end

-- beat is the position inside the measure, in quarter notes
function Core.is_on_beat(beat, tol)
  local nearest = math.floor(beat + 0.5)
  return math.abs(beat - nearest) <= tol
end

-- Groups note indices by limb group and sorts them by position.
local function group_notes(notes, pitch_map, stats)
  local groups = {}
  for i, note in ipairs(notes) do
    local piece = pitch_map[note.pitch]
    if piece then
      groups[piece.group] = groups[piece.group] or {}
      table.insert(groups[piece.group], i)
    else
      stats.unmapped[note.pitch] = (stats.unmapped[note.pitch] or 0) + 1
      stats.unmapped_count = stats.unmapped_count + 1
    end
  end
  for _, indices in pairs(groups) do
    table.sort(indices, function(a, b)
      if notes[a].qn ~= notes[b].qn then return notes[a].qn < notes[b].qn end
      if notes[a].pitch ~= notes[b].pitch then return notes[a].pitch < notes[b].pitch end
      return a < b
    end)
  end
  return groups
end

-- Merges notes that start (almost) together into onsets, then measures each
-- onset's gap to the next one.
local function build_onsets(notes, indices, tol)
  local onsets = {}
  for _, i in ipairs(indices) do
    local last = onsets[#onsets]
    if last and notes[i].qn - last.qn <= tol then
      table.insert(last.indices, i)
    else
      onsets[#onsets + 1] = { qn = notes[i].qn, beat = notes[i].beat, indices = { i } }
    end
  end
  for k, onset in ipairs(onsets) do
    local nxt = onsets[k + 1]
    onset.gap = nxt and (nxt.qn - onset.qn) or math.huge
    onset.class = Core.classify_gap(onset.gap, tol)
  end
  return onsets
end

-- Tags every onset with `on_beat` and `run_length`. A run is a maximal sequence
-- of onsets each closer than a quarter note to the next; the onset that ends it
-- (whose gap is "alone") is included.
local function mark_runs(onsets, tol)
  local run_start = 1
  for k, onset in ipairs(onsets) do
    onset.on_beat = Core.is_on_beat(onset.beat, tol)
    if onset.class == Core.ALONE or k == #onsets then
      for j = run_start, k do onsets[j].run_length = k - run_start + 1 end
      run_start = k + 1
    end
  end
end

-- An accent rule applies to on-beat onsets of runs of at least `min_run`
-- onsets (min_run = 1 accents every on-beat onset).
local function is_accented(onset, accent)
  return accent ~= nil and onset.on_beat and onset.run_length >= accent.min_run
end

-- The wider RUN_RANGE applies to off-beat onsets that are eighths or faster,
-- inside runs of at least MIN_RUN onsets.
local function is_loose(onset, humanize)
  return not onset.on_beat and onset.class ~= Core.ALONE and onset.run_length >= humanize.MIN_RUN
end

-- Adds a random whole number in -range..range to velocity, kept within 1..127.
-- `random(m, n)` must behave like math.random(m, n).
function Core.humanize(velocity, range, random)
  return math.max(1, math.min(127, velocity + random(-range, range)))
end

-- Velocity of a note of `piece` with speed `class`; `accent` is the group's
-- accent rule when the note is accented, nil otherwise.
function Core.velocity_for(piece, class, accent)
  if accent and accent.velocity == "alone" then
    return piece.velocities[Core.ALONE]
  end
  local velocity = piece.velocities[class]
  if accent and accent.bonus then
    velocity = math.min(127, velocity + accent.bonus)
  end
  return velocity
end

-- notes: array of { pitch = MIDI pitch, qn = position in project quarter notes,
--                   beat = position inside its measure in quarter notes }
-- random: optional math.random-like function used by the humanize rule.
-- Returns velocities[i] (nil for unmapped pitches) and stats.
function Core.compute(notes, config, random)
  random = random or math.random
  local tol = config.TOLERANCE_QN
  local humanize = config.HUMANIZE
  local pitch_map = Core.build_pitch_map(config.PIECES)
  local stats = { per_piece = {}, unmapped = {}, unmapped_count = 0, mapped_count = 0, loose_count = 0 }
  local velocities = {}

  for group_name, indices in pairs(group_notes(notes, pitch_map, stats)) do
    local onsets = build_onsets(notes, indices, tol)
    mark_runs(onsets, tol)
    local accent = config.ACCENTS[group_name]
    for _, onset in ipairs(onsets) do
      local accented = is_accented(onset, accent) and accent or nil
      local loose = is_loose(onset, humanize)
      local range = loose and humanize.RUN_RANGE or humanize.RANGE
      for _, i in ipairs(onset.indices) do
        local piece = pitch_map[notes[i].pitch]
        local velocity = Core.velocity_for(piece, onset.class, accented)
        velocities[i] = Core.humanize(velocity, range, random)
        if loose then stats.loose_count = stats.loose_count + 1 end
        stats.per_piece[piece.name] = (stats.per_piece[piece.name] or 0) + 1
        stats.mapped_count = stats.mapped_count + 1
      end
    end
  end
  return velocities, stats
end

function Core.format_summary(totals, config)
  local parts = {}
  for _, piece in ipairs(config.PIECES) do
    parts[#parts + 1] = piece.name .. " " .. (totals.per_piece[piece.name] or 0)
  end
  local msg = string.format("RRVelocity: updated %d of %d drum notes in %d take%s (%s).",
    totals.changed, totals.mapped_count, totals.takes, totals.takes == 1 and "" or "s",
    table.concat(parts, ", "))
  if totals.unmapped_count > 0 then
    local pitches = {}
    for pitch in pairs(totals.unmapped) do pitches[#pitches + 1] = pitch end
    table.sort(pitches)
    for k, pitch in ipairs(pitches) do
      pitches[k] = string.format("%d (x%d)", pitch, totals.unmapped[pitch])
    end
    msg = msg .. string.format("\nLeft %d note%s with unmapped pitches untouched: %s.",
      totals.unmapped_count, totals.unmapped_count == 1 and "" or "s", table.concat(pitches, ", "))
  end
  local loose_count = totals.loose_count
  if loose_count > 0 then
    msg = msg .. string.format("\nRandom variation: +-%d, and +-%d on %d off-beat note%s in runs.",
      config.HUMANIZE.RANGE, config.HUMANIZE.RUN_RANGE, loose_count, loose_count == 1 and "" or "s")
  else
    msg = msg .. string.format("\nRandom variation: +-%d.", config.HUMANIZE.RANGE)
  end
  return msg .. "\n"
end

---------------------------------------------------------------------------
-- REAPER glue
---------------------------------------------------------------------------
local function take_guid(take)
  local _, guid = reaper.GetSetMediaItemTakeInfo_String(take, "GUID", "", false)
  return guid
end

-- MIDI takes to process: the active MIDI editor's take plus every selected item's active take.
local function collect_takes()
  local takes, seen = {}, {}
  local function add(take)
    if take and reaper.TakeIsMIDI(take) then
      local guid = take_guid(take)
      if not seen[guid] then
        seen[guid] = true
        takes[#takes + 1] = take
      end
    end
  end
  local editor = reaper.MIDIEditor_GetActive()
  if editor then add(reaper.MIDIEditor_GetTake(editor)) end
  for i = 0, reaper.CountSelectedMediaItems(0) - 1 do
    add(reaper.GetActiveTake(reaper.GetSelectedMediaItem(0, i)))
  end
  return takes
end

local function read_notes(take)
  local notes = {}
  local _, note_count = reaper.MIDI_CountEvts(take)
  for i = 0, note_count - 1 do
    local _, selected, _, start_ppq, _, _, pitch, velocity = reaper.MIDI_GetNote(take, i)
    local qn = reaper.MIDI_GetProjQNFromPPQPos(take, start_ppq)
    local _, measure_start_qn = reaper.TimeMap_QNToMeasures(0, qn)
    notes[#notes + 1] = {
      index = i, selected = selected, pitch = pitch, velocity = velocity,
      qn = qn, beat = qn - measure_start_qn,
    }
  end
  return notes
end

local function process_take(take)
  local notes = read_notes(take)
  local velocities, stats = Core.compute(notes, CONFIG)
  stats.changed = 0
  for i, note in ipairs(notes) do
    local velocity = velocities[i]
    if velocity and velocity ~= note.velocity
       and (not CONFIG.ONLY_SELECTED_NOTES or note.selected) then
      reaper.MIDI_SetNote(take, note.index, nil, nil, nil, nil, nil, nil, velocity, true)
      stats.changed = stats.changed + 1
    end
  end
  reaper.MIDI_Sort(take)
  return stats
end

local function merge_stats(totals, stats)
  totals.takes = totals.takes + 1
  totals.changed = totals.changed + stats.changed
  totals.mapped_count = totals.mapped_count + stats.mapped_count
  totals.unmapped_count = totals.unmapped_count + stats.unmapped_count
  totals.loose_count = totals.loose_count + stats.loose_count
  for name, count in pairs(stats.per_piece) do
    totals.per_piece[name] = (totals.per_piece[name] or 0) + count
  end
  for pitch, count in pairs(stats.unmapped) do
    totals.unmapped[pitch] = (totals.unmapped[pitch] or 0) + count
  end
end

local function main()
  local takes = collect_takes()
  if #takes == 0 then
    reaper.ShowMessageBox(
      "Select a drum MIDI item in the arrange view (or open it in the MIDI editor) and run RRVelocity again.",
      "RRVelocity", 0)
    return
  end

  local totals = { takes = 0, changed = 0, mapped_count = 0, unmapped_count = 0, loose_count = 0,
    per_piece = {}, unmapped = {} }
  -- Fresh random offsets on every run (REAPER's Lua may not seed by itself).
  math.randomseed(math.floor(reaper.time_precise() * 1000) % 2147483647)
  reaper.Undo_BeginBlock()
  reaper.PreventUIRefresh(1)
  for _, take in ipairs(takes) do
    merge_stats(totals, process_take(take))
  end
  reaper.PreventUIRefresh(-1)
  reaper.UpdateArrange()
  reaper.Undo_EndBlock("RRVelocity: set drum velocities", -1)

  if CONFIG.SHOW_SUMMARY then
    reaper.ShowConsoleMsg(Core.format_summary(totals, CONFIG))
  end
end

if reaper then main() end

-- Returned for the tests, ignored by REAPER.
return { Core = Core, CONFIG = CONFIG }
