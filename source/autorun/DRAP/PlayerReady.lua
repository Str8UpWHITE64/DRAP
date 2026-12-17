-- DRAP/PlayerReady.lua
-- Whether Frank is free to take something another world sends him.
--
-- A knockback or a death that lands mid-cutscene, mid-load or behind the
-- wheel does the wrong thing or nothing at all, so those wait for this.
-- Ready means: a play session, no door load under way, no cutscene playing,
-- not in a vehicle, and the scene and area unchanged -- all of it held for a
-- moment, so nothing lands the instant he walks in.
--
-- "No cutscene" is more than isEventPlaying. That is false for the stretch of
-- a psychopath's meet scene where the timeline is still loading or winding
-- down, and in the seconds between the meet and the fight's first frame, so
-- a knockback landed there (2026-12-13, Jo). The timeline's own phase, the
-- game's event mode, the meet check itself and the start of a boss fight all
-- hold it as well.
--
-- A door load is not is_in_game going false: across 124 area loads in one
-- 2026-09-26 session that flipped twice (save load and quit). So a load is
-- taken as running from the moment a door is used (DoorRandomizer's areaJump
-- hook) until the loaded scene changes, with a timeout in case it never does.

local Shared = require("DRAP/Shared")

local M = {}
local log = Shared.create_logger("PlayerReady")

local DEFAULT_SETTLE = 2.0
local CHECK_EVERY = 0.1
local JUMP_TIMEOUT = 20.0

local ETM_TYPE = "app.solid.gamemastering.EventTimelineManager"
local PM_TYPE = "app.solid.PlayerManager"
local AM_TYPE = "app.solid.gamemastering.AreaManager"

-- After a "Meet ..." check the scene and the intro that follows are still to
-- come: the log showed the fight's first frame four seconds after the check.
local MEET_HOLD = 10.0
-- From the first frame of a psychopath fight, while the intro settles.
local BOSS_INTRO_HOLD = 5.0

local ETM_PHASE_TYPE = "app.solid.gamemastering.EventTimelineManager.Phase"
local GM_TYPE = "app.solid.gamemastering.GameManager"
local EVENT_MODE_TYPE = "app.Solid.MT.EVENT_MODE"

-- The timeline phases that mean nothing is going on. Every other phase
-- (loading the scene, playing, pausing, winding down, releasing) is a
-- cutscene as far as Frank is concerned.
local IDLE_PHASES = { Idle = true, End = true }
-- Event modes that take Frank out of play. The ordinary one is not listed
-- (a blocklist, so an unexpected value never holds him for good).
local CUTSCENE_MODES = {
    EVENT_MOVIE = true, EVENT_CUT_MODE = true, EVENT_CAMERA_MODE = true,
    EVENT_NPC_DEAD_MODE = true,
}

local ready_since = nil
local blocked_by = "not started"
local last_area = nil
local last_level = nil
local jump_seen = nil       -- the DoorRandomizer jump time last acted on
local jump_level = nil      -- the scene that jump left from
local sampled_level = nil   -- the scene at the previous check
local next_check = 0

local enum_names = {}   -- enum type -> { value -> name }

local function enum_name(type_name, value)
    value = tonumber(value)
    if value == nil then return nil end
    local names = enum_names[type_name]
    if not names then
        names = {}
        local td = Shared.safe(function() return sdk.find_type_definition(type_name) end)
        for _, f in ipairs(td and td:get_fields() or {}) do
            local static = Shared.safe(function() return f:is_static() end)
            local literal = Shared.safe(function() return f:is_literal() end)
            if static and literal then
                local v = tonumber(Shared.safe(function() return f:get_data(nil) end))
                if v ~= nil then names[v] = f:get_name() end
            end
        end
        -- Cache only a table that read something, so a miss is retried.
        if next(names) ~= nil then enum_names[type_name] = names end
    end
    return names[value]
end

--- Every reading that says "a cutscene is on", by name. Each is nil when it
--- could not be read; none of them is assumed.
local function cutscene_readings()
    local r = {}
    local etm = sdk.get_managed_singleton(ETM_TYPE)
    if etm then
        r.playing = Shared.safe(function() return etm:call("isEventPlaying") end)
        r.timeline = Shared.safe(function() return etm:call("get_IsPlaying") end)
        local phase = Shared.safe(function() return etm:get_field("CurrentPhase") end)
        r.phase = enum_name(ETM_PHASE_TYPE, phase)
    end
    local gm = sdk.get_managed_singleton(GM_TYPE)
    if gm then
        local mode = Shared.safe(function() return gm:call("getCurrentEventMode") end)
        r.mode = enum_name(EVENT_MODE_TYPE, mode)
    end
    return r
end

--- Exposed so the test harness can log what the engine says mid-scene.
M.cutscene_readings = cutscene_readings

--- Pure: which of those readings, if any, mean a cutscene. Returns the name
--- of the first, for the log.
function M.cutscene_reason(r)
    if r.playing == true then return "cutscene" end
    if r.timeline == true then return "cutscene (timeline)" end
    if r.phase and not IDLE_PHASES[r.phase] then
        return "cutscene (" .. r.phase .. ")"
    end
    if r.mode and CUTSCENE_MODES[r.mode] then
        return "cutscene (" .. r.mode .. ")"
    end
    return nil
end

--- Pure: why a meet check or the start of a boss fight still holds things,
--- or nil. `since_meet` and `since_boss` are seconds, or nil for never.
function M.scene_reason(since_meet, since_boss)
    if since_meet and since_meet < MEET_HOLD then return "psychopath meet" end
    if since_boss and since_boss < BOSS_INTRO_HOLD then return "boss intro" end
    return nil
end

local function scene_hold()
    local now = os.clock()
    local et = package.loaded["DRAP/trackers/EventTracker"]
    local bf = package.loaded["DRAP/BossFight"]
    local meet = et and et.last_meet_at
    local boss = bf and bf.started_at and bf.started_at()
    return M.scene_reason(meet and now - meet or nil, boss and now - boss or nil)
end

local function in_vehicle()
    local pm = sdk.get_managed_singleton(PM_TYPE)
    if not pm then return false end
    local v = Shared.safe(function() return pm:get_field("<VehicleType>k__BackingField") end)
    return v ~= nil and v ~= 0
end

--- Frank's special-control status (SpControlStatusType): 0 on foot and free,
--- anything else is carrying, grappling, riding the skateboard or the
--- shopping cart, the gas, and so on. nil when it cannot be read. Takes the
--- player condition when the caller already has it.
function M.special_status(cond)
    if not cond then
        local pm = sdk.get_managed_singleton(PM_TYPE)
        cond = pm and Shared.safe(function() return pm:call("get_CurrentPlayerCondition") end)
    end
    if not cond then return nil end
    return tonumber(Shared.safe(function() return cond:call("get_SpControlStatus") end))
end

--- Why Frank is riding something, or nil when he is not: a vehicle (car,
--- motorcycle, bicycle), or a special control such as the skateboard and the
--- shopping cart, which are held items and never set the vehicle type.
--- Anything that takes or breaks his held items waits for this to be nil.
function M.riding_reason(cond)
    if in_vehicle() then return "in a vehicle" end
    local sp = M.special_status(cond)
    if sp and sp ~= 0 then return "special control status " .. tostring(sp) end
    return nil
end

local function has_player()
    local pm = sdk.get_managed_singleton(PM_TYPE)
    return pm ~= nil and Shared.safe(function() return pm:call("get_CurrentPlayer") end) ~= nil
end

local function area_index()
    local am = sdk.get_managed_singleton(AM_TYPE)
    return am and Shared.to_int(Shared.safe(function() return am:get_field("mAreaIndex") end)) or nil
end

local function level_path()
    local am = sdk.get_managed_singleton(AM_TYPE)
    local p = am and Shared.safe(function() return am:get_field("CurrentLevelPath") end)
    return p and tostring(p) or nil
end

--- A door was used and the scene it left is still the one loaded. The scene
--- it left is the one from the previous check, which is always from before
--- the jump; the current one may already be the new scene.
local function door_loading(level)
    local dr = package.loaded["DRAP/DoorRandomizer"]
    local at = dr and dr.last_jump_at
    if at and at ~= jump_seen then
        jump_seen = at
        jump_level = sampled_level
    end
    return jump_seen ~= nil and level == jump_level
        and os.clock() - jump_seen < JUMP_TIMEOUT
end

local function cutscene_now()
    return M.cutscene_reason(cutscene_readings())
end

local function update()
    local why
    local level = level_path()
    if not Shared.is_in_game() or not has_player() then
        why = "loading"
    elseif door_loading(level) then
        why = "going through a door"
    elseif cutscene_now() then
        why = cutscene_now()
    elseif scene_hold() then
        why = scene_hold()
    elseif in_vehicle() then
        why = "in a vehicle"
    else
        local a = area_index()
        if a ~= last_area or level ~= last_level then
            last_area, last_level = a, level
            why = "area changed"
        end
    end
    sampled_level = level
    if why then
        ready_since = nil
        blocked_by = why
    elseif not ready_since then
        ready_since = os.clock()
    end
end

re.on_frame(function()
    local now = os.clock()
    if now < next_check then return end
    next_check = now + CHECK_EVERY
    pcall(update)
end)

--- True once Frank has been on foot, out of cutscenes and settled in one
--- area for `settle` seconds (default 2).
function M.ready(settle)
    -- The meet and boss holds are read live: the frame check runs every
    -- 100 ms, and a push can land in that gap right after a meet starts.
    if scene_hold() then return false end
    return ready_since ~= nil and os.clock() - ready_since >= (settle or DEFAULT_SETTLE)
end

--- A cutscene can start between the last readiness poll and a push.
function M.ready_for_knockback()
    return M.ready() and not cutscene_now()
end

--- What is holding things back, for the log.
function M.blocked_by()
    if ready_since then return "settling in" end
    return blocked_by
end

_G.drap_player_ready = function()
    log(string.format("ready=%s  %s", tostring(M.ready()), M.blocked_by()))
end

return M
