-- DRAP/WeaponGuard.lua
-- Keeps the game from crashing when a character loses their weapon mid-swing.
--
-- Equipment.updateActiveAttack copies the attack's parameter index onto the
-- held item whenever UpdateItemAttackParamIndexByTrack is set, without checking
-- that an item is still held. AttackActionStart sets that flag;
-- unequipCurrentEquipItem clears the item and leaves the flag on. If the weapon
-- goes while the swing is still playing, the write lands on a null item and the
-- game dies (DRDR.exe+F15A86). Frank, survivors and psychopaths share the class.
--
-- Clearing the flag makes the rest of the swing take the path the game already
-- uses for attacks without an item. updateActiveAttack only runs during an
-- attack, and its native address is unique (not a folded stub).

local Shared = require("DRAP/Shared")
local Activation = require("DRAP/Activation")

local M = Shared.create_module("WeaponGuard")

local EQUIPMENT_T = "app.solid.survivor.Equipment"
local ITEM_FIELD = "<CurrentEquipedItem>k__BackingField"
local FLAG_FIELD = "UpdateItemAttackParamIndexByTrack"

local installed = false
local saved = 0        -- crashes headed off this session
local reported = 0

--- Clear the flag on an Equipment that has no item. Runs inside the game's
--- call, so it only touches fields. Dormant until a slot connects, like the
--- rest of the mod. True when it had to step in.
function M.check(equipment)
    if not equipment or not Activation.is_active() then return false end
    if equipment:get_field(FLAG_FIELD) ~= true then return false end
    if equipment:get_field(ITEM_FIELD) ~= nil then return false end
    equipment:set_field(FLAG_FIELD, false)
    saved = saved + 1
    return true
end

function M.install()
    if installed then return true end
    local td = sdk.find_type_definition(EQUIPMENT_T)
    local method
    for _, m in ipairs(td and td:get_methods() or {}) do
        if m:get_name():find("^updateActiveAttack") then method = m break end
    end
    if not method then
        M.log.warn("updateActiveAttack not found -- no weapon guard")
        return false
    end
    local ok, err = pcall(sdk.hook, method, function(args)
        pcall(function() M.check(sdk.to_managed_object(args[2])) end)
    end, nil)
    installed = ok
    if ok then
        M.log("weapon guard on")
    else
        M.log.warn("could not hook updateActiveAttack: " .. tostring(err))
    end
    return ok
end

function M.status() return { installed = installed, saved = saved } end

re.on_frame(function()
    if saved == reported then return end
    M.log(string.format("a weapon was lost mid-swing: crash avoided (%d this session)", saved))
    reported = saved
end)

M.install()

return M
