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
-- scoop is done. Until then a captive of any scoop, Psychopath ones included,
-- stays hostile.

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

-- Targets who must stay friendly until something else is done, because that
-- something depends on them cooperating.
--
-- Greg opens the Paradise <-> Wonderland passage by walking Frank to it, and a
-- hostile Greg can never do that. "Mall Worker - Find the secret passageway" would become
-- uncollectable while logic still believed it reachable, and progression can
-- be placed there. Once he has shown it (EV_NPC54_GOAL) he has nothing left to
-- give and is an ordinary target.
local FLAG_GREG_PASSAGE = 1352
local HOSTILITY_EXEMPT_UNTIL = {
    ["Greg Simpson"] = FLAG_GREG_PASSAGE,
}

local EFM_TYPE = "app.solid.gamemastering.EventFlagsManager"
local efm_mgr = M:add_singleton("efm", EFM_TYPE)

local function flag_is_on(id)
    local efm = efm_mgr:get()
    if not efm then return false end
    return Shared.safe(function() return efm:call("evFlagCheck", id) end) == true
end

local function exempt(name)
    local flag = HOSTILITY_EXEMPT_UNTIL[name]
    return flag ~= nil and not flag_is_on(flag)
end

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

--- Returns the targets (stype -> name) and, beside them, the ones whose scoop
--- is marked done (stype -> true).
---
--- A scoop is done when its people are all killed or all delivered (a
--- Psychopath scoop, when the psychopath is beaten, whatever became of the
--- hostages), and that is remembered with the seed. Loading a save from before
--- the kill brings them back alive with the scoop still marked done, and the
--- captives of The Cult and The Convicts are only met after their scoop is
--- done. So a done scoop never rules its people out: make_hostile leaves the
--- delivered ones be, and the dead are skipped as always.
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
        if exempt(name) then goto continue end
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

-- ---------------------------------------------------------------------------
-- Diagnostics: what the survivors' states do, and every "DEFECTED!" notice.
--
-- A player reported the game's "DEFECTED!" notice repeating for a group of
-- captives until they changed area. Nothing here changes behaviour; it records
-- who moved a target's state and when the game queues the notice, so the next
-- report carries the cause. Both are rate limited so a repeat cannot flood the
-- log.
-- ---------------------------------------------------------------------------
local STATE_NAMES = {
    [0] = "UNKNOWN", [1] = "FOUND", [2] = "JOIN", [3] = "ENTER_SAFE",
    [4] = "SAFE", [5] = "RESTRAINT", [6] = "CONFINE", [7] = "DEFECT",
    [8] = "ESCORT", [9] = "SLEEP", [10] = "ZOMBIE", [11] = "LOST",
    [12] = "RAGE",
}

local function state_text(v)
    if v == nil then return "none" end
    return string.format("%s(%s)", STATE_NAMES[v] or "?", tostring(v))
end

local WATCH_POLL_S = 0.25      -- how often the target states are compared
local RATE_FIRST = 5           -- lines logged one by one per key, then a summary
local RATE_WINDOW_S = 30

local rate = {}                -- key -> { window_start, shown, held }

--- True when the line may be logged now. Past the first few in a window the
--- extras are only counted; the next window opens with a summary of them.
local function rate_ok(key, now, log_fn)
    local r = rate[key]
    if not r or now - r.start >= RATE_WINDOW_S then
        if r and r.held > 0 then
            log_fn(string.format("%s repeated %d more time(s) in the last %.0f s",
                key, r.held, now - r.start))
        end
        r = { start = now, shown = 0, held = 0 }
        rate[key] = r
    end
    if r.shown < RATE_FIRST then
        r.shown = r.shown + 1
        return true
    end
    r.held = r.held + 1
    return false
end

local function area_text()
    local am = Shared.safe(function()
        return sdk.get_managed_singleton("app.solid.gamemastering.AreaManager")
    end)
    local idx = am and Shared.to_int(Shared.safe(function() return am:get_field("mAreaIndex") end))
    local GL = package.loaded["DRAP/GameLog"]
    if idx and GL and GL.area_name then return GL.area_name(idx, false) end
    return tostring(idx)
end

local function psycho_progress()
    local pg = AP and AP.effects and AP.effects.PsychoGoalEffects
    if not (pg and pg.progress) then return "?", "?" end
    local ok, n, t = pcall(pg.progress)
    if ok then return n, t end
    return "?", "?"
end

local last_state = {}          -- stype -> last mLiveState seen
local last_name = {}           -- stype -> name
local drap_wrote_at = {}       -- stype -> os.clock() of DRAP's last write
local next_watch = 0
local notices_pending = 0      -- bumped inside the native hook, nothing else
local notice_watch_set = false

local function poll_states(mgr, now)
    for stype, name in pairs(last_name) do
        local info = Shared.safe(function()
            return mgr:call("searchInformation", stype)
        end)
        if not info then
            last_state[stype] = nil
        else
            local state = tonumber(Shared.safe(function()
                return info:get_field("mLiveState")
            end))
            local before = last_state[stype]
            if state ~= nil and state ~= before then
                last_state[stype] = state
                if before == nil then
                    if rate_ok("first seen " .. tostring(name), now, M.log) then
                        M.log(string.format("%s first seen in %s as %s",
                            tostring(name), area_text(), state_text(state)))
                    end
                else
                    local who = "the engine"
                    local at = drap_wrote_at[stype]
                    if at and now - at < 1.0 then who = "DRAP" end
                    local key = "state of " .. tostring(name)
                    -- Past the first few in a window, changes are only counted.
                    if rate_ok(key, now, M.log) then
                        local kills, target = psycho_progress()
                        M.log(string.format("%s: %s -> %s (by %s, %s, kills %s/%s)",
                            tostring(name), state_text(before), state_text(state), who,
                            area_text(), tostring(kills), tostring(target)))
                    end
                end
            end
        end
    end
end

--- Log each queued "DEFECTED!" notice, with who is in a hostile state at the
--- time. The hook only counts; this runs on the frame.
local function drain_notices(mgr, now)
    local n = notices_pending
    if n <= 0 then return end
    notices_pending = 0
    for _ = 1, n do
        if rate_ok("DEFECTED notice", now, M.log) then
            local parts = {}
            for stype, name in pairs(last_name) do
                local st = last_state[stype]
                if st == LIVE_STATE_RAGE or st == LIVE_STATE_DEFECT then
                    parts[#parts + 1] = string.format("%s=%s", tostring(name), STATE_NAMES[st])
                end
            end
            table.sort(parts)
            local kills, target = psycho_progress()
            M.log(string.format(
                "DEFECTED notice queued by the game (%s, kills %s/%s, goal %s); hostile targets: %s",
                area_text(), tostring(kills), tostring(target),
                (type(kills) == "number" and type(target) == "number" and kills >= target)
                    and "reached" or "not reached",
                #parts > 0 and table.concat(parts, ", ") or "none"))
        end
    end
end

local function ensure_notice_watch()
    if notice_watch_set then return end
    notice_watch_set = true
    local ME = package.loaded["DRAP/MsgEvents"]
    if not (ME and ME.watch_message) then return end
    -- Status list, text 20: "{0} DEFECTED!". The callback runs inside the
    -- native hook, so it only counts; drain_notices logs on the frame.
    pcall(ME.watch_message, "Status", 20, function()
        notices_pending = notices_pending + 1
    end)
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

    drap_wrote_at[stype] = os.clock()
    local ok = pcall(function() info:call("setLiveState", LIVE_STATE_RAGE) end)
    if ok and not raged[stype] then
        raged[stype] = true
        M.log(string.format("%s turned hostile", tostring(name)))
    end
end

--- Cheap per-quarter-second state comparison for the targets already seen.
--- Separate from on_frame because that one runs once a second, which is slower
--- than a state can flip.
function M.on_frame_watch()
    local now = os.clock()
    if now < next_watch then return end
    next_watch = now + WATCH_POLL_S
    if next(last_name) == nil then return end
    if not psycho_on() then return end
    if not Shared.is_in_game() then return end
    local mgr = npc_mgr:get()
    if not mgr then return end
    poll_states(mgr, now)
    drain_notices(mgr, now)
end

function M.on_frame()
    M.on_frame_watch()
    if not M:should_run() then return end
    if not psycho_on() then return end
    if not Shared.is_in_game() then return end

    local mgr = npc_mgr:get()
    if not mgr then return end

    ensure_notice_watch()

    local targets, done = current_targets()
    for stype, name in pairs(targets) do
        -- Note the state of every target whose record exists before DRAP
        -- touches it, so the first change is reported against its true start.
        if last_name[stype] == nil then
            local info = Shared.safe(function()
                return mgr:call("searchInformation", stype)
            end)
            if info then
                last_name[stype] = name
                local st = tonumber(Shared.safe(function()
                    return info:get_field("mLiveState")
                end))
                last_state[stype] = st
                if rate_ok("first seen " .. tostring(name), os.clock(), M.log) then
                    M.log(string.format("%s first seen in %s as %s",
                        tostring(name), area_text(), state_text(st)))
                end
            end
        end
        make_hostile(mgr, stype, name, done[stype])
    end
    drain_notices(mgr, os.clock())
end

--- Clear the "already logged" set so a new run reports afresh.
function M.reset()
    raged = {}
    last_state = {}
    last_name = {}
    drap_wrote_at = {}
    rate = {}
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
