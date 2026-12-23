# Beginner's Guide

If this is your first time playing the Dead Rising Deluxe Remaster AP, please read this guide from beginning to end! I've even included helpful pictures for visual reference. If you're truly pressed for time, just look at the pictures.

## Additional Tools

Before playing, please consider installing [Universal Tracker](https://github.com/FarisTheAncient/Archipelago/releases?q=Tracker) and/or the [PopTracker pack](https://github.com/RazgrizEast/dead-rising-poptracker-razgriz) made by Razgriz. Certain locations have logic for spawning items or are available in the opening earlier than one may expect. These tools, alongside the in-game AP Client, are helpful in knowing what you are able to do while playing. 

A minor note before beginning: the launcher for the AP is found in the game, not in the Archipelago Launcher program. This, alongside the AP Client, can be pulled up and hidden by pressing a key on your keyboard (Default: Insert Key)

## Win Conditions

In Ending A and Ending S, your objective is to complete 13 story missions, return to the Security Room via the Warehouse, complete Memories, and head to the Heliport. Ending S also requires you to complete the Overtime missions. The 13 missions you must complete are always the same:

1. Backup for Brad
2. A Temporary Agreement
3. Image in the Monitor
4. Rescue the Professor
5. Medicine Run
6. Professor's Past
7. Girl Hunting
8. A Promise to Isabela
9. Santa Cabeza
10. The Last Resort
11. Hideout
12. Jessie's Discovery
13. The Butcher

The Zombie Genocider and Psycho goals work differently again: you kill a set number of zombies, or a set number of survivors. The `goal` option lists all five goals.

Savior, on the other hand, only requires you to bring a certain number of survivors back to the Security Room. With ScoopSanity on, you can ignore the Main Scoops, as they are not checks then.

Please read the [Known Bugs](https://github.com/Str8UpWHITE64/DRAP/blob/main/Known%20Bugs.md) document should you encounter a bug with survivors unloading.

## What is *Restricted Items*?

*Restricted Items* (`restricted_item_mode`) is a setting in DRDR AP that prevents you from picking up an item until it has been sent to you. For example, if you are sent "Baseball Bat" then you are able to pick up Baseball Bats. If *Restricted Items* is disabled, then you have no restrictions on items you can interact with.

To see what items have been sent to you, check the in-game AP Client **Items** tab (explained further down).

## What is *ScoopSanity*?

*ScoopSanity* is a setting that freezes the in-game timer after the prologue mission "Get to the stairs!". By default, Main Missions are assigned in a random order and must be completed in that order. The `scoopsanity_order` option can use the story order instead, or let you start them in any order from the **Scoops** tab. Side Quests no longer need a specific time to activate. Most start as soon as you receive them, but some wait for another Scoop or an item. The **Scoops** tab marks those as deferred and says what they are waiting for.

If you do not play with ScoopSanity, the Main Scoops will have to be completed in order. You may have to start a new save file in order to reload certain Scoops that were previously locked. This is intentional behavior, and your AP progress and Main Scoop completion carries over between saves.

## What is *Door Randomizer*?

*Door Randomizer* changes how doors are linked together. The door from Wonderland Plaza to Food Court could instead take you to the door from Paradise Plaza to Warehouse, while the door from Food Court to Wonderland Plaza could take you to the door from North Plaza to Crislip's Home Saloon. You can generate a map of the linked doors in the **Doors** tab of the AP client, explained further down.


## Ignore the in-game Mission HUD

The in-game HUD does not always reflect what your current Scoop/Objective is. Only rely on the AP Client **Scoops** tab to know what comes next.

<img width="1404" height="579" alt="Ignore vs Listen" src="https://github.com/user-attachments/assets/342be872-e4fe-40d5-bc24-bfaba170431e" />

## AP Client Tabs meaning

The in-game AP Client has these tabs: **Items**, **Keys**, **Books**, **Scoops**, and **Doors**, plus a **Kills** tab when you play with zombie kill checks. **Keys** shows you the keys you have, and **Books** shows the skill books you have received. **Doors** creates an interactable .html file of the door links, which can be found in `steamapps\common\DEAD RISING DELUXE REMASTER\reframework\data`. The other tabs need a bit more thorough explanation.

## Understanding the AP Client **Scoops** tab

The in-game AP Client is powerful and informative, if not a little confusing at times. **Scoops** is the most important tab while playing, as it tells you what Scoops are available and the triggers for them. For Main Story:

- GREEN means you have the Scoop unlocked and it is your current Scoop (with Any Order, any Scoop you can do now)
- MINT (a light teal-green) means you have the Scoop unlocked, but it is waiting its turn
- BLUE means you have the Scoop unlocked, but you cannot reach it yet
- DARK GRAY means you do not have the Scoop unlocked
- GRAY means the Scoop is completed

Beneath the Main Story, you can see all other Side Quests you have currently available. These have slightly different color meanings:

- GRAY means completed
- GREEN means it's an active Side Quest, whether it is a survivor rescue or a Psychopath
- LIGHT BLUE means some of its survivors have been rescued and some are still out there
- DARK RED means it failed because everyone died
- MINT (a light teal-green) means you have this Side Quest, however it is deferred until the completion of the indicated Scoop, or until you receive the indicated item (with the Camera Item option on, Cut from the Same Cloth and Gun Shop Standoff wait for the Camera)

You are able to click "Done" on your Side Quests. DO NOT DO THIS unless the Scoop is bugged or otherwise not able to be completed. This does not send the corresponding checks; you will either need to have the Server Admin send you the check locations OR start a new save file and run to the mission to complete it. For more information, check out the [Known Bugs](https://github.com/Str8UpWHITE64/DRAP/blob/main/Known%20Bugs.md) document.

<img width="1292" height="948" alt="Scoops Tab" src="https://github.com/user-attachments/assets/b2206885-195a-45b5-8cc3-709d61f96ab7" />

## Understanding the AP Client **Items** tab

The **Items** tab represents two things: your ability to spawn items if you don't have *Restricted Items* enabled, and your ability to interact with items if you do have *Restricted Items* enabled. Let's say, for example, you are sent a Baseball Bat.

- If you do not have *Restricted Items* or *ItemSanity* enabled, you can select the item in the **Items** tab and then click "Spawn Selected" to spawn one item near you in your world (Note: please see the [Known Bugs](https://github.com/Str8UpWHITE64/DRAP/blob/main/Known%20Bugs.md) document before spawning items in your world)
- If you have *Restricted Items* enabled, you can now pick up the item if it already exists in the world. However, you can not spawn the item via the **Items** tab.

<img width="1292" height="972" alt="Items Tab" src="https://github.com/user-attachments/assets/85be7bd8-d8e0-43c0-a546-a1ffd46d7abd" />

## Early Keys

The first keys you obtain, besides Rooftop and Warehouse, are likely to be Paradise Plaza Key or Entrance Plaza Key. With ScoopSanity on, the normally welded door between Security Room and Entrance Plaza is unlocked. This means your early game progression may be through Entrance Plaza. It is possible you might not get to Paradise Plaza until much later in the game. This is intended behavior.

## Photographing PP stickers 86, 87, and 88 on the Leisure Park clocktower faces

You have to stand way further back than you'd think to be able to take those photo. It's fickle, in a similar way that photographing PP stickers 64, 65, 66, and 67 on the Space Rider are fickle.

## Despawning Survivors

Survivors in your party used to fail to respawn when you loaded a save. That has been fixed, but if you still see it, please read the [Known Bugs](https://github.com/Str8UpWHITE64/DRAP/blob/main/Known%20Bugs.md)  document to implement a workaround.

## If you encounter a glitch

Please head to the [Known Bugs](https://github.com/Str8UpWHITE64/DRAP/blob/main/Known%20Bugs.md) document to see if it's answered there before reporting the bug to the Discord.

## Recommended Settings

*This section is entirely the opinions of the author and does not reflect the playstyle of anyone else.*

DRDR can be an intimidating AP to play at first. The HUD isn't entirely clear on what to do and there's a fair amount of toggling you have to do between the in-game AP Client and the game itself. With that acknowledged, I would encourage true beginners of this AP to enable the following settings in their YAML to get a feeling for everything before customizing it to their liking.

- scoop_sanity: Enabled
- pp_bonus_locations: Enabled
- restricted_item_mode: Disabled
- cult_limited: Enabled
- start_inventory_from_pool: Rooftop Key: 1, Warehouse Key: 1
- start_hints: Paradise Plaza Key, Entrance Plaza Key, Al Fresca Plaza Key, Leisure Park Key, Maintenance Tunnel Key, Maintenance Tunnel Access Key
- exclude_locations: Tour Guide - Escort 8 survivors at once, The Grateful Eight - Escort 8 female survivors at once, Census Taker - Photograph 30 survivors, Social Butterfly - Encounter 50 survivors, Pied Piper - Get 48 survivors to join, Saint - Rescue 48 survivors, Punisher - Defeat 10 psychopaths, Mad House - Photograph 8 psychopaths, PP Photo VII - Photograph 70 PP Stickers, PP Photo VIII - Photograph 80 PP Stickers, PP Photo IX - Photograph 90 PP Stickers, PP Collector - Photograph 100 PP Stickers, Clothes Horse - Change into every costume
