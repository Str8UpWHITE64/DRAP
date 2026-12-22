-- DRAP/scoops/ScoopState.lua
-- The pure scoop state machine: which scoops are AP-received, unlocked,
-- completed; the ScoopSanity chain; and the unified unlock-condition
-- (deferral) model.
--
-- PURITY CONTRACT: touches no engine state (no sdk, json, imgui,
-- re.on_frame). Everything external arrives through init() as data or
-- injected predicates/callbacks, so it is unit-testable outside the game
-- (tools/logic_tests/test_scoop_state.py, under lupa).
--
-- OWNERSHIP: the only writer of scoop state. ScoopUnlocker aliases the
-- exported tables (M.ap_received, M.received, M.completed,
-- M.completion_times, M.scoop_order) for cheap per-frame reads; they are
-- cleared in place and NEVER reassigned, so aliases stay valid.
--
-- UNLOCK CONDITIONS (one deferral model). Event-class retried on the
-- named event; poll-class retried each poll_deferred_retries() tick:
--   activation   - AP not activated yet (event: on activate)
--   prologue     - the Access Key only: waits for the end of the opening, not
--                  for Jessie (poll: injected prologue_done)
--   conflict     - another conflict-group member active (event: on member complete)
--   main_block   - blocking main scoop active (event: on blocker complete)
--   prereq       - prerequisite scoops not completed (event: on any completion)
--   flag_prereq  - engine flag prerequisite not met (poll: injected check_flag)
--   item         - required AP item not owned (poll: injected has_item)

local M = {}

------------------------------------------------------------
-- Exported state tables (cleared in place, never reassigned)
------------------------------------------------------------

M.ap_received = {}       -- name -> true  (AP item arrived)
M.received = {}          -- name -> true  (unlocked in-game)
M.completed = {}         -- name -> true
M.completion_times = {}  -- name -> cfg.now() timestamp
M.scoop_order = {}       -- array of main-scoop names (ScoopSanity chain)
M.progress = {}          -- scoop -> { [flag] = true }: byproduct flags seen on while it ran

local scoop_order_set = false
local ap_activated = false
local time_frozen = false
local endgame_reached = false

-- Poll-class parking: { [name] = "flag_prereq" | "item" }
local poll_deferred = {}

-- AP receipt order: name -> ordinal of FIRST receipt. Conflict-group
-- ADVANCE follows this rather than the group's list order, so a chain like
-- Kent's plays its pending days in the order the multiworld granted them.
local ap_receipt_seq = {}
local ap_receipt_counter = 0

------------------------------------------------------------
-- Config (data + injected adapters)
------------------------------------------------------------

local cfg = {
    scoop_data = {},           -- name -> { category, order, ... }
    conflict_groups = {},      -- group -> { names in order }
    main_blocks_side = {},     -- main name -> { side names }
    prerequisites = {},        -- name -> { required completed names }
    flag_prerequisites = {},   -- name -> { flag ids } (ANY-of)
    -- flag-prereq bypass: name -> "any_main_completed" (Mark of the
    -- Sniper: a completed main proves the EP scene is past the state
    -- the prereq protects against)
    flag_prereq_bypass = {},
    item_requirements = {},    -- name -> AP item name (Hideout key)
    region_requirements = {},  -- name -> { area codes the scoop needs }
    any_order = false,         -- player picks which main scoop to start
    split_keys = false,        -- Split Keys option is on
    split_key_doors = {},      -- name -> { split key items the route needs }
    can_reach_area = function(_) return true end,
    chain_final = nil,         -- scoop auto-unlocked when the chain ends
    log = function(_) end,
    now = function() return 0 end,
    check_flag = function(_) return nil end,   -- true/false/nil(unreadable)
    has_item = function(_) return false end,
    -- True once the opening is over (the stairs are reached). Only the
    -- Access Key reads it; every other scoop still waits for Meet Jessie.
    prologue_done = function() return false end,
    scoop_survivors = {},      -- name -> { survivor stypes the scoop is about }
    -- Observed alive->dead only. Deliberately NOT the census KILLED verdict:
    -- that has a half-initialised branch, and a survivor wrongly called dead
    -- loses their mission box with no way back.
    survivor_dead = function(_) return false end,
    -- Psycho Mode: the objective inverts. Only a kill the PLAYER landed
    -- resolves a scoop; a rescue or a death by anything else fails it.
    psycho_mode = false,
    survivor_killed_by_player = function(_) return false end,
    survivor_rescued = function(_) return false end,
    on_unlock = function(_, _) end,            -- engine flag writes
    on_state_changed = function() end,         -- persistence trigger
}

-- Derived lookups
local scoop_to_conflict = {}   -- name -> { group, members }
local side_blocked_by = {}     -- side name -> { main names }

function M.init(options)
    for k, v in pairs(options or {}) do cfg[k] = v end

    scoop_to_conflict = {}
    for group_name, group_list in pairs(cfg.conflict_groups) do
        for _, scoop_name in ipairs(group_list) do
            scoop_to_conflict[scoop_name] = {
                group = group_name,
                members = group_list,
            }
        end
    end

    side_blocked_by = {}
    for main_name, side_list in pairs(cfg.main_blocks_side) do
        for _, side_name in ipairs(side_list) do
            side_blocked_by[side_name] = side_blocked_by[side_name] or {}
            table.insert(side_blocked_by[side_name], main_name)
        end
    end
end

local function clear_table(t)
    for k in pairs(t) do t[k] = nil end
end

------------------------------------------------------------
-- Queries
------------------------------------------------------------

function M.data(name) return cfg.scoop_data[name] end

function M.set_psycho_mode(on) cfg.psycho_mode = on == true end
function M.is_psycho_mode() return cfg.psycho_mode == true end

function M.is_activated() return ap_activated end
function M.is_time_frozen() return time_frozen end
function M.is_endgame_reached() return endgame_reached end
function M.has_ap_received(name) return M.ap_received[name] == true end
function M.has_received(name) return M.received[name] == true end
function M.is_completed(name) return M.completed[name] == true end
function M.is_scoop_order_set() return scoop_order_set end

function M.conflict_info(name) return scoop_to_conflict[name] end
function M.blocked_by_mains(name) return side_blocked_by[name] end

-- A scoop can end without being completed: every survivor it is about is
-- dead, so there is nobody left to rescue. Derived each call rather than
-- latched, because the census un-sets death_seen when a survivor is seen
-- alive again -- loading a save from before the death has to undo this too.
--
-- The multi-survivor scoops (Lovers, Twin Sisters, Gun Shop Standoff and the
-- rest) share one END flag across everyone in them, so one death is not
-- enough -- anybody still breathing keeps the mission worth running.
--
-- PSYCHO MODE will invert this: killing is the objective, so a rescue fails
-- the scoop and a zombie death fails it too. Only which event resolves the
-- scoop changes -- everything downstream of is_failed stays as it is.
function M.is_failed(name)
    -- Survivor scoops only. A Psychopath scoop completes by killing the
    -- psycho ("Defeat Cliff"), so its hostages all dying leaves the check
    -- perfectly winnable and must not resolve it. That holds in Psycho Mode
    -- too -- the psycho is still the objective there.
    local d = cfg.scoop_data[name]
    if not d or d.category ~= "Survivor" then return false end
    local roster = cfg.scoop_survivors[name]
    if not roster or #roster == 0 then return false end
    if M.completed[name] then return false end

    if cfg.psycho_mode then
        -- Inverted: the scoop is lost the moment ANY target stops being
        -- killable, because every one of them is a check. A rescue puts them
        -- out of reach in the Security Room; a death by zombie or psychopath
        -- is a kill that will never be credited.
        for _, stype in ipairs(roster) do
            if cfg.survivor_rescued(stype) then return true end
            if cfg.survivor_dead(stype)
                and not cfg.survivor_killed_by_player(stype) then
                return true
            end
        end
        return false
    end

    for _, stype in ipairs(roster) do
        if not cfg.survivor_dead(stype) then return false end
    end
    return true
end

--- Psycho Mode's completion test: every target dead by the player's hand.
--- Returns false outside Psycho Mode, where rescues complete scoops instead.
function M.is_psycho_complete(name)
    if not cfg.psycho_mode then return false end
    local d = cfg.scoop_data[name]
    if not d or d.category ~= "Survivor" then return false end
    local roster = cfg.scoop_survivors[name]
    if not roster or #roster == 0 then return false end
    for _, stype in ipairs(roster) do
        if not cfg.survivor_killed_by_player(stype) then return false end
    end
    return true
end

-- A scoop is "active" for blocking purposes when unlocked and unresolved.
-- A failed scoop must stop asserting everything a live one does: its
-- direction box, its flags, and the hold it has on its conflict siblings.
local function is_active(name)
    return M.received[name] == true and not M.completed[name]
        and not M.is_failed(name)
end
M.is_active = is_active

function M.is_conflict_blocked(scoop_name)
    local info = scoop_to_conflict[scoop_name]
    if not info then return false end
    for _, member in ipairs(info.members) do
        if member ~= scoop_name and is_active(member) then
            return true, member
        end
    end
    return false
end

function M.is_blocked_by_active_main(scoop_name)
    local blockers = side_blocked_by[scoop_name]
    if not blockers then return false end
    for _, main_name in ipairs(blockers) do
        if is_active(main_name) then
            return true, main_name
        end
    end
    return false
end

function M.has_prerequisites_met(scoop_name)
    local prereqs = cfg.prerequisites[scoop_name]
    if not prereqs then return true end
    for _, req_name in ipairs(prereqs) do
        if not M.completed[req_name] then
            return false
        end
    end
    return true
end

-- Any completed main-category scoop, or nil. Used by the EP-shutter
-- special cases in ScoopUnlocker and the flag-prereq bypass here.
function M.find_completed_main()
    for name, data in pairs(cfg.scoop_data) do
        if data.category == "Main" and M.completed[name] then
            return name
        end
    end
    return nil
end

-- ANY-of semantics; returns (true, nil) or (false, flag_list).
function M.has_flag_prerequisites_met(scoop_name)
    local flag_list = cfg.flag_prerequisites[scoop_name]
    if not flag_list then return true, nil end
    for _, fid in ipairs(flag_list) do
        if cfg.check_flag(fid) then return true, nil end
    end
    if cfg.flag_prereq_bypass[scoop_name] == "any_main_completed"
        and M.find_completed_main() then
        return true, nil
    end
    return false, flag_list
end

-- What a scoop still waits for, or nil: its required item, then its hold (a
-- function naming what is missing, for a need more than one item can meet).
local function missing_item(scoop_name)
    local item = cfg.item_requirements[scoop_name]
    if item and not cfg.has_item(item) then return item end
    local hold = cfg.scoop_holds and cfg.scoop_holds[scoop_name]
    return hold and hold() or nil
end

function M.is_item_deferred(scoop_name)
    return poll_deferred[scoop_name] == "item"
end

--- The item a received scoop is held back for, or nil.
---
--- Only answers for a scoop that tried to unlock and stopped at its item
--- requirement, so a scoop held for something else first (Meet Jessie, a
--- running conflict) is not blamed on the item. nil again as soon as the item
--- is in hand, even before the per-frame retry has unlocked the scoop.
function M.deferred_item(scoop_name)
    if poll_deferred[scoop_name] ~= "item" then return nil end
    if M.received[scoop_name] then return nil end
    return missing_item(scoop_name)
end

--- What a received scoop is held back for by its route, or nil: ("region",
--- {codes}) for the areas it cannot reach yet, ("split_key", key) for the
--- door key its escort route needs. Same rules as the unlock itself, so the
--- answer clears as soon as the way opens, before the per-frame retry runs.
function M.deferred_route(scoop_name)
    local reason = poll_deferred[scoop_name]
    if reason ~= "region" and reason ~= "split_key" then return nil end
    if M.received[scoop_name] then return nil end
    if reason == "region" then
        local missing = {}
        for _, code in ipairs(cfg.region_requirements[scoop_name] or {}) do
            if not cfg.can_reach_area(code) then missing[#missing + 1] = code end
        end
        if #missing > 0 then return "region", missing end
    else
        for _, key in ipairs(cfg.split_key_doors[scoop_name] or {}) do
            if not cfg.has_item(key) then return "split_key", key end
        end
    end
    return nil
end

function M.get_poll_deferred()
    return poll_deferred
end

------------------------------------------------------------
-- Chain (ScoopSanity main-scoop order)
------------------------------------------------------------

function M.get_chain_position(scoop_name)
    for i, name in ipairs(M.scoop_order) do
        if name == scoop_name then return i end
    end
    return nil
end

function M.get_current_chain_index()
    if not scoop_order_set or #M.scoop_order == 0 then return 0 end
    for i, name in ipairs(M.scoop_order) do
        if not M.completed[name] then return i end
    end
    return #M.scoop_order + 1
end

-- Any Order support -------------------------------------------------------
--
-- A main scoop can be started when the player holds its item, can walk to
-- every region it needs, and has no other main scoop already running. The
-- reachability question is the same one that defers a scoop in the chain,
-- so both modes refuse for the same reasons.

--- The main scoop currently running, if any. Received but not completed.
function M.set_any_order(v)
    cfg.any_order = v == true
end

--- Read sides of the config the scoops window needs to explain a block.
--- Exposed rather than rebuilt there: two copies of "which areas does this
--- scoop need" would drift.
function M.is_split_keys() return cfg.split_keys == true end
function M.region_requirements(name) return cfg.region_requirements[name] or {} end
function M.split_key_doors(name) return cfg.split_key_doors[name] or {} end
function M.has_item(name) return cfg.has_item(name) == true end

function M.set_split_keys(v)
    cfg.split_keys = v == true
end

function M.is_any_order()
    return cfg.any_order == true
end

function M.active_main_scoop()
    for _, name in ipairs(M.scoop_order) do
        if M.received[name] and not M.completed[name] then return name end
    end
    return nil
end

--- The running main scoop whether or not a scoop order is set. active_main_scoop
--- walks the order, which is empty in a debug session (drap_activate_debug), so
--- fall back to scanning the scoop data there.
function M.running_main()
    local active = M.active_main_scoop()
    if active or scoop_order_set then return active end
    for name, data in pairs(cfg.scoop_data) do
        if data.category == "Main" and M.received[name] and not M.completed[name] then
            return name
        end
    end
    return nil
end

--- Why a manual (debug/console) unlock of main `scoop_name` must wait: another
--- main is running. Same wording as main_scoop_blocker's. nil if it may start.
function M.manual_main_blocker(scoop_name)
    if M.received[scoop_name] then return nil end
    local active = M.running_main()
    if active and active ~= scoop_name then
        return string.format("'%s' is still running", active)
    end
    return nil
end

--- Why `scoop_name` cannot be started right now, or nil if it can.
function M.main_scoop_blocker(scoop_name)
    if not cfg.any_order then return "not in any-order mode" end
    if not ap_activated then return "not started yet" end
    if M.completed[scoop_name] then return "already done" end
    if M.received[scoop_name] then return "already running" end
    if not M.ap_received[scoop_name] then return "not received" end

    local active = M.active_main_scoop()
    if active then return string.format("'%s' is still running", active) end

    if cfg.main_unlock_hold then
        local ok, why = pcall(cfg.main_unlock_hold, scoop_name)
        if ok and why then return why end
    end

    for _, code in ipairs(cfg.region_requirements[scoop_name] or {}) do
        if not cfg.can_reach_area(code) then
            return "cannot get there yet"
        end
    end
    if cfg.split_keys then
        for _, key in ipairs(cfg.split_key_doors[scoop_name] or {}) do
            if not cfg.has_item(key) then
                return "needs " .. key
            end
        end
    end
    return nil
end

--- Can the player physically get to this scoop and open its doors?
---
--- The region and split-key questions main_scoop_blocker asks, without the
--- checks that short-circuit them. blocker() answers "already running" or
--- "not in any-order mode" and never reaches the region tests, so the UI
--- cannot use it to tell "you could get there, something is just in the way"
--- apart from "you cannot get there at all".
---
--- Deliberately not gated on any_order: a chain run wants the same split, so
--- that blue means one thing everywhere -- you cannot reach it.
function M.main_scoop_reachable(scoop_name)
    if not ap_activated then return false end
    if not M.ap_received[scoop_name] then return false end
    for _, code in ipairs(cfg.region_requirements[scoop_name] or {}) do
        if not cfg.can_reach_area(code) then return false end
    end
    if cfg.split_keys then
        for _, key in ipairs(cfg.split_key_doors[scoop_name] or {}) do
            if not cfg.has_item(key) then return false end
        end
    end
    return true
end

--- Main scoops in order, each with what the UI needs to draw a row.
function M.main_scoop_menu()
    local out = {}
    for i, name in ipairs(M.scoop_order) do
        out[#out + 1] = {
            name = name,
            position = i,
            completed = M.completed[name] == true,
            running = (M.received[name] and not M.completed[name]) == true,
            held = M.ap_received[name] == true,
            blocker = M.main_scoop_blocker(name),
        }
    end
    return out
end

--- Where an any-order run stands, for the scoops tab and the guide box.
---
--- One answer for both, so the tab cannot say "start one" while the box says
--- "wait". `running` is the main the player started; with none running,
--- `startable` holds the ones Start would accept now, `stuck` the ones held
--- but not startable, and `remaining` counts every unfinished main.
function M.any_order_status()
    local out = { running = M.active_main_scoop(), startable = {}, stuck = {},
                  remaining = 0 }
    for _, name in ipairs(M.scoop_order) do
        if not M.completed[name] then
            out.remaining = out.remaining + 1
            if not out.running and M.ap_received[name] then
                if M.main_scoop_blocker(name) == nil then
                    out.startable[#out.startable + 1] = name
                else
                    out.stuck[#out.stuck + 1] = name
                end
            end
        end
    end
    return out
end

--- Start a main scoop the player chose. Returns ok, reason.
function M.activate_main_scoop(scoop_name)
    local blocker = M.main_scoop_blocker(scoop_name)
    if blocker then
        cfg.log(string.format("Refused to start '%s': %s", scoop_name, blocker))
        return false, blocker
    end
    cfg.log(string.format("Starting '%s' by player choice", scoop_name))
    M.request_unlock(scoop_name)
    -- Saved now, not at the next completion: a restart before then would
    -- otherwise forget which mission is running.
    cfg.on_state_changed()
    return true, nil
end

function M.get_current_chain_scoop()
    local idx = M.get_current_chain_index()
    if idx > 0 and idx <= #M.scoop_order then
        return M.scoop_order[idx]
    end
    return nil
end

function M.try_advance_chain()
    if not scoop_order_set or #M.scoop_order == 0 then return end
    if not ap_activated then return end

    -- Any Order: the player starts scoops themselves, so nothing is unlocked
    -- automatically. The all-complete tail below still runs, since The Facts
    -- is not something they choose.
    if cfg.any_order then
        for _, name in ipairs(M.scoop_order) do
            if not M.completed[name] then return end
        end
        local final = cfg.chain_final
        if final and not M.received[final] and not M.completed[final] then
            cfg.log(string.format(
                "All main scoops completed -- triggering '%s'", final))
            M.request_unlock(final)
        end
        return
    end

    for i, name in ipairs(M.scoop_order) do
        if not M.completed[name] then
            if M.received[name] then
                return
            end
            if M.ap_received[name] then
                cfg.log(string.format("Chain: Unlocking '%s' (%d/%d) -- received and ready",
                    name, i, #M.scoop_order))
                -- Through the caller's holds (Brad leaving, vehicle area,
                -- world loading) when it has them, like any other receipt.
                if cfg.start_main then cfg.start_main(name) else M.request_unlock(name) end
            end
            return
        end
    end

    cfg.log("Chain: All main scoops completed!")

    local final = cfg.chain_final
    if final and not M.received[final] and not M.completed[final] then
        cfg.log(string.format("Chain: Triggering '%s' -- go back to the Security Room", final))
        M.request_unlock(final)
    end
end

function M.set_scoop_order(order_list)
    if type(order_list) ~= "table" or #order_list == 0 then
        cfg.log("ERROR: Invalid scoop order (empty or not a table)")
        return false
    end

    clear_table(M.scoop_order)
    for i, name in ipairs(order_list) do M.scoop_order[i] = name end
    scoop_order_set = true

    local names = {}
    for i, name in ipairs(M.scoop_order) do
        table.insert(names, string.format("%d.%s", i, name))
    end
    cfg.log(string.format("Scoop order set (%d entries): %s",
        #M.scoop_order, table.concat(names, ", ")))

    if ap_activated then
        M.try_advance_chain()
    end

    cfg.on_state_changed()
    return true
end

------------------------------------------------------------
-- Unlock (with unified conditions)
------------------------------------------------------------

-- Returns (true, nil) when the scoop was newly unlocked or already was;
-- (false, reason) when deferred. cfg.on_unlock fires only on a NEW unlock.
function M.request_unlock(scoop_name)
    local scoop = cfg.scoop_data[scoop_name]
    if not scoop then
        cfg.log(string.format("WARNING: Unknown scoop '%s'", tostring(scoop_name)))
        return false, "unknown"
    end

    if M.received[scoop_name] then return true, nil end

    -- A completed scoop whose completion cleared its flag stays cleared for
    -- the rest of that run. The connect replay re-requests every received
    -- scoop after a launch, and running the unlock writes again here raised
    -- flag 309 on every launch, so the Special Forces the player had already
    -- cleared came back each time the game was started (tester report); the
    -- same write would put Cletus's 810 back over Gun Shop Standoff. Counted
    -- as received so the rest of the state machine sees it the same way,
    -- with no flag written. A new run reopens Cletus (deactivate_for_reload)
    -- so he comes back there like every other psychopath.
    if M.completed[scoop_name] and scoop.clear_on_complete then
        M.received[scoop_name] = true
        cfg.log(string.format("'%s' is completed and clears on completion -- unlock not re-run",
            scoop_name))
        return true, nil
    end

    if not ap_activated then
        -- The Maintenance Tunnel Access Key (flag 2082) is the game's own gate
        -- on the mall -> tunnel doors. It stays off through the Entrance
        -- Plaza siege so Frank cannot walk out of it, but not until Jessie:
        -- with Door Randomizer the way to her can lead through a tunnel door.
        if scoop.category == "Special" then
            if not cfg.prologue_done() then
                poll_deferred[scoop_name] = "prologue"
                cfg.log(string.format("Activation deferred: '%s' -- waiting for the end of the opening", scoop_name))
                return false, "prologue"
            end
        else
            cfg.log(string.format("Activation deferred: '%s' -- waiting for Meet Jessie", scoop_name))
            return false, "activation"
        end
    end

    if scoop.category ~= "Main" then
        local blocked, blocker = M.is_conflict_blocked(scoop_name)
        if blocked then
            cfg.log(string.format("Conflict deferred: '%s' blocked by active '%s'",
                scoop_name, tostring(blocker)))
            return false, "conflict"
        end
        local main_blocked, main_blocker = M.is_blocked_by_active_main(scoop_name)
        if main_blocked then
            cfg.log(string.format("Main-blocked deferred: '%s' blocked by active '%s'",
                scoop_name, tostring(main_blocker)))
            return false, "main_block"
        end
        -- A main the chain has started but the caller parked is not received
        -- yet, so it is not active, but it will start on top of this side.
        if cfg.main_parked then
            for _, main_name in ipairs(side_blocked_by[scoop_name] or {}) do
                if cfg.main_parked(main_name) then
                    cfg.log(string.format("Main-blocked deferred: '%s' blocked by parked '%s'",
                        scoop_name, main_name))
                    return false, "main_block"
                end
            end
        end
        if not M.has_prerequisites_met(scoop_name) then
            cfg.log(string.format("Prerequisite deferred: '%s' -- missing required completions", scoop_name))
            return false, "prereq"
        end
    end

    local flags_ok, missing_flags = M.has_flag_prerequisites_met(scoop_name)
    if not flags_ok then
        poll_deferred[scoop_name] = "flag_prereq"
        cfg.log(string.format("Flag-prereq deferred: '%s' -- waiting for any of flags %s",
            scoop_name, table.concat(missing_flags, ",")))
        return false, "flag_prereq"
    end

    local item = missing_item(scoop_name)
    if item then
        poll_deferred[scoop_name] = "item"
        cfg.log(string.format("Item deferred: '%s' -- waiting for '%s'", scoop_name, item))
        return false, "item"
    end

    -- Do not start a mission the player cannot walk to. The rules already
    -- require these regions for the check, so the mission would sit active
    -- and unreachable until the right key turned up.
    for _, code in ipairs(cfg.region_requirements[scoop_name] or {}) do
        if not cfg.can_reach_area(code) then
            poll_deferred[scoop_name] = "region"
            cfg.log(string.format(
                "Region deferred: '%s' -- cannot reach %s yet", scoop_name, code))
            return false, "region"
        end
    end

    -- Split Keys: the two escorts walk a fixed route, so those exact doors
    -- have to be open. Reaching the regions some other way is not enough --
    -- the rules demand these keys, and starting without them hands the
    -- player a mission the logic says they cannot finish.
    if cfg.split_keys then
        for _, key in ipairs(cfg.split_key_doors[scoop_name] or {}) do
            if not cfg.has_item(key) then
                poll_deferred[scoop_name] = "split_key"
                cfg.log(string.format(
                    "Route deferred: '%s' -- waiting for '%s'", scoop_name, key))
                return false, "split_key"
            end
        end
    end

    poll_deferred[scoop_name] = nil
    M.received[scoop_name] = true
    cfg.on_unlock(scoop_name, scoop)
    return true, nil
end

-- Poll-class retries (flag_prereq + item), called from on_frame. Only
-- scoops that previously deferred are checked, so the common case is a
-- single next() test.
function M.poll_deferred_retries()
    if not next(poll_deferred) then return end
    local to_retry = {}
    for scoop_name, reason in pairs(poll_deferred) do
        if M.ap_received[scoop_name] and not M.received[scoop_name] then
            local ready = false
            if reason == "prologue" then
                ready = cfg.prologue_done()
            elseif reason == "flag_prereq" then
                ready = M.has_flag_prerequisites_met(scoop_name)
            elseif reason == "item" then
                ready = missing_item(scoop_name) == nil
            elseif reason == "split_key" then
                ready = true
                for _, key in ipairs(cfg.split_key_doors[scoop_name] or {}) do
                    if not cfg.has_item(key) then ready = false break end
                end
            elseif reason == "region" then
                ready = true
                for _, code in ipairs(cfg.region_requirements[scoop_name] or {}) do
                    if not cfg.can_reach_area(code) then ready = false break end
                end
            end
            if ready then table.insert(to_retry, scoop_name) end
        else
            -- No longer relevant (completed elsewhere or never AP-received)
            if M.received[scoop_name] then poll_deferred[scoop_name] = nil end
        end
    end
    -- In the order the multiworld granted them, so scoops waiting on the same
    -- item start in the order they arrived (Kent's day 1 before day 2 when
    -- the Camera comes).
    table.sort(to_retry, function(a, b)
        local sa, sb = ap_receipt_seq[a] or math.huge, ap_receipt_seq[b] or math.huge
        if sa ~= sb then return sa < sb end
        return a < b
    end)
    for _, scoop_name in ipairs(to_retry) do
        cfg.log(string.format("Deferred condition met -- retrying '%s' activation", scoop_name))
        -- Chain scoops re-enter via the chain so ordering rules hold.
        local data = cfg.scoop_data[scoop_name]
        if data and data.category == "Main" and scoop_order_set then
            poll_deferred[scoop_name] = nil
            M.try_advance_chain()
        else
            local _, why = M.request_unlock(scoop_name)
            -- Held now by a running scoop of its conflict group or a running
            -- main. Those ask again when they complete, so stop polling it
            -- here: it would retry every frame.
            if why == "conflict" or why == "main_block" then
                poll_deferred[scoop_name] = nil
            end
        end
    end
end

------------------------------------------------------------
-- Completion
------------------------------------------------------------

local function try_advance_conflict_group(completed_name)
    local info = scoop_to_conflict[completed_name]
    if not info then return end

    -- Pick the pending member the multiworld granted FIRST, not the first
    -- in the group's list order -- an unlock order of day 2, day 3, day 1
    -- should play day 3 after day 2 completes (field report 2026-08-21).
    -- Members without a recorded ordinal (restored older state) fall back
    -- behind ordered ones, keeping relative list order among themselves.
    -- One that has to wait for something (an item, a region) keeps waiting on
    -- its own and the next in line gets its turn: what it waits for may be
    -- behind that one.
    local pending, seq = {}, {}
    for i, member in ipairs(info.members) do
        if member ~= completed_name and M.ap_received[member] and not M.completed[member] then
            if M.received[member] then return end     -- already running
            seq[member] = ap_receipt_seq[member] or (1e9 + i)
            pending[#pending + 1] = member
        end
    end
    table.sort(pending, function(a, b) return seq[a] < seq[b] end)
    for _, member in ipairs(pending) do
        cfg.log(string.format("Conflict group '%s': '%s' completed -> unlocking '%s' (receipt order)",
            info.group, completed_name, member))
        if M.request_unlock(member) then return end
    end
end

function M.complete(scoop_name)
    local scoop = cfg.scoop_data[scoop_name]
    if not scoop then return false end
    if M.completed[scoop_name] then return true end
    M.completed[scoop_name] = true
    M.completion_times[scoop_name] = cfg.now()
    cfg.log(string.format("Completed %s '%s'", scoop.category, scoop_name))

    if scoop.category == "Main" and scoop_order_set then
        M.try_advance_chain()
    end

    try_advance_conflict_group(scoop_name)

    -- Retry side scoops this main was blocking.
    local blocked_sides = cfg.main_blocks_side[scoop_name]
    if blocked_sides then
        for _, side_name in ipairs(blocked_sides) do
            if M.ap_received[side_name] and not M.received[side_name] then
                local still_blocked, new_blocker = M.is_blocked_by_active_main(side_name)
                if not still_blocked then
                    cfg.log(string.format("Retrying deferred side scoop '%s' (blocker '%s' completed)",
                        side_name, scoop_name))
                    M.request_unlock(side_name)
                else
                    cfg.log(string.format("Side scoop '%s' still blocked by '%s'",
                        side_name, tostring(new_blocker)))
                end
            end
        end
    end

    cfg.on_state_changed()
    return true
end

------------------------------------------------------------
-- AP item receipt / activation / milestones
------------------------------------------------------------

--- The order the multiworld granted this scoop in this session (replay on
--- connect rebuilds it in server order), or nil if never received.
function M.receipt_seq(scoop_name)
    return ap_receipt_seq[scoop_name]
end

function M.mark_ap_received(scoop_name)
    if not ap_receipt_seq[scoop_name] then
        ap_receipt_counter = ap_receipt_counter + 1
        ap_receipt_seq[scoop_name] = ap_receipt_counter
    end
    M.ap_received[scoop_name] = true
end

-- Activation is split so ScoopUnlocker can write its post-Jessie engine
-- flags between the two steps, preserving the historical order:
--   set_activated(true) -> engine writes -> on_activated()
function M.set_activated(v)
    ap_activated = v == true
end

function M.on_activated()
    M.try_advance_chain()

    -- Flush side scoops that arrived pre-activation.
    local flushed = 0
    for scoop_name, _ in pairs(M.ap_received) do
        local data = cfg.scoop_data[scoop_name]
        if data and data.category ~= "Main" and not M.received[scoop_name] then
            M.request_unlock(scoop_name)
            flushed = flushed + 1
        end
    end
    if flushed > 0 then
        cfg.log(string.format("Flushed %d pending scoops after activation", flushed))
    end
end

function M.set_time_frozen(v)
    time_frozen = v == true
end

function M.set_endgame_reached(v)
    endgame_reached = v == true
end

------------------------------------------------------------
-- Reapply (after save load)
------------------------------------------------------------

function M.reapply()
    cfg.log("Reapplying unlocked scoops...")
    local main_count, side_count = 0, 0

    -- Snapshot names first: request_unlock() re-inserts into M.received,
    -- and mutating a table while pairs() iterates it is undefined.
    local mains, sides = {}, {}
    for scoop_name, _ in pairs(M.received) do
        if not M.completed[scoop_name] then
            local data = cfg.scoop_data[scoop_name]
            if data and data.category == "Main" then
                table.insert(mains, scoop_name)
            elseif data then
                table.insert(sides, scoop_name)
            end
        end
    end

    if scoop_order_set and ap_activated then
        M.try_advance_chain()
    else
        for _, scoop_name in ipairs(mains) do
            M.received[scoop_name] = nil
            M.request_unlock(scoop_name)
            main_count = main_count + 1
        end
    end

    for _, scoop_name in ipairs(sides) do
        M.received[scoop_name] = nil
        M.request_unlock(scoop_name)
        side_count = side_count + 1
    end

    cfg.log(string.format("Reapplied: %d main, %d side scoops", main_count, side_count))
end

------------------------------------------------------------
-- Progress flags (a running scoop's byproduct flags, remembered so a save
-- that lost some of them can be put right on load)
------------------------------------------------------------

--- True while a load's progress restore is still to run and the reconciler
--- must leave `scoop`'s flags alone: the scoop has remembered progress, or it
--- is the received current chain scoop (which the parked reapply only makes
--- active a moment after the load, whether or not anything was stored). Without
--- this the reconciler clears the flags of a scoop that is not active yet, and
--- a chain run loses what the save held.
M.progress_pending = false
function M.progress_hold(scoop)
    if M.progress_pending ~= true or M.completed[scoop] then return false end
    if M.progress[scoop] ~= nil then return true end
    -- Ordered mode only: in Any Order the first unfinished scoop is not
    -- "current"; the player picks, and a running one is already active.
    if cfg.any_order then return false end
    return M.ap_received[scoop] == true and M.get_current_chain_scoop() == scoop
end

--- The scoops a load's restore has to wait for: those with remembered
--- progress, plus the received current chain scoop. Sorted.
function M.progress_watch()
    local seen, out = {}, {}
    for name in pairs(M.progress) do
        if not M.completed[name] then seen[name] = true end
    end
    local cur = (not cfg.any_order) and M.get_current_chain_scoop() or nil
    if cur and M.ap_received[cur] and not M.completed[cur] then seen[cur] = true end
    for name in pairs(seen) do out[#out + 1] = name end
    table.sort(out)
    return out
end

--- Remember that `flag` was on while `scoop` ran. True when that is new.
function M.progress_note(scoop, flag)
    local t = M.progress[scoop]
    if not t then t = {}; M.progress[scoop] = t end
    if t[flag] then return false end
    t[flag] = true
    return true
end

--- Forget one flag. True when it was remembered.
function M.progress_forget(scoop, flag)
    local t = M.progress[scoop]
    if not t or not t[flag] then return false end
    t[flag] = nil
    if next(t) == nil then M.progress[scoop] = nil end
    return true
end

--- Forget a scoop's flags once it is no longer running. True when any went.
function M.progress_drop(scoop)
    if M.progress[scoop] == nil then return false end
    M.progress[scoop] = nil
    return true
end

--- Flags to put back for a running scoop, sorted. `is_on(flag)` reads the
--- loaded game: true / false / nil (unreadable). Nothing comes back unless
--- the save already holds at least one remembered flag of the scoop, which is
--- what marks it as a save taken during this scoop and not an earlier one.
function M.progress_plan(scoop, is_on)
    local t = M.progress[scoop]
    if not t or not is_active(scoop) then return {} end
    local missing, held = {}, 0
    for flag in pairs(t) do
        local v = is_on(flag)
        if v == true then held = held + 1
        elseif v == false then missing[#missing + 1] = flag end
    end
    if held == 0 then return {} end
    table.sort(missing)
    return missing
end

------------------------------------------------------------
-- Resets
------------------------------------------------------------

function M.reset_all()
    clear_table(ap_receipt_seq)
    ap_receipt_counter = 0
    clear_table(M.ap_received)
    clear_table(M.received)
    clear_table(M.completed)
    clear_table(M.completion_times)
    clear_table(M.scoop_order)
    clear_table(M.progress)
    clear_table(poll_deferred)
    scoop_order_set = false
    ap_activated = false
    time_frozen = false
    endgame_reached = false
    cfg.log("Reset all scoop tracking")
    cfg.on_state_changed()
end

-- New game: side-scoop progress resets, main completions persist. So does a
-- scoop marked keep_completed_on_new_game (the Special Forces). Both its checks
-- are already sent, so reopening it brought the soldiers back after Meet Jessie
-- and finished it again within a second, and the flag clean-up, which had
-- already run once in that sitting, could miss it and leave them in the mall
-- for good.
function M.reset_for_new_game()
    cfg.log("NEW GAME detected -- resetting side scoop progress")
    clear_table(M.progress)

    local side_reset, main_preserved = 0, 0
    for name in pairs(M.completed) do
        local data = cfg.scoop_data[name]
        if data and data.category == "Main" then
            main_preserved = main_preserved + 1
        elseif not (data and data.keep_completed_on_new_game) then
            M.completed[name] = nil
            M.completion_times[name] = nil
            side_reset = side_reset + 1
        end
    end

    for name in pairs(M.received) do
        local data = cfg.scoop_data[name]
        if not (data and data.category == "Main") then
            M.received[name] = nil
        end
    end

    time_frozen = false
    ap_activated = false
    endgame_reached = false
    clear_table(poll_deferred)

    cfg.log(string.format("Reset %d side scoops, preserved %d main completions",
        side_reset, main_preserved))
    cfg.on_state_changed()
    return side_reset, main_preserved
end

-- Pre-Jessie save reload: deactivate and clear side unlocks (they will
-- re-flush after Meet Jessie replays).
function M.deactivate_for_reload()
    ap_activated = false
    time_frozen = false

    local cleared = 0
    for scoop_name in pairs(M.received) do
        local data = cfg.scoop_data[scoop_name]
        if data and data.category ~= "Main" then
            M.received[scoop_name] = nil
            cleared = cleared + 1
        end
    end
    if cleared > 0 then
        cfg.log(string.format("Cleared %d side scoop unlocks for pre-Jessie state", cleared))
    end
    -- The Access Key does not wait for Jessie: hand it back to the poll.
    for scoop_name in pairs(M.ap_received) do
        local data = cfg.scoop_data[scoop_name]
        if data and data.category == "Special" then poll_deferred[scoop_name] = "prologue" end
    end

    -- A pre-Jessie world is a NEW world: every survivor is back where they
    -- started. Their scoops' completion was persisted with the seed, so
    -- without this a second game on the same seed restored "A Woman in
    -- Despair" as done, the enforcement loop skipped re-enabling its flags
    -- (801, and 295 which Simone checks before following), and she could
    -- never be recruited again -- rescued once per seed, never after.
    --
    -- Survivor scoops, and the scoops whose completion clears their flag
    -- (Cletus), since request_unlock will not re-run a completed one of
    -- those and he is meant to come back in a new run like every other
    -- psychopath. The check itself stays sent in the ledger, so a second
    -- rescue or kill is harmless and sends nothing. Main scoops keep their
    -- completion (the chain depends on it), the other psychopaths keep
    -- theirs and are re-unlocked by the flush anyway, and a scoop marked
    -- keep_completed_on_new_game stays done: the Special Forces, once sent
    -- home, are not brought back by a new run.
    local reopened = 0
    for scoop_name in pairs(M.completed) do
        local data = cfg.scoop_data[scoop_name]
        if data and not data.keep_completed_on_new_game
            and (data.category == "Survivor" or data.clear_on_complete) then
            M.completed[scoop_name] = nil
            M.completion_times[scoop_name] = nil
            reopened = reopened + 1
        end
    end
    if reopened > 0 then
        cfg.log(string.format("Reopened %d completed scoop(s) for the new world", reopened))
    end
    -- Let the modules that remember rescues know the world is new too.
    if cfg.on_world_reset then pcall(cfg.on_world_reset) end
    cfg.on_state_changed()
    return cleared
end

------------------------------------------------------------
-- Persistence (plain-table serialization; storage IO stays outside)
------------------------------------------------------------

function M.serialize()
    local completed_list = {}
    for name in pairs(M.completed) do table.insert(completed_list, name) end
    table.sort(completed_list)

    local ap_received_list = {}
    for name in pairs(M.ap_received) do table.insert(ap_received_list, name) end
    table.sort(ap_received_list)

    local order = {}
    for i, name in ipairs(M.scoop_order) do order[i] = name end

    -- Any Order: the main scoop the player started. Nothing else brings it
    -- back after the game restarts, so without it the running mission reads
    -- as "ready to start" again and its flags are held off. A chain run
    -- re-derives its current scoop from the order instead.
    local running_list = {}
    if cfg.any_order then
        for name in pairs(M.received) do
            local data = cfg.scoop_data[name]
            if data and data.category == "Main" and not M.completed[name] then
                table.insert(running_list, name)
            end
        end
        table.sort(running_list)
    end

    local progress_out = {}
    for name, flags in pairs(M.progress) do
        local list = {}
        for flag in pairs(flags) do list[#list + 1] = flag end
        table.sort(list)
        if #list > 0 then progress_out[name] = list end
    end

    return {
        version = 2,
        progress = progress_out,
        ap_activated = ap_activated,
        time_frozen = time_frozen,
        endgame_reached = endgame_reached,
        scoop_order = order,
        completed_scoops = completed_list,
        ap_received = ap_received_list,
        running_mains = running_list,
    }
end

-- Restores from a serialize()-shaped table. Mirrors the old load_state
-- semantics: only ever turns state ON (a restore never clears progress),
-- and respects an already-set scoop order.
function M.restore(data)
    if type(data) ~= "table" then return false end

    if data.ap_activated then
        ap_activated = true
        cfg.log("Restored: AP activated")
    end
    if data.time_frozen then
        time_frozen = true
        cfg.log("Restored: Time frozen")
    end
    if data.endgame_reached then
        endgame_reached = true
        cfg.log("Restored: Endgame reached (flags 2052, 514 enforced)")
    end

    if data.scoop_order and #data.scoop_order > 0 and not scoop_order_set then
        clear_table(M.scoop_order)
        for i, name in ipairs(data.scoop_order) do M.scoop_order[i] = name end
        scoop_order_set = true
        cfg.log(string.format("Restored scoop order (%d entries)", #M.scoop_order))
    end

    if data.completed_scoops then
        for _, name in ipairs(data.completed_scoops) do
            M.completed[name] = true
        end
        cfg.log(string.format("Restored %d completed scoops", #data.completed_scoops))
    end

    if data.ap_received then
        for _, name in ipairs(data.ap_received) do
            M.ap_received[name] = true
        end
        cfg.log(string.format("Restored %d AP received scoops", #data.ap_received))
    end

    -- After completed and ap_received, so a main finished or never held is
    -- not brought back as running.
    if data.running_mains then
        for _, name in ipairs(data.running_mains) do
            local scoop = cfg.scoop_data[name]
            if scoop and scoop.category == "Main" and not M.completed[name]
                and M.ap_received[name] then
                M.received[name] = true
                cfg.log(string.format("Restored running main scoop '%s'", name))
            end
        end
    end

    if type(data.progress) == "table" then
        for name, list in pairs(data.progress) do
            if type(list) == "table" and not M.completed[name] then
                for _, flag in ipairs(list) do M.progress_note(name, flag) end
            end
        end
    end
    M.progress_pending = true

    return true
end

return M
