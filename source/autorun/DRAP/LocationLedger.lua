-- DRAP/LocationLedger.lua
-- Single persisted record of every location check this slot/seed has ever
-- detected locally, plus what the server has confirmed.
--
-- Replaces Bridge's COMPLETED_CHECKS list (Bug 5 Phase 1). One JSON
-- document per slot/seed:
--
--   {
--     "schema_version": 1,
--     "slot": "...", "seed": "...",
--     "locations": {
--       "<location name>": {
--         "source": "check|pre-connect|legacy|server",
--         "detected_at": <os.time()>,
--         "acked": <bool>        -- true once the SERVER reported it checked
--       }, ...
--     }
--   }
--
-- Name-keyed: names are stable across sessions while AP ids need the data
-- package. Bridge owns id resolution and network traffic; this module is
-- pure state + persistence.
--
-- Sections: other trackers ("scoops", "player_stats", "stickers") store
-- their whole per-seed documents here too, so a run is one file.
--
-- Write policy: new records/sections persist immediately; ack marking is
-- batched -- callers flush() once per server update.

local Shared = require("DRAP/Shared")
local Aliases = require("DRAP/LocationAliases")

local M = {}
local log = Shared.create_logger("LocationLedger")

local SCHEMA_VERSION = 2   -- v2: added "sections"; v1 files load unchanged

local FILE = nil
local SEED = nil       -- the raw seed this ledger is for
local L = nil         -- the document, nil until init()
local dirty = false

------------------------------------------------------------
-- Persistence
------------------------------------------------------------

-- Two-file commit. REFramework's Lua cannot rename, so every save writes a
-- sibling (.next) first and the main file second, each stamped with an
-- increasing write_seq. A crash leaves at most one of them truncated, and
-- load_best() takes the valid one with the higher seq.
local function save()
    if not FILE or not L then return end
    L.write_seq = (tonumber(L.write_seq) or 0) + 1
    Shared.save_json(FILE .. ".next", L, 2, log)
    Shared.save_json(FILE, L, 2, log)
    dirty = false
end

local load_json_if_exists = Shared.load_json_if_exists

-- REFramework writes an empty table as null, and a null field is absent when
-- it is read back. A run saved before its first check therefore has no
-- `locations`. It is still that run's ledger, skills and trap tallies
-- included, as long as it says which slot and seed it belongs to.
local function load_valid(path)
    local ok, data = pcall(load_json_if_exists, path)
    if not ok or type(data) ~= "table" then return nil end
    if data.locations == nil and data.slot ~= nil and data.seed ~= nil
        and tonumber(data.schema_version) then
        data.locations = {}
    end
    if type(data.locations) ~= "table" then return nil end
    return data
end

local function path_for(slot_token, seed_token)
    return string.format("./AP_DRDR_Items/AP_DRDR_ledger_%s_%s.json",
        slot_token, seed_token)
end

local function load_best(path)
    local main = load_valid(path)
    local nxt = load_valid(path .. ".next")
    if main and nxt then
        if (tonumber(nxt.write_seq) or 0) > (tonumber(main.write_seq) or 0) then
            log("ledger: main file older than .next, using .next")
            return nxt
        end
        return main
    end
    if nxt then log("ledger: main file unreadable, recovered from .next") end
    return main or nxt
end

-- A seed started before a rename has entries under the old names. The code
-- now asks for the new ones, and the server's ack arrives under the new name
-- as source "server", so a check the player did themselves stopped counting
-- as local. Move old-name entries to their current names; when both exist,
-- keep a local source and acked if either was. Returns the number moved.
local function migrate_renamed(doc)
    local locs = doc.locations
    local moved = 0
    local renames = {}
    for name in pairs(locs) do
        local new = Aliases.new_name(name)
        if new and new ~= name then renames[name] = new end
    end
    for old, new in pairs(renames) do
        local entry = locs[old]
        local existing = locs[new]
        if existing then
            if existing.source == "server" and entry.source ~= "server" then
                existing.source = entry.source
                existing.detected_at = entry.detected_at or existing.detected_at
            end
            if entry.acked then existing.acked = true end
        else
            locs[new] = entry
        end
        locs[old] = nil
        moved = moved + 1
    end
    return moved
end

------------------------------------------------------------
-- Public API
------------------------------------------------------------

local CLAIMS_FILE = "./AP_DRDR_Items/AP_DRDR_legacy_claims.json"

--- Files an older version named by the lossy sanitized slot name belong to
--- one slot, but several slot names can map to that name. The first slot to
--- take such a file records it here (file path -> raw slot name) and any
--- other slot is refused, so two slots never both import the same old file.
--- @param path string The old file's path
--- @param raw string The slot's raw name
--- @param seed string|nil The raw seed, when the file name carries one
--- @return boolean true if the file is (now) this slot's
function M.claim_legacy(path, raw, seed)
    local ok, claims = pcall(load_json_if_exists, CLAIMS_FILE)
    if not ok or type(claims) ~= "table" then claims = {} end
    -- Windows paths are case-insensitive: run+1 and RUN_1 open one file.
    local folded = path:lower()
    local holder
    for k, v in pairs(claims) do
        if tostring(k):lower() == folded then holder, folded = v, k break end
    end
    local id = raw
    if seed ~= nil then
        -- Bound to the seed too: run+1 and run_1 share one old file name.
        -- A slot-only claim from an earlier version names no seed, so it is
        -- kept for a seed the name leaves alone and refused to the rest.
        id = raw .. "\n" .. seed
        if holder ~= nil and tostring(holder) == raw then
            return Shared.seed_is_path_safe(seed)
        end
    end
    if holder ~= nil then return tostring(holder) == id end
    claims[folded] = id
    Shared.save_json(CLAIMS_FILE, claims, 2, log)
    return true
end

local DECISIONS = {}   -- raw slot|raw seed -> decision, made once per run

-- A stored seed equal to this run's raw seed, or absent (old files) unless
-- strict: a lossy name an unsafe seed adopts must say whose it is, since
-- several seeds map to it and a file naming none belongs to the plain one.
local function seed_owned(doc, raw_seed, strict)
    if doc.seed == nil then return not strict end
    return tostring(doc.seed) == raw_seed
end

-- How this slot stores a run whose seed part is `tok`. found: a ledger
-- already exists there that belongs to this slot and seed. seed_foreign: the
-- slot's own file at that name was written for a different raw seed.
local function decide(raw, tok, raw_seed, strict)
    local d = { mode = "v2", foreign = false, found = false, seed_foreign = false }
    local doc = load_best(path_for(Shared.slot_key(raw), tok))
    if doc then
        if seed_owned(doc, raw_seed, strict) then d.found = true else d.seed_foreign = true end
        return d
    end
    local legacy_path = path_for(Shared.sanitize_token(raw), tok)
    local old = load_best(legacy_path)
    if old then
        local owner = old.slot ~= nil and tostring(old.slot) or nil
        if (owner == nil or owner == raw or owner == Shared.clean_string(raw))
            and seed_owned(old, raw_seed, strict)
            and M.claim_legacy(legacy_path, raw) then
            d.mode, d.found = "legacy", true
        else
            d.foreign = true
        end
    end
    return d
end

local function decision_for(slot, seed)
    local raw = tostring(slot or "unknown")
    local raw_seed = tostring(seed or "unknown")
    local id = raw .. "|" .. raw_seed
    local d = DECISIONS[id]
    if d then return d end
    local plain = Shared.sanitize_token(raw_seed)
    local key = Shared.seed_key(raw_seed)
    local seed_legacy = false
    local r
    if key == plain then
        r = decide(raw, plain, raw_seed)
        if r.seed_foreign then
            -- An older seed with a lossy name already sits here.
            key = Shared.seed_hash_key(raw_seed)
            r = decide(raw, key, raw_seed)
        end
    else
        r = decide(raw, key, raw_seed)
        if not r.found then
            -- A run an older version filed under the lossy seed name is
            -- this one only when the seed stored in it says so.
            local old = decide(raw, plain, raw_seed, true)
            if old.found and Shared.seed_is_path_safe(plain) then
                local slot_tok = (old.mode == "legacy") and Shared.sanitize_token(raw)
                    or Shared.slot_key(raw)
                if M.claim_legacy(path_for(slot_tok, plain) .. "#seed", raw_seed) then
                    r, key, seed_legacy = old, plain, true
                end
            end
        end
    end
    d = { mode = r.mode, foreign = r.foreign, seed_key = key, seed_legacy = seed_legacy,
          raw_seed = raw_seed }
    DECISIONS[id] = d
    return d
end

--- Which file naming this slot's run uses. Decided once per slot/seed, the
--- first time anything asks, so every store (ledger, items, save folder,
--- trackers) lands under the same key.
---   "legacy": the run already has a ledger under the lossy sanitized name
---             and it is this slot's, so the old names are kept and nothing
---             is orphaned.
---   "v2":     named by Shared.slot_key (readable name + hash of the raw
---             name, a namespace old names cannot occupy).
--- An old ledger is this slot's when the name stored in it is this slot's
--- name (or its stripped form, which is what older versions stored, or
--- absent) and no other slot has claimed it. The same goes for the seed
--- stored in it.
--- @return string mode, boolean foreign true if an old ledger of another
---         slot sits under the lossy name
function M.storage_mode(slot, seed)
    local d = decision_for(slot, seed)
    return d.mode, d.foreign
end

--- The slot part of a per-slot file name for this run: legacy_fn(slot) for
--- a run on the old naming, the unique slot key otherwise.
--- @param legacy_fn function the caller's old naming function
function M.file_key(slot, seed, legacy_fn)
    if M.storage_mode(slot, seed) == "legacy" then
        return legacy_fn(slot)
    end
    return Shared.slot_key(slot)
end

--- The seed part of a per-run file name: legacy_fn(seed) for a run an older
--- version filed under the lossy seed name, Shared.seed_key(seed) otherwise
--- (the seed's own text when it is already safe, so those never change).
--- @param legacy_fn function the caller's old naming function
function M.seed_key(slot, seed, legacy_fn)
    local d = decision_for(slot, seed)
    if d.seed_legacy then return legacy_fn(d.raw_seed) end
    return d.seed_key
end

--- Initializes (or re-initializes) the ledger for a slot/seed.
--- @param slot string The raw slot name (Shared.raw_name)
--- @param seed string
--- @param legacy_names table|nil Array of location names from the old
---        AP_DRDR_checks file, imported once when no ledger file exists.
--- @param legacy_path string|nil Path of that old file; it is imported only
---        if no other slot has claimed it.
--- @return number count of locations in the ledger after init
function M.init(slot, seed, legacy_names, legacy_path)
    local raw = tostring(slot or "unknown")
    local mode, foreign = M.storage_mode(slot, seed)
    local key = (mode == "legacy") and Shared.sanitize_token(raw) or Shared.slot_key(raw)
    FILE = path_for(key, M.seed_key(slot, seed, Shared.sanitize_token))
    SEED = tostring(seed or "unknown")
    -- The checks file of the pre-ledger era is named by the same lossy
    -- name; when another slot's ledger already holds that name it is theirs.
    if foreign then legacy_names = nil end

    local data = load_best(FILE)
    if data then
        L = data
        L.schema_version = L.schema_version or SCHEMA_VERSION
        L.slot = raw
        local moved = migrate_renamed(L)
        if moved > 0 then
            log(string.format("ledger: renamed %d old-name location(s)", moved))
            save()
        end
    else
        L = {
            schema_version = SCHEMA_VERSION,
            slot = tostring(slot or "unknown"),
            seed = tostring(seed or "unknown"),
            locations = {},
        }
        local migrated = 0
        if legacy_names and legacy_path
            and not M.claim_legacy(legacy_path, raw, tostring(seed or "unknown")) then
            log("old checks file " .. legacy_path .. " was taken by another slot; not importing")
            legacy_names = nil
        end
        for _, name in ipairs(legacy_names or {}) do
            if type(name) == "string" and not L.locations[name] then
                L.locations[name] = {
                    source = "legacy",
                    detected_at = os.time(),
                    acked = false,
                }
                migrated = migrated + 1
            end
        end
        -- The old checks file uses the names of its day too.
        migrate_renamed(L)
        save()
        if migrated > 0 then
            log(string.format("migrated %d location(s) from legacy checks file", migrated))
        end
    end

    local count = 0
    for _ in pairs(L.locations) do count = count + 1 end
    log(string.format("ledger ready: %s (%d locations)", FILE, count))
    return count
end

function M.is_init()
    return L ~= nil
end

--- The raw seed this ledger belongs to, or nil.
function M.seed_token()
    return L and SEED or nil
end

--- True when `seed` (as the server reports it) is the seed of the open ledger.
function M.seed_matches(seed)
    return L ~= nil and SEED == Shared.raw_name(seed)
end

--- Records a locally-detected check. Persists immediately when new.
---
--- A name the ledger only knew from the server (another world collected it)
--- is claimed for the player when they then do it themselves: its source
--- changes, it stays acked, nothing is re-sent. Without this the early
--- return below kept it "server" for good, so goal counts and scoop
--- completions never saw it -- a collected "Legendary Soldier - Defeat 10 Special Forces" left
--- the soldiers in the mall after the player killed ten and shot the
--- helicopter down (report 2026-09-20).
--- @param name string Location name
--- @param source string|nil Where it came from (default "check")
--- @return boolean true if this is a NEW entry
function M.record(name, source)
    if not L or type(name) ~= "string" or name == "" then return false end
    local existing = L.locations[name]
    if existing then
        source = source or "check"
        if existing.source == "server" and source ~= "server" then
            existing.source = source
            existing.detected_at = os.time()
            save()
        end
        return false
    end
    L.locations[name] = {
        source = source or "check",
        detected_at = os.time(),
        acked = false,
    }
    save()
    return true
end

--- Has this location ever been detected (locally or via server import)?
function M.is_checked(name)
    return L ~= nil and L.locations[name] ~= nil
end

--- Has the server confirmed this location?
function M.is_acked(name)
    local entry = L and L.locations[name]
    return entry ~= nil and entry.acked == true
end

--- Did THIS runtime detect it, rather than the server telling us about it?
---
--- The server's checked list includes locations collected on the player's
--- behalf when another world finishes and releases its items. is_checked
--- cannot tell those apart, so counting with it hands a player goal progress
--- they never played -- 17 of 25 kills from two actual kills, in the run that
--- found this.
---
--- Entries we recorded keep source "check" or "pre-connect"; mark_acked only
--- stamps "server" on names we did not already know, and never rewrites the
--- source of one we did.
---
--- Caveat: if the ledger file is lost, our own checks come back from the
--- server as "server" and stop counting. The ledger is per slot and seed and
--- is written on every new entry, so that is rare -- and it fails by
--- understating progress, which the player can still earn back, rather than
--- by handing them a win they did not.
function M.is_checked_locally(name)
    if not L then return false end
    local entry = L.locations[name]
    if not entry then return false end
    return entry.source ~= "server"
end

--- Marks a location as server-confirmed. Batched: call flush() after.
--- Creates the entry (source "server") if the server knows a check we
--- don't -- self-heals a lost/deleted local file.
--- @return boolean true if anything changed
function M.mark_acked(name)
    if not L or type(name) ~= "string" then return false end
    local entry = L.locations[name]
    if not entry then
        L.locations[name] = {
            source = "server",
            detected_at = os.time(),
            acked = true,
        }
        dirty = true
        return true
    end
    if not entry.acked then
        entry.acked = true
        dirty = true
        return true
    end
    return false
end

--- Where an entry came from ("check", "pre-connect", "legacy", "server"),
--- or nil when the ledger does not have it.
function M.source_of(name)
    local entry = L and L.locations[name]
    return entry and entry.source or nil
end

--- Bring the ledger in line with the server's list of locations it has NOT
--- checked. The server never un-checks a location, so an entry on that list
--- is not this multiworld's: a ledger left behind by an earlier game that
--- had the same seed name and slot, or a server restored from an older save.
---   * An entry only the server told us about is dropped: the server is the
---     authority for what it said, and it no longer says it.
---   * An entry this client detected stays, but loses its ack, so the sync
---     loop sends it again.
--- Persists once if anything changed.
--- @param missing table location name -> true, the server's unchecked list
--- @return number dropped, number unacked
function M.reconcile_missing(missing)
    if not L or type(missing) ~= "table" then return 0, 0 end
    local dropped, unacked = 0, 0
    for name, entry in pairs(L.locations) do
        if missing[name] then
            if entry.source == "server" then
                L.locations[name] = nil
                dropped = dropped + 1
            elseif entry.acked then
                entry.acked = false
                unacked = unacked + 1
            end
        end
    end
    if dropped + unacked > 0 then save() end
    return dropped, unacked
end

--- Persists pending batched changes (ack marks).
function M.flush()
    if dirty then save() end
end

--- Array of names the server has not yet confirmed.
function M.unacked_names()
    local out = {}
    if not L then return out end
    for name, entry in pairs(L.locations) do
        if not entry.acked then table.insert(out, name) end
    end
    table.sort(out)
    return out
end

--- Array of every known location name.
function M.all_names()
    local out = {}
    if not L then return out end
    for name in pairs(L.locations) do table.insert(out, name) end
    table.sort(out)
    return out
end

function M.stats()
    local total, acked = 0, 0
    if L then
        for _, entry in pairs(L.locations) do
            total = total + 1
            if entry.acked then acked = acked + 1 end
        end
    end
    return { total = total, acked = acked, file = FILE }
end

------------------------------------------------------------
-- Sections: whole-document storage for other trackers
------------------------------------------------------------

--- Returns a section's stored document, or nil if never written.
--- The returned table is live -- treat it as read-only and write back
--- through set_section.
function M.get_section(name)
    if not L or type(L.sections) ~= "table" then return nil end
    return L.sections[name]
end

--- Replaces a section's document and persists immediately.
--- @return boolean success
function M.set_section(name, doc)
    if not L or type(name) ~= "string" then return false end
    L.sections = L.sections or {}
    L.sections[name] = doc
    save()
    return true
end

--- Wipes the location records (console recovery path). Sections are
--- intentionally preserved -- resetting checks must not destroy scoop or
--- stat state.
function M.reset()
    if not L then return end
    L.locations = {}
    save()
    log("ledger reset (locations only; sections preserved)")
end

--- Detach from the current slot's file. Another slot is connecting: until
--- init() runs for it, nothing may land in this slot's ledger.
function M.close()
    if not L then return end
    save()
    log("ledger closed: " .. tostring(FILE))
    L = nil
    FILE = nil
    SEED = nil
end

return M
