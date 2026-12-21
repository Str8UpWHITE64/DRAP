-- DRAP/trackers/HandKills.lua
-- Zombies killed with bare hands, for Karate Pro and Karate Champ.
--
-- The game keeps no live count of these. The save has zombieKilledHandTotal,
-- but nothing in the game adds to it during play (there is an
-- addZombieVehicleKillNum and no hand equivalent), and in play it stayed put
-- through hand kills, an area change and a save. So this counts them itself:
-- every addZombieKillNum call (once per zombie kill, see KillTracker.lua) is
-- credited when, at that moment, the player is on foot and either has nothing
-- in hand or the killing hit was a skill (Jump Kick, Double Lariat and the
-- like count whatever is held).
--
-- What the player holds and rides, and which attack Equipment reports, is
-- read once a frame and cached, so the hook itself only does Lua arithmetic.
-- A skill value is latched for SKILL_LATCH_S so a kill that lands just after
-- the move still sees it. The attack type values were taken from the game
-- data (AttackDataManager.AttackR1Type); no real skill has been measured yet,
-- so every kill not credited on a free hand logs the type it read. Credited kills go into the run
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
-- A skill reading stays good this long after Equipment last showed it.
local SKILL_LATCH_S = 1.5
-- Log lines for kills not credited on a free hand: queued from the hook,
-- written on the frame, at most one a frame, and never more than this many
-- in a session.
local KILL_LOG_QUEUE = 8
local KILL_LOG_MAX = 300

-- AttackR1Type names that are unarmed moves. Item swings (KNIFE, GOLFCLUB,
-- COMMON_SWING, ...) are deliberately not here.
local SKILL_R1_NAMES = {
    "PL_ATTACK_R1_JUMPKICK", "PL_ATTACK_R1_KNEEDROP", "PL_ATTACK_R1_DOUBLELARIAT",
    "PL_ATTACK_R1_TACKLE", "PL_ATTACK_R1_WALLKICK", "PL_ATTACK_R1_LANDINGKICK",
    "PL_ATTACK_R1_NECKCUTKICK", "PL_ATTACK_R1_JUMPAWAY", "PL_ATTACK_R1_KICK",
    "PL_ATTACK_R1_PUNCH",
}
local R1_TYPE = "app.solid.AttackDataManager.AttackR1Type"
local R1_FIELDS = {
    "<CurrentAttackR1Type>k__BackingField",
    "<ExecutingAttackR1Type>k__BackingField",
    "<UpperBodyAttackR1Type>k__BackingField",
}

------------------------------------------------------------
-- State
------------------------------------------------------------

local psm_mgr = M:add_singleton("psm", "app.solid.PlayerStatusManager")
local pm_mgr = M:add_singleton("pm", "app.solid.PlayerManager")

local free_c = nil          -- cached: PlayerInventory.IsFreeHand
local ride_c = nil          -- cached: PlayerManager.VehicleType
local bare_at = nil         -- os.clock() of the cache
local skill_until = 0       -- a skill attack type was read up to here
local skill_name = nil      -- which one, for the log
local r1_now = "?"          -- the attack types read this frame, for the log
local r1_skill = nil        -- value -> true, built from the enum
local r1_names = nil        -- value -> name
local kill_log = {}         -- queued log lines
local kill_logged = 0
local kill_seq = 0          -- numbers the log lines: the logger folds identical neighbours into "repeated N times"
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

--- Whether a kill with these readings counts as a by-hand kill. Pure Lua.
--- On foot, and either nothing in hand or the killing hit was a skill.
--- @param free_hand boolean|nil PlayerInventory.IsFreeHand
--- @param ride number|nil PlayerManager.VehicleType (0 on foot)
--- @param skill boolean|nil a skill attack type is latched
function M.counts(free_hand, ride, skill)
    if tonumber(ride) ~= 0 then return false end
    return free_hand == true or skill == true
end

--- Fold one frame's attack-type reading into the latch. Pure Lua.
--- A skill type (re)starts it; an attack that is neither a skill nor NONE (an
--- item swing) ends it; NONE leaves it to run out, so a kill just after the
--- move still counts.
--- @param until_t number current latch end
--- @param is_skill boolean a skill type is showing now
--- @param now number
--- @param is_other boolean|nil a non-skill, non-NONE attack type is showing
--- @return number new latch end
function M.latch(until_t, is_skill, now, is_other)
    if is_skill then return now + SKILL_LATCH_S end
    if is_other then return 0 end
    return until_t
end

--- Whether the latch still holds at `now`. Pure Lua.
function M.latched(until_t, now)
    return now < until_t
end

local function build_r1()
    if r1_skill then return end
    local td = sdk.find_type_definition(R1_TYPE)
    if not td then return end
    r1_skill, r1_names = {}, {}
    local want = {}
    for _, n in ipairs(SKILL_R1_NAMES) do want[n] = true end
    for _, fd in ipairs(td:get_fields() or {}) do
        if fd:is_static() then
            local v = Shared.to_int(fd:get_data(nil))
            if v then
                local n = fd:get_name()
                r1_names[v] = n:gsub("^PL_ATTACK_R1_", "")
                if want[n] then r1_skill[v] = true end
            end
        end
    end
end

--- Read the three attack types off the player's Equipment. Returns whether a
--- skill type is showing, and a short text of what was read.
local function read_attack()
    build_r1()
    if not r1_skill then return false, "?" end
    local pm = pm_mgr:get()
    local cond = pm and Shared.safe(function() return pm:get_field("_CurrentPlayerCondition") end)
    local eq = cond and Shared.safe(function() return cond:call("get_Equipment") end)
    if not eq then return false, "?" end
    local hit, other, parts = nil, false, {}
    for _, fname in ipairs(R1_FIELDS) do
        local v = Shared.safe(function() return eq:get_field(fname) end)
        v = Shared.to_int(v)
        local nm = v and (r1_names[v] or tostring(v)) or "?"
        parts[#parts + 1] = nm
        if v and r1_skill[v] and not hit then hit = nm
        elseif v and not r1_skill[v] and r1_names[v] ~= "NONE" then other = true end
    end
    return hit, table.concat(parts, "/"), other
end

local function read_hands()
    local psm = psm_mgr:get()
    local inv = psm and Shared.safe(function() return psm:get_field("PlayerInventory") end)
    local free = inv and Shared.safe(function() return inv:call("IsFreeHand") end)
    local pm = pm_mgr:get()
    local ride = pm and Shared.safe(function() return pm:get_field("<VehicleType>k__BackingField") end)
    if free == nil or ride == nil then return nil, nil end
    return free == true, Shared.to_int(ride)
end

------------------------------------------------------------
-- The hook
------------------------------------------------------------

--- One addZombieKillNum call. Pure Lua: runs inside the game's call.
--- @param now number os.clock()
function M.on_kill(now)
    if seen_since == nil then seen_since = now end
    local fresh = bare_at ~= nil and (now - bare_at) <= STALE_S
    local free, ride = nil, nil
    if fresh then free, ride = free_c, ride_c end
    local skill = fresh and M.latched(skill_until, now)
    local credit = fresh and M.counts(free, ride, skill)
    if credit then
        pending = pending + 1
        session.counted = session.counted + 1
        seen.counted = seen.counted + 1
    else
        session.skipped = session.skipped + 1
        seen.skipped = seen.skipped + 1
    end
    -- Every kill not credited on a free hand alone is logged (from the frame).
    if not (fresh and free == true and tonumber(ride) == 0) and #kill_log < KILL_LOG_QUEUE then
        kill_seq = kill_seq + 1
        kill_log[#kill_log + 1] = string.format("kill %s: attack type read %s%s, hand %s, ride %s (#%d)",
            credit and "credited as a skill" or "not credited", r1_now,
            skill and (" (skill " .. tostring(skill_name) .. " latched)") or "",
            free == nil and "?" or (free and "free" or "busy"), tostring(ride), kill_seq)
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
    free_c, ride_c = nil, nil
    bare_at = nil
    skill_until = 0
    skill_name = nil
    kill_log = {}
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
    free_c, ride_c = read_hands()
    bare_at = os.clock()
    local hit, text, other = read_attack()
    r1_now = text
    skill_until = M.latch(skill_until, hit ~= nil and hit ~= false, bare_at, other == true)
    if hit then skill_name = hit end
    if #kill_log > 0 then
        local line = table.remove(kill_log, 1)
        if kill_logged < KILL_LOG_MAX then
            kill_logged = kill_logged + 1
            M.log(line)
            if kill_logged == KILL_LOG_MAX then M.log("further per-kill attack lines are not logged") end
        end
    end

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
        bare_now = free_c ~= nil and M.counts(free_c, ride_c, false) or nil,
        skill_latched = M.latched(skill_until, os.clock()),
        attack_read = r1_now,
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
