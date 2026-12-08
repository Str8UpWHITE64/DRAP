-- DRAP/effects/HideoutMeeting.lua
-- Hideout's Security Room scene plays once Frank stands in the monitor area by
-- Jessie (the same box that starts Image in the Monitor), not only when the
-- rear door (517) is opened.
--
-- The scene is event 41 (evm38). The game starts it from two places: door 517's
-- own code, and a walk-in box (evm38) in front of the monitors that needs 298
-- and 319 on from The Last Resort's ending. Under ScoopSanity the mission
-- starts from the Scoops tab, so someone standing at the monitors beside Jessie
-- got nothing until they went out and opened the door. The mod does not raise
-- 298 and 319 (the game re-raises 2193 and 2194 with them), so this checks the
-- box's other conditions from the frame and, once Frank is in that box and
-- free, starts the same event the way the game's waiting rows do
-- (GameManager.doEventSet). The scene writes 2321, which is what keeps it from
-- playing twice: this stands down once it is on, and the door hook in
-- ScoopUnlocker skips the door's own start.
--
-- ScoopSanity only. Without it the case runs on the game's own schedule.

local Shared = require("DRAP/Shared")
local PlayerReady = require("DRAP/PlayerReady")

local M = Shared.create_module("HideoutMeeting")

local CASE_SCOOP = "Hideout"
local SCENE = "evm38"
local MEETING_EVENT = 41
local ROOM_SCENE = "s136"
local CASE_START_FLAG = 776           -- Hideout's primary
local SCENE_PLAYED_FLAG = 2321        -- EV_CASE_8_2, comes on with the scene

-- The trigger box of Image in the Monitor (evm19), the strip in front of the
-- monitors by Jessie: a BoxShape centred at (146.6, 9.25, 228.0), half extents
-- 8.5 x 0.5 x 2.5. Y is given a little slack for stairs and slopes.
local ROOM = { x_min = 138.1, x_max = 155.1, y_min = 8.5, y_max = 10.0, z_min = 225.5, z_max = 230.5 }

local CHECK_EVERY = 0.25
local SETTLE_S = 1.0                  -- free and in the area this long first
local RETRY_S = 4.0
local MAX_TRIES = 3

------------------------------------------------------------
-- Pure rules (tested without the game)
------------------------------------------------------------

function M.in_room(p)
    return p ~= nil and p.x ~= nil and p.y ~= nil and p.z ~= nil
        and p.x >= ROOM.x_min and p.x <= ROOM.x_max
        and p.y >= ROOM.y_min and p.y <= ROOM.y_max
        and p.z >= ROOM.z_min and p.z <= ROOM.z_max
end

--- Whether the mission wants its scene now, before looking at where Frank is.
--- s: { scoop_sanity, case_active, case_started, scene_played }
function M.wants_scene(s)
    return s.scoop_sanity == true and s.case_active == true
        and s.case_started == true and s.scene_played == false
end

------------------------------------------------------------
-- Game access
------------------------------------------------------------

local function flag(id)
    local efm = sdk.get_managed_singleton("app.solid.gamemastering.EventFlagsManager")
    if not efm then return nil end
    return Shared.safe(function() return efm:call("evFlagCheck", id) end)
end

local function level()
    local am = sdk.get_managed_singleton("app.solid.gamemastering.AreaManager")
    local p = am and Shared.safe(function() return am:get_field("CurrentLevelPath") end)
    return p and tostring(p):gsub("^SCN_", "") or nil
end

local function player_pos()
    local pm = sdk.get_managed_singleton("app.solid.PlayerManager")
    local go = pm and Shared.safe(function() return pm:call("get_CurrentPlayer") end)
    local tr = go and Shared.safe(function() return go:call("get_Transform") end)
    local v = tr and Shared.safe(function() return tr:call("get_Position") end)
    if not v then return nil end
    return { x = v.x, y = v.y, z = v.z }
end

--- A Case File or help page holds the game on its back menu, and an area jump
--- does nothing then.
local function back_menu_clear()
    local gm = sdk.get_managed_singleton("app.solid.gamemastering.GameManager")
    local v = gm and Shared.safe(function() return gm:get_field("mBackMenuCurrentState") end)
    return tonumber(v) == 0
end

local function list_items(list)
    local out = {}
    if not list then return out end
    local n = tonumber(Shared.safe(function() return list:call("get_Count") end)) or 0
    for i = 0, n - 1 do
        out[#out + 1] = Shared.safe(function() return list:call("get_Item", i) end)
    end
    return out
end

local function field(o, a, b)
    local v = Shared.safe(function() return o:get_field(a) end)
    if v == nil and b then v = Shared.safe(function() return o:get_field(b) end) end
    return v
end

local function ahlm()
    return sdk.get_managed_singleton("app.solid.gamemastering.AreaHitLayoutManager")
end

--- The box's HIT_DATA in the loaded area, or nil.
local function find_box()
    local mgr = ahlm()
    if not mgr then return nil end
    for _, res in ipairs(list_items(field(mgr, "mAreaHitResource", "<mAreaHitResource>k__BackingField"))) do
        local pr = field(res, "pResource", "<pResource>k__BackingField")
        local td = pr and Shared.safe(function() return pr:get_type_definition():get_full_name() end)
        if td == "app.solid.gamemastering.rAreaHitLayout" then
            for _, li in ipairs(list_items(field(pr, "mpLayoutInfoList", "<mpLayoutInfoList>k__BackingField"))) do
                if tostring(field(li, "EVENT_NAME")) == SCENE then
                    return field(li, "mHitData", "<mHitData>k__BackingField")
                end
            end
        end
    end
    return nil
end

--- The box's own conditions as the game checks them, except eventCheck: that
--- one wants 298 and 319, which come from The Last Resort's ending and which
--- the mod keeps down.
local function box_open(hd)
    local mgr = ahlm()
    local td = sdk.find_type_definition("app.solid.gamemastering.AreaHitLayoutManager")
    if not (mgr and td and hd) then return false end
    for _, name in ipairs({ "noteventCheck", "sqoopCheck" }) do
        local m = td:get_method(name .. "(app.solid.gamemastering.HIT_DATA)")
        if not m or Shared.safe(function() return m:call(mgr, hd) end) ~= true then return false end
    end
    return true
end

local function scoop_sanity_on()
    local U = package.loaded["DRAP/ScoopUnlocker"]
    if not (U and U.is_scoop_sanity_enabled) then return false end
    local ok, on = pcall(U.is_scoop_sanity_enabled)
    return ok and on == true
end

local function snapshot()
    local S = package.loaded["DRAP/scoops/ScoopState"]
    return {
        scoop_sanity = scoop_sanity_on(),
        case_active = S ~= nil and S.is_active ~= nil and S.is_active(CASE_SCOOP) == true,
        case_started = flag(CASE_START_FLAG),
        scene_played = flag(SCENE_PLAYED_FLAG),
    }
end

------------------------------------------------------------
-- The scene
------------------------------------------------------------

local pending = false       -- start the event on the next UpdateBehavior
local tries = 0
local next_try = 0

local function reset_tries()
    tries = 0
    next_try = 0
end

--- The game starts its events from its update, so this does too.
local function drain()
    if not pending then return end
    pending = false
    local gm = sdk.get_managed_singleton("app.solid.gamemastering.GameManager")
    if not gm then return end
    local ok, err = pcall(function()
        gm:call("doEventSet(app.solid.gamemastering.EVENT_NO, System.UInt32, System.Boolean)", MEETING_EVENT, 0, false)
    end)
    if not ok then M.log("Could not start the Security Room scene: " .. tostring(err)) end
end

local function check_scene(now)
    if level() ~= ROOM_SCENE then reset_tries(); return end
    local s = snapshot()
    if not M.wants_scene(s) then reset_tries(); return end
    if tries >= MAX_TRIES or now < next_try then return end
    if not PlayerReady.ready(SETTLE_S) or not back_menu_clear() then return end
    local p = player_pos()
    if not M.in_room(p) then return end
    local hd = find_box()
    if not (hd and box_open(hd)) then return end
    tries = tries + 1
    next_try = now + RETRY_S
    pending = true
    M.log(string.format("Frank is by the monitors at (%.1f, %.1f, %.1f): starting Hideout's scene (try %d)",
        p.x, p.y, p.z, tries))
    if tries >= MAX_TRIES then
        M.log("The scene has not started after " .. MAX_TRIES .. " tries; waiting for the next area load")
    end
end

------------------------------------------------------------
-- Frame
------------------------------------------------------------

local next_check = 0

function M.on_frame()
    local now = os.clock()
    if now < next_check then return end
    next_check = now + CHECK_EVERY
    if not Shared.is_in_game() then return end
    if M:should_run() then check_scene(now) end
end

function M.register()
    if re and re.on_pre_application_entry then
        re.on_pre_application_entry("UpdateBehavior", drain)
    end
end

return M
