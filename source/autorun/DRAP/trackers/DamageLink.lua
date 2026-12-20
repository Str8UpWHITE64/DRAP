-- DRAP/trackers/DamageLink.lua
-- DamageLink: share "took a hit" with the rest of the multiworld.
--
-- Protocol tag is SharedDamage, and the unit is damage_points. A point has
-- NO agreed meaning across games: Mega Man X takes ten per blip of a
-- sixteen-blip bar and caps a packet at 120, Ship of Harkinian counts 80 to
-- a heart, DK64 counts 20 to a melon slice, Dead Cells 16 to a percent,
-- Smash 64 ignores the number and takes a percent per packet. So every game
-- picks one exchange rate and holds it. Ours is Ship of Harkinian's:
-- EIGHTY POINTS ARE ONE HEALTH BLOCK (1000 HP), so a point is 12.5 HP and
-- 20 points are 250 HP. Flat: health upgrades do not rescale the rate.
--
-- A packet is capped at one block, so no single hit from the room can kill
-- Frank unless he is already down to his last block.
--
-- The first cut made a point a whole health block. That was off by eighty
-- in both directions at once: a zombie grab was a third of a point, so
-- nothing we sent ever reached another game's threshold, and another
-- player's half-heart arrived as several blocks (tester report).
--
-- SENDING is accumulated, not per hit: damage is added up and whole points
-- leave together, with the remainder carried, so nothing is lost to rounding.
--
-- DETECTION hooks HitPointController.addDamage. Its address is unique (checked
-- with investigation/sdk/check_fold.py -- a folded stub here would take the
-- game down), but it fires for EVERY damageable thing in the mall, so the hook
-- compares the receiving object against the player's own controller and does
-- nothing else. No managed calls inside the hook: it stores an integer and the
-- frame loop does the work.
--
-- RECEIVING can kill, deliberately. It goes through PlayerBuffs, which knows
-- the thing that makes this dangerous: addDamage taking HP to 0 leaves the
-- player undead -- HP<=0 with no death and no respawn, needing a restart. So
-- a lethal amount damages down to the floor and then DeathLink.kill_player
-- (the Infinity death, playerDead() as fallback). The Damage Player Trap
-- stays non-lethal; only this can kill.
--
-- THE LOOP that has to be avoided: a bounce is echoed back to its sender, and
-- damage applied on receipt goes through addDamage like any other. Two guards
-- -- Bridge ignores bounces carrying this client's uuid, and applying received
-- damage sets a flag the hook honours, so it is never rebroadcast.

local Shared = require("DRAP/Shared")

local M = Shared.create_module("DamageLink")
M:set_throttle(0.25)

local PlayerBuffs = require("DRAP/effects/PlayerBuffs")

local HPC_TYPE = "app.solid.HitPointController"
local PSM_TYPE = "app.solid.PlayerStatusManager"

-- Eighty points to a block: 1000 / 80.
local HP_PER_POINT = 12.5
-- One block per packet, whatever was sent.
local MAX_POINTS_PER_PACKET = 80

local psm_mgr = M:add_singleton("psm", PSM_TYPE)

local enabled = false
local hook_installed = false

-- The player's own HitPointController, by address. Refreshed on the frame,
-- never read inside the hook.
local player_hpc_addr = nil

-- HP taken since the last point was sent. Carried rather than reset, so a
-- string of small hits still adds up to a point.
local damage_carry = 0

-- Damage this module is applying itself. The hook skips it, or received
-- damage would be broadcast straight back out.
local applying_received = false

-- Damage from a trap that arrived over TrapLink is not this player's to
-- broadcast: every TrapLink player took the same trap, and each would send
-- the damage on to the whole room. Until this passes, hits are measured and
-- discarded rather than sent.
local mute_until = 0

-- Set by the hook when the PLAYER took a hit. The hook says WHEN and WHO;
-- how much comes from the health bar on the next frame.
--
-- addDamage's ARGUMENT IS SIGNED BUT ITS SIGN MEANS NOTHING. Measured in
-- game: addDamage(-3000) took 3000 HP, addDamage(350) took 350, and the
-- Damage Player Trap has always passed a positive 2000 and damages. The
-- magnitude is the damage whichever way it arrives.
--
-- Reading the HP delta instead of the argument was what surfaced that, and it
-- stays because it is still the better source: it is right under either sign,
-- and it reports what the player actually watched disappear rather than what
-- was requested before any clamping.
local hit_fired = false
local last_hp = nil

-- HP taken on purpose that is not a hit: the Infinity drain's ticks and the
-- Infinity death. apply_unshared books it here and the next measured drop is
-- reduced by it, so it never goes out as damage. Stale after a second.
local unshared_hp = 0
local unshared_at = 0
local UNSHARED_WINDOW = 1.0

-- Raw argument values, for the watch log only.
local watch_hits = {}

-- Log every hit as it lands. Off by default -- this is how HP_PER_POINT gets
-- set from real numbers instead of a guess, since what a zombie grab actually
-- costs is not written down anywhere.
local watching = false

------------------------------------------------------------
-- Detection
------------------------------------------------------------

local function refresh_player_hpc()
    local psm = psm_mgr:get()
    if not psm then player_hpc_addr = nil; return end
    local hpc = Shared.safe(function()
        return psm:call("get_PlayerVitalController")
    end)
    if not hpc then player_hpc_addr = nil; return end
    player_hpc_addr = Shared.safe(function() return hpc:get_address() end)
end

local function install_hook()
    if hook_installed then return end
    local td = Shared.safe(function() return sdk.find_type_definition(HPC_TYPE) end)
    local m = td and td:get_method("addDamage(System.Int32)")
    if not m then
        M.log("addDamage not found -- damage cannot be detected")
        return
    end
    local ok = pcall(function()
        sdk.hook(m, function(args)
            if applying_received then return end
            if not enabled and not watching then return end
            if not player_hpc_addr then return end
            -- args[2] is the controller the call landed on, args[3] the
            -- amount. Both read as plain integers -- no managed calls here.
            local this = sdk.to_int64(args[2])
            if this ~= player_hpc_addr then return end
            -- Signed 32-bit. Masking alone reported -1000 as 4294966296.
            local raw = sdk.to_int64(args[3]) & 0xFFFFFFFF
            if raw >= 0x80000000 then raw = raw - 0x100000000 end
            hit_fired = true
            if watching then watch_hits[#watch_hits + 1] = raw end
        end, function(retval) return retval end)
    end)
    hook_installed = ok
    M.log(ok and "watching addDamage on the player"
             or "failed to hook addDamage")
end

------------------------------------------------------------
-- Receiving
------------------------------------------------------------

--- Take damage, whatever asked for it.
---
--- Separate from apply_received so the console can force a hit while the link
--- is off. Testing the lethal path should not need a server, and a test
--- command that quietly does nothing is worse than no command.
local function take_damage(points, source)
    points = tonumber(points)
    if not points or points <= 0 then return end
    if points > MAX_POINTS_PER_PACKET then points = MAX_POINTS_PER_PACKET end

    local hp = math.floor(points * HP_PER_POINT)
    local reason = string.format("DamageLink from %s", tostring(source or "someone"))

    applying_received = true
    local outcome = "unavailable"
    pcall(function()
        outcome = PlayerBuffs.player_damage_or_kill(hp, reason)
    end)
    applying_received = false

    M.log(string.format("%s: %s point(s) = %d HP -- %s",
        reason, tostring(points), hp, tostring(outcome)))
end

--- Apply damage that arrived from the multiworld.
--- @param points number damage points, 12.5 HP each, capped per packet
--- @param source string who sent it, for the log
function M.apply_received(points, source)
    if not enabled then
        M.log("damage arrived but DamageLink is off -- ignored")
        return
    end
    take_damage(points, source)
end

------------------------------------------------------------
-- Sending
------------------------------------------------------------

--- Current HP, as the health bar has it.
local function read_hp()
    local psm = psm_mgr:get()
    if not psm then return nil end
    local v
    pcall(function() v = psm:call("getVitalNew") end)
    return tonumber(v)
end

--- Damage taken since the last frame, measured rather than taken on trust.
--- Returns 0 when HP went up or did not move.
local function drain_damage(prev_hp, cur_hp)
    local fired = hit_fired
    hit_fired = false

    local hits = watch_hits
    watch_hits = {}

    local drop = 0
    if prev_hp and cur_hp and cur_hp < prev_hp then drop = prev_hp - cur_hp end
    -- Booked HP comes off every drop, hit or not, so it is spent on the frame
    -- it lands rather than waiting to shave a later real hit.
    local skip = math.min(drop, unshared_hp)
    unshared_hp = unshared_hp - skip
    if os.clock() - unshared_at > UNSHARED_WINDOW then unshared_hp = 0 end

    local taken = 0
    if fired then taken = drop - skip end

    if watching then
        for _, raw in ipairs(hits) do
            M.log(string.format("addDamage(%d)", raw))
        end
        if fired then
            M.log(string.format("  -> HP %s -> %s, took %d (%.2f of a point)",
                tostring(prev_hp), tostring(cur_hp), taken, taken / HP_PER_POINT))
        end
    end

    if os.clock() < mute_until then
        damage_carry = 0
        return
    end

    if not enabled or taken <= 0 then return end

    damage_carry = damage_carry + taken
    local points = math.floor(damage_carry / HP_PER_POINT)
    if points <= 0 then return end
    damage_carry = damage_carry - (points * HP_PER_POINT)

    local Bridge = _G.AP and _G.AP.AP_BRIDGE
    if Bridge and Bridge.send_shared_damage then
        Bridge.send_shared_damage(points)
    end
end

------------------------------------------------------------
-- Public
------------------------------------------------------------

function M.set_enabled(on)
    enabled = (on == true)
    if enabled then
        install_hook()
    else
        -- REFramework has no unhook, so the hook stays and the flag gates it.
        hit_fired = false
        damage_carry = 0
    end
    M.log("DamageLink " .. (enabled and "on" or "off"))
end

function M.is_enabled() return enabled end

--- Another slot or seed: what the last one left half-counted must not be sent
--- as the new one's damage. The enabled flag and the hook are not touched;
--- set_enabled follows from the new slot's data.
function M.reset_world()
    hit_fired = false
    last_hp = nil
    damage_carry = 0
    mute_until = 0
    unshared_hp = 0
    unshared_at = 0
    watch_hits = {}
    applying_received = false
end

--- Do not send damage for the next `seconds`. Called as a TrapLink damage
--- trap fires.
function M.mute(seconds)
    mute_until = math.max(mute_until, os.clock() + (tonumber(seconds) or 0))
    damage_carry = 0
end

--- Run fn as damage this client deals itself and does not share: the hook
--- ignores it and the HP it takes is booked off the next measured drop.
--- @param fn function the damage call
--- @param expected_hp number HP it is expected to take
--- @return boolean true if fn ran without error
function M.apply_unshared(fn, expected_hp)
    local was = applying_received
    applying_received = true
    local ok = pcall(fn)
    applying_received = was
    local n = tonumber(expected_hp) or 0
    if ok and n > 0 then
        if os.clock() - unshared_at > UNSHARED_WINDOW then unshared_hp = 0 end
        unshared_hp = unshared_hp + n
        unshared_at = os.clock()
    end
    return ok
end

--- Send whole points as they are, outside the hit accounting. Used by the
--- Infinity drain: one block per full bar drained.
--- @return boolean true if it went out
function M.send_points(points)
    if not enabled then return false end
    local Bridge = _G.AP and _G.AP.AP_BRIDGE
    if Bridge and Bridge.send_shared_damage then
        return Bridge.send_shared_damage(points) == true
    end
    return false
end

function M.on_frame()
    if not enabled and not watching then return end
    if not M:should_run() then return end
    if not Shared.is_in_game() then return end

    refresh_player_hpc()
    install_hook()

    local cur_hp = read_hp()
    drain_damage(last_hp, cur_hp)
    last_hp = cur_hp
end

--- Testing: arm without a server, and see what is being counted.
_G.drap_damagelink = function(on)
    M.set_enabled(on ~= false)
end

--- Testing: print every hit as it lands, to size a damage point properly.
_G.drap_damagelink_watch = function(on)
    watching = (on ~= false)
    if watching then install_hook() end
    M.log("hit watch " .. (watching and "ON -- go take some damage" or "off"))
end

_G.drap_damagelink_status = function()
    local Bridge = _G.AP and _G.AP.AP_BRIDGE
    if Bridge and Bridge.get_damage_tag then
        M.log("bounce tag: " .. tostring(Bridge.get_damage_tag()))
    end
    M.log(string.format(
        "enabled=%s hooked=%s watching=%s player hpc=%s  HP=%s  carry=%d/%d to a point",
        tostring(enabled), tostring(hook_installed), tostring(watching),
        tostring(player_hpc_addr), tostring(last_hp), damage_carry, HP_PER_POINT))
end

--- Testing: take a hit as if one had arrived, with no server and without
--- having to arm the link first.
_G.drap_damagelink_take = function(points)
    take_damage(tonumber(points) or 1, "console")
end

return M
