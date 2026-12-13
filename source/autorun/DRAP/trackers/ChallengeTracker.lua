-- DRAP/trackers/ChallengeTracker.lua
-- Tracks app.solid.SolidStorage.SolidSave (mSaveWork) fields for challenge-style goals

local Shared = require("DRAP/Shared")
local VehicleKills = require("DRAP/trackers/VehicleKills")
local HandKills = require("DRAP/trackers/HandKills")
local LevelTracker = require("DRAP/trackers/LevelTracker")

local M = Shared.create_module("ChallengeTracker")

------------------------------------------------------------
-- Configuration
------------------------------------------------------------

local CHECK_INTERVAL_FRAMES = 240

------------------------------------------------------------
-- Singleton Manager
------------------------------------------------------------

local ss_mgr = M:add_singleton("ss", "app.solid.SolidStorage")

------------------------------------------------------------
-- Challenge Definitions
------------------------------------------------------------

local CHALLENGES = {
    -- Queens handed to Isabela in Overtime. The fifth is Honey Hunt, counted
    -- here rather than left to the game: the game only marks it on answering
    -- Yes to leaving, and Overtime gating holds that to No until the Clock
    -- Tower Tunnel Key arrives. queenBeeCount reads 5 with the box declined.
    -- EventTracker still sends it on mEventNo 126; checks are idempotent, so
    -- the duplicate is a spare rather than a problem.
    queenBeeCount = {
        label   = "Queens given to Isabela",
        targets = { 1, 2, 3, 4, 5 },
        location_ids = { "Give Isabela 1 Queen", "Give Isabela 2 Queens",
                         "Give Isabela 3 Queens", "Give Isabela 4 Queens",
                         "Honey Hunt" },
    },
    PlayerLevel = {
        label   = "Reach Level",
        targets = { 10, 20, 30, 40, 50 },
        location_ids = { "Reach Level 10!", "Reach Level 20!", "Reach Level 30!", "Reach Level 40!", "Level Max - Reach level 50" },
        -- The save's level only moves on autosave, so these waited for the
        -- next door while the per-level checks went out on the level-up.
        -- LevelTracker reads the same number live.
        live = function() return LevelTracker.current_level() end,
    },
    zombieKilledHandTotal = {
        label   = "Zombie kills by hand",
        targets = { 50, 100 },
        location_ids = { "Karate Pro - Kill 50 zombies by hand", "Karate Champ - Kill 100 zombies by hand" },
        -- Not the save's zombieKilledHandTotal: the game never adds to it
        -- during play. HandKills counts them itself, per seed.
        source = function() return HandKills.total() end,
    },
    -- Special Forces killed bare-handed: no save field, only SolidStorage's
    -- own getter, read the same way as getZombieKillNum.
    secretForceKarateKill = {
        label   = "Special forces killed bare-handed",
        targets = { 30 },
        location_ids = { "Primus - Defeat 30 Special Forces bare-handed" },
        baseline = true,
        source = function()
            local ss = sdk.get_managed_singleton("app.solid.SolidStorage")
            return ss and tonumber(ss:call("getSecretForceKarateKillNum")) or nil
        end,
    },
    vehicleKills = {
        label   = "Zombie Vehicle kills",
        targets = { 500, 1000 },
        location_ids = { "Road Rage - Kill 500 zombies with vehicles", "Road Warrior - Kill 1,000 zombies with vehicles" },
        -- Not the save's zombieKilledVehicleTotal: that also counts the
        -- bicycle and the skateboard, and is a lifetime total across every
        -- playthrough on the save. VehicleKills counts cars and the
        -- motorcycle only, per seed.
        source = function() return VehicleKills.total() end,
    },
    changeClothNum = {
        label   = "Outfit changes",
        targets = { 5, 46 },
        location_ids = { "Sharp Dresser - Change into 5 different costumes", "Clothes Horse - Change into every costume" },
    },
    npcnum = {
        label   = "Total survivors encountered",
        targets = { 10, 50 },
        location_ids = { "Meet and Greet - Encounter 10 survivors", "Social Butterfly - Encounter 50 survivors" },
    },
    NpcJoinCount = {
        label   = "Survivors joined (ever)",
        targets = { 48 },
        location_ids = { "Pied Piper - Get 48 survivors to join" },
        -- Paul cannot join under Spitter Only, so that mode asks for 47.
        spitter_targets = { 47 },
        spitter_location_ids = { "Pied Piper - Get 47 survivors to join" },
    },
    zombieKill_1Play = {
        label   = "Zombies killed",
        targets = { 1000, 2000, 5000, 10000 },
        location_ids = { "Zombie Hunter - Kill 1,000 zombies", "Zombie Slayer - Kill 2,000 zombies", "Zombie Exterminator - Kill 5,000 zombies", "Zombie Killer - Kill 10,000 zombies" },
        -- The save field only moves on autosave, so these fired on the next
        -- door instead of on the kill (#60). SolidStorage keeps the same
        -- number live; measured 2026-09-24: getZombieKillNum 6 -> 13 -> 35
        -- as kills happened while zombieKill_1Play sat at 4, then the
        -- autosave copied 35 across. The getter is a folded field read:
        -- safe to call, never to hook.
        live_getter = "getZombieKillNum",
    },
    secretForceKill = {
        label   = "Special forces killed",
        targets = { 10 },
        location_ids = { "Legendary Soldier - Defeat 10 Special Forces" },
    },
    foodCourtDishFlag = {
        label   = "Food court dishes destroyed",
        targets = { 262143 },
        location_ids = { "Destroy all of the wall plates in the Food Court" },
    },
    firedBulletCount = {
        label   = "Bullets fired",
        targets = { 30, 300 },
        location_ids = { "Taking Aim - Fire 30 bullets", "Bullet Point - Fire 300 bullets" },
    },
    ZombieRideDist = {
        label   = "Zombie ride distance",
        targets = { 1000 },
        location_ids = { "Zombie Road - Ride zombies for 33 feet" },
    },
    indoorTime = {
        label   = "Indoor time",
        targets = { 300000 },
        location_ids = { "Indoorsman - Spend 12 hours indoors" },
    },
    outdoorTime = {
        label   = "Outdoor time",
        targets = { 300000 },
        location_ids = { "Outdoorsman - Spend 12 hours outdoors" },
    },
    psychoKillNum = {
        label   = "Psychopaths killed",
        targets = { 1, 5, 10 },
        location_ids = { "Self Defense - Defeat a psychopath", "Peace Keeper - Defeat 5 psychopaths",
                         "Punisher - Defeat 10 psychopaths" },
    },
    cultKillNum = {
        label   = "Cultists killed",
        targets = { 50, 100 },
        location_ids = { "Not Interested - Defeat at least 50 cultists", "No, Thank You - Defeat at least 100 cultists" },
    },
    parasolHitNum_1Play = {
        label   = "Parasol hits (1 play)",
        targets = { 10 },
        location_ids = { "Raining Zombies - Knock aside 10 zombies with a parasol" },
    },
    enemyRPGKillNum = {
        label   = "RPG kills",
        targets = { 100 },
        location_ids = { "Rampage - Defeat 100 enemies with a rocket launcher" },
    },
    npcPhotoCount_1Play = {
        label   = "Survivor photos (1 play)",
        targets = { 10, 30 },
        location_ids = { "Portraiture - Photograph 10 survivors", "Census Taker - Photograph 30 survivors" },
    },
    psychoPhotoCount_1Play = {
        label   = "Psychopath photos (1 play)",
        targets = { 4, 8 },
        location_ids = { "Psycho Photo - Photograph 4 psychopaths", "Mad House - Photograph 8 psychopaths" },
    },
    PPPhotoCount = {
        label   = "PP stickers photographed (total)",
        targets = { 10, 20, 30, 40, 50, 60, 70, 80, 90, 100 },
        location_ids = { "PP Photo - Photograph 10 PP Stickers", "PP Photo II - Photograph 20 PP Stickers", "PP Photo III - Photograph 30 PP Stickers", "PP Photo IV - Photograph 40 PP Stickers", "PP Photo V - Photograph 50 PP Stickers", "PP Photo VI - Photograph 60 PP Stickers", "PP Photo VII - Photograph 70 PP Stickers", "PP Photo VIII - Photograph 80 PP Stickers", "PP Photo IX - Photograph 90 PP Stickers", "PP Collector - Photograph 100 PP Stickers" },
        -- With Extra PP Stickers on, the extras are added to the save's count
        -- and the milestones run on: 110 to 190, then PP Collector II at 200.
        -- PP Collector stays at 100.
        extra_active = function() return AP and AP.CustomStickers and AP.CustomStickers.is_enabled() end,
        extra_count = function() return AP.CustomStickers.collected_count() end,
        extra_targets = { 110, 120, 130, 140, 150, 160, 170, 180, 190, 200 },
        extra_location_ids = { "PP Photo XI - Photograph 110 PP Stickers", "PP Photo XII - Photograph 120 PP Stickers", "PP Photo XIII - Photograph 130 PP Stickers", "PP Photo XIV - Photograph 140 PP Stickers", "PP Photo XV - Photograph 150 PP Stickers", "PP Photo XVI - Photograph 160 PP Stickers", "PP Photo XVII - Photograph 170 PP Stickers", "PP Photo XVIII - Photograph 180 PP Stickers", "PP Photo XIX - Photograph 190 PP Stickers", "PP Collector II - Photograph 200 PP Stickers" },
    },
    NPCJoinMax = {
        label   = "Max survivors escorted at once",
        targets = { 8 },
        location_ids = { "Tour Guide - Escort 8 survivors at once" },
    },
    FemaleNPCJoinMax = {
        label   = "Max female survivors escorted at once",
        targets = { 8 },
        location_ids = { "The Grateful Eight - Escort 8 female survivors at once" },
    },
    NPCProfileMax = {
        label   = "Survivor profiles obtained",
        targets = { 87 },
        location_ids = { "Build a profile for 87 survivors" },
    },
    -- ResultNPCCountMax is deliberately absent. It only populates on the
    -- results screen, so checks driven from it never landed until an ending
    -- -- which is the opposite of what a "rescue N" check is for. The
    -- milestones count live Rescue checks instead, in SaviorGoalEffects.
    PhotoPointMax = {
        label   = "Max photo PP in one shot",
        targets = { 10000 },
        location_ids = { "The Artiste - Score 10,000 PP in one photo" },
    },
    PhotoTargetMax = {
        label   = "Photo targets in one shot",
        targets = { 50 },
        location_ids = { "Group Photo - Get 50 targets in one photo" },
    },
    FallingHeightMax = {
        label   = "Max falling height",
        targets = { 500 },
        location_ids = { "Freefall - Drop from 16 feet" },
    },
    StrikeHitMax = {
        label   = "Zombie bowling",
        targets = { 5 },
        location_ids = { "Strike! - Bowl over 5 zombies with one ball" },
    },
    -- The Costume Party achievement's own counter (SolidSave +0x194,
    -- fed by addZombieNoveltyMaskCovered).
    mZombieNoveltyMaskCoveredNum = {
        label   = "Zombies in novelty masks",
        targets = { 10 },
        location_ids = { "Costume Party - Put novelty masks on 10 zombies" },
    },
    VehicleJumpDistanceMax = {
        label   = "Vehicle jump distance",
        targets = { 1000 },
        location_ids = { "Stunt Rider - Jump a vehicle 33 feet" },
    },
    GolfMaxDistance = {
        label   = "Longest golf shot",
        targets = { 10000 },
        location_ids = { "Nice Shot! - Hit a golf ball 100 meters" },
    },
    fullMarathonDist = {
        label   = "Full marathon distance traveled",
        targets = { 1054875 },
        location_ids = { "Quarter Marathon Runner - Cover a distance of 6.55 miles" },
    },
}

M.CHALLENGES = CHALLENGES

------------------------------------------------------------
-- Internal State
------------------------------------------------------------

local challenge_state = {}

------------------------------------------------------------
-- Per-seed baselines for lifetime counters
------------------------------------------------------------
-- The first value seen in a seed is recorded in the run ledger, so a
-- reload or a relaunch keeps counting from the same point. A value below
-- the baseline means a different save's lifetime was loaded; the baseline
-- moves down to it so later progress still counts.

local BASELINE_SECTION = "challenge_baselines"

local function ledger()
    local ok, L = pcall(require, "DRAP/LocationLedger")
    if ok and L and L.is_init and L.is_init() then return L end
    return nil
end

--- The baseline for a field, recording the current value if there is none.
--- nil until the run ledger is open (before a slot connects).
local function baseline_for(field_name, raw)
    local L = ledger()
    if not L then return nil end
    local doc = L.get_section(BASELINE_SECTION)
    if type(doc) ~= "table" then doc = {} end
    local b = tonumber(doc[field_name])
    if b == nil or raw < b then
        doc[field_name] = raw
        L.set_section(BASELINE_SECTION, doc)
        M.log(string.format("%s: baseline for this seed set at %d%s", field_name, raw,
            b and string.format(" (was %d; a save with a lower lifetime was loaded)", b) or ""))
        b = raw
    end
    return b
end
local save_td = nil
local last_save_obj = nil
local frame_counter = 0

------------------------------------------------------------
-- Public Callback
------------------------------------------------------------

M.on_challenge_threshold = nil

------------------------------------------------------------
-- Helpers
------------------------------------------------------------

--- The targets and location ids in force: the extra set joins them while
--- its option is on.
local spitter_only = false

--- Spitter Only swaps in the targets and location ids marked for it.
function M.set_spitter_only(enabled)
    spitter_only = enabled == true
end

local function targets_of(def)
    if spitter_only and def.spitter_targets then
        return def.spitter_targets, def.spitter_location_ids
    end
    if def.extra_targets and def.extra_active and def.extra_active() then
        local t, ids = {}, {}
        local n = #def.targets - (def.extra_drop_last and 1 or 0)
        for i = 1, n do t[i] = def.targets[i]; ids[i] = def.location_ids and def.location_ids[i] end
        for i, v in ipairs(def.extra_targets) do
            t[#t + 1] = v
            ids[#ids + 1] = def.extra_location_ids and def.extra_location_ids[i]
        end
        return t, ids
    end
    return def.targets, def.location_ids
end

-- Highest zombie-kill milestone this seed has, from slot_data. nil keeps
-- every target (older seeds, or no slot).
local zombie_kill_cap = nil

--- Targets above the cap are not locations in the seed, so they are neither
--- tracked nor sent.
function M.set_zombie_kill_cap(cap)
    zombie_kill_cap = tonumber(cap)
end

local function target_in_seed(field_name, target)
    return not (field_name == "zombieKill_1Play" and zombie_kill_cap
        and target and target > zombie_kill_cap)
end

local function build_threshold_id(field_name, def, i, target)
    local _, ids = targets_of(def)
    if ids and ids[i] then
        return ids[i]
    end
    return string.format("%s_%d", field_name, target)
end

local function fire_threshold(field_name, def, state, i, target, prev, current)
    local threshold_id = build_threshold_id(field_name, def, i, target)
    state.reached = state.reached or {}
    state.reached[i] = true

    if M.on_challenge_threshold then
        pcall(M.on_challenge_threshold, field_name, def, i, target, prev, current, threshold_id)
    end
end

local function send_pp_sticker_100()
    if AP and AP.PPStickerTracker and AP.PPStickerTracker.send_pp_sticker_100 then
        pcall(AP.PPStickerTracker.send_pp_sticker_100)
    end
end

local function reset_thresholds(state)
    if not state then return end
    state.last_value = nil
    if state.reached then
        for i = 1, #state.reached do
            state.reached[i] = false
        end
    end
end

local function reset_challenge_progress()
    for _, state in pairs(challenge_state) do
        reset_thresholds(state)
    end
end

local function ensure_challenge_fields(save_obj)
    if not save_obj then return false end

    if not save_td then
        local ok_td, td = pcall(save_obj.get_type_definition, save_obj)
        if not ok_td or not td then return false end
        save_td = td
        M.log("SolidSave type: " .. (save_td:get_full_name() or "<unknown>"))
    end

    for field_name, def in pairs(CHALLENGES) do
        local state = challenge_state[field_name]
        if not state then
            state = { field = nil, missing_warned = false, resolve_tries = 0, reached = {} }
            if def.targets then
                for i = 1, #def.targets do state.reached[i] = false end
            end
            challenge_state[field_name] = state
        end

        if not state.field and not def.source then
            state.resolve_tries = (state.resolve_tries or 0) + 1
            local f = save_td:get_field(field_name)
            if f then
                state.field = f
                state.missing_warned = false
            elseif not state.missing_warned or (state.resolve_tries % 10 == 0) then
                M.log(string.format("Field '%s' not found (try=%d)", field_name, state.resolve_tries))
                state.missing_warned = true
            end
        end
    end
    return true
end

--- The value a challenge is measured by: its own source when it has one,
--- otherwise the save field.
local function read_value(def, state, save_obj)
    if def.source then
        local ok, v = pcall(def.source)
        return ok and tonumber(v) or nil
    end
    if not state.field then return nil end
    local ok_val, v = pcall(state.field.get_data, state.field, save_obj)
    if not ok_val or type(v) ~= "number" then return nil end
    return v
end

local function handle_challenge_progress(field_name, def, state, save_obj, ss)
    local targets = targets_of(def)
    if not targets or #targets == 0 then return end

    local v = read_value(def, state, save_obj)
    if v == nil then return end
    local base_value = v
    if def.live_getter and ss then
        local ok_live, live = pcall(function() return ss:call(def.live_getter) end)
        live = ok_live and tonumber(live) or nil
        -- Never behind the save: the live counter is the same number ahead
        -- of the next autosave, and a failed read keeps the save value.
        if live and live > v then v = live end
    end
    if def.live then
        local ok_live, live = pcall(def.live)
        live = ok_live and tonumber(live) or nil
        if live and live > v then v = live end
    end
    if def.baseline then
        local b = baseline_for(field_name, v)
        if b == nil then return end   -- no seed yet: nothing to count against
        v = v - b
    end

    if def.extra_count and def.extra_active and def.extra_active() then
        local ok_x, extra = pcall(def.extra_count)
        if ok_x and tonumber(extra) then v = v + tonumber(extra) end
    end

    local current = v

    if state.last_value == nil then
        state.last_value = current
        state.last_base = base_value
        for i, target in ipairs(targets) do
            if target and target_in_seed(field_name, target) and current >= target and not (state.reached and state.reached[i]) then
                fire_threshold(field_name, def, state, i, target, current, current)
            end
        end
        return
    end

    local prev = state.last_value
    if current == prev then return end

    if current > prev then
        -- Only the game's own count: an extra sticker in that area is not
        -- the vanilla one.
        if field_name == "PPPhotoCount" and base_value > (state.last_base or base_value) then
            local level_path = AP and AP.DoorSceneLock and AP.DoorSceneLock.CurrentLevelPath
            local area_index = AP and AP.DoorSceneLock and AP.DoorSceneLock.CurrentAreaIndex
            if level_path == "s231" or area_index == 535 then
                send_pp_sticker_100()
            end
        end

        for i, target in ipairs(targets) do
            if target and target_in_seed(field_name, target) then
                local already = state.reached and state.reached[i]
                if not already and current >= target and prev < target then
                    fire_threshold(field_name, def, state, i, target, prev, current)
                end
            end
        end
    end

    state.last_value = current
    state.last_base = base_value
end

------------------------------------------------------------
-- Public API
------------------------------------------------------------

function M.get_state()
    return challenge_state
end

------------------------------------------------------------
-- Per-frame Update
------------------------------------------------------------

--- Only the ledger counters change with the slot. Rechecking the same
--- loaded save would award its completed challenges to the new slot.
function M.reset_world()
    reset_thresholds(challenge_state.zombieKilledHandTotal)
    reset_thresholds(challenge_state.vehicleKills)
end

ss_mgr.on_instance_changed = function(old, new)
    save_td = nil
    last_save_obj = nil
    reset_challenge_progress()
end

function M.on_frame()
    frame_counter = frame_counter + 1
    if (frame_counter % CHECK_INTERVAL_FRAMES) ~= 0 then return end

    local ss = ss_mgr:get()
    if not ss then return end

    local save_field = ss_mgr:get_field("mSaveWork")
    if not save_field then return end

    local ok_save, save_obj = pcall(save_field.get_data, save_field, ss)
    if not ok_save or save_obj == nil then return end

    if save_obj ~= last_save_obj then
        if last_save_obj then
            M.log("SolidSave object changed. Resetting progress.")
        else
            M.log("SolidSave object detected.")
        end
        last_save_obj = save_obj
        reset_challenge_progress()
    end

    if not ensure_challenge_fields(save_obj) then return end

    for field_name, def in pairs(CHALLENGES) do
        local state = challenge_state[field_name]
        if state then
            handle_challenge_progress(field_name, def, state, save_obj, ss)
        end
    end
end

------------------------------------------------------------
-- Diagnostics
------------------------------------------------------------

-- Read the current value of a tracked challenge field and report whether
-- each target threshold has fired. Use when a tracker-driven location
-- (e.g. "Strike! - Bowl over 5 zombies with one ball") didn't fire as expected -- this answers
-- whether the field is being read at all and whether the threshold has
-- been seen.
local function dump_challenge(field_name)
    local def = CHALLENGES[field_name]
    if not def then
        M.log(string.format("dump: no challenge named '%s'", field_name))
        return
    end
    local state = challenge_state[field_name]
    if not state then
        M.log(string.format("dump: %s -- no state yet (tracker hasn't seen SolidSave)", field_name))
        return
    end
    local ss = ss_mgr:get()
    local save_obj
    if ss then
        local sf = ss_mgr:get_field("mSaveWork")
        if sf then
            local ok, s = pcall(sf.get_data, sf, ss); if ok then save_obj = s end
        end
    end
    local cur = "?"
    if state.field or def.source then
        local v = read_value(def, state, save_obj)
        if v ~= nil then cur = tostring(v) end
    end
    local live = ""
    if def.live_getter and ss then
        local ok, v = pcall(function() return ss:call(def.live_getter) end)
        live = string.format(" live(%s)=%s", def.live_getter, ok and tostring(v) or "?")
    end
    if def.live then
        local ok, v = pcall(def.live)
        live = string.format(" live=%s", ok and tostring(v) or "?")
    end
    if def.baseline then
        local L = ledger()
        local doc = L and L.get_section(BASELINE_SECTION)
        live = live .. string.format(" baseline=%s",
            tostring(type(doc) == "table" and doc[field_name] or nil))
    end
    M.log(string.format("[%s] field_resolved=%s %s=%s%s last_value=%s",
        field_name, tostring(state.field ~= nil), def.source and "source" or "save",
        cur, live, tostring(state.last_value)))
    if def.targets then
        local ts, ids = targets_of(def)
        for i, t in ipairs(ts) do
            local loc = (ids and ids[i]) or "?"
            M.log(string.format("  target[%d]=%d reached=%s -> %s",
                i, t, tostring(state.reached and state.reached[i]), loc))
        end
    end
end

function M.dump(field_name)
    if field_name then dump_challenge(field_name); return end
    for name, _ in pairs(CHALLENGES) do dump_challenge(name) end
end

_G.drap_challenge_dump   = function(name) M.dump(name) end
_G.drap_challenge_bowling = function() M.dump("StrikeHitMax") end

return M