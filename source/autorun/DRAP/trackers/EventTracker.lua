-- DRAP/trackers/EventTracker.lua
-- Tracks:
--   - app.solid.gamemastering.GameManager.mEventNo
--   - app.solid.SolidLogManager.SuccessSCQList
--   - event flags, for the handful of checks with no event of their own

local Shared = require("DRAP/Shared")

local M = Shared.create_module("EventTracker")
M:set_throttle(0.5)  -- CHECK_INTERVAL

------------------------------------------------------------
-- Singleton Managers
------------------------------------------------------------

local gm_mgr  = M:add_singleton("gm", "app.solid.gamemastering.GameManager")
local slm_mgr = M:add_singleton("slm", "app.solid.SolidLogManager")
local efm_mgr = M:add_singleton("efm", "app.solid.gamemastering.EventFlagsManager")

------------------------------------------------------------
-- Configuration
------------------------------------------------------------

local EVENT_ENUM_TYPE_NAME = "app.solid.gamemastering.EVENT_NO"
local EVENT_NONE_ID = 65535

------------------------------------------------------------
-- Internal State
------------------------------------------------------------

local EVENT_ID_TO_NAME = {}
local event_enum_built = false
local last_event_no = nil
local last_scq_list_count = nil
local SENT_DESCRIPTIONS = {}

------------------------------------------------------------
-- Tracked Events / SCQs
------------------------------------------------------------

local TRACKED_EVENT_IDS = {
    [2]   = 'Entrance Plaza Cutscene 1',
    [7]   = 'Stomp the queen',
    [10]  = 'Complete Backup for Brad',
    -- [12]  = 'Escort Brad to see Dr Barnaby',
    [81]  = 'Survive until 7pm on day 1',
    -- [15]  = 'Meet back at the Security Room at 6am day 2',
    [15]  = 'Complete Image in the Monitor', --Updated from 16
    [17]  = 'Complete Rescue the Professor',
    [21]  = 'Meet Steven',
    [22]  = 'Clean up... Register 6!',
    [26]  = 'Complete Girl Hunting',
    [30]  = 'Complete Promise to Isabela',
    [31]  = 'Save Isabela from the zombie',
    [33]  = 'Complete Transporting Isabela',
    -- These strings ARE the AP location names -- they must match the
    -- apworld exactly or the check silently never resolves.
    [37]  = 'Meet back at the Security Room at 11am day 3',
    [38]  = 'Beat Drivin Carlito',
    [41]  = 'Meet back at the Security Room at 5pm day 3',
    -- Not event 80 ("Escort Isabela to Carlito's Hideout and have a chat"): it
    -- starts in the North Plaza when the escort begins, about a minute before the
    -- chat. Flag 2322 comes with the chat in the Hideout and ScoopUnlocker sends
    -- the check on it.
    [43]  = "Complete Jessie's Discovery",
    [44]  = 'Meet Larry',
    [49]  = 'Head back to the Security Room at the end of day 3',
    [53]  = 'Get bit!',
    [126] = 'Honey Hunt',
    [136] = 'Get to the Humvee',
    [144] = 'Fight a tank and win',
    [134] = 'Ending S: Beat up Brock with your bare fists!',
    [115] = 'Meet Kent on day 1',
    [116] = 'Meet Kent on day 2',
    [117] = "Complete Kent's day 2 photoshoot",
    [113] = 'Meet Kent on day 3',
    [70]  = 'Defeat Kent on day 3',
    [63]  = 'Watch the convicts kill that poor guy',
    [66]  = 'Meet Cletus',
    [72]  = 'Defeat Cletus',
    [57]  = 'Meet Cliff',
    [71]  = 'Defeat Cliff',
    [67]  = 'Witness Sean in Paradise Plaza',
    [58]  = 'Meet Sean',
    [73]  = 'Defeat Sean',
    [59]  = 'Meet Adam',
    [74]  = 'Defeat Adam',
    [60]  = 'Meet Jo',
    [75]  = 'Defeat Jo',
    [61]  = 'Meet Paul',
    [76]  = 'Defeat Paul',
    [64]  = 'Meet the Hall Family',
    [79]  = 'Get grabbed by the raincoats',
}

local TRACKED_SCQ_IDS = {
    ["0x7A"] = "Help barricade the door!",
    ["0x7B"] = "Get to the stairs!",
    ["0x7C"] = "Meet Jessie in the Warehouse",
    ["0x03"] = "Complete Professor's Past",
    -- ["0x04"] = "Beat up Isabela",
    -- ["0x05"] = "Carry Isabela back to the Security Room",
    ["0x06"] = "Complete Santa Cabeza",
    ["0x07"] = "Complete Bomb Collector",
    ["0x08"] = "Complete The Butcher",
    ["0x09"] = "Complete Memories",
    ["0x7F"] = "Witness Special Forces 10pm day 3",
    ["0x7E"] = "Ending A: Solve all of the cases and be on the helipad at 12pm",
    ["0x20"] = "Complete Kent's day 1 photoshoot",
    ["0x4A"] = 'Defeat Roger and Jack (and Thomas if you want) and chat with Wayne',
    --["0xCA"] = "Mall Worker - Find the secret passageway",
}

-- Read as levels, not edges: the flag is in the save, so a check missed while
-- disconnected or mid-unlock is picked up again on the next session. Several
-- flags may name the same location; the first one seen sends it.
local TRACKED_EVENT_FLAGS = {
    -- The convicts die to gunfire with no cutscene, so there is no event
    -- number to watch. SET_PRISONER_1/2/3DAY mark that day's encounter as
    -- spent and read off while they are still alive, so any of the three
    -- coming on means they are down -- 2DAY and 3DAY only ever fire without
    -- ScoopSanity, where the clock still moves. EV_PRISONER_DIE is the
    -- generic death mark and covers the rest.
    [445]  = 'Defeat the convicts',
    [446]  = 'Defeat the convicts',
    [447]  = 'Defeat the convicts',
    [1299] = 'Defeat the convicts',

    -- Inside the tunnel, in the order they are opened: Isabela crawls through
    -- the first gate, opens the second, and the lever raises the last.
    -- Deliberately not 527 or 529 -- those pair with 528 and 530 but switch
    -- off again moments later, and these are read as levels, so a momentary
    -- flag would never be seen.
    [528]  = 'Open Gate 1 in the Clock Tower Tunnel',
    [530]  = 'Open Gate 2 in the Clock Tower Tunnel',
    [1349] = 'Raise the final gate',

    -- The three camera upgrades, picked up in camera shops. Contiguous
    -- flags, confirmed by trace: Flash in Paradise Plaza set 3461 and Focus
    -- in North Plaza set 3463, leaving Brightness (3462) in Wonderland.
    -- These names must match Locations.py exactly -- a rename on one side
    -- silently sends nothing.
    [3461] = 'Camera Part [Flash]',
    [3462] = 'Camera Part [Brightness]',
    [3463] = 'Camera Part [Focus]',

    -- Otis's first call in each area. The game's radio table names the flag
    -- each call sets once it has played (mSuccessFlag, rows 1-7); it is in the
    -- save and never cleared in play, so a call heard offline is picked up on
    -- connect. The Entrance Plaza, Food Court and Seon's calls (2280, 2281,
    -- 2284) are left out: they only play with 272 / 277 on, which DRAP does not
    -- hold. Not 764-767 / 688-690: those are the same calls' "in progress"
    -- markers and go off again when the area is left. Names must match
    -- Locations.py.
    [2279] = "Answer Otis's Call in Warehouse",
    [2282] = "Answer Otis's Call in North Plaza",
    [2283] = "Answer Otis's Call in Maintenance Tunnel",
    [2285] = "Answer Otis's Call in Wonderland Plaza",

    -- Psychopath deaths. Their defeat scenes are watched as event numbers
    -- above, but an event number is only ever seen as it happens: a kill made
    -- while the mod was not watching (not connected yet, a crash, a skipped
    -- scene shorter than the poll) was lost for good, and the scoop never
    -- completed. The die flags are written by the death itself and kept in the
    -- save, so reading them as levels sends the kill on the next session.
    -- Left out: Sean (1294), whose death flag ScoopUnlocker clears for the
    -- cult, and Kent (1292), whom KentChain owns.
    [1293] = 'Defeat Cliff',
    [1295] = 'Defeat Adam',
    [1296] = 'Defeat Jo',
    [1297] = 'Defeat Paul',
    [1302] = 'Defeat Cletus',

    -- The suppressant hand-in. This used to be watched as event id 131, which
    -- was never confirmed and is not this mission.
    [135]  = 'Scramble for a Suppressant',

    -- Moved off ScoopUnlocker's completion table, which only sees flags that
    -- go through evFlagOn. Whatever the drone event uses does not: setting
    -- 316 by hand fires the completion, walking the event never does.
    [316]  = 'Frank sees a sick-ass RC Drone',

    -- EV_CARLITO3_DIE, written by Drivin' Carlito's own death action. His
    -- death scene (event 38) also needs 296, which is off once The Last
    -- Resort is over, and DRAP/effects/CarlitoStay brings him back after it.
    [1284] = 'Beat Drivin Carlito',

    -- SET_FLOW680, the one marker the Generator sets whichever way it
    -- was obtained. Its pickup flags only fire when taken off the floor,
    -- never when the crashed-helicopter cutscene hands it over.
    [442]  = 'Give Isabela the Generator',

    -- SET_COOK_EQUIPMENT00-07. Isabela takes the ingredients one at a
    -- time, and CookInfos says which flag belongs to which.
    [454]  = 'Give Isabela the Blender',
    [455]  = 'Give Isabela the First Aid Kit',
    [456]  = 'Give Isabela the Coffee Filters',
    [457]  = 'Give Isabela the Magnifying Glass',
    [458]  = 'Give Isabela the Camp Stove',
    [459]  = 'Give Isabela the Developing Solution',
    [460]  = 'Give Isabela the Perfume Bottle',
    [461]  = 'Give Isabela the Cold Spray',
}

-- Expose for external use
M.EVENT_ID_TO_NAME = EVENT_ID_TO_NAME
M.TRACKED_EVENT_IDS = TRACKED_EVENT_IDS
M.TRACKED_SCQ_IDS = TRACKED_SCQ_IDS
M.TRACKED_EVENT_FLAGS = TRACKED_EVENT_FLAGS

------------------------------------------------------------
-- Public State
------------------------------------------------------------

M.CURRENT_EVENT_NAME = nil

------------------------------------------------------------
-- Public Callbacks
------------------------------------------------------------

M.on_tracked_location = nil
M.on_event_changed = nil

------------------------------------------------------------
-- Event Enum Helpers
------------------------------------------------------------

local function build_event_enum_map()
    if event_enum_built then return end

    local event_enum_td = sdk.find_type_definition(EVENT_ENUM_TYPE_NAME)
    if not event_enum_td then
        M.log("Could not find EVENT_NO enum type.")
        event_enum_built = true
        return
    end

    local fields = Shared.get_fields_array(event_enum_td)
    for _, field in ipairs(fields) do
        if field:is_static() then
            local ok, value = pcall(field.get_data, field, nil)
            if ok and type(value) == "number" then
                EVENT_ID_TO_NAME[value] = field:get_name()
            end
        end
    end

    event_enum_built = true
end

--- Converts an event number to its name
--- @param event_no number The event number
--- @return string The event name
function M.event_no_to_name(event_no)
    if not event_no then return "nil" end
    local name = EVENT_ID_TO_NAME[event_no]
    if name then return name end
    if event_no == EVENT_NONE_ID then return "EVENT_NONE" end
    return string.format("UNKNOWN_EVENT_%d", event_no)
end

------------------------------------------------------------
-- Location Firing
------------------------------------------------------------

--- Forget what has been reported, for a new game. The set only lives for the
--- session, so a run completed and then started over in the same session
--- swallowed every repeat: Kent's day 1 finished again but ScoopUnlocker never
--- heard, and day 2 never unlocked (RobaRising 2026-10-02). A new game starts
--- with these flags off, so nothing replays. Older saves keep the set.
function M.reset_sent(reason)
    local n = 0
    for k in pairs(SENT_DESCRIPTIONS) do SENT_DESCRIPTIONS[k] = nil; n = n + 1 end
    M.log(string.format("%s -- forgot %d reported location(s)", reason or "new game", n))
end

local function maybe_fire_location(desc, source, raw_id, extra)
    if not desc then return end
    -- A meet starts a scene whose own state reads as "no cutscene" for part of
    -- it; PlayerReady holds for a while from this moment. Every time, even a
    -- meet already reported (replayed after loading an earlier save).
    if desc:sub(1, 5) == "Meet " then M.last_meet_at = os.clock() end
    if SENT_DESCRIPTIONS[desc] then return end

    SENT_DESCRIPTIONS[desc] = true
    if M.on_tracked_location then
        pcall(M.on_tracked_location, desc, source, raw_id, extra)
    end
end

------------------------------------------------------------
-- SCQ Tracking
------------------------------------------------------------

local function handle_scq_updates()
    local slm = slm_mgr:get()
    if not slm then return end

    local success_list_field = slm_mgr:get_field("SuccessSCQList")
    if not success_list_field then return end

    local list = Shared.safe_get_field(slm, success_list_field)
    if not list then return end

    local count = Shared.get_collection_count(list)

    -- Initial read
    if last_scq_list_count == nil then
        last_scq_list_count = count
        M.log(string.format("Initial SuccessSCQList count = %d", count))

        for i = 0, count - 1 do
            local item = Shared.get_collection_item(list, i)
            local raw = item and tostring(item) or "(read error)"
            M.log(string.format("  [SCQ existing %d] %s", i, raw))
        end
        return
    end

    -- Reset detection
    if count < last_scq_list_count then
        M.log(string.format("SuccessSCQList count reset: %d -> %d", last_scq_list_count, count))
        last_scq_list_count = count
        return
    end

    -- New entries
    if count > last_scq_list_count then
        for i = last_scq_list_count, count - 1 do
            local item = Shared.get_collection_item(list, i)
            local raw = item and tostring(item) or "(read error)"
            local desc = TRACKED_SCQ_IDS[raw]
            if desc then
                maybe_fire_location(desc, "SCQ", raw, nil)
            end
        end
        last_scq_list_count = count
    end
end

------------------------------------------------------------
-- Event Flag Tracking
------------------------------------------------------------

--- Public so anything about to clear a tracked flag can send the check first.
function M.poll_event_flags()
    local efm = efm_mgr:get()
    if not efm then return end

    for id, desc in pairs(TRACKED_EVENT_FLAGS) do
        if not SENT_DESCRIPTIONS[desc] then
            local ok, on = pcall(function() return efm:call("evFlagCheck", id) end)
            if ok and on == true then
                maybe_fire_location(desc, "EventFlag", id, nil)
            end
        end
    end
end

------------------------------------------------------------
-- Per-frame Update
------------------------------------------------------------

-- Reset state when singleton changes
gm_mgr.on_instance_changed = function(old, new)
    last_event_no = nil
end

slm_mgr.on_instance_changed = function(old, new)
    last_scq_list_count = nil
end

function M.on_frame()
    if not M:should_run() then return end

    -- Build event enum map once
    if not event_enum_built then
        build_event_enum_map()
    end

    -- Track GameManager.mEventNo
    local gm = gm_mgr:get()
    if gm then
        local event_no_field = gm_mgr:get_field("mEventNo")
        if event_no_field then
            local ok_no, event_no = pcall(event_no_field.get_data, event_no_field, gm)
            if ok_no then
                if last_event_no == nil then
                    last_event_no = event_no
                    local name = M.event_no_to_name(event_no)
                    M.log(string.format("Initial mEventNo: %s (%d)", name, event_no))
                    M.CURRENT_EVENT_NAME = name
                elseif event_no ~= last_event_no then
                    local old_name = M.event_no_to_name(last_event_no)
                    local new_name = M.event_no_to_name(event_no)

                    M.CURRENT_EVENT_NAME = new_name

                    if M.on_event_changed then
                        pcall(M.on_event_changed, last_event_no, event_no, old_name, new_name)
                    end

                    local desc = TRACKED_EVENT_IDS[event_no]
                    if desc then
                        maybe_fire_location(desc, "EventNo", event_no, new_name)
                    end

                    last_event_no = event_no
                end
            end
        end
    end

    -- Track SCQ Success list
    handle_scq_updates()

    M.poll_event_flags()
end

return M