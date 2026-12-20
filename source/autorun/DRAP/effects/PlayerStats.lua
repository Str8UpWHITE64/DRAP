-- DRAP/effects/PlayerStats.lua
-- Skill grants + stat deltas as AP items. See docs/reframework/features/player_stats.md.
--
-- State model: granted-skills set + per-stat delta amounts. apply() recomputes
-- canonical state = baseline + deltas and writes it via PSM/HitPointController.
-- Re-applies on save load (notfiyDataRead), level-up (calcPlayerLevelUp), and
-- a 1Hz drift watchdog. Persistence: per-slot/seed JSON.

local M = {}

local Shared = require("DRAP/Shared")
local Ledger = require("DRAP/LocationLedger")
local Activation = require("DRAP/Activation")
local log = Shared.create_logger("PlayerStats")

------------------------------------------------------------
-- Baseline values (Frank at L1, captured from PlayerLvUpUserData)
------------------------------------------------------------

local BASELINE = {
    hp_max       = 4000,
    attack_pct   = 100,
    throw_power  = 100,
    run_level    = 1,
    item_buff    = 4,
    speed_mul    = 1.0,
}

-- Vanilla LevelSpeedMax baseline at speed_mul=1.0
local SPEED_TABLE_BASE = { 1.2, 1.3, 1.4 }

------------------------------------------------------------
-- Skill bit ↔ name mapping (in-game display names)
------------------------------------------------------------

local SKILL_BY_NAME = {
    ["Jump Kick"]        = 0,
    ["Zombie Ride"]      = 1,
    ["Kick Back"]        = 2,
    ["Power Push"]       = 3,
    ["Judo Throw"]       = 4,
    ["Knee Drop"]        = 5,
    ["Lift Up"]          = 6,
    ["Wall Kick"]        = 7,
    ["Face Crusher"]     = 8,
    ["Football Tackle"]  = 9,
    ["Giant Swing"]      = 10,
    ["Hammer Throw"]     = 11,
    ["Neck Twist"]       = 12,
    ["Roundhouse Kick"]  = 13,
    ["Disembowel"]       = 14,
    ["Somersault Kick"]  = 15,
    ["Flying Dodge"]     = 16,
    ["Double Lariat"]    = 17,
    ["Karate Chop"]      = 18,
    ["Zombie Walk"]      = 19,
    ["Suplex"]           = 20,
}

-- Stat-item name -> (delta-key, magnitude)
local STAT_DELTA_BY_NAME = {
    ["Progressive Health Upgrade"]    = { key = "hp_max",      mag = 1000 },
    ["Progressive Attack Upgrade"]    = { key = "attack_pct",  mag = 25 },
    ["Progressive Throw Upgrade"]     = { key = "throw_power", mag = 25 },
    ["Progressive Item Slot Upgrade"] = { key = "item_buff",   mag = 1 },
    ["Progressive Run Level Upgrade"] = { key = "run_level",   mag = 1 },
    ["Progressive Speed Upgrade"]     = { key = "speed_mul",   mag = 0.05 },
}

------------------------------------------------------------
-- Module state
------------------------------------------------------------

-- Keyed by skill name to dodge a Lua VM "invalid key to 'next'" issue with
-- integer-key 0 in _G-stored tables. See docs/.../player_stats.md.
local granted_skills = {}  -- { [skill_name] = true }
local stat_deltas = {
    hp_max = 0, attack_pct = 0, throw_power = 0,
    run_level = 0, item_buff = 0, speed_mul = 0,
}

local progression_mode = "vanilla_only"  -- "vanilla_only" | "replace" | "extra_buffs_only"
-- Vanilla until a slot connect says otherwise. "replace" writes baseline
-- plus deltas, and with no items received that is Frank pinned to level 1
-- -- health, stats and skills all clamped for someone playing unmodded.
local save_filename = nil
local hooks_installed = false

------------------------------------------------------------
-- Helpers
------------------------------------------------------------

local function _psm() return sdk.get_managed_singleton("app.solid.PlayerStatusManager") end

local function _hpc()
    local psm = _psm()
    if not psm then return nil end
    local hpc
    pcall(function() hpc = psm:call("get_PlayerVitalController") end)
    return hpc
end

local function _player_condition()
    local pm = sdk.get_managed_singleton("app.solid.PlayerManager")
    if not pm then return nil end
    local cond
    pcall(function() cond = pm:call("get_CurrentPlayerCondition") end)
    return cond
end

local function _set_speed_table(values)
    local cond = _player_condition()
    if not cond then return false end
    local pvs
    pcall(function() pvs = cond:get_field("<PlayerSetting>k__BackingField") end)
    if not pvs then return false end
    local ms
    pcall(function() ms = pvs:get_field("MoveSetting") end)
    if not ms then return false end
    local list
    pcall(function() list = ms:get_field("LevelSpeedMax") end)
    if not list then return false end
    for i, v in ipairs(values) do
        pcall(function() list:call("set_Item", i - 1, v) end)
    end
    return true
end

------------------------------------------------------------
-- Canonical-state application
------------------------------------------------------------

-- God-mode run-level override (debug): acceleration (how fast top speed is
-- reached), distinct from the speed cap PlayerBuffs pins. nil = off. Routed
-- through _target_values so normal enforcement keeps it asserted in connected
-- sessions; PlayerBuffs' god tick re-calls this for vanilla_only sessions
-- where stat enforcement doesn't run.
local god_run_level = nil

-- Defined below; declared here so set_god_run_level resolves the local.
local _target_values

function M.set_god_run_level(level)
    god_run_level = tonumber(level)
    local psm = _psm()
    if not psm then return end
    if god_run_level then
        pcall(function() psm:call("setPlayerRunLevel", god_run_level) end)
    else
        if progression_mode == "extra_buffs_only" then
            M.apply()   -- target needs the engine base, which only apply() reads
            return
        end
        local t = _target_values()
        pcall(function() psm:call("setPlayerRunLevel", t.run_level) end)
    end
end

-- Temporary attack override, owned here so apply() cannot undo it. A trap
-- that wrote setPlayerAttackPercent directly would be cancelled silently by
-- the next save, load or level-up, since apply() is idempotent and hook-driven.
-- PlayerBuffs owns the timer; this only owns the value.
local attack_override = nil
-- Berserker Mode and Skipped Arm Day can overlap, so each holds its own entry
-- and the newest one wins. attack_override is the value in force.
local attack_overrides = {}
-- Engine attack% captured when an override is applied while apply() is NOT
-- running the show. Only used on that path -- see set_attack_override.
-- Knockback is kept alongside, since the engine's own need not follow the
-- formula _write_attack uses.
local attack_override_saved = nil
local attack_override_saved_kb = nil

-- Speed trap multiplier on top of the upgraded table, owned here for the same
-- reason: apply() rewrites LevelSpeedMax, so an upgrade landing mid-trap used
-- to end the trap and the restore then put back a table without the upgrade.
local speed_factor = nil
-- LevelSpeedMax as it was when the factor went on, for the paths where apply()
-- does not write the table.
local speed_factor_saved = nil

-- Spitter Only floors melee for the whole run. Kept separate from
-- attack_override so the two compose: the Skipped Arm Day Trap can still
-- override on top, and when that trap expires apply() recomputes back down to
-- this floor instead of handing the player a working punch.
local melee_floor = nil

-- Compute target value for each stat (base + delta). `base` is the L1
-- BASELINE in replace mode; in extra_buffs_only it is the engine's own value
-- with our previous deltas taken back out (see _ebo_bases).
_target_values = function(base)
    base = base or BASELINE
    return {
        hp_max      = base.hp_max      + stat_deltas.hp_max,
        attack_pct  = attack_override or melee_floor
                      or (base.attack_pct + stat_deltas.attack_pct),
        throw_power = base.throw_power + stat_deltas.throw_power,
        run_level   = god_run_level
                      or (base.run_level + stat_deltas.run_level),
        item_buff   = base.item_buff   + stat_deltas.item_buff,
        speed_mul   = BASELINE.speed_mul   + stat_deltas.speed_mul,
    }
end

------------------------------------------------------------
-- extra_buffs_only: engine values are the base, AP deltas ride on top
------------------------------------------------------------
-- The engine saves whatever we wrote, so a stored value cannot tell "engine
-- gain" from "our delta". For every stat we remember what we last wrote and
-- the engine base it was built from. If the engine still holds exactly what we
-- wrote, the base is the remembered one; if it holds anything else (a level-up,
-- an older save loaded, another writer) that value IS the new engine base.
-- Repeated apply() calls therefore never stack the deltas. Both maps are
-- persisted with the player_stats section so a reload recognises its own writes.
local ebo_written = {}   -- { [stat] = value we last wrote }
local ebo_base    = {}   -- { [stat] = engine base that value was built from }

local EBO_FIELD = {
    hp_max = "PlayerVitalMax", attack_pct = "PlayerAttackPercent",
    throw_power = "PlayerThrowPower", run_level = "PlayerRunLevel",
    item_buff = "PlayerItemBuffMax", buttobi = "PlayerButtobiPercent",
}
local EBO_SETTER = {
    hp_max = "setPlayerVitalMax", attack_pct = "setPlayerAttackPercent",
    throw_power = "setPlayerThrowPower", run_level = "setPlayerRunLevel",
    item_buff = "setPlayerItemBuffMax", buttobi = "setPlayerButtobiPercent",
}

local function _read_field(psm, name)
    local v
    pcall(function() v = psm:get_field(name) end)
    return tonumber(v)
end

local function _ebo_base_of(k, cur)
    if cur == nil then return nil end
    local w = ebo_written[k]
    if w ~= nil and ebo_base[k] ~= nil and math.abs(cur - w) < 0.5 then
        return ebo_base[k]
    end
    return cur
end

-- Engine base for each stat (second return: the raw bases, nil where the
-- field could not be read). An unreadable stat falls back to the L1 baseline
-- for the target only and is not written.
local function _ebo_bases(psm)
    local b = {}
    for k, f in pairs(EBO_FIELD) do
        b[k] = _ebo_base_of(k, _read_field(psm, f))
    end
    local out = {
        hp_max      = b.hp_max      or BASELINE.hp_max,
        attack_pct  = b.attack_pct  or BASELINE.attack_pct,
        throw_power = b.throw_power or BASELINE.throw_power,
        run_level   = b.run_level   or BASELINE.run_level,
        item_buff   = b.item_buff   or BASELINE.item_buff,
    }
    return out, b
end

-- Build the bitfield. Iterates SKILL_BY_NAME (string keys) rather than
-- granted_skills directly to dodge pairs() issues with integer-key 0.
local function _skill_bitfield()
    local bits = 0
    for name, idx in pairs(SKILL_BY_NAME) do
        if granted_skills[name] then bits = bits | (1 << idx) end
    end
    return bits
end

--- Diagnostic: override, computed target, and what the engine actually holds.
--- Reports all three because a write that reports success proves nothing here.
_G.drap_stats_attack = function()
    local psm = _psm()
    local engine
    if psm then
        pcall(function() engine = psm:get_field("PlayerAttackPercent") end)
    end
    local t = _target_values()
    log(string.format(
        "attack override=%s  floor=%s  target=%s  engine=%s  active=%s  mode=%s",
        tostring(attack_override), tostring(melee_floor),
        tostring(t.attack_pct), tostring(engine),
        tostring(Activation.is_active()), tostring(progression_mode)))
end

--- True when apply() actually writes. In vanilla_only, or with no slot
--- connected, DRAP deliberately leaves the player's stats alone -- apply()
--- returns early and would otherwise drag a 250% attack back down to baseline.
local function _stats_managed()
    return Activation.is_active() and progression_mode ~= "vanilla_only"
end

--- Write attack% and its paired knockback straight to the engine.
local function _write_attack(pct)
    local psm = _psm()
    if not psm then return false end
    local kb = math.floor(100 + 0.8 * (pct - 100) + 0.5)
    pcall(function() psm:call("setPlayerAttackPercent", pct) end)
    pcall(function() psm:call("setPlayerButtobiPercent", kb) end)
    return true
end

--- Force attack percent until cleared. Used by the Skipped Arm Day Trap.
---
--- Two paths, because apply() does not always run. When DRAP is managing stats
--- the override goes through _target_values so a save, load or level-up cannot
--- silently cancel it. When it is NOT managing them -- vanilla_only, or no
--- slot connected -- apply() returns early and the override would do nothing,
--- so the value is written directly and the engine's own is remembered for the
--- restore. A trap that quietly does nothing in one progression mode is worse
--- than one that is a little less tidy.
function M.set_attack_override(pct, owner)
    owner = owner or "trap"
    for i = #attack_overrides, 1, -1 do
        if attack_overrides[i].owner == owner then table.remove(attack_overrides, i) end
    end
    table.insert(attack_overrides, { owner = owner, pct = tonumber(pct) })
    attack_override = tonumber(pct)
    if _stats_managed() then
        attack_override_saved, attack_override_saved_kb = nil, nil
        M.apply()
        return
    end
    local psm = _psm()
    if psm and attack_override_saved == nil then
        local cur, kb
        pcall(function() cur = psm:get_field("PlayerAttackPercent") end)
        pcall(function() kb = psm:get_field("PlayerButtobiPercent") end)
        attack_override_saved = tonumber(cur)
        attack_override_saved_kb = tonumber(kb)
    end
    _write_attack(attack_override)
end

--- Unmanaged path only: a level-up or load inside the window writes the
--- engine's own attack over the override. That value is the new un-buffed
--- one, so take it as what to restore, then put the override back.
local function _resync_unmanaged_override()
    if attack_override == nil or attack_override_saved == nil then return end
    if _stats_managed() then return end
    local psm = _psm()
    if not psm then return end
    local cur, kb
    pcall(function() cur = psm:get_field("PlayerAttackPercent") end)
    pcall(function() kb = psm:get_field("PlayerButtobiPercent") end)
    cur = tonumber(cur)
    if cur == nil or cur == attack_override then return end
    attack_override_saved = cur
    attack_override_saved_kb = tonumber(kb)
    _write_attack(attack_override)
end

--- Floor melee for the rest of the run. Spitter Only, not a trap: there is
--- no timer and nothing clears it.
function M.set_melee_floor(pct)
    melee_floor = tonumber(pct)
    if _stats_managed() then
        M.apply()
        return
    end
    _write_attack(attack_override or melee_floor)
end

--- Drop the override and put attack back.
---
--- On the managed path this recomputes from baseline plus upgrades rather than
--- restoring a remembered number, so levelling up mid-trap gives the correct
--- value back. On the unmanaged path there is nothing to recompute from, so
--- the engine's own value is restored instead, re-taken at any level-up or
--- load inside the window.
function M.clear_attack_override(owner)
    owner = owner or "trap"
    for i = #attack_overrides, 1, -1 do
        if attack_overrides[i].owner == owner then table.remove(attack_overrides, i) end
    end
    local top = attack_overrides[#attack_overrides]
    if top then
        -- Another override is still running: hand over to it.
        attack_override = top.pct
        if _stats_managed() then M.apply() else _write_attack(attack_override) end
        return
    end
    attack_override = nil
    local saved, saved_kb = attack_override_saved, attack_override_saved_kb
    attack_override_saved, attack_override_saved_kb = nil, nil
    if _stats_managed() then
        M.apply()
        return
    end
    if melee_floor then
        _write_attack(melee_floor)
        return
    end
    if saved then
        _write_attack(saved)
        local psm = _psm()
        if psm and saved_kb then
            pcall(function() psm:call("setPlayerButtobiPercent", saved_kb) end)
        end
    end
end

-- Skills the engine already granted plus ours. Never clears a bit.
local function _write_skills_additive(psm, cur_bits)
    cur_bits = cur_bits or 0
    local bits = cur_bits | _skill_bitfield()
    if bits == cur_bits then return end
    pcall(function() psm:call("setPlayerSkill", bits) end)
    pcall(function() psm:call("set_PlayerSkillBits", bits) end)
    pcall(function() psm:set_field("PlayerSkill", bits) end)
end

local function _write_speed_table(t)
    local scaled = {}
    local factor = speed_factor or 1
    for i, v in ipairs(SPEED_TABLE_BASE) do scaled[i] = v * t.speed_mul * factor end
    _set_speed_table(scaled)
end

-- True when apply() writes LevelSpeedMax itself.
local function _apply_writes_speed()
    if not _stats_managed() then return false end
    return progression_mode == "replace" or stat_deltas.speed_mul ~= 0
end

local function _read_speed_table()
    local cond = _player_condition()
    if not cond then return nil end
    local list
    pcall(function()
        list = cond:get_field("<PlayerSetting>k__BackingField")
            :get_field("MoveSetting"):get_field("LevelSpeedMax")
    end)
    if not list then return nil end
    local out = {}
    for i = 1, #SPEED_TABLE_BASE do
        local v
        pcall(function() v = list:call("get_Item", i - 1) end)
        out[i] = tonumber(v)
        if not out[i] then return nil end
    end
    return out
end

--- Scale run speed until cleared. Used by Skipped Leg Day and Cardio.
---
--- When apply() owns the table the factor rides on top of baseline plus
--- upgrades, so an upgrade or level-up mid-trap keeps both. Otherwise the
--- current table is scaled and the capture is put back on clear.
function M.set_speed_factor(f)
    f = tonumber(f) or 1
    if speed_factor_saved == nil then speed_factor_saved = _read_speed_table() end
    speed_factor = f
    if _apply_writes_speed() then
        M.apply()
        return
    end
    local base = speed_factor_saved or SPEED_TABLE_BASE
    local scaled = {}
    for i, v in ipairs(base) do scaled[i] = v * f end
    _set_speed_table(scaled)
end

function M.clear_speed_factor()
    speed_factor = nil
    local saved = speed_factor_saved
    speed_factor_saved = nil
    if _apply_writes_speed() then
        M.apply()
        return
    end
    _set_speed_table(saved or SPEED_TABLE_BASE)
end

-- extra_buffs_only: engine base + AP deltas, written only where it differs.
-- Returns true when the remembered write/base maps changed (caller persists).
local function _apply_extra(psm, hpc)
    local bases, raw = _ebo_bases(psm)
    local t = _target_values(bases)

    local want = {
        hp_max = t.hp_max, attack_pct = t.attack_pct,
        throw_power = t.throw_power, run_level = t.run_level,
        item_buff = t.item_buff,
    }
    -- Knockback follows attack: the engine's own value plus 0.8 of our gain.
    local butt_base = raw.buttobi
    if butt_base == nil then
        butt_base = math.floor(100 + 0.8 * (bases.attack_pct - 100) + 0.5)
    end
    want.buttobi = math.floor(butt_base + 0.8 * (t.attack_pct - bases.attack_pct) + 0.5)
    local base_of = {
        hp_max = bases.hp_max, attack_pct = bases.attack_pct,
        throw_power = bases.throw_power, run_level = bases.run_level,
        item_buff = bases.item_buff, buttobi = butt_base,
    }

    local changed = false
    for k, v in pairs(want) do
        if raw[k] ~= nil then
            local cur = _read_field(psm, EBO_FIELD[k])
            if cur ~= v then
                pcall(function() psm:call(EBO_SETTER[k], v) end)
            end
            if ebo_written[k] ~= v or ebo_base[k] ~= base_of[k] then changed = true end
            ebo_written[k] = v
            ebo_base[k] = base_of[k]
        end
    end
    if hpc and raw.hp_max ~= nil then
        pcall(function() hpc:call("set_DefaultHitPoint", want.hp_max) end)
    end

    if stat_deltas.speed_mul ~= 0 or speed_factor then _write_speed_table(t) end

    -- Skills: the engine's stay, ours are added.
    _write_skills_additive(psm, _read_field(psm, "PlayerSkill"))
    return changed
end

-- Hand the engine its own base back (our deltas taken out) so a level-up
-- computes from clean values whether it sets or adds. apply() re-adds ours.
local function _ebo_strip(psm)
    for k, f in pairs(EBO_FIELD) do
        local cur = _read_field(psm, f)
        local base = _ebo_base_of(k, cur)
        if cur ~= nil and base ~= nil and base ~= cur then
            pcall(function() psm:call(EBO_SETTER[k], base) end)
        end
        if base ~= nil then
            ebo_written[k] = base
            ebo_base[k] = base
        end
    end
end

-- Write canonical DRAP state into the engine. Idempotent -- call any time.
--
-- Current HP is never refilled. It only rises by however much max HP rose
-- (and is clamped to a lowered max), so a door, a save load or a grant cannot
-- heal Frank -- the Infinity drain relies on that.
function M.apply()
    -- Both callers are sdk.hooks, which fire whether or not the frame loop
    -- is gated, and load_save() can restore a mode from an earlier run.
    if not Activation.is_active() then return end
    if progression_mode == "vanilla_only" then
        -- Nothing to manage, but the floor still has to hold: a save, load or
        -- level-up would otherwise hand melee back.
        if melee_floor then _write_attack(attack_override or melee_floor) end
        return
    end

    local psm = _psm()
    local hpc = _hpc()
    if not psm then return end

    local old_max = _read_field(psm, "PlayerVitalMax")
    local old_cur
    pcall(function() old_cur = tonumber(psm:call("getVitalNew")) end)

    local new_max
    local changed = false
    if progression_mode == "extra_buffs_only" then
        changed = _apply_extra(psm, hpc)
        new_max = ebo_written.hp_max
    else
        local t = _target_values()
        new_max = t.hp_max

        -- Max HP only; current HP is settled below.
        if hpc then
            pcall(function() hpc:call("set_DefaultHitPoint", t.hp_max) end)
        end
        pcall(function() psm:call("setPlayerVitalMax", t.hp_max) end)

        -- Attack% + paired Buttobi (KB = 100 + 0.8 * (atk-100))
        local kb = math.floor(100 + 0.8 * (t.attack_pct - 100) + 0.5)
        pcall(function() psm:call("setPlayerAttackPercent", t.attack_pct) end)
        pcall(function() psm:call("setPlayerButtobiPercent", kb) end)

        -- Throw, run, item buff
        pcall(function() psm:call("setPlayerThrowPower", t.throw_power) end)
        pcall(function() psm:call("setPlayerRunLevel", t.run_level) end)
        pcall(function() psm:call("setPlayerItemBuffMax", t.item_buff) end)

        -- Speed multiplier scales the LevelSpeedMax table
        _write_speed_table(t)

        -- Skill bitfield -- write to all three engine storage paths (field,
        -- setter method, property setter). Clear-then-write defends against
        -- any setter that's accidentally OR-style. See player_stats.md.
        local target_bits = _skill_bitfield()
        pcall(function() psm:call("setPlayerSkill", 0) end)
        pcall(function() psm:call("setPlayerSkill", target_bits) end)
        pcall(function() psm:call("set_PlayerSkillBits", 0) end)
        pcall(function() psm:call("set_PlayerSkillBits", target_bits) end)
        pcall(function() psm:set_field("PlayerSkill", target_bits) end)
    end

    -- Refresh UI
    pcall(function() psm:set_field("<LevelUpdated>k__BackingField", true) end)
    pcall(function() psm:call("applyPlayerValue") end)

    -- Current HP: what Frank had, plus the max-HP increase, clamped to max.
    if old_cur ~= nil and old_cur > 0 and new_max ~= nil then
        local want_cur = old_cur
        if old_max ~= nil and new_max > old_max then
            want_cur = want_cur + (new_max - old_max)
        end
        if want_cur > new_max then want_cur = new_max end
        local now
        pcall(function() now = tonumber(psm:call("getVitalNew")) end)
        if now ~= want_cur then
            if hpc then pcall(function() hpc:call("set_CurrentHitPoint", want_cur) end) end
            pcall(function() psm:set_field("_PlayerVitalNew", want_cur) end)
        end
    end

    if changed then M.save_state() end
end

-- Reset to vanilla L1 baseline (clears all deltas + skills)
--- Another slot or seed connected: drop the last one's skills and stat
--- deltas. Nothing is written to the player here; the new slot's load and
--- replay apply its own.
function M.reset_world()
    granted_skills = {}
    for k, _ in pairs(stat_deltas) do stat_deltas[k] = 0 end
    save_filename = nil
end

function M.reset_to_baseline()
    granted_skills = {}
    for k, _ in pairs(stat_deltas) do stat_deltas[k] = 0 end
    M.apply()
    log("Reset to L1 baseline")
end

------------------------------------------------------------
-- Public grant API
------------------------------------------------------------

-- Grant a skill by display name (e.g. "Jump Kick"). Idempotent.
function M.grant_skill(name)
    if SKILL_BY_NAME[name] == nil then
        log("Unknown skill: '" .. tostring(name) .. "'")
        return false
    end
    if granted_skills[name] then return false end
    granted_skills[name] = true
    M.apply()
    M.save_state()
    log("Granted skill: " .. name)
    return true
end

function M.revoke_skill(name)
    if SKILL_BY_NAME[name] == nil then return false end
    if not granted_skills[name] then return false end
    granted_skills[name] = nil
    M.apply()
    M.save_state()
    log("Revoked skill: " .. name)
    return true
end

-- Grant a stat upgrade by item name (e.g. "Progressive Health Upgrade").
-- Adds the magnitude to the appropriate delta and re-applies.
function M.grant_stat(name)
    local entry = STAT_DELTA_BY_NAME[name]
    if not entry then
        log("Unknown stat item: '" .. tostring(name) .. "'")
        return false
    end
    stat_deltas[entry.key] = (stat_deltas[entry.key] or 0) + entry.mag
    M.apply()
    M.save_state()
    log(string.format("Granted '%s' (+%s to %s, total delta=%s)",
        name, tostring(entry.mag), entry.key, tostring(stat_deltas[entry.key])))
    return true
end

-- Generic dispatcher -- accepts any AP item name we handle.
function M.grant_item(name)
    if SKILL_BY_NAME[name] ~= nil then return M.grant_skill(name) end
    if STAT_DELTA_BY_NAME[name] ~= nil then return M.grant_stat(name) end
    return false
end

function M.is_handled_item(name)
    return SKILL_BY_NAME[name] ~= nil or STAT_DELTA_BY_NAME[name] ~= nil
end

------------------------------------------------------------
-- Configuration
------------------------------------------------------------

function M.set_progression_mode(mode)
    if mode ~= "vanilla_only" and mode ~= "replace" and mode ~= "extra_buffs_only" then
        log("Invalid progression mode: " .. tostring(mode))
        return
    end
    progression_mode = mode
    log("Progression mode: " .. mode)
end

function M.get_progression_mode() return progression_mode end

------------------------------------------------------------
-- Persistence (per-slot/seed JSON, same pattern as ScoopUnlocker)
------------------------------------------------------------

function M.set_save_filename(slot, seed)
    -- Sanitized like the Bridge stores: unsanitized slot/seed with reserved
    -- characters made json.dump_file fail silently every save.
    save_filename = string.format(
        "./AP_DRDR_Scoops/DRAP_player_stats_%s_%s.json",
        Ledger.file_key(slot or "0", seed or "0", Shared.sanitize_token),
        Ledger.seed_key(slot or "0", seed or "0", Shared.sanitize_token))
    log("Save filename: " .. save_filename)
end

function M.save_state()
    if not save_filename then return false end
    local skill_names = {}
    for name in pairs(granted_skills) do
        table.insert(skill_names, name)
    end
    table.sort(skill_names)   -- deterministic order on disk
    local data = {
        granted_skills = skill_names,
        stat_deltas    = stat_deltas,
        progression    = progression_mode,
        ebo_written    = ebo_written,
        ebo_base       = ebo_base,
    }
    -- Run ledger is the primary store; legacy standalone file is only a
    -- pre-connect fallback.
    if Ledger.is_init() then
        return Ledger.set_section("player_stats", data)
    end
    local ok = pcall(json.dump_file, save_filename, data)
    return ok
end

function M.load_save()
    -- Prefer the run ledger; fall back to (and migrate from) the legacy
    -- standalone file for seeds saved by older versions.
    local data = Ledger.is_init() and Ledger.get_section("player_stats") or nil
    local from_legacy = false
    if not data and save_filename then
        data = Shared.load_json_if_exists(save_filename)
        from_legacy = data ~= nil
    end
    if not data then
        log("No existing PlayerStats state (ledger or legacy file)")
        return false
    end
    if from_legacy and Ledger.is_init() then
        Ledger.set_section("player_stats", data)
        log("Migrated PlayerStats state into the run ledger")
    end

    -- Skills load idempotently (set semantics, replays are no-ops).
    local new_granted = {}
    local skill_count = 0
    if type(data.granted_skills) == "table" then
        for _, name in ipairs(data.granted_skills) do
            if SKILL_BY_NAME[name] ~= nil and not new_granted[name] then
                new_granted[name] = true
                skill_count = skill_count + 1
            end
        end
    end
    granted_skills = new_granted

    -- stat_deltas are NOT loaded -- the bridge replay rebuilds them fresh
    -- from AP-received items. Loading + replaying would double-count
    -- because the bridge resets RECEIVED_ITEMS on every connect.
    -- See docs/.../player_stats.md.
    for k, _ in pairs(stat_deltas) do stat_deltas[k] = 0 end

    if type(data.progression) == "string" then
        progression_mode = data.progression
    end

    -- What we last wrote on top of the engine's values (extra_buffs_only), so
    -- the first apply() after a reload takes our own deltas back out.
    ebo_written, ebo_base = {}, {}
    if type(data.ebo_written) == "table" and type(data.ebo_base) == "table" then
        for k in pairs(EBO_FIELD) do
            local w, b = tonumber(data.ebo_written[k]), tonumber(data.ebo_base[k])
            if w ~= nil and b ~= nil then
                ebo_written[k] = w
                ebo_base[k] = b
            end
        end
    end

    log(string.format("Loaded state: %d skills granted (deltas reset for rebuild), mode=%s",
        skill_count, tostring(progression_mode)))
    M.apply()
    return true
end

------------------------------------------------------------
-- Hooks: re-apply DRAP state after engine writes
------------------------------------------------------------

local function _capture_engine_values()
    local psm = _psm()
    if not psm then return nil end
    local function fld(n)
        local v
        pcall(function() v = psm:get_field(n) end)
        return tonumber(v) or 0
    end
    return {
        hp_max     = fld("PlayerVitalMax"),
        attack_pct = fld("PlayerAttackPercent"),
        throw      = fld("PlayerThrowPower"),
        run_level  = fld("PlayerRunLevel"),
        item_buff  = fld("PlayerItemBuffMax"),
        skill_bits = fld("PlayerSkill"),
        level      = fld("PlayerLevel"),
    }
end

-- Diff and log any field whose value is different post-vanilla-write than the
-- DRAP canonical target. Each diff line: "Engine tried X, DRAP held Y".
local function _log_vanilla_overrides(pre, post)
    if not pre or not post then return end
    local t = _target_values()
    local target_skill_bits = _skill_bitfield()
    local lines = {}

    if post.level ~= pre.level then
        table.insert(lines, string.format("Level: %d -> %d (engine)", pre.level, post.level))
    end
    if post.hp_max ~= pre.hp_max and post.hp_max ~= t.hp_max then
        table.insert(lines, string.format(
            "  Engine set HP=%d, DRAP overriding to %d", post.hp_max, t.hp_max))
    end
    if post.attack_pct ~= pre.attack_pct and post.attack_pct ~= t.attack_pct then
        table.insert(lines, string.format(
            "  Engine set Attack=%d%%, DRAP overriding to %d%%",
            post.attack_pct, t.attack_pct))
    end
    if post.throw ~= pre.throw and post.throw ~= t.throw_power then
        table.insert(lines, string.format(
            "  Engine set Throw=%d, DRAP overriding to %d", post.throw, t.throw_power))
    end
    if post.run_level ~= pre.run_level and post.run_level ~= t.run_level then
        table.insert(lines, string.format(
            "  Engine set RunLevel=%d, DRAP overriding to %d",
            post.run_level, t.run_level))
    end
    if post.item_buff ~= pre.item_buff and post.item_buff ~= t.item_buff then
        table.insert(lines, string.format(
            "  Engine set ItemBuff=%d, DRAP overriding to %d",
            post.item_buff, t.item_buff))
    end
    if post.skill_bits ~= pre.skill_bits and post.skill_bits ~= target_skill_bits then
        table.insert(lines, string.format(
            "  Engine set Skills=0x%08X, DRAP overriding to 0x%08X",
            post.skill_bits, target_skill_bits))
    end
    if #lines > 0 then
        log("--- LEVEL-UP DETECTED (replace mode) ---")
        for _, ln in ipairs(lines) do log(ln) end
    end
end

local function _install_hooks()
    if hooks_installed then return end
    local td = sdk.find_type_definition("app.solid.PlayerStatusManager")
    if not td then return end

    -- Save load -> re-apply DRAP state
    local m_read = td:get_method("notfiyDataRead")
    if m_read then
        sdk.hook(m_read,
            function() end,
            function(retval)
                -- Below the guard, or a vanilla run claims to be reapplying
                -- state it never touches.
                if Activation.is_active() then
                    log("Save load detected -- reapplying DRAP state")
                end
                _resync_unmanaged_override()
                M.apply()
                return retval
            end)
    end

    -- Level-up complete -> diff engine writes vs DRAP target, log overrides,
    -- re-apply. Pre-snapshot lets us show what the engine tried to write.
    local m_lvup = td:get_method("calcPlayerLevelUp")
    if m_lvup then
        local pre_snapshot = nil
        sdk.hook(m_lvup,
            function(args)
                if progression_mode == "replace" then
                    pre_snapshot = _capture_engine_values()
                elseif progression_mode == "extra_buffs_only"
                        and Activation.is_active() then
                    local psm = _psm()
                    if psm then _ebo_strip(psm) end
                end
            end,
            function(retval)
                _resync_unmanaged_override()
                if progression_mode == "replace" then
                    local post = _capture_engine_values()
                    _log_vanilla_overrides(pre_snapshot, post)
                    M.apply()
                elseif progression_mode == "extra_buffs_only" then
                    M.apply()
                end
                return retval
            end)
    end

    hooks_installed = true
end

------------------------------------------------------------
-- Skill-bitfield watchdog
------------------------------------------------------------
-- 1Hz drift watcher: re-asserts the bitfield if the engine writes
-- PlayerSkill outside our hooks (area transitions, internal migrations).
-- Disabled in vanilla_only mode.

local _watchdog_installed = false
local _last_logged_drift = nil

local function _install_skill_watchdog()
    if _watchdog_installed then return end
    _watchdog_installed = true
    local last_check = 0
    re.on_frame(function()
        if not Activation.is_active() then return end
        if progression_mode == "vanilla_only" then return end
        local now = os.clock()
        if now - last_check < 1.0 then return end
        last_check = now

        local psm = _psm()
        if not psm then return end
        local cur
        pcall(function() cur = psm:get_field("PlayerSkill") end)
        cur = tonumber(cur)
        if cur == nil then return end
        local target = _skill_bitfield()
        if progression_mode == "extra_buffs_only" then
            -- The engine owns skills here; only a missing AP-granted bit is drift.
            if (cur & target) == target then return end
        elseif cur == target then
            return
        end

        local key = string.format("%d:%d", cur, target)
        if key ~= _last_logged_drift then
            _last_logged_drift = key
            log(string.format(
                "Watchdog: PlayerSkill drift -- engine=0x%08X, DRAP target=0x%08X. Re-applying.",
                cur, target))
        end
        M.apply()
    end)
end

------------------------------------------------------------
-- Diagnostics
------------------------------------------------------------

function M.get_state_summary()
    local skill_count = 0
    for _ in pairs(granted_skills) do skill_count = skill_count + 1 end
    return {
        skills_granted = skill_count,
        stat_deltas    = stat_deltas,
        progression    = progression_mode,
    }
end

function M.print_state()
    local s = M.get_state_summary()
    log(string.format("Skills granted: %d/21", s.skills_granted))
    log(string.format("HP delta: +%d (max: %d)",
        s.stat_deltas.hp_max, BASELINE.hp_max + s.stat_deltas.hp_max))
    log(string.format("Attack delta: +%d%% (total: %d%%)",
        s.stat_deltas.attack_pct, BASELINE.attack_pct + s.stat_deltas.attack_pct))
    log(string.format("Throw delta: +%d (total: %d)",
        s.stat_deltas.throw_power, BASELINE.throw_power + s.stat_deltas.throw_power))
    log(string.format("Run level: %d (max %d)",
        BASELINE.run_level + s.stat_deltas.run_level, 3))
    log(string.format("Item buff: %d (max 15)",
        BASELINE.item_buff + s.stat_deltas.item_buff))
    log(string.format("Speed multiplier: %.2fx",
        BASELINE.speed_mul + s.stat_deltas.speed_mul))
    log("Progression mode: " .. s.progression)
end

-- Rebuild stat deltas from the bridge's received items, then apply.
-- Called from main's try_reapply_if_ready after game entry. Skills load
-- from JSON via load_save() and aren't touched here -- on_replay="skip"
-- prevents grant_stat from running during the bridge's replay, and the
-- bridge resets RECEIVED_ITEMS on every connect, so stats need rebuild.
function M.reapply()
    if not _G.AP or not _G.AP.AP_BRIDGE
            or type(_G.AP.AP_BRIDGE.get_all_received_items) ~= "function" then
        return false
    end

    -- Reset deltas so we don't double-count items already in the table.
    for k, _ in pairs(stat_deltas) do stat_deltas[k] = 0 end

    local items = _G.AP.AP_BRIDGE.get_all_received_items() or {}
    local stat_grants = 0
    for _, entry in ipairs(items) do
        local name = entry and entry.item_name
        if name then
            local stat_entry = STAT_DELTA_BY_NAME[name]
            if stat_entry then
                stat_deltas[stat_entry.key] = stat_deltas[stat_entry.key] + stat_entry.mag
                stat_grants = stat_grants + 1
            end
        end
    end
    M.apply()
    if stat_grants > 0 then
        log(string.format("Reapplied %d stat upgrades from received items", stat_grants))
    end
    return true
end

-- Recovery: zero state, walk AP-received items, re-grant each once. Use if
-- stat_deltas got corrupted by an older version's doubling-on-reconnect bug.
function M.rebuild_from_received_items()
    granted_skills = {}
    for k, _ in pairs(stat_deltas) do stat_deltas[k] = 0 end

    if not _G.AP or not _G.AP.AP_BRIDGE
            or type(_G.AP.AP_BRIDGE.get_all_received_items) ~= "function" then
        log("rebuild: AP_BRIDGE.get_all_received_items unavailable")
        return false
    end
    local items = _G.AP.AP_BRIDGE.get_all_received_items() or {}

    local skill_grants, stat_grants = 0, 0
    for _, entry in ipairs(items) do
        local name = entry and entry.item_name
        if name then
            if SKILL_BY_NAME[name] ~= nil then
                if M.grant_skill(name) then skill_grants = skill_grants + 1 end
            elseif STAT_DELTA_BY_NAME[name] ~= nil then
                if M.grant_stat(name) then stat_grants = stat_grants + 1 end
            end
        end
    end

    log(string.format("rebuild: %d skills granted, %d stat upgrades applied (from %d received items)",
        skill_grants, stat_grants, #items))
    return true
end

------------------------------------------------------------
-- Registration
------------------------------------------------------------

function M.register()
    _install_hooks()
    _install_skill_watchdog()

    -- on_replay="skip" for both: rebuild is handled by save_state/load_save +
    -- the bridge's natural server-push on connect. For stats specifically,
    -- replaying through grant_stat would double-count deltas.
    local ItemEffects = require("DRAP/ItemEffects")
    local count = 0
    for name, _ in pairs(SKILL_BY_NAME) do
        ItemEffects.register(name, {
            on_replay = "skip",
            apply = function(ctx) M.grant_skill(name) end,
        })
        count = count + 1
    end
    for name, _ in pairs(STAT_DELTA_BY_NAME) do
        ItemEffects.register(name, {
            on_replay = "skip",
            apply = function(ctx) M.grant_stat(name) end,
        })
        count = count + 1
    end
    log(string.format("PlayerStats registered (%d items)", count))
end

------------------------------------------------------------
-- Console commands
------------------------------------------------------------

_G.drap_player_stats_print   = function() M.print_state() end
_G.drap_player_stats_apply   = function() M.apply() end
_G.drap_player_stats_reset   = function() M.reset_to_baseline() end
_G.drap_player_stats_grant   = function(name) return M.grant_item(name) end
_G.drap_player_stats_rebuild = function() return M.rebuild_from_received_items() end

-- Direct PlayerSkill setter (decimal or hex bitmask). Rebuilds granted_skills
-- so the watchdog target stays in sync.
--   drap_set_skills(266329)   -- 0x41059
--   drap_set_skills(0)        -- no skills
--   drap_set_skills(2097151)  -- all 21 (0x1FFFFF)
_G.drap_set_skills = function(value)
    value = tonumber(value) or 0
    local psm = _psm()
    if not psm then log("PSM nil"); return end

    local new_set = {}
    for name, bit in pairs(SKILL_BY_NAME) do
        if (value & (1 << bit)) ~= 0 then new_set[name] = true end
    end
    granted_skills = new_set

    pcall(function() psm:call("setPlayerSkill", value) end)
    pcall(function() psm:call("set_PlayerSkillBits", value) end)
    pcall(function() psm:set_field("PlayerSkill", value) end)
    local readback
    pcall(function() readback = psm:get_field("PlayerSkill") end)
    log(string.format("set PlayerSkill -> 0x%X (readback 0x%X, watchdog target = 0x%X)",
        value, readback or 0, _skill_bitfield()))
end

-- Read all known PlayerSkill paths side-by-side. Useful when debugging
-- a "skills aren't gating right" report -- if these diverge, one of the
-- engine-side storage paths isn't being written correctly.
_G.drap_player_stats_read_skills = function()
    local psm = _psm()
    if not psm then log("PSM nil"); return end
    local function read(getter)
        local v
        pcall(function() v = getter(psm) end)
        v = tonumber(v)
        return v and string.format("%d (0x%08X)", v, v) or "nil"
    end
    local target = _skill_bitfield()
    log(string.format("DRAP target            = %d (0x%08X)", target, target))
    log("PlayerSkill field      = " .. read(function(p) return p:get_field("PlayerSkill") end))
    log("getPlayerSkill()       = " .. read(function(p) return p:call("getPlayerSkill") end))
    log("get_PlayerSkillBits()  = " .. read(function(p) return p:call("get_PlayerSkillBits") end))
end

return M
