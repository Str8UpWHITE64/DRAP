-- DRAP/effects/StoryItemLayouts.lua
-- Keep story items in the world once the scene that unlocks them is done.
--
-- Sean's sword and the Brainwashing Tips book in Colby's, and the Camera 2
-- book in Paradise Plaza, each lie in an item layout that the game loads only
-- while one event flag is on (335 after Sean, 332 after Kent's day 3 death).
-- DRAP clears those flags later: the cult respawn drops 335 (it also picks the
-- theater's zombie set, so the flag has to stay off), and Kent's chain wipes
-- its flag family when another of his days starts. The layout then never
-- loaded again and the items were gone.
--
-- The flag is left alone. Once the scoop is done this writes 0 over the
-- layout's own copy of it, a slot the loader skips. The area builds that copy
-- afresh on every load, so the write is repeated while the area is loaded.
-- The items appear when the player walks up to them, as on any layout.
-- Camera 2 is only kept under ItemSanity, where it is a check.

local Shared = require("DRAP/Shared")

local M = Shared.create_module("StoryItemLayouts")
M:set_throttle(0.5)

local safe = Shared.safe

local RULES = {
    { scoop = "A Strange Group",       layout = "ITL_itemlayout503_evb16", flag = 335 },
    { scoop = "Photographer's Pride",  layout = "ITL_itemlayout200_evb08", flag = 332,
      item_sanity_only = true },
}
local REGISTOR_T   = "app.solid.gamemastering.ItemLayoutRegistor"
local ARRAY_COUNT  = 0x1c      -- UInt32[]: length, then elements from +0x20
local ARRAY_DATA   = 0x20
local FLAG_ARRAY   = 0x10      -- GameFlowData.mEventFlag

local patched_total = 0

local function scoop_done(name)
    local su = _G.AP and _G.AP.ScoopUnlocker
    if not (su and su.is_scoop_completed) then return false end
    local ok, done = pcall(su.is_scoop_completed, name)
    return ok and done == true
end

local function registors()
    local sm = sdk.get_native_singleton("via.SceneManager")
    local smt = sdk.find_type_definition("via.SceneManager")
    if not (sm and smt) then return {} end
    local scene = safe(function() return sdk.call_native_func(sm, smt, "get_CurrentScene") end)
    if not scene then return {} end
    local comps = safe(function()
        return scene:call("findComponents(System.Type)", sdk.typeof(REGISTOR_T))
    end)
    return comps and safe(function() return comps:get_elements() end) or {}
end

--- Zero the slot holding `flag` in one flag entry; true when a slot was written.
local function clear_entry(entry, flag)
    local ptr = safe(function() return entry:read_qword(FLAG_ARRAY) end)
    if not ptr or ptr == 0 then return false end
    local arr = safe(function() return sdk.to_managed_object(ptr) end)
    local n = arr and safe(function() return arr:read_dword(ARRAY_COUNT) end)
    if not n then return false end
    local wrote = false
    for i = 0, math.min(n, 16) - 1 do
        local off = ARRAY_DATA + 4 * i
        if safe(function() return arr:read_dword(off) end) == flag then
            if pcall(function() arr:write_dword(off, 0) end) then wrote = true end
        end
    end
    return wrote
end

local function patch_registor(reg, rule)
    local ud = safe(function() return reg:get_field("mHitAreaLayoutUserData") end)
    local path = ud and safe(function() return tostring(ud:call("get_Path")) end)
    if not (path and path:find(rule.layout, 1, true)) then return false end
    local list = safe(function() return reg:get_field("GameFlowFlagsDatas") end)
    local count = list and tonumber(safe(function() return list:call("get_Count") end)) or 0
    local wrote = false
    for i = 0, count - 1 do
        local entry = safe(function() return list:call("get_Item", i) end)
        if entry and clear_entry(entry, rule.flag) then wrote = true end
    end
    return wrote
end

function M.on_frame()
    if not M:should_run() then return end
    if not Shared.is_in_game() then return end
    local regs
    for _, rule in ipairs(RULES) do
        local wanted = (not rule.item_sanity_only) or (_G.AP and _G.AP.ItemSanityEnabled)
        if wanted and scoop_done(rule.scoop) then
            regs = regs or registors()
            for _, reg in ipairs(regs) do
                if patch_registor(reg, rule) then
                    patched_total = patched_total + 1
                    M.log(string.format("%s: flag %d slot cleared (%d so far)",
                        rule.layout, rule.flag, patched_total))
                end
            end
        end
    end
end

return M
