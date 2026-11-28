-- DRAP/effects/PsychoHostility.lua
-- Psycho Mode: survivors turn on the player once their scoop starts.
--
-- "Starts" depends on the seed. Under ScoopSanity a scoop is an item, and its
-- survivors turn once it is unlocked. Without ScoopSanity no scoop is ever an
-- item: the game starts each one on its own clock and places the survivors
-- when their area loads, so a target turns as soon as they are there to meet.
--
-- setLiveState(RAGE) is the same call the Hostile NPC Trap uses. Confirmed on
-- LIVE survivors rather than freshly spawned ones: the write holds, via the
-- NpcBaseInfo surface alone, for as long as it was watched.
--
-- Applied on a poll rather than once at unlock, because a scoop usually
-- unlocks before its survivors exist -- the engine creates their records
-- lazily on area entry. Re-checking also covers a survivor the engine calms
-- down again (JOIN, FOUND, any friendly state).
--
-- DEFECT counts as angry. The engine moves a raged survivor to DEFECT when
-- they take a hit, and rewriting RAGE over that fired the engine's
-- "turned hostile" notice on every poll, for as long as the fight lasted
-- (tester report, Psycho Mode). Rage and Defect both attack the player, so
-- either is left alone; only a friendly state gets corrected.
--
-- Covers all 48 targets, not just the ones in scoops: Bill Brenton and the
-- two Meyers have no scoop of their own. Those three are targets from the
-- moment they exist; the rest wait for their scoop to start. The dead are
-- left alone, and so is anyone delivered to the Security Room once their
-- scoop is done.

local Shared = require("DRAP/Shared")
local SharedData = require("DRAP/SharedData")

local M = Shared.create_module("PsychoHostility")
M:set_throttle(1.0)

local NPC_MANAGER_TYPE = "app.solid.gamemastering.NpcManager"
local npc_mgr = M:add_singleton("npc", NPC_MANAGER_TYPE)

-- 12, not the 11 in NpcTracker's LIVE_STATE table. 12 is what the trap uses
-- and what was measured making an NPC hostile; the enum in NpcTracker
-- disagrees and has never been exercised for this value.
local LIVE_STATE_RAGE = 12
local LIVE_STATE_DEFECT = 7
-- Delivered: walking into the Security Room, and settled in it.
local LIVE_STATE_ENTER_SAFE = 3
local LIVE_STATE_SAFE = 4

-- NpcBaseInfo hp field, read the way NpcTracker does. mLiveState is not a
-- liveness signal (a corpse keeps the state it died with), and isDead alone
-- let the poll keep writing RAGE onto a dead target.
local vital_field = nil
local vital_field_looked_up = false

local function is_dead(info)
    local dead = Shared.safe(function() return info:call("isDead") end)
    if dead == true then return true end
    if not vital_field_looked_up then
        vital_field_looked_up = true
        local td = info:get_type_definition()
        vital_field = td and td:get_field("mVitalNew") or nil
    end
    if vital_field then
        local ok, hp = pcall(vital_field.get_data, vital_field, info)
        if ok and hp ~= nil and (tonumber(hp) or 1) <= 0 then return true end
    end
    return false
end

-- Targets who must stay friendly, because something other than their own
-- rescue depends on them cooperating.
--
-- Greg opens the Paradise <-> Wonderland passage by being escorted to it, and
-- a hostile Greg can never be escorted anywhere. "Find Greg's secret passage"
-- would become uncollectable while logic still believed it reachable, and
-- progression can be placed there. He is still a kill target -- walk him to
-- the passage first, then do it.
local HOSTILITY_EXEMPT = {
    ["Greg Simpson"] = true,
}

local raged = {}   -- stype -> true, so the log stays quiet after the first

local _name_to_stype = nil

local function name_to_stype(name)
    if not _name_to_stype then
        _name_to_stype = {}
        local rows = SharedData.survivors()
        if type(rows) == "table" then
            for _, row in ipairs(rows) do
                local n = tonumber(row.item_number)
                if row.name and n and _name_to_stype[row.name] == nil then
                    _name_to_stype[row.name] = n
                end
            end
        end
    end
    return _name_to_stype[name]
end

local function psycho_on()
    local su = AP and AP.ScoopUnlocker
    if not (su and su.is_psycho_mode) then return false end
    local ok, on = pcall(su.is_psycho_mode)
    return ok and on == true
end

--- Every target that should currently be hostile.
---
--- Keyed off the shared 48-name roster, not off scoop_survivors: Bill Brenton
--- and the two Meyers arrive without a scoop of their own, so walking the
--- scoops alone left three targets permanently friendly.
---
--- A target with a scoop turns hostile once that scoop is unlocked and stays
--- that way until it resolves. A target without one has nothing to wait for.
---
--- Without ScoopSanity nothing is ever unlocked, because scoops are not items.
--- The game runs them by the clock and only makes a survivor's record when it
--- places them, so every unresolved target counts and make_hostile finds the
--- ones who are really there. Waiting for an unlock left all 45 friendly for
--- the whole run.
local function scoop_of_survivor()
    local map = {}
    for scoop_name, roster in pairs(SharedData.scoop_survivors()) do
        for _, name in ipairs(roster) do map[name] = scoop_name end
    end
    return map
end

-- Survivor scoops. A Psychopath scoop is done when the psychopath is,
-- whatever became of the hostages, and its hostages are left as they are
-- from then on.
local _survivor_scoops = nil

local function is_survivor_scoop(scoop_name)
    if not _survivor_scoops then
        _survivor_scoops = {}
        local rows = SharedData.scoops()
        if type(rows) == "table" then
            for _, s in ipairs(rows) do
                if s.name and s.category == "Survivor" then
                    _survivor_scoops[s.name] = true
                end
            end
        end
    end
    return _survivor_scoops[scoop_name] == true
end

-- Psychopath scoops that are done on a cutscene rather than on a death. The
-- captive is first met after that cutscene: Jennifer Gorman's box is left
-- behind by the raincoats, Sophie Richard is left by the convicts. Done
-- says nothing about them either, so they are treated like the people of a
-- survivor scoop.
local DONE_BEFORE_MEETING = {
    ["The Cult"] = true,
    ["The Convicts"] = true,
}

local function done_spares_only_delivered(scoop_name)
    return is_survivor_scoop(scoop_name)
        or DONE_BEFORE_MEETING[scoop_name] == true
end

--- Returns the targets (stype -> name) and, beside them, the ones whose scoop
--- is marked done (stype -> true).
---
--- A survivor scoop is done when its people are all killed or all delivered,
--- and that is remembered with the seed. Loading a save from before the kill
--- brings them back alive with the scoop still marked done, and they used to
--- be left friendly for the rest of the run. So a done survivor scoop no
--- longer rules its people out: make_hostile leaves the delivered ones be,
--- and the dead are skipped as always. The same goes for the captives of
--- The Cult and The Convicts, whose scoops are done before they can be met.
local function current_targets()
    local out = {}
    local done = {}
    local su = AP and AP.ScoopUnlocker
    local pg = AP and AP.effects and AP.effects.PsychoGoalEffects
    if not (su and pg and pg.all_targets) then return out end

    local owner = scoop_of_survivor()
    local scoops_are_items = true
    pcall(function()
        scoops_are_items = su.is_scoop_sanity_enabled() == true
    end)
    for _, name in ipairs(pg.all_targets()) do
        local scoop_name = owner[name]
        if HOSTILITY_EXEMPT[name] then goto continue end
        local active
        local scoop_done = false
        if not scoop_name then
            -- No scoop to unlock, so they are a target from the moment they
            -- exist.
            active = true
        else
            local ok = pcall(function()
                active = not scoops_are_items
                    or su.has_received_scoop(scoop_name)
                scoop_done = su.is_scoop_completed(scoop_name) == true
            end)
            if not ok then active = false end
            if scoop_done and not done_spares_only_delivered(scoop_name) then
                active = false
            end
        end
        if active then
            local stype = name_to_stype(name)
            if stype then
                out[stype] = name
                if scoop_done then done[stype] = true end
            end
        end
        ::continue::
    end
    return out, done
end

local function make_hostile(mgr, stype, name, scoop_done)
    local info = Shared.safe(function()
        return mgr:call("searchInformation", stype)
    end)
    if not info then return end

    -- Leave the dead alone: a corpse keeps the state it died with, so writing
    -- RAGE onto one achieves nothing and re-fires the hostile notice.
    if is_dead(info) then return end

    local state = tonumber(Shared.safe(function()
        return info:get_field("mLiveState")
    end))
    -- Angry either way: DEFECT is where the engine puts a raged survivor who
    -- has been shot. Only a friendly state needs correcting.
    if state == LIVE_STATE_RAGE or state == LIVE_STATE_DEFECT then return end
    -- Their scoop is done and they are in the Security Room: delivered.
    if scoop_done and (state == LIVE_STATE_ENTER_SAFE
            or state == LIVE_STATE_SAFE) then
        return
    end

    local ok = pcall(function() info:call("setLiveState", LIVE_STATE_RAGE) end)
    if ok and not raged[stype] then
        raged[stype] = true
        M.log(string.format("%s turned hostile", tostring(name)))
    end
end

function M.on_frame()
    if not M:should_run() then return end
    if not psycho_on() then return end
    if not Shared.is_in_game() then return end

    local mgr = npc_mgr:get()
    if not mgr then return end

    local targets, done = current_targets()
    for stype, name in pairs(targets) do
        make_hostile(mgr, stype, name, done[stype])
    end
end

--- Clear the "already logged" set so a new run reports afresh.
function M.reset()
    raged = {}
end

_G.drap_psycho_hostility = function()
    if not psycho_on() then
        M.log("psycho mode is off -- nobody is being made hostile")
        return
    end
    local targets = (current_targets())
    local n = 0
    for _ in pairs(targets) do n = n + 1 end
    M.log(string.format("%d live target(s) right now", n))
    local mgr = npc_mgr:get()
    for stype, name in pairs(targets) do
        local info = mgr and Shared.safe(function()
            return mgr:call("searchInformation", stype)
        end)
        local state = info and tonumber(Shared.safe(function()
            return info:get_field("mLiveState")
        end))
        M.log(string.format("  %-24s stype=%-3d state=%s%s",
            tostring(name), stype, tostring(state),
            (state == LIVE_STATE_RAGE or state == LIVE_STATE_DEFECT)
                and "  (hostile)" or ""))
    end
end

return M
