-- DRAP/SceneFixups.lua
-- Per-scene fixups applied automatically on scene load.
-- See docs/reframework/features/scene_fixups.md.
--
-- Hooks AreaManager.onLoadMapEvent. Each registered scene path runs a
-- precondition check and applies its tweak, with per-frame retry until the
-- targeted state is populated.

local M = {}

local Shared = require("DRAP/Shared")
local Activation = require("DRAP/Activation")
local log = Shared.create_logger("SceneFixups")
M.log = log

------------------------------------------------------------
-- State
------------------------------------------------------------

local hook_installed = false
local frame_cb_installed = false
-- { [key] = { fn, scene, epoch, frames, arrived } }. An entry belongs to the
-- scene and the load that queued it, and is dropped the moment either changes.
local pending = {}
local load_signals = 0    -- bumped by the native hook, read on the frame
local seen_signals = 0
local load_epoch = 0      -- one per map load seen on the frame

local function current_scene()
    local am = sdk.get_managed_singleton("app.solid.gamemastering.AreaManager")
    if not am then return nil end
    local path
    pcall(function() path = am:get_field("CurrentLevelPath") end)
    path = tostring(path or "")
    if path == "" then return nil end
    return path
end

local function queue_fixup(key, scene, fn)
    pending[key] = { fn = fn, scene = scene, epoch = load_epoch, frames = 0 }
end

-- Forward reference; set after the require chain runs.
local function get_scoop_unlocker()
    return _G.AP and _G.AP.ScoopUnlocker
end

------------------------------------------------------------
-- Per-scene fixup functions
-- Each returns true on success (stop retrying), false to keep trying.
------------------------------------------------------------

-- Area codes used by AreaManager.
local AREA_S100 = 256   -- Entrance Plaza
local AREA_S136 = 288   -- Security Room
local AREA_S138 = 290   -- "Zombie hallway" safe-room variant (the trigger we hijack)
local AREA_S231 = 535   -- Rooftop (canonical "from-area" for the rescue cutscene)

-- Forward declaration: get_escort_count is defined further down but referenced
-- from fixup_s136 below. Without this, Lua resolves the name as a (nil) global
-- at parse time and every fixup call throws silently inside pcall, burning
-- the full retry budget. See scene_fixups.md.
local get_escort_count

-- The Security Room's door to Entrance Plaza (PREF_uOm114) reads "welded
-- shut"; DRAP hides it. Returns true once it is hidden (or already was),
-- false to keep waiting for the OmList.
local function hide_sr_door()
    local am = sdk.get_managed_singleton("app.solid.gamemastering.AreaManager")
    if not am then return false end
    local list
    pcall(function() list = am:get_field("OmList") end)
    if not list then return false end
    local count
    pcall(function() count = list:call("get_Count") end)
    count = tonumber(count) or 0
    if count == 0 then return false end

    for i = 0, count - 1 do
        local om
        pcall(function() om = list:call("get_Item", i) end)
        if om then
            local td = om:get_type_definition()
            local tname = (td and td:get_full_name()) or ""
            if tname == "solid.MT2RE.uOm114" then
                local go
                pcall(function() go = om:call("get_GameObject") end)
                if go then
                    local shown = true
                    pcall(function() shown = go:call("get_UpdateSelf") ~= false end)
                    if not shown then return true end
                    pcall(function() go:call("set_UpdateSelf", false) end)
                    pcall(function() go:call("set_DrawSelf", false) end)
                    log(string.format("s136: disabled uOm114 (OmList[%d])", i))
                    return true
                end
            end
        end
    end
    return false  -- keep waiting; OmList might not have populated yet
end

-- s136 (Security Room): disable the south-door barricade and, if the player
-- arrived via an EP->s136 redirect with an escorted NPC, patch
-- AreaManager.mAreaIndex/mOldAreaIndex so the rescue cutscene fires.
-- The arrival patch is applied once per load; only the door is retried.
-- See scene_fixups.md.
-- Escorted NPC count, or nil when it cannot be read (not the same as 0).
local function read_escort_count()
    local mgr = sdk.get_managed_singleton("app.solid.gamemastering.NpcManager")
    if not mgr then return nil end
    local n
    pcall(function() n = tonumber(mgr:call("getEscortNpcNum", 0)) end)
    return n
end

local function fixup_s136(entry)
    local su = get_scoop_unlocker()
    if not su or not su.is_ap_activated or not su.is_ap_activated() then
        return true   -- precondition not met -- bail
    end

    local am = sdk.get_managed_singleton("app.solid.gamemastering.AreaManager")
    if not am then return false end

    -- If escorted, patch area indices so the rescue cutscene's s231->s136
    -- check matches our redirected entries.
    -- Once per load, but only after a successful escort read: an unavailable
    -- NpcManager is not "no escort", so the arrival is tried again on the next
    -- frame, independently of the door.
    -- Each protected write is tracked on its own and only a failed one is
    -- retried; the arrival is done when the read worked and both writes held.
    if not entry.arrived then
        if entry.escort == nil then
            entry.escort = read_escort_count()
            if entry.escort ~= nil and entry.escort > 0 then
                local mai, moai
                pcall(function() mai = am:get_field("mAreaIndex") end)
                pcall(function() moai = am:get_field("mOldAreaIndex") end)
                log(string.format("s136 entry with escort: mAreaIndex=%d mOldAreaIndex=%d",
                    tonumber(mai) or 0, tonumber(moai) or 0))
            end
        end
        if entry.escort ~= nil then
            if entry.escort > 0 then
                if not entry.set_area then
                    entry.set_area = pcall(function() am:set_field("mAreaIndex", AREA_S136) end)
                end
                if not entry.set_old then
                    entry.set_old = pcall(function() am:set_field("mOldAreaIndex", AREA_S231) end)
                end
                if entry.set_area and entry.set_old then
                    entry.arrived = true
                    log(string.format("s136: patched mAreaIndex->%d mOldAreaIndex->%d",
                        AREA_S136, AREA_S231))
                end
            else
                entry.arrived = true
            end
        end
    end

    local door = hide_sr_door()
    return door and entry.arrived == true
end

-- Door-only re-run after a Security Room cutscene. A cutscene in the room
-- builds a fresh door without a map load, so the load hook never sees it
-- (harness SR-WELD-BASE: drawn again right after A Temporary Agreement's
-- scene). The escort patch above belongs to arriving and must not run again.
local function refix_s136_door()
    local su = get_scoop_unlocker()
    if not su or not su.is_ap_activated or not su.is_ap_activated() then
        return true
    end
    return hide_sr_door()
end

-- s100 (Entrance Plaza): when AP is active, register a DoorRandomizer
-- callback that catches the EP->s138 trigger and resolves the destination
-- at crossing time (door rando vs vanilla, solo vs escort). See scene_fixups.md.
-- door_id format: "<from_area>|<area_jump_name>|door<door_no>"
local STATIC_REDIRECT_DOOR_ID = "SCN_s100|s138|door0"

-- Leaving the Cultists' Hideout drops the player in Leisure Park. Nothing
-- else about the hideout is optional -- the raincoats take you there from
-- Paradise Plaza whether you like it or not -- so an exit into a locked
-- Leisure Park is a soft lock, and the two PP stickers inside needed both
-- regions reachable just to be collectable.
--
-- Redirected to where the Leisure Park door lands in Paradise Plaza, which is
-- the side the player came from. Read from drdr_doors.json, SCN_s700|s200.
local HIDEOUT_EXIT_TARGET = {
    target_area = "s200",
    target_pos = { x = 116.80, y = 0.00, z = -33.70 },
    target_angle = { x = 0.0, y = 1.33, z = 0.0 },
}
-- Told by walking up to the door, not by going through it. Announcing it at
-- the crossing meant there was no DialogueUI to draw into yet, and telling
-- someone where they came out after the fact is worse than warning them
-- first. Position read in game at the exit.
local HIDEOUT_EXIT_SCENE = "s504"
local HIDEOUT_EXIT_POS = { x = 88.566, y = 0.000, z = -100.590 }
local HIDEOUT_EXIT_RADIUS_SQ = 8.0 * 8.0   -- DoorPromptOverlay.ANCHOR_RADIUS_SQ
local near_hideout_exit = false
-- The door number has not been captured, so every plausible one is claimed.
-- Registering an id for a door that does not exist is inert, and a silent
-- miss here would look exactly like the redirect working.
local HIDEOUT_EXIT_DOOR_IDS = {
    "SCN_s504|s700|door0",
    "SCN_s504|s700|door1",
    "SCN_s504|s700|door2",
}

-- Canonical Rooftop->SafeRoom arrival (sourced from DoorRandomization.py's
-- "SCN_s231|s136|door0" entry); used for the escort path under non-randomizer
-- routing so the engine's rescue-complete cutscene trigger fires.
local NPC_TARGET_POS   = { x = 153.19, y = 9.32,  z = 216.92 }
local NPC_TARGET_ANGLE = { x = 0.0,    y = 0.93,  z = 0.0 }

-- Manual override for the NPC arrival; nil = use the canonical values.
local npc_target_index = nil

function M.set_npc_target_index(idx)
    npc_target_index = tonumber(idx)
    log("NPC redirect target index override = " .. tostring(npc_target_index))
end

-- Look up the AHL_areahits100_UD layouts list. Returns nil if not loaded.
local function get_ep_ahl_layouts()
    local ahlm = sdk.get_managed_singleton("app.solid.gamemastering.AreaHitLayoutManager")
    if not ahlm then return nil end
    local res_list
    pcall(function() res_list = ahlm:get_field("mAreaHitResource") end)
    if not res_list then return nil end
    local count
    pcall(function() count = res_list:call("get_Count") end)
    count = tonumber(count) or 0
    for i = 0, count - 1 do
        local entry
        pcall(function() entry = res_list:call("get_Item", i) end)
        if entry then
            local file
            pcall(function() file = entry:get_field("file") end)
            if tostring(file or "") == "AHL_areahits100_UD" then
                local pres
                pcall(function() pres = entry:get_field("pResource") end)
                if pres then
                    local layouts
                    pcall(function() layouts = pres:get_field("mpLayoutInfoList") end)
                    return layouts
                end
            end
        end
    end
    return nil
end

-- Diagnostic: log s136-bound entries in AHL_areahits100_UD (idx + positions).
-- Used to identify the air-vent doorway index for set_npc_target_index().
function M.list_s136_targets()
    local layouts = get_ep_ahl_layouts()
    if not layouts then
        log("AHL_areahits100_UD not loaded -- must be in EP")
        return
    end
    local lcount
    pcall(function() lcount = layouts:call("get_Count") end)
    lcount = tonumber(lcount) or 0
    log(string.format("s136-bound entries in AHL_areahits100_UD (%d total layouts):", lcount))
    for j = 0, lcount - 1 do
        local info
        pcall(function() info = layouts:call("get_Item", j) end)
        if info then
            local jump
            pcall(function() jump = info:get_field("AREA_JUMP_NAME") end)
            if tostring(jump or "") == "s136" then
                local trigger, arrival
                pcall(function() trigger = info:get_field("p__mCursorWorldPos") end)
                pcall(function() arrival = info:get_field("AREA_JUMP_POS__") end)
                local tx, ty, tz, ax, ay, az = 0,0,0, 0,0,0
                if trigger then pcall(function() tx = trigger.x; ty = trigger.y; tz = trigger.z end) end
                if arrival then pcall(function() ax = arrival.x; ay = arrival.y; az = arrival.z end) end
                log(string.format(
                    "  [%2d] trigger=(%.1f,%.1f,%.1f)  arrival=(%.1f,%.1f,%.1f)",
                    j, tx, ty, tz, ax, ay, az))
            end
        end
    end
end

-- Returns the count of escorted NPCs (0 if none or unable to query).
-- NOTE: assigns to the forward-declared local at the top of the file -- do
-- NOT add `local` here, that would shadow the forward decl and leave
-- fixup_s136's reference resolving to nil.
function get_escort_count()
    return read_escort_count() or 0
end

-- Transporting Isabela: send the player to the Rooftop, not the Security Room.
--
-- The mission breaks when she is delivered through the Entrance Plaza door.
-- Measured why: the Rooftop vent doorway is a PAIR of entries at one trigger,
-- and the engine picks between them by condition -- a plain jump gated
-- CHECK_NOT_EM_SET01=4096 and an evm32_a event gated CHECK_EM_SET01=4096
-- (EM_SET01 bit 12 resolves to flag 428 PL_IZABERA_CARRYBACK). The Entrance
-- Plaza door has six variants and NONE carries an event at all, so there is
-- nothing there to trigger.
--
-- Writing EVENT_NAME onto those variants does not help: stamped after load the
-- door still resolved as AreaHitJump, and stamped during registration (hooking
-- addAreaHitData) it did not even stick. The field is not a reachable lever.
--
-- So route the player to the Rooftop instead and let them use the real vent
-- door, which fires the real event with its own gating intact. Nothing is
-- fabricated.
--
-- Placed BELOW the door-randomizer tier deliberately: with the randomizer on,
-- sending the player somewhere else for this door is its job, and overriding
-- that would contradict the seed's logic.
local ISABELA_ROOFTOP_TARGET = {
    target_area = "s231",
    -- The vent doorway's own trigger, read from AHL_areahits200_UD[6]/[12].
    -- Landing on the prompt means one press to continue rather than a walk.
    target_pos = { x = 171.0, y = 9.5, z = 111.4 },
    target_angle = { x = 0.0, y = 0.93, z = 0.0 },
}

--- Is Isabela in the party right now?
---
--- Flag 428 is NOT usable for this: it reads false while she is being carried,
--- and the engine actively clears it within a frame if set by hand. Her NPC
--- record is reliable -- measured stype 34 (Npc2B_Isabela), mLiveState 2
--- (JOIN), while carried.
---
--- The stypes are resolved from the SurvivorType enum by NAME rather than
--- hardcoded, because there are four Isabela entries (Npc2B/2C/2D/83) for
--- different story contexts and the enum value does not track the name's hex.
local isabela_stypes = nil

local function get_isabela_stypes()
    if isabela_stypes ~= nil then return isabela_stypes end
    isabela_stypes = {}
    local td
    pcall(function()
        td = sdk.find_type_definition("app.solid.SurvivorDefine.SurvivorType")
    end)
    if not td then
        isabela_stypes = nil     -- retry later rather than caching a miss
        return {}
    end
    local fields = {}
    pcall(function() fields = td:get_fields() or {} end)
    for _, f in ipairs(fields) do
        local name, static, literal
        pcall(function()
            name = f:get_name()
            static = f:is_static()
            literal = f:is_literal()
        end)
        if static and literal and name and name:find("_Isabela", 1, true) then
            local v
            pcall(function() v = f:get_data(nil) end)
            if v ~= nil then isabela_stypes[tonumber(v)] = name end
        end
    end
    return isabela_stypes
end

local ISABELA_LIVE_STATE_JOIN = 2



local function isabela_in_party()
    local stypes = get_isabela_stypes()
    if not next(stypes) then return false, nil end
    local mgr = sdk.get_managed_singleton("app.solid.gamemastering.NpcManager")
    if not mgr then return false, nil end
    local list
    pcall(function() list = mgr:get_field("NpcInfoList") end)
    if not list then return false, nil end
    local count = 0
    pcall(function() count = tonumber(list:call("get_Count")) or 0 end)
    for i = 0, count - 1 do
        local info
        pcall(function() info = list:call("get_Item", i) end)
        if info then
            local stype, state
            pcall(function()
                stype = tonumber(info:get_field("<Name>k__BackingField"))
                state = tonumber(info:get_field("mLiveState"))
            end)
            if stype and stypes[stype] and state == ISABELA_LIVE_STATE_JOIN then
                return true, stypes[stype]
            end
        end
    end
    return false, nil
end

-- The Teleport Trap holds while she is in the party.
M.isabela_in_party = isabela_in_party

--- Tune the Rooftop arrival spot in game, and report whether she is detected.
---   drap_isabela_target()             -- read, plus the detection result
---   drap_isabela_target(x, y, z)      -- move the arrival point
_G.drap_isabela_target = function(x, y, z)
    if x and y and z then
        ISABELA_ROOFTOP_TARGET.target_pos =
            { x = tonumber(x), y = tonumber(y), z = tonumber(z) }
    end
    local p = ISABELA_ROOFTOP_TARGET.target_pos
    local has, who = isabela_in_party()
    log(string.format("Isabela rooftop target (%.2f, %.2f, %.2f) -- in party: %s %s",
        p.x, p.y, p.z, tostring(has), tostring(who or "")))
end

-- The canonical EP-to-SR door ID. When the door randomizer is active and
-- ScoopSanity has unlocked this edge (see DoorRandomization.SR_EP_EDGES),
-- this entry in DoorRandomizer.get_redirects() is the source of truth for
-- where pressing the EP-to-SR transition should send the player.
local EP_TO_SR_DOOR_ID = "SCN_s100|s136|door0"

-- Resolve the redirect target at door-crossing time. Order of precedence:
--
--   1. Door randomizer is active AND randomized SCN_s100|s136|door0: defer
--      to the randomizer's destination (regardless of escort count -- the
--      escort is carried along by NpcCarryover). This is the door we added
--      to the pool in DoorRandomization.SR_EP_EDGES under ScoopSanity.
--   2. Escort > 0 (non-randomizer or randomizer didn't pool the SR door):
--      route to the canonical Rooftop arrival point in s136 so the engine's
--      rescue-complete cutscene fires. Override via npc_target_index for
--      manual debugging.
--   3. Solo (non-randomizer or randomizer didn't pool the SR door): pick
--      the s136 entry whose trigger volume is closest to s138's trigger
--      volume. Original DRAP behavior preserved for non-rando configs.
local function resolve_redirect_target()
    local layouts = get_ep_ahl_layouts()
    if not layouts then return nil end
    local lcount
    pcall(function() lcount = layouts:call("get_Count") end)
    lcount = tonumber(lcount) or 0

    -- Tier 1: door randomizer's choice for the canonical EP->SR door.
    -- Applies regardless of escort count -- if the seed randomized the SR
    -- door, both player and any escorts go to the randomized destination.
    local dr = _G.AP and _G.AP.DoorRandomizer
    if dr and dr.is_enabled and dr.is_enabled() and dr.get_redirects then
        local redirects = dr.get_redirects() or {}
        local sr_redirect = redirects[EP_TO_SR_DOOR_ID]
        if sr_redirect and sr_redirect.target_area then
            log(string.format("Redirect target: DOOR_RANDOMIZER -> %s (via %s)",
                tostring(sr_redirect.target_area), EP_TO_SR_DOOR_ID))
            return {
                target_area = sr_redirect.target_area,
                target_pos = sr_redirect.target_pos,
                target_angle = sr_redirect.target_angle,
            }
        end
    end

    -- Tier 1.5: carrying Isabela. Route to the Rooftop so the player uses the
    -- vent door, which is the only one with the event her mission needs.
    local has_isabela, who = isabela_in_party()
    if has_isabela then
        log(string.format("Redirect target: ROOFTOP for Isabela (%s)",
            tostring(who)))
        return {
            target_area = ISABELA_ROOFTOP_TARGET.target_area,
            target_pos = ISABELA_ROOFTOP_TARGET.target_pos,
            target_angle = ISABELA_ROOFTOP_TARGET.target_angle,
        }
    end

    local escort = get_escort_count()

    -- Tier 2: escort path (non-randomizer routing). Route to the canonical
    -- Rooftop arrival point so the rescue-complete cutscene fires.
    if escort > 0 then
        if npc_target_index ~= nil then
            -- Manual override: use a specific AHL entry's arrival data.
            local info
            pcall(function() info = layouts:call("get_Item", npc_target_index) end)
            if info then
                local pos, angle
                pcall(function() pos = info:get_field("AREA_JUMP_POS__") end)
                pcall(function() angle = info:get_field("AREA_JUMP_ANGLE") end)
                if pos and angle then
                    log(string.format("Redirect target: NPC OVERRIDE idx=%d (escort=%d)",
                        npc_target_index, escort))
                    return { target_area = "s136", target_pos = pos, target_angle = angle }
                end
            end
            log(string.format(
                "NPC target idx=%d unreadable, falling back to canonical rooftop arrival",
                npc_target_index))
        end
        log(string.format("Redirect target: ROOFTOP ARRIVAL (escort=%d)", escort))
        return {
            target_area = "s136",
            target_pos = NPC_TARGET_POS,
            target_angle = NPC_TARGET_ANGLE,
        }
    end

    -- Tier 3: solo path -- pick the s136 entry closest to s138.
    local s138_pos
    for j = 0, lcount - 1 do
        local info
        pcall(function() info = layouts:call("get_Item", j) end)
        if info then
            local jump
            pcall(function() jump = info:get_field("AREA_JUMP_NAME") end)
            if tostring(jump or "") == "s138" then
                pcall(function() s138_pos = info:get_field("p__mCursorWorldPos") end)
                if s138_pos then break end
            end
        end
    end
    if not s138_pos then return nil end
    local sx, sy, sz = 0, 0, 0
    pcall(function() sx = s138_pos.x; sy = s138_pos.y; sz = s138_pos.z end)

    local best_dist, best_pos, best_angle, best_idx = math.huge, nil, nil, -1
    for j = 0, lcount - 1 do
        local info
        pcall(function() info = layouts:call("get_Item", j) end)
        if info then
            local jump
            pcall(function() jump = info:get_field("AREA_JUMP_NAME") end)
            if tostring(jump or "") == "s136" then
                local cur
                pcall(function() cur = info:get_field("p__mCursorWorldPos") end)
                if cur then
                    local cx, cy, cz = 0, 0, 0
                    pcall(function() cx = cur.x; cy = cur.y; cz = cur.z end)
                    local dx, dy, dz = cx - sx, cy - sy, cz - sz
                    local d = math.sqrt(dx*dx + dy*dy + dz*dz)
                    if d < best_dist then
                        best_dist = d
                        pcall(function() best_pos = info:get_field("AREA_JUMP_POS__") end)
                        pcall(function() best_angle = info:get_field("AREA_JUMP_ANGLE") end)
                        best_idx = j
                    end
                end
            end
        end
    end

    if not best_pos or not best_angle then return nil end
    log(string.format("Redirect target: SOLO idx=%d", best_idx))
    return { target_area = "s136", target_pos = best_pos, target_angle = best_angle }
end

local function fixup_s100()
    -- Both gates must be on for the redirect to apply:
    --   * ScoopSanity: in non-ScoopSanity, the EP<->SR door follows vanilla
    --     story flow (Backup for Brad cutscene opens it). DRAP shouldn't
    --     touch the s138 trigger -- the engine handles it.
    --   * AP activated: even under ScoopSanity, the redirect only makes
    --     sense after Jessie is met (which is what activates AP).
    -- Belt-and-suspenders: checking both makes the gate survive the debug
    -- `M.force_activate()` path, which sets ap_activated without going
    -- through the ScoopSanity milestone.
    local su = get_scoop_unlocker()
    local ss_on = su and su.is_scoop_sanity_enabled and su.is_scoop_sanity_enabled()
    local ap_on = su and su.is_ap_activated and su.is_ap_activated()
    if not su or not ss_on or not ap_on then
        local dr = _G.AP and _G.AP.DoorRandomizer
        if dr and dr.remove_static_redirect then
            pcall(dr.remove_static_redirect, STATIC_REDIRECT_DOOR_ID)
        end
        return true
    end

    local dr = _G.AP and _G.AP.DoorRandomizer
    if not dr or not dr.add_static_redirect then return true end

    -- Idempotent: if already registered, the callback resolves the target
    -- dynamically each crossing, so nothing to do.
    local existing = dr.get_static_redirects and dr.get_static_redirects() or {}
    if existing[STATIC_REDIRECT_DOOR_ID] then return true end

    -- Wait until AHL is loaded so resolve_redirect_target can find the entries.
    if not get_ep_ahl_layouts() then return false end

    dr.add_static_redirect(STATIC_REDIRECT_DOOR_ID, resolve_redirect_target)
    log("s100: registered EP->s138 -> s136 callback redirect (resolves at crossing)")
    return true
end

-- Entrance Plaza's store fences are two meshes run by one GameFlowSwitcher
-- (SCN_s100_FlowShutterDoors): every frame a mesh shows while flow <= its
-- _EndFlow. Most stores end at 110. Everyone Luvs Books ends at 160, which the
-- story passes at Rescue the Professor's Entrance Plaza scene (flow 170), and
-- out-of-order missions drag flow back under it. The AP logic counts that store
-- as open with the others, and four books are only placed there, so its fence
-- ends at 110 as well. Flow itself stays put: enemy sets and layouts read it.
-- Any connected slot, ScoopSanity or not: the logic says the same in both.
-- The switcher is rebuilt on every load of the area, so this runs on each one.
local BOOKSTORE_FENCE_END = 160
local STORE_FENCE_END = 110

local function open_bookstore_fence()
    if not Activation.is_active() then return true end

    local sm = sdk.get_native_singleton("via.SceneManager")
    local smt = sdk.find_type_definition("via.SceneManager")
    local scene
    pcall(function() scene = sdk.call_native_func(sm, smt, "get_CurrentScene()") end)
    local arr
    pcall(function()
        arr = scene:call("findComponents(System.Type)", sdk.typeof("app.solid.GameFlowSwitcher"))
    end)
    local n = 0
    pcall(function() n = arr:get_size() end)
    if n == 0 then return false end

    for i = 0, n - 1 do
        local list
        pcall(function() list = arr:get_element(i):get_field("GameFlowParams") end)
        local count = 0
        pcall(function() count = tonumber(list:call("get_Count")) or 0 end)
        if count == 0 then return false end
        for j = 0, count - 1 do
            pcall(function()
                local param = list:call("get_Item", j)
                if tonumber(param:get_field("_EndFlow")) == BOOKSTORE_FENCE_END then
                    param:set_field("_EndFlow", STORE_FENCE_END)
                    log("s100: Everyone Luvs Books fence now follows the other stores")
                end
            end)
        end
    end
    return true
end

local function fixup_s100_all()
    local fence_done = open_bookstore_fence()
    return fixup_s100() and fence_done
end

--- An active session (a slot connected, or drap_activate_debug), in every
--- mode. The area keys lock Leisure Park with or without ScoopSanity, and the
--- logic counts on this exit landing in Paradise Plaza either way. Not the
--- ScoopUnlocker's activation: that one only ever turns on under ScoopSanity.
local function hideout_redirect_wanted()
    return Activation.is_active() == true
end

-- The door locks judge a door by where it leads, so they have to look again
-- once the redirect is in or out: judged against Leisure Park, a locked
-- Leisure Park shuts the only way out of the hideout.
local function rejudge_doors()
    local dsl = _G.AP and _G.AP.DoorSceneLock
    if dsl and dsl.request_rescan then pcall(dsl.request_rescan) end
end

local function fixup_s504()
    local dr = _G.AP and _G.AP.DoorRandomizer
    if not dr or not dr.add_static_redirect then return true end

    -- Only an active AP or debug session redirects the exit; a vanilla run
    -- keeps the vanilla door. Drop one registered before the session went
    -- dormant.
    if not hideout_redirect_wanted() then
        if dr.remove_static_redirect then
            for _, door_id in ipairs(HIDEOUT_EXIT_DOOR_IDS) do
                pcall(dr.remove_static_redirect, door_id)
            end
        end
        rejudge_doors()
        return true
    end

    local existing = dr.get_static_redirects and dr.get_static_redirects() or {}
    if existing[HIDEOUT_EXIT_DOOR_IDS[1]] then return true end

    if dr.ensure_hook then pcall(dr.ensure_hook) end

    for _, door_id in ipairs(HIDEOUT_EXIT_DOOR_IDS) do
        dr.add_static_redirect(door_id, HIDEOUT_EXIT_TARGET)
    end
    rejudge_doors()
    log("s504: hideout exit redirected to Paradise Plaza")
    return true
end

-- Overtime's Special Forces come with the cutscene that plays on reaching
-- North Plaza from Carlito's Hideout: it raises 146 (EV_EVS22), and the
-- Special Forces enemy set needs 146 on and 151 off. Shuffled, the hideout's
-- North Plaza doors go elsewhere, the cutscene never plays and they never
-- come. So from the start of Overtime (312) until 146 is on, those doors keep
-- its vanilla target. Judged on the flags, so a reload or a second visit
-- before the cutscene gets the same door. Looked at again every second while
-- in the hideout rather than once on the load: a load can show the previous
-- save's flags for a moment.
local OVERTIME_FLAG = 312
local SPECIAL_FORCES_FLAG = 146
local HIDEOUT_SCENE = "SCN_s401"
local HIDEOUT_NP_DOOR_IDS = { "SCN_s401|s400|door0", "SCN_s401|s400|door1" }
local HIDEOUT_NP_CHECK_SECONDS = 1.0
local hideout_np_checked_at = -math.huge

local function event_flag(id)
    local efm = sdk.get_managed_singleton("app.solid.gamemastering.EventFlagsManager")
    if not efm then return nil end
    local ok, v = pcall(function() return efm:call("evFlagCheck", id) end)
    if not ok then return nil end
    return v == true
end

local function watch_hideout_np_door()
    local now = os.clock()
    if now - hideout_np_checked_at < HIDEOUT_NP_CHECK_SECONDS then return end
    hideout_np_checked_at = now

    local dr = _G.AP and _G.AP.DoorRandomizer
    if not (dr and dr.set_vanilla_hold) then return end
    local am = sdk.get_managed_singleton("app.solid.gamemastering.AreaManager")
    if not am then return end
    local path
    pcall(function() path = am:get_field("CurrentLevelPath") end)
    if tostring(path or "") ~= HIDEOUT_SCENE then return end

    local overtime = event_flag(OVERTIME_FLAG)
    local arrived = event_flag(SPECIAL_FORCES_FLAG)
    if overtime == nil or arrived == nil then return end
    local hold = Activation.is_active() == true and overtime and not arrived
    local changed = false
    for _, door_id in ipairs(HIDEOUT_NP_DOOR_IDS) do
        if dr.set_vanilla_hold(door_id, hold) then changed = true end
    end
    if changed then
        rejudge_doors()
        log(hold and "s401: Overtime and no Special Forces yet -- the North Plaza door keeps its vanilla target"
                 or "s401: the North Plaza door is back on its shuffled target")
    end
end

local FIXUPS = {
    SCN_s136 = fixup_s136,
    SCN_s100 = fixup_s100_all,
    SCN_s504 = fixup_s504,
}

------------------------------------------------------------
-- Hook + frame loop
------------------------------------------------------------

local function install_load_hook()
    if hook_installed then return true end
    local td = sdk.find_type_definition("app.solid.gamemastering.AreaManager")
    if not td then log("AreaManager type missing"); return false end
    local m = td:get_method("onLoadMapEvent")
    if not m then log("onLoadMapEvent method missing"); return false end

    -- Native hook: no managed calls here. It only counts the load; the frame
    -- reads CurrentLevelPath and queues the fixup.
    sdk.hook(m,
        function(args)
            load_signals = load_signals + 1
        end,
        function(retval) return retval end)

    hook_installed = true
    return true
end

-- Watch for AP activation while already in a fixup scene -- onLoadMapEvent
-- only fires on actual transitions, so we queue fixups manually on the
-- false->true edge.
local last_ap_active = false

local function check_ap_state_transition()
    local su = get_scoop_unlocker()
    local now = (su and su.is_ap_activated and su.is_ap_activated()) and true or false
    if now and not last_ap_active then
        log("AP state transitioned to ACTIVE -- applying fixups for current scene")
        if M.apply_for_current_scene then M.apply_for_current_scene() end
    end
    last_ap_active = now
end

-- Frame budget for retry. 600 (~10s @ 60FPS) handles slow scene loads where
-- the targeted state isn't populated by the time the fixup first runs.
local MAX_FRAMES = 600

-- On give-up: log OmList type bins so the user can diagnose missing targets.
local function _dump_omlist_for_diagnosis(scene)
    local am = sdk.get_managed_singleton("app.solid.gamemastering.AreaManager")
    if not am then
        log(string.format("  diag: AreaManager unavailable at give-up (scene=%s)", scene))
        return
    end
    local cur
    pcall(function() cur = am:get_field("CurrentLevelPath") end)
    log(string.format("  diag: CurrentLevelPath=%s", tostring(cur)))
    local list
    pcall(function() list = am:get_field("OmList") end)
    if not list then log("  diag: OmList nil"); return end
    local count
    pcall(function() count = list:call("get_Count") end)
    count = tonumber(count) or 0
    log(string.format("  diag: OmList count=%d", count))
    -- Bin by type name so we don't blast pages of duplicates.
    local bins = {}
    for i = 0, math.min(count - 1, 511) do
        local om
        pcall(function() om = list:call("get_Item", i) end)
        if om then
            local td = om:get_type_definition()
            local tname = (td and td:get_full_name()) or "?"
            bins[tname] = (bins[tname] or 0) + 1
        end
    end
    for tname, n in pairs(bins) do
        log(string.format("  diag:   %dx %s", n, tname))
    end
end

--- Warns before the door is used, so coming out somewhere other than Leisure
--- Park is expected rather than a surprise. Enter/exit edge, so walking away
--- and back says it again.
local function show_hideout_exit_toast()
    if not hideout_redirect_wanted() then
        near_hideout_exit = false
        return
    end
    local am = sdk.get_managed_singleton("app.solid.gamemastering.AreaManager")
    if not am then return end
    local path
    pcall(function() path = am:get_field("CurrentLevelPath") end)
    local scene = tostring(path or ""):gsub("^SCN_", "")
    if scene ~= HIDEOUT_EXIT_SCENE then
        near_hideout_exit = false
        return
    end

    local pm = sdk.get_managed_singleton("app.solid.PlayerManager")
    if not pm then return end
    local cond
    pcall(function() cond = pm:call("get_CurrentPlayerCondition") end)
    if not cond then return end
    local pos
    pcall(function() pos = cond:get_field("LastPlayerPos") end)
    if not pos then return end

    local dx, dy, dz
    pcall(function()
        dx = pos.x - HIDEOUT_EXIT_POS.x
        dy = pos.y - HIDEOUT_EXIT_POS.y
        dz = pos.z - HIDEOUT_EXIT_POS.z
    end)
    if not dx then return end

    local inside = (dx * dx + dy * dy + dz * dz) <= HIDEOUT_EXIT_RADIUS_SQ
    if inside == near_hideout_exit then return end
    near_hideout_exit = inside
    if not inside then return end

    local Notify = package.loaded["DRAP/Notify"] or require("DRAP/Notify")
    if Notify and Notify.send then
        pcall(Notify.send, "This exit leads to Paradise Plaza.",
            { duration = 6.0 })
    end
    log("player reached the hideout exit -- told about the redirect")
end

-- A Security Room cutscene rebuilds the door without a map load. PlayerReady
-- already polls for cutscenes and loads; when the player gets control back in
-- s136, queue the door again. Only that edge costs a managed read.
local SR_DOOR_PENDING = "SCN_s136 door"
local sr_was_ready = false

local function watch_sr_door()
    local pr = package.loaded["DRAP/PlayerReady"]
    if not (pr and pr.ready) then return end
    local ready = pr.ready(0.5) == true
    if ready and not sr_was_ready and not pending.SCN_s136 then
        local am = sdk.get_managed_singleton("app.solid.gamemastering.AreaManager")
        local path
        pcall(function() path = am:get_field("CurrentLevelPath") end)
        if tostring(path or "") == "SCN_s136" then
            log("s136: control back in the Security Room -- checking the Entrance Plaza door")
            queue_fixup(SR_DOOR_PENDING, "SCN_s136", refix_s136_door)
        end
    end
    sr_was_ready = ready
end

-- CurrentLevelPath can still name the old scene on the frame after the hook
-- fires. A counted load therefore waits for the path to move off the scene it
-- left, then queues that scene's fixup. A load back into the same scene never
-- moves it, so once the load has visibly settled (control was lost, then
-- came back) the path is taken as it stands. If it moves after that, the
-- destination is still picked up.
local last_path = nil
local awaiting = nil   -- { prev = scene left, saw_unready, fallback }

-- Lost readiness is recorded every frame, even while the scene is unknown.
local function note_readiness(aw)
    local pr = package.loaded["DRAP/PlayerReady"]
    if not (pr and pr.ready) then return false end
    local ok, r = pcall(pr.ready, 0.5)
    if not (ok and r == true) then
        aw.saw_unready = true
        return false
    end
    return true
end

-- A map load the hook counted: start a new epoch, drop whatever the last load
-- left waiting, and queue the fixup for the scene that is now current.
local function take_load_signals(here)
    if load_signals ~= seen_signals then
        seen_signals = load_signals
        load_epoch = load_epoch + 1
        for key in pairs(pending) do pending[key] = nil end
        awaiting = { prev = last_path }
    end
    if here then last_path = here end
    if not awaiting then return end
    local aw = awaiting
    local ready = note_readiness(aw)
    if not here then return end
    if here ~= aw.prev then
        awaiting = nil
        if FIXUPS[here] then queue_fixup(here, here, FIXUPS[here]) end
    elseif not aw.fallback and ready and aw.saw_unready then
        aw.fallback = true
        if FIXUPS[here] then queue_fixup(here, here, FIXUPS[here]) end
    end
end

local function install_frame_cb()
    if frame_cb_installed then return end
    re.on_frame(function()
        take_load_signals(current_scene())
        check_ap_state_transition()
        show_hideout_exit_toast()
        watch_sr_door()
        watch_hideout_np_door()
        if next(pending) == nil then return end
        local here = current_scene()
        for key, entry in pairs(pending) do
            if entry.epoch ~= load_epoch or (here and here ~= entry.scene) then
                log(string.format("Dropped %s fixup: the scene changed", key))
                pending[key] = nil
            elseif here then
                entry.frames = entry.frames + 1
                local ok, done = pcall(entry.fn, entry)
                if ok and done then
                    pending[key] = nil
                elseif entry.frames > MAX_FRAMES then
                    log(string.format("Gave up on %s fixup after %d frames", key, MAX_FRAMES))
                    _dump_omlist_for_diagnosis(entry.scene)
                    pending[key] = nil
                end
            end
        end
    end)
    frame_cb_installed = true
end

------------------------------------------------------------
-- Public API
------------------------------------------------------------

-- Register all fixups + install hook + frame callback. Idempotent.
function M.register()
    if not install_load_hook() then return false end
    install_frame_cb()
    log("Registered fixups: " ..
        (function()
            local names = {}
            for k, _ in pairs(FIXUPS) do table.insert(names, k) end
            return table.concat(names, ", ")
        end)())
    return true
end

-- Manually queue all fixups against the current scene. Use after a state
-- change that would have made a fixup eligible (e.g. AP activation while
-- standing in s136), since onLoadMapEvent only fires on actual transitions.
--- Registers the hideout redirect by hand, for testing it without a slot.
--- The fixup does this on entering s504 in a real run; this also installs the
--- areaJump hook, which the frame loop would otherwise never reach.
---
---   drap_hideout_exit(true)   -- redirect the exit into Paradise Plaza
---   drap_hideout_exit(false)  -- back to vanilla (Leisure Park)
_G.drap_hideout_exit = function(on)
    local dr = _G.AP and _G.AP.DoorRandomizer
    if not dr then log("DoorRandomizer not loaded"); return false end

    if on == false then
        for _, door_id in ipairs(HIDEOUT_EXIT_DOOR_IDS) do
            if dr.remove_static_redirect then
                pcall(dr.remove_static_redirect, door_id)
            end
        end
        rejudge_doors()
        log("hideout exit back to vanilla")
        return false
    end

    if dr.ensure_hook and not dr.ensure_hook() then return false end
    for _, door_id in ipairs(HIDEOUT_EXIT_DOOR_IDS) do
        dr.add_static_redirect(door_id, HIDEOUT_EXIT_TARGET)
    end
    rejudge_doors()
    log(string.format("hideout exit -> %s (%.2f, %.2f, %.2f)",
        HIDEOUT_EXIT_TARGET.target_area,
        HIDEOUT_EXIT_TARGET.target_pos.x,
        HIDEOUT_EXIT_TARGET.target_pos.y,
        HIDEOUT_EXIT_TARGET.target_pos.z))
    return true
end

function M.apply_for_current_scene()
    local cur = current_scene() or ""
    if cur ~= "" and FIXUPS[cur] then
        queue_fixup(cur, cur, FIXUPS[cur])
        log("Queued fixup for current scene: " .. cur)
    end
end

-- A slot connected while already standing in a fixup scene.
Activation.on_activate(function() M.apply_for_current_scene() end)

-- Console shortcuts for live debugging.
_G.drap_list_s136_targets = function() return M.list_s136_targets() end
_G.drap_set_npc_target_index = function(idx) return M.set_npc_target_index(idx) end

return M
