-- DRAP/Bridge.lua
-- Bridge between Archipelago client and Dead Rising mod

local Shared = require("DRAP/Shared")
local AP_REF = require("AP_REF/core")
local ItemEffects = require("DRAP/ItemEffects")
local Ledger = require("DRAP/LocationLedger")
local Activation = require("DRAP/Activation")
local GameLog = require("DRAP/GameLog")
local Aliases = require("DRAP/LocationAliases")

local M = Shared.create_module("Bridge")

------------------------------------------------------------
-- Module-level state. Declared up front: Lua module-level locals are only
-- visible to code that follows them, so late declaration would make earlier
-- functions fall through to (nil) globals and silently fail to record.
------------------------------------------------------------

-- Location checks live in DRAP/LocationLedger (one persisted document per
-- slot/seed). These cache the identifiers between set_completed_checks_filename()
-- and load_completed_checks(), and drive the sync-on-connect state machine.
local ledger_slot = nil
local ledger_seed = nil
local sync_needed = false
local last_sync_try = 0.0
-- Names the seed's data package does not know, whatever alias is tried. They
-- are logged once and skipped; a name that cannot resolve must not keep the
-- sync loop spinning. Cleared when a new data package arrives or a sync is
-- armed on connect.
local UNRESOLVABLE = {}
local MISS_SINCE = {}           -- name -> when the sync first failed to resolve it
local SENT_THIS_ARM = {}        -- names already sent since the sync was armed
local SYNC_GIVE_UP_S = 30.0     -- how long one name may stay unresolved
local last_ack_pull = 0.0
local pending_acks = {}   -- server-checked ids that arrived pre-init
-- The ledger against the server's unchecked list, once per load: nil = not
-- needed, otherwise the os.clock() it was armed at.
local reconcile_armed_at = nil
local last_reconcile_try = 0.0

local RECEIVED_ITEMS = {}
local RECEIVED_ITEMS_BY_NAME = {}
local last_item_index = -1
local RECEIVED_ITEMS_FILE = nil
local RECEIVED_ITEMS_SLOT = nil   -- raw slot name stored in the file
local RECEIVED_ITEMS_SEED = nil   -- raw seed stored in the file

-- Forward declaration: M.check references save_received_items, defined later.
local save_received_items

------------------------------------------------------------
-- Data Package
------------------------------------------------------------

local AP_ITEMS_BY_NAME = {}
local AP_LOCATIONS_BY_NAME = {}
local AP_LOCATIONS_BY_ID = {}
local data_package_ready = false
local pending_items = {}  -- Items received before data package was ready

AP_REF.on_data_package_changed = function(data_package)
    local ap_game = AP_REF.APClient and AP_REF.APClient:get_game() or AP_REF.APGameName
    local game_pkg = data_package.games[ap_game]

    if not game_pkg then
        M.log("No data package for game: " .. tostring(ap_game))
        return
    end

    AP_ITEMS_BY_NAME = game_pkg.item_name_to_id or {}
    AP_LOCATIONS_BY_NAME = game_pkg.location_name_to_id or {}
    AP_LOCATIONS_BY_ID = {}
    for name, id in pairs(AP_LOCATIONS_BY_NAME) do
        AP_LOCATIONS_BY_ID[tonumber(id) or id] = name
    end

    local item_count, loc_count = 0, 0
    for _ in pairs(AP_ITEMS_BY_NAME) do item_count = item_count + 1 end
    for _ in pairs(AP_LOCATIONS_BY_NAME) do loc_count = loc_count + 1 end

    M.log("Data package loaded: items=" .. tostring(item_count) .. " locations=" .. tostring(loc_count))

    data_package_ready = true
    -- New data to resolve against: give skipped and waiting names a fresh
    -- window, and re-arm the sync if any of them are still unsent.
    if next(UNRESOLVABLE) ~= nil or next(MISS_SINCE) ~= nil then sync_needed = true end
    UNRESOLVABLE = {}
    MISS_SINCE = {}
end

function M.get_item_id(name)
    local id = AP_ITEMS_BY_NAME[name]
    local old = id == nil and Aliases.old_item_name(name)
    if old then id = AP_ITEMS_BY_NAME[old] end
    return id
end
function M.get_location_id(name)
    local id = AP_LOCATIONS_BY_NAME[name]
    local old = id == nil and Aliases.old_name(name)
    if old then id = AP_LOCATIONS_BY_NAME[old] end
    return id
end

------------------------------------------------------------
-- Connection Helper
------------------------------------------------------------

-- The apclientpp module (with its State enum) is exported as AP_REF.AP.
-- The global AP is main.lua's module table and has no State field.
local function is_connected()
    if not AP_REF.APClient then return false end
    local st = AP_REF.APClient:get_state()
    local ap_mod = AP_REF.AP
    if not (ap_mod and ap_mod.State) then return true end  -- can't tell; assume up
    return st ~= ap_mod.State.DISCONNECTED
end

function M.is_connected()
    return is_connected()
end

------------------------------------------------------------
-- Goal Completion
------------------------------------------------------------

function M.send_goal_complete()
    if not AP_REF.APClient then
        M.log.error("Cannot send goal: APClient is nil")
        return false
    end

    -- CLIENT_GOAL status is 30 in Archipelago protocol
    local CLIENT_GOAL = 30

    -- Try StatusUpdate method (standard AP client method)
    if type(AP_REF.APClient.StatusUpdate) == "function" then
        local ok, err = pcall(AP_REF.APClient.StatusUpdate, AP_REF.APClient, CLIENT_GOAL)
        if ok then
            GameLog.goal_complete((_G.AP and _G.AP.GoalName) or "goal")
            return true
        else
            M.log.error("StatusUpdate failed: " .. tostring(err))
            -- Not re.msg: a modal message box stops the game until it is
            -- dismissed, and this runs in the middle of the ending.
            local ok_n, Notify = pcall(require, "DRAP/Notify")
            if ok_n and Notify and Notify.error then
                pcall(Notify.error, "Goal completion failed to send: " .. tostring(err)
                    .. ".  Please post your logs in the Discord.",
                    { duration = 10 })
            end
        end
    else
        M.log("StatusUpdate method not found on APClient")
    end

    return false
end

------------------------------------------------------------
-- DeathLink
------------------------------------------------------------

M.deathlink_enabled = false

function M.set_deathlink_enabled(v)
    M.deathlink_enabled = (v == true)
    M.log("DeathLink enabled: " .. tostring(M.deathlink_enabled))
end

-- The name this slot goes by in the room, for the "source" of every link
-- bounce. get_player_alias takes the slot NUMBER; given the slot name it
-- raises. The second value says whether the name is really this slot's
-- rather than the placeholder, which any client without a name shares.
local FALLBACK_ALIAS = "DRDR Player"

local function own_alias()
    local c = AP_REF.APClient
    if not c then return FALLBACK_ALIAS, false end
    if c.get_player_number and c.get_player_alias then
        local ok_n, n = pcall(c.get_player_number, c)
        n = ok_n and math.tointeger(n) or nil
        if n and n > 0 then
            local ok_a, a = pcall(c.get_player_alias, c, n)
            if ok_a and type(a) == "string" and a ~= "" and a ~= "Unknown" then
                return Shared.clean_string(a), true
            end
        end
    end
    if c.get_slot then
        local ok_s, s = pcall(c.get_slot, c)
        if ok_s and type(s) == "string" and s ~= "" then
            return Shared.clean_string(s), true
        end
    end
    return FALLBACK_ALIAS, false
end

------------------------------------------------------------
-- DamageLink (protocol tag "SharedDamage")
------------------------------------------------------------
-- Bounces come back to the sender as well as to everyone else, so each one
-- carries a uuid and a client ignores its own. Without that the room would
-- feed its own damage back to itself for ever.

-- The tag is SharedDamage with the group appended, so two slots only hear
-- each other when their groups match. Empty is the default group, and matches
-- every game that has no group option at all.
local DAMAGE_TAG_BASE = "SharedDamage"
local damage_group = ""

local function damage_tag()
    return DAMAGE_TAG_BASE .. damage_group
end

--- The tag this client actually listens on, for the status command.
function M.get_damage_tag()
    return damage_tag()
end

--- Set before the link is enabled: the tag is registered at connect time.
function M.set_damagelink_group(name)
    damage_group = tostring(name or "")
    M.log(damage_group == "" and "DamageLink group: (default)"
          or ("DamageLink group: " .. damage_group))
end

M.damagelink_enabled = false

-- Identifies this client's own bounces. Not a real UUID -- it only has to be
-- unlikely to collide with another player in the same room for one session.
local damage_uuid = nil

--- Called with the received damage in POINTS. Set by DamageLink.lua.
M.on_shared_damage = nil

function M.set_damagelink_enabled(v)
    M.damagelink_enabled = (v == true)
    M.log("DamageLink enabled: " .. tostring(M.damagelink_enabled))
end

local function get_damage_uuid()
    if damage_uuid then return damage_uuid end
    local slot = "?"
    if AP_REF.APClient and AP_REF.APClient.get_slot then
        local ok, v = pcall(AP_REF.APClient.get_slot, AP_REF.APClient)
        if ok and v then slot = tostring(v) end
    end
    damage_uuid = string.format("drdr-%s-%d-%d", slot, os.time(),
                                math.random(0, 999999))
    return damage_uuid
end

local function handle_shared_damage(data)
    if not M.damagelink_enabled then return end

    -- This client's own bounce, echoed back.
    if damage_uuid and tostring(data["uuid"] or "") == damage_uuid then return end

    local points = tonumber(data["damage_points"])
    if not points or points <= 0 then return end
    local source = data["source"] or "someone"

    M.log(string.format("DamageLink received: %s point(s) from %s",
        tostring(points), tostring(source)))

    if M.on_shared_damage then
        pcall(M.on_shared_damage, points, tostring(source))
    end
end

--- Broadcast damage taken, in POINTS.
function M.send_shared_damage(points)
    if not M.damagelink_enabled then return false end
    if not AP_REF.APClient then return false end
    if not is_connected() then return false end
    points = tonumber(points)
    if not points or points <= 0 then return false end

    local now = math.floor(os.time())
    if AP_REF.APClient.get_server_time then
        local ok, t = pcall(AP_REF.APClient.get_server_time, AP_REF.APClient)
        if ok and t then now = math.floor(tonumber(t) or os.time()) end
    end

    local my_alias = own_alias()

    local payload = {
        time = now,
        uuid = get_damage_uuid(),
        source = my_alias,
        damage_points = points,
    }

    if type(AP_REF.APClient.Bounce) ~= "function" then return false end
    local ok, err = pcall(AP_REF.APClient.Bounce, AP_REF.APClient, payload,
                          nil, nil, { damage_tag() })
    if ok then
        M.log(string.format("Sent DamageLink: %d point(s)", points))
        return true
    end
    M.log.error("DamageLink send failed: " .. tostring(err))
    return false
end

------------------------------------------------------------
-- KnockbackLink (protocol tag "KnockbackLink")
------------------------------------------------------------
-- Same shape as DamageLink: bounces echo back to the sender, so each carries
-- a uuid and a client ignores its own. The payload's "value" is a change in
-- velocity -- x, y, z floats, +x east, +y up, +z south.

local KNOCKBACK_TAG = "KnockbackLink"

M.knockbacklink_enabled = false

--- Called with the received {x, y, z} and the sender's name. Set by
--- KnockbackLink.lua.
M.on_knockback = nil

function M.set_knockbacklink_enabled(v)
    M.knockbacklink_enabled = (v == true)
    M.log("KnockbackLink enabled: " .. tostring(M.knockbacklink_enabled))
end

local function handle_knockback(data)
    if not M.knockbacklink_enabled then return end
    if damage_uuid and tostring(data["uuid"] or "") == damage_uuid then return end

    local value = data["value"]
    if type(value) ~= "table" then return end
    local source = data["source"] or "someone"
    M.log(string.format("KnockbackLink received from %s: (%s, %s, %s)",
        tostring(source), tostring(value.x), tostring(value.y), tostring(value.z)))
    if M.on_knockback then
        pcall(M.on_knockback, value, tostring(source))
    end
end

--- Broadcast a knockback, as a change in velocity.
function M.send_knockback(x, y, z)
    if not M.knockbacklink_enabled then return false end
    if not AP_REF.APClient then return false end
    if not is_connected() then return false end

    local now = math.floor(os.time())
    if AP_REF.APClient.get_server_time then
        local ok, t = pcall(AP_REF.APClient.get_server_time, AP_REF.APClient)
        if ok and t then now = math.floor(tonumber(t) or os.time()) end
    end

    local my_alias = own_alias()

    local payload = {
        time = now,
        uuid = get_damage_uuid(),
        source = my_alias,
        cause = my_alias .. " got knocked back!",
        value = { x = x, y = y, z = z },
    }

    if type(AP_REF.APClient.Bounce) ~= "function" then return false end
    local ok, err = pcall(AP_REF.APClient.Bounce, AP_REF.APClient, payload,
                          nil, nil, { KNOCKBACK_TAG })
    if ok then
        M.log(string.format("Sent KnockbackLink: (%.2f, %.2f, %.2f)", x, y, z))
        return true
    end
    M.log.error("KnockbackLink send failed: " .. tostring(err))
    return false
end

------------------------------------------------------------
-- TrapLink (protocol tag "TrapLink")
------------------------------------------------------------
-- {time, source, trap_name}. The protocol's own echo filter is source == our
-- player name; the uuid is an extra field only this client reads, so a second
-- DRAP client on the same name is filtered too.

local TRAP_LINK_TAG = "TrapLink"

M.traplink_enabled = false

--- Called with the trap name and sender. Set by TrapLink.lua.
M.on_trap_link = nil

function M.set_traplink_enabled(v)
    M.traplink_enabled = (v == true)
    M.log("TrapLink enabled: " .. tostring(M.traplink_enabled))
end

function M.get_trap_link_tag() return TRAP_LINK_TAG end

local function handle_trap_link(data)
    if not M.traplink_enabled then return end
    if damage_uuid and tostring(data["uuid"] or "") == damage_uuid then return end
    -- A bounce under this slot's name is its own echo too, but only when the
    -- name is really this slot's: the placeholder is shared by every client
    -- that has none.
    local source = data["source"]
    local me, known = own_alias()
    if known and source ~= nil and tostring(source) == me then return end

    local name = data["trap_name"]
    if type(name) ~= "string" then return end
    M.log(string.format("TrapLink received: %s from %s", name, tostring(source)))
    if M.on_trap_link then
        pcall(M.on_trap_link, name, tostring(source or "someone"))
    end
end

--- Broadcast one of our traps by its standard name.
function M.send_trap_link(trap_name)
    if not M.traplink_enabled then return false end
    if not AP_REF.APClient then return false end
    if not is_connected() then return false end
    if type(trap_name) ~= "string" or trap_name == "" then return false end

    local now = math.floor(os.time())
    if AP_REF.APClient.get_server_time then
        local ok, t = pcall(AP_REF.APClient.get_server_time, AP_REF.APClient)
        if ok and t then now = math.floor(tonumber(t) or os.time()) end
    end

    local payload = {
        time = now,
        source = own_alias(),
        trap_name = trap_name,
        uuid = get_damage_uuid(),
    }

    if type(AP_REF.APClient.Bounce) ~= "function" then return false end
    local ok, err = pcall(AP_REF.APClient.Bounce, AP_REF.APClient, payload,
                          nil, nil, { TRAP_LINK_TAG })
    if ok then
        M.log("Sent TrapLink: " .. trap_name)
        return true
    end
    M.log.error("TrapLink send failed: " .. tostring(err))
    return false
end

local function has_tag(tags, needle)
    if not tags or type(tags) ~= "table" then return false end
    for _, v in pairs(tags) do
        if v == needle then return true end
    end
    return false
end

local function handle_bounced(json_rows)
    if not json_rows or type(json_rows) ~= "table" then return end

    -- Two links share this handler, so neither may return early on the
    -- other's behalf. DamageLink first; a SharedDamage bounce is never also a
    -- DeathLink one.
    if has_tag(json_rows["tags"], damage_tag()) then
        handle_shared_damage(json_rows["data"] or {})
        return
    end

    if has_tag(json_rows["tags"], KNOCKBACK_TAG) then
        handle_knockback(json_rows["data"] or {})
        return
    end

    if has_tag(json_rows["tags"], TRAP_LINK_TAG) then
        handle_trap_link(json_rows["data"] or {})
        return
    end

    if not M.deathlink_enabled then return end
    if not has_tag(json_rows["tags"], "DeathLink") then return end

    local data = json_rows["data"] or {}

    -- This client's own death, echoed back by the server. A DeathLink from
    -- another client has no uuid of ours and still goes through.
    if damage_uuid and tostring(data["uuid"] or "") == damage_uuid then
        M.log("DeathLink echo ignored")
        return
    end

    local source = data["source"] or data["player"] or "Unknown"
    local cause = data["cause"] or ("DeathLink from " .. tostring(source))

    GameLog.deathlink("received", source, cause)

    if _G.AP and _G.AP.DeathLink and _G.AP.DeathLink.receive then
        pcall(_G.AP.DeathLink.receive, "DeathLink: " .. tostring(cause))
    else
        M.log("DeathLink received, but AP.DeathLink.receive unavailable")
    end
end

function M.send_deathlink(data)
    if not M.deathlink_enabled then return false end
    if not AP_REF.APClient then return false end
    if not is_connected() then return false end

    local time_of_death = math.floor(os.time())
    if AP_REF.APClient.get_server_time then
        local ok, t = pcall(AP_REF.APClient.get_server_time, AP_REF.APClient)
        if ok and t then time_of_death = math.floor(tonumber(t) or os.time()) end
    end

    local my_alias = Shared.clean_string((data and data.source) or own_alias())

    local deathLinkData = {
        time = (data and data.time) or time_of_death,
        cause = (data and data.cause) or (my_alias .. " died."),
        source = my_alias,
        uuid = get_damage_uuid(),
    }

    if type(AP_REF.APClient.Bounce) == "function" then
        local ok, err = pcall(AP_REF.APClient.Bounce, AP_REF.APClient, deathLinkData, nil, nil, { "DeathLink" })
        if ok then
            GameLog.deathlink("sent", nil, deathLinkData.cause)
            return true
        end
        M.log.error("DeathLink send failed: " .. tostring(err))
    end

    return false
end

------------------------------------------------------------
-- Bounced Handler
------------------------------------------------------------

local user_on_bounced = nil

function M.set_on_bounced(fn)
    user_on_bounced = fn
end

AP_REF.on_bounced = function(json_rows)
    pcall(handle_bounced, json_rows)
    if user_on_bounced then pcall(user_on_bounced, json_rows) end
end

------------------------------------------------------------
-- Client Binding
------------------------------------------------------------
-- There is deliberately none. APConnect() in AP_REF/core.lua registers every
-- handler on the client it just built, and each of those wrappers forwards to
-- the AP_REF.on_<event> field that this module assigns below -- so our handlers
-- are already live without touching the client.
--
-- Re-registering them here (the old M.bind_client) replaced core's wrappers
-- with bare pass-throughs, and core's wrappers are where the protocol lives:
-- room_info sends ConnectSlot, slot_connected sends ConnectUpdate. Losing
-- ConnectSlot meant the first Connect never authenticated and simply hung; the
-- second press built a fresh client whose wrappers survived, which is why
-- "press Connect twice" was the workaround.

------------------------------------------------------------
-- Location Checks
------------------------------------------------------------

-- The client answers a name the seed doesn't have with a negative sentinel
-- (INT64_MIN), not nil, so only a positive id counts as found.
local function client_location_id(name)
    local ok, id = pcall(AP_REF.APClient.get_location_id, AP_REF.APClient, name, nil)
    if not ok or id == nil then return nil end
    local n = tonumber(id)
    if not n or n <= 0 then return nil end
    return id
end

local function resolve_location_id(name)
    if not AP_REF.APClient or not AP_REF.APClient.get_location_id then return nil end
    local id = client_location_id(name)
    if id ~= nil then return id end
    -- A seed made before a rename knows the check by its old name.
    local old = Aliases.old_name(name)
    if old then return client_location_id(old) end
    return nil
end

local _warned_no_checks_file = false

-- Pre-connect journal: checks detected before the first slot-connect are held
-- IN MEMORY and merged into the slot that connects later in the SAME session.
-- Deliberately not persisted -- the old on-disk journal had no slot/seed
-- identity, so disconnected-play checks got attributed to whatever seed
-- connected next. Losing pre-connect detections on a crash is the lesser evil;
-- the trackers re-derive nearly everything from save state next session.
local PENDING_CHECKS = {}

-- One-time purge of the legacy on-disk journal so existing installs can't
-- replay stale entries through an older mod version's merge path.
do
    local stale = "./AP_DRDR_Items/AP_DRDR_checks_pending.json"
    local probe = io.open(stale, "r")
    if probe then
        probe:close()
        local ok = os.remove(stale)
        M.log("Removed legacy pre-connect journal ("
            .. (ok and "ok" or "failed") .. "): " .. stale)
    end
end

function M.check(loc_name)
    -- Dormant: this belongs to a save the slot has never seen, and
    -- journaling it would flush the lot on the next connect. Gated here
    -- rather than at each caller so no future tracker can miss it.
    if not Activation.is_active() then
        M.log("dropped '" .. tostring(loc_name) .. "' -- no slot connected")
        return false
    end

    M.log.debug("Sending location check: " .. tostring(loc_name))

    -- Record every check for resend-on-reconnect, even if the send fails
    if loc_name and Ledger.is_init() then
        Ledger.record(loc_name, "check")
    elseif loc_name then
        -- Not slot-connected yet: journal the check (in memory, this
        -- session only) so a later connect in this session merges it.
        PENDING_CHECKS[loc_name] = true
        if not _warned_no_checks_file then
            _warned_no_checks_file = true
            M.log("Note: not slot-connected yet; checks are journaled in-session "
                .. "and will merge+send on connect.")
        end
    end

    if not AP_REF.APClient then
        M.log("APClient is nil")
        sync_needed = true   -- the sync loop retries once connected
        return false
    end

    if not is_connected() then
        M.log.warn("Disconnected; cannot send (sync will retry)")
        sync_needed = true
        return false
    end

    local loc_id = resolve_location_id(loc_name)
    if not loc_id then
        -- Said once per name. The sync loop retries while the data package
        -- may still be loading and then gives up on the name.
        if not UNRESOLVABLE[loc_name] then
            M.log.warn("Could not resolve location: " .. tostring(loc_name) .. " (sync will retry)")
            sync_needed = true
        end
        return false
    end

    loc_id = tonumber(loc_id) or loc_id
    local ok, ret = pcall(AP_REF.APClient.LocationChecks, AP_REF.APClient, { loc_id })
    M.log.debug("LocationChecks ok=" .. tostring(ok))
    if ok then GameLog.checked(loc_name) else sync_needed = true end
    return ok
end

------------------------------------------------------------
-- Filename Sanitizer
------------------------------------------------------------

local function safe_filename(s)
    s = tostring(s or "unknown")
    s = s:gsub("[^%w%-%._]", "_")
    return s
end

------------------------------------------------------------
-- Location Ledger integration
--
-- The ledger (DRAP/LocationLedger) is the single store for every location this
-- slot/seed has detected. Bridge owns id resolution and traffic:
--   * server acks arrive via AP_REF.on_location_checked (full set at connect +
--     deltas), marking entries acked and reverse-importing checks we lost;
--   * a sync state machine batch-resends every unacked name once ids resolve,
--     retrying every ~2s (replaces a one-shot resend that dropped names when
--     the data package raced the connect).
-- The legacy per-name file is imported once and kept for rollback; not written.
------------------------------------------------------------

-- Sync diagnostics persist to a file (console prints don't reach the
-- framework log).
local function sync_diag(msg)
    M.log(msg)
    local f = io.open("drap_sync_diag.log", "a")
    if f then
        f:write(string.format("[%s] %s\n", os.date("%m-%d %H:%M:%S"), msg))
        f:close()
    end
end

-- Coerce a location id from the binding (number, int64 userdata, or
-- string) into the numeric key space used by AP_LOCATIONS_BY_ID.
local function coerce_id(id)
    local n = tonumber(id)
    if n then return n end
    local ok, v = pcall(sdk.to_int64, id)
    if ok and v then
        n = tonumber(v)
        if n then return n end
    end
    return tonumber(tostring(id))
end

-- Resolve a location id to its name. The mirror table only fills when
-- data_package_changed fires (which it skips when apclientpp's cache is
-- current), so fall through to the client's own resolver.
local function location_name_from_id(key)
    local name = AP_LOCATIONS_BY_ID[key]
    if name then return Aliases.new_name(name) or name end
    if not AP_REF.APClient then return nil end
    local ok, raw = pcall(function()
        return AP_REF.APClient:get_location_name(key, nil)
    end)
    if not ok or raw == nil then return nil end
    name = Shared.clean_string(raw)
    if name == "" or name == "Unknown" then return nil end
    return Aliases.new_name(name) or name
end

-- Is the open ledger the one for the room this client is connected to?
-- A connect to another server reports that server's checked locations
-- before the slot-connect restore opens its ledger; written into the last
-- seed's file they read as checks done there. True when the room's seed
-- cannot be read, so a binding without it behaves as before.
local function ledger_matches_room()
    if not Ledger.is_init() then return false end
    local client = AP_REF.APClient
    if not client then return true end
    local ok, seed = pcall(function() return client:get_seed() end)
    if not ok or seed == nil then return true end
    seed = tostring(seed)
    if Shared.raw_name(seed) == "" then return true end
    return Ledger.seed_matches(Shared.raw_name(seed))
end

-- Apply a batch of server-checked location ids to the ledger.
local function apply_ack_ids(ids)
    if not ledger_matches_room() then
        for _, id in ipairs(ids) do pending_acks[#pending_acks + 1] = id end
        return
    end
    local changed, imported = 0, 0
    for _, id in ipairs(ids) do
        local key = coerce_id(id)
        local name = key and location_name_from_id(key)
        if name then
            local was_known = Ledger.is_checked(name)
            if Ledger.mark_acked(name) then
                changed = changed + 1
                if not was_known then imported = imported + 1 end
            end
        end
    end
    if changed > 0 then
        Ledger.flush()
        sync_diag(string.format(
            "server sync: %d location(s) confirmed%s", changed,
            imported > 0 and (", " .. imported .. " imported from server") or ""))
    end
end

-- Server acks can arrive before the ledger init, or while the ledger open is
-- another seed's; buffer them and drain from on_frame once the right one is
-- open. (Name resolution goes through the client itself, so the mirror table
-- is not a precondition.)
local function drain_pending_acks()
    if #pending_acks == 0 then return end
    if not ledger_matches_room() then return end
    local ids = pending_acks
    pending_acks = {}
    apply_ack_ids(ids)
end

AP_REF.on_location_checked = function(locations)
    if type(locations) ~= "table" then return end
    if not ledger_matches_room() then
        for _, id in ipairs(locations) do
            table.insert(pending_acks, id)
        end
        return
    end
    apply_ack_ids(locations)
end

function M.set_completed_checks_filename(slot_name, seed)
    ledger_slot = slot_name
    ledger_seed = seed
end

-- Initializes the ledger for the current slot/seed: loads (or creates) the
-- ledger file, importing the legacy checks file once, then merges the
-- pre-connect journal.
function M.load_completed_checks()
    if not ledger_slot then
        M.log("load_completed_checks: slot/seed not set yet")
        return
    end

    -- Legacy import source (only consumed when no ledger file exists yet).
    local legacy = nil
    -- (Same lossy name as ever: the checks file predates the ledger, and
    -- Ledger.init drops it when that name already holds another slot's run
    -- or another slot already imported it.)
    local legacy_file = "./AP_DRDR_Items/AP_DRDR_checks_"
        .. safe_filename(ledger_slot) .. "_" .. safe_filename(ledger_seed) .. ".json"
    -- (run+1 and run_1 share that name; Ledger.init binds the import to one.)
    local probe = io.open(legacy_file, "r")
    if probe then
        local has_content = probe:read(1) ~= nil
        probe:close()
        if has_content then
            local data = Shared.load_json(legacy_file)
            if data and type(data.checks) == "table" then
                legacy = data.checks
            end
        end
    end

    Ledger.init(ledger_slot, ledger_seed, legacy, legacy_file)
    reconcile_armed_at = os.clock()

    -- Merge the pre-connect journal: checks detected before this connect
    -- belong to this slot now; the sync loop sends them.
    local merged = 0
    for name, _ in pairs(PENDING_CHECKS) do
        if Ledger.record(name, "pre-connect") then
            merged = merged + 1
        end
    end
    PENDING_CHECKS = {}
    if merged > 0 then
        M.log(string.format("merged %d pre-connect check(s) into the ledger", merged))
    end

    drain_pending_acks()
end

-- Has this location already been recorded as checked? AP_LocationTriggers uses
-- it to bootstrap per-counted-entry counters on startup (e.g. resume a
-- treadmill counter at 4 so the 5th walk sends count 5).
function M.is_completed(loc_name)
    return Ledger.is_checked(loc_name)
end

--- Send a list of names as ONE LocationChecks, with no ledger entry.
---
--- For KillSanity, where a location per zombie would mean a ledger write
--- per kill and a packet per kill. The kill count is the record instead
--- (KillTracker), the server dedupes a resend, and the caller keeps the
--- batch to retry when this returns false.
--- @return boolean sent, number how many
function M.check_batch(names)
    if not Activation.is_active() then return false, 0 end
    if not AP_REF.APClient or not is_connected() then return false, 0 end
    local ids, unresolved = {}, 0
    for _, name in ipairs(names or {}) do
        local id = resolve_location_id(name)
        if id then
            table.insert(ids, tonumber(id) or id)
        else
            unresolved = unresolved + 1
        end
    end
    if #ids == 0 then return false, 0 end
    local ok = pcall(AP_REF.APClient.LocationChecks, AP_REF.APClient, ids)
    M.log(string.format("Sent %d kill check(s) in one batch%s%s", #ids,
        unresolved > 0 and string.format(" (%d unresolved)", unresolved) or "",
        ok and "" or " -- FAILED"))
    return ok == true, #ids
end

-- Arms the sync machine: on the next on_frame ticks, every unacked ledger
-- name is resolved and sent as ONE batched LocationChecks (the server
-- dedups). Names that can't resolve yet (data package still loading) keep
-- the machine armed and it retries every ~2s.
function M.arm_sync()
    UNRESOLVABLE = {}
    MISS_SINCE = {}
    SENT_THIS_ARM = {}
    sync_needed = true
end

-- Compat alias: main.lua's slot-connect handler calls this.
function M.resend_all_checks()
    M.arm_sync()
end

-- Diagnostic ack pull via DataStorage: the server keeps a read-only key
-- "_read_location_checks_{team}_{slot}" with the slot's checked ids. Normal
-- ack flow is the location_checked push; this pull is for manual diagnostics.
local pull_diagnosed = false
local ack_storage_key = nil

local function ack_key()
    if ack_storage_key then return ack_storage_key end
    local ok, key = pcall(function()
        local team = AP_REF.APClient:get_team_number()
        local slot = AP_REF.APClient:get_player_number()
        return string.format("_read_location_checks_%d_%d",
            tonumber(team) or 0, tonumber(slot) or 0)
    end)
    if ok and key then
        ack_storage_key = key
    end
    return ack_storage_key
end

local function pull_server_acks()
    if not is_connected() then return end
    if not Ledger.is_init() then return end

    local key = ack_key()
    if not key then return end

    local ok, err = pcall(function()
        AP_REF.APClient:Get({ key })
    end)
    if not pull_diagnosed then
        pull_diagnosed = true
        if ok then
            sync_diag("ack pull: DataStorage Get sent for " .. key)
        else
            sync_diag("ack pull: DataStorage Get FAILED (" .. tostring(err)
                .. ") -- acks disabled, resend-on-connect still covers sync")
        end
    end
end

-- Retrieved responses arrive as three tables; which one carries the
-- { [key] = value } map is undocumented, so probe all three. The first
-- invocation logs a preview of each argument.
local retrieved_diagnosed = false

local function table_preview(t)
    if type(t) ~= "table" then return type(t) end
    local ks, n = {}, 0
    for k, v in pairs(t) do
        n = n + 1
        if n <= 4 then
            table.insert(ks, tostring(k) .. "=" .. type(v))
        end
    end
    return string.format("table[%d]{%s}", n, table.concat(ks, ", "))
end

AP_REF.on_retrieved = function(a1, a2, a3)
    if not retrieved_diagnosed then
        retrieved_diagnosed = true
        sync_diag(string.format("retrieved fired: a1=%s a2=%s a3=%s",
            table_preview(a1), table_preview(a2), table_preview(a3)))
    end

    -- The binding allows one retrieved handler, so anything else that reads
    -- DataStorage is forwarded from here. KillTracker picks out its own keys
    -- and ignores the rest.
    if _G.AP and _G.AP.KillTracker and _G.AP.KillTracker.on_retrieved then
        pcall(_G.AP.KillTracker.on_retrieved, a1, a2, a3)
    end

    local key = ack_storage_key
    if not key then return end
    for _, cand in ipairs({ a1, a2, a3 }) do
        if type(cand) == "table" then
            local value = cand[key]
            if type(value) == "table" and #value > 0 then
                sync_diag(string.format(
                    "ack retrieved: %d checked id(s) from datastorage", #value))
                if not Ledger.is_init() then
                    for _, id in ipairs(value) do
                        table.insert(pending_acks, id)
                    end
                else
                    apply_ack_ids(value)
                end
                return
            end
        end
    end
end

-- SetReply is the only confirmation a DataStorage write landed. Nothing in
-- Bridge writes, so this exists purely to hand replies to the modules that do.
AP_REF.on_set_reply = function(message)
    if _G.AP and _G.AP.KillTracker and _G.AP.KillTracker.on_set_reply then
        pcall(_G.AP.KillTracker.on_set_reply, message)
    end
end

-- Console: probe the binding's Get signature variants, logging each pcall
-- outcome. Run while connected; then watch for "retrieved handler FIRED".
_G.drap_bridge_get_test = function()
    if not AP_REF.APClient or not is_connected() then
        print("[Bridge] connect first")
        return
    end
    local key = ack_key()
    if not key then
        print("[Bridge] could not derive datastorage key")
        return
    end
    retrieved_diagnosed = false   -- re-log the arg preview for each response
    for label, call in pairs({
        ["Get({key})"]        = function() AP_REF.APClient:Get({ key }) end,
        ["Get({key}, {})"]    = function() AP_REF.APClient:Get({ key }, {}) end,
    }) do
        local ok, err = pcall(call)
        local msg = string.format("get test %s -> ok=%s%s", label, tostring(ok),
            ok and "" or (" err=" .. tostring(err)))
        print("[Bridge] " .. msg)
        sync_diag(msg)
    end
    print("[Bridge] now wait ~10s and check drap_sync_diag.log for 'retrieved handler FIRED'")
end

local function try_sync()
    if not is_connected() or not ledger_matches_room() then return end

    local unacked = Ledger.unacked_names()
    if #unacked == 0 then
        sync_needed = false
        return
    end

    -- Each name has its own retry window, so a late one is not skipped
    -- because the rest resolved. Names already sent since the sync was armed
    -- are left alone while a late name waits.
    local ids, id_names, waiting, skipped = {}, {}, 0, 0
    local now = os.clock()
    for _, name in ipairs(unacked) do
        if UNRESOLVABLE[name] then
            skipped = skipped + 1
        elseif not SENT_THIS_ARM[name] then
            local id = resolve_location_id(name)
            if id then
                table.insert(ids, tonumber(id) or id)
                table.insert(id_names, name)
            else
                local first = MISS_SINCE[name] or now
                MISS_SINCE[name] = first
                if now - first >= SYNC_GIVE_UP_S then
                    UNRESOLVABLE[name] = true
                    skipped = skipped + 1
                    sync_diag("sync: '" .. tostring(name) .. "' is not in this seed's data package; skipping it")
                else
                    waiting = waiting + 1
                end
            end
        end
    end

    local failed = false
    if #ids > 0 then
        local ok = pcall(AP_REF.APClient.LocationChecks, AP_REF.APClient, ids)
        if ok then
            for _, name in ipairs(id_names) do SENT_THIS_ARM[name] = true end
            sync_diag(string.format("sync: sent %d location check(s) in one batch%s",
                #ids, (waiting + skipped) > 0
                    and string.format(" (%d name(s) not resolved yet or not in this seed's data package)", waiting + skipped)
                    or ""))
            -- Server answers with a RoomUpdate; the location_checked push acks it.
        else
            failed = true
        end
    end
    -- Stay armed only for names still inside their window, or a failed send.
    sync_needed = waiting > 0 or failed
end

-- The server's unchecked location ids, from the binding's missing_locations
-- (a property; called if a build exposes it as a method). nil when unreadable.
local function server_missing_ids()
    local client = AP_REF.APClient
    if not client then return nil end
    local function read(field)
        local ok, v = pcall(function() return client[field] end)
        if ok and type(v) == "function" then ok, v = pcall(v, client) end
        if ok and type(v) == "table" then return v end
        return nil
    end
    return read("missing_locations")
end

-- A ledger can hold locations this multiworld's server has never checked:
-- one left behind by an earlier game with the same seed name and slot
-- (Archipelago's seed name is the generator seed, so a regenerate on the
-- same seed reuses it), or a server restored from an older save. Those
-- entries made checks read as done and swallowed the real ones. Compare
-- against the server's unchecked list once per load, after the names resolve.
local RECONCILE_GIVE_UP_S = 30.0

local function try_reconcile()
    if not reconcile_armed_at then return end
    if not is_connected() or not ledger_matches_room() then return end
    -- The list arrives with the slot connect, before the ledger loads. A slot
    -- with every location checked can read nil rather than an empty list;
    -- nothing unchecked means nothing to repair, so nil settles it either way.
    local ids = server_missing_ids()
    if not ids then
        reconcile_armed_at = nil
        sync_diag("ledger reconcile: the server lists no unchecked locations -- nothing to compare")
        return
    end
    local missing, unresolved = {}, 0
    for _, id in ipairs(ids) do
        local key = coerce_id(id)
        local name = key and location_name_from_id(key)
        if name then missing[name] = true else unresolved = unresolved + 1 end
    end
    -- Names come from the data package; give it time before settling for part.
    if unresolved > 0 and os.clock() - reconcile_armed_at < RECONCILE_GIVE_UP_S then return end
    reconcile_armed_at = nil
    local dropped, unacked = Ledger.reconcile_missing(missing)
    if unacked > 0 then sync_needed = true end
    sync_diag(string.format(
        "ledger reconcile: %d unchecked on the server; dropped %d entr%s only the server had reported, re-sending %d of this client's%s",
        #ids, dropped, dropped == 1 and "y" or "ies", unacked,
        unresolved > 0 and string.format(" (%d id(s) unresolved)", unresolved) or ""))
end

--- Has the ledger been compared with the server since it loaded? True when
--- nothing is waiting, so offline play is never held up.
function M.ledger_reconciled()
    return reconcile_armed_at == nil
end

--- Who recorded this location: "server" (only the server reported it),
--- "check" / "pre-connect" / "legacy" (this client detected it), "pending"
--- (this session, not in a ledger yet), or nil.
function M.check_source(loc_name)
    if not loc_name then return nil end
    local s = Ledger.source_of(loc_name)
    if s then return s end
    if PENDING_CHECKS[loc_name] then return "pending" end
    return nil
end

-- Sync tick. Runs on its own re.on_frame below: the main loop only calls
-- module on_frame while in-game, but connects happen at the title screen.
local function sync_tick()
    drain_pending_acks()
    if reconcile_armed_at and os.clock() - last_reconcile_try > 1.0 then
        last_reconcile_try = os.clock()
        local ok, err = pcall(try_reconcile)
        if not ok then
            reconcile_armed_at = nil
            sync_diag("ledger reconcile failed: " .. tostring(err))
        end
    end
    if sync_needed and os.clock() - last_sync_try > 2.0 then
        last_sync_try = os.clock()
        pcall(try_sync)
    end
    -- No periodic datastorage pull: the location_checked push (fired by every
    -- RoomUpdate, including the connect-time resend) reconciles without polling.
end

-- Console: dump the APClient binding's methods (sol2 metatable walk). Used to
-- check whether this lua-apclientpp build exposes checked-location state under
-- any name; if nothing shows, acks are unavailable and resend-on-connect is
-- the accepted sync mechanism.
_G.drap_bridge_client_methods = function()
    if not AP_REF.APClient then
        print("[Bridge] no APClient (connect first)")
        return
    end
    local mt = getmetatable(AP_REF.APClient)
    if not mt then
        print("[Bridge] client has no metatable (unexpected)")
        return
    end
    local names = {}
    local function collect(t)
        if type(t) ~= "table" then return end
        for k, v in pairs(t) do
            if type(k) == "string" then
                table.insert(names, k .. " (" .. type(v) .. ")")
            end
        end
    end
    collect(mt)
    local ok_idx = pcall(function() collect(mt.__index) end)
    table.sort(names)
    print(string.format("[Bridge] client metatable entries (%d):", #names))
    for _, n in ipairs(names) do
        print("  " .. n)
    end
    if #names == 0 then
        print("  (none visible -- sol2 may hide members behind a function __index)")
    end
end

-- Console: force an immediate ack pull, reporting every precondition so a
-- no-op is never silent.
_G.drap_bridge_pull_acks = function()
    if not AP_REF.APClient then
        print("[Bridge] pull blocked: no APClient (connect first)")
        return
    end
    if not is_connected() then
        print("[Bridge] pull blocked: not connected")
        return
    end
    if not Ledger.is_init() then
        print("[Bridge] pull blocked: ledger not initialized (slot-connect incomplete)")
        return
    end
    pull_diagnosed = false   -- re-log the diagnostic verdict
    pull_server_acks()
    local s = Ledger.stats()
    print(string.format("[Bridge] ledger: %d known, %d acked", s.total, s.acked))
end

-- Ungated by gameplay on purpose: connects happen at the title screen, where
-- main's module loop never runs.
re.on_frame(function()
    pcall(sync_tick)
end)

function M.reset_completed_checks()
    Ledger.reset()
    M.log("Completed checks reset")
end

-- Returns true if the given location name has been checked in this slot/seed.
-- Used by effect modules that need to reconstruct per-location state after a
-- reload.
function M.has_completed_check(loc_name)
    return Ledger.is_checked(loc_name)
end

--- Did the PLAYER do this, as opposed to the server knowing about it?
---
--- For goal progress this is the question, not has_completed_check: that one
--- is true for locations another world collected on the player's behalf.
--- Includes this session's pending checks so it still works offline, where
--- the ledger does not exist.
function M.has_local_check(loc_name)
    if not loc_name then return false end
    if Ledger.is_checked_locally(loc_name) then return true end
    return PENDING_CHECKS[loc_name] == true
end

--- Is a slot connected whose ledger has not finished loading?
---
--- True between set_completed_checks_filename and load_completed_checks. A
--- caller deciding "was this already done?" must not answer from an empty
--- ledger in that window.
function M.ledger_pending()
    return ledger_slot ~= nil and not Ledger.is_init()
end

--- Was this goal location already sent by this player (ledger or this
--- session's pending journal)? Local only: a server "collect" from another
--- world's finish must not suppress an ending the player has not had.
function M.is_goal_sent(loc_name)
    return M.has_local_check(loc_name)
end

--- Has this check been recorded AT ALL this session, ledger or not?
---
--- has_completed_check reads only the ledger, which does not exist until a
--- slot connects -- so offline (debug mode, no server) a check that was very
--- much made reads as missing. Callers deciding whether the player has DONE
--- something want this one; callers deciding what to re-send on reconnect want
--- the ledger.
function M.is_check_recorded(loc_name)
    if not loc_name then return false end
    if Ledger.is_checked(loc_name) then return true end
    return PENDING_CHECKS[loc_name] == true
end

-- Returns a fresh array of all completed-check location names. Used for
-- diagnostics ("what's actually in here?") rather than per-name queries.
function M.get_completed_checks()
    return Ledger.all_names()
end

-- Diagnostic: returns the file paths and counts so we can verify slot-connect
-- ran set_*_filename properly. Called from drap_bridge_diag console command.
function M.get_diag_state()
    local ls = Ledger.stats()
    return {
        ledger_file            = ls.file,
        completed_checks_count = ls.total,
        acked_count            = ls.acked,
        sync_armed             = sync_needed,
        received_items_file    = RECEIVED_ITEMS_FILE,
        received_items_count   = #RECEIVED_ITEMS,
        last_item_index        = last_item_index,
    }
end

-- Force-set the filenames using a provided slot/seed. Recovery path when
-- slot-connect fired but somehow didn't reach the set_*_filename calls
-- (e.g. an unhandled exception earlier in the slot-connect handler).
function M.force_init_files(slot, seed)
    slot = Shared.raw_name(slot or (AP_REF and AP_REF.APSlot) or "unknown")
    seed = seed or "unknown"
    M.set_received_items_filename(slot, seed)
    M.set_completed_checks_filename(slot, seed)
    M.load_completed_checks()
    local ls = Ledger.stats()
    M.log(string.format("force_init_files: slot=%s seed=%s -> LEDGER=%s RI_FILE=%s",
        slot, seed,
        tostring(ls.file), tostring(RECEIVED_ITEMS_FILE)))
end

_G.drap_bridge_diag = function()
    local s = M.get_diag_state()
    print(string.format("[Bridge-diag] LEDGER_FILE           = %s", tostring(s.ledger_file)))
    print(string.format("[Bridge-diag] RECEIVED_ITEMS_FILE   = %s", tostring(s.received_items_file)))
    print(string.format("[Bridge-diag] locations known        = %d (%d server-acked)",
        s.completed_checks_count, s.acked_count))
    print(string.format("[Bridge-diag] sync armed             = %s", tostring(s.sync_armed)))
    print(string.format("[Bridge-diag] received_items count   = %d", s.received_items_count))
    print(string.format("[Bridge-diag] last_item_index        = %s", tostring(s.last_item_index)))
    print(string.format("[Bridge-diag] AP_REF.APSlot          = %s",
        tostring(AP_REF and AP_REF.APSlot)))
end

-- Manual recovery: re-initialize the file paths if slot-connect didn't
-- complete. Pass slot + seed (look at the existing JSON filenames in the
-- data dir to find them; e.g. AP_DRDR_checks_<slot>_<seed>.json).
_G.drap_bridge_force_init = function(slot, seed)
    slot = slot or (AP_REF and AP_REF.APSlot)
    if not slot or not seed then
        print("[Bridge-init] Usage: drap_bridge_force_init('slot_name', 'seed_name')")
        print("[Bridge-init] Look at the JSON filenames in your reframework/data/AP_DRDR_Items/ dir")
        print("[Bridge-init] e.g. AP_DRDR_checks_<slot>_<seed>.json -> drap_bridge_force_init('<slot>', '<seed>')")
        return
    end
    M.force_init_files(slot, seed)
    print("[Bridge-init] Done. Run drap_bridge_diag to verify.")
end

re.on_config_save(function() Ledger.flush() end)
re.on_script_reset(function()
    if Ledger.is_init() then
        -- The counters batch recent kills in memory between ledger writes.
        for _, name in ipairs({ "HandKills", "VehicleKills" }) do
            local tracker = package.loaded["DRAP/trackers/" .. name]
            if tracker then
                local ok, err = pcall(tracker.flush)
                if not ok then M.log.warn(name .. " flush failed: " .. tostring(err)) end
            end
        end
    end
    Ledger.flush()
end)

------------------------------------------------------------
-- Game Item Number Mapping
------------------------------------------------------------

-- Maps item names to their game item numbers (for spawning)
local ITEM_NAME_TO_GAME_NO = {}

--- Registers a mapping from item name to game item number
--- @param item_name string The AP item name
--- @param game_item_no number The game's internal item number
function M.register_game_item_number(item_name, game_item_no)
    ITEM_NAME_TO_GAME_NO[item_name] = game_item_no
end

--- Gets the game item number for an item name
--- @param item_name string The AP item name
--- @return number|nil The game item number or nil
function M.get_game_item_number(item_name)
    return ITEM_NAME_TO_GAME_NO[item_name]
end

------------------------------------------------------------
-- Item Tracking & Persistence
-- (RECEIVED_ITEMS / RECEIVED_ITEMS_BY_NAME / last_item_index /
--  RECEIVED_ITEMS_FILE declared at top of file)
------------------------------------------------------------


function M.set_received_items_filename(slot_name, seed)
    local sd = Ledger.seed_key(slot_name, seed, safe_filename)
    local slot = Ledger.file_key(slot_name, seed, safe_filename)
    RECEIVED_ITEMS_SLOT = tostring(slot_name or "")
    RECEIVED_ITEMS_SEED = tostring(seed or "unknown")
    RECEIVED_ITEMS_FILE = "./AP_DRDR_Items/AP_DRDR_items_" .. slot .. "_" .. sd .. ".json"
end

save_received_items = function()
    if not RECEIVED_ITEMS_FILE then return end
    local data = {
        slot = RECEIVED_ITEMS_SLOT,
        seed = RECEIVED_ITEMS_SEED,
        last_item_index = last_item_index or -1,
        items = RECEIVED_ITEMS or {},
    }
    Shared.save_json(RECEIVED_ITEMS_FILE, data, 4, M.log)
end

function M.reset_received_items()
    M.log("Resetting received items file for fresh sync")
    RECEIVED_ITEMS = {}
    RECEIVED_ITEMS_BY_NAME = {}
    last_item_index = -1
    pending_items = {}
    save_received_items()
end

-- Restore RECEIVED_ITEMS / last_item_index from disk on slot connect. The
-- on_items_received filter (`index > last_item_index`) then splits the server's
-- history replay into already-applied (skipped) vs received-while-offline
-- (applied fresh). Without it, last_item_index resets to -1 and every history
-- item re-applies as fresh -- which re-fires on_replay="skip" traps on every
-- reconnect, since on_replay is only consulted by the manual reapply path.
function M.load_received_items()
    if not RECEIVED_ITEMS_FILE then
        M.log("load_received_items: filename not set yet")
        return
    end
    local data = Shared.load_json(RECEIVED_ITEMS_FILE, M.log)
    if data and data.slot ~= nil and tostring(data.slot) ~= RECEIVED_ITEMS_SLOT then
        M.log.warn("received-items file belongs to slot '" .. tostring(data.slot)
            .. "', not this one; starting fresh")
        data = nil
    end
    if data and data.seed ~= nil and tostring(data.seed) ~= RECEIVED_ITEMS_SEED then
        M.log.warn("received-items file belongs to seed '" .. tostring(data.seed)
            .. "', not this one; starting fresh")
        data = nil
    end
    if not data then
        M.log("No existing received-items file; starting fresh")
        RECEIVED_ITEMS = {}
        RECEIVED_ITEMS_BY_NAME = {}
        last_item_index = -1
        return
    end
    RECEIVED_ITEMS = data.items or {}
    RECEIVED_ITEMS_BY_NAME = {}
    for _, entry in ipairs(RECEIVED_ITEMS) do
        local n = entry and entry.item_name
        -- Items stored under an old name carry over to the current one.
        if n and n ~= "" and Aliases.ITEM_NEW[n] then
            n = Aliases.ITEM_NEW[n]
            entry.item_name = n
            entry.game_item_no = entry.game_item_no or ITEM_NAME_TO_GAME_NO[n]
        end
        if n and n ~= "" then
            RECEIVED_ITEMS_BY_NAME[n] = (RECEIVED_ITEMS_BY_NAME[n] or 0) + 1
        end
    end
    last_item_index = tonumber(data.last_item_index) or -1
    M.log(string.format("Loaded %d received items, last_item_index=%d",
        #RECEIVED_ITEMS, last_item_index))
end

re.on_config_save(save_received_items)
re.on_script_reset(save_received_items)

------------------------------------------------------------
-- Item Check Helpers
------------------------------------------------------------

function M.has_item_name(name)
    return (RECEIVED_ITEMS_BY_NAME[name] or 0) > 0
end

-- How many copies of an item have arrived. The map already counts them; only
-- the boolean was exposed. Effects that must act once PER COPY need the count,
-- and deriving from it survives a reconnect replaying every item -- an
-- incremented tally would not.
function M.count_item_name(name)
    return RECEIVED_ITEMS_BY_NAME[name] or 0
end

function M.get_all_received_items()
    return RECEIVED_ITEMS
end

------------------------------------------------------------
-- Item Handlers Registry
------------------------------------------------------------
--
-- The registry lives in DRAP/ItemEffects.lua. The two functions below are
-- legacy shims forwarding (name/id, fn) into it with on_replay="apply". New
-- code should call ItemEffects.register(...) directly for category dispatch and
-- on_replay="skip" (traps).

-- Silent: the legacy path auto-registers per-item, where duplicate display
-- names are expected (e.g. multiple "Chair" variants). Collisions between two
-- NEW effect modules still warn, since those use ItemEffects.register() directly.
local SHIM_OPTS = { silent = true, generic = true }

function M.register_item_handler_by_name(name, fn)
    ItemEffects.register(name, {
        apply = function(ctx) fn(ctx.net_item, ctx.item_name, ctx.sender_name) end,
        on_replay = "apply",
    }, SHIM_OPTS)
end

function M.register_item_handler_by_id(id, fn)
    ItemEffects.register_by_id(id, {
        apply = function(ctx) fn(ctx.net_item, ctx.item_name, ctx.sender_name) end,
        on_replay = "apply",
    }, SHIM_OPTS)
end

function M.default_item_handler(net_item, item_name, sender_name)
    M.log("Unhandled item id=" .. tostring(net_item.item) .. " name=" .. tostring(item_name) .. " from " .. tostring(sender_name))
end

------------------------------------------------------------
-- Item Application
------------------------------------------------------------

-- KillSanity filler: thousands per seed, and every one of them again on a
-- reconnect -- 53,594 at the genocide tier. They exist to fill kill
-- locations and do nothing, so they take a fast lane: no per-item log, no
-- toast, no entry in the received-items file, just a count per name and
-- one summary line per batch. They still advance last_item_index, so the
-- server does not replay them on every connect.
local KILL_FILLER = { ["Zombie Guts"] = true, ["Brains"] = true, ["Rotten Flesh"] = true }
local kill_filler_counts = {}   -- name -> received, for the status command
local kill_filler_batch = {}    -- name -> received this batch
local received_dirty = false    -- received-items file needs writing

--- The location an item came from, by name, for the "Received" line. Empty
--- when the client cannot name it (a location from another game that the data
--- package has not described).
local function location_label(net_item, sender)
    if not (AP_REF.APClient and net_item.location) then return nil end
    local game = Shared.safe(function() return AP_REF.APClient:get_player_game(sender) end)
    local name = Shared.safe(function()
        return AP_REF.APClient:get_location_name(net_item.location, game)
    end)
    name = Shared.clean_string(name)
    if name == "" or name:match("^Unknown") or name:match("^Location %d+$") then return nil end
    return name
end

local function handle_net_item(net_item, is_replay)
    local item_id = net_item.item
    local sender = net_item.player
    local index = net_item.index or -1

    local item_name_raw = AP_REF.APClient:get_item_name(item_id, nil)
    local sender_name_raw = AP_REF.APClient:get_player_alias(sender)

    -- Clean strings from AP client to remove any binary garbage
    -- A seed made before an item was renamed sends the old name.
    local item_name = Aliases.current_item_name(Shared.clean_string(item_name_raw))
    local sender_name = Shared.clean_string(sender_name_raw)

    if KILL_FILLER[item_name] then
        kill_filler_counts[item_name] = (kill_filler_counts[item_name] or 0) + 1
        kill_filler_batch[item_name] = (kill_filler_batch[item_name] or 0) + 1
        if not is_replay then received_dirty = true end
        return
    end

    M.log.debug("Applying item index=" .. tostring(index) .. " id=" .. tostring(item_id) .. " (" .. item_name .. ") from " .. sender_name .. " (replay=" .. tostring(is_replay) .. ")")
    GameLog.received(item_name, sender_name, location_label(net_item, sender), is_replay)

    -- Look up the game item number from our registered mappings
    local game_item_no = ITEM_NAME_TO_GAME_NO[item_name]

    if not is_replay and not net_item._recorded then
        net_item._recorded = true  -- a retried item is not recorded twice
        table.insert(RECEIVED_ITEMS, {
            index = index,
            item_id = item_id,
            item_name = item_name,
            sender = sender,
            game_item_no = game_item_no,  -- Store game item number for spawning
        })

        if item_name and item_name ~= "" then
            RECEIVED_ITEMS_BY_NAME[item_name] = (RECEIVED_ITEMS_BY_NAME[item_name] or 0) + 1
        end

        -- Written once per batch (on_frame), not once per item: a burst of
        -- received items rewrote the whole file for each one.
        received_dirty = true
    end

    local handled = ItemEffects.dispatch(net_item, item_name, sender_name, is_replay)
    if not handled then
        M.default_item_handler(net_item, item_name, sender_name)
    else
        GameLog.applied(item_name, is_replay)
    end

    -- Native in-game toast for the item-receive (skip replays -- those are
    -- save-load reapplies, not new items, so no notification noise).
    -- Lazy require so Notify only loads if/when an item actually arrives.
    if not is_replay and AP_REF.APClient then
        local ok_n, Notify = pcall(require, "DRAP/Notify")
        if ok_n and Notify then
            local self_player = AP_REF.APClient:get_player_number()
            local is_self = (sender == self_player)
            local flags = tonumber(net_item.flags) or 0
            pcall(Notify.item_received, item_name, flags, sender_name, is_self)
        end
    end
end

-- An effect module that registers an item name replaces the per-item shim, so
-- the shim cannot be what tells ItemRestriction to rescan. Do it once per
-- batch here instead, whoever handled the items.
local function rescan_restriction()
    local ok, IR = pcall(require, "DRAP/ItemRestriction")
    if ok and IR and IR.on_items_received then pcall(IR.on_items_received) end
end

-- Queue and return. This runs inside lua-apclientpp's C dispatch, so it does
-- no engine work at all: handle_net_item spawns items, fires effects and
-- touches managed objects, none of which belongs beneath native code. The
-- drain in M.on_frame already sorts by index and advances last_item_index, so
-- ordering is unchanged -- items simply apply on the next frame instead of
-- mid-callback. The queue path was previously only taken when the data package
-- wasn't ready; now it is the only path.
AP_REF.on_items_received = function(items)
    if not items then return end

    local queued = 0
    for _, net_item in ipairs(items) do
        if net_item.index and net_item.index > last_item_index then
            table.insert(pending_items, net_item)
            queued = queued + 1
        end
    end
    if queued > 0 then
        M.log(string.format("Queued %d item(s) for next-frame delivery", queued))
    end
end

-- Sent-item toast: on an "ItemSend" where WE sent to someone else, mirror the
-- AP client's chat-log line as an in-game notification (item_received styling).
AP_REF.on_print_json = function(msg, extra)
    if not extra or not AP_REF.APClient then return end
    -- Only ItemSend (other types: Hint, ItemCheat, Tutorial, etc. -- skip)
    if extra.type ~= "ItemSend" then return end
    if not extra.item or not extra.receiving then return end

    local self_player = AP_REF.APClient:get_player_number()
    local sender_slot = tonumber(extra.item.player)
    local receiver_slot = tonumber(extra.receiving)
    if not sender_slot or not receiver_slot then return end

    -- Skip cases handled elsewhere:
    --   * Self -> self ("Found your X") -- already toasted by on_items_received
    --   * Anyone -> us -- already toasted by on_items_received
    -- We only want WE -> others.
    if sender_slot ~= self_player then return end
    if receiver_slot == self_player then return end

    local item_id = tonumber(extra.item.item)
    local item_flags = tonumber(extra.item.flags) or 0
    if not item_id then return end

    local recv_game = AP_REF.APClient:get_player_game(receiver_slot)
    local item_name_raw = AP_REF.APClient:get_item_name(item_id, recv_game)
    if not item_name_raw or item_name_raw == "" or item_name_raw == "Unknown" then
        return
    end
    local item_name = Shared.clean_string(item_name_raw)
    -- Only this game's own items carry the renamed names.
    if recv_game == AP_REF.APGameName then
        item_name = Aliases.current_item_name(item_name)
    end
    local sender_name = Shared.clean_string(AP_REF.APClient:get_player_alias(sender_slot))
    local recv_name = Shared.clean_string(AP_REF.APClient:get_player_alias(receiver_slot))

    local ok_n, Notify = pcall(require, "DRAP/Notify")
    if ok_n and Notify then
        pcall(Notify.item_sent, sender_name, item_name, item_flags, recv_name)
    end
end

function M.reapply_all_items()
    M.log("Reapplying " .. tostring(#RECEIVED_ITEMS) .. " previously received items...")

    for _, entry in ipairs(RECEIVED_ITEMS) do
        local fake_net_item = {
            index = entry.index,
            item = entry.item_id,
            player = entry.sender
        }
        handle_net_item(fake_net_item, true)
    end
    rescan_restriction()
end

------------------------------------------------------------
-- Per-frame Update
------------------------------------------------------------

function M.on_frame()
    -- This in-game loop only drains the pending-items queue; the sync tick
    -- runs from its own ungated re.on_frame above.

    -- Process queued items once data package is actually available
    if #pending_items > 0 then
        local test_name = AP_REF.APClient and AP_REF.APClient:get_item_name(pending_items[1].item, nil)
        if test_name and test_name ~= "Unknown" then
            M.log("Processing " .. tostring(#pending_items) .. " items queued before data package")
            local queue = pending_items
            pending_items = {}
            -- Strictly ascending index order so last_item_index never jumps
            -- past an unprocessed entry.
            table.sort(queue, function(a, b)
                return (a.index or 0) < (b.index or 0)
            end)
            -- The cursor moves only after the handler succeeds. A throw puts
            -- the failed item and the rest of the batch back on the queue for
            -- the next frame (one bad item cannot silently drop the batch).
            for i, queued in ipairs(queue) do
                if queued.index and queued.index > last_item_index then
                    local ok, err = pcall(handle_net_item, queued, false)
                    if not ok then
                        queued.attempts = (queued.attempts or 0) + 1
                        M.log.error(string.format("Item index=%s failed (attempt %d): %s",
                            tostring(queued.index), queued.attempts, tostring(err)))
                        if queued.attempts >= 3 then
                            -- Give up on this one item so it cannot wedge the queue.
                            last_item_index = queued.index
                        else
                            for j = i, #queue do
                                if queue[j].index and queue[j].index > last_item_index then
                                    table.insert(pending_items, queue[j])
                                end
                            end
                            break
                        end
                    else
                        last_item_index = queued.index
                    end
                end
            end
            rescan_restriction()
            if next(kill_filler_batch) then
                local parts, total = {}, 0
                for name, n in pairs(kill_filler_batch) do
                    table.insert(parts, string.format("%s x%d", name, n))
                    total = total + n
                end
                table.sort(parts)
                M.log(string.format("KillSanity filler: %s (%d this batch)",
                    table.concat(parts, ", "), total))
                kill_filler_batch = {}
            end
            if received_dirty then
                received_dirty = false
                save_received_items()
            end
        end
    end
end

--- KillSanity filler received so far, by name.
function M.kill_filler_received()
    local out = {}
    for name, n in pairs(kill_filler_counts) do out[name] = n end
    return out
end

M.AP_REF = AP_REF
--- A different slot or seed has just connected. Its item replay and checked
--- locations arrive before run_slot_connect loads its files, so drop the old
--- slot's cursor and ledger now: every replayed item is queued (the drain
--- skips the ones the new slot's cursor already covers) and acks wait for
--- the new ledger instead of landing in the old one.
function M.begin_slot_change()
    -- Close the old slot's file with its own cursor, then leave no file until
    -- run_slot_connect names the new slot's, so nothing from the new slot is
    -- saved into the old one's.
    save_received_items()
    last_item_index = -1
    pending_items = {}
    pending_acks = {}
    reconcile_armed_at = nil
    ack_storage_key = nil
    RECEIVED_ITEMS = {}
    RECEIVED_ITEMS_BY_NAME = {}
    RECEIVED_ITEMS_FILE = nil
    Ledger.close()
end

return M