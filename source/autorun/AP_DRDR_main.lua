-- reframework/autorun/AP_DRDR_main.lua
-- Dead Rising Deluxe Remaster - Archipelago Main Entry Point

local game_name = reframework:get_game_name()
if game_name ~= "dd2" then
    re.msg("[DRAP] This script is only for Dead Rising Deluxe Remaster")
    return
end

------------------------------------------------------------
-- Load Modules
------------------------------------------------------------

-- First, so the session log is open before any module can log into it and the
-- banner below is genuinely the first DRAP line in the file.
local Logger = require("DRAP/Logger")

-- Next, before any module registers a frame callback: a module that throws
-- every frame must not stop the callbacks registered after it.
require("DRAP/FrameGuard").install()

local Activation = require("DRAP/Activation")
local AP_BRIDGE = require("DRAP/Bridge")

AP = AP or {}
AP.Activation       = Activation
AP.GameLog          = require("DRAP/GameLog")
AP.AP_BRIDGE        = AP_BRIDGE
AP.ItemSpawner      = require("DRAP/ItemSpawner")
AP.ItemRestriction  = require("DRAP/ItemRestriction")
AP.DoorSceneLock    = require("DRAP/DoorSceneLock")
AP.DoorRandomizer   = require("DRAP/DoorRandomizer")
AP.DoorVisualizer   = require("DRAP/DoorVisualizer")
AP.NpcCarryover     = require("DRAP/NpcCarryover")
AP.ChallengeTracker = require("DRAP/trackers/ChallengeTracker")
AP.LevelTracker     = require("DRAP/trackers/LevelTracker")
AP.EventTracker     = require("DRAP/trackers/EventTracker")
AP.NpcTracker       = require("DRAP/trackers/NpcTracker")
AP.PPStickerTracker = require("DRAP/trackers/PPStickerTracker")
AP.CustomStickers = require("DRAP/CustomStickers")
AP.AchievementTracker = require("DRAP/trackers/AchievementTracker")
AP.KillTracker      = require("DRAP/trackers/KillTracker")
AP.VehicleKills     = require("DRAP/trackers/VehicleKills")
AP.HandKills        = require("DRAP/trackers/HandKills")
AP.ItemSanity       = require("DRAP/trackers/ItemSanity")
AP.SaveSlot         = require("DRAP/SaveSlot")
AP.SaveDiagnostics  = require("DRAP/SaveDiagnostics")
AP.SteamStore       = require("DRAP/SteamStore")
AP.TimeGate         = require("DRAP/TimeGate")
AP.Scene            = require("DRAP/Scene")
AP.DeathLink        = require("DRAP/trackers/DeathLink")
AP.DamageLink       = require("DRAP/trackers/DamageLink")
AP.KnockbackLink    = require("DRAP/trackers/KnockbackLink")
AP.ScoopUnlocker     = require("DRAP/ScoopUnlocker")
AP.MissionTruth      = require("DRAP/effects/MissionTruth")
AP.MissionTruth.init({ scoop_unlocker = AP.ScoopUnlocker })
AP.SceneFixups       = require("DRAP/SceneFixups")
AP.WeaponGuard       = require("DRAP/WeaponGuard")
AP.GUI               = require("DRAP/GUI")
AP.Notify            = require("DRAP/Notify")
AP.MsgEvents         = require("DRAP/MsgEvents")
AP.TitleCredits      = require("DRAP/TitleCredits")

-- Debug modules (EventFlagExplorer, FlagTraceRecorder, StateProbe) live in
-- a local dev package that is never released.

local Shared = require("DRAP/Shared")
local SharedData = require("DRAP/SharedData")
local log = Shared.create_logger("DRAP")

------------------------------------------------------------
-- Item Handlers: Auto-register from JSON
------------------------------------------------------------

local function register_spawn_handlers_from_json()
    local items = SharedData.items()
    if not items or #items == 0 then
        log.error("Failed to load item list from SharedData -- no item handlers will be registered")
        return
    end

    local count = 0
    for _, def in ipairs(items) do
        if def.name and def.name ~= "" and def.item_number then
            local ap_item_name = def.name
            local item_no = def.item_number

            -- Register the game item number mapping for the ItemSpawner UI
            AP_BRIDGE.register_game_item_number(ap_item_name, item_no)

            -- Register the handler (for non-spawnable items like keys, this does the actual work)
            AP_BRIDGE.register_item_handler_by_name(ap_item_name, function(net_item, item_name, sender_name)
                log(string.format("Received item '%s' from %s -> item_number=%d",
                    item_name or ap_item_name, tostring(sender_name or "?"), item_no))
                -- Items are tracked by the bridge's RECEIVED_ITEMS list
                -- The ItemSpawner UI reads from bridge.get_all_received_items()

                -- Notify ItemRestriction that new items have been received
                -- This triggers a rescan so the player can pick up newly allowed items
                if AP.ItemRestriction and AP.ItemRestriction.on_items_received then
                    pcall(AP.ItemRestriction.on_items_received)
                end
            end)
            count = count + 1
        end
    end
    log(string.format("Auto-registered %d item handlers and game item mappings from JSON", count))
end

register_spawn_handlers_from_json()
AP.ScoopUnlocker.register_with_ap_bridge(AP_BRIDGE)

do
    local ItemEffects = require("DRAP/ItemEffects")
    local counts = ItemEffects.get_silent_overwrite_counts()
    if counts.names > 0 or counts.ids > 0 then
        log(string.format(
            "Item handler registrations: %d duplicate display names overwrote earlier entries (pre-existing data; last wins)",
            counts.names))
    end
end

------------------------------------------------------------
-- Item Effect Modules
------------------------------------------------------------
-- Each effect module registers its own handlers via ItemEffects.register(...)
-- and exposes an optional reapply() for the save-load path. Add new effect
-- files under DRAP/effects/ and wire them here.

AP.effects = AP.effects or {}
AP.effects.AreaKeyEffects             = require("DRAP/effects/AreaKeyEffects")
AP.effects.SplitKeyEffects            = require("DRAP/effects/SplitKeyEffects")
AP.effects.TimeLockEffects            = require("DRAP/effects/TimeLockEffects")
AP.effects.VictoryEffects             = require("DRAP/effects/VictoryEffects")
AP.effects.SurvivorScoopCompletion    = require("DRAP/effects/SurvivorScoopCompletion")
AP.effects.SaviorGoalEffects          = require("DRAP/effects/SaviorGoalEffects")
AP.effects.EndingSequence             = require("DRAP/effects/EndingSequence")
AP.effects.EscortVoice                = require("DRAP/effects/EscortVoice")
AP.effects.PsychoGoalEffects          = require("DRAP/effects/PsychoGoalEffects")
AP.effects.PsychoKillPP               = require("DRAP/effects/PsychoKillPP")
AP.effects.PsychoHostility            = require("DRAP/effects/PsychoHostility")
AP.effects.BookSkills                 = require("DRAP/effects/BookSkills")
AP.effects.BookGuards                 = require("DRAP/effects/BookGuards")
AP.effects.NpcSaveGuard               = require("DRAP/effects/NpcSaveGuard")
AP.effects.ConvictRespawnTrap         = require("DRAP/effects/ConvictRespawnTrap")
AP.effects.InventoryTraps             = require("DRAP/effects/InventoryTraps")
AP.effects.CostumeTraps               = require("DRAP/effects/CostumeTraps")
AP.effects.BonkTrap                   = require("DRAP/effects/BonkTrap")
AP.effects.SizeTraps                  = require("DRAP/effects/SizeTraps")
AP.effects.InvisibleTrap              = require("DRAP/effects/InvisibleTrap")
AP.effects.GasTrap                    = require("DRAP/effects/GasTrap")
AP.effects.OneHpTrap                  = require("DRAP/effects/OneHpTrap")
AP.effects.NightTrap                  = require("DRAP/effects/NightTrap")
AP.effects.TeleportTrap               = require("DRAP/effects/TeleportTrap")
AP.effects.SpecialForces              = require("DRAP/effects/SpecialForces")
AP.effects.SpitterMode                = require("DRAP/effects/SpitterMode")
AP.TrapBank                           = require("DRAP/TrapBank")
AP.TrapLink                           = require("DRAP/TrapLink")
AP.effects.KentChain                  = require("DRAP/effects/KentChain")
AP.effects.CarlitoStay                = require("DRAP/effects/CarlitoStay")
AP.effects.LastResortMeeting          = require("DRAP/effects/LastResortMeeting")
AP.effects.HideoutMeeting             = require("DRAP/effects/HideoutMeeting")
AP.effects.CultZombieLayout           = require("DRAP/effects/CultZombieLayout")
AP.effects.StoryItemLayouts            = require("DRAP/effects/StoryItemLayouts")
AP.effects.PharmacyKey                 = require("DRAP/effects/PharmacyKey")
AP.effects.NorthPlazaBike              = require("DRAP/effects/NorthPlazaBike")
AP.effects.SeonsWeaponCart             = require("DRAP/effects/SeonsWeaponCart")
AP.effects.ConvictHumvee              = require("DRAP/effects/ConvictHumvee")
AP.effects.PartyHudGuard              = require("DRAP/effects/PartyHudGuard")
AP.effects.PlayerStats                = require("DRAP/effects/PlayerStats")
AP.effects.PlayerBuffs                = require("DRAP/effects/PlayerBuffs")
AP.effects.HostileSurvivorTrap        = require("DRAP/effects/HostileSurvivorTrap")
AP.effects.ZombieEffects              = require("DRAP/effects/ZombieEffects")
AP.effects.VehicleGate                = require("DRAP/effects/VehicleGate")
AP.effects.CameraLock                 = require("DRAP/effects/CameraLock")
AP.effects.UnlockItemSpawns           = require("DRAP/effects/UnlockItemSpawns")
AP.effects.CostumeRandomizer          = require("DRAP/effects/CostumeRandomizer")
AP.effects.MusicShuffle               = require("DRAP/effects/MusicShuffle")
AP.effects.MusicLog                   = require("DRAP/effects/MusicLog")
AP.effects.InfinityDrain              = require("DRAP/effects/InfinityDrain")
AP.effects.AP_LocationTriggers        = require("DRAP/effects/AP_LocationTriggers")
AP.effects.PpBonusMatch               = require("DRAP/effects/PpBonusMatch")
AP.effects.DoorPromptOverlay          = require("DRAP/effects/DoorPromptOverlay")
AP.effects.OvertimeItemGate           = require("DRAP/effects/OvertimeItemGate")

AP.effects.AreaKeyEffects.register_all()
AP.effects.SplitKeyEffects.register_all()
AP.effects.TimeLockEffects.register_all()
AP.effects.VictoryEffects.register_all()
AP.effects.SurvivorScoopCompletion.register_all()
AP.effects.SaviorGoalEffects.register_all()
AP.effects.PsychoGoalEffects.register_all()
AP.effects.BookSkills.register_all()
AP.effects.BookGuards.register_all()
AP.effects.PlayerStats.register()
AP.effects.PlayerBuffs.register()
AP.effects.HostileSurvivorTrap.register()
AP.effects.ConvictRespawnTrap.register()
AP.effects.InventoryTraps.register()
AP.effects.CostumeTraps.register()
AP.effects.BonkTrap.register()
AP.effects.SizeTraps.register()
AP.effects.InvisibleTrap.register()
AP.effects.GasTrap.register()
AP.effects.OneHpTrap.register()
AP.effects.NightTrap.register()
AP.effects.TeleportTrap.register()
AP.TrapLink.init()
AP.effects.ZombieEffects.register()
AP.effects.VehicleGate.register()
AP.effects.CameraLock.register()
AP.effects.UnlockItemSpawns.register()
AP.effects.CostumeRandomizer.register()
AP.effects.AP_LocationTriggers.register()
AP.effects.DoorPromptOverlay.register()
AP.effects.OvertimeItemGate.register()
AP.effects.CarlitoStay.register()
AP.effects.LastResortMeeting.register()
AP.effects.HideoutMeeting.register()

-- Per-scene fixups (e.g. disable s136 safe-room barricade once Jessie is met
-- under ScoopSanity). Hooks AreaManager.onLoadMapEvent.
AP.SceneFixups.register()

------------------------------------------------------------
-- Hook Wiring: Level Tracker
------------------------------------------------------------

-- Achievement pop-ups are their own event, not a counted save field, so they
-- arrive already resolved to a location name.
AP.AchievementTracker.on_location_earned = function(loc_name)
    return AP_BRIDGE.check(loc_name)
end

AP.LevelTracker.on_level_changed = function(old_level, new_level)
    log(string.format("Level changed %d -> %d", old_level, new_level))
    if new_level > old_level then
        AP_BRIDGE.check(string.format("Reach Level %d", new_level))
    end
end

------------------------------------------------------------
-- Hook Wiring: Event Tracker
------------------------------------------------------------

-- Locations already sent by a scoop completion this session (see on_tracked_location)
local COMPLETION_SENT = {}

AP.EventTracker.on_tracked_location = function(desc, source, raw_id, extra)
    -- Don't send checks if ScoopUnlocker is currently enabling flags
    -- (This prevents false completions when we unlock a mission)
    if AP.ScoopUnlocker and AP.ScoopUnlocker.is_currently_unlocking() then
        log(string.format("Ignoring tracked location '%s' (ScoopUnlocker is unlocking)", tostring(desc)))
        return
    end

    -- A psycho kill is seen twice: ScoopUnlocker's die flag (e.g. 1292) and the defeat
    -- scene's event number (event 70 for Kent) a moment later. Send it once.
    if COMPLETION_SENT[desc] then
        log.debug(string.format("Tracked location: %s (already sent by its scoop completion)", tostring(desc)))
    else
        log(string.format("Tracked location: %s", tostring(desc)))
        AP.AP_BRIDGE.check(desc)
    end

    -- Forward events to ScoopUnlocker for milestone/chain tracking
    if AP.ScoopUnlocker and AP.ScoopUnlocker.on_event_tracked then
        pcall(AP.ScoopUnlocker.on_event_tracked, desc)
    end
end

------------------------------------------------------------
-- Hook Wiring: Challenge Tracker
------------------------------------------------------------

AP.ChallengeTracker.on_challenge_threshold = function(field_name, def, idx, target, prev, current, threshold_id)
    local loc_name = threshold_id or string.format("%s_%d", field_name, target or -1)
    log(string.format("Challenge reached [%s] target #%d: %d", tostring(loc_name), idx or -1, target or -1))
    AP_BRIDGE.check(loc_name)
    -- An all-X counter (the Food Court plates) covers per-object checks too.
    if AP.effects.PpBonusMatch and AP.effects.PpBonusMatch.on_all_sent then
        pcall(AP.effects.PpBonusMatch.on_all_sent, loc_name)
    end
end

------------------------------------------------------------
-- Hook Wiring: Survivor Tracker
------------------------------------------------------------

-- Psycho Mode: only kills the player landed count, so this fires from the
-- damage-attribution poll rather than from a death.
AP.NpcTracker.on_survivor_killed_by_player = function(npc_id, friendly_name)
    if not AP.PsychoMode then return end
    -- The tracker reports every player kill. Only the 48 targets count: the
    -- Hostile NPC Trap's spawns and the story NPCs are not checks, and must
    -- not send one.
    if not (AP.effects.PsychoGoalEffects
            and AP.effects.PsychoGoalEffects.is_target(friendly_name)) then
        return
    end
    log(string.format("Survivor killed: %s", tostring(friendly_name)))
    AP_BRIDGE.check(string.format("Kill %s", friendly_name))
    -- Nobody can be rescued under Psycho, so the kill pays the rescue PP.
    if AP.effects.PsychoKillPP then
        pcall(AP.effects.PsychoKillPP.on_survivor_killed, npc_id, friendly_name)
    end
    if AP.effects.PsychoGoalEffects then
        AP.effects.PsychoGoalEffects.on_survivor_killed(friendly_name)
    end
    if AP.ScoopUnlocker and AP.ScoopUnlocker.on_survivor_killed then
        AP.ScoopUnlocker.on_survivor_killed(friendly_name)
    end
end

AP.NpcTracker.on_survivor_rescued = function(npc_id, state_index, friendly_name, game_id)
    log(string.format("Survivor rescued: %s", tostring(friendly_name)))
    AP_BRIDGE.check(string.format("Rescue %s", friendly_name))
    if AP.effects.SurvivorScoopCompletion then
        AP.effects.SurvivorScoopCompletion.on_survivor_rescued(friendly_name)
    end
    if AP.effects.SaviorGoalEffects then
        AP.effects.SaviorGoalEffects.on_survivor_rescued(friendly_name)
    end
    -- Delivered through a redirected door the engine stays silent, so this
    -- speaks the line it skips. Takes npc_id: the line is named for the
    -- SurvivorType, not the friendly name.
    if AP.effects.EscortVoice then
        AP.effects.EscortVoice.on_survivor_rescued(npc_id)
    end
end

------------------------------------------------------------
-- Hook Wiring: PP Sticker Tracker
------------------------------------------------------------

AP.PPStickerTracker.on_sticker_event_taked = function(location_name, item_number, photo_id, item_unique_no, having_event)
    log(string.format("PP sticker captured: %s", tostring(location_name)))
    AP_BRIDGE.check(location_name)
end

-- Custom PP stickers: our own stickers, recognised by the photographed object
AP.CustomStickers.on_check = function(location_name, number)
    log(string.format("Custom PP sticker photographed: %s (#%s)", tostring(location_name), tostring(number)))
    AP_BRIDGE.check(location_name)
end

------------------------------------------------------------
-- Hook Wiring: ScoopUnlocker
------------------------------------------------------------

-- When ScoopUnlocker detects a scoop completion via its flag hook,
-- send the corresponding AP location check
AP.ScoopUnlocker.set_completion_callback(function(event_desc, flag_id, scoop_name)
    log(string.format("Scoop completion detected: '%s' (flag %d, scoop '%s')",
        tostring(event_desc), flag_id or 0, tostring(scoop_name)))
    if event_desc then COMPLETION_SENT[event_desc] = true end
    AP_BRIDGE.check(event_desc)
end)

-- When AP enforcement activates (Meet Jessie milestone), log it
AP.ScoopUnlocker.set_ap_activated_callback(function()
    log("ScoopUnlocker: AP enforcement activated")
end)

-- When time freeze triggers (Get to the Stairs! milestone), apply it
-- Only used in ScoopSanity mode -- time is frozen indefinitely until scoops progress
AP.ScoopUnlocker.set_time_freeze_callback(function()
    log("ScoopUnlocker: Time freeze triggered (ScoopSanity)")
    AP.TimeGate.enable()
end)

AP.ScoopUnlocker.set_time_unfreeze_callback(function()
    log("ScoopUnlocker: Time unfreeze triggered (ScoopSanity)")
    AP.TimeGate.disable()
end)

------------------------------------------------------------
-- Hook Wiring: DeathLink
------------------------------------------------------------

AP.DeathLink.on_death_detected = function()
    if not AP.DeathLinkEnabled then return end

    local player_name = tostring(AP_BRIDGE.AP_REF and AP_BRIDGE.AP_REF.APSlot or "DRDR Player")
    if AP_BRIDGE.send_deathlink then
        AP_BRIDGE.send_deathlink({ cause = player_name .. " died." })
    end
end

------------------------------------------------------------
-- Slot Connection Handler
------------------------------------------------------------

local last_slot_key = nil   -- slot|seed of the last connect this session

local function extract_seed(slot_data)
    local raw = slot_data and (slot_data.seed_name or slot_data.seed or slot_data.seed_id) or "unknown"
    -- Identity, not display: every UTF-8 byte stays, as the server spells it.
    return Shared.raw_name(raw)
end

local prev_on_slot_connected = AP_BRIDGE.AP_REF.on_slot_connected

-- Slot-connect restore is deferred out of the AP client's callback frame.
--
-- lua-apclientpp dispatches these handlers from inside its own C function
-- (AP_REF/core.lua drives APClient:poll() from on_pre_application_entry), so
-- anything done here runs on the Lua stack beneath native code. This handler
-- is the heaviest thing DRAP does -- JSON file loads, a dozen module restores,
-- and several sdk.hook installs -- and doing it there is the one structural
-- difference between DRAP and the RE Engine AP clients that never showed
-- corruption: they queue and return. So do we now.
local pending_slot_connect = nil

local function run_slot_connect(slot_data)
    -- Before the ledger loads: it renames old check names, and two of them
    -- depend on whether this seed has Extra PP Stickers.
    require("DRAP/LocationAliases").set_extra_pp(
        type(slot_data) == "table" and slot_data.extra_pp_stickers == true)
    -- The slot's raw name (all UTF-8 kept) is its identity: files, folders
    -- and switch detection use it. clean_string would make "A<e acute>" and
    -- "A<e grave>" both "A"; it is only for what is shown.
    local slot = Shared.raw_name(AP_BRIDGE.AP_REF.APSlot or "unknown")
    local slot_label = Shared.clean_string(slot)
    local seed = extract_seed(slot_data)

    do
        local client = AP_BRIDGE.AP_REF.APClient
        local number = client and Shared.safe(function() return client:get_player_number() end)
        local players = client and Shared.safe(function() return client:get_players() end)
        AP.GameLog.connected(seed, slot_label, number, type(players) == "table" and #players or nil)
    end

    -- Another slot in the same session is another world: what NpcTracker
    -- remembers of the last one (kills above all) must not leak into it. A
    -- reconnect to the same slot keeps it, since those survivors are still dead.
    local slot_key = slot .. "|" .. seed
    local slot_changed = (last_slot_key ~= slot_key)
    if last_slot_key and last_slot_key ~= slot_key then
        -- Each on its own, so one failure cannot stop the rest.
        local resets = {
            { "NpcTracker", function() AP.NpcTracker.reset_world("slot change") end },
            { "SurvivorScoopCompletion", AP.effects.SurvivorScoopCompletion.reset_world },
            { "ScoopUnlocker", AP.ScoopUnlocker.reset_world },
            { "PlayerStats", AP.effects.PlayerStats.reset_world },
            { "EndingSequence", AP.effects.EndingSequence.reset },
            { "SaviorGoalEffects", AP.effects.SaviorGoalEffects.reset_world },
            { "PsychoGoalEffects", AP.effects.PsychoGoalEffects.reset_world },
            { "BookSkills", AP.effects.BookSkills.reset_world },
            { "KillTracker", AP.KillTracker.reset_world },
            { "HandKills", AP.HandKills.reset_world },
            { "VehicleKills", AP.VehicleKills.reset_world },
            { "ChallengeTracker", AP.ChallengeTracker.reset_world },
            { "ItemSanity", AP.ItemSanity.reset_world },
            { "AchievementTracker", AP.AchievementTracker.reset_world },
            { "EventTracker", function() AP.EventTracker.reset_sent("slot change") end },
            { "OvertimeItemGate", AP.effects.OvertimeItemGate.reset_world },
            { "CostumeRandomizer", function() if AP.effects.CostumeRandomizer then AP.effects.CostumeRandomizer.reset_world() end end },
            { "TrapLink", AP.TrapBank.reset_links },
            { "DamageLink", AP.DamageLink.reset_world },
            { "InfinityDrain", AP.effects.InfinityDrain.reset_world },
            { "KnockbackLink", AP.KnockbackLink.reset_world },
            -- The last slot's ScoopSanity freeze; the new slot's restore
            -- turns it back on if it plays ScoopSanity too.
            { "TimeGate", AP.TimeGate.disable },
        }
        for _, r in ipairs(resets) do
            local ok, err = pcall(r[2])
            if not ok then log("slot change: " .. r[1] .. " reset failed: " .. tostring(err)) end
        end
    end
    last_slot_key = slot_key

    -- Before any of the restore below: the mod is dormant until here, and
    -- everything that follows expects to be running for real.
    Activation.activate("slot " .. slot_label)

    -- Bridge persistence FIRST: everything below may consult completed-check
    -- history (e.g. AP_LocationTriggers.setup() bootstraps its counted-entry
    -- counters from AP_BRIDGE.is_completed(); loading checks after setup() ran
    -- reset them to 0 every session). load_received_items likewise restores
    -- last_item_index so offline items apply fresh without re-firing traps.
    AP_BRIDGE.set_received_items_filename(slot, seed)
    AP_BRIDGE.load_received_items()

    -- Load completed checks list and resend all to the server.
    -- This catches any checks that were completed while disconnected.
    AP_BRIDGE.set_completed_checks_filename(slot, seed)
    AP_BRIDGE.load_completed_checks()
    AP_BRIDGE.resend_all_checks()

    -- Trap payout tallies live in the ledger, so this must follow
    -- load_completed_checks, which initializes it.
    AP.TrapBank.load()

    -- Set up sticker save file
    if AP.PPStickerTracker.set_save_filename then
        AP.PPStickerTracker.set_save_filename(slot, seed)
    end

    -- DeathLink option
    local deathlink_enabled = (type(slot_data) == "table" and slot_data.death_link == true)
    AP.DeathLinkEnabled = deathlink_enabled
    AP_BRIDGE.set_deathlink_enabled(deathlink_enabled)
    log("DeathLink enabled=" .. tostring(deathlink_enabled))

    -- Restricted Item Mode (Hard Mode) option
    local restricted_item_mode_enabled = (type(slot_data) == "table" and slot_data.restricted_item_mode == true)
    AP.RestrictedItemModeEnabled = restricted_item_mode_enabled
    AP.ItemRestriction.set_enabled(restricted_item_mode_enabled)
    log("Restricted Item Mode enabled=" .. tostring(restricted_item_mode_enabled))

    -- ItemSanity: pickups are the checks, and nothing is spawned. The apworld
    -- refuses it together with Restricted Item Mode.
    local item_sanity_enabled = (type(slot_data) == "table" and slot_data.item_sanity == true)
    AP.ItemSanityEnabled = item_sanity_enabled
    AP.ItemSanity.set_enabled(item_sanity_enabled)

    -- If hard mode is enabled, disable the item spawner's spawn functionality
    if (restricted_item_mode_enabled or item_sanity_enabled) and AP.ItemSpawner.set_spawning_disabled then
        AP.ItemSpawner.set_spawning_disabled(true)
        log("Item spawning disabled (" .. (item_sanity_enabled and "ItemSanity" or "hard mode") .. ")")
    end

    -- DamageLink. The tag went on at ConnectUpdate; this arms the detection
    -- and the receiving end.
    local damage_link_enabled = (type(slot_data) == "table" and slot_data.damage_link == true)
    AP.DamageLinkEnabled = damage_link_enabled
    -- The group has to be set BEFORE the link is armed: the tag it produces is
    -- what both the send and the receive side match on.
    AP_BRIDGE.set_damagelink_group(
        type(slot_data) == "table" and slot_data.damage_link_group or "")
    AP.DamageLink.set_enabled(damage_link_enabled)
    AP_BRIDGE.set_damagelink_enabled(damage_link_enabled)
    AP_BRIDGE.on_shared_damage = function(points, source)
        AP.DamageLink.apply_received(points, source)
    end
    log("DamageLink enabled=" .. tostring(damage_link_enabled))
    -- /damagelink in the client window flips the tag; this flips the rest.
    AP_BRIDGE.AP_REF.on_damage_link_toggled = function(on)
        AP.DamageLinkEnabled = on
        AP.DamageLink.set_enabled(on)
        AP_BRIDGE.set_damagelink_enabled(on)
        log("DamageLink " .. (on and "on" or "off") .. " (client command)")
    end

    -- KnockbackLink. Shares being knocked about rather than being hurt, so
    -- it stands on its own next to DamageLink.
    local knockback_link_enabled = (type(slot_data) == "table" and slot_data.knockback_link == true)
    AP.KnockbackLinkEnabled = knockback_link_enabled
    AP.KnockbackLink.set_enabled(knockback_link_enabled)
    AP_BRIDGE.set_knockbacklink_enabled(knockback_link_enabled)
    AP_BRIDGE.on_knockback = function(value, source)
        AP.KnockbackLink.apply_received(value, source)
    end
    log("KnockbackLink enabled=" .. tostring(knockback_link_enabled))
    -- /knockbacklink in the client window flips the tag; this flips the rest.
    AP_BRIDGE.AP_REF.on_knockback_link_toggled = function(on)
        AP.KnockbackLinkEnabled = on
        AP.KnockbackLink.set_enabled(on)
        AP_BRIDGE.set_knockbacklink_enabled(on)
        log("KnockbackLink " .. (on and "on" or "off") .. " (client command)")
    end

    -- TrapLink. The traps the yaml allows gate what a foreign trap may do.
    local trap_link_enabled = (type(slot_data) == "table" and slot_data.trap_link == true)
    AP.TrapLinkEnabled = trap_link_enabled
    AP.TrapLink.set_enabled_traps(type(slot_data) == "table" and slot_data.enabled_traps or nil)
    AP.TrapLink.set_enabled(trap_link_enabled)
    AP_BRIDGE.set_traplink_enabled(trap_link_enabled)
    AP_BRIDGE.on_trap_link = function(name, source)
        AP.TrapLink.receive(name, source)
    end
    log("TrapLink enabled=" .. tostring(trap_link_enabled))
    -- /traplink in the client window flips the tag; this flips the rest.
    AP_BRIDGE.AP_REF.on_trap_link_toggled = function(on)
        AP.TrapLinkEnabled = on
        AP.TrapLink.set_enabled(on)
        AP_BRIDGE.set_traplink_enabled(on)
        log("TrapLink " .. (on and "on" or "off") .. " (client command)")
    end

    -- Infinity Mode's health drain. Off unless the slot asks; offline there
    -- is no slot, so the game stays vanilla.
    AP.effects.InfinityDrain.setup(
        type(slot_data) == "table" and slot_data.infinity_drain == true,
        type(slot_data) == "table" and slot_data.infinity_drain_rate or nil)

    -- Spitter Only. Arrives with restricted_item_mode already forced on by
    -- the apworld, so the pickup half above is what stops the player picking
    -- a weapon up; this is the melee floor and the permanent Spitfire.
    local spitter_only_enabled = (type(slot_data) == "table" and slot_data.spitter_only == true)
    AP.SpitterOnlyEnabled = spitter_only_enabled
    AP.effects.SpitterMode.set_enabled(spitter_only_enabled)
    AP.ChallengeTracker.set_spitter_only(spitter_only_enabled)
    -- The Special Forces scoop cannot be completed by spit; trim its
    -- helicopter requirement so the soldiers still leave.
    AP.ScoopUnlocker.set_spitter_only_enabled(spitter_only_enabled)
    AP.ScoopUnlocker.set_kent_progression(type(slot_data) == "table" and slot_data.kent_progression or nil, slot_changed)
    AP.ScoopUnlocker.set_camera_item(type(slot_data) == "table" and slot_data.camera_item == true)
    AP.ScoopUnlocker.set_outtake_gate(restricted_item_mode_enabled, spitter_only_enabled)
    log("Spitter Only enabled=" .. tostring(spitter_only_enabled))

    -- Door Randomizer option
    local door_randomizer_enabled = (type(slot_data) == "table" and slot_data.door_randomizer == true)
    AP.DoorRandomizerEnabled = door_randomizer_enabled
    AP.ScoopUnlocker.set_door_randomizer_enabled(door_randomizer_enabled)
    log("Door Randomizer enabled=" .. tostring(door_randomizer_enabled))

    -- Apply door redirects if enabled
    if door_randomizer_enabled and AP.DoorRandomizer then
        local door_redirects = slot_data.door_redirects
        if door_redirects then
            AP.DoorRandomizer.set_redirects(door_redirects)
            log("Door randomization activated with " .. tostring(AP.DoorRandomizer.get_redirect_config_count()) .. " redirects")
        else
            AP.DoorRandomizer.clear_redirects()
            log("Door randomizer enabled but no redirects provided")
        end
    elseif AP.DoorRandomizer then
        AP.DoorRandomizer.clear_redirects()
    end

    -- Door Locks. Has to come after the redirects land, or the first rescan
    -- would judge every door by its vanilla destination.
    local door_locks_enabled = (type(slot_data) == "table" and slot_data.door_locks == true)
    AP.DoorLocksEnabled = door_locks_enabled
    if AP.DoorSceneLock then
        AP.DoorSceneLock.set_door_locks_enabled(door_locks_enabled,
            type(slot_data) == "table" and slot_data.area_graph or nil)
    end
    log("Door Locks enabled=" .. tostring(door_locks_enabled))

    -- Split Keys option. Door randomization grants every split key up front,
    -- so the locks still go on and simply open as those keys arrive.
    local split_keys_enabled = (type(slot_data) == "table" and slot_data.split_keys == true)
    AP.SplitKeysEnabled = split_keys_enabled
    if AP.DoorSceneLock then
        AP.DoorSceneLock.set_split_keys_enabled(split_keys_enabled)
        -- Setting the option locks every split door again, and a reconnect
        -- comes back through here mid-game: the server's item replay is all
        -- below last_item_index and the enter-game reapply does not run, so
        -- every key already held stayed listed but its door stayed shut. The
        -- received items are loaded at the top of this handler, so reopen
        -- their doors now.
        AP.effects.SplitKeyEffects.reapply()
    end
    AP.ScoopUnlocker.set_split_keys_enabled(split_keys_enabled)
    log("Split Keys enabled=" .. tostring(split_keys_enabled))

    -- Main Scoops In Any Order: the chain stops auto-advancing and the
    -- player picks the next main scoop from the Scoops window.
    local any_order_enabled = (type(slot_data) == "table"
        and slot_data.main_scoops_any_order == true)
    AP.MainScoopsAnyOrder = any_order_enabled
    AP.ScoopUnlocker.set_any_order_enabled(any_order_enabled)
    log("Main scoops in any order enabled=" .. tostring(any_order_enabled))

    -- Goal option
    local goal = (type(slot_data) == "table" and slot_data.goal) or 0
    AP.Goal = goal
    local goal_names = { [0] = "Ending S", [1] = "Ending A", [2] = "Savior",
                         [3] = "Zombie Genocider", [4] = "Psycho" }
    AP.GoalName = goal_names[goal] or tostring(goal)
    log("Goal: " .. AP.GoalName)

    -- Overtime suppressant gating. Ending S only, because that is the only
    -- goal whose seed carries the eight items -- and every Ending S seed,
    -- ScoopSanity or not, since the eight are what stops the run finishing
    -- the moment Ending A does.
    -- Gating is opt-in: with it off the module still sends the Overtime
    -- checks, it just holds nothing back.
    local overtime_gating = type(slot_data) == "table"
        and slot_data.overtime_progression_gating == true
    AP.OvertimeGatingEnabled = overtime_gating
    if AP.effects.OvertimeItemGate then
        AP.effects.OvertimeItemGate.set_enabled(goal == 0, false, overtime_gating)
    end

    -- Number of survivors (only meaningful when goal == 2, Savior)
    AP.NumberOfSurvivors = (type(slot_data) == "table" and tonumber(slot_data.number_of_survivors)) or 35
    if goal == 2 then
        log("Savior target: " .. tostring(AP.NumberOfSurvivors) .. " survivors")
    end

    -- Number of kills (only meaningful when goal == 4, Psycho)
    AP.NumberOfKills = (type(slot_data) == "table" and tonumber(slot_data.number_of_kills)) or 25
    AP.PsychoMode = goal == 4
    if AP.PsychoMode then
        log("Psycho target: " .. tostring(AP.NumberOfKills) .. " kills")
    end
    AP.ScoopUnlocker.set_psycho_mode(AP.PsychoMode)

    -- ScoopSanity option
    local scoop_sanity_enabled = (type(slot_data) == "table" and slot_data.scoop_sanity == true)
    -- Seeds up to 1.2.0 wrote special_forces_mode only inside slot_data.options.
    local sf_mode = 0
    if type(slot_data) == "table" then
        sf_mode = tonumber(slot_data.special_forces_mode)
            or (type(slot_data.options) == "table" and tonumber(slot_data.options.special_forces_mode))
            or 0
    end
    AP.effects.SpecialForces.set_mode(sf_mode)
    AP.ScoopSanityEnabled = scoop_sanity_enabled
    AP.ScoopUnlocker.set_scoop_sanity_enabled(scoop_sanity_enabled)
    log("ScoopSanity enabled=" .. tostring(scoop_sanity_enabled))

    -- Zombie Kill Tiers. Thresholds arrive per region; an empty table (or
    -- an older seed with no key) leaves the tracker dormant and unhooked.
    local kill_thresholds = (type(slot_data) == "table"
        and type(slot_data.zombie_kill_thresholds) == "table"
        and slot_data.zombie_kill_thresholds) or {}
    -- KillSanity: per-region caps, every kill up to the cap is a location.
    local kill_caps = (type(slot_data) == "table"
        and type(slot_data.kill_sanity) == "table"
        and slot_data.kill_sanity) or {}
    AP.KillTracker.configure(kill_thresholds, kill_caps)
    AP.ChallengeTracker.set_zombie_kill_cap(type(slot_data) == "table"
        and slot_data.kill_milestone_cap or nil)
    log("Zombie Kill Tiers: " .. tostring((type(slot_data) == "table"
        and slot_data.zombie_kill_tier) or "none"))
    if next(kill_caps) then
        local total = 0
        for _, cap in pairs(kill_caps) do total = total + (tonumber(cap) or 0) end
        log(string.format("KillSanity: %d kill location(s) across the areas", total))
    end

    -- Cult Limited option
    local cult_limited_enabled = (type(slot_data) == "table" and slot_data.cult_limited == true)
    AP.CultLimitedEnabled = cult_limited_enabled
    AP.ScoopUnlocker.set_cult_limited_enabled(cult_limited_enabled)
    log("Cult Limited enabled=" .. tostring(cult_limited_enabled))

    -- Goal mode for ScoopUnlocker -- used to fire flag 270 (Backup for Brad
    -- cutscene that opens EP shutters) on Meet-Jessie when goal is Savior.
    AP.ScoopUnlocker.set_goal_mode(goal)

    -- Set up ScoopUnlocker persistence and ordering
    AP.ScoopUnlocker.set_save_filename(slot, seed)
    AP.ScoopUnlocker.load_save()

    -- PlayerStats persistence (skills + stat deltas survive script reload)
    AP.effects.PlayerStats.set_save_filename(slot, seed)
    AP.effects.PlayerStats.load_save()
    -- Read slot-data progression mode if provided (default: replace)
    local prog_mode = (type(slot_data) == "table" and slot_data.vanilla_progression) or "replace"
    AP.effects.PlayerStats.set_progression_mode(prog_mode)

    -- Hostile-Survivor trap spawn-count range from slot data (default 1-3)
    local hs_min = (type(slot_data) == "table" and tonumber(slot_data.hostile_survivor_count_min)) or 1
    local hs_max = (type(slot_data) == "table" and tonumber(slot_data.hostile_survivor_count_max)) or 3
    AP.effects.HostileSurvivorTrap.set_spawn_count_range(hs_min, hs_max)

    -- Zombie difficulty options (Night Mode / Hardcore Zombies). The slot_data
    -- arrives with hardcore->night already auto-promoted (see fill_slot_data),
    -- so we just honor the two flags directly.
    local night_enabled = (type(slot_data) == "table" and slot_data.night_mode_enabled == true)
    local hardcore_enabled = (type(slot_data) == "table" and slot_data.hardcore_zombies_enabled == true)
    if AP.effects.ZombieEffects then
        if night_enabled then
            AP.effects.ZombieEffects.set_permanent_night(true)
        else
            AP.effects.ZombieEffects.set_permanent_night(false)
        end
        if hardcore_enabled then
            AP.effects.ZombieEffects.set_permanent_hardcore(true)
        else
            AP.effects.ZombieEffects.set_permanent_hardcore(false)
        end
        -- Spawn multiplier is independent of the two flags: it scales how many
        -- zombies each area asks for, rather than how they behave.
        local spawn_mult = (type(slot_data) == "table"
                            and tonumber(slot_data.zombie_spawn_multiplier)) or 1
        AP.effects.ZombieEffects.set_spawn_multiplier(spawn_mult)

        -- Night lighting rides Night Mode but only under ScoopSanity: without
        -- it the clock runs and the game cycles to night on its own. Opens
        -- after Meet Jessie, polled module-side.
        AP.effects.ZombieEffects.set_night_lighting(night_enabled,
            scoop_sanity_enabled)

        log(string.format("Zombie difficulty: night=%s hardcore=%s spawn=%sx "
            .. "lighting=%s", tostring(night_enabled),
            tostring(hardcore_enabled), tostring(spawn_mult),
            tostring(night_enabled and scoop_sanity_enabled)))
    end

    -- Car Keys: the drivable vehicles wait on their key. Independent of
    -- Restricted Item Mode, and the Humvee is not part of it -- that stays
    -- with OvertimeItemGate.
    if AP.effects.VehicleGate then
        AP.effects.VehicleGate.set_enabled(
            type(slot_data) == "table" and slot_data.car_keys == true)
    end

    -- Extra PP Stickers (custom stickers): off unless the slot asks.
    if AP.CustomStickers then
        AP.CustomStickers.setup(type(slot_data) == "table" and slot_data.extra_pp_stickers == true)
    end

    -- Camera Item: the shutter waits on the Camera. Off plays as vanilla.
    if AP.effects.CameraLock then
        AP.effects.CameraLock.setup(
            type(slot_data) == "table" and slot_data.camera_item == true)
    end

    -- Costume randomizer toggles (3 independent options):
    --   * random_starting_costume : one randomized outfit at session start
    --   * costume_chaos_mode      : re-randomize on every area transition
    --   * dlc_outfits_enabled     : expand Body pool to include DLC anchors (43..62)
    if AP.effects.CostumeRandomizer then
        local starting = (type(slot_data) == "table"
                          and slot_data.random_starting_costume == true)
        local chaos    = (type(slot_data) == "table"
                          and slot_data.costume_chaos_mode == true)
        local dlc      = (type(slot_data) == "table"
                          and slot_data.dlc_outfits_enabled == true)
        AP.effects.CostumeRandomizer.setup({
            starting_costume = starting,
            chaos_mode       = chaos,
            dlc_enabled      = dlc,
        })
        log(string.format("Costume randomizer: starting=%s chaos=%s dlc=%s",
            tostring(starting), tostring(chaos), tostring(dlc)))
    end

    -- Music Shuffle: cosmetic, seeded from seed + slot so a reconnect hears
    -- the same soundtrack. The table write itself happens on the frame.
    if AP.effects.MusicShuffle then
        AP.effects.MusicShuffle.setup(
            type(slot_data) == "table" and slot_data.music_shuffle == true, seed, slot)
    end

    -- PP-bonus AP location triggers. Slot data carries the per-entry mapping
    -- (msg_no -> location_name(s)) so this Lua module just walks the list,
    -- registers MsgEvents watchers, and fires AP_BRIDGE.check on each event.
    -- Disabled cleanly if pp_bonus_locations is off (trigger_data is empty).
    if AP.effects.AP_LocationTriggers then
        local trigger_data = (type(slot_data) == "table"
                              and slot_data.pp_bonus_trigger_data) or {}
        if AP.effects.PpBonusMatch then
            AP.effects.PpBonusMatch.setup(trigger_data, AP_BRIDGE)
        end
        AP.effects.AP_LocationTriggers.setup(trigger_data, AP_BRIDGE)
        log(string.format("PP-bonus location triggers: %d entries",
            type(trigger_data) == "table" and #trigger_data or 0))
    end

    -- Door-randomizer in-game overlay. Slot data carries a per-scene table
    -- of redirected destinations keyed by the vanilla destination name.
    -- The overlay shows whenever the player approaches a door whose
    -- destination has been redirected for this seed. Empty table when
    -- door_randomizer is off, in which case setup() disables cleanly.
    -- Under Door Locks a locked door raises no prompt at all, so the overlay
    -- also takes per-door positions and answers on proximity instead.
    if AP.effects.DoorPromptOverlay then
        local overlay = (type(slot_data) == "table"
                         and slot_data.door_overlay_data) or {}
        local anchors = (type(slot_data) == "table"
                         and slot_data.door_anchors) or {}
        AP.effects.DoorPromptOverlay.setup(overlay, anchors)
    end

    -- Re-apply time freeze if needed (ScoopSanity only -- handles mid-game reconnect
    -- where the Meet Jessie flag is already set but TimeGate lost its freeze state)
    if scoop_sanity_enabled and AP.ScoopUnlocker.is_time_frozen() then
        AP.TimeGate.enable()
        log("Restored time freeze after connect (ScoopSanity)")
    end

    if scoop_sanity_enabled then
        -- Apply randomized main scoop order from server
        local scoop_order = slot_data.scoop_order
        if scoop_order and type(scoop_order) == "table" and #scoop_order > 0 then
            AP.ScoopUnlocker.set_scoop_order(scoop_order)
            log("Scoop order set with " .. tostring(#scoop_order) .. " entries")
        elseif goal == 2 then
            -- Savior + ScoopSanity: main scoops are intentionally excluded.
            log("Savior+ScoopSanity: main scoops disabled, no scoop order expected")
        else
            log("WARNING: ScoopSanity enabled but no scoop_order in slot data")
        end
    end

    -- Save slot redirect (controlled via AP_REF.APSaveRedirect in connection window)
    if AP.SaveSlot and AP.SaveSlot.apply_for_slot and AP_BRIDGE.AP_REF.APSaveRedirect then
        log("Applying AP save redirect for slot")
        AP.SaveSlot.apply_for_slot(slot, seed)
    end

    -- (Bridge persistence — received items, completed checks, sticker save
    -- file — is initialized at the TOP of this handler, before any consumer.)

    AP.GameLog.config(AP_BRIDGE.AP_REF.APHost, slot_label, string.format(
        "goal %s, DeathLink %s, DamageLink %s, TrapLink %s, ScoopSanity %s",
        AP.GoalName, deathlink_enabled and "on" or "off",
        damage_link_enabled and "on" or "off", trap_link_enabled and "on" or "off",
        scoop_sanity_enabled and "on" or "off"))
    AP.GameLog.reset_watch()
    AP.GameLog.state()
end

--- The AP callback proper: capture the slot data and get off the client's
--- stack immediately. The restore runs from re.on_frame below.
AP_BRIDGE.AP_REF.on_slot_connected = function(slot_data)
    if prev_on_slot_connected then pcall(prev_on_slot_connected, slot_data) end
    -- Only bookkeeping here: the new slot's items and acks follow in the same
    -- burst, before run_slot_connect, and must not be judged by the old slot.
    local ok, err = pcall(function()
        local key = Shared.raw_name(AP_BRIDGE.AP_REF.APSlot or "unknown") .. "|" .. extract_seed(slot_data)
        if last_slot_key and last_slot_key ~= key then
            -- Kills not yet written belong to the slot being left: into its
            -- ledger now, before begin_slot_change closes it.
            for _, t in ipairs({ AP.HandKills, AP.VehicleKills }) do
                pcall(t.flush)
            end
            AP_BRIDGE.begin_slot_change()
        end
    end)
    if not ok then log("slot change: bridge reset failed: " .. tostring(err)) end
    pending_slot_connect = slot_data or {}
end

------------------------------------------------------------
-- Game Enter Detection
------------------------------------------------------------

local was_in_game = false
local pending_reapply = false
local new_game_checked = false

local function on_enter_game()
    log("Entered gameplay")
    AP.GameLog.reset_watch()
    pending_reapply = true
    new_game_checked = false
end

-- Connecting while already in game skips the enter-game edge, so ask for the
-- reapply directly or a mid-session connect restores nothing.
Activation.on_activate(function()
    pending_reapply = true
    new_game_checked = false
end)

local function try_reapply_if_ready()
    if not pending_reapply then return end
    if not AP.ItemSpawner.inventory_system_running() then return end

    -- Check for new game before reapplying (once per game entry, but only
    -- latch on a CONFIRMED answer -- is_new_game() returns nil while flag
    -- reads are still unreliable during the load window).
    if not new_game_checked then
        local ng = AP.ScoopUnlocker.is_new_game()
        if ng ~= nil then
            new_game_checked = true
            AP.GameLog.session_entered(ng == true)
            if ng then
                log("New game detected -- resetting side scoop progress")
                AP.ScoopUnlocker.reset_for_new_game()
                AP.EventTracker.reset_sent()
                AP.NpcTracker.reset_world("new game")
                -- "Turned hostile" is logged once per survivor per world.
                AP.effects.PsychoHostility.reset()
                -- The rescues SurvivorScoopCompletion remembers are the old
                -- world's too. Left in place, the reapply below completes
                -- every scoop whose roster was rescued last game, and A
                -- Strange Group completed that way starts the cult respawn:
                -- no Sean, no raincoat cutscene.
                AP.effects.SurvivorScoopCompletion.reset_world()
            end
        else
            return  -- retry next frame; don't reapply against unsettled flags
        end
    end

    log("Reapplying AP items")
    AP_BRIDGE.reapply_all_items()
    AP.ScoopUnlocker.reapply_unlocked_scoops()
    AP.effects.AreaKeyEffects.reapply()
    AP.effects.SplitKeyEffects.reapply()
    AP.effects.TimeLockEffects.reapply()
    AP.effects.SurvivorScoopCompletion.reapply()
    AP.effects.SaviorGoalEffects.reapply()
    AP.effects.PsychoGoalEffects.reapply()
    AP.effects.BookSkills.reapply()
    AP.effects.UnlockItemSpawns.reapply()
    -- After the grants, so the player's per-book off switches apply to the
    -- books this run just restored. Resets first, so a previous slot's
    -- choices cannot leak into this one.
    AP.effects.BookSkills.load_user_toggles()
    AP.effects.PlayerStats.reapply()

    -- ScoopSanity: restore indefinite time freeze if milestone was reached
    if AP.ScoopSanityEnabled and AP.ScoopUnlocker.is_time_frozen() then
        AP.TimeGate.enable()
        log("Restored time freeze from saved milestone (ScoopSanity)")
    end

    pending_reapply = false
    AP.GameLog.state()
end

------------------------------------------------------------
-- Main Frame Loop
------------------------------------------------------------

-- A module that throws here throws every frame, so this logs at ERROR and
-- leans on the Logger's consecutive-duplicate collapse to keep the identical
-- line from repeating 60x/second in the session file.
local function safe_on_frame(mod, name)
    if mod and type(mod.on_frame) == "function" then
        local ok, err = pcall(mod.on_frame)
        if not ok then log.error(name .. ".on_frame failed: " .. tostring(err)) end
    end
end

re.on_frame(function()
    -- The title overlay draws before the in-game gate below.
    safe_on_frame(AP.TitleCredits, "TitleCredits")

    -- Drain the deferred slot-connect FIRST, and deliberately above the
    -- isInGame gate: connecting normally happens at the title screen, so
    -- gating this would postpone the whole restore until the player loads in.
    if pending_slot_connect ~= nil then
        local slot_data = pending_slot_connect
        pending_slot_connect = nil
        local ok, err = pcall(run_slot_connect, slot_data)
        if not ok then
            log.error("slot-connect restore failed: " .. tostring(err))
        end
    end

    local ok_ig, now_in_game = pcall(AP.Scene.isInGame)
    if not ok_ig or not now_in_game then
        was_in_game = false
        return
    end

    -- No slot connected: vanilla. Nothing touches the game and nothing
    -- watches it, so a later connect cannot flush another save to the server.
    if not Activation.is_active() then
        -- The two exceptions: inert in a real vanilla run, and the only
        -- thing protecting an AP save loaded offline. Leave them outside.
        safe_on_frame(AP.effects.NpcSaveGuard, "NpcSaveGuard")
        safe_on_frame(AP.effects.PartyHudGuard, "PartyHudGuard")
        -- One more: a save redirect left by an earlier session (Reset
        -- Scripts, or a run that never connected) is cleaned here too.
        safe_on_frame(AP.SaveSlot, "SaveSlot")
        was_in_game = now_in_game
        return
    end

    -- Update all modules
    safe_on_frame(AP.GameLog,          "GameLog")
    safe_on_frame(AP.ItemSpawner,      "ItemSpawner")
    safe_on_frame(AP.ItemRestriction,  "ItemRestriction")
    safe_on_frame(AP.DoorSceneLock,    "DoorSceneLock")
    safe_on_frame(AP.DoorRandomizer,   "DoorRandomizer")
    safe_on_frame(AP.NpcCarryover,     "NpcCarryover")
    safe_on_frame(AP.effects.EscortVoice, "EscortVoice")
    safe_on_frame(AP.effects.EndingSequence, "EndingSequence")
    safe_on_frame(AP.effects.SpitterMode, "SpitterMode")
    safe_on_frame(AP.DamageLink,       "DamageLink")
    safe_on_frame(AP.KnockbackLink,    "KnockbackLink")
    safe_on_frame(AP.VehicleKills,     "VehicleKills")
    safe_on_frame(AP.HandKills,        "HandKills")
    safe_on_frame(AP.ItemSanity,       "ItemSanity")
    safe_on_frame(AP.ChallengeTracker, "ChallengeTracker")
    safe_on_frame(AP.LevelTracker,     "LevelTracker")
    safe_on_frame(AP.AchievementTracker, "AchievementTracker")
    safe_on_frame(AP.EventTracker,     "EventTracker")
    safe_on_frame(AP.NpcTracker,       "NpcTracker")
    safe_on_frame(AP.TimeGate,         "TimeGate")
    safe_on_frame(AP.DeathLink,        "DeathLink")
    safe_on_frame(AP.AP_BRIDGE,        "AP_BRIDGE")
    safe_on_frame(AP.PPStickerTracker, "PPStickerTracker")
    safe_on_frame(AP.CustomStickers,   "CustomStickers")
    safe_on_frame(AP.SaveSlot,         "SaveSlot")
    safe_on_frame(AP.SaveDiagnostics,  "SaveDiagnostics")
    safe_on_frame(AP.effects.BookGuards, "BookGuards")
    safe_on_frame(AP.effects.NpcSaveGuard, "NpcSaveGuard")
    safe_on_frame(AP.TrapBank, "TrapBank")
    safe_on_frame(AP.effects.NightTrap, "NightTrap")
    safe_on_frame(AP.effects.InventoryTraps, "InventoryTraps")
    safe_on_frame(AP.effects.KentChain, "KentChain")
    safe_on_frame(AP.effects.CarlitoStay, "CarlitoStay")
    safe_on_frame(AP.effects.LastResortMeeting, "LastResortMeeting")
    safe_on_frame(AP.effects.HideoutMeeting, "HideoutMeeting")
    safe_on_frame(AP.effects.CultZombieLayout, "CultZombieLayout")
    safe_on_frame(AP.effects.StoryItemLayouts, "StoryItemLayouts")
    safe_on_frame(AP.effects.PharmacyKey, "PharmacyKey")
    safe_on_frame(AP.effects.NorthPlazaBike, "NorthPlazaBike")
    safe_on_frame(AP.effects.SeonsWeaponCart, "SeonsWeaponCart")
    safe_on_frame(AP.effects.ConvictHumvee, "ConvictHumvee")
    safe_on_frame(AP.effects.PsychoHostility, "PsychoHostility")
    safe_on_frame(AP.effects.SpecialForces, "SpecialForces")
    safe_on_frame(AP.effects.MusicShuffle, "MusicShuffle")
    safe_on_frame(AP.effects.MusicLog, "MusicLog")
    safe_on_frame(AP.effects.InfinityDrain, "InfinityDrain")
    -- Re-arms the spawn multiplier when a new area's layout appears; the
    -- instantinateZombies pre-hook fires too early to catch it.
    safe_on_frame(AP.effects.ZombieEffects, "ZombieEffects")
    safe_on_frame(AP.effects.PartyHudGuard, "PartyHudGuard")

    -- Enter-game edge detection
    if now_in_game and not was_in_game then
        pcall(on_enter_game)
    end
    was_in_game = now_in_game

    try_reapply_if_ready()
end)

------------------------------------------------------------
-- Console Helpers
------------------------------------------------------------

_G.ap_spawn_item = function(item_no) AP.ItemSpawner.add_received_item(item_no, "Test Item", "Console") end
_G.lock_scene    = function(code) AP.DoorSceneLock.lock_scene(code) end
_G.unlock_scene  = function(code) AP.DoorSceneLock.unlock_scene(code) end
_G.list_rescued  = function()
    for id, _ in pairs(AP.NpcTracker.get_rescued_survivors()) do
        print("Rescued:", id, "game_id:", AP.NpcTracker.get_survivor_game_id(id))
    end
end
_G.death_link = function() AP.DeathLink.kill_player("manual") end
_G.freeze     = function() AP.TimeGate.enable() end
_G.cap        = function(code) AP.TimeGate.set_time_cap(code) end
_G.show_items = function() AP.GUI.show_window() end
_G.hide_items = function() AP.GUI.hide_window() end

log(string.format("Main script loaded (%d frame callbacks guarded).",
    require("DRAP/FrameGuard").wrapped_count()))

-- Get the whole startup block on disk now. If the game dies on the first
-- frames, this is the part of the log that explains why.
Logger.flush()
