-- DRAP/trackers/HandKills.lua
-- Zombies killed with bare hands, for Karate Pro and Karate Champ.
--
-- The game keeps no live count of these. The save has zombieKilledHandTotal,
-- but nothing in the game adds to it during play (there is an
-- addZombieVehicleKillNum and no hand equivalent), and in play it stayed put
-- through hand kills, an area change and a save. So this counts them itself:
-- every addZombieKillNum call (once per zombie kill, see KillTracker.lua) is
-- credited when, at that moment, the player is on foot with nothing in hand.
--
-- What the player holds and rides is read once a frame and cached, so the
-- hook itself only does Lua arithmetic. Credited kills go into the run
-- ledger in batches, so the count is per seed and survives a relaunch.

local Shared = require("DRAP/Shared")

local M = Shared.create_module("HandKills")

local SOLID_STORAGE = "app.solid.SolidStorage"
local LEDGER_SECTION = "hand_kills"

-- Writes to the ledger: at most this often while kills are coming in.
local SAVE_EVERY_S = 5
-- Kills are summed into one log line per this many seconds.
local LOG_EVERY_S = 30
-- A cached state older than this is not trusted (the frame loop stopped:
-- a load, the title screen, no slot).
local STALE_S = 1.0

------------------------------------------------------------
-- State
------------------------------------------------------------

local psm_mgr = M:add_singleton("psm", "app.solid.PlayerStatusManager")
local pm_mgr = M:add_singleton("pm", "app.solid.PlayerManager")

local bare = nil            -- cached: on foot with a free hand
local bare_at = nil         -- os.clock() of the cache
local installed = false
local install_tries = 0

local pending = 0           -- credited kills not yet in the ledger
local seen = { counted = 0, skipped = 0 }   -- since the last log line
local seen_since = nil      -- os.clock() of the first kill in `seen`
local last_save = 0
local last_log = 0
local session = { counted = 0, skipped = 0 }

------------------------------------------------------------
-- Hands
------------------------------------------------------------

--- Whether a kill with these readings is a bare-hand kill. Pure Lua.
--- @param free_hand boolean|nil PlayerInventory.IsFreeHand
--- @param ride number|nil PlayerManager.VehicleType (0 on foot)
function M.counts(free_hand, ride)
    return free_hand == true and tonumber(ride) == 0
end

local function read_bare()
    local psm = psm_mgr:get()
    local inv = psm and Shared.safe(function() return psm:get_field("PlayerInventory") end)
    local free = inv and Shared.safe(function() return inv:call("IsFreeHand") end)
    local pm = pm_mgr:get()
    local ride = pm and Shared.safe(function() return pm:get_field("<VehicleType>k__BackingField") end)
    if free == nil or ride == nil then return nil end
    return M.counts(free == true, Shared.to_int(ride))
end

------------------------------------------------------------
-- The hook
------------------------------------------------------------

--- One addZombieKillNum call. Pure Lua: runs inside the game's call.
--- @param now number os.clock()
function M.on_kill(now)
    if seen_since == nil then seen_since = now end
    local b = bare
    if bare_at == nil or (now - bare_at) > STALE_S then b = nil end
    if b == true then
        pending = pending + 1
        session.counted = session.counted + 1
        seen.counted = seen.counted + 1
    else
        session.skipped = session.skipped + 1
        seen.skipped = seen.skipped + 1
    end
end

local function install_hook()
    if installed then return end
    install_tries = install_tries + 1
    local td = sdk.find_type_definition(SOLID_STORAGE)
    local method = td and td:get_method("addZombieKillNum(System.UInt32)")
    if not method then
        if install_tries > 600 then
            installed = true
            M.log.warn("addZombieKillNum not found -- bare-hand kills are not counted")
        end
        return
    end
    -- The native address is unique in the il2cpp dump (not a folded stub);
    -- KillTracker hooks the same call.
    local ok, err = pcall(sdk.hook, method, function(args)
        pcall(M.on_kill, os.clock())
    end, nil)
    installed = true
    if ok then
        M.log("counting bare-hand kills")
    else
        M.log.warn("could not hook addZombieKillNum: " .. tostring(err))
    end
end

------------------------------------------------------------
-- Ledger
------------------------------------------------------------

local function ledger()
    local ok, L = pcall(require, "DRAP/LocationLedger")
    if ok and L and L.is_init and L.is_init() then return L end
    return nil
end

local function stored(L)
    local doc = L and L.get_section(LEDGER_SECTION)
    return type(doc) == "table" and tonumber(doc.count) or 0
end

--- Write the pending kills into the ledger. With no ledger open (debug
--- mode, or before a slot connects) they stay in memory: they count toward
--- the checks now and go into the seed when a slot connects. Memory only, so
--- a script reset or a game restart clears them.
function M.flush()
    if pending == 0 then return false end
    local L = ledger()
    if not L then return false end
    local n = pending
    pending = 0
    local total = stored(L) + n
    local ok = L.set_section(LEDGER_SECTION, { count = total }) == true
    M.log(string.format("%d bare-hand kill(s) written to the ledger (now %d)%s", n, total, ok and "" or " -- write failed"))
    return ok
end

--- A different slot or seed has connected: its count starts at zero. Whatever
--- the old slot had pending was flushed into its ledger before that closed
--- (flush), so nothing here belongs to anyone. Not called on a reconnect to
--- the same slot, nor on the first connect, where debug-mode kills carry in.
function M.reset_world()
    pending = 0
    session = { counted = 0, skipped = 0 }
    seen = { counted = 0, skipped = 0 }
    seen_since = nil
    bare = nil
    bare_at = nil
    last_save = 0
    last_log = 0
end

--- Bare-hand kills this seed, including any not yet written. With no slot
--- connected, the kills made since the script started.
function M.total()
    return stored(ledger()) + pending
end

--- Whether the count belongs to a seed (a slot is connected).
function M.connected()
    return ledger() ~= nil
end

--- The total with where it lives: the seed's, or held in memory.
function M.where(total)
    if M.connected() then return tostring(total) .. " (this seed)" end
    return tostring(total) .. " (no slot connected: kept until a restart, added to the seed on connect)"
end

------------------------------------------------------------
-- Frame
------------------------------------------------------------

function M.on_frame()
    if not installed then install_hook() end
    bare = read_bare()
    bare_at = os.clock()

    if (seen.counted + seen.skipped) > 0 and (bare_at - last_log) >= LOG_EVERY_S then
        last_log = bare_at
        local total = M.total()
        M.log(string.format("%d bare-hand kill(s) and %d other(s) in the last %ds; bare-hand"
            .. " kills this session: %d; toward the checks: %s",
            seen.counted, seen.skipped, math.floor(bare_at - (seen_since or bare_at) + 0.5),
            session.counted, M.where(total)))
        seen = { counted = 0, skipped = 0 }
        seen_since = nil
    end
    if pending > 0 and (bare_at - last_save) >= SAVE_EVERY_S then
        last_save = bare_at
        M.flush()
    end
end

------------------------------------------------------------
-- Console
------------------------------------------------------------

function M.status()
    return {
        bare_now = bare,
        total = M.total(),
        pending = pending,
        counted = session.counted,
        skipped = session.skipped,
        installed = installed,
    }
end

_G.drap_hand_kills = function()
    local s = M.status()
    print(string.format("[HandKills] hands %s; bare-hand kills toward the checks: %s; this session: %d bare-hand, %d other",
        s.bare_now == true and "free, on foot" or (s.bare_now == false and "busy or riding" or "unknown"),
        M.where(s.total), s.counted, s.skipped))
    return s
end

return M
