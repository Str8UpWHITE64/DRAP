-- DRAP/NpcCarryover.lua
-- NPC Carry-Over Handler for Door Randomizer
-- Rewrites NPC destinations when player goes through randomized doors

local Shared = require("DRAP/Shared")

local M = Shared.create_module("NpcCarryOver")

------------------------------------------------------------
-- Configuration
------------------------------------------------------------

local NPC_MANAGER_TYPE = "app.solid.gamemastering.NpcManager"
local NPC_PROXIMITY_THRESHOLD = 5.0  -- Max distance per axis for NPC to follow

-- A door crossing's carry-over pass runs within a couple of seconds of the
-- jump. Beyond this, a checkCarryOverNpc call belongs to something else
-- (cutscene, safety-area replacement) and must not see the old door's areas.
local STALE_TRANSITION_SECONDS = 10.0

------------------------------------------------------------
-- State
------------------------------------------------------------

local npc_mgr = M:add_singleton("npc", NPC_MANAGER_TYPE)

local hooks_installed = false
local hook_install_attempted = false

local check_carry_over_method = nil
local is_carry_over_method = nil

-- While this is in the future, isCarryOverNpc is answered TRUE.
--
-- Rewriting an NpcBaseInfo does NOT move the live NPC: measured, a warp that
-- reported "moved 2" still left both behind. On a redirected door the rewrite
-- works only because the ENGINE is carrying them at that moment and the edit
-- just changes where they land. A warp is not a pair the engine accepts --
-- isCarryOverNpc answers 0 for it -- so nothing carries them at all.
local warp_carry_until = 0
local warp_strand_until = 0     -- the reverse: answered FALSE (Teleport Trap)
local WARP_CARRY_SECONDS = 3.0
local npc_manager_td = nil

-- Spread carried-over NPCs apart slightly so they don't all stack on the
-- player on arrival.
local carry_over_counter = 0
local CARRY_OVER_OFFSET_STEP = 0.40

-- Per-area arrival marks for carried-over escorts.
--
-- dest.pos is the PLAYER's arrival point. The engine does not put an arriving
-- escort there; it puts them on their own mark beside the door. Measured from
-- three working vent arrivals -- Jeff (154.4, 9.2, 217.9), Natalie and Bill
-- (154.5, 9.2, 217.9) -- against the same survivor arriving broken through the
-- redirected Entrance Plaza door at (153.6, 9.2, 216.9).
--
-- Every other field of the NPC record is identical between the two routes
-- (situation, attribute, carry-over flag, area, live state), so the mark is
-- the only measured difference.
--
-- This only fixes WHERE they stand. The survivor speaks their line from their
-- own mouth, so being in the wrong place made the delivery wrong even once the
-- line played -- EscortVoice handles the line itself.
--
-- drap_carryover_pos(x, y, z) overrides area 288's mark live,
-- drap_carryover_pos() reports it, drap_carryover_pos(false) clears it.
local ARRIVAL_MARK = {
    [288] = { x = 154.5, y = 9.2, z = 217.9 },   -- s136 Security Room
}

------------------------------------------------------------
-- Helpers
------------------------------------------------------------

local extract_vec3 = Shared.vec3_extract
local make_vec3    = Shared.vec3_create

local function get_player_position()
    local player_mgr = sdk.get_managed_singleton("app.solid.PlayerManager")
    if player_mgr then
        local condition = nil
        pcall(function() condition = player_mgr:get_field("_CurrentPlayerCondition") end)
        if condition then
            local pos = nil
            pcall(function() pos = condition:get_field("LastPlayerPos") end)
            if pos then
                return extract_vec3(pos)
            end
        end
    end
    return nil
end

-- A corpse keeps the mLiveState it died with: a killed escort still reads
-- JOIN, measured on a real kill (hp 3500 -> 0, isDead true, state stayed 2).
-- So "is this a party member" has to ask isDead/hp, never the live state.
local function record_is_dead(info)
    local dead, hp = nil, nil
    pcall(function() dead = info:call("isDead") end)
    if dead == true then return true end
    pcall(function() hp = Shared.to_int(info:get_field("mVitalNew")) end)
    return hp ~= nil and hp <= 0
end

local function is_npc_near_player(npc_pos, player_pos, reach)
    if not npc_pos or not player_pos then return true end
    local r = reach or NPC_PROXIMITY_THRESHOLD
    local dx = math.abs((npc_pos.x or 0) - (player_pos.x or 0))
    local dy = math.abs((npc_pos.y or 0) - (player_pos.y or 0))
    local dz = math.abs((npc_pos.z or 0) - (player_pos.z or 0))
    return dx <= r and dy <= r and dz <= r
end

-- How far a follower may be from a vehicle driven through a door and still be
-- taken along: the reach the game uses to seat followers when the player gets in.
local VEHICLE_FOLLOW_REACH = 25.0

-- The followers seated in the player's vehicle, by survivor type, from the
-- game's own record of the ride (LastVehicleInfo.NpcInfos). n = how many.
local function seated_npc_types()
    local out = { n = 0 }
    local gm = sdk.get_managed_singleton("app.solid.gamemastering.GameManager")
    local li = gm and Shared.safe(function() return gm:get_field("mLastVehicleInfo") end)
    local list = li and Shared.safe(function() return li:get_field("NpcInfos") end)
    if not list then return out end
    for i = 0, Shared.get_collection_count(list) - 1 do
        local e = Shared.get_collection_item(list, i)
        local t = e and Shared.to_int(Shared.safe(function() return e:get_field("NpcType") end))
        if t and not out[t] then
            out[t] = true
            out.n = out.n + 1
        end
    end
    return out
end

------------------------------------------------------------
-- NPC Rewriting
------------------------------------------------------------

local function rewrite_single_npc(npc_obj, dest, index)
    if not npc_obj or not dest then return false end

    -- Stagger arrivals along x so 6 carry-overs don't stack on the player.
    carry_over_counter = carry_over_counter + 1
    local offset = CARRY_OVER_OFFSET_STEP * (carry_over_counter % 6)

    local new_area = dest.area_no
    -- The area's own escort mark when one is known, else the player's point.
    local base = ARRIVAL_MARK[new_area] or dest.pos
    local new_x = (base and base.x or 0) + offset
    local new_y = base and base.y or 0
    local new_z = base and base.z or 0

    pcall(function() npc_obj:set_field("mAreaNo", new_area) end)

    local new_pos = make_vec3(new_x, new_y, new_z)
    if new_pos then
        pcall(function() npc_obj:set_field("mPos", new_pos) end)
    end

    pcall(function() npc_obj:set_field("mCarryOverFlag", true) end)

    return true
end

--- Override or report the s136 arrival mark, for testing the escort-delivery
--- scene. drap_carryover_pos() to read, drap_carryover_pos(x, y, z) to set,
--- drap_carryover_pos(false) to fall back to the player's arrival point.
_G.drap_carryover_pos = function(x, y, z)
    if x == false then
        ARRIVAL_MARK[288] = nil
        M.log("s136 arrival mark cleared -- escorts use the player's point")
        return
    end
    if x and y and z then
        ARRIVAL_MARK[288] = { x = tonumber(x), y = tonumber(y), z = tonumber(z) }
    end
    local m = ARRIVAL_MARK[288]
    M.log(string.format("s136 arrival mark: %s",
        m and string.format("(%.2f, %.2f, %.2f)", m.x, m.y, m.z)
          or "none (player's arrival point)"))
end

local function rewrite_npc_list(npc_list, dest, player_area, player_pos, skip, reach, collect, collect_only)
    if not npc_list or not dest or not dest.area_no then return 0 end

    local count = Shared.get_collection_count(npc_list)
    if count == 0 then return 0 end

    -- Filter chain: only rewrite NPCs that are (1) party members
    -- (mLiveState == 2), (2) currently in the player's area, and (3)
    -- physically near the player. Anything else is unrelated to this
    -- carry-over event.
    local rewritten = 0
    for i = 0, count - 1 do
        local item = Shared.get_collection_item(npc_list, i)
        if item then
            local live_state, npc_area, npc_pos = nil, nil, nil
            pcall(function() live_state = Shared.to_int(item:get_field("mLiveState")) end)
            pcall(function() npc_area = Shared.to_int(item:get_field("mAreaNo")) end)
            pcall(function() npc_pos = extract_vec3(item:get_field("mPos")) end)

            local stype = nil
            if skip then
                pcall(function() stype = Shared.to_int(item:get_field("<Name>k__BackingField")) end)
            end
            local include = live_state == 2
                and not record_is_dead(item)
                and not (skip and stype and skip[stype])
                and (not player_area or not npc_area or npc_area == player_area)
                and (not player_pos or not npc_pos or is_npc_near_player(npc_pos, player_pos, reach))

            if include and (collect_only or rewrite_single_npc(item, dest, i)) then
                rewritten = rewritten + 1
                if collect then
                    local t = nil
                    pcall(function() t = Shared.to_int(item:get_field("<Name>k__BackingField")) end)
                    if t then collect[#collect + 1] = t end
                end
            end
        end
    end

    return rewritten
end

------------------------------------------------------------
-- Method Discovery
------------------------------------------------------------

local function discover_methods()
    npc_manager_td = sdk.find_type_definition(NPC_MANAGER_TYPE)
    if not npc_manager_td then return false end

    local methods = npc_manager_td:get_methods()
    if not methods then return false end

    for _, method in ipairs(methods) do
        if method then
            local ok, name = pcall(method.get_name, method)
            if ok and name and name == "checkCarryOverNpc" then
                check_carry_over_method = method
            elseif ok and name and name == "isCarryOverNpc" then
                is_carry_over_method = method
            end
        end
    end

    return check_carry_over_method ~= nil
end


-- Followers on foot beside a vehicle driven through a door: the game carries
-- their body across with the coordinates it had in the old area, so it
-- arrives in the air or in a wall. Their record is left alone (rewriting it
-- makes the game spawn a second body from it); the one body is moved next to
-- the player once the new area has loaded.
local strand_fix = nil
local STRAND_FIX_SECONDS = 25.0

local function strand_fix_tick()
    local fix = strand_fix
    if not fix then return end
    local now = os.clock()
    if now > fix.expires or #fix.types == 0 then strand_fix = nil return end
    if now < fix.next_at then return end
    fix.next_at = now + 0.5
    local mgr = npc_mgr:get()
    local pp = get_player_position()
    if not (mgr and pp) then return end
    -- The new area takes a few seconds to load. Until then a body found
    -- is the one in the old area, and moving it there carries the wrong spot
    -- across. Wait for the minimum, then for the player to stand at the
    -- arrival point (or a little longer, if that point is not known).
    if not fix.arrived then
        if now < fix.start_at then return end
        local at = fix.arrive_at
        if (at and math.abs(pp.x - at.x) < 15.0 and math.abs(pp.z - at.z) < 15.0)
            or now >= fix.start_at + 6.0 then
            fix.arrived = true
        else
            return
        end
    end
    for i, stype in ipairs(fix.types) do
        local ctl = Shared.safe(function() return mgr:call("searchNpc", stype) end)
        local go = ctl and Shared.safe(function() return ctl:call("get_GameObject") end)
        local tr = go and Shared.safe(function() return go:call("get_Transform") end)
        local raw = tr and Shared.safe(function() return tr:call("get_Position") end)
        local p = raw and extract_vec3(raw)
        if p then
            local dx, dz = p.x - pp.x, p.z - pp.z
            if math.sqrt(dx * dx + dz * dz) > 6.0 or math.abs(p.y - pp.y) > 1.5 then
                local a = (i - 1) * 2.1
                local v = Vector3f.new(pp.x + 2.5 * math.cos(a), pp.y, pp.z + 2.5 * math.sin(a))
                -- Whatever the body answers to: the handler's warp first,
                -- then the transform, then the handler's no-warp move; each
                -- attempt is read back by the next pass.
                fix.tries[stype] = (fix.tries[stype] or 0) + 1
                local n = fix.tries[stype]
                local ch = Shared.safe(function()
                    return go:call("getComponent(System.Type)", sdk.typeof("app.solid.CharacterHandler")) end)
                local how = "none"
                if n % 3 == 1 and ch then
                    if pcall(function() ch:call("warp(via.vec3, via.Quaternion)", v, Quaternion.new(1.0, 0.0, 0.0, 0.0)) end) then how = "warp" end
                elseif n % 3 == 2 then
                    if pcall(function() tr:call("set_Position", v) end) then how = "set_Position" end
                elseif ch then
                    if pcall(function() ch:call("set_PositionWithoutWarp(via.vec3)", v) end) then how = "no_warp" end
                end
                if n <= 9 then
                    M.log(string.format("stranded follower %d at (%.1f, %.1f, %.1f), try %d by %s", stype, p.x, p.y, p.z, n, how))
                end
            end
        end
    end
end

re.on_frame(function() pcall(strand_fix_tick) end)

-- A joined survivor whose record was not yet in the new area when the area
-- was built gets an off-screen controller (NpcOutsideList) as well as the
-- body the carry-over brings. The controller runs the survivor's health down
-- on the clock, counts as a second copy and puts them under "Far away" on
-- the HUD while they stand beside the player. Once a body exists for the
-- survivor, the controller is dropped with the list's own RemoveAt, from the
-- frame thread.
local outside_next_at = 0
local outside_logged = 0

local function outside_reconcile_tick()
    local now = os.clock()
    if now < outside_next_at then return end
    outside_next_at = now + 1.0
    if not Shared.is_in_game() then return end
    local mgr = npc_mgr:get()
    local list = mgr and Shared.safe(function() return mgr:get_field("NpcOutsideList") end)
    if not list then return end
    local count = Shared.get_collection_count(list)
    if not count or count == 0 then return end
    for i = count - 1, 0, -1 do
        local oc = Shared.get_collection_item(list, i)
        local stype = oc and Shared.to_int(Shared.safe(function() return oc:get_field("<mName>k__BackingField") end))
        local ctl = stype and Shared.safe(function() return mgr:call("searchNpc", stype) end)
        if ctl then
            local ok = pcall(function() list:call("RemoveAt", i) end)
            if ok and outside_logged < 40 then
                outside_logged = outside_logged + 1
                M.log(string.format("Dropped the off-screen controller of survivor %d (a body stands in the area)", stype))
            end
        end
    end
end

re.on_frame(function() pcall(outside_reconcile_tick) end)

------------------------------------------------------------
-- Hook Installation
------------------------------------------------------------

local function install_hooks()
    if hooks_installed or hook_install_attempted then return end
    hook_install_attempted = true

    if not discover_methods() then
        M.log("ERROR: Could not find required methods")
        return
    end

    -- Hook checkCarryOverNpc - this is where we rewrite NPC destinations
    local hook1_ok = pcall(function()
        sdk.hook(
            check_carry_over_method,
            -- PRE: Spoof args to vanilla so game's validation passes.
            --
            -- Argument order is destination first, then the area being left.
            -- That contradicts the dumped signature
            -- (probes/managers/NpcManager.txt:112):
            --   checkCarryOverNpc(UInt16 oldArea, UInt16 nextArea, UInt32 door)
            -- and it was "corrected" to match on 2026-08-08. That broke
            -- carry-over outright: every crossing afterwards marked ZERO
            -- records (NpcSaveGuard census carry=0 on four consecutive
            -- redirected doors, against carry=10 before), and the party was
            -- left behind. Reverted the same day.
            --
            -- So the dumped parameter NAMES are not reliable here -- only the
            -- observed behaviour is. Do not "fix" this order again without a
            -- crossing that proves it: the census carry count on the autosave
            -- right after a door is the measurement.
            --
            -- The transition must also be FRESH: last_transition persists
            -- until the next door, so without the age check any engine
            -- checkCarryOverNpc call minutes later (cutscene and safety-area
            -- flows call it too) was spoofed with a long-dead door crossing.
            function(args)
                local tr = nil
                if AP and AP.DoorRandomizer and AP.DoorRandomizer.get_last_transition then
                    tr = AP.DoorRandomizer.get_last_transition()
                end

                if tr and tr.randomized and tr.randomized.was_redirected
                    and tr.vanilla and tr.at
                    and (os.clock() - tr.at) <= STALE_TRANSITION_SECONDS then
                    local v_new = tr.vanilla.area_no
                    local v_old = tr.vanilla.area_no_old
                    if v_new then pcall(function() args[3] = sdk.to_ptr(v_new) end) end
                    if v_old then pcall(function() args[4] = sdk.to_ptr(v_old) end) end
                end
                return args
            end,
            -- POST: Rewrite NPC list to randomized destination
            function(retval)
                local tr = nil
                if AP and AP.DoorRandomizer and AP.DoorRandomizer.get_last_transition then
                    tr = AP.DoorRandomizer.get_last_transition()
                end

                if tr and tr.randomized and (tr.randomized.was_redirected or tr.riding)
                    and tr.at
                    and (os.clock() - tr.at) <= STALE_TRANSITION_SECONDS then
                    -- checkCarryOverNpc returns System.Void, so retval holds
                    -- leftover register garbage -- never a usable list. Read
                    -- the manager's NpcInfoList directly; the JOIN+area+
                    -- proximity filter in rewrite_npc_list picks out the
                    -- party members this hook is meant to redirect.
                    local npc_list = nil
                    local mgr = npc_mgr:get()
                    if mgr then
                        pcall(function()
                            npc_list = mgr:get_field("NpcInfoList")
                        end)
                    end

                    if npc_list and Shared.get_collection_count(npc_list) > 0 then
                        local dest = {
                            area_no = tr.randomized.area_no,
                            pos = tr.randomized.pos,
                        }
                        local player_area = tr.vanilla and tr.vanilla.area_no_old or nil
                        local player_pos = get_player_position()

                        -- Driving through a door, the game carries the
                        -- followers seated in the vehicle and seats them
                        -- again on the other side, but a follower on foot
                        -- keeps the spot they stood at in the old area and
                        -- arrives there in the new one: in the air or in a
                        -- wall, stuck. On a door that is not redirected
                        -- their records are left alone and the body is
                        -- moved by strand_fix_tick; the seated ones are left
                        -- to the game.
                        local skip, reach, only = nil, nil, false
                        if tr.riding then
                            reach = VEHICLE_FOLLOW_REACH
                            if not tr.randomized.was_redirected then
                                skip = seated_npc_types()
                                only = true
                            end
                        end
                        local moved = tr.riding and {} or nil
                        -- The player has already been moved to the new area when this
                        -- runs on some crossings, so the distance to them is not
                        -- meaningful; the area and the joined state decide.
                        if tr.riding then player_pos = nil end
                        local rewritten = rewrite_npc_list(npc_list, dest, player_area, player_pos, skip, reach, moved, only)
                        if moved and #moved > 0 then
                            local t0 = os.clock()
                            strand_fix = { types = moved, tries = {}, start_at = t0 + 3.0, arrive_at = dest.pos,
                                expires = t0 + STRAND_FIX_SECONDS + 9.0, next_at = 0 }
                        end
                        if rewritten > 0 or tr.riding then
                            if only then
                                M.log(string.format("Vehicle crossing to area %d: %d follower(s) on foot kept for the body move, %d seated left to the game",
                                    dest.area_no, rewritten, skip and skip.n or 0))
                            else
                                M.log(string.format("Rewrote %d NPCs to area %d%s", rewritten, dest.area_no,
                                    tr.riding and " (vehicle, redirected)" or ""))
                            end
                        end
                    end
                end
                return retval
            end
        )
    end)

    if not hook1_ok then
        M.log("ERROR: Failed to hook checkCarryOverNpc")
        return
    end

    -- Answer the carry-over verdict TRUE for the moment of a warp, so the
    -- engine moves the party itself. Its address is unique in the dump --
    -- checked with investigation/sdk/check_fold.py, which is mandatory before
    -- any hook here.
    if is_carry_over_method then
        pcall(function()
            sdk.hook(is_carry_over_method, function() end, function(retval)
                if os.clock() <= warp_carry_until then
                    return sdk.to_ptr(1)
                end
                if os.clock() <= warp_strand_until then
                    return sdk.to_ptr(0)
                end
                return retval
            end)
        end)
    end

    hooks_installed = true
    M.log("Hooks installed successfully")
end

------------------------------------------------------------
-- Party parking: moves the farthest party members' records into another
-- area so post-transition spawn waves stay small. Parked members remain
-- in the party (JOIN) and spawn normally when the player visits the park
-- area to collect them.
------------------------------------------------------------

--- Parks all but the nearest keep_n party members into park_area.
--- @param keep_n number|nil How many to keep with the player (default 8)
--- @param park_area number|nil Explicit mAreaNo to park into; when omitted,
---        uses the most common area found on non-party NPC records.
function M.park_party(keep_n, park_area)
    keep_n = tonumber(keep_n) or 8
    local mgr = npc_mgr:get()
    if not mgr then M.log("park: NpcManager unavailable") return 0 end
    local list = nil
    pcall(function() list = mgr:get_field("NpcInfoList") end)
    if not list then M.log("park: NpcInfoList unavailable") return 0 end

    local player_pos = get_player_position()
    local join, other_areas = {}, {}
    local count = Shared.get_collection_count(list)
    for i = 0, count - 1 do
        local info = Shared.get_collection_item(list, i)
        if info then
            local state, area, pos = nil, nil, nil
            pcall(function() state = Shared.to_int(info:get_field("mLiveState")) end)
            pcall(function() area = Shared.to_int(info:get_field("mAreaNo")) end)
            pcall(function() pos = extract_vec3(info:get_field("mPos")) end)
            if state == 2 and not record_is_dead(info) then  -- JOIN: party member
                local d = math.huge
                if pos and player_pos then
                    local dx = (pos.x or 0) - (player_pos.x or 0)
                    local dy = (pos.y or 0) - (player_pos.y or 0)
                    local dz = (pos.z or 0) - (player_pos.z or 0)
                    d = dx * dx + dy * dy + dz * dz
                end
                table.insert(join, { info = info, dist = d, area = area })
            elseif area and area >= 0 then
                other_areas[area] = (other_areas[area] or 0) + 1
            end
        end
    end

    if #join <= keep_n then
        M.log(string.format("park: party=%d <= keep=%d; nothing to do", #join, keep_n))
        return 0
    end

    -- The party's own area = modal mAreaNo among JOIN records.
    local join_area_counts = {}
    for _, j in ipairs(join) do
        if j.area then
            join_area_counts[j.area] = (join_area_counts[j.area] or 0) + 1
        end
    end
    local current_area, cur_n = nil, -1
    for a, n in pairs(join_area_counts) do
        if n > cur_n then current_area, cur_n = a, n end
    end

    park_area = tonumber(park_area)
    if not park_area then
        local best_n = -1
        for a, n in pairs(other_areas) do
            if a ~= current_area and n > best_n then park_area, best_n = a, n end
        end
    end
    if not park_area then
        M.log("park: no park area could be derived -- call drap_party_park(keep_n, area_no)")
        return 0
    end
    if park_area == current_area then
        M.log(string.format("park: derived area %d equals the party's area -- pass an explicit area_no", park_area))
        return 0
    end

    -- Keep the nearest keep_n; park the rest. mCarryOverFlag routes their
    -- eventual spawn through the carry-over appear points instead of their
    -- stale coordinates.
    table.sort(join, function(a, b) return a.dist < b.dist end)
    local parked = 0
    for i = keep_n + 1, #join do
        local ok = pcall(function()
            join[i].info:set_field("mAreaNo", park_area)
            join[i].info:set_field("mCarryOverFlag", true)
        end)
        if ok then parked = parked + 1 end
    end

    M.log(string.format(
        "park: parked %d of %d party members to area %d (kept nearest %d). "
        .. "Visit that area to collect them.", parked, #join, park_area, keep_n))
    return parked
end

_G.drap_party_park = function(keep_n, park_area)
    local n = M.park_party(keep_n, park_area)
    print(string.format("[DRAP] parked %d party member(s) -- see NpcCarryOver log for details", n))
end

--- Clears mCarryOverFlag on every JOIN record (optionally only in one
--- area). Parked members keep their park area but spawn via their stored
--- position instead of the carry-over path.
function M.unpark_party(area_filter)
    area_filter = tonumber(area_filter)
    local mgr = npc_mgr:get()
    if not mgr then M.log("unpark: NpcManager unavailable") return 0 end
    local list = nil
    pcall(function() list = mgr:get_field("NpcInfoList") end)
    if not list then M.log("unpark: NpcInfoList unavailable") return 0 end

    local cleared = 0
    local count = Shared.get_collection_count(list)
    for i = 0, count - 1 do
        local info = Shared.get_collection_item(list, i)
        if info then
            local state, area, carry = nil, nil, nil
            pcall(function() state = Shared.to_int(info:get_field("mLiveState")) end)
            pcall(function() area = Shared.to_int(info:get_field("mAreaNo")) end)
            pcall(function() carry = info:get_field("mCarryOverFlag") end)
            if state == 2 and carry == true
                and (not area_filter or area == area_filter) then
                local ok = pcall(function()
                    info:set_field("mCarryOverFlag", false)
                end)
                if ok then cleared = cleared + 1 end
            end
        end
    end
    M.log(string.format("unpark: cleared carry-over flag on %d record(s)%s",
        cleared, area_filter and (" in area " .. area_filter) or ""))
    return cleared
end

_G.drap_party_unpark = function(area_filter)
    local n = M.unpark_party(area_filter)
    print(string.format("[DRAP] cleared carry-over flag on %d record(s)", n))
end

------------------------------------------------------------
-- Armed auto-park: run park_party automatically on the next entry into
-- gameplay. For saves where a crashing cutscene triggers within seconds of
-- loading, there is no time to type the park command manually -- arm this
-- at the TITLE SCREEN, then load the save.
------------------------------------------------------------

local autopark_pending = nil   -- { keep_n, park_area } or nil
local autopark_was_in_game = false

_G.drap_party_autopark = function(keep_n, park_area)
    autopark_pending = { keep_n = tonumber(keep_n) or 8,
                         park_area = tonumber(park_area) }
    print(string.format("[DRAP] auto-park ARMED: keep %d on next game entry"
        .. " -- load your save now", autopark_pending.keep_n))
end

_G.drap_party_autopark_cancel = function()
    autopark_pending = nil
    print("[DRAP] auto-park disarmed")
end

local function autopark_tick()
    local in_game = Shared.is_in_game()
    if not in_game then
        autopark_was_in_game = false
        return
    end
    if autopark_was_in_game then return end
    autopark_was_in_game = true
    if not autopark_pending then return end

    local p = autopark_pending
    autopark_pending = nil
    local n = M.park_party(p.keep_n, p.park_area)
    M.log(string.format("auto-park fired on game entry: parked %d", n))
    print(string.format("[DRAP] auto-park fired: parked %d party member(s)", n))
end

-- Own frame hook: the main loop only calls M.on_frame while in-game, which
-- would blind the menu->game edge detection above.
re.on_frame(function()
    pcall(autopark_tick)
end)

------------------------------------------------------------
-- Public API
------------------------------------------------------------

--- Move the party to another area, for warps that bypass the engine.
---
--- A debug warp never goes through the engine's door path, so
--- checkCarryOverNpc never runs -- and that hook is the only place party
--- members get moved. Escorts were simply left behind.
---
--- Call this BEFORE moving the player: members are matched against the area
--- they are standing in right now, and the proximity filter is measured from
--- the player's current position.
---
--- @param area string|number scene code ("s400") or engine area index
--- @param pos table|nil destination position; the area's own arrival mark is
---            preferred over this when one is known (see ARRIVAL_MARK)
--- @return number how many were moved
--- Open the window in which the engine will agree to carry the party.
--- Call immediately before a warp; it lapses on its own.
function M.begin_warp_carry()
    install_hooks()
    warp_strand_until = 0
    warp_carry_until = os.clock() + WARP_CARRY_SECONDS
end

--- The opposite window, for the Teleport Trap: the engine is told no one
--- carries, so followers stay in the area they were in. That is what a warp
--- to an area pair the engine does not accept already does (measured, see
--- warp_carry_until); this makes the Rooftop and Entrance Plaza, which do
--- have a real door to the Security Room, behave the same.
function M.begin_warp_strand()
    install_hooks()
    warp_carry_until = 0
    warp_strand_until = os.clock() + WARP_CARRY_SECONDS
end

--- True while a loaded survivor's record is ESCORT (Brad). A warp must not
--- take a scripted escort out of the area his scene is running in.
--- @return boolean
function M.escort_loaded()
    local mgr = npc_mgr:get()
    if not mgr then return false end
    local list = Shared.safe(function() return mgr:get_field("NpcInfoList") end)
    if not list then return false end
    local count = Shared.get_collection_count(list) or 0
    for i = 0, count - 1 do
        local info = Shared.get_collection_item(list, i)
        if info then
            local state = Shared.safe(function() return Shared.to_int(info:get_field("mLiveState")) end)
            if state == 8 and not record_is_dead(info) then
                local stype = Shared.safe(function()
                    return Shared.to_int(info:get_field("<Name>k__BackingField")) end)
                local npc = stype and Shared.safe(function() return mgr:call("searchNpc", stype) end)
                if npc ~= nil then return true end
            end
        end
    end
    return false
end

function M.carry_party_to(area, pos)
    local area_no = tonumber(area)
    if not area_no and type(area) == "string" then
        local info = Shared.SCENE_INFO and Shared.SCENE_INFO[area]
        area_no = info and info.index or nil
    end
    if not area_no then
        M.log("carry-over: unknown area " .. tostring(area))
        return 0
    end

    -- With no destination and no mark for the area, rewrite_single_npc would
    -- place them at the origin. Leaving them where they are is the better
    -- failure -- an area-origin warp has nowhere sensible to put a follower.
    if not pos and not ARRIVAL_MARK[area_no] then
        M.log(string.format(
            "carry-over: no position for area %d -- party left behind", area_no))
        return 0
    end

    local mgr = npc_mgr:get()
    if not mgr then
        M.log("carry-over: NpcManager unavailable -- party not brought")
        return 0
    end
    local npc_list
    pcall(function() npc_list = mgr:get_field("NpcInfoList") end)
    if not npc_list then
        M.log("carry-over: NpcInfoList unreadable -- party not brought")
        return 0
    end

    -- The area the player is leaving, so members standing elsewhere are not
    -- swept up by a coincidental position match -- coordinates are per-area.
    local player_area
    pcall(function()
        local am = sdk.get_managed_singleton("app.solid.gamemastering.AreaManager")
        if am then player_area = Shared.to_int(am:get_field("mAreaIndex")) end
    end)

    -- Reported even when nothing moves. A silent zero is indistinguishable
    -- from the call never happening, which is exactly what it looked like the
    -- first time this ran.
    local player_pos = get_player_position()
    local moved = rewrite_npc_list(npc_list, { area_no = area_no, pos = pos },
        player_area, player_pos)
    if moved > 0 then
        M.log(string.format("Warp carry-over: moved %d NPC(s) to area %d",
            moved, area_no))
    else
        local total = Shared.get_collection_count(npc_list) or 0
        local joined, in_area, near = 0, 0, 0
        for i = 0, total - 1 do
            local item = Shared.get_collection_item(npc_list, i)
            if item then
                local st, na, np
                pcall(function() st = Shared.to_int(item:get_field("mLiveState")) end)
                pcall(function() na = Shared.to_int(item:get_field("mAreaNo")) end)
                pcall(function() np = extract_vec3(item:get_field("mPos")) end)
                if st == 2 and not record_is_dead(item) then
                    joined = joined + 1
                    if not player_area or na == player_area then
                        in_area = in_area + 1
                        if is_npc_near_player(np, player_pos) then near = near + 1 end
                    end
                end
            end
        end
        M.log(string.format(
            "Warp carry-over: moved 0 to area %d -- %d record(s), %d joined, "
            .. "%d in area %s, %d near player %s",
            area_no, total, joined, in_area, tostring(player_area), near,
            player_pos and string.format("(%.1f, %.1f, %.1f)",
                player_pos.x, player_pos.y, player_pos.z) or "unknown"))
    end
    return moved
end

function M.get_hook_status()
    return hooks_installed
end

function M.on_frame()
    if hooks_installed or hook_install_attempted then return end
    if not Shared.is_in_game() then return end
    install_hooks()
end

return M