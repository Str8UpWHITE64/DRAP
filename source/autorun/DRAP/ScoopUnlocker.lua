-- DRAP/ScoopUnlocker.lua

local Shared = require("DRAP/Shared")
local Ledger = require("DRAP/LocationLedger")
local SharedData = require("DRAP/SharedData")
local State = require("DRAP/scoops/ScoopState")
local FlagPolicies = require("DRAP/scoops/FlagPolicies")
local Reconciler = require("DRAP/scoops/FlagReconciler")
local ScoopFinish = require("DRAP/scoops/ScoopFinish")

local M = Shared.create_module("ScoopUnlocker")

local efm_mgr = M:add_singleton("efm", "app.solid.gamemastering.EventFlagsManager")
local am_mgr  = M:add_singleton("am",  "app.solid.gamemastering.AreaManager")

local FLAG_BLACKLIST = {
    [300] = "Kills all NPCs when enabled"
}

-- Scoop list colors. imgui here takes 0xAABBGGRR, NOT ARGB -- 0xFFFF8800 is
-- blue, not orange, which is easy to get wrong when adding one.
--
-- blocked means one thing in both modes: you have the scoop and cannot reach
-- it. ready is everything else in the way -- the queue in a chain, another
-- scoop running in Any Order -- so a blue row is always worth investigating
-- and a mint one never is.
local COLOR_DONE    = 0xFF888888   -- grey
local COLOR_NO_ITEM = 0xFF555555   -- dim grey
local COLOR_GO      = 0xFF00FF00   -- green
local COLOR_READY   = 0xFFCCFF66   -- mint: green over blue
local COLOR_BLOCKED = 0xFFFF8800   -- blue
local COLOR_FAILED  = 0xFF4444AA   -- muted red: over, and not by winning
local COLOR_INFO    = 0xFFFFFFFF   -- white: quest detail, not a state

local FLAG_TRIGGERS = {
    [392] = { enable = { 300 } },   -- Carlito's Hideout: enable 300 so player can enter
    [355] = { disable = { 300 } },  -- Carlito's Hideout: disable 300 once inside (kills NPCs if left on)
}

-- Zombie Jessie down means the story has nothing left to run, so the clock
-- goes to the ending. This used to turbo to day 4 noon, which ran the rest of
-- the story at speed and fired every scheduled event on the way. It now sets
-- the flags that let a single clock write land and jumps straight there --
-- see EndingSequence for the recipe and BACKLOG for why turbo was the only
-- option before mClock was understood.
local ENDING_JUMP_TRIGGERS = {
    [1311] = { name = "Zombie Jessie to Get Bit!" },
}

local AREA = {}
AREA.HIDEOUT = 1025
AREA.NORTH_PLAZA = 1024
AREA.PARADISE_PLAZA = 512
AREA.ENTRANCE_PLAZA = 256   -- AreaManager mAreaIndex for s100

-- Simone Ravendark's corner of Paradise Plaza. Flag 295 tells the game Isabela
-- is back in the Security Room, which Simone checks before agreeing to follow.
-- 295 is also a Santa Cabeza byproduct, so once that mission completes the
-- cascade sweep clears it every cycle and she can never be recruited -- the
-- long-standing "Rescue Simone Ravendark" bug.
--
-- Rather than dropping 295 from the cascade (it is there for a reason we no
-- longer have), hold it on just around her: ~8m of her spawn point, the same
-- shape as the flag 301 Hideout toggle below. Outside the box the sweep goes
-- back to clearing it.
local SIMONE_FLAG = 295
local SIMONE_BOX = {
    min_x = 130.5, max_x = 146.5,
    min_y = -6.0,  max_y = 8.0,
    min_z = 11.5,  max_z = 27.5,
}

local time_skips_fired = {}
-- Snuff Shot J goes out once per session; the bridge dedupes across sessions.
local snuff_shot_j_sent = false

-- Scoop definitions come from drdr_shared.json (schema v2), the same file the
-- Python generation side derives its scoop tables from (names validated
-- against Items.py / Locations.py at generation), so the two can't drift.
-- completion_event is omitted when the entry sets lua_event_tracking = false
-- (Hideout: EventTracker fires too early; completion comes via
-- COMPLETION_FLAGS[2322] instead).
local SCOOP_DATA = {}
local SCOOP_DESCRIPTIONS = {}

local function build_scoop_data()
    SCOOP_DATA = {}
    SCOOP_DESCRIPTIONS = {}
    for _, e in ipairs(SharedData.scoops()) do
        if e.name and e.category then
            local d = {
                category = e.category,
                order = e.order,
                primary_flag = e.primary_flag,
                secondary_flags = e.secondary_flags,
                disable_flags = e.disable_flags,
                disable_on_unlock = e.disable_on_unlock,
                flags = e.flags,
                npcs = e.npcs,
                clear_on_complete = e.clear_on_complete,
                keep_completed_on_new_game = e.keep_completed_on_new_game,
                disp_flag = e.disp_flag,
                disp_end_flag = e.disp_end_flag,
                engine_owns_box = e.engine_owns_box,  -- see side-display
                chain_managed = e.chain_managed,  -- KentChain owns the flags
                extra_disp_flags = e.extra_disp_flags,  -- 2nd box for pairs
                description = e.description,   -- MissionTruth box text
                guide = e.guide,              -- MissionTruth directions
                repurpose = e.repurpose,      -- borrowed-box text swap
            }
            if e.completion_event and e.lua_event_tracking ~= false then
                d.completion_event = e.completion_event
            elseif e.completion_event then
                -- Kept out of COMPLETION_EVENT_TO_SCOOP on purpose (the
                -- tracker's event fires early), but the flag hook still has
                -- to know this event finishes the scoop: the step/completion
                -- split of 2026-09-07 read the missing map entry as "a
                -- step", so flag 2322 logged as STEP and Hideout never
                -- completed -- the escort cutscene replayed on every entry
                -- and the chain stuck (two tester reports).
                d.flag_completion_event = e.completion_event
            end
            -- completion_eventS (plural): ALL of them must fire before the
            -- scoop completes. Survivor scoops with several NPCs still use the
            -- singular form and complete on the first rescue; this is for the
            -- ones that genuinely need more than one thing done.
            if e.completion_events and e.lua_event_tracking ~= false then
                d.completion_events = e.completion_events
            end
            SCOOP_DATA[e.name] = d
            if e.description then
                SCOOP_DESCRIPTIONS[e.name] = e.description
            end
        end
    end
    local n = 0
    for _ in pairs(SCOOP_DATA) do n = n + 1 end
    if n == 0 then
        M.log("ERROR: no scoop definitions loaded -- drdr_shared.json is missing "
            .. "or predates schema v2. The scoop system is DISABLED. "
            .. "Update reframework/data/drdr_shared.json to match this mod version.")
    end
    return n
end

build_scoop_data()

local COMPLETION_EVENT_TO_SCOOP = {}
local PRIMARY_FLAG_TO_SCOOP = {}
local CONTROLLED_FLAGS = {}
local ALL_SIDE_SCOOP_FLAGS = {}

local function build_lookup_tables()
    COMPLETION_EVENT_TO_SCOOP = {}
    PRIMARY_FLAG_TO_SCOOP = {}
    CONTROLLED_FLAGS = {}
    ALL_SIDE_SCOOP_FLAGS = {}

    for scoop_name, data in pairs(SCOOP_DATA) do
        if data.completion_event then
            COMPLETION_EVENT_TO_SCOOP[data.completion_event] = scoop_name
        end
        if data.completion_events then
            for _, ev in ipairs(data.completion_events) do
                COMPLETION_EVENT_TO_SCOOP[ev] = scoop_name
            end
        end
        if data.primary_flag then
            PRIMARY_FLAG_TO_SCOOP[data.primary_flag] = scoop_name
        end
        if data.category == "Main" then
            if data.primary_flag then
                CONTROLLED_FLAGS[data.primary_flag] = scoop_name
            end
            if data.secondary_flags then
                for _, flag_id in ipairs(data.secondary_flags) do
                    CONTROLLED_FLAGS[flag_id] = scoop_name
                end
            end
        end
        -- chain_managed scoops (the Kent days) are excluded: KentChain owns
        -- their engine state end to end, including the quiet-state
        -- suppression this set drives pre-activation. Reconciler policies
        -- skip them by the same marker.
        if data.category ~= "Main" and data.category ~= "Special"
            and data.flags and not data.chain_managed then
            for _, flag_id in ipairs(data.flags) do
                if flag_id and flag_id ~= 0 then
                    ALL_SIDE_SCOOP_FLAGS[flag_id] = scoop_name
                end
            end
        end
    end
end

build_lookup_tables()

local CONFLICT_GROUPS = {
    kent = {
        "Cut from the Same Cloth",  -- Kent Day 1
        "Photo Challenge",          -- Kent Day 2
        "Photographer's Pride",     -- Kent Day 3
    },
    gun_shop = {
        "Cletus",
        "Gun Shop Standoff",
    },
}

-- Side scoops that must be suppressed while a specific main scoop is active (crash prevention)
local MAIN_BLOCKS_SIDE = {
    ["Rescue the Professor"] = { "Mark of the Sniper" },
    ["Backup for Brad"] = { "Mark of the Sniper" },
}

-- Prerequisite scoops that must be completed before a scoop can be unlocked
-- (ordering enforcement). The Kent entries are GONE: any-order Kent shipped
-- with KentChain, which arms each day with its measured standalone start set
-- and cleans the day-3 residue (343/EmSaveParam) that used to make replays
-- impossible. The conflict group still serializes the days to one at a time.
local SCOOP_PREREQUISITES = {}

-- Engine-flag prerequisites: unlock parks (poll-deferred, retried each frame)
-- until ANY listed flag is on. Distinct from SCOOP_PREREQUISITES, which gates
-- on other scoop completions.
--
-- Empty since the EP shutters moved to a game-flow band. Mark of the Sniper
-- used to wait here on 765/2280, because activating it early made the engine
-- reconfigure s100 around the sniper flags and flag 270 could then never open
-- the shutter. The shutters no longer depend on that cutscene, so the scoop can
-- unlock from the start. MAIN_BLOCKS_SIDE still suppresses it while Backup for
-- Brad is live, which is the part that always mattered.
local SCOOP_FLAG_PREREQUISITES = {}

-- Flag-id -> AP event mapping, loaded from drdr_shared.json "completion_flags".
-- Event strings are validated against apworld location names at generation
-- time (a mismatched name silently sends an unresolvable check).
local COMPLETION_FLAGS = {}

local function build_completion_flags()
    COMPLETION_FLAGS = {}
    for _, row in ipairs(SharedData.completion_flags()) do
        if row.flag and row.event then
            COMPLETION_FLAGS[row.flag] = { event = row.event, scoop = row.scoop }
        end
    end
end

build_completion_flags()

-- Mission byproduct flags cleared each cycle (only when owning mission is inactive).
-- Excludes: CONTROLLED_FLAGS, FLAG_BLACKLIST, case step/radio flags (game
-- recalculates), and every SCQ FINISH/SUCCESS flag: those are the game's
-- record that a case finished, and clearing them made its row run again (see
-- DRAP/scoops/ScoopFinish). The ones this table used to hold are still put
-- back in Overtime (SCOOP_FINISH.OVERTIME_FLAGS).
local CASCADE_FLAGS = {
    -- Backup for Brad
    [269]  = "Backup for Brad",
    [1282] = "Backup for Brad",
    [418]  = "Backup for Brad",

    -- An Odd Old Man
    [270]  = "Backup for Brad",
    [271]  = "Backup for Brad",

    -- Rescue the Professor (276 deliberately omitted -- managed in on_frame
    -- with area gating so the EP door is open when Professor isn't active)
    [415]  = "Rescue the Professor",
    [1283] = "Rescue the Professor",
    [137]  = "Rescue the Professor",

    -- Medicine Run
    [280]  = "Medicine Run",
    [281]  = "Medicine Run",
    [408]  = "Medicine Run",
    [1287] = "Medicine Run",
    [2192] = "Medicine Run",

    -- Girl Hunting
    [285]  = "Girl Hunting",
    [1288] = "Girl Hunting",

    -- Santa Cabeza
    [295]  = "Santa Cabeza",

    -- The Last Resort. Not 1284 (Drivin' Carlito's death): his tunnel layout
    -- needs it off, so clearing it would let him stand up again at the
    -- health his save backup kept (0). See DRAP/effects/CarlitoStay.
    [296]  = "The Last Resort",
    [422]  = "The Last Resort",
    [297]  = "The Last Resort",
    [443]  = "The Last Resort",
    [298]  = "The Last Resort",
    [318]  = "The Last Resort",
    [319]  = "The Last Resort",
    [452]  = "The Last Resort",
    [2193] = "The Last Resort",
    [2194] = "The Last Resort",

    -- Hideout
    [392]  = "Hideout",

    -- The Butcher
    [304]  = "The Butcher",
    [1285] = "The Butcher",
    [409]  = "The Butcher",
}

-- Read-only aliases into DRAP/scoops/ScoopState (the pure state machine).
-- The tables are cleared in place, never reassigned, so they stay valid;
-- ALL writes go through State.* methods.
local ap_received = State.ap_received
local received_scoops = State.received
local completed_scoops = State.completed
local completion_times = State.completion_times
local scoop_order = State.scoop_order

local currently_unlocking = false
local hooks_installed = false
local hook_install_attempted = false
local verbose_logging = false
local enforcement_enabled = true
local last_enforcement_time = 0
local ENFORCEMENT_COOLDOWN = 1.0
local COMPLETION_GRACE_SECONDS = 3
local pending_suppress = {}
local CALLBACKS = {}
CALLBACKS.on_completion_detected = nil

-- Log-spam suppression: last cascade-clear signature + completion events
-- already logged. Without it, the Savior-mode oscillation between force-
-- enabling flag 270 and CASCADE_FLAGS clearing it logs every frame.
local _last_cascade_signature = nil
local _logged_completion_events = {}   -- event_name -> true
local _logged_suppressions = {}        -- event_name -> true (see the hook)
local scoop_sanity_enabled = false
local psycho_mode_enabled = false
local cult_limited_enabled = false
local door_randomizer_enabled = false
local goal_mode = 0   -- 0 = Ending S, 1 = Ending A, 2 = Savior
CALLBACKS.on_ap_activated = nil
CALLBACKS.on_time_freeze = nil
CALLBACKS.on_time_unfreeze = nil
local professor_276_disabled = false -- tracks one-time disable of flag 276 for Rescue the Professor
local save_filename = nil

local MILESTONE_EVENTS = {
    ["Get to the stairs!"] = "time_freeze",
    ["Meet Jessie in the Warehouse"] = "activate",
    ["Get bit!"] = "time_freeze",
}

local JESSIE_FLAG = 769  -- ON after talking to Jessie; OFF = player reloaded pre-Jessie save
local forced_activation = false   -- scoop_activate from the console, not Jessie
-- Reload-detector dwell: 769 must read confirmed-false this long before the
-- destructive deactivation runs (failed/pre-restore reads reset the timer).
local RELOAD_CONFIRM_SECONDS = 2.0
local jessie_false_since = nil

-- Overtime, read from the game itself. Flag 312 (EV_EVENT50_A) is raised by
-- the 72-hour ending, the same instant as "Get bit!", is already on when an
-- Overtime save loads, and only goes off when the game unloads (every local
-- flag trace since July agrees; DRAP never writes it). The event path alone
-- could miss Overtime: a tracked event arriving while an unlock is writing
-- flags is dropped. Turned off only after a confirmed dwell in game, so a
-- load window cannot flip it, and so loading a 72-hour save of the same
-- seed after Overtime hands the mall back to the mod.
local OVERTIME = {}
OVERTIME.FLAG = 312
OVERTIME.OFF_CONFIRM_SECONDS = 5.0
OVERTIME.off_since = nil

-- Each main's completion flag is also the next main's controlled flag
-- (Jessie's Discovery ends on 302, The Butcher's primary), which the
-- controlled policy holds off while that main is not running. Overtime is
-- the game's, and it replays a finished case whose record is off: the
-- Hideout ending (#63, 301) and Jessie's Discovery in the Security Room
-- (302), which soft-locked. On entering Overtime, once per session, every
-- completed main's flags go back on, plus 301 and 355 (EV_EVS02), which the
-- Hideout ending sets, once 2322 is on.
--
-- All of a main's flags, not just its completion: the game replays an event
-- whose trigger is on and whose own record is off. Putting back 284 alone
-- (Professor's Past's completion, Girl Hunting's start) with 285 still off
-- replayed Girl Hunting in Seon's and then Isabela leaving (287), which took
-- the Overtime items with her (RobaRising, 2026-10-08). Every flag a main
-- owns is on in a vanilla Overtime save except these two of The Last
-- Resort's, so they stay as they are.
OVERTIME.HIDEOUT_FLAGS = { 301, 355 }
-- 276 is event 16's record (the walk into Entrance Plaza that opens Rescue
-- the Professor) and 275 its trigger. The restore puts 275 back, and the EP
-- door toggle held 276 off everywhere but Paradise Plaza, so walking in from
-- Al Fresca in Overtime replayed the cutscene and reset the mall (RobaRising,
-- 2026-10-13). Vanilla Overtime has 276 on; it goes back on here and the
-- toggle stands down for Overtime.
OVERTIME.EP_DOOR_FLAG = 276
OVERTIME.LEAVE_OFF = {
    [443] = true,  -- HAVING_BOM
    [452] = true,  -- EVM37A_RIDE_OFF
}
OVERTIME.HIDEOUT_DONE_FLAG = 2322
OVERTIME.story_restored = false

function M.is_currently_unlocking()
    return currently_unlocking
end

local function count_keys(t) local n = 0; for _ in pairs(t) do n = n + 1 end; return n end

-- true/false for a confirmed read, nil when the read failed (EFM missing or
-- call error -- typical during load screens). Never treat nil as "flag off":
-- doing so lets the reload detector and time-freeze sync clobber persisted
-- state during load windows.
local function raw_check_flag(flag_id)
    local efm = efm_mgr:get()
    if not efm then return nil end
    local ok, result = pcall(function()
        return efm:call("evFlagCheck", flag_id)
    end)
    if not ok then return nil end
    return result == true
end

local function raw_set_flag_on(flag_id)
    local efm = efm_mgr:get()
    if not efm then return false end
    local ok = pcall(function() efm:call("evFlagOn", flag_id) end)
    return ok
end

local function raw_set_flag_off(flag_id)
    -- A scoop's FINISH or SUCCESS flag is never taken back: a cleared FINISH
    -- makes the game run the scoop again (see DRAP/scoops/ScoopFinish). Every
    -- clear in this file comes through here, so it is refused here. The only
    -- way round is SCOOP_FINISH.reopen, for the two rows ScoopFinish.HELD_FOR
    -- names.
    if ScoopFinish.never_off(flag_id) then
        if ScoopFinish.first_refusal(flag_id, "ScoopUnlocker") then
            M.log(string.format(
                "Left flag %d on: a scoop's FINISH/SUCCESS flag is never cleared", flag_id))
        end
        return false
    end
    local efm = efm_mgr:get()
    if not efm then return false end
    local ok = pcall(function() efm:call("evFlagOff", flag_id) end)
    return ok
end

-- True while a play session exists (gameplay or cutscene -- the player
-- object persists through cutscenes). False at the title screen, where
-- the EFM holds cleared/menu flag state that enforcement must not fight.
local function is_player_session()
    local pm = sdk.get_managed_singleton("app.solid.PlayerManager")
    if not pm then return false end
    local ok, player = pcall(function() return pm:call("get_CurrentPlayer") end)
    return ok and player ~= nil
end

local function save_state()
    if not save_filename then return false end

    local data = State.serialize()

    -- The run ledger (one file per seed) is the primary store; the legacy
    -- standalone file is only written as a fallback pre-connect.
    local ok
    if Ledger.is_init() then
        ok = Ledger.set_section("scoops", data)
    else
        ok = pcall(json.dump_file, save_filename, data)
    end
    if ok then
        if verbose_logging then
            M.log(string.format("Saved state (%d completed)", #data.completed_scoops))
        end
    else
        M.log("ERROR: Failed to save scoop state")
    end
    return ok
end

local function load_state()
    -- Prefer the run ledger; fall back to (and migrate from) the legacy
    -- standalone file for seeds saved by older versions.
    local data = Ledger.is_init() and Ledger.get_section("scoops") or nil
    local from_legacy = false
    if not data and save_filename then
        data = Shared.load_json_if_exists(save_filename)
        from_legacy = data ~= nil
    end
    if not data then
        M.log("No existing scoop state (ledger or legacy file)")
        return false
    end
    if from_legacy and Ledger.is_init() then
        Ledger.set_section("scoops", data)
        M.log("Migrated scoop state into the run ledger")
    end

    return State.restore(data)
end

-- Blocking/prerequisite queries live in the state machine; these shims
-- keep the many call sites below unchanged.
local function is_conflict_blocked(scoop_name)
    return State.is_conflict_blocked(scoop_name)
end

local function is_blocked_by_active_main(scoop_name)
    return State.is_blocked_by_active_main(scoop_name)
end

local function has_prerequisites_met(scoop_name)
    return State.has_prerequisites_met(scoop_name)
end

-- Any completed main-category scoop, or nil. Used by the EP-shutter
-- special cases (the EP-shutter flow floor, Backup for Brad's
-- conditional shutter reset) and State's Mark-of-the-Sniper flag-prereq
-- bypass.
local function find_completed_main_scoop()
    return State.find_completed_main()
end

-- Live player position via PlayerManager.CurrentPlayerCondition.LastPlayerPos.
-- Returns x, y, z numbers, or nil when the player isn't spawned (title menu /
-- between scenes).
local function get_player_pos_xyz()
    local pm = sdk.get_managed_singleton("app.solid.PlayerManager")
    if not pm then return nil end
    local cond
    pcall(function() cond = pm:call("get_CurrentPlayerCondition") end)
    if not cond then return nil end
    local pos
    pcall(function() pos = cond:get_field("LastPlayerPos") end)
    if not pos then return nil end
    local x, y, z
    pcall(function() x = pos.x; y = pos.y; z = pos.z end)
    if not (x and y and z) then return nil end
    return x, y, z
end

-- Pending flag clears scheduled from inside the evFlagOn pre-hook (e.g.
-- after ss_block suppresses a pre-fired completion). Processed at the top
-- of M.on_frame so the engine's evFlagOn implementation has already run
-- and we're not racing it.
local pending_flag_clears = {}
-- Scoop completions seen by the evFlagOn hook, applied on the next frame.
local pending_completions = {}
local pending_completions_set = {}
-- Their location checks, sent on the same frame (see the Overtime gate there).
local pending_checks = {}
-- Main finishes the hook saw since the last drain, whether queued or not.
local main_finishes_seen = 0
-- Overtime started from the title menu (12-day entry), not by playing Day 3.
OVERTIME.from_title = false
-- FLAG_TRIGGERS the hook saw, applied on the frame (none in Overtime).
local pending_triggers = {}

-- ScoopSanity-only: hold the EP shutters open by flooring GAME FLOW.
--
-- The shutters are a function of game flow, the number cutscenes advance to
-- describe the mall's state. The stores' fence shows up to flow 110 (Everyone
-- Luvs Books has its own, see SceneFixups), and flow 150 keeps them open while
-- leaving Entrance Plaza's zombie density alone -- 130..140
-- selects a sparse enemy set, 140..159 matches no flow-specific row so the
-- normal day/night ladder applies.
--
-- This replaces a position-triggered flag-270 fire: an AABB in Entrance Plaza
-- that played the Backup for Brad cutscene to open the shutters. That approach
-- needed a hand-tuned box, the 765/2280 cutscene markers, a re-fire grace
-- window, a restarted-run latch, and it set a COMPLETION flag the player had
-- not earned. None of that is needed now.
--
-- Raise to 150 whenever flow is below it, EXCEPT while Backup for Brad is
-- running:
--
--   after Jessie   flow sits around 80; raise to 150 and the shutters open
--   100..129       Backup for Brad's own progression. Its cutscene drops flow
--                  to 100 and the mission walks up from there; forcing 150
--                  over the top means Carlito never spawns. Hands off.
--   130            where the mission leaves it, and where Odd Old Man puts it
--                  back. Raise again -- 130..140 selects Entrance Plaza's
--                  SPARSE enemy set, which is the thing worth correcting.
--   150+           later scoops legitimately advance past this; never drag back.
--
-- 150 specifically because 140..159 matches no flow-specific enemy row, so
-- Entrance Plaza falls through to the normal day/night ladder.
local EP_FLOW = {}
EP_FLOW.SHUTTER = 150
EP_FLOW.MISSION_LO = 100    -- Backup for Brad, hands off
EP_FLOW.MISSION_HI = 129

-- Diagnostic switch for issue #32 (Brad sticks around after Odd Old Man).
-- Odd Old Man leaves flow at 130 and this raises it to 150 within a tick; if
-- Brad's despawn is driven by that state we are overwriting it before the
-- engine acts on it. drap_ep_flow_hold(false) suspends the raise so that can
-- be tested without turning ScoopSanity off.
EP_FLOW.hold_enabled = true

local function flow_manager()
    local td = Shared.safe(function()
        return sdk.find_type_definition("app.solid.gamemastering.InGameFlowManagerBase")
    end)
    if not td then return nil end
    -- get_BaseInstance is STATIC -- there is no singleton to look up.
    local m = td:get_method("get_BaseInstance")
    if not m then return nil end
    return Shared.safe(function() return m:call(nil) end)
end

EP_FLOW.logged = nil

local function hold_ep_shutter_flow()
    if not EP_FLOW.hold_enabled then return end
    if not scoop_sanity_enabled then return end
    if not State.is_activated() then return end
    -- The 72-hour shutter state has no business being forced in Overtime.
    if State.is_endgame_reached() then return end

    -- Nothing before Jessie, exactly as in a new game -- she is what opens the
    -- way into the mall.
    if not raw_check_flag(JESSIE_FLAG) then return end

    local mgr = flow_manager()
    if not mgr then return end
    local cur = tonumber(Shared.safe(function() return mgr:call("getGameFlow") end))
    if not cur or cur >= EP_FLOW.SHUTTER then return end
    -- Backup for Brad is mid-flight; let it run its own progression. Once it
    -- is done the band is fair game: a save reloaded from before the Odd Old
    -- Man cutscene comes back at 110, and the Food Court's escort layout
    -- (uNpc2a, flow 110) places Brad again on every load while it stays there.
    if cur >= EP_FLOW.MISSION_LO and cur <= EP_FLOW.MISSION_HI
        and not M.is_scoop_completed("Backup for Brad") then
        return
    end

    local ok = pcall(function() mgr:call("setGameFlow", EP_FLOW.SHUTTER) end)
    if ok and EP_FLOW.logged ~= cur then
        EP_FLOW.logged = cur
        M.log(string.format("EP shutters: game flow %d -> %d", cur,
            EP_FLOW.SHUTTER))
    end
end

-- The Odd Old Man cutscene puts Brad's escort record (stype 33) to sleep, but
-- not when A Temporary Agreement was done first, and a save reloaded from
-- before the cutscene brings the record back awake. NpcManager places any
-- awake record in the area being loaded, so a second Brad stays in the Food
-- Court. Once DRAP has Backup for Brad done, a record still in escort is put
-- to sleep the way the cutscene would. Only escort is touched.
local BRAD = {}
BRAD.ESCORT_STYPE = 33
BRAD.LIVE_ESCORT = 8
BRAD.LIVE_SLEEP = 9
BRAD.record_check_at = 0

local function settle_brad_record()
    if not scoop_sanity_enabled or not State.is_activated() then return end
    if State.is_endgame_reached() then return end
    if os.clock() - BRAD.record_check_at < 1.0 then return end
    BRAD.record_check_at = os.clock()
    if not M.is_scoop_completed("Backup for Brad") then return end

    local mgr = sdk.get_managed_singleton("app.solid.gamemastering.NpcManager")
    local list = mgr and Shared.safe(function() return mgr:get_field("NpcInfoList") end)
    if not list then return end
    for i = 0, (Shared.get_collection_count(list) or 0) - 1 do
        local info = Shared.get_collection_item(list, i)
        local stype = info and Shared.to_int(Shared.safe(function()
            return info:get_field("<Name>k__BackingField") end))
        if stype == BRAD.ESCORT_STYPE then
            local state = Shared.to_int(Shared.safe(function() return info:get_field("mLiveState") end))
            if state == BRAD.LIVE_ESCORT then
                pcall(function() info:call("setLiveState", BRAD.LIVE_SLEEP) end)
                M.log("Brad's escort record was awake after Backup for Brad -- put to sleep")
            end
            return
        end
    end
end

--- Complete any scoop whose completion_events have all been sent.
---
--- Polled rather than event-driven. on_event_tracked only sees the flag and
--- message event stream; these two checks are sent straight to Bridge by
--- ChallengeTracker and AchievementTracker and never pass through it, so a
--- handler there is never called. Watching what has actually been recorded
--- works regardless of which tracker sent it, and survives a reload.
local _multi_poll_at = 0

local function poll_multi_event_completions()
    if os.clock() - _multi_poll_at < 1.0 then return end
    _multi_poll_at = os.clock()

    local bridge = AP and AP.AP_BRIDGE
    -- What the PLAYER sent, not what the server holds. Completing a scoop
    -- turns its content off, so counting another world's collected locations
    -- here would disable scoops nobody played -- and with them the cases
    -- Ending A and Ending S need.
    local recorded = bridge and (bridge.has_local_check or bridge.is_check_recorded)
    if not recorded then return end

    for scoop_name, data in pairs(SCOOP_DATA) do
        local needed = data.completion_events
        if needed and received_scoops[scoop_name]
            and not completed_scoops[scoop_name] then
            local all_done = true
            for _, ev in ipairs(needed) do
                if not recorded(ev) then all_done = false; break end
            end
            if all_done then
                M.log(string.format("%s: all %d completion check(s) sent",
                    scoop_name, #needed))
                M.complete_scoop(scoop_name)
            end
        end
    end
end

local function get_current_area_index()
    local am = am_mgr:get()
    if not am then return nil end
    local f = am_mgr:get_field("mAreaIndex", false)
    if not f then return nil end
    return Shared.to_int(Shared.safe_get_field(am, f))
end

-- Is the player standing with Simone? Area first, so the position read is
-- skipped everywhere else.
local function player_is_with_simone()
    if get_current_area_index() ~= AREA.PARADISE_PLAZA then return false end
    local x, y, z = get_player_pos_xyz()
    if not x then return false end
    return x >= SIMONE_BOX.min_x and x <= SIMONE_BOX.max_x
       and y >= SIMONE_BOX.min_y and y <= SIMONE_BOX.max_y
       and z >= SIMONE_BOX.min_z and z <= SIMONE_BOX.max_z
end

local function each_conflict_scoop()
    local names = {}
    for _, group_list in pairs(CONFLICT_GROUPS) do
        for _, scoop_name in ipairs(group_list) do
            names[scoop_name] = true
        end
    end
    return pairs(names)
end

-- Current scene path (e.g. "s503" = Colby's theater); Cult Limited keys on it.
local function get_current_scene()
    local am = am_mgr:get()
    if not am then return nil end
    local scene
    pcall(function() scene = am:get_field("CurrentLevelPath") end)
    scene = tostring(scene or "")
    if scene == "" then return nil end
    return scene
end

local function get_all_conflict_blocked_flags()
    local blocked_flags = {}
    for scoop_name in each_conflict_scoop() do
        if not completed_scoops[scoop_name] then
            local blocked, _ = is_conflict_blocked(scoop_name)
            if blocked then
                local data = SCOOP_DATA[scoop_name]
                if data and data.flags then
                    for _, flag_id in ipairs(data.flags) do
                        if flag_id and flag_id ~= 0 then
                            blocked_flags[flag_id] = scoop_name
                        end
                    end
                end
            end
        end
    end
    return blocked_flags
end

-- Enforcement flag lists, shared by the legacy loops and the reconciler
-- policies. This is the only copy.
-- 2052 and 514 are the flags Overtime runs on. Kept as a record, not
-- enforced: a vanilla save has both on at the Overtime spawn without
-- any mod. If one is ever found off mid-Overtime, this is the pair to
-- look at first.
-- local ENDGAME_FLAGS = { 2052, 514 }
-- 265 (EV_EVENT08_00) is deliberately NOT enforced steady-state. It's a
-- main-event PHASE flag (naturally on in the prologue, one-shot at activation,
-- Hideout's secondary while active). Holding it on post-Jessie is a state
-- vanilla never sees and is the suspected (unproven) cause of the Twin Sisters
-- no-spawn -- keep it phase-managed only.
local POST_JESSIE_FLAGS = { 267, 513, 515 }
-- Queen spawning across the mall. Meeting Jessie used to switch it on with the
-- rest of the post-Jessie set; it now waits for the Queen item, so the five
-- Isabela hand-ins are behind the multiworld like anything else.
local QUEEN_SPAWN_FLAG = 315

local function queens_unlocked()
    local bridge = AP and AP.AP_BRIDGE
    return (bridge and bridge.has_item_name
            and bridge.has_item_name("Queen")) == true
end

--- Held off before the item and on after. Off is enforced as well as on: the
--- game turns it on by itself on Day 2, so leaving it alone would let queens
--- spawn anyway. In Overtime it is only ever turned on (see the
--- queen-spawning policy in FlagPolicies).
local function enforce_queen_spawning()
    local want_on = queens_unlocked()
    local is_on = raw_check_flag(QUEEN_SPAWN_FLAG)
    if want_on == is_on then return end
    if not want_on and State.is_endgame_reached() then return end
    if want_on then
        currently_unlocking = true
        raw_set_flag_on(QUEEN_SPAWN_FLAG)
        currently_unlocking = false
        M.log("Queen received -- queens now spawn")
    else
        raw_set_flag_off(QUEEN_SPAWN_FLAG)
    end
end
local CULT_ON = { 326, 811, 1166, 2063 }
local CULT_SCOOP = "The Cult"
local STRANGE_GROUP_SCOOP = "A Strange Group"
local CULT_CUTSCENE_CHECK = "Witness Sean in Paradise Plaza"
local JENNIFER_START_FLAG = 2699   -- EV_SCQ_STARTBE, Jennifer Gorman's start
local CULT_OFF = {
    783,                                      -- scoop start flags
    4131, 738, 847, 875, 1173, 1294,          -- fight/kill flags
    2447, 2475, 335, 403, 3329, 1182,         -- post-kill flags
    462,                                      -- cult fight flag
}

-- Primary flags enforcement must not touch. while_active (optional) protects
-- only while that OTHER scoop is active (received + not completed).
-- 292: Isabela despawn; Santa Cabeza needs 292 AND 774, so leaving it is safe.
-- 272: game sets it during Backup for Brad's ending; don't touch until 2280
--      (Backup complete), then manage normally for A Temporary Agreement.
-- until_transition: keep protecting for ONE area load after `while_active`
-- lapses. Brad's despawn is a PLACEMENT decision -- the engine reads 272 when
-- an area loads and declines to place him -- so clearing it a second after the
-- engine sets it (measured: engine set at t=24601.5, we cleared at t=24602.6)
-- means no load ever sees it and Brad stays in the world. Measured in game:
-- 272 on plus one area transition despawns him; 272 on for any length of time
-- without a transition does not.
local PROTECTED_PRIMARY_FLAGS = {
    [292] = { scoop = "Santa Cabeza" },
    [272] = { scoop = "A Temporary Agreement", while_active = "Backup for Brad",
              until_transition = true },
}

-- flag -> the area index the grace was armed in; cleared once it changes.
local transition_grace = {}

--- Arm/expire the one-transition grace. Called from the ctx build each tick.
local function update_transition_grace()
    local area = get_current_area_index()
    for flag_id, entry in pairs(PROTECTED_PRIMARY_FLAGS) do
        if entry.until_transition then
            local armed = transition_grace[flag_id]
            if armed == nil then
                -- Arm only once the flag is actually ON and its own scoop has
                -- not been received -- i.e. the engine set it and enforcement
                -- is about to take it away.
                if raw_check_flag(flag_id) and not received_scoops[entry.scoop] then
                    transition_grace[flag_id] = area
                    M.log(string.format(
                        "flag %d: holding through one area load (area %s)",
                        flag_id, tostring(area)))
                end
            elseif area ~= nil and armed ~= nil and area ~= armed then
                transition_grace[flag_id] = nil
                M.log(string.format(
                    "flag %d: area load done -- resuming enforcement", flag_id))
            end
        end
    end
end

local function in_transition_grace(flag_id)
    return transition_grace[flag_id] ~= nil
end

--- Is ANY protected flag currently being held through an area load? The HUD
--- uses this: while a story flag stands, the engine repaints the mission box
--- with that mission's text, and MissionTruth must re-assert its placeholder
--- over it.
function M.transition_grace_active()
    return next(transition_grace) ~= nil
end

local function is_protected_primary(flag_id, scoop_name)
    local entry = PROTECTED_PRIMARY_FLAGS[flag_id]
    if not entry then return false end
    if entry.scoop ~= scoop_name then return false end
    if entry.until_transition and in_transition_grace(flag_id) then
        return true
    end
    if entry.while_active then
        -- Only protected while the guarding scoop is active (received + not completed)
        return received_scoops[entry.while_active] == true
           and not completed_scoops[entry.while_active]
    end
    return true
end

local function is_in_completion_grace(scoop_name)
    local t = completion_times[scoop_name]
    return t ~= nil and (os.clock() - t < COMPLETION_GRACE_SECONDS)
end

--- True when the scoop finished during THIS session.
---
--- A completed scoop restored from the ledger has no completion time -- the
--- restore writes State.completed directly rather than going through
--- State.complete -- so end-of-scoop cleanup, which belongs to the moment of
--- finishing, does not run again on every load.
local function completed_this_session(scoop_name)
    return completion_times[scoop_name] ~= nil
end

local function enforce_blacklist()
    for flag_id, reason in pairs(FLAG_BLACKLIST) do
        -- Skip 300 while player is entering hideout (392 on, 355 not yet)
        if flag_id == 300 and raw_check_flag(392) and not raw_check_flag(355) then
        elseif raw_check_flag(flag_id) then
            if raw_set_flag_off(flag_id) then
                if verbose_logging then
                    M.log(string.format("Blacklist: disabled flag %d (%s)", flag_id, reason))
                end
            end
        end
    end
end

-- The legacy write loops. Authoritative while the reconciler runs in
-- shadow mode; deleted once shadow shows sustained agreement.
local function enforce_flags_legacy()
    -- Overtime enforces nothing but queen spawning. See the note in
    -- FlagPolicies where the endgame policy used to be.
    if State.is_endgame_reached() then
        enforce_queen_spawning()
        return
    end

    enforce_blacklist()
    enforce_queen_spawning()

    -- Ensure post-Jessie flags stay enabled (267 = progression; 265 and 315
    -- excluded -- see POST_JESSIE_FLAGS and enforce_queen_spawning)
    if State.is_activated() then
        local post_jessie_flags = { table.unpack(POST_JESSIE_FLAGS) }
        -- Savior mode (without ScoopSanity): force flag 270 always-on so the
        -- EP-shutter cutscene plays naturally when the player walks into EP.
        -- Under ScoopSanity the shutters are held open by flooring game
        -- flow (hold_ep_shutter_flow) so the cutscene plays once and
        -- doesn't loop after CASCADE_FLAGS clears 270.
        if goal_mode == 2 and not scoop_sanity_enabled then
            table.insert(post_jessie_flags, 270)
        end
        for _, fid in ipairs(post_jessie_flags) do
            if not raw_check_flag(fid) then
                raw_set_flag_on(fid)
                if verbose_logging then
                    M.log(string.format("Enforced post-Jessie flag %d", fid))
                end
            end
        end
    end

    -- NOTE: Flag 276 (Entrance Plaza door / Rescue the Professor) management
    -- has been moved to on_frame() so it runs regardless of scoop_sanity_enabled.

    -- Toggle flag 355 based on area: ON in North Plaza, OFF in Carlito's Hideout.
    -- While Hideout is active (received + not completed), skip area toggling
    -- so the game can manage 355 on its own (it enables 355 for a cutscene).
    -- The one-time disable at unlock (disable_on_unlock) ensures 355 starts OFF.
    if State.is_activated() then
        local hideout_active = received_scoops["Hideout"]
                           and not completed_scoops["Hideout"]
        if not hideout_active then
            local area = get_current_area_index()
            if area == AREA.NORTH_PLAZA then
                if not raw_check_flag(355) then
                    currently_unlocking = true
                    raw_set_flag_on(355)
                    currently_unlocking = false
                    if verbose_logging then
                        M.log("Area toggle: enabled flag 355 (player in North Plaza)")
                    end
                end
            elseif area == AREA.HIDEOUT then
                if raw_check_flag(355) then
                    raw_set_flag_off(355)
                    if verbose_logging then
                        M.log("Area toggle: disabled flag 355 (player in Carlito's Hideout)")
                    end
                end
            end
        end
    end

    -- Simone will not follow unless 295 says Isabela is in the Security Room.
    -- Holding the cascade is not enough on its own: by the time the player
    -- walks up, the sweep has already cleared it. Set it while they are next
    -- to her, the same way flag 301 is handled in the Hideout.
    if State.is_activated() and player_is_with_simone() and not raw_check_flag(SIMONE_FLAG) then
        currently_unlocking = true
        raw_set_flag_on(SIMONE_FLAG)
        currently_unlocking = false
        if verbose_logging then
            M.log("Area toggle: enabled flag 295 (player with Simone Ravendark)")
        end
    end

    -- After "A Strange Group" is completed, keep the Raincoat cult spawning.
    -- Suppress completion/death flags but enforce the three cult-spawn flags.
    -- Flags auto-re-enabled by 326 (1222, 327, 1157, 3722, 1217, 1219, 1221, 1223, 3600)
    -- are left alone -- the game handles those.
    -- Cult Limited instead keeps them in Colby's outside the boss room.
    if completed_scoops["A Strange Group"] then
        if M.is_cult_limited_enabled() then
            -- Cult Limited: keep cultists in Colby's (s503) by clearing the
            -- spawn flag everywhere else -- keyed on scene, not area, since
            -- door-rando can reroute the theater exit.
            local scene = get_current_scene()
            if scene and not scene:find("s503") and raw_check_flag(2063) then
                raw_set_flag_off(2063)
                if verbose_logging then
                    M.log("Cult Limited: cleared flag 2063 outside Colby's (" .. scene .. ")")
                end
            end
        else
            for _, fid in ipairs(CULT_ON) do
                if not raw_check_flag(fid) then
                    currently_unlocking = true
                    raw_set_flag_on(fid)
                    currently_unlocking = false
                    if verbose_logging then
                        M.log(string.format("Cult respawn: enabled flag %d", fid))
                    end
                end
            end
            for _, fid in ipairs(CULT_OFF) do
                if raw_check_flag(fid) then
                    raw_set_flag_off(fid)
                    if verbose_logging then
                        M.log(string.format("Cult respawn: suppressed flag %d", fid))
                    end
                end
            end
        end
    end

    if door_randomizer_enabled and not raw_check_flag(514) then
        currently_unlocking = true
        raw_set_flag_on(514)
        currently_unlocking = false
        if verbose_logging then
            M.log("DoorRandomizer: re-enabled flag 514")
        end
    end

    if not State.is_activated() then
        for flag_id, scoop_name in pairs(ALL_SIDE_SCOOP_FLAGS) do
            if raw_check_flag(flag_id) then
                if raw_set_flag_off(flag_id) then
                    if verbose_logging then
                        M.log(string.format("Pre-activation: suppressed flag %d ('%s')",
                            flag_id, scoop_name))
                    end
                end
            end
        end
        return
    end

    for flag_id, _ in pairs(pending_suppress) do
        local scoop_name = CONTROLLED_FLAGS[flag_id]
        if scoop_name and is_protected_primary(flag_id, scoop_name) then
            if verbose_logging then
                M.log(string.format("Protected primary flag %d (%s) -- skipping suppression",
                    flag_id, scoop_name))
            end
        elseif scoop_name and is_in_completion_grace(scoop_name) then
            if verbose_logging then
                M.log(string.format("Grace period: skipping flag %d (%s)", flag_id, scoop_name))
            end
        elseif raw_check_flag(flag_id) then
            raw_set_flag_off(flag_id)
            if verbose_logging then
                M.log(string.format("Suppressed hook-flagged flag %d (%s)",
                    flag_id, scoop_name or "?"))
            end
        end
    end
    pending_suppress = {}

    -- Controlled flags: ON if scoop received + not completed, OFF otherwise
    local disabled_count = 0
    for flag_id, scoop_name in pairs(CONTROLLED_FLAGS) do
        local should_be_on = (received_scoops[scoop_name] == true)
                         and (not completed_scoops[scoop_name])

        if is_protected_primary(flag_id, scoop_name) then
            -- Leave this flag entirely alone; the game manages it.
        elseif should_be_on then
            if not raw_check_flag(flag_id) then
                currently_unlocking = true
                raw_set_flag_on(flag_id)
                currently_unlocking = false
                if verbose_logging then
                    M.log(string.format("Re-enabled controlled flag %d for active '%s'",
                        flag_id, scoop_name))
                end
            end
        else
            if not is_in_completion_grace(scoop_name)
               and raw_check_flag(flag_id) then
                raw_set_flag_off(flag_id)
                disabled_count = disabled_count + 1
                if verbose_logging then
                    M.log(string.format("Disabled controlled flag %d (%s)", flag_id, scoop_name))
                end
            end
        end
    end

    if disabled_count > 0 and not verbose_logging then
        M.log(string.format("Disabled %d controlled flags", disabled_count))
    end

    -- Cascade: clear byproduct flags for inactive missions
    local cascade_count = 0
    local cascade_details = {}
    for flag_id, owner_scoop in pairs(CASCADE_FLAGS) do
        local mission_active = received_scoops[owner_scoop] and not completed_scoops[owner_scoop]
        -- 295 is Santa Cabeza's byproduct but also what Simone checks, so it
        -- stays on while the player is next to her (see SIMONE_BOX).
        local held = (flag_id == SIMONE_FLAG) and player_is_with_simone()
        if not mission_active and not held
            and not is_in_completion_grace(owner_scoop) and raw_check_flag(flag_id) then
            raw_set_flag_off(flag_id)
            cascade_count = cascade_count + 1
            table.insert(cascade_details, string.format("%d(%s)", flag_id, owner_scoop))
            if verbose_logging then
                M.log(string.format("Cascade: cleared flag %d (%s)", flag_id, owner_scoop))
            end
        end
    end
    if cascade_count > 0 and not verbose_logging then
        -- Dedup: only log when the set of cleared flags changes. Otherwise
        -- the Post-Jessie flag 270 oscillation in Savior mode spams the
        -- log every frame.
        table.sort(cascade_details)
        local sig = table.concat(cascade_details, ",")
        if sig ~= _last_cascade_signature then
            M.log(string.format("Cascade: cleared %d flags: %s",
                cascade_count, table.concat(cascade_details, ", ")))
            _last_cascade_signature = sig
        end
    elseif cascade_count == 0 then
        _last_cascade_signature = nil   -- reset so a future clearing re-logs
    end

    -- disable_flags for all active scoops (Main, Psychopath, etc.)
    for scoop_name, _ in pairs(received_scoops) do
        if not completed_scoops[scoop_name] then
            local data = SCOOP_DATA[scoop_name]
            if data and data.disable_flags then
                for _, flag_id in ipairs(data.disable_flags) do
                    if raw_check_flag(flag_id) then
                        raw_set_flag_off(flag_id)
                        if verbose_logging then
                            M.log(string.format("Disable_flag: turned off %d for active '%s'",
                                flag_id, scoop_name))
                        end
                    end
                end
            end
        end
    end

    local conflict_blocked = get_all_conflict_blocked_flags()
    for flag_id, scoop_name in pairs(conflict_blocked) do
        if raw_check_flag(flag_id) then
            if raw_set_flag_off(flag_id) then
                if verbose_logging then
                    M.log(string.format("Conflict suppressed flag %d ('%s' blocked by group)",
                        flag_id, scoop_name))
                end
            end
        end
    end

    -- Suppress side scoops blocked by an active main scoop (crash prevention)
    for _, side_list in pairs(MAIN_BLOCKS_SIDE) do
      for _, side_name in ipairs(side_list) do
        local blocked, active_blocker = State.is_blocked_by_active_main(side_name)
        if blocked then
            local data = SCOOP_DATA[side_name]
            if data and data.flags then
                for _, flag_id in ipairs(data.flags) do
                    if flag_id and flag_id ~= 0 and raw_check_flag(flag_id) then
                        raw_set_flag_off(flag_id)
                        if verbose_logging then
                            M.log(string.format("Main-blocked: suppressed flag %d ('%s' blocked by active '%s')",
                                flag_id, side_name, active_blocker))
                        end
                    end
                end
            end
        end
      end
    end

    -- Re-enable flags for active side scoops
    for scoop_name, _ in pairs(received_scoops) do
        if not completed_scoops[scoop_name] then
            local data = SCOOP_DATA[scoop_name]
            if data and data.category ~= "Main" and data.flags then
                local blocked = is_conflict_blocked(scoop_name) or is_blocked_by_active_main(scoop_name) or not has_prerequisites_met(scoop_name)
                if not blocked then
                    for _, flag_id in ipairs(data.flags) do
                        if flag_id and flag_id ~= 0 then
                            if not raw_check_flag(flag_id) then
                                currently_unlocking = true
                                if raw_set_flag_on(flag_id) then
                                    if verbose_logging then
                                        M.log(string.format("Re-enabled flag %d for active '%s'",
                                            flag_id, scoop_name))
                                    end
                                end
                                currently_unlocking = false
                            end
                        end
                    end
                end
            end
        end
    end

end

------------------------------------------------------------
-- Flag reconciler. Policies declare desired flag state; the reconciler
-- resolves claims by priority and (in active mode) writes the diff. In
-- shadow mode the legacy loops stay authoritative and it just logs any
-- divergence ("SHADOW DIVERGENCE" lines).
------------------------------------------------------------

-- Default active. The earlier cutover's twins-no-spawn was root-caused to
-- holding 265 on during activation (engine marks the scoop active without
-- creating the survivor's NpcBaseInfo, persisted); 265 is no longer
-- steady-state enforced. drap_reconciler("shadow") reverts live.
local RECON = {}
RECON.mode = "active"   -- off | shadow | active
RECON.policies = nil
RECON.last_stats = nil

RECON.io = {
    read = raw_check_flag,
    set = function(fid, on, shielded)
        if shielded then currently_unlocking = true end
        if on then raw_set_flag_on(fid) else raw_set_flag_off(fid) end
        if shielded then currently_unlocking = false end
    end,
}

local function get_reconciler_policies()
    if not RECON.policies then
        RECON.policies = FlagPolicies.build({
            scoop_data = SCOOP_DATA,
            controlled_flags = CONTROLLED_FLAGS,
            cascade_flags = CASCADE_FLAGS,
            all_side_scoop_flags = ALL_SIDE_SCOOP_FLAGS,
            blacklist = FLAG_BLACKLIST,
            protected_primary_flags = PROTECTED_PRIMARY_FLAGS,
            main_blocks_side = MAIN_BLOCKS_SIDE,
            post_jessie_flags = POST_JESSIE_FLAGS,
            queen_spawn_flag = QUEEN_SPAWN_FLAG,
            cult_on = CULT_ON,
            cult_off = CULT_OFF,
        })
    end
    return RECON.policies
end

-- Reconciler findings go to the console + re2_framework_log.txt (M.log)
-- AND into the flag-trace JSONL, where the offline analyzer sees them
-- alongside the flag transitions that caused them.
local function reconciler_log(msg)
    M.log(msg)
    local rec = _G.AP and _G.AP.FlagTraceRecorder
    if rec and rec.note then pcall(rec.note, msg) end
end

local function build_reconciler_ctx()
    update_transition_grace()
    return {
        activated = State.is_activated(),
        queens_unlocked = queens_unlocked(),
        endgame = State.is_endgame_reached(),
        scoop_sanity = scoop_sanity_enabled,
        cult_limited = cult_limited_enabled,
        scene = get_current_scene(),   -- for the Cult Limited policy
        goal_mode = goal_mode,
        door_randomizer = door_randomizer_enabled,
        area = get_current_area_index(),
        hideout_area = AREA.HIDEOUT,
        north_plaza_area = AREA.NORTH_PLAZA,
        paradise_area = AREA.PARADISE_PLAZA,
        world_stable = M.is_world_stable and M.is_world_stable() or false,
        check_flag = raw_check_flag,
        never_off = ScoopFinish.never_off,
        in_grace = function(name)
            return is_in_completion_grace(name) or State.progress_hold(name)
        end,
        completed_this_session = completed_this_session,
        is_active = State.is_active,
        is_completed = State.is_completed,
        is_conflict_blocked = State.is_conflict_blocked,
        is_blocked_by_active_main = State.is_blocked_by_active_main,
        has_prerequisites_met = State.has_prerequisites_met,
        in_transition_grace = in_transition_grace,
        chain_disp_flag = (function()
            local cur = State.get_current_chain_scoop()
            local data = cur and SCOOP_DATA[cur]
            return data and data.disp_flag or nil
        end)(),
    }
end

local function enforce_flags()
    if not enforcement_enabled then return end
    if not scoop_sanity_enabled then return end

    local now = os.clock()
    if now - last_enforcement_time < ENFORCEMENT_COOLDOWN then return end
    last_enforcement_time = now

    -- A load can bring in a pre-Jessie world (a new game, or an older save)
    -- while the last run's activation still stands: the new-game check waits
    -- for the inventory and the reload detector for a 2 s dwell. Enforcing in
    -- that gap wrote the old run's flags into the opening -- The Last Resort's
    -- 294 played its Security Room video in a new game and Jessie never came
    -- (RobaRising 2026-10-02). Activation follows Jessie, so wait for her.
    if State.is_activated() and not forced_activation
        and raw_check_flag(JESSIE_FLAG) ~= true then
        return
    end

    -- A goal ending is jumping the story itself (EndingSequence.is_jumping):
    -- its flags are not ours to correct.
    local Ending = AP and AP.effects and AP.effects.EndingSequence
    if Ending and Ending.is_jumping and Ending.is_jumping() then return end

    if RECON.mode == "active" then
        -- The controlled-off claims subsume hook-flagged suppression;
        -- drop the queue so it can't grow unbounded.
        pending_suppress = {}
        RECON.last_stats = Reconciler.tick(
            get_reconciler_policies(), build_reconciler_ctx(),
            RECON.io, "active", reconciler_log)
        return
    end

    enforce_flags_legacy()

    if RECON.mode == "shadow" then
        RECON.last_stats = Reconciler.tick(
            get_reconciler_policies(), build_reconciler_ctx(),
            RECON.io, "shadow", reconciler_log)
    end
end

function M.set_reconciler_mode(mode)
    if mode ~= "off" and mode ~= "shadow" and mode ~= "active" then
        M.log("Reconciler mode must be off | shadow | active")
        return false
    end
    RECON.mode = mode
    Reconciler.reset_log_dedup()
    M.log("Reconciler mode: " .. mode)
    return true
end

function M.get_reconciler_mode() return RECON.mode end
function M.get_reconciler_stats() return RECON.last_stats end

local function install_hooks()
    if hooks_installed or hook_install_attempted then return end
    hook_install_attempted = true

    local efm_td = sdk.find_type_definition("app.solid.gamemastering.EventFlagsManager")
    if not efm_td then
        M.log("ERROR: Could not find EventFlagsManager type")
        return
    end

    local ev_flag_on_method = efm_td:get_method("evFlagOn")
    if not ev_flag_on_method then
        M.log("ERROR: Could not find evFlagOn method")
        return
    end

    local hook_ok = pcall(function()
        sdk.hook(
            ev_flag_on_method,
            function(args)
                local flag_id = sdk.to_int64(args[3]) & 0xFFFFFFFF

                if currently_unlocking then
                    -- Our own unlock writes flags, so the hook stands down to
                    -- avoid reacting to itself. A real completion landing in
                    -- that window is discarded outright, and the engine will
                    -- not raise the flag again -- so say so, or the check just
                    -- goes missing and looks like the game was slow.
                    local dropped = COMPLETION_FLAGS[flag_id]
                    if dropped and not completed_scoops[dropped.scoop]
                            and not _logged_suppressions[dropped.event] then
                        _logged_suppressions[dropped.event] = true
                        M.log(string.format(
                            "COMPLETION flag %d -> '%s' arrived while unlocking"
                                .. " another scoop -- NOT counted",
                            flag_id, dropped.event))
                    end
                    return args
                end

                if FLAG_BLACKLIST[flag_id] then
                    if verbose_logging then
                        M.log(string.format("Blacklist: blocked flag %d in hook", flag_id))
                    end
                end

                local completion = COMPLETION_FLAGS[flag_id]
                if completion and not completed_scoops[completion.scoop] then
                    -- ScoopSanity guard: a main scoop counts as completed only
                    -- once its AP item is received AND the mission is finished.
                    -- Suppress the check when the item isn't received yet --
                    -- e.g. the EP-shutter flow floor opens the
                    -- cutscene early and fires 2308 before Backup for Brad has
                    -- arrived. We don't mark _logged_completion_events, so the
                    -- legitimate completion can still fire later.
                    -- Not in Overtime: the 72-hour mains are behind the
                    -- player, and clearing one of their completion flags
                    -- there tells the game a scene it already played has not
                    -- happened. This guard is separate from the enforcement
                    -- loop's because this runs from the evFlagOn hook.
                    -- Is this the event that FINISHES the scoop, or one of
                    -- its steps?
                    --
                    -- COMPLETION_FLAGS carries the owning scoop on every row,
                    -- including the sub-events. The Last Resort has five bomb
                    -- pickups and a completion, all six tagged "The Last
                    -- Resort" -- so picking up the FIRST bomb completed the
                    -- whole scoop, stopped the other four sending, and the
                    -- cutscene never played. Only a declared completion event
                    -- finishes a scoop.
                    local owner = completion.scoop and SCOOP_DATA[completion.scoop]
                    local finishes_scoop = completion.scoop
                        and (COMPLETION_EVENT_TO_SCOOP[completion.event]
                                == completion.scoop
                             or (owner and owner.flag_completion_event
                                 == completion.event))
                    if finishes_scoop and owner and owner.category == "Main" then
                        main_finishes_seen = main_finishes_seen + 1
                    end

                    local ss_block = scoop_sanity_enabled
                                  and not State.is_endgame_reached()
                                  and finishes_scoop
                                  and SCOOP_DATA[completion.scoop]
                                  and SCOOP_DATA[completion.scoop].category == "Main"
                                  and not received_scoops[completion.scoop]
                    if ss_block then
                        -- Logged plainly, not just under verbose: this is the
                        -- other way a completion goes quiet, and telling it
                        -- apart from a slow game is impossible after the fact.
                        -- Once per event, though -- the engine re-asserts the
                        -- flag every frame and we clear it every frame back.
                        if not _logged_suppressions[completion.event] then
                            _logged_suppressions[completion.event] = true
                            M.log(string.format(
                                "ScoopSanity guard: flag %d -> '%s' suppressed ('%s' not yet received as AP item)",
                                flag_id, completion.event, completion.scoop))
                        end
                        -- Clear next frame, not here: the engine's evFlagOn
                        -- body runs after we return and would re-set the flag.
                        -- Clearing later restores the off->on transition for
                        -- the legitimate completion.
                        pending_flag_clears[flag_id] = true
                    elseif not _logged_completion_events[completion.event] then
                        -- Dedup once per event per session: the engine re-asserts
                        -- event-only flags every frame, which would otherwise
                        -- spam the log and resend the (idempotent) AP check.
                        _logged_completion_events[completion.event] = true
                        M.log(string.format("%s: Flag %d -> '%s'",
                            finishes_scoop and "COMPLETION" or "STEP",
                            flag_id, completion.event))
                        if finishes_scoop then
                            -- Queued, not applied here: the Overtime start writes
                            -- about fourteen completion flags in a burst on the
                            -- loader thread, and completing scoops from inside
                            -- the hook crashed SCQManager::checkQueStart. The
                            -- frame drains it in arrival order.
                            if not pending_completions_set[completion.scoop] then
                                pending_completions_set[completion.scoop] = true
                                pending_completions[#pending_completions + 1] = completion.scoop
                            end
                        end
                        pending_checks[#pending_checks + 1] = {
                            completion.event, flag_id, completion.scoop }
                    end
                end

                -- Zombie Jessie dead (every seed, not just ScoopSanity). A goal
                -- ending writes this flag itself without a fight, so only a
                -- write with no ending in flight is the player's kill.
                if flag_id == 1311 and not snuff_shot_j_sent then
                    local ok_e, Ending = pcall(require, "DRAP/effects/EndingSequence")
                    local ending = ok_e and Ending and ((Ending.is_pending and Ending.is_pending())
                        or (Ending.is_jumping and Ending.is_jumping()))
                    if not ending then
                        snuff_shot_j_sent = true
                        pending_checks[#pending_checks + 1] = {
                            "Snuff Shot J - Kill Zombie Jessie", flag_id, nil }
                    end
                end

                -- ScoopSanity-only: flag triggers, time skips, and controlled flag suppression
                if scoop_sanity_enabled then
                    -- Applied on the frame, not here: the title-menu Overtime
                    -- start writes 355 in its burst, and this cleared the
                    -- game's own 300 from the loader thread.
                    if FLAG_TRIGGERS[flag_id] then
                        pending_triggers[#pending_triggers + 1] = flag_id
                    end

                    local skip = ENDING_JUMP_TRIGGERS[flag_id]
                    if skip and not time_skips_fired[flag_id] then
                        local ok_e, Ending = pcall(require, "DRAP/effects/EndingSequence")
                        -- A goal ending already in flight owns the run's
                        -- finish. The Psycho sequence SETS 1311 itself, and
                        -- this hook fires on the write -- so without this
                        -- check, asking for the Psycho ending immediately
                        -- triggered Ending A instead, from inside the flag
                        -- write, before the Psycho flags had all gone on.
                        if ok_e and Ending and ((Ending.is_pending and Ending.is_pending())
                                or (Ending.is_jumping and Ending.is_jumping())) then
                            time_skips_fired[flag_id] = true
                            M.log(string.format(
                                "Ending jump: flag %d (%s) ignored -- a goal"
                                .. " ending is already pending",
                                flag_id, skip.name))
                        else
                            time_skips_fired[flag_id] = true
                            M.log(string.format("Ending jump: flag %d (%s)",
                                flag_id, skip.name))
                            if ok_e and Ending and Ending.jump_to_ending_a then
                                Ending.jump_to_ending_a()
                            else
                                M.log("EndingSequence unavailable -- the run will not end itself")
                            end
                        end
                    end

                    if CONTROLLED_FLAGS[flag_id] then
                        local scoop_name = CONTROLLED_FLAGS[flag_id]
                        if is_protected_primary(flag_id, scoop_name) then
                            if verbose_logging then
                                M.log(string.format("Hook: allowing protected primary %d (%s)",
                                    flag_id, scoop_name))
                            end
                        elseif is_in_completion_grace(scoop_name) then
                            if verbose_logging then
                                M.log(string.format("Hook: grace period for flag %d (%s)",
                                    flag_id, scoop_name))
                            end
                        else
                            pending_suppress[flag_id] = true
                            if verbose_logging then
                                M.log(string.format("Hook: flagging controlled flag %d (%s) for suppression",
                                    flag_id, scoop_name))
                            end
                        end
                    end
                end

                return args
            end,
            function(retval) return retval end
        )
    end)

    if hook_ok then
        hooks_installed = true
        M.log("evFlagOn hook installed")
    else
        M.log("ERROR: Failed to hook evFlagOn")
    end
end

local function get_chain_position(scoop_name)
    return State.get_chain_position(scoop_name)
end

local function activate_ap(reason)
    if State.is_activated() then return false end
    State.set_activated(true)
    M.log(reason or "AP enforcement activated")
    -- Enable flags needed after Meet Jessie
    local post_jessie_flags = { 265, 267, 514 }
    -- Savior mode (without ScoopSanity): fire flag 270 immediately so the
    -- EP-shutter cutscene plays naturally on EP entry. Under ScoopSanity,
    -- the flow floor (hold_ep_shutter_flow) handles it
    -- so it fires once and doesn't loop after the cascade clears the flag.
    if goal_mode == 2 and not scoop_sanity_enabled then
        table.insert(post_jessie_flags, 270)
    end
    for _, fid in ipairs(post_jessie_flags) do
        if not raw_check_flag(fid) then
            raw_set_flag_on(fid)
            M.log(string.format("Post-Jessie: enabled flag %d", fid))
        end
    end
    State.on_activated()
    if CALLBACKS.on_ap_activated then pcall(CALLBACKS.on_ap_activated) end
    -- If the player is already standing in a fixup-eligible scene (e.g. s136
    -- when Jessie is met), apply now since onLoadMapEvent won't fire again.
    if _G.AP and _G.AP.SceneFixups and _G.AP.SceneFixups.apply_for_current_scene then
        pcall(_G.AP.SceneFixups.apply_for_current_scene)
    end
    save_state()
    return true
end

local function process_milestone(event_desc)
    local milestone = MILESTONE_EVENTS[event_desc]
    if not milestone then return false end

    if milestone == "activate" and scoop_sanity_enabled then
        return activate_ap("MILESTONE: AP enforcement activated (Meet Jessie)")

    elseif milestone == "time_freeze" and scoop_sanity_enabled and not State.is_time_frozen() then
        State.set_time_frozen(true)
        M.log("MILESTONE: Time freeze triggered (ScoopSanity)")

        if CALLBACKS.on_time_freeze then
            pcall(CALLBACKS.on_time_freeze)
        end
        save_state()
        return true
    end

    return false
end

-- Engine-side effects of a scoop unlock: disable lists, the Backup for
-- Brad EP-shutter reset, then the mission flags themselves. Runs as
-- State's on_unlock callback -- all eligibility/deferral decisions are
-- made in ScoopState.request_unlock before this fires.
local function apply_unlock_writes(scoop_name, scoop)
    -- Overtime has no use for an armed 72-hour mission, and unlocks are
    -- driven by the ledger, which is per slot and survives a new game. Checked
    -- before anything else: the flag clears below used to run first, so
    -- every launch's unlock replay cleared story flags in Overtime (Kent's
    -- 2541/2542/1155, 292, Hideout's 304/355), and the return sat after
    -- currently_unlocking was set, leaving it set -- the event hook then
    -- ignored every tracked location, "Get bit!" included (drap_20260825).
    if State.is_endgame_reached() then
        M.log(string.format("Skipped unlocking '%s' -- Overtime writes no flags",
            scoop_name))
        return
    end

    currently_unlocking = true

    -- disable_flags BEFORE enabling mission flags -- prevents stale flags from
    -- triggering immediate completion (e.g. 292 left over from Santa Cabeza).
    -- disable_on_unlock is the same but only fires here (not in the enforcement
    -- loop), so the game can re-enable the flag later (e.g. 355 for Hideout cutscene).
    for _, list in ipairs({ scoop.disable_flags, scoop.disable_on_unlock }) do
        if list then
            for _, flag_id in ipairs(list) do
                if raw_check_flag(flag_id) then
                    raw_set_flag_off(flag_id)
                    M.log(string.format("Disabled conflicting flag %d for '%s'", flag_id, scoop_name))
                end
            end
        end
    end

    -- Backup for Brad: conditional EP-shutter reset. A pre-fired 270 (with
    -- 765/2280 set) leaves the shutters open, so the natural flow can't replay
    -- the cutscene and COMPLETION_FLAGS[270] never fires -- clear all three so
    -- the mission runs vanilla-style. BUT skip if any later main already
    -- completed (Backup is vanilla's first): the open shutters are now
    -- post-progression state and re-closing them breaks late-game traversal.
    if scoop_name == "Backup for Brad" then
        local blocker = find_completed_main_scoop()
        if blocker then
            M.log(string.format("Backup for Brad: skipping EP-shutter reset (later main scoop '%s' already completed)",
                blocker))
        else
            for _, fid in ipairs({ 270, 765, 2280 }) do
                if raw_check_flag(fid) then
                    raw_set_flag_off(fid)
                    M.log(string.format("Cleared EP-shutter flag %d for Backup for Brad unlock", fid))
                end
            end
        end
    end

    local count = 0

    if scoop.category == "Main" then
        if scoop.primary_flag and raw_set_flag_on(scoop.primary_flag) then
            count = count + 1
        end
        if scoop.secondary_flags then
            for _, flag_id in ipairs(scoop.secondary_flags) do
                if raw_set_flag_on(flag_id) then count = count + 1 end
            end
        end
        M.log(string.format("Unlocked MAIN '%s' (%d flags, primary=%d)",
            scoop_name, count, scoop.primary_flag or 0))

        -- On-screen mission announcement via DRAP toast. The engine's own
        -- case box can't be retargeted safely -- its levers (scenario start
        -- flags, including NPC-killer 300 for case 8) carry world side effects
        -- -- so the box may still show the vanilla case; this names the real
        -- current mission.
        local notify = _G.AP and _G.AP.Notify
        if notify and notify.info then
            local desc = SCOOP_DESCRIPTIONS[scoop_name]
            local where = desc and desc.location and (" -- " .. desc.location) or ""
            pcall(notify.info, "Current Mission: " .. scoop_name .. where,
                { channel = "drap_mission" })
        end
    elseif scoop.chain_managed then
        -- KentChain is the ONLY flag writer for the Kent days. Writing the
        -- start set here started the day instantly (player in the area),
        -- and KentChain's debounced arm then wiped the freshly started
        -- sequence and replayed the meet cutscene (measured 2026-08-21).
        -- Delegate the whole arm -- residue cleanup + start set -- so the
        -- day starts exactly once, at unlock.
        local kc = _G.AP and _G.AP.effects and _G.AP.effects.KentChain
        local ok, armed = false, false
        if kc and kc.arm_for_unlock then
            ok, armed = pcall(kc.arm_for_unlock, scoop_name)
        end
        if ok and armed then
            M.log(string.format("Unlocked %s '%s' (chain-managed, armed via KentChain)",
                scoop.category, scoop_name))
        else
            M.log(string.format("Unlocked %s '%s' (chain-managed; KentChain will arm on tick)",
                scoop.category, scoop_name))
        end
    else
        local flags = scoop.flags
        -- The Cult arriving after Sean is dead: its scoop start (787) and the
        -- cult spawn flag (811) would start the cult all over again, which is
        -- what a player with Cult Limited saw after killing Sean (report,
        -- 2026-09-19 log: The Cult received ten minutes after Defeat Sean).
        -- Jennifer Gorman still has to be rescuable, so only her own start
        -- flag goes on. 2699 is hers by the scoops' layout: each cult scoop
        -- is scoop start + 811 + one start per survivor, and A Strange
        -- Group's five survivors take 2700-2704.
        if scoop_name == CULT_SCOOP and completed_scoops[STRANGE_GROUP_SCOOP] then
            flags = { JENNIFER_START_FLAG }
            M.log(string.format(
                "'%s' after Sean's death -- Jennifer only (flag %d), the cult is not restarted",
                scoop_name, JENNIFER_START_FLAG))
        end
        if flags then
            for _, flag_id in ipairs(flags) do
                if flag_id and flag_id ~= 0 and raw_set_flag_on(flag_id) then
                    count = count + 1
                end
            end
        end
        M.log(string.format("Unlocked %s '%s' (%d flags)",
            scoop.category, scoop_name, count))
    end

    currently_unlocking = false
end

-- Wire the pure state machine to this module's engine adapters. Must run
-- after the locals it captures (raw_check_flag,
-- apply_unlock_writes, save_state) are defined.
-- Scoop -> the area codes it needs reachable, from drdr_shared.json's
-- required_regions. Region names are mapped through the areas table so the
-- rules and the mod stay keyed on the same list.
-- Scoop -> the split keys its route needs, from drdr_shared.json. Only
-- consulted when Split Keys is on; the other modes have no such items.
local function build_split_key_doors()
    local out, n = {}, 0
    for _, scoop in ipairs(SharedData.scoops()) do
        local keys = scoop.required_split_keys
        if scoop.name and keys and #keys > 0 then
            out[scoop.name] = keys
            n = n + 1
        end
    end
    M.log(string.format("Split-key routes loaded for %d scoop(s)", n))
    return out
end

local function build_region_requirements()
    local code_for = {}
    for _, area in ipairs(SharedData.areas()) do
        if area.name and area.scene_code then
            code_for[area.name] = area.scene_code
        end
    end
    local out, n = {}, 0
    for _, scoop in ipairs(SharedData.scoops()) do
        local regions = scoop.required_regions
        if scoop.name and regions and #regions > 0 then
            local codes = {}
            for _, region in ipairs(regions) do
                local code = code_for[region]
                if code then
                    codes[#codes + 1] = code
                else
                    M.log(string.format(
                        "region requirement '%s' for '%s' has no area code",
                        tostring(region), tostring(scoop.name)))
                end
            end
            if #codes > 0 then
                out[scoop.name] = codes
                n = n + 1
            end
        end
    end
    M.log(string.format("Region requirements loaded for %d scoop(s)", n))
    return out
end

-- Backup for Brad ends with Brad walking himself out of Entrance Plaza.
-- Starting the next main scoop before he is gone -- the any-order Start
-- button, or the chain's next item landing -- rewrites the story flags
-- under him and he stands there for good (tester report). Main-scoop
-- unlocks are held until the player has left Entrance Plaza and no Brad
-- record is still placed there. The record check is capped after the
-- player leaves, so a lingering record cannot hold the story forever.
BRAD.STYPES = { 33, 37, 60, 68, 69, 70 }
BRAD.SETTLE_CAP_SECONDS = 90.0
BRAD.player_left_at = nil

local function brad_still_leaving()
    if not M.is_scoop_completed("Backup for Brad") then return nil end
    -- Any later main done means Brad is long gone.
    for name, data in pairs(SCOOP_DATA) do
        if data.category == "Main" and name ~= "Backup for Brad"
            and M.is_scoop_completed(name) then
            return nil
        end
    end
    if get_current_area_index() == AREA.ENTRANCE_PLAZA then
        BRAD.player_left_at = nil
        return "Brad is still leaving Entrance Plaza"
    end
    BRAD.player_left_at = BRAD.player_left_at or os.clock()
    if os.clock() - BRAD.player_left_at > BRAD.SETTLE_CAP_SECONDS then return nil end
    local mgr = sdk.get_managed_singleton("app.solid.gamemastering.NpcManager")
    if not mgr then return nil end
    for _, stype in ipairs(BRAD.STYPES) do
        local info = Shared.safe(function() return mgr:call("searchInformation", stype) end)
        if info then
            local dead = Shared.safe(function() return info:call("isDead") end)
            local area = Shared.to_int(Shared.safe(function() return info:get_field("mAreaNo") end))
            if dead ~= true and area == AREA.ENTRANCE_PLAZA then
                return "Brad has not left Entrance Plaza yet"
            end
        end
    end
    return nil
end

-- Scoop name -> AP item it waits for. Filled from slot_data (set_camera_item).
-- A field, not a local: this chunk is at Lua's 200-local limit.
M.item_requirements = {}
-- Scoop name -> function naming what it still waits for, or nil when it can
-- start. Filled from slot_data (set_outtake_gate).
M.scoop_holds = {}

State.init({
    scoop_data = SCOOP_DATA,
    conflict_groups = CONFLICT_GROUPS,
    main_blocks_side = MAIN_BLOCKS_SIDE,
    prerequisites = SCOOP_PREREQUISITES,
    flag_prerequisites = SCOOP_FLAG_PREREQUISITES,
    flag_prereq_bypass = {},
    -- Hideout used to wait on "Carlito's Hideout Key" by name, which does not
    -- exist under Split Keys. Its required_regions already include Carlito's
    -- Hideout, and reaching that asks the right question in every mode.
    item_requirements = M.item_requirements,
    scoop_holds = M.scoop_holds,
    chain_final = "The Facts",
    log = M.log,
    now = os.clock,
    check_flag = raw_check_flag,
    has_item = function(item_name)
        local bridge = AP and AP.AP_BRIDGE
        return (bridge and bridge.has_item_name and bridge.has_item_name(item_name)) == true
    end,
    on_unlock = apply_unlock_writes,
    -- The opening is over once Frank is out of the Entrance Plaza siege:
    -- flags 263 and 264 (the "past the stairs" pair the time freeze reads,
    -- NEW_GAME_FLAGS) go on while he is still in the plaza, a minute or so
    -- before the cutscene takes him back upstairs, so they are not enough
    -- alone. Only an explicit true on both, and a known area that is not
    -- the Entrance Plaza.
    prologue_done = function()
        if raw_check_flag(263) ~= true or raw_check_flag(264) ~= true then return false end
        local area = get_current_area_index()
        return area ~= nil and area ~= AREA.ENTRANCE_PLAZA
    end,
    on_state_changed = function() save_state() end,
    -- A pre-Jessie world on the same seed is a new world. The state machine
    -- reopens completed survivor scoops; the two modules that remember who
    -- was rescued have to forget as well, or the first world's rescues keep
    -- completing scoops (SurvivorScoopCompletion) and swallowing the second
    -- world's rescue callbacks (NpcTracker's dedupe).
    on_world_reset = function()
        local ssc = AP and AP.effects and AP.effects.SurvivorScoopCompletion
        if ssc and ssc.reset_world then pcall(ssc.reset_world) end
        local nt = AP and AP.NpcTracker
        if nt and nt.reset_world then pcall(nt.reset_world, "new world")
        elseif nt and nt.reset_rescued then pcall(nt.reset_rescued) end
    end,
    scoop_survivors = SharedData.scoop_survivors(),
    -- NpcTracker owns liveness: it already walks NpcInfoList every half
    -- second and knows the name<->SurvivorType mapping. It only reports a
    -- death for someone it saw alive first, and retracts one if they turn up
    -- alive again, which covers loading a save from before the kill.
    survivor_dead = function(name)
        local nt = AP and AP.NpcTracker
        if not (nt and nt.is_survivor_dead) then return false end
        local ok, dead = pcall(nt.is_survivor_dead, name)
        return ok and dead == true
    end,
    -- Psycho Mode reads the same tracker from the other side: a kill the
    -- player landed is the objective, a rescue is the failure.
    psycho_mode = false,   -- set from slot data once the goal is known
    survivor_killed_by_player = function(name)
        local nt = AP and AP.NpcTracker
        if not (nt and nt.is_killed_by_player) then return false end
        local ok, killed = pcall(nt.is_killed_by_player, name)
        return ok and killed == true
    end,
    survivor_rescued = function(name)
        local bridge = AP and AP.AP_BRIDGE
        -- Did WE rescue them. A collected "Rescue X" from another world must
        -- not stand in for the player having done it, or the survivor's own
        -- spawn gets turned off before they ever appear.
        if not (bridge and bridge.has_local_check) then return false end
        local ok, done = pcall(bridge.has_local_check, "Rescue " .. name)
        return ok and done == true
    end,
    region_requirements = build_region_requirements(),
    split_key_doors = build_split_key_doors(),
    can_reach_area = function(code)
        local dsl = AP and AP.DoorSceneLock
        -- No lock module means no locks to respect; never hold a
        -- scoop back on a question we cannot answer.
        if not (dsl and dsl.can_reach_area) then return true end
        return dsl.can_reach_area(code)
    end,
    -- Why a main scoop must wait even though it could start (nil = go).
    main_unlock_hold = function(name) return brad_still_leaving() end,
    -- The chain's next main goes through the same holds as a received item.
    start_main = function(name) return M.unlock_scoop(name) end,
    main_parked = function(name) return M.is_unlock_parked(name) end,
})


-- World-stability gate: unlock flag-writes must never land during load
-- screens, the title screen, or just after a load. An item replaying on
-- reconnect into a half-loaded world makes the engine mark the scoop active
-- WITHOUT creating the survivor's NpcBaseInfo, permanently unspawnable
-- (sweeper: 'MISSING record'). Unstable-window unlocks park here and drain
-- after WORLD_STABLE_SECONDS of stable gameplay.
local WORLD_STABLE_SECONDS = 2.0
local world_stable_since = nil
local pending_world_unlocks = {}
local pending_world_reapply = false
BRAD.pending_unlocks = {}

-- Scoops whose set-piece is a vehicle the AREA TRANSITION places: the
-- convicts' jeep in Leisure Park and Carlito's truck in the Maintenance
-- Tunnel. Vanilla only ever raises their flags through the scheduler, on
-- entry. A flag write while the player is already inside creates the
-- vehicle with no placement, and it sits in the ground (tester report;
-- ConvictRespawnTrap records the same: re-entry is what runs the spawn).
-- Such an unlock waits until the player is out of that area, so the next
-- entry places it the vanilla way.
local VEHICLE_AREA = {
    ["The Convicts"]    = 1792,   -- s700 Leisure Park
    ["The Last Resort"] = 1536,   -- s600 Maintenance Tunnel
}
local pending_area_unlocks = {}   -- scoop -> area index to leave first

local function world_stable()
    return world_stable_since ~= nil
        and (os.clock() - world_stable_since) >= WORLD_STABLE_SECONDS
end
M.is_world_stable = world_stable

function M.is_unlock_parked(scoop_name)
    return pending_world_unlocks[scoop_name] == true
        or BRAD.pending_unlocks[scoop_name] == true
        or pending_area_unlocks[scoop_name] ~= nil
end

function M.unlock_scoop(scoop_name)
    if not world_stable() then
        pending_world_unlocks[scoop_name] = true
        M.log(string.format(
            "World not stable -- parking unlock of '%s' until gameplay settles",
            scoop_name))
        return false, "world"
    end
    local data = SCOOP_DATA[scoop_name]
    if data and data.category == "Main" then
        local why = brad_still_leaving()
        if why then
            BRAD.pending_unlocks[scoop_name] = true
            M.log(string.format("%s -- parking unlock of '%s'", why, scoop_name))
            return false, "brad"
        end
    end
    local vehicle_area = VEHICLE_AREA[scoop_name]
    if vehicle_area and get_current_area_index() == vehicle_area then
        pending_area_unlocks[scoop_name] = vehicle_area
        M.log(string.format(
            "Player is inside area %d -- parking unlock of '%s' until they leave, so the vehicle is placed on entry",
            vehicle_area, scoop_name))
        return false, "area"
    end
    return State.request_unlock(scoop_name)
end

-- Parked unlocks go out in the order the multiworld granted them, the same
-- rule conflict groups use. Alphabetical let Cletus take the gun shop from a
-- Gun Shop Standoff received earlier and already running, and the reconciler
-- then forced its start flags off (2026-09-26, Rippe's relaunch).
local function by_receipt(a, b)
    local sa, sb = State.receipt_seq(a) or math.huge, State.receipt_seq(b) or math.huge
    if sa ~= sb then return sa < sb end
    return a < b
end

-- Progress flags of a running scoop. (A field of M, not a local: the main
-- chunk is at Lua's 200-local limit.) A crash can leave a save taken part way
-- through a scoop with some of the flags the game had raised for it missing
-- (Medicine Run: Steven beaten, kit taken, but the case's own flags gone). We
-- remember each byproduct flag (CASCADE_FLAGS) seen on while its scoop ran,
-- and when a save loads we put back the ones it lacks. Every flag put back is
-- logged, so a damaged save still shows in the log.
--
-- Left alone on purpose: completion flags (setting one would finish the
-- scoop), SCQ FINISH/SUCCESS flags (ScoopFinish), blacklisted flags, Kent's
-- chain-managed days and Psychopath scoops (KentChain owns those), and
-- anything while the world is unstable.
M.Progress = {
    categories = { Main = true, Survivor = true },
    off_seconds = 20,       -- off this long in play = the game cleared it
    scan_seconds = 1.0,
    by_scoop = nil,
    off_since = {},         -- "scoop:flag" -> os.clock()
    last_scan = 0,
    waiting_since = nil,
    wait_seconds = 30,
    done = {},
}

function M.Progress.flags_by_scoop()
    if M.Progress.by_scoop then return M.Progress.by_scoop end
    M.Progress.by_scoop = {}
    for flag, owner in pairs(CASCADE_FLAGS) do
        local data = SCOOP_DATA[owner]
        if data and M.Progress.categories[data.category] and not data.chain_managed
            and not COMPLETION_FLAGS[flag] and not FLAG_BLACKLIST[flag]
            and not ScoopFinish.never_off(flag) then
            local list = M.Progress.by_scoop[owner]
            if not list then list = {}; M.Progress.by_scoop[owner] = list end
            list[#list + 1] = flag
        end
    end
    for _, list in pairs(M.Progress.by_scoop) do table.sort(list) end
    return M.Progress.by_scoop
end

function M.Progress.ready()
    return scoop_sanity_enabled and State.is_activated()
        and not State.is_endgame_reached()
        and is_player_session() and world_stable()
end

function M.Progress.observe()
    if State.progress_pending or not M.Progress.ready() then return end
    local now = os.clock()
    if now - M.Progress.last_scan < M.Progress.scan_seconds then return end
    M.Progress.last_scan = now

    local dirty = false
    for scoop, flags in pairs(M.Progress.flags_by_scoop()) do
        if State.is_active(scoop) then
            for _, flag in ipairs(flags) do
                local v = raw_check_flag(flag)
                local key = scoop .. ":" .. flag
                if v == true then
                    M.Progress.off_since[key] = nil
                    if State.progress_note(scoop, flag) then dirty = true end
                elseif v == false and State.progress[scoop] and State.progress[scoop][flag] then
                    M.Progress.off_since[key] = M.Progress.off_since[key] or now
                    if now - M.Progress.off_since[key] >= M.Progress.off_seconds then
                        M.Progress.off_since[key] = nil
                        State.progress_forget(scoop, flag)
                        dirty = true
                    end
                end
            end
        elseif State.progress_drop(scoop) then
            dirty = true
        end
    end
    if dirty then save_state() end
end

function M.Progress.restore()
    if not M.Progress.ready() then return false end
    local now = os.clock()
    M.Progress.waiting_since = M.Progress.waiting_since or now
    M.Progress.off_since = {}
    local names = State.progress_watch()
    local waiting, parked = false, false
    for _, scoop in ipairs(names) do
        if M.Progress.done[scoop] then
            -- already put right on this load
        elseif not State.is_active(scoop) then
            waiting = true
            -- Parked for its own reason (The Last Resort while the player is in
            -- the tunnel): it starts when that clears, however long that is.
            if M.is_unlock_parked(scoop) then parked = true end
        else
            local allowed = {}
            for _, f in ipairs(M.Progress.flags_by_scoop()[scoop] or {}) do allowed[f] = true end
            local plan = State.progress_plan(scoop, function(f)
                if not allowed[f] then return nil end
                return raw_check_flag(f)
            end)
            for _, flag in ipairs(plan) do
                currently_unlocking = true
                local ok = raw_set_flag_on(flag)
                currently_unlocking = false
                M.log(string.format(
                    "Progress flag %d of '%s' was on before this save loaded and is off in it -- %s",
                    flag, scoop, ok and "put back" or "could not be put back"))
            end
            -- Done with this scoop for this load; its memory stays for the next.
            M.Progress.done[scoop] = true
        end
    end
    -- A scoop that is not active yet keeps the hold (and the scan stays off, so
    -- nothing is forgotten) while its unlock is parked, and otherwise for
    -- M.Progress.wait_seconds from the first try.
    if waiting and (parked or now - M.Progress.waiting_since < M.Progress.wait_seconds) then
        return false
    end
    State.progress_pending = false
    M.Progress.waiting_since = nil
    M.Progress.done = {}
    return true
end

-- Drains go back through unlock_scoop so a parked unlock still meets the
-- holds it skipped while parked, and re-parks if one still applies.
local function update_world_stability()
    if is_player_session() and Shared.is_in_game() then
        world_stable_since = world_stable_since or os.clock()
    else
        world_stable_since = nil
        -- Out of the game (a load, the title): whatever loads next may need its
        -- progress flags put back, and the reconciler must leave them alone
        -- until that has run.
        if not State.progress_pending then
            State.progress_pending = true
            M.Progress.waiting_since = nil
            M.Progress.done = {}
        end
        return
    end
    if not world_stable() then return end

    if pending_world_reapply then
        pending_world_reapply = false
        M.log("World stable -- running parked reapply")
        State.reapply()
    end
    if next(pending_world_unlocks) then
        local names = {}
        for n in pairs(pending_world_unlocks) do table.insert(names, n) end
        table.sort(names, by_receipt)
        pending_world_unlocks = {}
        for _, n in ipairs(names) do
            M.log(string.format("World stable -- applying parked unlock '%s'", n))
            M.unlock_scoop(n)
        end
    end
    if next(BRAD.pending_unlocks) and not brad_still_leaving() then
        local names = {}
        for n in pairs(BRAD.pending_unlocks) do table.insert(names, n) end
        table.sort(names, by_receipt)
        BRAD.pending_unlocks = {}
        for _, n in ipairs(names) do
            M.log(string.format("Brad has left -- applying parked unlock '%s'", n))
            M.unlock_scoop(n)
        end
    end
    if next(pending_area_unlocks) then
        local here = get_current_area_index()
        local names = {}
        for n, area in pairs(pending_area_unlocks) do
            if here ~= nil and here ~= area then table.insert(names, n) end
        end
        table.sort(names, by_receipt)
        for _, n in ipairs(names) do
            pending_area_unlocks[n] = nil
            M.log(string.format("Player left the vehicle's area -- applying parked unlock '%s'", n))
            M.unlock_scoop(n)
        end
    end

    -- Last, so the parked reapply and unlocks above have made the running
    -- scoops active: a scoop that is not active yet has nothing to restore.
    if State.progress_pending then M.Progress.restore() end
end

function M.complete_scoop(scoop_name)
    -- Chain advance, conflict-group advance, blocked-side retries, and
    -- persistence all happen inside the state machine.
    local done = State.complete(scoop_name)
    -- Sean's death is what lets a rescued Jennifer finish The Cult.
    if scoop_name == STRANGE_GROUP_SCOOP then
        local ssc = AP and AP.effects and AP.effects.SurvivorScoopCompletion
        if ssc then ssc.reapply() end
        -- The cutscene is the only thing that sends this check, and it can't
        -- play once Sean is dead. Send just the check if the player hasn't had
        -- it: going through the tracker would also complete The Cult.
        local bridge = AP and AP.AP_BRIDGE
        if done and bridge and bridge.has_local_check
                and not bridge.has_local_check(CULT_CUTSCENE_CHECK) then
            M.log("Sean's scoop ended before the raincoat cutscene -- sending '"
                .. CULT_CUTSCENE_CHECK .. "'")
            bridge.check(CULT_CUTSCENE_CHECK)
        end
    end
    return done
end

--- The Cult is its cutscene: Jennifer can be rescued before it plays, and
--- completing the scoop then would take the cutscene's check away. Once Sean
--- is dead the cutscene can't play, and her rescue is what is left of it.
function M.rescue_completes_scoop(scoop_name)
    if scoop_name == CULT_SCOOP then
        return State.is_completed(STRANGE_GROUP_SCOOP)
    end
    return true
end

local ENDGAME_EVENTS = {
    ["Get bit!"] = true,
    ["Ending A: Solve all of the cases and be on the helipad at 12pm"] = true,
}

function M.on_event_tracked(event_desc)
    process_milestone(event_desc)

    if ENDGAME_EVENTS[event_desc] and not State.is_endgame_reached() then
        State.set_endgame_reached(true)
        M.log(string.format("Endgame reached: '%s' -- enforcing flags 2052, 514", event_desc))
        save_state()
    end

    local scoop_name = COMPLETION_EVENT_TO_SCOOP[event_desc]
    if scoop_name then
        local data = SCOOP_DATA[scoop_name]
        local needed = data and data.completion_events
        if needed then
            -- ALL-of: record this one and wait for the rest. The ledger is
            -- the authority on what WE sent, so a reload does not lose
            -- progress and the order they arrive in does not matter -- but a
            -- location another world collected is not progress, and treating
            -- it as such completes the scoop early and shuts its content off.
            local missing = {}
            for _, ev in ipairs(needed) do
                local bridge = AP and AP.AP_BRIDGE
                local sent = bridge and bridge.has_local_check
                    and bridge.has_local_check(ev)
                if ev ~= event_desc and not sent then
                    missing[#missing + 1] = ev
                end
            end
            if #missing > 0 then
                M.log(string.format("%s: '%s' done, still waiting on %s",
                    scoop_name, event_desc, table.concat(missing, ", ")))
                return true
            end
        end
        M.complete_scoop(scoop_name)
        return true
    end
    return false
end

function M.reapply_unlocked_scoops()
    State.progress_pending = true
    M.Progress.waiting_since = nil
    M.Progress.done = {}
    if not world_stable() then
        pending_world_reapply = true
        M.log("World not stable -- reapply parked until gameplay settles")
        return
    end
    State.reapply()
end

function M.is_scoop_active(scoop_name)
    local scoop = SCOOP_DATA[scoop_name]
    if not scoop then return nil end

    if scoop.primary_flag then
        return raw_check_flag(scoop.primary_flag)
    elseif scoop.flags and #scoop.flags > 0 then
        for _, flag_id in ipairs(scoop.flags) do
            if flag_id ~= 0 and not raw_check_flag(flag_id) then return false end
        end
        return true
    end
    return nil
end

function M.has_received_scoop(scoop_name)
    return received_scoops[scoop_name] == true
end

function M.has_ap_received(scoop_name)
    return ap_received[scoop_name] == true
end

function M.is_scoop_completed(scoop_name)
    return completed_scoops[scoop_name] == true
end

function M.get_all_scoop_names()
    local names = {}
    for name, _ in pairs(SCOOP_DATA) do table.insert(names, name) end
    table.sort(names)
    return names
end

function M.get_main_scoops_in_order()
    local mains = {}
    for name, data in pairs(SCOOP_DATA) do
        if data.category == "Main" then
            table.insert(mains, { name = name, order = data.order or 0 })
        end
    end
    table.sort(mains, function(a, b) return a.order < b.order end)
    local result = {}
    for _, m in ipairs(mains) do table.insert(result, m.name) end
    return result
end

function M.get_all_status()
    local status = {}
    for name, data in pairs(SCOOP_DATA) do
        local blocked, blocker = is_conflict_blocked(name)
        local main_blocked, main_blocker = is_blocked_by_active_main(name)
        local conflict_info = State.conflict_info(name)
        table.insert(status, {
            name = name,
            flags_active = M.is_scoop_active(name),
            received = M.has_received_scoop(name),
            ap_item_received = ap_received[name] == true,
            failed = State.is_failed(name),
            completed = M.is_scoop_completed(name),
            conflict_blocked = blocked,
            conflict_blocker = blocker,
            main_blocked = main_blocked,
            main_blocker = main_blocker,
            conflict_group = conflict_info and conflict_info.group or nil,
            npcs = data.npcs,
            category = data.category,
            completion_event = data.completion_event,
            completion_events = data.completion_events,
            primary_flag = data.primary_flag,
            flags = data.flags,
            order = data.order,
        })
    end
    table.sort(status, function(a, b)
        if a.category ~= b.category then
            local order = { Main = 1, Survivor = 2, Psychopath = 3 }
            return (order[a.category] or 9) < (order[b.category] or 9)
        end
        if a.order and b.order then return a.order < b.order end
        return a.name < b.name
    end)
    return status
end

local EVENT_ITEM_NAMES = nil
local PROGRESSIVE_KENT = "Progressive Kent Scoop"

local function build_event_item_set()
    EVENT_ITEM_NAMES = {}
    for scoop_name, _ in pairs(SCOOP_DATA) do
        EVENT_ITEM_NAMES[scoop_name] = true
    end
    for event_name, _ in pairs(MILESTONE_EVENTS) do
        EVENT_ITEM_NAMES[event_name] = true
    end
    -- Unlocks Kent's days rather than naming a scoop, so it is not in
    -- SCOOP_DATA, but it is no more spawnable than one.
    EVENT_ITEM_NAMES[PROGRESSIVE_KENT] = true
end

function M.is_event_item(name)
    if not name then return false end
    if not EVENT_ITEM_NAMES then build_event_item_set() end
    return EVENT_ITEM_NAMES[name] == true
end

function M.get_completion_flags()
    local result = {}
    for flag_id, data in pairs(COMPLETION_FLAGS) do
        table.insert(result, { flag_id = flag_id, event = data.event, scoop = data.scoop })
    end
    table.sort(result, function(a, b) return a.flag_id < b.flag_id end)
    return result
end

function M.reset_all()
    time_skips_fired = {}
    snuff_shot_j_sent = false
    pending_world_unlocks = {}
    BRAD.pending_unlocks = {}
    pending_area_unlocks = {}
    State.reset_all()
end

--- Another slot or seed connected: forget the last one's scoops. The file
--- name goes first, so the cleared state is not saved over the last slot's
--- legacy file while no ledger is open. set_save_filename and load_save
--- follow for the new slot.
function M.reset_world()
    save_filename = nil
    M.reset_all()
    -- Unlocks parked for the last slot are not the new slot's to apply.
    pending_world_unlocks = {}
    pending_world_reapply = false
    BRAD.pending_unlocks = {}
    pending_area_unlocks = {}
end

local NEW_GAME_FLAGS = { 263, 264 }

-- Returns true/false when every flag read is CONFIRMED, nil when any read
-- failed. Callers must treat nil as "ask again later" -- answering "new
-- game" off unreadable flags would wipe side-scoop progress spuriously.
function M.is_new_game()
    local efm = efm_mgr:get()
    if not efm then return nil end

    for _, flag_id in ipairs(NEW_GAME_FLAGS) do
        local v = raw_check_flag(flag_id)
        if v == nil then return nil end
        if v == true then return false end
    end
    return true
end

function M.reset_for_new_game()
    time_skips_fired = {}

    -- Reset log-spam dedup state so a fresh run logs anew.
    _last_cascade_signature = nil
    _logged_completion_events = {}
    _logged_suppressions = {}

    State.reset_for_new_game()
end

--- Hand a scoop to the player the way an Archipelago receipt does: a main
--- goes through the chain (or waits for Start in Any Order), so only one main
--- runs at a time and a later one is queued behind the active one. Raw
--- unlock_scoop does no such check -- request_unlock gates only side scoops
--- against mains -- so the debug button used to start every main it was
--- pressed on. unlock_all / unlock_category stay the deliberate force-all.
function M.unlock_scoop_gated(scoop_name)
    local data = SCOOP_DATA[scoop_name]
    State.mark_ap_received(scoop_name)
    if data and data.category == "Main" then
        -- Works with no scoop order too (drap_activate_debug). Like Any
        -- Order's Start, a refused main is not queued: it stays received and
        -- the player unlocks it again once the running one is done.
        local blocker = State.manual_main_blocker(scoop_name)
        if blocker then
            M.log(string.format("Refused to unlock '%s': %s", scoop_name, blocker))
            return false, blocker
        end
        if State.is_scoop_order_set() then
            State.try_advance_chain()
            return State.has_received(scoop_name), nil
        end
    end
    return M.unlock_scoop(scoop_name)
end

function M.unlock_category(category)
    local count = 0
    if category == "Main" then
        for _, name in ipairs(M.get_main_scoops_in_order()) do
            M.unlock_scoop(name)
            count = count + 1
        end
    else
        for name, data in pairs(SCOOP_DATA) do
            if data.category == category then
                M.unlock_scoop(name)
                count = count + 1
            end
        end
    end
    return count
end

function M.unlock_all()
    local count = M.unlock_category("Main")
    for name, data in pairs(SCOOP_DATA) do
        if data.category ~= "Main" then
            M.unlock_scoop(name)
            count = count + 1
        end
    end
    M.log(string.format("Unlocked ALL %d scoops", count))
    return count
end

function M.generate_random_test_order()
    M.reset_all()
    local mains = {}
    for name, data in pairs(SCOOP_DATA) do
        if data.category == "Main" and name ~= "The Facts" then
            table.insert(mains, name)
        end
    end

    math.randomseed(os.clock() * 1000 + os.time())
    for i = #mains, 2, -1 do
        local j = math.random(1, i)
        mains[i], mains[j] = mains[j], mains[i]
    end

    M.set_scoop_order(mains)
    for _, name in ipairs(mains) do
        State.mark_ap_received(name)
    end

    M.log(string.format("Random test order generated: %d main scoops shuffled -- waiting for milestones", #mains))
end

function M.set_verbose_logging(enabled)
    verbose_logging = enabled
    M.log("Verbose " .. (enabled and "ON" or "OFF"))
end

function M.set_enforcement_enabled(enabled)
    enforcement_enabled = enabled
    M.log("Enforcement " .. (enabled and "ON" or "OFF"))
end

function M.force_enforce()
    last_enforcement_time = 0
    enforce_flags()
end

function M.blacklist_flag(flag_id, reason)
    FLAG_BLACKLIST[flag_id] = reason or "no reason"
    if raw_check_flag(flag_id) then raw_set_flag_off(flag_id) end
    M.log(string.format("Blacklisted flag %d: %s", flag_id, FLAG_BLACKLIST[flag_id]))
end

function M.unblacklist_flag(flag_id)
    FLAG_BLACKLIST[flag_id] = nil
    M.log(string.format("Removed flag %d from blacklist", flag_id))
end

function M.get_blacklist()
    return FLAG_BLACKLIST
end

function M.add_trigger(trigger_flag, enable_flags, disable_flags)
    FLAG_TRIGGERS[trigger_flag] = {
        enable = enable_flags,
        disable = disable_flags,
    }
    M.log(string.format("Added trigger: flag %d -> enable %s, disable %s",
        trigger_flag,
        enable_flags and table.concat(enable_flags, ",") or "none",
        disable_flags and table.concat(disable_flags, ",") or "none"))
end

function M.remove_trigger(trigger_flag)
    FLAG_TRIGGERS[trigger_flag] = nil
    M.log(string.format("Removed trigger for flag %d", trigger_flag))
end

function M.get_triggers()
    return FLAG_TRIGGERS
end

function M.set_completion_callback(callback)
    CALLBACKS.on_completion_detected = callback
    M.log("Completion callback " .. (callback and "SET" or "CLEARED"))
end

function M.set_scoop_order(order_list)
    return State.set_scoop_order(order_list)
end

function M.get_scoop_order()
    return scoop_order
end

function M.is_scoop_order_set()
    return State.is_scoop_order_set()
end

function M.get_current_chain_index()
    return State.get_current_chain_index()
end

function M.get_current_chain_scoop()
    return State.get_current_chain_scoop()
end

function M.is_ap_activated()
    return State.is_activated()
end

function M.is_time_frozen()
    return State.is_time_frozen()
end

--- Psycho Mode: the objective inverts, so the scoop state machine has to be
--- told before it resolves anything. Set from slot data on connect.
function M.set_psycho_mode(enabled)
    psycho_mode_enabled = enabled == true
    State.set_psycho_mode(psycho_mode_enabled)
    M.log("Psycho Mode " .. (psycho_mode_enabled and "ENABLED" or "DISABLED"))
end

function M.is_psycho_mode() return psycho_mode_enabled end

--- A kill the player landed. Completes the scoop once every target in it is
--- down, which is what stops the direction flags being held on over a corpse.
function M.on_survivor_killed(friendly_name)
    if not psycho_mode_enabled then return end
    for scoop_name in pairs(SharedData.scoop_survivors()) do
        if not M.is_scoop_completed(scoop_name)
            and State.is_psycho_complete(scoop_name) then
            M.log(string.format(
                "All targets down for '%s' (last was %s) -- marking complete",
                scoop_name, tostring(friendly_name)))
            M.complete_scoop(scoop_name)
        end
    end
end

function M.set_scoop_sanity_enabled(enabled)
    scoop_sanity_enabled = enabled
    M.log("ScoopSanity " .. (enabled and "ENABLED" or "DISABLED"))
    -- MissionTruth drives the mission box only under ScoopSanity.
    local ok, MissionTruth = pcall(require, "DRAP/effects/MissionTruth")
    if ok and MissionTruth then
        pcall(MissionTruth.set_enabled, enabled)
    end
end

function M.is_scoop_sanity_enabled()
    return scoop_sanity_enabled
end

--- Spitter Only: the Special Forces leave on the ten kills alone.
---
--- Their scoop completes on ALL of its completion_events, and one of them is
--- shooting the helicopter down -- which spit cannot do. The apworld drops
--- that location from the seed, so without this the second event never
--- fires, the scoop never completes, and clear_on_complete never drops flag
--- 309: the soldiers stay in the mall for the rest of the run.
local SF_SCOOP = "Special Forces"
local SF_HELI_EVENT = "Hella Copter - Shoot down the Special Forces Helicopter"

function M.set_spitter_only_enabled(enabled)
    if not enabled then return end
    local d = SCOOP_DATA[SF_SCOOP]
    if not (d and d.completion_events) then return end
    local kept = {}
    for _, ev in ipairs(d.completion_events) do
        if ev ~= SF_HELI_EVENT then kept[#kept + 1] = ev end
    end
    if #kept == #d.completion_events then return end
    d.completion_events = kept
    -- COMPLETION_EVENT_TO_SCOOP is derived from this list; rebuild it so the
    -- helicopter event no longer counts as a completion of anything.
    build_lookup_tables()
    M.log(string.format("Spitter Only: '%s' now completes on %s alone",
        SF_SCOOP, table.concat(kept, ", ")))
end

--- Has the player talked to Jessie yet? Tri-state: true, false, or nil when
--- the flag could not be read (common inside the load window). Callers must
--- not treat nil as either answer -- DoorSceneLock keeps its last good read.
function M.has_met_jessie()
    return raw_check_flag(JESSIE_FLAG)
end

-- Any Order: the chain stops auto-advancing and the player starts main
-- scoops from the GUI instead. State owns the rules; this just forwards.
function M.set_split_keys_enabled(enabled)
    State.set_split_keys(enabled == true)
    M.log("Split key routes " .. (enabled and "ENFORCED" or "off"))
end

function M.set_any_order_enabled(enabled)
    State.set_any_order(enabled == true)
    M.log("Main scoops in any order " .. (enabled and "ENABLED" or "DISABLED"))
end

function M.main_scoop_menu()
    return State.main_scoop_menu()
end

function M.activate_main_scoop(name)
    return State.activate_main_scoop(name)
end

function M.set_cult_limited_enabled(enabled)
    cult_limited_enabled = enabled
    M.log("Cultists " .. (enabled and "ENABLED" or "DISABLED"))
end

function M.is_cult_limited_enabled()
    return cult_limited_enabled
end

function M.set_goal_mode(goal)
    goal_mode = tonumber(goal) or 0
    local names = { [0] = "Ending S", [1] = "Ending A", [2] = "Savior" }
    M.log("Goal mode: " .. (names[goal_mode] or tostring(goal_mode)))
end

function M.set_door_randomizer_enabled(enabled)
    door_randomizer_enabled = enabled
    M.log("DoorRandomizer " .. (enabled and "ENABLED" or "DISABLED"))
    if enabled then
        currently_unlocking = true
        raw_set_flag_on(514)
        currently_unlocking = false
        M.log("DoorRandomizer: set flag 514 for door softlock prevention")
    end
end

function M.set_ap_activated_callback(callback)
    CALLBACKS.on_ap_activated = callback
    M.log("AP activated callback " .. (callback and "SET" or "CLEARED"))
end

function M.set_time_freeze_callback(callback)
    CALLBACKS.on_time_freeze = callback
    M.log("Time freeze callback " .. (callback and "SET" or "CLEARED"))
end

function M.set_time_unfreeze_callback(callback)
    CALLBACKS.on_time_unfreeze = callback
    M.log("Time unfreeze callback " .. (callback and "SET" or "CLEARED"))
end

function M.force_activate()
    forced_activation = true
    activate_ap("FORCED: AP enforcement activated")
end

function M.set_save_filename(slot, seed)
    -- Sanitized: reserved characters in slot/seed made json.dump_file fail
    -- silently, resetting progress every session.
    save_filename = string.format("./AP_DRDR_Scoops/DRAP_scoops_%s_%s.json",
        Ledger.file_key(slot or "unknown", seed or "unknown", Shared.sanitize_token),
        Ledger.seed_key(slot or "unknown", seed or "unknown", Shared.sanitize_token))
    M.log("Save filename: " .. save_filename)
end

function M.load_save()
    return load_state()
end

function M.save()
    return save_state()
end

local function receive_scoop_item(scoop_name, sender_name)
    local data = SCOOP_DATA[scoop_name]
    if not data then return end
    M.log(string.format("Received scoop '%s' from %s", tostring(scoop_name), tostring(sender_name or "?")))

    State.mark_ap_received(scoop_name)
    save_state()

    if data.category == "Main" and State.is_scoop_order_set() then
        State.try_advance_chain()
    else
        M.unlock_scoop(scoop_name)
    end
end

-- Progressive Kent Scoop: the Nth copy unlocks Kent's Nth day, so the days
-- always arrive in order and KentChain never juggles them out of order. A
-- copy is known by its server item index; replays on reconnect come back
-- with the same indexes, so each copy keeps its day.
local KENT = {}
KENT.progression = { "Cut from the Same Cloth", "Photo Challenge", "Photographer's Pride" }
KENT.copy_day = {}    -- item index -> day number
KENT.copies = 0

--- The Kent days this seed plays, in unlock order (slot data).
--- Camera Item: Kent's first scoop and Gun Shop Standoff wait for the Camera.
--- Off, the Camera is not an item and nothing waits.
function M.set_camera_item(on)
    local need = (on == true) and "Camera" or nil
    -- Kent's first two days are photoshoots. Day 3 is a fight and needs no
    -- Camera, so it can run before them.
    M.item_requirements["Cut from the Same Cloth"] = need
    M.item_requirements["Photo Challenge"] = need
    M.item_requirements["Gun Shop Standoff"] = need
end

--- Restricted Item Mode: Kent's day 2 wants a 500 PP outtake photo, so it
--- waits until the player has a way to take one. The same ways the logic
--- counts (Rules.py, Meet Kent on day 2): a novelty mask, or the shot Ronald,
--- Gil or a beaten Paul gives. Spitter Only cannot use a mask, and Ronald and
--- Gil turn hostile in Psycho.
function M.set_outtake_gate(on, spitter_only)
    if on ~= true then
        M.scoop_holds["Photo Challenge"] = nil
        return
    end
    M.scoop_holds["Photo Challenge"] = function()
        local bridge = AP and AP.AP_BRIDGE
        if not (bridge and bridge.has_item_name) then return nil end
        local function has(name) return bridge.has_item_name(name) == true end
        local function reach(code)
            local dsl = AP and AP.DoorSceneLock
            return not (dsl and dsl.can_reach_area) or dsl.can_reach_area(code) == true
        end
        if not spitter_only then
            if has("Novelty Mask (Bear)") or has("Novelty Mask (Servbot)") or has("Novelty Mask (Horse)") then
                return nil
            end
            if has("Novelty Mask (Ghoul)") and reach("s100") then return nil end
        end
        if not AP.PsychoMode then
            if has("Restaurant Man") then return nil end
            if has("The Drunkard") and reach("sa00") then return nil end
        end
        if bridge.has_completed_check and bridge.has_completed_check("Defeat Paul") then return nil end
        -- The Scoops tab shows this: only the ways this seed allows.
        if AP.PsychoMode then
            return spitter_only and "an outtake photo (beat Paul)"
                or "an outtake photo (a Novelty Mask, or beat Paul)"
        end
        return spitter_only and "an outtake photo (Ronald, Gil, or beat Paul)"
            or "an outtake photo (a Novelty Mask, Ronald, Gil, or beat Paul)"
    end
end

--- new_world: only a different slot or seed forgets the copies counted so
--- far. A reconnect to the same slot does not replay them, so it must keep
--- them or the next copy would count from day 1 again.
function M.set_kent_progression(days, new_world)
    if type(days) == "table" and #days > 0 then
        KENT.progression = {}
        for i, d in ipairs(days) do KENT.progression[i] = tostring(d) end
    end
    if new_world then
        KENT.copy_day = {}
        KENT.copies = 0
    end
    M.log("Kent progression: " .. table.concat(KENT.progression, " -> "))
end

local function receive_progressive_kent(net_item, sender_name)
    local index = net_item and tonumber(net_item.index)
    if index and index < 0 then index = nil end
    local day_no = index and KENT.copy_day[index]
    if not day_no then
        KENT.copies = KENT.copies + 1
        day_no = KENT.copies
        if index then KENT.copy_day[index] = day_no end
    end
    local day = KENT.progression[day_no]
    if not day then
        M.log(string.format("Progressive Kent Scoop #%d from %s -- more copies than Kent days, ignored",
            day_no, tostring(sender_name or "?")))
        return
    end
    M.log(string.format("Progressive Kent Scoop #%d -> '%s'", day_no, day))
    receive_scoop_item(day, sender_name)
end

function M.register_with_ap_bridge(ap_bridge)
    if not ap_bridge or not ap_bridge.register_item_handler_by_name then
        M.log("ERROR: Invalid AP bridge")
        return 0
    end

    local count = 0
    for scoop_name, _ in pairs(SCOOP_DATA) do
        ap_bridge.register_item_handler_by_name(scoop_name, function(net_item, item_name, sender_name)
            receive_scoop_item(scoop_name, sender_name)
        end)
        count = count + 1
    end
    ap_bridge.register_item_handler_by_name(PROGRESSIVE_KENT, function(net_item, item_name, sender_name)
        receive_progressive_kent(net_item, sender_name)
    end)

    M.log(string.format("Registered %d scoop handlers with AP bridge", count + 1))
    return count + 1
end

local LIST_UI = {}
LIST_UI.filter_category = "All"
LIST_UI.show_only_received = false
LIST_UI.hide_completed = false

-- Survivors and psychopaths used to get their own tints, which competed with
-- the state colors on the same row -- a green survivor and a green "you can
-- start this" meant different things. Both read the palette now; the category
-- is already in the name and in the list order.

--- Rescued so far, what to count towards, and which kind that is.
---
--- The count is the milestone checks' own, so the header and "Rescue 25
--- survivors" cannot disagree. The target is the Savior goal when that is the
--- goal and the next milestone otherwise -- milestones exist in every mode.
--- nil when SaviorGoalEffects is absent, rather than a guess.
-- Psycho counts kills where every other mode counts rescues. Same slot in
-- the header, opposite meaning, so the label has to change with it.
local function psycho_progress()
    if not psycho_mode_enabled then return nil end
    local pg = _G.AP and _G.AP.effects and _G.AP.effects.PsychoGoalEffects
    if not (pg and pg.progress) then return nil end
    local ok, killed, goal_target = pcall(pg.progress)
    if not ok or type(killed) ~= "number" then return nil end
    return killed, goal_target
end

local function rescue_progress()
    local sg = _G.AP and _G.AP.effects and _G.AP.effects.SaviorGoalEffects
    if not (sg and sg.progress) then return nil end
    local ok, rescued, goal_target = pcall(sg.progress)
    if not ok or type(rescued) ~= "number" then return nil end
    if sg.is_savior_goal and sg.is_savior_goal() then
        return rescued, goal_target, "goal"
    end
    local ok2, next_up = pcall(sg.next_milestone)
    return rescued, (ok2 and next_up) or nil, "milestone"
end

--- Why the current scoop cannot be started yet, as a line for the player.
---
--- Answers in the order the player hits them: the item has not arrived, or it
--- has and a door on the route is shut. Returns nil when nothing is in the
--- way, so the caller can stay quiet.
---
--- The key names come from the shared data rather than a list here -- areas
--- carry their own key_item, and split_areas carries one per door with the
--- transitions it covers, so "which key opens the way into X" is a lookup
--- rather than a table that can drift.
local function current_scoop_blocker_text(name)
    if not name then return nil end

    if not (State.has_ap_received(name) or State.has_received(name)) then
        return string.format("Waiting for '%s'", name)
    end

    local dsl = _G.AP and _G.AP.DoorSceneLock
    if not (dsl and dsl.can_reach_area) then return nil end

    for _, code in ipairs(State.region_requirements(name)) do
        if dsl.can_reach_area(code) == false then
            local area = nil
            for _, a in ipairs(SharedData.areas()) do
                if a.scene_code == code then area = a break end
            end
            local where = (area and area.name) or code

            if State.is_split_keys() then
                -- Any door into the area will do, so name them all.
                local keys = {}
                for _, door in ipairs(SharedData.split_areas()) do
                    for _, tr in ipairs(door.transitions or {}) do
                        if tr.destination == code and door.key_item then
                            keys[door.key_item] = true
                        end
                    end
                end
                local list = {}
                for k in pairs(keys) do list[#list + 1] = k end
                table.sort(list)
                if #list > 0 then
                    return "Waiting for " .. table.concat(list, " or ")
                end
            end

            if area and area.key_item then
                return "Waiting for " .. area.key_item
            end
            return "Cannot reach " .. where .. " yet"
        end
    end

    if State.is_split_keys() then
        for _, key in ipairs(State.split_key_doors(name)) do
            if not State.has_item(key) then
                return "Waiting for " .. key
            end
        end
    end
    return nil
end

-- The list's words for a scoop held back by its route: the areas it cannot
-- reach yet, or the door key its escort walk needs.
local function route_wait_text(kind, what)
    if kind == "split_key" then return "waiting for " .. tostring(what) end
    local names = {}
    for _, code in ipairs(what or {}) do
        local label = code
        for _, area in ipairs(SharedData.areas()) do
            if area.scene_code == code and area.name then label = area.name break end
        end
        names[#names + 1] = label
    end
    return "waiting for access to " .. table.concat(names, ", ")
end

function M.draw_tab_content(debug)
    if debug then
        local efm = efm_mgr:get()
        imgui.text_colored(efm and "EFM: OK" or "EFM: N/A", efm and 0xFF00FF00 or 0xFFFF0000)
        imgui.same_line()
        imgui.text_colored(hooks_installed and "Hook: ON" or "Hook: OFF", hooks_installed and 0xFF00FF00 or 0xFFFF0000)
        imgui.same_line()
        imgui.text_colored(enforcement_enabled and "Enforce: ON" or "Enforce: OFF",
            enforcement_enabled and 0xFF00FF00 or 0xFFFFFF00)
        imgui.same_line()
        local gui_activated = State.is_activated()
        imgui.text_colored(gui_activated and "AP: ACTIVE" or "AP: WAITING",
            gui_activated and 0xFF00FF00 or 0xFFFF8800)
        imgui.same_line()
        local gui_frozen = State.is_time_frozen()
        imgui.text_colored(gui_frozen and "Time: FROZEN" or "Time: NORMAL",
            gui_frozen and 0xFF88CCFF or 0xFFAAAAAA)
        imgui.same_line()
        if imgui.button(scoop_sanity_enabled and "ScoopSanity: ON" or "ScoopSanity: OFF") then
            M.set_scoop_sanity_enabled(not scoop_sanity_enabled)
        end
        imgui.same_line()
        local rec_stats = RECON.last_stats
        local rec_str = "Rec: " .. RECON.mode
        if rec_stats and rec_stats.mismatches then
            rec_str = rec_str .. string.format(" (%d div)", rec_stats.mismatches)
        end
        local rec_color = 0xFFAAAAAA
        if RECON.mode == "shadow" then
            rec_color = (rec_stats and rec_stats.mismatches and rec_stats.mismatches > 0)
                and 0xFF0088FF or 0xFF00FF00
        elseif RECON.mode == "active" then
            rec_color = 0xFF00FFFF
        end
        imgui.text_colored(rec_str, rec_color)
        imgui.text(string.format("Recv: %d | Done: %d | Blacklist: %d | Triggers: %d",
            count_keys(received_scoops), count_keys(completed_scoops),
            count_keys(FLAG_BLACKLIST), count_keys(FLAG_TRIGGERS)))
    end

    if State.is_scoop_order_set() and #scoop_order > 0 then
        local current_chain_name = M.get_current_chain_scoop()
        -- Any order has no next scoop: the quest is the one the player
        -- started. Reading the chain here named the first unfinished scoop
        -- whatever was actually running.
        local quest_name = current_chain_name
        local ao = State.is_any_order() and State.any_order_status() or nil
        if ao and ao.remaining > 0 then quest_name = ao.running end

        if ao and ao.remaining > 0 and not ao.running then
            imgui.text_colored("No scoop started. Start one to see details.", COLOR_READY)
            if #ao.startable == 1 then
                imgui.text_colored(string.format(
                    "  '%s' is ready. Press Start next to it below.",
                    ao.startable[1]), COLOR_GO)
            elseif #ao.startable > 1 then
                imgui.text_colored(string.format(
                    "  %d main scoops are ready. Pick one below and press Start.",
                    #ao.startable), COLOR_GO)
            elseif #ao.stuck > 0 then
                imgui.text_colored(string.format(
                    "  You have %d main scoop%s, but none can be started yet.",
                    #ao.stuck, #ao.stuck == 1 and "" or "s"), COLOR_READY)
            else
                imgui.text_colored(
                    "  Waiting for a main scoop to be sent to you.", COLOR_READY)
            end
        elseif quest_name then
            local info = SCOOP_DESCRIPTIONS[quest_name]
            local waiting = current_scoop_blocker_text(quest_name)
            -- Green only when it can actually be started; cyan while it is
            -- still waiting on something, matching the list below.
            imgui.text_colored("Current Quest: " .. quest_name,
                waiting and COLOR_READY or COLOR_GO)
            if waiting then
                imgui.text_colored("  " .. waiting, COLOR_READY)
            end
            if info then
                imgui.text_colored("  Location:    " .. info.location, COLOR_INFO)
                imgui.text_colored("  Trigger:     " .. info.trigger, COLOR_INFO)
                imgui.text_colored("  Description: " .. info.description, COLOR_INFO)
            end
        elseif received_scoops["The Facts"] and not completed_scoops["The Facts"] then
            local info = SCOOP_DESCRIPTIONS["The Facts"]
            imgui.text_colored("Current Quest: The Facts", 0xFF00FF00)
            if info then
                imgui.text_colored("  Location:    " .. info.location, COLOR_INFO)
                imgui.text_colored("  Trigger:     " .. info.trigger, COLOR_INFO)
                imgui.text_colored("  Description: " .. info.description, COLOR_INFO)
            end
        else
            imgui.text_colored("All main scoops complete!", 0xFF00FF00)
        end

        imgui.separator()

        if not debug then
            local any_order = State.is_any_order()
            local running = any_order and State.active_main_scoop() or nil
            imgui.text(any_order and "Main Story (pick one):" or "Main Story:")
            for i, name in ipairs(scoop_order) do
                local color
                local has_item = ap_received[name] or received_scoops[name]
                -- In any-order there is no "current" scoop, so the highlight
                -- follows whichever one the player started -- and nothing at
                -- all until they start one.
                --
                -- NOT `any_order and running or current_chain_name`: with
                -- nothing running that is nil, so it fell through to the chain
                -- name and painted the first scoop green even when the player
                -- could not reach it.
                local highlight
                if any_order then
                    highlight = running
                else
                    highlight = current_chain_name
                end
                if completed_scoops[name] then
                    color = COLOR_DONE
                elseif not has_item then
                    color = COLOR_NO_ITEM
                elseif name == highlight then
                    color = COLOR_GO            -- the one you are doing
                elseif any_order and State.main_scoop_blocker(name) == nil then
                    color = COLOR_GO            -- startable right now
                elseif State.main_scoop_reachable(name) then
                    -- Have it and can get there; only the queue or a running
                    -- scoop is in the way.
                    color = COLOR_READY
                else
                    color = COLOR_BLOCKED       -- cannot get there yet
                end

                local label = string.format("  %d. %s", i, name)
                if any_order and not completed_scoops[name] then
                    local blocker = State.main_scoop_blocker(name)
                    if blocker == nil then
                        if imgui.button("Start##" .. name) then
                            M.activate_main_scoop(name)
                        end
                        imgui.same_line()
                        imgui.text_colored(label, color)
                    else
                        -- Say why rather than dropping the row; "where did it
                        -- go" is a worse question than "why can I not."
                        imgui.text_colored(label .. "  -- " .. blocker, color)
                    end
                else
                    imgui.text_colored(label, color)
                end
            end
        else
            local chain_idx = M.get_current_chain_index()
            if current_chain_name then
                imgui.text_colored(
                    string.format("Chain: %d/%d -> %s", chain_idx, #scoop_order, current_chain_name),
                    0xFF00FFFF)
            else
                imgui.text_colored(
                    string.format("Chain: COMPLETE (%d/%d)", #scoop_order, #scoop_order),
                    0xFF00FF00)
            end
        end
    elseif debug then
        imgui.text_colored("Chain: No order set", 0xFFFF8800)
    end

    imgui.separator()

    if debug then
        if imgui.button("Unlock ALL") then M.unlock_all() end
        imgui.same_line()
        if imgui.button("Unlock Main") then M.unlock_category("Main") end
        imgui.same_line()
        if imgui.button("Unlock Survivors") then M.unlock_category("Survivor") end
        imgui.same_line()
        if imgui.button("Unlock Psychos") then M.unlock_category("Psychopath") end

        if imgui.button("Reset All") then M.reset_all() end
        imgui.same_line()
        if imgui.button("Reapply") then M.reapply_unlocked_scoops() end
        imgui.same_line()
        if imgui.button("Force Enforce") then M.force_enforce() end
        imgui.same_line()
        if not State.is_activated() then
            if imgui.button("Force Activate") then M.force_activate() end
        end

        -- Debug god mode: composition of Untouchable+Toughness juices,
        -- heal ticks, and pinned speed (PlayerBuffs.set_god_mode). For
        -- fast story walkthroughs with the recorder collecting flags.
        local pb = _G.AP and _G.AP.effects and _G.AP.effects.PlayerBuffs
        if pb and pb.is_god_mode then
            local god_changed, god_val = imgui.checkbox("God Mode", pb.is_god_mode())
            if god_changed then pcall(pb.set_god_mode, god_val) end
            imgui.same_line()
            if imgui.button("Give MegaBuster+Laser Sword") then
                local spawner = _G.AP and _G.AP.ItemSpawner
                if spawner and spawner.add_received_item then
                    pcall(spawner.add_received_item, 58, "Real Mega Buster", "GodMode")
                    pcall(spawner.add_received_item, 12, "Laser Sword", "GodMode")
                end
            end
        end

        if imgui.button("Random Test Order") then M.generate_random_test_order() end
        if imgui.is_item_hovered() then
            imgui.set_tooltip("Reset, shuffle main scoops, mark all items as AP-received.\nChain starts after Get to the Stairs + Meet Jessie milestones,\njust like a real AP session.")
        end

        local enforce_changed, enforce_val = imgui.checkbox("Enforcement", enforcement_enabled)
        if enforce_changed then M.set_enforcement_enabled(enforce_val) end
        imgui.same_line()
        local verbose_changed, verbose_val = imgui.checkbox("Verbose", verbose_logging)
        if verbose_changed then M.set_verbose_logging(verbose_val) end

        imgui.separator()

        imgui.text("Filter:")
        imgui.same_line()
        if imgui.button("All##f") then LIST_UI.filter_category = "All" end
        imgui.same_line()
        if imgui.button("Main##f") then LIST_UI.filter_category = "Main" end
        imgui.same_line()
        if imgui.button("Survivor##f") then LIST_UI.filter_category = "Survivor" end
        imgui.same_line()
        if imgui.button("Psycho##f") then LIST_UI.filter_category = "Psychopath" end

        local recv_changed, recv_val = imgui.checkbox("Show only received", LIST_UI.show_only_received)
        if recv_changed then LIST_UI.show_only_received = recv_val end
        imgui.same_line()
        local hide_changed, hide_val = imgui.checkbox("Hide completed", LIST_UI.hide_completed)
        if hide_changed then LIST_UI.hide_completed = hide_val end

        imgui.separator()
    end

    imgui.begin_child_window("ScoopList", Vector2f.new(0, 0), true, 0)

    local status_list = M.get_all_status()
    local kc = _G.AP and _G.AP.effects and _G.AP.effects.KentChain
    local kent_waiting = kc and kc.waiting_to_leave_paradise
        and kc.waiting_to_leave_paradise() or nil
    local current_chain_scoop = M.get_current_chain_scoop()
    local side_header_shown = false

    if not debug and not State.is_activated() then
        local pending = 0
        for name, _ in pairs(ap_received) do
            local data = SCOOP_DATA[name]
            if data and data.category ~= "Main" and not received_scoops[name] then
                pending = pending + 1
            end
        end
        if pending > 0 then
            imgui.text_colored(
                string.format("Waiting for Meet Jessie: %d side scoop%s pending",
                    pending, pending > 1 and "s" or ""),
                0xFFFF8800)
        end
    end

    if State.is_item_deferred("Hideout") then
        imgui.text_colored("Hideout deferred: waiting for Carlito's Hideout Key",
            COLOR_READY)
    end

    for _, s in ipairs(status_list) do
        local show = true
        -- Held for an item (the Camera, under Camera Item): listed as
        -- deferred like a scoop held by a running one, rather than missing.
        local waiting_item = s.ap_item_received and State.deferred_item(s.name) or nil
        -- Held for the areas or door keys its route needs: same listing.
        local route_kind, route_what
        if s.ap_item_received and not waiting_item then
            route_kind, route_what = State.deferred_route(s.name)
        end
        local is_deferred = s.ap_item_received
            and (s.conflict_blocked or s.main_blocked or waiting_item ~= nil
                 or route_kind ~= nil)
        if LIST_UI.filter_category ~= "All" and s.category ~= LIST_UI.filter_category then show = false end
        if LIST_UI.show_only_received and not s.received and not is_deferred then show = false end
        if LIST_UI.hide_completed and s.completed then show = false end
        if not debug and s.category == "Main" then show = false end
        -- "Special" is not a scoop the player works on -- it is the
        -- Maintenance Tunnel Access Key, which lives here only so receiving
        -- the item sets its flag. It belongs in the Keys tab, not this list.
        if not debug and s.category == "Special" then show = false end
        -- Show side scoops that are received OR deferred (AP item received but blocked)
        if not debug and s.category ~= "Main" and not s.received and not is_deferred then show = false end

        if show then
            local color
            local is_current_chain = (s.name == current_chain_scoop)

            local status_str = ""
            if s.completed then
                color = COLOR_DONE
            elseif s.failed then
                status_str = " [FAILED - everyone died]"
                color = COLOR_FAILED
            elseif not s.ap_item_received then
                color = COLOR_NO_ITEM
            elseif s.name == kent_waiting then
                status_str = " - deferred (leave Paradise Plaza and come back)"
                color = COLOR_READY
            elseif is_current_chain and s.received then
                status_str = " [CURRENT]"
                color = COLOR_GO
            elseif s.main_blocked then
                status_str = " - deferred (" .. tostring(s.main_blocker) .. " active)"
                color = COLOR_READY
            elseif s.conflict_blocked then
                status_str = " - deferred (" .. tostring(s.conflict_blocker) .. " active)"
                color = COLOR_READY
            elseif waiting_item then
                status_str = " - deferred (waiting for " .. waiting_item .. ")"
                color = COLOR_READY
            elseif route_kind then
                status_str = " - deferred (" .. route_wait_text(route_kind, route_what) .. ")"
                color = COLOR_READY
            elseif s.received then
                -- Unlocked and out in the world: go do it. A main in a chain
                -- that is not the current one is waiting its turn instead --
                -- same split as the Main Story list, because the debug tab
                -- draws mains here and the two must not disagree.
                if s.category == "Main" and not is_current_chain then
                    status_str = " [RECV]"
                    color = State.main_scoop_reachable(s.name)
                            and COLOR_READY or COLOR_BLOCKED
                else
                    if debug then status_str = " [RECV]" end
                    color = COLOR_GO
                end
            else
                -- Item arrived, not unlocked yet.
                if is_current_chain then status_str = " [CURRENT]" end
                color = State.main_scoop_reachable(s.name)
                        and COLOR_READY or COLOR_BLOCKED
            end

            -- The one color that is not about what you can act on: amber
            -- means someone in this scoop is still out there. Overrides the
            -- cascade above, except completion.
            if not s.completed and AP.effects and AP.effects.SurvivorScoopCompletion then
                local n_rescued, total = AP.effects.SurvivorScoopCompletion.progress(s.name)
                if total > 0 and n_rescued > 0 and n_rescued < total then
                    color = 0xFFFFAA00  -- amber: partially rescued
                    status_str = status_str .. string.format(" [%d/%d rescued]", n_rescued, total)
                end
            end

            if debug then
                if s.completed then
                    status_str = " [DONE]"
                end
                if s.flags_active then
                    status_str = status_str .. " [ON]"
                end

                local chain_str = ""
                if State.is_scoop_order_set() and s.category == "Main" then
                    local chain_pos = get_chain_position(s.name)
                    if chain_pos then
                        chain_str = string.format(" (%d/%d)", chain_pos, #scoop_order)
                    end
                end

                local manual_block = s.category == "Main"
                    and State.manual_main_blocker(s.name) or nil
                if manual_block then
                    imgui.text_colored("[wait: " .. manual_block .. "]", COLOR_BLOCKED)
                elseif imgui.button("Unlock##" .. s.name) then
                    M.unlock_scoop_gated(s.name)
                end
                imgui.same_line()

                if s.completion_event then
                    if imgui.button("Done##" .. s.name) then M.complete_scoop(s.name) end
                    imgui.same_line()
                end

                local order_str = s.order and string.format(" #%d", s.order) or ""
                local flag_str = s.primary_flag and string.format(" [%d]", s.primary_flag) or ""
                local npc_str = s.npcs and #s.npcs > 0 and (" - " .. table.concat(s.npcs, ", ")) or ""

                imgui.text_colored(
                    string.format("%s [%s%s]%s%s%s%s", s.name, s.category or "?", order_str, flag_str, chain_str, status_str, npc_str),
                    color
                )

                if imgui.is_item_hovered() then
                    local tip = ""
                    if s.primary_flag then tip = "Primary: " .. s.primary_flag end
                    if s.flags and #s.flags > 0 then
                        tip = tip .. (tip ~= "" and "\n" or "") .. "Flags: " .. table.concat(s.flags, ", ")
                    end
                    if s.completion_event then tip = tip .. "\nCompletes: " .. s.completion_event end
                    -- ALL-of, so say so: a scoop with two of these is not
                    -- done until both have been sent.
                    if s.completion_events and #s.completion_events > 0 then
                        tip = tip .. "\nCompletes when ALL of:"
                        for _, ev in ipairs(s.completion_events) do
                            tip = tip .. "\n  - " .. tostring(ev)
                        end
                    end
                    if s.conflict_group then
                        tip = tip .. "\nConflict group: " .. s.conflict_group
                    end
                    if s.conflict_blocked and s.conflict_blocker then
                        tip = tip .. "\nBlocked by: " .. s.conflict_blocker
                    end
                    if tip ~= "" then imgui.set_tooltip(tip) end
                end
            else
                if not side_header_shown and s.category ~= "Main" then
                    side_header_shown = true
                    imgui.text("Side Quests:")
                    local killed, kill_aim = psycho_progress()
                    if killed then
                        imgui.same_line()
                        imgui.text_colored(
                            string.format("   Killed: %d / %d", killed, kill_aim),
                            killed >= kill_aim and COLOR_GO or COLOR_READY)
                    end
                    local rescued, aim, kind = rescue_progress()
                    if rescued and not killed then
                        imgui.same_line()
                        local text, tint
                        if aim and kind == "goal" then
                            text = string.format("   Rescued: %d / %d",
                                                 rescued, aim)
                            tint = rescued >= aim and COLOR_GO or COLOR_READY
                        elseif aim then
                            text = string.format("   Rescued: %d  (next %d)",
                                                 rescued, aim)
                            tint = COLOR_READY
                        else
                            -- Savior met, or every milestone sent.
                            text = string.format("   Rescued: %d", rescued)
                            tint = COLOR_GO
                        end
                        imgui.text_colored(text, tint)
                    end
                end

                if s.completion_event and not s.completed then
                    if imgui.button("Done##" .. s.name) then M.complete_scoop(s.name) end
                    imgui.same_line()
                end

                imgui.text_colored(s.name .. status_str, color)
            end
        end
    end

    imgui.end_child_window()
end

-- Scoop finishes the game cannot make without a free SCQMove slot, made
-- through its own SCQManager.finishSCQ. The rules live in
-- DRAP/scoops/ScoopFinish; this is the engine side. One table rather than new
-- locals: this file's main chunk is at Lua's 200-local limit.
local SCOOP_FINISH = {
    INTERVAL = 0.5,
    -- The game's SCQ loop counts as running while SCQManager.moveListQue has
    -- run this recently. It runs every frame unless something pauses it, a
    -- Case File screen among them.
    LOOP_SECONDS = 0.25,
    next_check = 0,
    loop_seen = nil,
    hooked = false,
    hook_failed = false,
    was_active = false,
    -- A body to take away after a late finish (EnemyKindID), by scoop: Kent
    -- on day 3, Paul, Cletus. See SCOOP_FINISH.bodies.
    BODY_KIND = { [34] = 0x45, [39] = 0x47, [163] = 0x4F },
    -- Main-case flags CASCADE_FLAGS used to clear while their owner was not
    -- active. Nothing clears them now, but a save made before can still have
    -- them off, so Overtime puts them back for finished mains with the rest of
    -- the story (restore_overtime_story).
    OVERTIME_FLAGS = {
        [834] = "Medicine Run", [2434] = "Medicine Run", [2435] = "Medicine Run",
        [2436] = "Girl Hunting", [2437] = "A Promise to Isabela",
        [2438] = "Santa Cabeza", [2439] = "The Last Resort", [2440] = "The Butcher",
    },
}
M:add_singleton("scq", "app.solid.gamemastering.SCQManager")

do
    -- Main scoops by the flag that completes them: A Temporary Agreement's
    -- 273 is also the flag case 1 ends on, and The Last Resort completes on
    -- case 7's own FINISH.
    local main_completion_flags = {}
    for flag_id, row in pairs(COMPLETION_FLAGS) do
        local data = row.scoop and SCOOP_DATA[row.scoop]
        if data and data.category == "Main"
                and (COMPLETION_EVENT_TO_SCOOP[row.event] == row.scoop
                     or data.flag_completion_event == row.event) then
            main_completion_flags[flag_id] = row.scoop
        end
    end
    ScoopFinish.configure({
        exempt_flags = CULT_OFF,   -- the cult respawn clears these on purpose
        scoop_data = SCOOP_DATA,
        main_completion_flags = main_completion_flags,
    })
end

-- The hook only notes the time; nothing managed is called from inside it.
-- moveListQue has an address of its own (no folded aliases).
function SCOOP_FINISH.install_loop_hook()
    if SCOOP_FINISH.hooked or SCOOP_FINISH.hook_failed then return end
    local td = sdk.find_type_definition("app.solid.gamemastering.SCQManager")
    local m = td and td:get_method("moveListQue")
    local ok = m ~= nil and pcall(sdk.hook, m,
        function() SCOOP_FINISH.loop_seen = os.clock() end,
        function(retval) return retval end)
    if ok then
        SCOOP_FINISH.hooked = true
    else
        SCOOP_FINISH.hook_failed = true
        M.log("Scoop finish: could not watch SCQManager.moveListQue -- a main case"
            .. " will not wait for a Case File screen to close")
    end
end

function SCOOP_FINISH.loop_running(now)
    if not SCOOP_FINISH.hooked then return true end
    return SCOOP_FINISH.loop_seen ~= nil
        and now - SCOOP_FINISH.loop_seen <= SCOOP_FINISH.LOOP_SECONDS
end

--- The game's own finish: FINISH (and SUCCESS when asked), nothing if FINISH
--- is already on. It needs no slot. Frame thread only.
function SCOOP_FINISH.finish(scq_no, success)
    local mgr = M:get_singleton("scq")
    local scq = mgr and mgr:get()
    if not scq then return false end
    return pcall(function()
        scq:call("finishSCQ(System.Byte, System.Boolean)", scq_no, success == true)
    end)
end

--- Opens a held case row for the mission running on it (ScoopFinish.HELD_FOR
--- says why that's allowed). Deliberately not raw_set_flag_off, which keeps
--- refusing these flags for everything else.
function SCOOP_FINISH.reopen(row, mission)
    local efm = efm_mgr:get()
    if not efm then return false end
    local ok = pcall(function()
        efm:call("evFlagOff", row.success)
        efm:call("evFlagOff", row.finish)
    end)
    M.log(string.format("Scoop finish: scoop %d reopened for '%s' (FINISH %d, SUCCESS %d off) -- %s",
        row.scq, mission, row.finish, row.success, ok and "ok" or "failed"))
    return ok
end

--- Gives back the SCQMove slot a row holds, if it holds one. A survivor row in
--- a slot whose END goes on is read by the game's SCQ loop as "you met them,
--- left them and the scoop ran out": it sets the health of a survivor who is
--- not with Frank (and not JOIN, RESTRAINT or CONFINE) to 0, the Security
--- Room's included. A load gives the old half-finished rows their slots again,
--- so ending one with its slot still held empties the health of everyone
--- already delivered. With END on, a row without a slot never takes one.
--- @return number how many slot entries were freed
function SCOOP_FINISH.free_slot(tbl)
    local mgr = M:get_singleton("scq")
    local scq = mgr and mgr:get()
    if not scq then return 0 end
    local list = Shared.safe(function() return scq:get_field("mScqMoveList") end)
    if not list then return 0 end
    local freed = 0
    for _, m in Shared.iter_collection(list) do
        local rno = m and Shared.safe(function() return m:get_field("rno") end)
        local at = m and Shared.safe(function() return m:get_field("tblNo") end)
        if m and tonumber(rno) and tonumber(rno) ~= 0 and tonumber(at) == tbl then
            if pcall(function() m:set_field("rno", 0) end) then freed = freed + 1 end
        end
    end
    return freed
end

-- The Last Resort finishes on 839 (EV_SCQ_FINISH07), which the game raises
-- with the cutscene on leaving the tunnels for Leisure Park. Sometimes it
-- plays the cutscene and never raises 839: measured 2026-09-25, all five
-- bomb trucks and the cutscene's 298/318/319 on, 839 off, and the evFlagOn
-- hook never saw it. Another player's only came after three reloads. Once
-- everything the game would have checked is true, finish the case the way the
-- game does (839 and its SUCCESS, 2439), and the hook completes the scoop as
-- usual.
-- The game pauses its SCQ loop while a Case File screen is open and finishes
-- the case itself when the player presses Accept, so nothing is raised while
-- the loop is paused. ScoopFinish's own rule covers this case too; this stays
-- as a second net.
local LAST_RESORT_STATE = {}
LAST_RESORT_STATE.SCOOP = "The Last Resort"
LAST_RESORT_STATE.FINISH_FLAG = 839
LAST_RESORT_STATE.CUTSCENE_FLAG = 298          -- EV_EVENT37_A1, the exit cutscene
LAST_RESORT_STATE.TRUCK_FLAGS = { 2066, 2067, 2068, 2069, 2070 }
LAST_RESORT_STATE.SCENE = "s700"               -- Leisure Park
LAST_RESORT_STATE.WAIT_SECONDS = 5.0
LAST_RESORT_STATE.ready_since = nil
LAST_RESORT_STATE.next_check = 0

local function last_resort_fallback()
    local now = os.clock()
    if now < LAST_RESORT_STATE.next_check then return end
    LAST_RESORT_STATE.next_check = now + 0.5

    local ready = scoop_sanity_enabled
        and State.is_activated()
        and not State.is_endgame_reached()
        and received_scoops[LAST_RESORT_STATE.SCOOP] and not completed_scoops[LAST_RESORT_STATE.SCOOP]
        and not currently_unlocking
        and world_stable()
        and (not ScoopFinish.is_enabled() or SCOOP_FINISH.loop_running(now))
    if ready then
        local scene = get_current_scene()
        ready = scene ~= nil and scene:find(LAST_RESORT_STATE.SCENE) ~= nil
            and raw_check_flag(LAST_RESORT_STATE.CUTSCENE_FLAG) == true
            and raw_check_flag(LAST_RESORT_STATE.FINISH_FLAG) == false
    end
    if ready then
        for _, fid in ipairs(LAST_RESORT_STATE.TRUCK_FLAGS) do
            if raw_check_flag(fid) ~= true then ready = false break end
        end
    end
    if not ready then
        LAST_RESORT_STATE.ready_since = nil
        return
    end

    -- A dwell, so the game's own 839 always gets the first chance.
    LAST_RESORT_STATE.ready_since = LAST_RESORT_STATE.ready_since or now
    if now - LAST_RESORT_STATE.ready_since < LAST_RESORT_STATE.WAIT_SECONDS then return end
    LAST_RESORT_STATE.ready_since = nil
    M.log(string.format(
        "'%s': all five bombs in and the exit cutscene played, but flag %d never"
        .. " went on -- finishing the case", LAST_RESORT_STATE.SCOOP, LAST_RESORT_STATE.FINISH_FLAG))
    local row = ScoopFinish.row_of(LAST_RESORT_STATE.FINISH_FLAG)
    if ScoopFinish.is_enabled() and row and SCOOP_FINISH.finish(row.scq, true) then
        return
    end
    raw_set_flag_on(LAST_RESORT_STATE.FINISH_FLAG)
end

-- A late finish does not take away a body the area has already placed again.
-- A psychopath whose finish never came is placed at every area entry, and at
-- the end of every event (his own death scene included), with the 0 HP saved
-- at his death, so he stands at his start spot until the next area load (Paul
-- beside his survivor self, Kent beside his own corpse). So after a late
-- finish, hide any body of that kind at 0 HP for a while. Never one with
-- health left, and survivor Paul is an NPC, not an enemy, so he is never
-- matched.
-- His dying body is also at 0 HP until his death scene ends and the area
-- swaps it for the corpse on the floor. So nothing is hidden before that
-- scene has come and gone, or, when no scene plays (a save loaded in that
-- state), before HIDE_AFTER_SECONDS have passed since the finish was due.
-- sweep: kind -> { expires = os.clock, since = os.clock the finish was first
-- due, scene = a scene has played since }
SCOOP_FINISH.bodies = { SWEEP_SECONDS = 120, HIDE_AFTER_SECONDS = 3.0, sweep = {} }

function SCOOP_FINISH.bodies.event_playing()
    local etm = sdk.get_managed_singleton("app.solid.gamemastering.EventTimelineManager")
    return etm and Shared.safe(function() return etm:call("isEventPlaying") end) == true
end

function SCOOP_FINISH.bodies.scene_enemies()
    local sm = sdk.get_native_singleton("via.SceneManager")
    local smt = sdk.find_type_definition("via.SceneManager")
    local scene = sm and Shared.safe(function()
        return sdk.call_native_func(sm, smt, "get_CurrentScene()") end)
    local arr = scene and Shared.safe(function()
        return scene:call("findComponents(System.Type)",
            sdk.typeof("app.solid.enemy.EnemyController")) end)
    local out = {}
    if not arr then return out end
    local n = Shared.safe(function() return arr:get_size() end) or 0
    for i = 0, n - 1 do out[#out + 1] = Shared.safe(function() return arr:get_element(i) end) end
    return out
end

-- Called from on_frame (never from a hook).
function SCOOP_FINISH.bodies.hide(now)
    local sweep = SCOOP_FINISH.bodies.sweep
    if not next(sweep) then return end
    -- Not during a scene: the death scene itself may still be showing him.
    if SCOOP_FINISH.bodies.event_playing() then
        for _, s in pairs(sweep) do s.scene = true end
        return
    end
    for _, c in ipairs(SCOOP_FINISH.bodies.scene_enemies()) do
        local kind = c and Shared.safe(function() return c:call("get_KindID") end)
        local kind_n = kind and tonumber(tostring(kind))
        local s = kind_n and sweep[kind_n]
        if s and (s.scene or now - s.since >= SCOOP_FINISH.bodies.HIDE_AFTER_SECONDS) then
            local hpc = Shared.safe(function() return c:call("get_HitPoint") end)
            local hp = hpc and Shared.safe(function()
                return hpc:get_field("<CurrentHitPoint>k__BackingField") end)
            local go = Shared.safe(function() return c:call("get_GameObject") end)
            if hp ~= nil and tonumber(hp) <= 0 and go
                and Shared.safe(function() return go:call("get_DrawSelf") end) ~= false then
                Shared.safe(function()
                    go:call("set_DrawSelf", false)
                    go:call("set_UpdateSelf", false)
                end)
                M.log(string.format("hid psychopath body (kind 0x%X, 0 HP) left standing after"
                    .. " a late scoop finish", kind_n))
            end
        end
    end
    for kind, s in pairs(sweep) do
        if now >= s.expires then sweep[kind] = nil end
    end
end

-- Hideout's scene starts from door 517's own code: uOm111.excepDoorSearchTrg
-- does nothing but check that case 8 is running and start event 41, with no
-- check that it has already played, so each time the door opens after a room
-- load the scene plays again. Flag 2321 (EV_CASE_8_2) comes on with the scene
-- and stays on. Skipping the method once it's on leaves the door itself alone:
-- opening and closing are handled elsewhere. The address is not folded. The
-- hook only reads a value the frame tick keeps, and calls nothing managed.
SCOOP_FINISH.door = { SCENE_FLAG = 2321, played = false, skipped = 0, logged = 0 }

function SCOOP_FINISH.door.install()
    local door = SCOOP_FINISH.door
    if door.hooked then return end
    door.hooked = true
    local td = sdk.find_type_definition("solid.MT2RE.uOm111")
    local m = td and td:get_method("excepDoorSearchTrg")
    local ok = m ~= nil and pcall(sdk.hook, m,
        function()
            if door.played then
                door.skipped = door.skipped + 1
                return sdk.PreHookResult.SKIP_ORIGINAL
            end
        end,
        function(retval) return retval end)
    if not ok then
        M.log("Hideout door: could not watch door 517 -- its scene can play again")
    end
end

--- Frame side: what the hook reads, and the log line it can't write itself.
function SCOOP_FINISH.door.tick()
    local door = SCOOP_FINISH.door
    door.install()
    local v = raw_check_flag(door.SCENE_FLAG)
    if v ~= nil then door.played = scoop_sanity_enabled and v end
    if door.skipped ~= door.logged then
        door.logged = door.skipped
        M.log("Hideout door: scene already played, left as a plain door")
    end
end

--- Called from on_frame (never from a hook).
function SCOOP_FINISH.tick()
    local now = os.clock()
    if now < SCOOP_FINISH.next_check then return end
    SCOOP_FINISH.next_check = now + SCOOP_FINISH.INTERVAL
    SCOOP_FINISH.door.tick()
    local active = scoop_sanity_enabled and State.is_activated()
        and not State.is_endgame_reached() and world_stable()
    if not active then
        -- The title, a load or Overtime: the next session starts from nothing.
        if SCOOP_FINISH.was_active then ScoopFinish.reset() end
        SCOOP_FINISH.was_active = false
        ScoopFinish.tick({ active = false })
        return
    end
    SCOOP_FINISH.was_active = true
    SCOOP_FINISH.install_loop_hook()

    -- One read per flag per pass; nil (unreadable) is kept as "?".
    local seen = {}
    local function check(fid)
        local v = seen[fid]
        if v == nil then
            v = raw_check_flag(fid)
            if v == nil then v = "?" end
            seen[fid] = v
        end
        if v == "?" then return nil end
        return v
    end

    for _, row in ipairs(ScoopFinish.rows_to_reopen({
        check = check,
        is_running = function(name)
            return State.has_received(name) and not State.is_completed(name)
        end,
    })) do
        SCOOP_FINISH.reopen(row, ScoopFinish.HELD_FOR[row.scq])
        seen[row.finish], seen[row.success] = false, false
    end

    local finish = ScoopFinish.tick({
        check = check,
        now = now,
        active = true,
        loop_running = SCOOP_FINISH.loop_running(now),
        is_completed = State.is_completed,
        held = function(scq)
            local kc = _G.AP and _G.AP.effects and _G.AP.effects.KentChain
            return kc ~= nil and kc.holds_row ~= nil and kc.holds_row(scq) == true
        end,
    })
    for _, f in ipairs(finish) do
        local row = f.row
        local ok
        if f.direct then
            local freed = SCOOP_FINISH.free_slot(row.tbl)
            if freed > 0 then
                M.log(string.format("Scoop finish: scoop %d held a slot -- freed it first", row.scq))
            end
            ok = raw_set_flag_on(row.finish)
        else
            ok = SCOOP_FINISH.finish(row.scq, f.success)
        end
        -- A finish that keeps not taking is retried quietly after the first
        -- few, with one line to say so.
        if f.attempt <= ScoopFinish.MAX_QUICK_ATTEMPTS then
            M.log(string.format(
                "Scoop finish: scoop %d (FINISH %d%s) still unfinished after %.1f s (%s) -- %s",
                row.scq, row.finish,
                (f.success and row.success ~= 0) and (", SUCCESS " .. row.success) or "",
                now - f.since, f.reason, ok and (f.direct and "set its FINISH flag" or "finished it through finishSCQ")
                    or "finishSCQ failed"))
        elseif f.attempt == ScoopFinish.MAX_QUICK_ATTEMPTS + 1 then
            M.log(string.format(
                "Scoop finish: scoop %d (FINISH %d) is still unfinished after %d finishSCQ calls"
                .. " (%s) -- trying again every %d s", row.scq, row.finish,
                ScoopFinish.MAX_QUICK_ATTEMPTS, f.reason, ScoopFinish.RETRY_SECONDS))
        end
        local kind = SCOOP_FINISH.BODY_KIND[row.scq]
        if ok and kind then
            -- A repeat finish keeps the first sighting and any scene seen.
            local s = SCOOP_FINISH.bodies.sweep[kind]
            if not s then
                s = { since = f.since, scene = false }
                SCOOP_FINISH.bodies.sweep[kind] = s
            end
            s.expires = now + SCOOP_FINISH.bodies.SWEEP_SECONDS
        end
    end
    SCOOP_FINISH.bodies.hide(now)
end

--- Put back the story flags the 72 hours cleared (see OVERTIME_HIDEOUT_FLAGS).
local function restore_overtime_story()
    local wanted = {}
    local function finished_main(name)
        local data = name and SCOOP_DATA[name]
        return data and data.category == "Main" and completed_scoops[name]
    end
    for flag_id, name in pairs(CONTROLLED_FLAGS) do
        if finished_main(name) then wanted[flag_id] = true end
    end
    for flag_id, name in pairs(CASCADE_FLAGS) do
        if finished_main(name) then wanted[flag_id] = true end
    end
    for flag_id, name in pairs(SCOOP_FINISH.OVERTIME_FLAGS) do
        if finished_main(name) then wanted[flag_id] = true end
    end
    for flag_id, row in pairs(COMPLETION_FLAGS) do
        if finished_main(row.scoop) then wanted[flag_id] = true end
    end
    if raw_check_flag(OVERTIME.HIDEOUT_DONE_FLAG) == true then
        for _, fid in ipairs(OVERTIME.HIDEOUT_FLAGS) do wanted[fid] = true end
    end
    wanted[OVERTIME.EP_DOOR_FLAG] = true
    local want = {}
    for fid in pairs(wanted) do
        if not OVERTIME.LEAVE_OFF[fid] then want[#want + 1] = fid end
    end
    table.sort(want)

    local put = {}
    for _, fid in ipairs(want) do
        if raw_check_flag(fid) == false then
            -- Hook stood down: these are records of events that already
            -- played, not events, and 355 would fire its Hideout trigger.
            currently_unlocking = true
            raw_set_flag_on(fid)
            currently_unlocking = false
            put[#put + 1] = tostring(fid)
        end
    end
    if #put > 0 then
        M.log("Overtime: put back story flags the 72 hours left off ("
            .. table.concat(put, ", ") .. ")")
    end
end

function M.on_frame()
    if not hooks_installed and not hook_install_attempted then
        if Shared.is_in_game and Shared.is_in_game() then
            install_hooks()
        end
    end

    -- Apply completions and checks the evFlagOn hook queued (see the hook for
    -- why). Mains cannot be played in Overtime, so with 312 on a main's
    -- completion is the game's, not the player's: the 12-day title entry
    -- writes every main as finished in one burst. Those are neither completed
    -- nor sent. Seeing one before the restore has run is what marks an
    -- Overtime started from the title menu; a Day 3 ending writes none.
    -- 312 unreadable (a load) holds the queue for a later frame.
    local ot_now = raw_check_flag(OVERTIME.FLAG)
    if ot_now ~= nil and (#pending_completions > 0 or #pending_checks > 0
            or main_finishes_seen > 0 or #pending_triggers > 0) then
        local function is_main(name)
            local data = name and SCOOP_DATA[name]
            return data and data.category == "Main"
        end
        if ot_now and main_finishes_seen > 0 and not OVERTIME.story_restored
                and not OVERTIME.from_title then
            OVERTIME.from_title = true
            M.log("Overtime started from the title menu -- its finished mains"
                .. " are the game's own; no checks, no story flag restore")
        end
        main_finishes_seen = 0
        local checks, batch = pending_checks, pending_completions
        pending_checks, pending_completions, pending_completions_set = {}, {}, {}
        local dropped = 0
        local triggers = pending_triggers
        pending_triggers = {}
        for _, fid in ipairs(triggers) do
            local trigger = FLAG_TRIGGERS[fid]
            if trigger and not ot_now and not State.is_endgame_reached() then
                for _, target in ipairs(trigger.enable or {}) do
                    raw_set_flag_on(target)
                    M.log(string.format("Trigger: flag %d -> enabled %d", fid, target))
                end
                for _, target in ipairs(trigger.disable or {}) do
                    raw_set_flag_off(target)
                    M.log(string.format("Trigger: flag %d -> disabled %d", fid, target))
                end
            end
        end
        -- A title-menu Overtime earns nothing from the burst: it also writes
        -- rows with no scoop (Backup for Brad's 270, Ending A's 312, Memories,
        -- Greg's passage), and those checks went out unearned.
        for _, c in ipairs(checks) do
            if OVERTIME.from_title
                    or (ot_now and is_main(c[3] or COMPLETION_EVENT_TO_SCOOP[c[1]])) then
                dropped = dropped + 1
            elseif CALLBACKS.on_completion_detected then
                pcall(CALLBACKS.on_completion_detected, c[1], c[2], c[3])
            end
        end
        for _, scoop in ipairs(batch) do
            if ot_now and is_main(scoop) then
                dropped = dropped + 1
            else
                local ok, err = pcall(M.complete_scoop, scoop)
                if not ok then
                    M.log(string.format("complete_scoop('%s') failed: %s", scoop, tostring(err)))
                end
            end
        end
        if dropped > 0 then
            M.log(string.format("Overtime: ignored %d completion(s) and check(s)"
                .. " the game wrote with flag 312 on", dropped))
        end
    end

    -- Overtime first, so nothing below writes a flag in the frame it begins.
    if Shared.is_in_game() then
        local ot = raw_check_flag(OVERTIME.FLAG)
        if ot == true then
            OVERTIME.off_since = nil
            if not State.is_endgame_reached() then
                State.set_endgame_reached(true)
                M.log("Overtime detected (flag 312 on) -- the mod stops writing story flags")
                save_state()
            end
            if not OVERTIME.story_restored then
                OVERTIME.story_restored = true
                -- The restore puts back what DRAP's 72 hours switched off.
                -- A title-menu Overtime had no 72 hours: the game set its
                -- story the vanilla way, and the restore's start/success
                -- markers on top of that crashed SCQManager.checkQueStart.
                if OVERTIME.from_title then
                    M.log("Overtime from the title menu: story flag restore skipped")
                else
                    restore_overtime_story()
                end
            end
        elseif ot == false and State.is_endgame_reached() then
            OVERTIME.off_since = OVERTIME.off_since or os.clock()
            if os.clock() - OVERTIME.off_since >= OVERTIME.OFF_CONFIRM_SECONDS then
                OVERTIME.off_since = nil
                OVERTIME.story_restored = false
                OVERTIME.from_title = false
                State.set_endgame_reached(false)
                M.log("Flag 312 off in a loaded save -- back in the 72 hours, enforcement resumes")
                save_state()
            end
        end
    else
        OVERTIME.off_since = nil
    end

    -- World-stability tracking + parked unlock/reapply draining.
    update_world_stability()

    if Shared.is_in_game() then
        last_resort_fallback()
        SCOOP_FINISH.tick()
    end

    -- Process flag clears scheduled from the evFlagOn pre-hook. The one-frame
    -- delay lets the engine's evFlagOn body finish so the clear sticks.
    -- Not in Overtime: the title-menu start writes every main's completion
    -- before endgame is set, and with ScoopSanity on the guard queues a clear
    -- for each one -- a finished case the game would then replay.
    if next(pending_flag_clears) then
        for fid, _ in pairs(pending_flag_clears) do
            if ot_now == false and not State.is_endgame_reached()
                    and raw_check_flag(fid) then
                raw_set_flag_off(fid)
                if verbose_logging then
                    M.log(string.format(
                        "ScoopSanity guard: cleared flag %d (suppressed completion -> allow legitimate refire)",
                        fid))
                end
            end
            pending_flag_clears[fid] = nil
        end
    end

    -- Detect save reload (flag 769 off = pre-Jessie). Deactivation is
    -- destructive (wipes side-scoop unlocks + persists), so guard it two ways:
    -- gameplay-only (the title screen reads 769 confirmed-false forever) and a
    -- RELOAD_CONFIRM_SECONDS dwell (failed/pre-restore reads reset the timer).
    local in_game = Shared.is_in_game()
    if not in_game then
        jessie_false_since = nil
    end

    if in_game and State.is_activated() then
        local jessie_on = raw_check_flag(JESSIE_FLAG)
        if jessie_on == false then
            jessie_false_since = jessie_false_since or os.clock()
            if os.clock() - jessie_false_since >= RELOAD_CONFIRM_SECONDS then
                jessie_false_since = nil
                M.log("RELOAD DETECTED: Flag 769 off -- deactivating until Meet Jessie replays")
                State.deactivate_for_reload()
            end
        else
            jessie_false_since = nil
        end
    elseif in_game and not State.is_activated() and scoop_sanity_enabled then
        jessie_false_since = nil
        local jessie_on = raw_check_flag(JESSIE_FLAG)
        if jessie_on == true then
            activate_ap("RELOAD DETECTED: Flag 769 on -- activating AP enforcement")
        end
    end

    -- ScoopSanity: keep time freeze matching game state (past stairs or Meet
    -- Jessie). Gameplay-gated like the reload detector -- title-screen flags
    -- read confirmed-false and the unfreeze branch used to fire on every exit.
    -- Not in Overtime: Overtime runs its own clock, and nothing there would
    -- ever lift the freeze. An Overtime reached through the 72 hours only ran
    -- because the ending writes the clock, and a start from the title menu
    -- (263/264 on, 769 off) stood frozen at Day 4 20:00. A freeze carried in
    -- from the 72 hours is released here, so a reload does not restore it.
    if in_game and scoop_sanity_enabled and efm_mgr:get()
            and State.is_endgame_reached() then
        if State.is_time_frozen() then
            State.set_time_frozen(false)
            M.log("Overtime: ScoopSanity time freeze released")
            if CALLBACKS.on_time_unfreeze then pcall(CALLBACKS.on_time_unfreeze) end
            save_state()
        end
    elseif in_game and scoop_sanity_enabled and efm_mgr:get() then
        local past_stairs = raw_check_flag(NEW_GAME_FLAGS[1]) and raw_check_flag(NEW_GAME_FLAGS[2])
        local jessie_on = raw_check_flag(JESSIE_FLAG)

        -- Freezing on a confirmed-true read is always safe; unfreezing
        -- requires confirmed-false on both flags -- a failed read during a
        -- load screen must not unfreeze.
        if (past_stairs == true or jessie_on == true) and not State.is_time_frozen() then
            State.set_time_frozen(true)
            M.log(string.format("ScoopSanity: time freeze applied (past_stairs=%s, jessie=%s)",
                tostring(past_stairs), tostring(jessie_on)))
            if CALLBACKS.on_time_freeze then pcall(CALLBACKS.on_time_freeze) end
            save_state()
        elseif past_stairs == false and jessie_on == false and State.is_time_frozen() then
            State.set_time_frozen(false)
            M.log("ScoopSanity: pre-stairs -- clearing time freeze")
            if CALLBACKS.on_time_unfreeze then pcall(CALLBACKS.on_time_unfreeze) end
        end
    end

    -- Suppress door randomization while Hideout is active so Isabela follows
    -- through doors correctly. Uses flag checks so it works with or without ScoopSanity.
    -- Flag 776 = Hideout primary, flag 2322 = Hideout completion.
    if door_randomizer_enabled and efm_mgr:get() then
        local hideout_flag_on = raw_check_flag(776)
        local hideout_done    = raw_check_flag(2322) or completed_scoops["Hideout"]
        local should_suppress = hideout_flag_on and not hideout_done
        local dr = AP and AP.DoorRandomizer
        if dr and dr.set_suppressed then
            dr.set_suppressed(should_suppress == true)
        end
    end

    -- ScoopSanity EP shutters: game-flow floor,
    -- persisted via in-game flags 765/2280.
    hold_ep_shutter_flow()
    settle_brad_record()
    poll_multi_event_completions()

    -- Manage Entrance Plaza door (flag 276) for Rescue the Professor.
    -- Uses raw flag checks so it works with or without ScoopSanity.
    -- Flag 275 = Rescue the Professor primary flag.
    -- When professor is active: one-time disable of 276, then hands-off so
    -- the game can re-enable it during the completion cutscene.
    -- When professor is NOT active: enable 276 in Paradise Plaza, disable elsewhere.
    -- Not in Overtime: the restore leaves 276 on there (OVERTIME_EP_DOOR_FLAG).
    if State.is_activated() and efm_mgr:get() and not State.is_endgame_reached() then
        local professor_flag_on = raw_check_flag(275)
        local professor_done = completed_scoops["Rescue the Professor"]
        local professor_active = professor_flag_on and not professor_done

        if professor_active then
            -- One-time disable: turn 276 OFF the first frame after
            -- Rescue the Professor becomes active.
            if not professor_276_disabled then
                if raw_check_flag(276) then
                    raw_set_flag_off(276)
                    M.log("Entrance Plaza door: disabled flag 276 (Rescue the Professor activated)")
                end
                professor_276_disabled = true
            end
            -- After one-time disable, leave 276 alone -- the game will
            -- enable it at the right moment for the completion cutscene.
        else
            professor_276_disabled = false  -- reset for next activation
            if get_current_area_index() == AREA.PARADISE_PLAZA then
                if not raw_check_flag(276) then
                    currently_unlocking = true
                    raw_set_flag_on(276)
                    currently_unlocking = false
                end
            else
                if raw_check_flag(276) then
                    raw_set_flag_off(276)
                end
            end
        end
    end

    -- Poll-class deferral retries (flag prereqs + required items, e.g.
    -- the Carlito's Hideout Key). The state machine only checks scoops
    -- that previously deferred, so the common case is a single next().
    State.poll_deferred_retries()

    -- Session-gated: never reconcile flags against the title screen's
    -- cleared/menu state. Cutscenes keep their player session, so
    -- enforcement behavior there is unchanged. (Console force_enforce
    -- remains ungated for manual use.)
    if is_player_session() then
        enforce_flags()
    end
    M.Progress.observe()
end

re.on_frame(function()
    M.on_frame()
end)

_G.scoop_unlock     = function(name) return M.unlock_scoop_gated(name) end
_G.scoop_complete   = function(name) return M.complete_scoop(name) end
_G.scoop_unlock_all = function() return M.unlock_all() end
_G.scoop_enforce    = function() M.force_enforce() end
_G.scoop_activate   = function() M.force_activate() end
_G.scoop_newgame_reset = function() M.reset_for_new_game() end
_G.scoop_blacklist     = function(flag_id, reason) M.blacklist_flag(flag_id, reason) end
_G.scoop_unblacklist   = function(flag_id) M.unblacklist_flag(flag_id) end

-- Simone's box was sized from her bundled spawn point, not measured in game.
-- Stand next to her and call this to see whether she is covered; widen with
-- drap_simone_set_box if the flag is not being held.
_G.drap_simone_status = function()
    local x, y, z = get_player_pos_xyz()
    if not x then
        M.log("Simone: player not spawned (no position available)")
        return
    end
    M.log(string.format(
        "Simone: pos=(%.2f, %.2f, %.2f) area=%s in_box=%s flag295=%s"
            .. " box=x[%.1f,%.1f] y[%.1f,%.1f] z[%.1f,%.1f]",
        x, y, z, tostring(get_current_area_index()),
        tostring(player_is_with_simone()), tostring(raw_check_flag(SIMONE_FLAG)),
        SIMONE_BOX.min_x, SIMONE_BOX.max_x, SIMONE_BOX.min_y,
        SIMONE_BOX.max_y, SIMONE_BOX.min_z, SIMONE_BOX.max_z))
end
_G.drap_simone_set_box = function(min_x, max_x, min_y, max_y, min_z, max_z)
    SIMONE_BOX = {
        min_x = tonumber(min_x), max_x = tonumber(max_x),
        min_y = tonumber(min_y), max_y = tonumber(max_y),
        min_z = tonumber(min_z), max_z = tonumber(max_z),
    }
    M.log(string.format("Simone: box set to x[%.1f,%.1f] y[%.1f,%.1f] z[%.1f,%.1f]",
        SIMONE_BOX.min_x, SIMONE_BOX.max_x, SIMONE_BOX.min_y,
        SIMONE_BOX.max_y, SIMONE_BOX.min_z, SIMONE_BOX.max_z))
end

--- Stage the scoop list so every color is on screen at once, for checking
--- them in a vanilla debug session where no slot is connected.
---
--- Mint is the one that cannot be produced by hand: it needs Any Order on, AP
--- activated, two mains received, and one of them running -- and there is no
--- console route to Any Order otherwise. Everything here is state the debug
--- buttons already set, gathered into one call.
---
--- Read it on the normal Scoops tab, not the debug one: the debug view prints
--- the chain position instead of the colored list.
---
--- Mutates scoop state. Meant for a throwaway save; scoop_newgame_reset()
--- puts it back.
--- Why each main-story row is the color it is.
---
--- Prints the same inputs the cascade reads, in the same order it reads them,
--- so a surprising color can be traced to the state that produced it rather
--- than guessed at.
---
--- This describes the Main Story list on the normal Scoops tab. The debug tab
--- does not draw that list -- mains fall through to the scoop list below it,
--- which is a separate cascade. If what you see disagrees with this, check
--- which tab you are on first.
_G.scoop_color_why = function()
    local any_order = State.is_any_order()
    local running = any_order and State.active_main_scoop() or nil
    local highlight = any_order and running or M.get_current_chain_scoop()

    M.log(string.format("any_order=%s  activated=%s  running=%s  current=%s",
        tostring(any_order), tostring(State.is_activated()),
        tostring(running), tostring(M.get_current_chain_scoop())))

    -- scoop_order, not get_main_scoops_in_order(): the window walks the
    -- shuffled order, and a diagnostic listing a different one is misleading.
    for i, name in ipairs(scoop_order) do
        local has_item = State.has_ap_received(name) or State.has_received(name)
        local verdict, why
        if State.is_completed(name) then
            verdict, why = "grey", "completed"
        elseif not has_item then
            verdict, why = "dim grey", "no item yet"
        elseif name == highlight then
            verdict, why = "green", "this is the current one"
        elseif any_order and State.main_scoop_blocker(name) == nil then
            verdict, why = "green", "startable now"
        elseif State.main_scoop_reachable(name) then
            verdict, why = "mint",
                any_order and ("reachable, blocked by: "
                    .. tostring(State.main_scoop_blocker(name)))
                or "reachable, waiting its turn"
        else
            verdict, why = "blue", "cannot get there yet"
        end
        M.log(string.format("  %2d. %-26s %-9s %s", i, name, verdict, why))
    end
end

_G.scoop_color_demo = function()
    M.set_any_order_enabled(true)
    M.force_activate()

    local order = scoop_order
    if not order or #order < 2 then
        M.log("color demo: no scoop order set -- load a save first")
        return false
    end

    -- Two received so one can run and the other show as held up by it.
    State.mark_ap_received(order[1])
    State.mark_ap_received(order[2])
    M.activate_main_scoop(order[1])

    M.log(string.format(
        "color demo: '%s' running (green), '%s' should be mint if reachable "
        .. "or blue if not. Anything unreceived is grey.", order[1], order[2]))
    return true
end

_G.scoop_gui = function()
    local gui = require("DRAP/GUI")
    if gui then gui.show_window() end
end
_G.drap_reconciler = function(mode)
    if mode then M.set_reconciler_mode(mode) end
    local stats = M.get_reconciler_stats()
    local detail = ""
    if stats then
        local extra = stats.mismatches
            and string.format(" mismatches=%d", stats.mismatches)
            or (stats.applied and string.format(" writes=%d", #stats.applied) or "")
        detail = string.format(" | claims=%d conflicts=%d%s",
            stats.claims or 0, stats.conflicts or 0, extra)
    end
    print("Reconciler mode=" .. M.get_reconciler_mode() .. detail)
end
--- Suspend or restore the EP-shutter flow raise (issue #32 diagnostic).
---   drap_ep_flow_hold(false)  stop raising -- the shutters will close again
---   drap_ep_flow_hold(true)   restore
---   drap_ep_flow_hold()       report
_G.drap_ep_flow_hold = function(on)
    if on ~= nil then EP_FLOW.hold_enabled = (on == true) end
    local mgr = flow_manager()
    local cur = mgr and tonumber(Shared.safe(function()
        return mgr:call("getGameFlow")
    end))
    M.log(string.format("EP flow hold: %s | current game flow = %s",
        EP_FLOW.hold_enabled and "ON (raising to 150)" or "SUSPENDED",
        tostring(cur)))
end

_G.scoop_verbose = function(on)
    if on == nil then on = not verbose_logging end
    M.set_verbose_logging(on)
end
_G.scoop_newgame = function()
    print("New game: " .. tostring(M.is_new_game()))
    print("Use scoop_newgame_reset() to force reset")
end
_G.scoop_chain = function()
    if not State.is_scoop_order_set() then print("No scoop order set"); return end
    local current = M.get_current_chain_scoop()
    for i, name in ipairs(scoop_order) do
        local done = completed_scoops[name] and "D" or "."
        local recv = received_scoops[name] and "R" or "."
        local marker = (name == current) and " <<<" or ""
        print(string.format("  %d. [%s%s] %s%s", i, recv, done, name, marker))
    end
end
_G.scoop_status = function()
    print(string.format("AP Activated: %s | Time Frozen: %s | Chain Set: %s",
        tostring(State.is_activated()), tostring(State.is_time_frozen()), tostring(State.is_scoop_order_set())))
    print(string.format("Save: %s", tostring(save_filename or "none")))
    print(string.format("Overtime: %s | flag %d = %s",
        tostring(State.is_endgame_reached()), OVERTIME.FLAG, tostring(raw_check_flag(OVERTIME.FLAG))))
    for _, s in ipairs(M.get_all_status()) do
        local m = (s.received and "R" or ".") .. (s.flags_active and "A" or ".") .. (s.completed and "C" or ".")
        print(string.format("[%s] %s (%s)", m, s.name, s.category or "?"))
    end
end
_G.scoop_main = function()
    for i, name in ipairs(M.get_main_scoops_in_order()) do
        local data = SCOOP_DATA[name]
        local recv = received_scoops[name] and "R" or "."
        local done = completed_scoops[name] and "D" or "."
        local flag_on = data.primary_flag and raw_check_flag(data.primary_flag) and "ON" or "off"
        print(string.format("  %d. [%s%s] %s (flag %d = %s)",
            i, recv, done, name, data.primary_flag or 0, flag_on))
    end
end

M.log(string.format("ScoopUnlocker loaded | Controlled: %d | Cascade: %d | Side: %d | Completion: %d | Blacklist: %d | Triggers: %d | Conflicts: %d",
    count_keys(CONTROLLED_FLAGS), count_keys(CASCADE_FLAGS), count_keys(ALL_SIDE_SCOOP_FLAGS), count_keys(COMPLETION_FLAGS),
    count_keys(FLAG_BLACKLIST), count_keys(FLAG_TRIGGERS), count_keys(CONFLICT_GROUPS)))

return M
