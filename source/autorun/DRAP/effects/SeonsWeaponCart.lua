-- DRAP/effects/SeonsWeaponCart.lua
-- The Weapon Cart in Seon's: there once Steven is beaten, not before.
--
-- The cart is the only entry of one item layout, which the game loads in
-- GameFlow mode: only while the game flow equals one of the numbers its
-- registor lists (210, 215, 220 and up, none lower). In the vanilla story
-- that is from Medicine Run on, and the flow only rises. Missions come in any
-- order here and each leaves the flow where it put it, so the cart came and
-- went with whichever mission was done last.
--
-- Once "Clean up... Register 6!" is done (sent in this slot, or Steven's
-- death flag on), the registor goes to Default mode, which loads at any flow.
-- Before that every flow it lists is rewritten to one the game never reaches,
-- so GameFlow mode finds no match. (Survival mode does not hold it back: the
-- cart still loaded at flow 250 with the registor in mode 3.) The area builds
-- its registors afresh on every load, so the writes are repeated while Seon's
-- is loaded.
--
-- Overtime is left to the game: its flows run in order there, as in vanilla.

local Shared = require("DRAP/Shared")

local M = Shared.create_module("SeonsWeaponCart")
M:set_throttle(0.5)

local safe = Shared.safe

local LAYOUT_FILE   = "ITL_itemlayout500_210"
local REGISTOR_T    = "app.solid.gamemastering.ItemLayoutRegistor"
local MODE_DEFAULT  = 0
local HIDE          = "hide"    -- GameFlow mode with no reachable flow
local NO_FLOW       = 1         -- story flows run 10..2000, time flows 10000+
local STEVEN_CHECK  = "Clean up... Register 6!"
local STEVEN_DEAD   = 1287      -- EV_SUPER_DIE

local writes = 0

--- What the cart's registor should do: MODE_DEFAULT once Steven is beaten,
--- HIDE before. nil leaves it alone.
--- s: { endgame, steven_sent, steven_dead }
function M.wanted_mode(s)
    if s.endgame then return nil end
    if s.steven_sent or s.steven_dead then return MODE_DEFAULT end
    if s.steven_dead == nil then return nil end    -- flag unreadable (a load)
    return HIDE
end

local function flag(id)
    local m = sdk.get_managed_singleton("app.solid.gamemastering.EventFlagsManager")
    if not m then return nil end
    local ok, v = pcall(function() return m:call("evFlagCheck", id) end)
    if not ok then return nil end
    return v == true
end

local function snapshot()
    local S = package.loaded["DRAP/scoops/ScoopState"]
    local L = package.loaded["DRAP/LocationLedger"]
    local function call(f, ...) if not f then return nil end local ok, v = pcall(f, ...); return ok and v or nil end
    local ledger_ok = L ~= nil and call(L.is_init) == true
    return {
        endgame = S ~= nil and call(S.is_endgame_reached) == true,
        steven_sent = ledger_ok and call(L.is_checked, STEVEN_CHECK) == true,
        steven_dead = flag(STEVEN_DEAD),
    }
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

--- Point every listed flow of the registor at NO_FLOW; true when one was written.
local function hide_flows(reg)
    local list = safe(function() return reg:get_field("GameFlowDatas") end)
    local count = list and tonumber(safe(function() return list:call("get_Count") end)) or 0
    local wrote = false
    for i = 0, count - 1 do
        local entry = safe(function() return list:call("get_Item", i) end)
        local flow = entry and tonumber(safe(function() return entry:get_field("mFlowNo") end))
        if flow and flow ~= NO_FLOW then
            if pcall(function() entry:set_field("mFlowNo", NO_FLOW) end) then wrote = true end
        end
    end
    return wrote
end

--- Apply `want` to the cart's registor; true when something was written.
local function patch_registor(reg, want)
    local ud = safe(function() return reg:get_field("mHitAreaLayoutUserData") end)
    local path = ud and safe(function() return tostring(ud:call("get_Path")) end)
    if not (path and path:find(LAYOUT_FILE, 1, true)) then return false end
    if want == HIDE then return hide_flows(reg) end
    local current = tonumber(safe(function() return reg:get_field("Mode") end))
    if current == want then return false end
    return pcall(function() reg:set_field("Mode", want) end)
end

function M.on_frame()
    if not M:should_run() then return end
    if not Shared.is_in_game() then return end
    local mode = M.wanted_mode(snapshot())
    if mode == nil then return end
    for _, reg in ipairs(registors()) do
        if patch_registor(reg, mode) then
            writes = writes + 1
            M.log(string.format("Seon's Weapon Cart layout set to %s (%d writes so far)",
                mode == MODE_DEFAULT and "load at any flow" or "not load", writes))
        end
    end
end

return M
