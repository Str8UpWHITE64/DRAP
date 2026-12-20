-- Location names that changed, new name -> the name a seed generated
-- before the change uses for the same ID. The mod finds checks by name in
-- the seed's own data, so without this an older seed could not find a
-- renamed check and it would never be sent.

local M = {}

M.OLD = {
    ["Defeat Kent on day 3"] = "Kill Kent on day 3",
    ["Defeat Roger and Jack (and Thomas if you want) and chat with Wayne"] = "Kill Roger and Jack (and Thomas if you want) and chat with Wayne",
    ["Defeat the convicts"] = "Kill the convicts",
    ["Defeat Adam"] = "Kill Adam",
    ["Defeat Jo"] = "Kill Jo",
    ["Mall Worker - Find the secret passageway"] = "Find Greg's secret passage",
    ["Defeat Cletus"] = "Kill Cletus",
    ["Defeat Cliff"] = "Kill Cliff",
    ["Defeat Sean"] = "Kill Sean",
    ["Level Max - Reach level 50"] = "Reach max level",
    ["Road Rage - Kill 500 zombies with vehicles"] = "Kill 500 zombies by vehicle",
    ["Road Warrior - Kill 1,000 zombies with vehicles"] = "Kill 1000 zombies by vehicle",
    ["Quarter Marathon Runner - Cover a distance of 6.55 miles"] = "Walk a quarter marathon",
    ["Sharp Dresser - Change into 5 different costumes"] = "Change into 5 new outfits",
    ["Clothes Horse - Change into every costume"] = "Change into 46 new outfits",
    ["Meet and Greet - Encounter 10 survivors"] = "Encounter 10 survivors",
    ["Social Butterfly - Encounter 50 survivors"] = "Encounter 50 survivors",
    ["Pied Piper - Get 48 survivors to join"] = "Get 48 survivors to join",
    ["Zombie Hunter - Kill 1,000 zombies"] = "Kill 1000 zombies",
    ["Zombie Slayer - Kill 2,000 zombies"] = "Kill 2000 zombies",
    ["Zombie Exterminator - Kill 5,000 zombies"] = "Kill 5000 zombies",
    ["Zombie Killer - Kill 10,000 zombies"] = "Kill 10000 zombies",
    ["Legendary Soldier - Defeat 10 Special Forces"] = "Kill 10 Special Forces",
    ["Taking Aim - Fire 30 bullets"] = "Fire 30 bullets",
    ["Bullet Point - Fire 300 bullets"] = "Fire 300 bullets",
    ["Zombie Road - Ride zombies for 33 feet"] = "Ride zombies for 50 feet",
    ["Self Defense - Defeat a psychopath"] = "Kill 1 psychopath",
    ["Peace Keeper - Defeat 5 psychopaths"] = "Kill 8 psychopaths",
    ["Not Interested - Defeat at least 50 cultists"] = "Kill 50 cultists",
    ["Raining Zombies - Knock aside 10 zombies with a parasol"] = "Hit 10 zombies with a parasol",
    ["Rampage - Defeat 100 enemies with a rocket launcher"] = "Kill 100 zombies with an RPG",
    ["Portraiture - Photograph 10 survivors"] = "Photograph 10 survivors",
    ["Census Taker - Photograph 30 survivors"] = "Photograph 30 survivors",
    ["Mad House - Photograph 8 psychopaths"] = "Photograph 8 psychopaths",
    ["PP Photo - Photograph 10 PP Stickers"] = "Photograph 10 PP Stickers",
    ["PP Photo II - Photograph 20 PP Stickers"] = "Photograph 20 PP Stickers",
    ["PP Photo III - Photograph 30 PP Stickers"] = "Photograph 30 PP Stickers",
    ["PP Photo IV - Photograph 40 PP Stickers"] = "Photograph 40 PP Stickers",
    ["PP Photo V - Photograph 50 PP Stickers"] = "Photograph 50 PP Stickers",
    ["PP Photo VI - Photograph 60 PP Stickers"] = "Photograph 60 PP Stickers",
    ["PP Photo VII - Photograph 70 PP Stickers"] = "Photograph 70 PP Stickers",
    ["PP Photo VIII - Photograph 80 PP Stickers"] = "Photograph 80 PP Stickers",
    ["PP Photo IX - Photograph 90 PP Stickers"] = "Photograph 90 PP Stickers",
    ["PP Collector - Photograph 100 PP Stickers"] = "Photograph all PP Stickers",
    ["Tour Guide - Escort 8 survivors at once"] = "Escort 8 survivors at once",
    ["The Grateful Eight - Escort 8 female survivors at once"] = "Frank the pimp",
    ["Good Samaritan - Rescue 5 survivors"] = "Rescue 5 survivors",
    ["Humanist - Rescue 10 survivors"] = "Rescue 10 survivors",
    ["Lifeguard - Rescue 15 survivors"] = "Rescue 15 survivors",
    ["Rescuer - Rescue 20 survivors"] = "Rescue 20 survivors",
    ["Protector - Rescue 25 survivors"] = "Rescue 25 survivors",
    ["Hero - Rescue 30 survivors"] = "Rescue 30 survivors",
    ["Guardian - Rescue 35 survivors"] = "Rescue 35 survivors",
    ["Guardian Angel - Rescue 40 survivors"] = "Rescue 40 survivors",
    ["Shepherd - Rescue 45 survivors"] = "Rescue 45 survivors",
    ["Saint - Rescue 48 survivors"] = "Rescue 48 survivors",
    ["The Artiste - Score 10,000 PP in one photo"] = "Get 10000 PP in one photo",
    ["Group Photo - Get 50 targets in one photo"] = "Get 50 targets in one photo",
    ["Freefall - Drop from 16 feet"] = "Fall from a high height",
    ["Strike! - Bowl over 5 zombies with one ball"] = "Bowl over 5 zombies",
    ["Stunt Rider - Jump a vehicle 33 feet"] = "Jump a vehicle 50 feet",
    ["Nice Shot! - Hit a golf ball 100 meters"] = "Hit a golf ball 100 feet",
    ["Welcome to Hell - Visit the Willamette Parkview Mall"] = "Welcome to Hell",
    ["Photojournalist - Take your first photograph"] = "Photojournalist",
    ["PP Collector II - Photograph 200 PP Stickers"] = "Photograph 100 PP Stickers",
    ["PP Photo XI - Photograph 110 PP Stickers"] = "Photograph 110 PP Stickers",
    ["PP Photo XII - Photograph 120 PP Stickers"] = "Photograph 120 PP Stickers",
    ["PP Photo XIII - Photograph 130 PP Stickers"] = "Photograph 130 PP Stickers",
    ["PP Photo XIV - Photograph 140 PP Stickers"] = "Photograph 140 PP Stickers",
    ["PP Photo XV - Photograph 150 PP Stickers"] = "Photograph 150 PP Stickers",
    ["PP Photo XVI - Photograph 160 PP Stickers"] = "Photograph 160 PP Stickers",
    ["PP Photo XVII - Photograph 170 PP Stickers"] = "Photograph 170 PP Stickers",
    ["PP Photo XVIII - Photograph 180 PP Stickers"] = "Photograph 180 PP Stickers",
    ["PP Photo XIX - Photograph 190 PP Stickers"] = "Photograph 190 PP Stickers",
    ["Pied Piper - Get 47 survivors to join"] = "Get 47 survivors to join",
    ["Open Gate 1 in the Clock Tower Tunnel"] = "Open Gate 1",
    ["Open Gate 2 in the Clock Tower Tunnel"] = "Open Gate 2",
    ["Pick up Book [Fashion Magazine]"] = "Pick up Book [Fashion]",
    ["Pick up Book [Gunslinger]"] = "Pick up Book [Firearms]",
    ["Pick up Book [DIY Fireworks]"] = "Pick up Book [Firework]",
    ["Pick up Book [Photo Op]"] = "Pick up Book [Focus]",
    ["Pick up Book [Hypnotism Tips]"] = "Pick up Book [Hypnosis]",
    ["Pick up Book [Martial Master]"] = "Pick up Book [Martial Arts]",
    ["Pick up Book [Pitcher Almanac]"] = "Pick up Book [Monster Pitcher]",
    ["Pick up Book [Recycling]"] = "Pick up Book [Recycle]",
    ["Pick up Book [Toy Modding]"] = "Pick up Book [Toy]",
    ["Pick up Fire Axe"] = "Pick up Fire Ax",
    ["Pick up Heavy Machine Gun"] = "Pick up Heavy Machinegun",
    ["Pick up Juice [Fleetfoot]"] = "Pick up Juice [Quickstep]",
    ["Pick up Machine Gun"] = "Pick up Machinegun",
    ["Pick up Pick Axe"] = "Pick up Pickaxe",
}

M.NEW = {}
for new_name, old_name in pairs(M.OLD) do M.NEW[old_name] = new_name end

-- Item names that changed, new name -> the name a seed generated before the
-- change uses for the same ID. Items arrive by name from the server, so an
-- older seed's items are renamed to the current name before they are handled
-- or stored.
M.ITEM_OLD = {
    ["Book [Fashion Magazine]"] = "Book [Fashion]",
    ["Book [Gunslinger]"] = "Book [Firearms]",
    ["Book [DIY Fireworks]"] = "Book [Firework]",
    ["Book [Blender Manual]"] = "Book [Blender]",
    ["Book [Photo Op]"] = "Book [Focus]",
    ["Book [Hypnotism Tips]"] = "Book [Hypnosis]",
    ["Book [Martial Master]"] = "Book [Martial Arts]",
    ["Book [Pitcher Almanac]"] = "Book [Monster Pitcher]",
    ["Book [Recycling]"] = "Book [Recycle]",
    ["Book [Toy Modding]"] = "Book [Toy]",
    ["Fire Axe"] = "Fire Ax",
    ["Heavy Machine Gun"] = "Heavy Machinegun",
    ["Juice [Fleetfoot]"] = "Juice [Quickstep]",
    ["Machine Gun"] = "Machinegun",
    ["Pick Axe"] = "Pickaxe",
}

M.ITEM_NEW = {}
for new_name, old_name in pairs(M.ITEM_OLD) do M.ITEM_NEW[old_name] = new_name end

--- The current item name for a name an older seed uses; any other name as is.
function M.current_item_name(name)
    return M.ITEM_NEW[name] or name
end

--- The name an older seed uses for a current item name, or nil.
function M.old_item_name(name)
    return M.ITEM_OLD[name]
end

-- The two PP Collector checks swapped places in seeds made with Extra PP
-- Stickers on. There the old mod sent "Photograph 100 PP Stickers" at 100
-- and "Photograph all PP Stickers" at 200; with it off, "Photograph all PP
-- Stickers" was the one at 100. M.OLD above holds the Extra-off pairing.
local PP100, PP200 = "PP Collector - Photograph 100 PP Stickers", "PP Collector II - Photograph 200 PP Stickers"
local OLD_ALL, OLD_100 = "Photograph all PP Stickers", "Photograph 100 PP Stickers"
local extra_pp = false

--- Set from the seed's slot data before any check is resolved.
function M.set_extra_pp(on)
    extra_pp = on == true
end

--- The name an older seed uses for a current check name, or nil.
function M.old_name(name)
    if extra_pp then
        if name == PP100 then return OLD_100 end
        if name == PP200 then return OLD_ALL end
    end
    return M.OLD[name]
end

--- The current name for a name an older seed uses, or nil.
function M.new_name(name)
    if extra_pp then
        if name == OLD_100 then return PP100 end
        if name == OLD_ALL then return PP200 end
    end
    return M.NEW[name]
end

return M
