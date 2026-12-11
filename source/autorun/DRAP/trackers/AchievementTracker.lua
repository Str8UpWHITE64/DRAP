-- DRAP/trackers/AchievementTracker.lua
-- Turns in-game achievement pop-ups into AP location checks, and keeps
-- Steam achievements out of AP play.
--
-- ChallengeTracker polls counted SolidSave fields; achievements instead fire
-- their own event, and SolidAchievementManager.Unlock is the one point every
-- unlock passes through. Verified in game that it still fires when the Steam
-- account already owns the achievement -- an account-guarded call site would
-- have left these checks unobtainable for returning players.
--
-- Unlock is also the call that hands the achievement to Steam. Once a slot is
-- connected (or Debug Mode armed the mod) the hook skips it, so an AP run
-- earns no Steam achievements. Only Unlock itself is skipped: the game's
-- SolidStorage.setAchievement and doSetAchievement run before it and are left
-- alone, and the check is still queued as before.

local Shared = require("DRAP/Shared")
local Ledger = require("DRAP/LocationLedger")
local Activation = require("DRAP/Activation")

local M = Shared.create_module("AchievementTracker")

------------------------------------------------------------
-- Configuration
------------------------------------------------------------

local SAM_TYPE = "app.solid.SolidAchievementManager"
local CHALLENGE_ENUM = "app.solid.gamemastering.ChallengeManager.Challenge"

local UNLOCK_SIG = "Unlock(app.solid.gamemastering.ChallengeManager.Challenge, "
    .. "System.Single, "
    .. "System.Action`2<via.network.Error,via.network.achievements.Info>)"

-- Challenge enum name -> AP location name. Keyed by NAME, never by the raw
-- int: the values are resolved from the enum at load so a game patch that
-- renumbers them can't silently point a check at the wrong achievement.
local ACHIEVEMENT_LOCATIONS = {
    WelcomeToHell   = "Welcome to Hell - Visit the Willamette Parkview Mall",
    PhotoJournalist = "Photojournalist - Take your first photograph",
    -- Shooting down the Special Forces helicopter in Overtime. It has to come
    -- through here: its CheckEventFlag is 129, the same flag "See the crashed
    -- helicopter" uses, so watching the flag would fire both checks at once.
    -- GoalValue 0 makes it a one-shot rather than a counter.
    HellaCopter     = "Hella Copter - Shoot down the Special Forces Helicopter",
}

------------------------------------------------------------
-- State
------------------------------------------------------------

local by_value = {}          -- challenge int -> AP location name
local enum_done = false
local hook_installed = false
local resolve_failed = false

-- Unlock fires again for an achievement already held (Photojournalist, on
-- every photo). The hook only queues; on_frame sends each location once.
local queued = {}            -- AP location names waiting for the next frame
local sent = {}              -- AP location name -> true once the send succeeded

-- Challenge ids whose Steam unlock was skipped, logged on the next frame
-- (once per id: Photojournalist comes back on every photo).
local held_back = {}
local held_logged = {}
local held_total = 0

--- Assigned by AP_DRDR_main.lua; called with the AP location name. Returns
--- true when the check went out, so a dropped or failed send is retried on
--- the next unlock.
M.on_location_earned = nil

------------------------------------------------------------
-- Enum resolution
------------------------------------------------------------

-- Enum constants are static fields carrying their own value.
local function resolve_enum()
    local td = sdk.find_type_definition(CHALLENGE_ENUM)
    if not td then return false end
    local fields = td:get_fields()
    if not fields then return false end

    local found = 0
    for _, field in ipairs(fields) do
        local ok_name, name = pcall(field.get_name, field)
        if ok_name and name and ACHIEVEMENT_LOCATIONS[name] then
            local static = false
            pcall(function() static = field:is_static() end)
            if static then
                local value = nil
                pcall(function() value = field:get_data(nil) end)
                local v = value and (tonumber(value) or tonumber(tostring(value)))
                if v then
                    by_value[v] = ACHIEVEMENT_LOCATIONS[name]
                    found = found + 1
                    M.log(string.format("Mapped challenge %s (%d) -> %s",
                        name, v, ACHIEVEMENT_LOCATIONS[name]))
                end
            end
        end
    end

    local wanted = 0
    for _ in pairs(ACHIEVEMENT_LOCATIONS) do wanted = wanted + 1 end
    if found < wanted then
        M.log.error(string.format(
            "Only resolved %d of %d achievement challenges; the rest will never fire",
            found, wanted))
    end
    return found > 0
end

------------------------------------------------------------
-- Hook
------------------------------------------------------------

local function install_hook()
    local td = sdk.find_type_definition(SAM_TYPE)
    if not td then return false end
    local m = td:get_method(UNLOCK_SIG)
    if not m then
        M.log.error("SolidAchievementManager.Unlock not found")
        resolve_failed = true
        return false
    end

    local pending = nil
    local skipped = false
    local ok, err = pcall(sdk.hook, m,
        function(args)
            -- args[1] vmctx, args[2] this, args[3] the challenge id.
            local v = nil
            pcall(function() v = sdk.to_int64(args[3]) end)
            pending = v and tonumber(v) or nil
            skipped = false
            if Activation.is_active() then
                skipped = true
                held_back[#held_back + 1] = pending or -1
                return sdk.PreHookResult.SKIP_ORIGINAL
            end
        end,
        function(retval)
            local loc = pending and by_value[pending] or nil
            pending = nil
            if loc then queued[#queued + 1] = loc end
            if skipped then
                skipped = false
                -- Unlock reports whether the request was made; say it was.
                return sdk.to_ptr(1)
            end
            return retval
        end)

    if not ok then
        M.log.error("hook install failed: " .. tostring(err))
        resolve_failed = true
        return false
    end
    M.log("Hook on SolidAchievementManager.Unlock installed.")
    return true
end

------------------------------------------------------------
-- Public API
------------------------------------------------------------

-- The achievement types aren't loaded at script load, so setup retries on
-- frame until they are.
local function drain_queue()
    if #held_back > 0 then
        local ids = held_back
        held_back = {}
        for _, v in ipairs(ids) do
            held_total = held_total + 1
            if not held_logged[v] then
                held_logged[v] = true
                M.log(string.format("Steam achievement held back (challenge %d): AP session", v))
            end
        end
    end
    if #queued == 0 then return end
    local batch = queued
    queued = {}
    for _, loc in ipairs(batch) do
        -- The server already has it (after a reload, or a collect). Nothing
        -- to send, but the player did earn it now: record it as theirs, or
        -- a scoop that completes on it never sees it done.
        if not sent[loc] and Ledger.is_init() and Ledger.is_acked(loc) then
            Ledger.record(loc, "check")
            sent[loc] = true
        end
        if not sent[loc] and M.on_location_earned then
            M.log(string.format("Achievement unlocked -> %s", loc))
            local ok, res = pcall(M.on_location_earned, loc)
            if ok and res then sent[loc] = true end
        end
    end
end

function M.on_frame()
    drain_queue()
    if hook_installed or resolve_failed then return end
    -- The hook goes in even if no challenge maps to a location: it is
    -- also what keeps Steam achievements out of AP play.
    if not enum_done then
        if not sdk.find_type_definition(CHALLENGE_ENUM) then return end
        resolve_enum()
        enum_done = true
    end
    hook_installed = install_hook()
end

function M.is_ready() return hook_installed end

------------------------------------------------------------
-- Console
------------------------------------------------------------

_G.drap_achievements_status = function()
    M.log(string.format("hook=%s steam_block=%s held_back=%d", tostring(hook_installed),
        tostring(Activation.is_active()), held_total))
    for value, loc in pairs(by_value) do
        M.log(string.format("  challenge %d -> %s", value, loc))
    end
end

--- Another slot or seed connected: what was sent belongs to the last one.
function M.reset_world()
    sent = {}
end

return M
