"""Access rules for Dead Rising Deluxe Remaster.

Split out of __init__.py, which had grown to the point where the rules were
most of the file. This holds set_rules and the tables only the rules consult;
__init__ imports back the handful its other methods still read.
"""
import dataclasses
import re
from typing import Any, List

from BaseClasses import Location, LocationProgressType
from worlds.generic.Rules import add_item_rule

from rule_builder.rules import (
    And, CanReachLocation, CanReachRegion, Has, HasAll, NestedRule, Or, Rule,
    True_,
)

from .DoorRandomization import AREA_NAMES, EMBEDDED_DOOR_DATA
from .Locations import (DRLocationCategory, location_tables, milestone_name,
                        ZOMBIE_KILL_REGION_OF, ZOMBIE_KILL_TIERS, SURVIVOR_MILESTONES,
                        kill_sanity_location_name, ITEM_SANITY_REGIONS,
                        ITEM_SANITY_REQUIRES_LOCATIONS, ITEM_SANITY_REQUIRES_ITEMS)
from .shared_data import (
    AREA_KEY_NAMES, AP_TRIGGER_LOCATIONS,
    SCOOP_COMPLETION_MAP, SCOOP_EVENTS, SCOOP_REGION_REQUIREMENTS,
    SCOOP_SPLIT_KEY_DOORS as SPLIT_KEY_SCOOP_DOORS,
)
from .Items import (KENT_DAYS, PROGRESSIVE_KENT, kent_is_progressive, item_sanity_items_needed,
                    item_sanity_overtime_only, item_sanity_blender_only, item_sanity_layout_off,
                    blender_item_logic, ITEM_SANITY_BLENDED, ITEM_SANITY_BLENDED_NO_BOOK,
                    ITEM_SANITY_BLENDED_HELD, ITEM_SANITY_BLENDED_MADE, ITEM_SANITY_BLENDER_REGIONS)


# Level requirements for each main scoop position (0-indexed) in the shuffled order.
# Scoops at higher positions require higher levels, spreading them across spheres.
# Uses the same level thresholds as LEVEL_SPHERE_GATES.
SCOOP_POSITION_LEVEL_GATES = [
    None,  # Position 0: no level gate (accessible ASAP)
    None,  # Position 1: no level gate
    7,     # Position 2: Warehouse sphere
    10,    # Position 3: Paradise Plaza sphere
    12,    # Position 4: Leisure Park sphere
    15,    # Position 5: Food Court sphere
    16,    # Position 6: Al Fresca Plaza sphere
    17,    # Position 7: Wonderland Plaza sphere
    18,    # Position 8: North Plaza sphere
    20,    # Position 9: Entrance Plaza sphere
    20,    # Position 10: Entrance Plaza sphere
    22,    # Position 11: Maintenance Tunnel sphere
    22,    # Position 12: Maintenance Tunnel sphere
]

# Survivor scoop item names (ScoopSanity: player must receive these to spawn NPCs)
SURVIVOR_SCOOP_NAMES = [
    "Barricade Pair", "A Mother's Lament", "Japanese Tourists",
    "Shadow of the North Plaza", "Lovers", "The Coward",
    "Twin Sisters", "Restaurant Man", "Hanging by a Thread",
    "Antique Lover", "The Woman Who Didn't Make it", "Dressed for Action",
    "Gun Shop Standoff", "The Drunkard", "A Sick Man",
    "The Woman Left Behind", "A Woman in Despair",
]

# Psychopath scoop item names (ScoopSanity: player must receive these to spawn bosses)
PSYCHOPATH_SCOOP_NAMES = [
    "Cut from the Same Cloth", "Photo Challenge", "Photographer's Pride",
    "Cletus", "The Convicts", "Out of Control",
    "The Hatchet Man", "Above the Law", "A Strange Group",
    "Long Haired Punk", "Mark of the Sniper", "The Cult",
]

# Survivor counts per scoop: (total_survivors, female_survivors)
# Used by ScoopSanity logic for "Tour Guide - Escort 8 survivors at once" and "The Grateful Eight - Escort 8 female survivors at once"
# Excludes Kent chain (Tad requires 3 scoops) and free survivors (Bill, Jeff, Natalie)
SCOOP_SURVIVOR_COUNTS = {
    # Survivor scoops
    "Barricade Pair": (2, 0),               # Aaron Swoop (M), Burt Thompson (M)
    "A Mother's Lament": (1, 1),            # Leah Stein (F)
    "Japanese Tourists": (2, 0),            # Yuu Tanaka (M), Shinji Kitano (M)
    "Shadow of the North Plaza": (1, 0),    # David Bailey (M)
    "Lovers": (2, 1),                       # Tonya Waters (F), Ross Folk (M)
    "The Coward": (1, 0),                   # Gordon Stalworth (M)
    "Twin Sisters": (2, 2),                 # Heather Tompkins (F), Pamela Tompkins (F)
    "Restaurant Man": (1, 0),               # Ronald Shiner (M)
    "Hanging by a Thread": (2, 1),          # Sally Mills (F), Nick Evans (M)
    "Antique Lover": (1, 0),                # Floyd Sanders (M)
    "The Woman Who Didn't Make it": (2, 2), # Jolie Wu (F), Rachel Decker (F)
    "Dressed for Action": (1, 0),           # Kindell Johnson (M)
    "Gun Shop Standoff": (3, 1),            # Brett Styles (M), Jonathan Picardson (M), Alyssa Laurent (F)
    "The Drunkard": (1, 0),                 # Gil Jiminez (M)
    "A Sick Man": (1, 0),                   # Leroy McKenna (M)
    "The Woman Left Behind": (1, 1),        # Susan Walsh (F)
    "A Woman in Despair": (1, 1),           # Simone Ravendark (F)
    # Psychopath scoops that unlock survivors
    "Above the Law": (4, 4),                # Kay Nelson (F), Lilly Deacon (F), Kelly Carpenter (F), Janet Star (F)
    "The Hatchet Man": (3, 1),              # Josh Manning (M), Barbara Patterson (F), Rich Atkins (M)
    "Long Haired Punk": (3, 2),             # Mindy Baker (F), Debbie Willet (F), Paul Carson (M)
    "A Strange Group": (5, 3),              # Beth Shrake (F), Michelle Feltz (F), Nathan Crabbe (M), Ray Mathison (M), Cheryl Jones (F)
    "The Cult": (1, 1),                     # Jennifer Gorman (F)
    "Mark of the Sniper": (1, 0),           # Wayne Blackwell (M)
    "Out of Control": (1, 0),               # Greg Simpson (M)
    "The Convicts": (1, 1),                 # Sophie Richard (F)
}

# The same survivors by name, with the women flagged. The two escort
# challenges count these through their own rescue checks, so a survivor only
# counts when they can actually be recruited, not merely when their scoop is in hand.
SCOOP_SURVIVORS = {
    "Barricade Pair": (("Aaron Swoop", False), ("Burt Thompson", False)),
    "A Mother's Lament": (("Leah Stein", True),),
    "Japanese Tourists": (("Yuu Tanaka", False), ("Shinji Kitano", False)),
    "Shadow of the North Plaza": (("David Bailey", False),),
    "Lovers": (("Tonya Waters", True), ("Ross Folk", False)),
    "The Coward": (("Gordon Stalworth", False),),
    "Twin Sisters": (("Heather Tompkins", True), ("Pamela Tompkins", True)),
    "Restaurant Man": (("Ronald Shiner", False),),
    "Hanging by a Thread": (("Sally Mills", True), ("Nick Evans", False)),
    "Antique Lover": (("Floyd Sanders", False),),
    "The Woman Who Didn't Make it": (("Jolie Wu", True), ("Rachel Decker", True)),
    "Dressed for Action": (("Kindell Johnson", False),),
    "Gun Shop Standoff": (("Brett Styles", False), ("Jonathan Picardson", False), ("Alyssa Laurent", True)),
    "The Drunkard": (("Gil Jiminez", False),),
    "A Sick Man": (("Leroy McKenna", False),),
    "The Woman Left Behind": (("Susan Walsh", True),),
    "A Woman in Despair": (("Simone Ravendark", True),),
    "Above the Law": (("Kay Nelson", True), ("Lilly Deacon", True), ("Kelly Carpenter", True), ("Janet Star", True)),
    "The Hatchet Man": (("Josh Manning", False), ("Barbara Patterson", True), ("Rich Atkins", False)),
    "Long Haired Punk": (("Mindy Baker", True), ("Debbie Willet", True), ("Paul Carson", False)),
    "A Strange Group": (("Beth Shrake", True), ("Michelle Feltz", True), ("Nathan Crabbe", False), ("Ray Mathison", False), ("Cheryl Jones", True)),
    "The Cult": (("Jennifer Gorman", True),),
    "Mark of the Sniper": (("Wayne Blackwell", False),),
    "Out of Control": (("Greg Simpson", False),),
    "The Convicts": (("Sophie Richard", True),),
}

# How much of the mall has to be open before a kill threshold counts, in the
# same currency as the level gates below. 25 rather than 26 at the top: 26 is
# every region, and a region of slack keeps an awkward key placement from
# making a check unreachable.
KILL_POINT_GATES = {
    250: 10, 500: 13, 1000: 17, 2000: 22,
    5000: 23, 10000: 24, 15000: 25, 20000: 25, 27594: 25,
}

# The threshold at which an area starts wanting a weapon, and the one at which
# it also wants the Queen.
KILL_WEAPON_FROM = 500
KILL_QUEEN_FROM = 2000

# Car Keys only: the two areas with drivable vehicles want a key for one that
# is actually parked there once the counts get high. The thresholds differ
# because the areas do -- Leisure Park tops out at 10000 and the Tunnel at
# 27594, so the Tunnel can afford to start later.
#
# Only vehicles available on arrival belong here. The convicts' Humvee
# has a separate rule in _car_in because it requires winning the fight.
KILL_CAR_FROM = {
    "Leisure Park": 1000,
    "Maintenance Tunnel": 2000,
}
KILL_CAR_KEYS = {
    "Leisure Park": ("Sports Car Key", "Motorcycle Key"),
    "Maintenance Tunnel": ("Sedan Key", "Truck Key"),
}

# Where an SMG can actually be picked up, confirmed in game. Leisure Park has
# none, so naming the item there on its own would ask for something the area
# cannot supply -- it has to be carried in from one of these.
SMG_AREAS = ("Al Fresca Plaza", "Entrance Plaza", "Paradise Plaza",
             "Food Court", "Maintenance Tunnel")


def _plate_gun_access(world):
    """Access to a gun, for the Food Court wall plates (same shape as the
    Special Forces helicopter's). Restricted Items needs the gun item and a
    place it spawns; otherwise guns lie around the mall, or arrive as items."""
    _pistol = ("Paradise Plaza", "Al Fresca Plaza", "Wonderland Plaza", "North Plaza")
    _sniper = ("North Plaza",)
    _smg = ("Al Fresca Plaza", "Entrance Plaza", "Paradise Plaza", "Food Court")
    if world.options.restricted_item_mode:
        return Or(
            And(Has("Handgun"), Or(*[CanReachRegion(r) for r in _pistol])),
            And(Has("Sniper Rifle"), Or(*[CanReachRegion(r) for r in _sniper])),
            And(Has("Submachine Gun"), Or(*[CanReachRegion(r) for r in _smg])),
        )
    return Or(
        Or(*[CanReachRegion(r) for r in sorted(set(_pistol + _sniper + _smg))]),
        Or(*[Has(g) for g in ("Handgun", "Sniper Rifle", "Submachine Gun")]),
    )


def _smg_from_elsewhere():
    """SMG plus any one area that stocks one, as separate alternatives.

    Alternatives are ORed and the entries within one are ANDed, so this reads
    as: have the SMG, and be able to reach somewhere it spawns.
    """
    return [["Submachine Gun", "region:" + area] for area in SMG_AREAS]


# Restricted Items only: something to kill with. Everywhere else these are on
# the floor for the taking, so the points above carry those seeds instead.
#
# Each area lists alternatives; an alternative is everything that must hold at
# once. A "loc:" entry is a location to reach, a "region:" entry an area to
# reach, anything else is an item.
KILL_WEAPONS = {
    "Paradise Plaza":        [["Katana"], ["Submachine Gun"],
                              ["Hunting Knife"], ["Handgun"]],
    # No Katana in Al Fresca, so the Sledgehammer stands in. It had to join
    # specialty_items first: those are what get the progression
    # classification here, and Has() sees nothing else.
    "Al Fresca Plaza":       [["Sledgehammer"], ["Submachine Gun"],
                              ["Hunting Knife"], ["Handgun"]],
    "Entrance Plaza":        [["Submachine Gun"], ["Hunting Knife"], ["Katana"]],
    "Food Court":            [["Submachine Gun"]],
    "Wonderland Plaza":      [["Hunting Knife"], ["Handgun"],
                              ["loc:Defeat Adam", "Small Chainsaw"]],
    "North Plaza":           [["Katana"], ["Hunting Knife"], ["Shotgun"],
                              ["Handgun"]],
    # Leisure Park has no SMG of its own, so it needs the item AND somewhere
    # that stocks one. See SMG_AREAS. The Tunnel has one, so it just needs the
    # item. From 1000 and 2000 respectively both also want a car key -- that is
    # KILL_CAR_FROM below, stacked on top of this rather than replacing it.
    "Leisure Park":          _smg_from_elsewhere(),
    "Maintenance Tunnel":    [["Submachine Gun"]],
    "Seon's Food and Stuff": [["Hunting Knife", "Queen"]],
    "Crislip's Home Saloon": [["Fire Axe", "Queen"],
                              ["loc:Defeat Cliff", "Machete"]],
    "Colby's Movieland":     [["Baseball Bat", "Queen"],
                              ["Nightstick", "Queen"]],
    # The Warehouse stocks a Hunting Knife and a Nightstick but no handgun,
    # so it takes either with the Queen on top, as the other small areas do.
    "Warehouse":             [["Hunting Knife", "Queen"],
                              ["Nightstick", "Queen"]],
}


def _kill_weapon_rule(region):
    """The weapon half of a kill rule, as an Or over the area's alternatives."""
    alternatives = []
    for spec in KILL_WEAPONS.get(region, []):
        parts = []
        for name in spec:
            if name.startswith("loc:"):
                parts.append(CanReachLocation(name[4:]))
            elif name.startswith("region:"):
                parts.append(CanReachRegion(name[7:]))
            else:
                parts.append(Has(name))
        alternatives.append(parts[0] if len(parts) == 1 else And(*parts))
    if not alternatives:
        return None
    return alternatives[0] if len(alternatives) == 1 else Or(*alternatives)


# Determines the value of the region towards levels
# The Security Room is worth nothing. It is open right after the intro, and
# the only PP before the Rooftop Key is the opening's, so a point there put
# levels 2-6 in logic for a player who would have to replay the intro to
# get them. The first point is the Rooftop's: the 10,000 PP sticker photo
# and Jeff and Natalie pay for that tier (under Psycho, killing them does).
# The second belongs to the Warehouse, not the Rooftop. Both are reached at
# the same moment, but the Warehouse has zombies to level on and the Rooftop
# has none -- so logic used to consider levels 7-9 reachable from a roof with
# nothing to kill. Under Psycho, where the 10,000 PP rooftop photo is gone as
# well, that left the early spheres short of any PP at all.
REGION_LEVEL_VALUES = {
    "Rooftop": 1,
    "Warehouse": 1,
    "Paradise Plaza": 3,
    "Entrance Plaza": 2,
    "Leisure Park": 3,
    "Al Fresca Plaza": 2,
    "Food Court": 2,
    "Wonderland Plaza": 3,
    "North Plaza": 2,
    "Maintenance Tunnel": 4,
    "Seon's Food and Stuff": 1,
    "Crislip's Home Saloon": 1,
    "Colby's Movieland": 1,
}

# Region points each "Reach Level N" needs: (first level, last level, points).
LEVEL_POINT_TIERS = (
    (2, 6, 1), (7, 9, 2), (10, 11, 4), (12, 12, 5), (13, 15, 7), (16, 18, 10),
    (19, 21, 13), (22, 25, 17), (26, 30, 22), (31, 40, 23), (41, 50, 25),
)
LEVEL_POINTS = {level: points for first, last, points in LEVEL_POINT_TIERS
                for level in range(first, last + 1)}

# Total PP to reach each level, 1-50: PlayerLvUpUserData.PlayerLevelScoreData,
# read from the game (entry i is the PP for level i + 1).
LEVEL_PP = (
    0, 5000, 10000, 15000, 20000, 30000, 40000, 50000, 60000, 70000,
    100000, 130000, 160000, 190000, 220000, 280000, 340000, 400000, 460000, 520000,
    610000, 700000, 790000, 880000, 970000, 1090000, 1210000, 1330000, 1450000, 1570000,
    1710000, 1850000, 1990000, 2130000, 2270000, 2430000, 2590000, 2750000, 2910000, 3070000,
    3250000, 3430000, 3610000, 3790000, 3970000, 4170000, 4370000, 4570000, 4770000, 5000000,
)


def _no_camera_points(level):
    """Camera Item, before the Camera: photos are most of the PP, so assume
    about half. Level N then needs what the first level worth twice its PP
    normally needs, or level 50's when that is past the cap. Never less
    than one point over the normal rule -- the 10,000 PP rooftop photo that
    pays for the opening levels is a photo too."""
    total = sum(REGION_LEVEL_VALUES.values())
    doubled = next((LEVEL_POINTS[up] for up in range(level, 51)
                    if LEVEL_PP[up - 1] >= 2 * LEVEL_PP[level - 1]), LEVEL_POINTS[50])
    return min(total, max(doubled, LEVEL_POINTS[level] + 1))


LEVEL_POINTS_NO_CAMERA = {level: _no_camera_points(level) for level in LEVEL_POINTS}

# Camera Item: the shutter is locked until the Camera arrives, so every check
# that takes a photo needs it. DRWorld.set_rule adds it to whatever rule these
# end up with, so a later set_rule cannot drop it.
#
# Meet Kent on day 2 is here because the 500 PP outtake is taken before Frank
# talks to him. Meet Kent on day 1 is here because under ScoopSanity his first
# two days wait for the Camera before they start, like Gun Shop Standoff.
# Without ScoopSanity his later days chain on these shoots through
# CanReachLocation, so they follow on their own. Day 3 (Photographer's Pride)
# is a fight and is taken to need no photo.
CAMERA_ITEM = "Camera"
CAMERA_LOCATIONS = frozenset(
    [f"Photograph PP Sticker {_n}" for _n in range(1, 101)]
    + [_loc.name for _tbl in location_tables.values() for _loc in _tbl
       if _loc.category == DRLocationCategory.CUSTOM_STICKER]
    + [milestone_name(f"Photograph {_n} PP Stickers") for _n in range(10, 100, 10)]
    + [milestone_name(f"Photograph {_n} PP Stickers") for _n in range(110, 200, 10)]
    + ["PP Collector II - Photograph 200 PP Stickers"]
    + [
        "PP Collector - Photograph 100 PP Stickers",
        "Portraiture - Photograph 10 survivors",
        "Census Taker - Photograph 30 survivors",
        "Psycho Photo - Photograph 4 psychopaths",
        "Mad House - Photograph 8 psychopaths",
        "The Artiste - Score 10,000 PP in one photo",
        "Group Photo - Get 50 targets in one photo",
        "Photojournalist - Take your first photograph",
        "Meet Kent on day 1",
        "Complete Kent's day 1 photoshoot",
        "Meet Kent on day 2",
        "Complete Kent's day 2 photoshoot",
    ]
    # Gun Shop Standoff waits for the Camera as well (Psycho names them Kill).
    + [f"{_verb} {_who}" for _verb in ("Rescue", "Kill")
       for _who in ("Brett Styles", "Jonathan Picardson", "Alyssa Laurent")]
)


# Universal Tracker's glitched logic. The tracker collects this item into a
# copy of the player's state; nothing else ever does, so a real generation
# evaluates every wrapped rule exactly as before.
UT_GLITCHED = "UT Glitched Logic"


def or_glitched(rule, loose):
    """The normal rule, or `loose` once the tracker asks what is possible.

    `loose` must only drop what the logic adds for pacing. Anything the mod
    enforces -- keys, the clock, scoop items, Restricted pickups, the Camera
    -- stays out of it, or the tracker shows checks that cannot be done.
    """
    return Or(rule, And(Has(UT_GLITCHED), loose))


def _glitched_level_points(level):
    """Region points for a level when the player grinds twice the PP out of
    what is open -- the same halving the Camera Item table makes, the other
    way round. Never under one point: Security Room PP means replaying the
    intro."""
    half = LEVEL_PP[level - 1] / 2
    below = [up for up in range(2, level + 1) if LEVEL_PP[up - 1] <= half]
    return max(1, LEVEL_POINTS[below[-1]] if below else 1)


# People that can be photographed for the survivor photo checks without being
# one of the 48 survivors: the unsavable people of the opening sequence, and
# Otis and Jessie, who are always in the Security Room.
OPENING_PHOTO_SUBJECTS = 11
SECURITY_ROOM_PHOTO_SUBJECTS = 2


def _camera_from_the_start(world):
    """True when the Camera Item is in the player's starting inventory."""
    names = set(world.options.start_inventory.value)
    names |= set(world.options.start_inventory_from_pool.value)
    names |= {i.name for i in world.multiworld.precollected_items[world.player]}
    return CAMERA_ITEM in names


def camera_gate(world, spot, rule):
    """The rule a location really gets once the Camera Item is accounted for."""
    if not (world.options.camera_item and isinstance(spot, Location)
            and spot.name in CAMERA_LOCATIONS):
        return rule
    if isinstance(rule, Rule):
        return And(rule, Has(CAMERA_ITEM))
    player = world.player
    return lambda state: state.has(CAMERA_ITEM, player) and rule(state)


class AtLeast(NestedRule["DRWorld"], game="Dead Rising Deluxe Remaster"):
    """True when at least `count` of the child rules pass.

    Archipelago grew its own AtLeast after 0.6.7, so importing it would make
    the apworld refuse to load on every released version. This is the same
    rule, kept local until the released builder has one.

    Weighted counts are expressed by listing a child once per unit it is
    worth, so an encounter worth 3 psychopaths appears three times.
    """

    count: int

    def __init__(self, count, *children, **kwargs):
        super().__init__(*children, **kwargs)
        self.count = count

    def _instantiate(self, world) -> Rule.Resolved:
        if self.count <= 0:
            return True_().resolve(world)
        return self.Resolved(
            tuple(c.resolve(world) for c in self.children),
            count=self.count,
            player=world.player,
            caching_enabled=getattr(world, "rule_caching_enabled", False),
        )

    def to_dict(self):
        data = super().to_dict()
        data["count"] = self.count
        return data

    @classmethod
    def from_dict(cls, data, world_cls):
        children = [world_cls.rule_from_dict(c) for c in data.get("children", ())]
        return cls(data["count"], *children)

    class Resolved(NestedRule.Resolved):
        count: int

        def _evaluate(self, state) -> bool:
            hits = 0
            for child in self.children:
                if child(state):
                    hits += 1
                    if hits >= self.count:
                        return True
            return False

        def explain_json(self, state=None):
            if state is None:
                head = str(self.count)
            else:
                passing = sum(1 for c in self.children if c(state))
                head = f"{passing}/{self.count}"
            out = [{"type": "text", "text": "At least "},
                   {"type": "color", "color": "cyan", "text": head},
                   {"type": "text", "text": " of ("}]
            for i, child in enumerate(self.children):
                if i:
                    out.append({"type": "text", "text": ", "})
                out.extend(child.explain_json(state))
            out.append({"type": "text", "text": ")"})
            return out


def get_reachable_region_points(state, player: int) -> int:
    # Same answer as asking can_reach_region for each valued region, from one
    # refresh of the state's reachable set. This runs for every kill check on
    # every sweep, so the per-region lookups added up.
    if state.stale[player]:
        state.update_reachable_regions(player)
    return sum(REGION_LEVEL_VALUES.get(region.name, 0)
               for region in state.reachable_regions[player])

@dataclasses.dataclass()
class RegionPointsAtLeast(Rule["DRWorld"], game="Dead Rising Deluxe Remaster"):
    """Level gates: every region the player can reach is worth points.

    A count over the whole state, so none of the builder's primitives fit.
    Holds only the threshold and the player id -- never the world, which
    would keep the MultiWorld alive past generation.
    """

    count: int

    def _instantiate(self, world) -> Rule.Resolved:
        return self.Resolved(self.count, player=world.player)

    class Resolved(Rule.Resolved):
        count: int

        def _evaluate(self, state) -> bool:
            return get_reachable_region_points(state, self.player) >= self.count

        def explain_json(self, state=None):
            have = get_reachable_region_points(state, self.player) if state else None
            return [
                {"type": "text", "text": "Region points "},
                {"type": "color",
                 "color": "green" if have is not None and have >= self.count else "salmon",
                 "text": "?" if have is None else str(have)},
                {"type": "text", "text": f" of {self.count}"},
            ]

# PP Sticker groups: (count, required_regions, required_locations)
# Used by milestone rules to dynamically count how many stickers the player can reach
PP_STICKER_GROUPS = [
    (1, ["Security Room"], []),                                                   # Sticker 97
    (14, ["Paradise Plaza"], []),                                                 # Stickers 1-14
    (1, ["Rooftop"], []),                                                         # Sticker 100
    (10, ["Colby's Movieland"], []),                                              # Stickers 15-24
    (4, ["Leisure Park"], []),                                                    # Stickers 86-89
    (11, ["Food Court"], []),                                                     # Stickers 46-56
    (11, ["Al Fresca Plaza"], []),                                                # Stickers 35-45
    (15, ["Wonderland Plaza"], []),                                               # Stickers 57-71
    (9, ["North Plaza"], []),                                                     # Stickers 72-73, 76-82
    (3, ["Seon's Food and Stuff"], []),                                           # Stickers 83-85
    (2, ["Crislip's Home Saloon"], []),                                           # Stickers 74-75
    (10, ["Entrance Plaza"], ["Escort Brad to see Dr Barnaby"]),                  # Stickers 25-34
    (5, ["Maintenance Tunnel"], []),                                              # Stickers 90-94
    (2, ["Meat Processing Area"], []),                                            # Stickers 95-96
    (2, ["Paradise Plaza"], ["Get grabbed by the raincoats"]),                    # Stickers 98-99
]

# Zones with a direct door into the Maintenance Tunnel. The Leisure Park
# ramp is separate -- it is the only tunnel entrance that never needs the
# Access Key (the physical copy is picked up inside the tunnels).
MAINTENANCE_TUNNEL_ZONES = [
    "Paradise Plaza", "Entrance Plaza", "Al Fresca Plaza",
    "Food Court", "Wonderland Plaza", "Seon's Food and Stuff",
]


# ---------------------------------------------------------------------------
# Psycho goal
# ---------------------------------------------------------------------------
# Psycho replaces every "Rescue <name>" check with "Kill <name>". The access
# rule is the same either way -- both need you to reach the survivor -- so the
# rules below are written once and land on whichever check this seed has.
#
# Deliberately conservative: a kill does not need the escort route a rescue
# needs (Greg's split key, for one), so a few kills are gated later than they
# strictly must be. That costs placement freedom, never winnability.
def _survivor_name(world, rescue_name):
    if getattr(world, "psycho_mode", False):
        return "Kill " + rescue_name[len("Rescue "):]
    return rescue_name


def _survivor_location(world, rescue_name):
    return world.multiworld.get_location(_survivor_name(world, rescue_name),
                                         world.player)


# drdr_shared.json item_sanity: an item placed only inside the Entrance Plaza
# storefronts lists this instead of "Entrance Plaza". Without ScoopSanity the
# storefronts stay shut until Backup for Brad completes, so reaching EP is not
# enough. Under ScoopSanity both need EP and Meet Jessie, so the split changes
# nothing there.
ITEM_SANITY_EP_STOREFRONTS = "Entrance Plaza Storefronts"

# The Cultists' Hideout is not a region. An item placed there is reached by
# being taken, which is the "Get grabbed by the raincoats" check.
ITEM_SANITY_HIDEOUT = "Cultists' Hideout"


# Meeting Jessie is what moves the game flow on. An item type placed in the
# Security Room or on the Rooftop can be picked up before that, so it does
# not wait for her; every other type does.
ITEM_SANITY_BEFORE_JESSIE = ("Security Room", "Rooftop")

# Areas that place an item type where only glitched logic should count it.
# Leisure Park's Apple is very hard to get to.
ITEM_SANITY_GLITCHED_REGIONS = {"Pick up Apple": ("Leisure Park",)}

# Saw Blades come from breaking a Toolbox, except the one on the shelf in
# Crislip's. Restricted refuses the Toolbox pickup, so the blades behind it
# need the Toolbox item too.
ITEM_SANITY_SAW_BLADE = "Pick up Saw Blade"
ITEM_SANITY_SAW_BLADE_SHELF = ("Crislip's Home Saloon",)


# Sean's sword and the Brainwashing Tips book lie in Colby's once he is down
# and stay there (the mod keeps their layout loading), so they are in logic in
# Colby's after Sean and not before.
# The Blender's recipes (ITEM_SANITY_BLENDED and the rest) live in Items.py,
# which also decides which pickups exist without Blender Item Logic.
ITEM_SANITY_AFTER_SEAN = "Colby's Movieland After Sean"

# Camera 2 lies in a Paradise Plaza layout that Kent's day 3 death switches
# on. The mod keeps that layout loading once the day 3 scoop is done, whatever
# Kent's other days do afterwards, so it is in logic in Paradise Plaza after
# Kent's day 3 and not before.
ITEM_SANITY_AFTER_KENT = "Paradise Plaza After Kent"


# ItemSanity types whose opening-sequence pickup glitched logic allows.
ITEM_SANITY_OPENING = frozenset(
    "Pick up " + _n for _n in (
        "HDTV", "Bench", "2 x 4", "Baseball Bat", "Garbage Can", "Snack", "Shotgun",
        "Apple", "Coffee Creamer", "Lead Pipe", "Bamboo Plant", "Sign", "Orange Potted Plant"))


# Types the opening sequence hands out wherever their normal areas are: the
# Snack by the bats in Entrance Plaza, the Shotgun from the Entrance Plaza
# fight, and the Apple and Coffee Creamer in the Security Room once Jessie is
# met. The check counts the first pickup of the type, wherever it happens.
ITEM_SANITY_OPENING_ANYWHERE = frozenset(
    "Pick up " + _n for _n in ("Snack", "Shotgun", "Apple", "Coffee Creamer"))

def item_sanity_rule(regions, ep_shutter, jessie, after_sean=None, after_kent=None):
    if after_sean is None:
        after_sean = True_()
    if after_kent is None:
        after_kent = True_()
    """Reach any of the areas an item type is placed in, after meeting Jessie
    unless one of them is the Security Room or the Rooftop."""
    def _part(r):
        if r == ITEM_SANITY_EP_STOREFRONTS:
            return ep_shutter
        if r == ITEM_SANITY_HIDEOUT:
            return CanReachLocation("Get grabbed by the raincoats")
        if r == ITEM_SANITY_AFTER_SEAN:
            return And(CanReachRegion("Colby's Movieland"), after_sean)
        if r == ITEM_SANITY_AFTER_KENT:
            return And(CanReachRegion("Paradise Plaza"), after_kent)
        return CanReachRegion(r)
    parts = [_part(r) for r in regions]
    rule = parts[0] if len(parts) == 1 else Or(*parts)
    if any(r in ITEM_SANITY_BEFORE_JESSIE for r in regions):
        return rule
    return And(jessie, rule)



def _overtime_only_names(world) -> set:
    """Names of the checks that cannot be reached before Overtime, read from
    the rules themselves: reachable with every item in hand, but not once
    "Get bit!" (the first Overtime check) is shut. A check that needs it
    directly, or through a region or another check, falls out of this.
    Cached on the world: the rules are final when it is first asked."""
    cached = getattr(world, "_overtime_only_cache", None)
    if cached is not None:
        return cached
    from BaseClasses import CollectionState
    multiworld, player = world.multiworld, world.player
    try:
        gate = multiworld.get_location("Get bit!", player)
    except KeyError:
        world._overtime_only_cache = set()
        return world._overtime_only_cache

    def everything():
        state = CollectionState(multiworld)
        for item in multiworld.itempool:
            if item.player == player and item.advancement:
                state.collect(item, prevent_sweep=True)
        for location in multiworld.get_locations(player):
            if (location.item is not None and location.item.player == player
                    and location.item.advancement):
                state.collect(location.item, prevent_sweep=True)
        return state

    mine = list(multiworld.get_locations(player))
    open_state = everything()
    reachable = {loc.name for loc in mine if loc.can_reach(open_state)}
    saved = gate.access_rule
    gate.access_rule = lambda state: False
    try:
        shut_state = everything()
        shut = {loc.name for loc in mine if loc.can_reach(shut_state)}
    finally:
        gate.access_rule = saved
    world._overtime_only_cache = reachable - shut
    return world._overtime_only_cache

def set_rules(world) -> None:

    # Locations this seed never created. Spitter Only drops every check that
    # needs something in Frank's hands, so their rules have nothing to attach
    # to -- each site below asks this rather than looking the location up and
    # failing.
    _dropped = ((world.SPITTER_EXCLUDED_LOCATIONS if world.spitter_only
                 else frozenset())
                | frozenset(world._blender_dropped_names)
                | frozenset(world._kill_milestone_dropped_names))

    # The Blender. With Blender Item Logic a blended route joins the normal
    # rule; without it Universal Tracker still shows the route as glitched.
    _blender = blender_item_logic(world.options)

    def _blender_route(rule, blend):
        return Or(rule, blend) if _blender else or_glitched(rule, blend)

    # Kent's days are Progressive Kent Scoop copies (day N needs N of them)
    # or their own items, per the Kent Scoop Order option.
    _kent_progressive = kent_is_progressive(world.options)

    def _kent_day(day):
        if _kent_progressive:
            return Has(PROGRESSIVE_KENT, KENT_DAYS.index(day) + 1)
        return Has(day)

    # --------------------------------------------------------------------
    # Shared gates
    # --------------------------------------------------------------------
    # Helper: "Ending A reachable" gate used by a handful of challenge and
    # survivor rules as a proxy for late-game progression. When main scoops
    # are disabled (Savior+ScoopSanity), the Ending A location doesn't
    # exist, so calling state.can_reach_location on it would fail at rule
    # evaluation. In that mode we drop the gate — region requirements are
    # enough for Savior's purposes.
    if not world.main_scoops_enabled:
        ending_a_rule = True_()
    else:
        ending_a_rule = CanReachLocation(
            "Ending A: Solve all of the cases and be on the helipad at 12pm")
    # Default per-location rule: requires reaching the location's region.
    # Sphere-0 regions get True_() so fill can place progression items
    # there from the first sweep. More specific rules below tighten
    # access where needed (set_rule replaces — later calls win).
    SPHERE_0_REGIONS = {"Menu", "Heliport", "Security Room", "Level Ups", "Challenges"}

    # EP shutter gate. Entrance Plaza's storefronts stay closed until the
    # shutters open, so anything inside them is unreachable even once EP
    # itself is. Defined here because both the PP-bonus rules below and the
    # sticker/survivor rules further down need it.
    # Without ScoopSanity: the shutters open when Backup for Brad completes.
    # ScoopSanity: the runtime floors game flow at 150 from Meet Jessie on,
    # which opens them (hold_ep_shutter_flow in ScoopUnlocker). The floor only
    # leaves flow alone while Backup for Brad is running, and that scoop cannot
    # start until the Food Court and Entrance Plaza are reachable -- which is
    # exactly what completing it needs. So either the floor opens them or the
    # mission can be finished.
    # Everyone Luvs Books opens with the others in both modes (SceneFixups).
    if not world.options.scoop_sanity:
        _shutter = CanReachLocation("Escort Brad to see Dr Barnaby")
    else:
        # Meeting Jessie by name, not Warehouse reach. The flow floor only
        # starts once her flag is on; reaching the Warehouse merely coincides
        # with it during the prologue. The scoop
        # loop already words the same condition this way.
        _shutter = CanReachLocation("Meet Jessie in the Warehouse")
    ep_shutter = And(CanReachRegion("Entrance Plaza"), _shutter)


    # --------------------------------------------------------------------
    # Default access: every location needs its region
    # --------------------------------------------------------------------
    for region in world.multiworld.get_regions(world.player):
        if region.name in SPHERE_0_REGIONS:
            for location in region.locations:
                world.set_rule(location, True_())
        else:
            for location in region.locations:
                world.set_rule(location, CanReachRegion(region.name))


    # --------------------------------------------------------------------
    # Region access: doors and entrances
    # --------------------------------------------------------------------
    # The Tunnel -> Leisure Park ramp, named because the vehicle jump needs the
    # same door. Free until the door rules below say otherwise.
    _ramp_to_park = True_()

    if not world.options.door_randomizer:
        # Normal key-based entrance rules. Split Keys gives each door its
        # own key as an alternative to the area key; the two systems use
        # different items, so a seed can hand out either.
        def _door(area_key, split_key):
            if world.options.split_keys:
                return Or(Has(area_key), Has(split_key))
            return Has(area_key)

        world.set_rule(world.multiworld.get_entrance("Security Room -> Rooftop", world.player),
                      _door("Rooftop Key", "Rooftop - Security Room Key"))
        world.set_rule(world.multiworld.get_entrance("Rooftop -> Warehouse", world.player),
                      _door("Warehouse Key", "Rooftop - Warehouse Key"))
        world.set_rule(world.multiworld.get_entrance("Warehouse -> Paradise Plaza", world.player),
                      _door("Paradise Plaza Key", "Paradise Plaza - Warehouse Key"))
        world.set_rule(world.multiworld.get_entrance("Paradise Plaza -> Colby's Movieland", world.player),
                      _door("Colby's Movieland Key", "Colby's Movieland - Paradise Plaza Key"))
        world.set_rule(world.multiworld.get_entrance("Paradise Plaza -> Leisure Park", world.player),
                      _door("Leisure Park Key", "Leisure Park - Paradise Plaza Key"))
        world.set_rule(world.multiworld.get_entrance("Leisure Park -> Food Court", world.player),
                      _door("Food Court Key", "Food Court - Leisure Park Key"))
        world.set_rule(world.multiworld.get_entrance("Leisure Park -> North Plaza", world.player),
                      _door("North Plaza Key", "Leisure Park - North Plaza Key"))
        world.set_rule(world.multiworld.get_entrance("Maintenance Tunnel -> Meat Processing Area", world.player),
                      _door("Meat Processing Area Key", "Maintenance Tunnel - Meat Processing Area Key"))
        world.set_rule(world.multiworld.get_entrance("Leisure Park -> Maintenance Tunnel", world.player),
                      _door("Maintenance Tunnel Key", "Leisure Park - Maintenance Tunnel Key"))
        world.set_rule(world.multiworld.get_entrance("Leisure Park -> Paradise Plaza", world.player),
                      _door("Paradise Plaza Key", "Leisure Park - Paradise Plaza Key"))
        world.set_rule(world.multiworld.get_entrance("Food Court -> Al Fresca Plaza", world.player),
                      _door("Al Fresca Plaza Key", "Al Fresca Plaza - Food Court Key"))
        world.set_rule(world.multiworld.get_entrance("Food Court -> Wonderland Plaza", world.player),
                      _door("Wonderland Plaza Key", "Food Court - Wonderland Plaza Key"))
        world.set_rule(world.multiworld.get_entrance("Food Court -> Leisure Park", world.player),
                      _door("Leisure Park Key", "Food Court - Leisure Park Key"))
        world.set_rule(world.multiworld.get_entrance("Al Fresca Plaza -> Entrance Plaza", world.player),
                      _door("Entrance Plaza Key", "Al Fresca Plaza - Entrance Plaza Key"))
        world.set_rule(world.multiworld.get_entrance("Al Fresca Plaza -> Food Court", world.player),
                      _door("Food Court Key", "Al Fresca Plaza - Food Court Key"))
        world.set_rule(world.multiworld.get_entrance("Entrance Plaza -> Al Fresca Plaza", world.player),
                      _door("Al Fresca Plaza Key", "Al Fresca Plaza - Entrance Plaza Key"))
        world.set_rule(world.multiworld.get_entrance("Entrance Plaza -> Paradise Plaza", world.player),
                      _door("Paradise Plaza Key", "Entrance Plaza - Paradise Plaza Key"))
        world.set_rule(world.multiworld.get_entrance("Wonderland Plaza -> North Plaza", world.player),
                      _door("North Plaza Key", "North Plaza - Wonderland Plaza Key"))
        world.set_rule(world.multiworld.get_entrance("Wonderland Plaza -> Food Court", world.player),
                      _door("Food Court Key", "Food Court - Wonderland Plaza Key"))
        world.set_rule(world.multiworld.get_entrance("Seon's Food and Stuff -> North Plaza", world.player),
                      _door("North Plaza Key", "North Plaza - Seon's Food and Stuff Key"))
        world.set_rule(world.multiworld.get_entrance("North Plaza -> Leisure Park", world.player),
                      _door("Leisure Park Key", "Leisure Park - North Plaza Key"))
        world.set_rule(world.multiworld.get_entrance("North Plaza -> Wonderland Plaza", world.player),
                      _door("Wonderland Plaza Key", "North Plaza - Wonderland Plaza Key"))
        world.set_rule(world.multiworld.get_entrance("North Plaza -> Seon's Food and Stuff", world.player),
                      _door("Seon's Food and Stuff Key", "North Plaza - Seon's Food and Stuff Key"))
        world.set_rule(world.multiworld.get_entrance("North Plaza -> Carlito's Hideout", world.player),
                      _door("Carlito's Hideout Key", "Carlito's Hideout - North Plaza Key"))
        world.set_rule(world.multiworld.get_entrance("North Plaza -> Crislip's Home Saloon", world.player),
                      _door("Crislip's Home Saloon Key", "Crislip's Home Saloon - North Plaza Key"))

        # Greg's passage opens after the scoop, and its door takes a key like the rest.
        world.set_rule(world.multiworld.get_entrance("Paradise Plaza -> Wonderland Plaza", world.player),
                      And(CanReachLocation("Defeat Adam"),
                          _door("Wonderland Plaza Key", "Paradise Plaza - Wonderland Plaza Key")))
        world.set_rule(world.multiworld.get_entrance("Wonderland Plaza -> Paradise Plaza", world.player),
                      And(CanReachLocation("Defeat Adam"),
                          _door("Paradise Plaza Key", "Paradise Plaza - Wonderland Plaza Key")))
        _ramp_to_park = _door("Leisure Park Key", "Leisure Park - Maintenance Tunnel Key")
        world.set_rule(world.multiworld.get_entrance("Maintenance Tunnel -> Leisure Park", world.player),
                      _ramp_to_park)

        # Maintenance Tunnel doors: every mall<->tunnel door needs the
        # Maintenance Tunnel Key plus the Access Key -- either the AP
        # item or the physical copy inside the tunnels, which is
        # reachable through the keyless Leisure Park ramp. Mall-side
        # exits also need the destination zone's key. The tunnel-to-EP
        # exit only exists in ScoopSanity (see create_connection).
        _mt_region = world.multiworld.get_region("Maintenance Tunnel", world.player)
        _tunnel_door = And(Has("Maintenance Tunnel Key"),
                           Or(Has("Maintenance Tunnel Access Key"),
                              CanReachRegion("Maintenance Tunnel")))
        for _zone in MAINTENANCE_TUNNEL_ZONES:
            _into = world.multiworld.get_entrance(f"{_zone} -> Maintenance Tunnel", world.player)
            world.set_rule(_into, _tunnel_door)
            world.multiworld.register_indirect_condition(_mt_region, _into)
            if _zone != "Entrance Plaza" or world.options.scoop_sanity:
                world.set_rule(world.multiworld.get_entrance(f"Maintenance Tunnel -> {_zone}", world.player),
                              And(Has("Maintenance Tunnel Key"), Has(f"{_zone} Key")))

        if world.options.split_keys:
            world.set_rule(world.multiworld.get_entrance("Maintenance Tunnel -> Paradise Plaza", world.player), Has("Maintenance Tunnel - Paradise Plaza Key"))
            world.set_rule(world.multiworld.get_entrance("Maintenance Tunnel -> Al Fresca Plaza", world.player), Has("Al Fresca Plaza - Maintenance Tunnel Key"))
            world.set_rule(world.multiworld.get_entrance("Maintenance Tunnel -> Food Court", world.player), Has("Food Court - Maintenance Tunnel Key"))
            world.set_rule(world.multiworld.get_entrance("Maintenance Tunnel -> Wonderland Plaza", world.player), Has("Maintenance Tunnel - Wonderland Plaza Key"))
            world.set_rule(world.multiworld.get_entrance("Maintenance Tunnel -> Seon's Food and Stuff", world.player), Has("Maintenance Tunnel - Seon's Food and Stuff Key"))
            world.set_rule(world.multiworld.get_entrance("Paradise Plaza -> Maintenance Tunnel", world.player), Has("Maintenance Tunnel - Paradise Plaza Key"))
            world.set_rule(world.multiworld.get_entrance("Entrance Plaza -> Maintenance Tunnel", world.player), Has("Entrance Plaza - Maintenance Tunnel Key"))
            world.set_rule(world.multiworld.get_entrance("Al Fresca Plaza -> Maintenance Tunnel", world.player), Has("Al Fresca Plaza - Maintenance Tunnel Key"))
            world.set_rule(world.multiworld.get_entrance("Food Court -> Maintenance Tunnel", world.player), Has("Food Court - Maintenance Tunnel Key"))
            world.set_rule(world.multiworld.get_entrance("Wonderland Plaza -> Maintenance Tunnel", world.player), Has("Maintenance Tunnel - Wonderland Plaza Key"))
            world.set_rule(world.multiworld.get_entrance("Seon's Food and Stuff -> Maintenance Tunnel", world.player), Has("Maintenance Tunnel - Seon's Food and Stuff Key"))
        
        # ScoopSanity-only entrance rules:
        #   * Security Room -> Entrance Plaza requires Rooftop Key +
        #     Warehouse Key (the player must have been able to reach
        #     Jessie in the Warehouse for the cutscene to fire) plus
        #     Entrance Plaza Key (the door itself).
        #   * Paradise Plaza -> Entrance Plaza is open from the start
        #     (key only). Not modeled in vanilla: EP access always goes
        #     through Al Fresca first, and the shutter opens during the
        #     Rescue the Professor escort, which chains behind EP reach.
        if world.options.scoop_sanity:
            if world.options.split_keys:
                world.set_rule(world.multiworld.get_entrance("Security Room -> Entrance Plaza", world.player),
                              And(Has("Rooftop - Security Room Key"), Has("Rooftop - Warehouse Key"),
                                  Has("Entrance Plaza - Security Room Key")))
                world.set_rule(world.multiworld.get_entrance("Paradise Plaza -> Entrance Plaza", world.player),
                              Has("Entrance Plaza - Paradise Plaza Key"))
                world.set_rule(world.multiworld.get_entrance("Maintenance Tunnel -> Entrance Plaza", world.player),
                              Has("Entrance Plaza - Maintenance Tunnel Key"))
            else:
                world.set_rule(world.multiworld.get_entrance("Security Room -> Entrance Plaza", world.player),
                              And(Has("Rooftop Key"), Has("Warehouse Key"), Has("Entrance Plaza Key")))
                world.set_rule(world.multiworld.get_entrance("Paradise Plaza -> Entrance Plaza", world.player),
                              Has("Entrance Plaza Key"))

    elif world.door_locks_active:
        # Door Locks. The shuffle moves where a door leads, so the door has no
        # fixed identity left to hang a key on -- but the area it lands in
        # does. Every way into a keyed area needs that area's key, whichever
        # door the player walked through to get there.
        _keyed = set(AREA_KEY_NAMES)

        def _dest_key(region_name, also=None):
            _rule = Has(f"{region_name} Key") if f"{region_name} Key" in _keyed else True_()
            return And(_rule, also) if also is not None else _rule

        for _entrance in world.multiworld.get_entrances(world.player):
            if _entrance.connected_region:
                world.set_rule(_entrance, _dest_key(_entrance.connected_region.name))

        # Greg's passage isn't in the door table, so the shuffle leaves it
        # where it is and it keeps its scoop gate -- unless a shuffled door
        # joins the same two areas. They then share one entrance, and the
        # door needs only the key: gating it on Defeat Adam, who is in
        # Wonderland, locked a seed whose only way into Wonderland was that
        # door.
        for _from, _to in (("Paradise Plaza", "Wonderland Plaza"),
                           ("Wonderland Plaza", "Paradise Plaza")):
            if (_from, _to) in world.door_joined_pairs:
                continue
            world.set_rule(world.multiworld.get_entrance(f"{_from} -> {_to}", world.player),
                          _dest_key(_to, CanReachLocation("Defeat Adam")))

        # The Security Room <-> Entrance Plaza doors are barricaded until the
        # Jessie cutscene plays, and under ScoopSanity they are the only way
        # out of the safe room besides the Rooftop stairs. The shuffle changes
        # where they lead, not when they open, so the gate travels with the
        # door to wherever it landed -- without it the fill will happily put
        # the Warehouse Key behind a door that only Jessie opens, and Jessie
        # is in the Warehouse.
        #
        # Gating both ends can catch a pair some ordinary door also joins, but
        # the mall is only enterable through the Warehouse, so Jessie is always
        # reachable by the time that matters and the extra gate never binds.
        # Under-gating deadlocks the seed; over-gating costs nothing.
        if world.options.scoop_sanity:
            for _id, _door in EMBEDDED_DOOR_DATA.items():
                _src = AREA_NAMES.get(_door.get("from_area_code"))
                if {_src, AREA_NAMES.get(_door.get("to_area_code"))} != \
                        {"Security Room", "Entrance Plaza"}:
                    continue
                _redirect = world.door_redirects.get(_id)
                _dst = AREA_NAMES.get((_redirect or {}).get("target_area")
                                      or _door.get("to_area_code"))
                if not _dst or _dst == _src:
                    continue
                for _a, _b in ((_src, _dst), (_dst, _src)):
                    world.set_rule(world.multiworld.get_entrance(f"{_a} -> {_b}", world.player),
                                  _dest_key(_b, CanReachLocation("Meet Jessie in the Warehouse")))


    # --------------------------------------------------------------------
    # Level-up checks
    # --------------------------------------------------------------------
    # Region-Based Levels. The Camera Item's half-PP table is LEVEL_POINTS_NO_CAMERA.
    # Glitched: PP is earned wherever there is something to kill, so a player
    # who grinds twice as hard levels with half the mall open. Before the
    # Camera, that makes the normal table the glitched one.
    def _level_points(level):
        count = LEVEL_POINTS[level]
        loose = _glitched_level_points(level)
        if not world.options.camera_item:
            rule = RegionPointsAtLeast(count)
            if loose < count:
                rule = or_glitched(rule, RegionPointsAtLeast(loose))
            return rule
        return or_glitched(
            Or(And(Has(CAMERA_ITEM), RegionPointsAtLeast(count)),
               RegionPointsAtLeast(LEVEL_POINTS_NO_CAMERA[level])),
            Or(And(Has(CAMERA_ITEM), RegionPointsAtLeast(loose)),
               RegionPointsAtLeast(count)))

    for level in range(2, 51):
        world.set_rule(world.multiworld.get_location(f"Reach Level {level}", world.player),
                      _level_points(level))

    def _north_plaza_bike():
        """North Plaza's bike follows the same story gate with or without keys."""
        _bike = CanReachRegion("North Plaza")
        if world.options.car_keys:
            _bike = And(Has("Motorcycle Key"), _bike)
        if not world.options.scoop_sanity:
            _bike = And(_bike, CanReachLocation("Complete Girl Hunting"))
        return _bike

    def _car_in(area):
        """A car to run zombies over in `area`: a key for one parked there.
        Leisure Park also takes the convicts' Humvee and the Tunnel's sedan
        or truck driven up the ramp, the same drive the vehicle jump uses."""
        if area == "North Plaza":
            return _north_plaza_bike()
        _parked = And(CanReachRegion(area), Or(*[Has(k) for k in KILL_CAR_KEYS[area]]))
        if area != "Leisure Park":
            return _parked

        # The Humvee stays in the lot after the fight. It cannot supply
        # the weapon needed to win that fight. Spitter Only starts armed.
        _humvee = And(CanReachRegion(area), Has("Convict Humvee Key"),
                      CanReachLocation("Defeat the convicts"))
        if world.options.restricted_item_mode and not world.spitter_only:
            _humvee = And(_humvee, _kill_weapon_rule(area))
        _parked = Or(_parked, _humvee)
        if not world.options.door_randomizer:
            _ramp = (Has("Leisure Park - Maintenance Tunnel Key")
                     if world.options.split_keys else _ramp_to_park)
            return Or(_parked, And(CanReachRegion("Maintenance Tunnel"),
                                   Or(*[Has(k) for k in KILL_CAR_KEYS["Maintenance Tunnel"]]),
                                   CanReachRegion("Leisure Park"), _ramp))
        return _parked

    # Zombie kill checks. They sit in their own region, so every one needs its
    # rule spelled out -- see the note in Locations.py.
    #
    # Every one asks for its area, Entrance Plaza's smallest included. Those
    # two used to be free, on the grounds that the prologue puts the player
    # there without a key -- but that made them sphere 0, so a new player
    # cleared them in the opening without ever knowing the checks existed.
    def _area_kill_rule(_kill_region, _threshold):
        _parts = [CanReachRegion(_kill_region)]

        # Applies in both item modes: it is about progress through the run,
        # not about pickups.
        # Glitched: zombies come back on every visit, so any count can be
        # ground in the area itself once it is open.
        _points = KILL_POINT_GATES.get(_threshold)
        if _points:
            _parts.append(or_glitched(RegionPointsAtLeast(_points), True_()))

        # A car for the areas that have one, once the count is past what is
        # reasonable on foot. Independent of item mode.
        if world.options.car_keys:
            _car_from = KILL_CAR_FROM.get(_kill_region)
            if _car_from is not None and _threshold >= _car_from:
                _parts.append(_car_in(_kill_region))

        # Something to kill with, and the Queen on top from 2000.
        #
        # Spitter Only skips the weapon half -- the spit is always to hand, so
        # the threshold rests on how much of the mall is open instead. Grinding
        # a thousand zombies that way is slow, which suits the mode. The Queen
        # is still in the pool and still required.
        #
        # A car in the area runs the zombies over, so it stands in for the
        # weapon and the Queen, in North Plaza as well.
        if world.options.restricted_item_mode and _threshold >= KILL_WEAPON_FROM:
            _armed = []
            if not world.spitter_only:
                _weapon = _kill_weapon_rule(_kill_region)
                if _weapon is not None:
                    _armed.append(_weapon)
            if _threshold >= KILL_QUEEN_FROM:
                _armed.append(Has("Queen"))
            if _armed:
                _armed = _armed[0] if len(_armed) == 1 else And(*_armed)
                # Restricted Item Mode always turns Car Keys on.
                if world.options.car_keys and (
                        _kill_region in KILL_CAR_KEYS or _kill_region == "North Plaza"):
                    _armed = Or(_armed, _car_in(_kill_region))
                # The Machete Cliff carries can be blended in Paradise Plaza
                # from a Katana and a Hunting Knife instead: normal logic with
                # Blender Item Logic, glitched without.
                # Restricted also has to find a Katana and a Hunting Knife in
                # the mall: their pickup checks under ItemSanity, otherwise
                # the areas whose layouts place them (the same lists).
                if _kill_region == "Crislip's Home Saloon":
                    _jessie_met = CanReachLocation("Meet Jessie in the Warehouse")
                    _found = []
                    for _ingredient in ("Katana", "Hunting Knife"):
                        _pick = "Pick up " + _ingredient
                        if (getattr(world, "item_sanity", False)
                                and _pick not in world._item_sanity_dropped_names):
                            _found.append(CanReachLocation(_pick))
                        else:
                            _found.append(item_sanity_rule(ITEM_SANITY_REGIONS[_pick],
                                                           ep_shutter, _jessie_met))
                    _armed = _blender_route(_armed, And(
                        _jessie_met, *_found,
                        Has("Machete"), Has("Katana"), Has("Hunting Knife"),
                        Has("Book [Blender Manual]"), CanReachRegion("Paradise Plaza")))
                _parts.append(_armed)

        _rule = _parts[0] if len(_parts) == 1 else And(*_parts)
        # A car usable in Leisure Park covers the first 500 kills and their
        # milestones even before the on-foot route has enough region points.
        if _kill_region == "Leisure Park" and _threshold <= 500:
            _lp_car = (_car_in("Leisure Park") if world.options.car_keys
                       else CanReachRegion("Leisure Park"))
            return Or(_rule, _lp_car)
        return _rule

    for _kill_name, _kill_region in ZOMBIE_KILL_REGION_OF.items():
        try:
            _kill_loc = world.multiworld.get_location(_kill_name, world.player)
        except KeyError:
            continue        # not created at this tier
        _threshold = int(re.match(r"Kill (\d+) ", _kill_name).group(1))
        world.set_rule(_kill_loc, _area_kill_rule(_kill_region, _threshold))

    # KillSanity: each kill takes the rule of the area check it is on the
    # way to, so a band of kills shares one rule object.
    for _region, _top in getattr(world, "kill_sanity_tops", {}).items():
        _bands = sorted(ZOMBIE_KILL_TIERS[_region]["genocide"])
        _band_rules = {}
        # Resolving a rule walks its whole tree, so a band is resolved once
        # (by the first kill in it) and its other kills take that result.
        _band_resolved = {}
        for _n in range(1, _top + 1):
            _band = next(_b for _b in _bands if _b >= _n)
            _rule = _band_rules.get(_band)
            if _rule is None:
                _rule = _area_kill_rule(_region, _band)
                _band_rules[_band] = _rule
            _spot = world.multiworld.get_location(
                kill_sanity_location_name(_n, _region), world.player)
            _done = _band_resolved.get(_band)
            if _done is not None and camera_gate(world, _spot, _rule) is _rule:
                _spot.access_rule = _done
                continue
            world.set_rule(_spot, _rule)
            _band_resolved[_band] = _spot.access_rule

    # ItemSanity: the first pickup of an item type needs any area whose
    # default layouts place it. Those files load all through the 72 hours,
    # whatever the game flow, so reaching the area is all it takes -- except
    # inside the EP storefronts, which need the shutters open (under
    # ScoopSanity that is Meet Jessie, so no more than the plaza asks), and
    # anywhere past the Rooftop, which waits for Jessie.
    if getattr(world, "item_sanity", False):
        _jessie = CanReachLocation("Meet Jessie in the Warehouse")
        # Sean is down: the scoop item under ScoopSanity, otherwise the kill
        # itself with the days that bring him out (as the survivors in the
        # theater ask).
        _after_sean = (Has("A Strange Group") if world.options.scoop_sanity else
                       And(Has("DAY2_06_AM"), Has("DAY2_11_AM"), Has("DAY3_00_AM"),
                           CanReachLocation("Defeat Sean")))
        # Kent's day 3 is done (the kill check carries its scoop item or
        # time keys).
        _after_kent = CanReachLocation("Defeat Kent on day 3")
        _items_needed = item_sanity_items_needed(world.options)
        # Items this seed has no source for but a Blender (the check only
        # exists then with Blender Item Logic, see item_sanity_dropped_items).
        _blend_only = (item_sanity_blender_only
                       | item_sanity_layout_off(world.options, world.main_scoops_enabled))

        def _blend_rule(name):
            """A weapon or juice blended from two items, or None when every
            recipe needs a check this seed does not have."""
            _blends = []
            for _pair_names in ITEM_SANITY_BLENDED[name]:
                _inputs = [_j for _i in _pair_names
                           for _j in ITEM_SANITY_BLENDED_MADE.get(_i, (_i,))]
                if any(("Pick up " + _i) in world._item_sanity_dropped_names
                       for _i in _inputs if _i not in ITEM_SANITY_BLENDED_HELD):
                    continue
                # A sent item stands in for the half of the loop that
                # only exists after the game, so the two never wait on
                # each other.
                _pair = [Has(_i) if _i in ITEM_SANITY_BLENDED_HELD
                         else CanReachLocation("Pick up " + _i)
                         for _i in dict.fromkeys(_inputs)]
                # Restricted Item Mode refuses a blended ingredient that
                # has not been sent, the same as a picked-up one.
                if world.options.restricted_item_mode:
                    _pair += [Has(_i) for _i in dict.fromkeys(_pair_names)
                              if _i in ITEM_SANITY_BLENDED_MADE]
                _blends.append(And(*_pair) if len(_pair) > 1 else _pair[0])
            if not _blends:
                return None
            _parts = [_jessie]
            if name not in ITEM_SANITY_BLENDED_NO_BOOK:
                _parts.append(Has("Book [Blender Manual]"))
            _parts += [Or(*[CanReachRegion(_r) for _r in ITEM_SANITY_BLENDER_REGIONS]),
                       Or(*_blends) if len(_blends) > 1 else _blends[0]]
            return And(*_parts)

        for _name, _regions in ITEM_SANITY_REGIONS.items():
            if _name in world._item_sanity_dropped_names:
                continue
            if _name[len("Pick up "):] in _blend_only:
                # Only a Blender makes it in this seed.
                _rule = _blend_rule(_name)
                if _rule is None:
                    raise ValueError(f"{_name} exists with no recipe left to make it")
                if world.options.restricted_item_mode:
                    _rule = And(_rule, Has(_name[len("Pick up "):]))
                world.set_rule(world.multiworld.get_location(_name, world.player), _rule)
                continue
            _hard = ITEM_SANITY_GLITCHED_REGIONS.get(_name, ())
            _rule = (item_sanity_rule([_r for _r in _regions if _r not in _hard],
                                      ep_shutter, _jessie, _after_sean, _after_kent)
                     if _regions else True_())
            if _hard:
                _rule = or_glitched(_rule, item_sanity_rule(list(_hard), ep_shutter, _jessie))
            # Beside an area: the location a dish, part or drop comes from, and
            # the AP items that stand in for a source the world does not offer.
            _needs = ([CanReachLocation(_l) for _l in ITEM_SANITY_REQUIRES_LOCATIONS.get(_name, ())]
                      + [Has(_i) for _i in ITEM_SANITY_REQUIRES_ITEMS.get(_name, ())
                         if _i in _items_needed])
            if _needs:
                _rule = And(_rule, *_needs) if _regions else And(*_needs)
            if world.options.restricted_item_mode and _name == ITEM_SANITY_SAW_BLADE:
                _boxes = [r for r in _regions if r not in ITEM_SANITY_SAW_BLADE_SHELF]
                _shelf = item_sanity_rule(list(ITEM_SANITY_SAW_BLADE_SHELF), ep_shutter, _jessie, _after_sean)
                _box_areas = item_sanity_rule(_boxes, ep_shutter, _jessie, _after_sean)
                # Glitched: a Toolbox can be kicked open without picking it
                # up, so the Toolbox item is not needed for the blades in it.
                _rule = Or(_shelf, or_glitched(And(Has("Toolbox"), _box_areas), _box_areas))
            # Glitched: what lies in the Rooftop's and Entrance Plaza's
            # layouts can be taken during the opening sequence, before any
            # key or Jessie. Only the types the opening is known to hold.
            if (_name in ITEM_SANITY_OPENING
                    and (_name in ITEM_SANITY_OPENING_ANYWHERE
                         or any(r in ("Rooftop", "Entrance Plaza") for r in _regions))):
                _rule = or_glitched(_rule, True_())
            # A weapon blended from two others, with no wait for the carrier
            # or the layout that holds it: normal with Blender Item Logic,
            # glitched without.
            if _name in ITEM_SANITY_BLENDED:
                _blend = _blend_rule(_name)
                if _blend is not None:
                    _rule = _blender_route(_rule, _blend)
            # Restricted Item Mode refuses a pickup of anything not sent yet
            # (ItemRestriction.lua), so the check needs the item as well.
            if world.options.restricted_item_mode:
                _rule = And(_rule, Has(_name[len("Pick up "):]))
            world.set_rule(world.multiworld.get_location(_name, world.player),
                           _rule)

    # Zombie Genocider: the top threshold in every area, which is the same
    # 53,594 kills as clearing all 99 checks and twelve rules instead of 99.
    if world.options.goal.value == 3:
        _tops = [
            CanReachLocation(f"Kill {max(_tiers['genocide'])} zombies in {_region}")
            for _region, _tiers in ZOMBIE_KILL_TIERS.items()
        ]
        world.set_rule(
            world.multiworld.get_location(
                "Zombie Genocider: Kill 53,594 zombies across the mall",
                world.player),
            And(*_tops))

    # Exclude Rescues Above code
    rescue_threshold = world.options.exclude_rescues_above.value
    # The Savior run ends at its target, so a rung above it cannot be earned
    # either: filler only, the same as above the slider.
    if world.options.goal.value == 2:
        rescue_threshold = min(rescue_threshold,
                               world.options.number_of_survivors.value)

    # 48 is every survivor in the mall, so it excludes nothing -- which is how
    # the slider turns itself off, and why there is no separate toggle.
    if rescue_threshold < 48:
        for location in world.multiworld.get_locations(world.player):
            match = re.fullmatch(r"(?:.* - )?Rescue (\d+) survivors", location.name)
            if match and int(match.group(1)) > rescue_threshold:
                location.progress_type = LocationProgressType.EXCLUDED

    # Exclude Levels Above code
    threshold = world.options.exclude_levels_above.value

    # 50 is max level, so it excludes nothing -- the slider's own off switch.
    if threshold < 50:
        for location in world.multiworld.get_locations(world.player):
            name = location.name
            match = re.match(r"Reach Level (\d+)", name)

            if match:
                # re.match ignores the suffix, so this covers the plain
                # "Reach Level 12" and the "Reach Level 20!" achievement
                # milestones in one pass.
                if int(match.group(1)) > threshold:
                    location.progress_type = LocationProgressType.EXCLUDED

            elif name == "Level Max - Reach level 50":
                # Level 50 under a name with no digits in it, so it never
                # matched the regex. It used to sit inside the branch above
                # and could not be reached at all, which left it collectable
                # at every threshold. The outer guard is already threshold<50.
                location.progress_type = LocationProgressType.EXCLUDED


    # --------------------------------------------------------------------
    # Main scoop chain
    # --------------------------------------------------------------------
    # "Meet Jessie in the Warehouse" is a prologue main scoop that
    # always exists (see PROLOGUE_MAIN_SCOOPS). Its rule is set outside
    # the main_scoops_enabled guard so Savior+ScoopSanity still gates it
    # correctly. Other rules that reference it from within the guard are
    # fine because they only run when it's guaranteed to exist.
    world.set_rule(world.multiworld.get_location("Meet Jessie in the Warehouse", world.player), CanReachRegion("Warehouse"))

    # Events — the rest of the main-scoop completion chain. These
    # locations are MAIN_SCOOP category and don't exist when
    # Savior+ScoopSanity is active (main scoops excluded). Skip the
    # block to avoid KeyErrors from get_location on nonexistent names.
    if world.main_scoops_enabled:
        # ScoopSanity overrides this rule per-event in the SCOOP_EVENTS
        # loop below; here is the vanilla path only (story chains from
        # Meet Jessie -> walk Brad through the mall to the safe room).
        world.set_rule(world.multiworld.get_location("Complete Backup for Brad", world.player),
                      And(CanReachLocation("Meet Jessie in the Warehouse"),
                          CanReachRegion("Leisure Park"), CanReachRegion("Paradise Plaza"),
                          CanReachRegion("Food Court")))

        world.set_rule(world.multiworld.get_location("Escort Brad to see Dr Barnaby", world.player),
                      And(CanReachLocation("Complete Backup for Brad"),
                          CanReachRegion("Entrance Plaza"), CanReachRegion("Al Fresca Plaza")))

        world.set_rule(world.multiworld.get_location("Complete Temporary Agreement", world.player), CanReachLocation("Escort Brad to see Dr Barnaby"))

        if not world.options.scoop_sanity:
            world.set_rule(world.multiworld.get_location("Meet back at the Security Room at 6am day 2", world.player), And(Has("DAY2_06_AM"), CanReachLocation("Complete Temporary Agreement")))

            world.set_rule(world.multiworld.get_location("Complete Image in the Monitor", world.player), CanReachLocation("Meet back at the Security Room at 6am day 2"))

        world.set_rule(world.multiworld.get_location("Complete Rescue the Professor", world.player),
                      And(CanReachLocation("Complete Image in the Monitor"),
                          Has("Entrance Plaza - Paradise Plaza Key") if world.options.split_keys else True_()))

        world.set_rule(world.multiworld.get_location("Meet Steven", world.player), And(CanReachLocation("Complete Rescue the Professor"), CanReachRegion("North Plaza"), CanReachRegion("Seon's Food and Stuff")))

        world.set_rule(world.multiworld.get_location("Clean up... Register 6!", world.player), CanReachLocation("Meet Steven"))

        world.set_rule(world.multiworld.get_location("Complete Medicine Run", world.player), CanReachLocation("Clean up... Register 6!"))

        world.set_rule(world.multiworld.get_location("Complete Professor's Past", world.player), And(CanReachLocation("Complete Medicine Run"), Has("DAY2_06_AM"), Has("DAY2_11_AM")))

        world.set_rule(world.multiworld.get_location("Complete Girl Hunting", world.player), CanReachLocation("Complete Professor's Past"))

        world.set_rule(world.multiworld.get_location("Beat up Isabela", world.player), CanReachLocation("Complete Girl Hunting"))

        world.set_rule(world.multiworld.get_location("Complete Promise to Isabela", world.player), And(CanReachLocation("Beat up Isabela"), Has("DAY2_06_AM"), Has("DAY2_11_AM"), Has("DAY3_00_AM")))

        world.set_rule(world.multiworld.get_location("Save Isabela from the zombie", world.player), CanReachLocation("Complete Promise to Isabela"))

        world.set_rule(world.multiworld.get_location("Complete Transporting Isabela", world.player), CanReachLocation("Save Isabela from the zombie"))

        world.set_rule(world.multiworld.get_location("Carry Isabela back to the Security Room", world.player), CanReachLocation("Complete Transporting Isabela"))

        world.set_rule(world.multiworld.get_location("Complete Santa Cabeza", world.player), CanReachLocation("Carry Isabela back to the Security Room"))

        if not world.options.scoop_sanity:
            world.set_rule(world.multiworld.get_location("Meet back at the Security Room at 11am day 3", world.player), And(CanReachLocation("Complete Santa Cabeza"), Has("DAY2_06_AM"), Has("DAY2_11_AM"), Has("DAY3_00_AM"), Has("DAY3_11_AM")))

            world.set_rule(world.multiworld.get_location("Complete Bomb Collector", world.player), And(CanReachLocation("Meet back at the Security Room at 11am day 3"), CanReachRegion("Maintenance Tunnel")))

            # The five bombs are collected during the same run through the
            # tunnel, so they share Bomb Collector's own prerequisite rather
            # than chaining off it -- gating them behind its completion would
            # put them a sphere later than they are actually reachable.
            world.set_rule(world.multiworld.get_location("Bomb Collector - Entrance Plaza Truck", world.player), And(CanReachLocation("Meet back at the Security Room at 11am day 3"), CanReachRegion("Maintenance Tunnel")))
            world.set_rule(world.multiworld.get_location("Bomb Collector - North Plaza Truck", world.player), And(CanReachLocation("Meet back at the Security Room at 11am day 3"), CanReachRegion("Maintenance Tunnel")))
            world.set_rule(world.multiworld.get_location("Bomb Collector - Al Fresca Plaza Truck", world.player), And(CanReachLocation("Meet back at the Security Room at 11am day 3"), CanReachRegion("Maintenance Tunnel")))
            world.set_rule(world.multiworld.get_location("Bomb Collector - Wonderland Plaza Truck", world.player), And(CanReachLocation("Meet back at the Security Room at 11am day 3"), CanReachRegion("Maintenance Tunnel")))
            world.set_rule(world.multiworld.get_location("Bomb Collector - Seon's Food and Stuff Truck", world.player), And(CanReachLocation("Meet back at the Security Room at 11am day 3"), CanReachRegion("Maintenance Tunnel")))

            # He drives the tunnel from the 11am meeting until the case ends, as
            # in the vanilla game. Without ScoopSanity the mod leaves him alone,
            # so he can be missed: the location is excluded (no progression).
            world.multiworld.get_location("Beat Drivin Carlito", world.player).progress_type = LocationProgressType.EXCLUDED
            world.set_rule(world.multiworld.get_location("Beat Drivin Carlito", world.player), And(CanReachLocation("Meet back at the Security Room at 11am day 3"), CanReachRegion("Maintenance Tunnel")))

            world.set_rule(world.multiworld.get_location("Meet back at the Security Room at 5pm day 3", world.player), Or(CanReachLocation("Complete Bomb Collector"), CanReachLocation("Beat Drivin Carlito")))

            world.set_rule(world.multiworld.get_location("Escort Isabela to Carlito's Hideout and have a chat", world.player),
                          And(CanReachLocation("Meet back at the Security Room at 5pm day 3"),
                              CanReachRegion("Carlito's Hideout"),
                              And(Has("Paradise Plaza - Warehouse Key"), Has("Leisure Park - Paradise Plaza Key"), Has("Leisure Park - North Plaza Key"), Has("Carlito's Hideout - North Plaza Key")) if world.options.split_keys else True_()))

        world.set_rule(world.multiworld.get_location("Complete Jessie's Discovery", world.player), CanReachLocation("Escort Isabela to Carlito's Hideout and have a chat"))

        world.set_rule(world.multiworld.get_location("Meet Larry", world.player), And(CanReachLocation("Complete Jessie's Discovery"), CanReachRegion("Meat Processing Area")))

        world.set_rule(world.multiworld.get_location("Complete The Butcher", world.player), CanReachLocation("Meet Larry"))

        if not world.options.scoop_sanity:
            # Vanilla order ends the chain on The Butcher. Under ScoopSanity the
            # chain is shuffled, so Memories is re-pointed at whichever scoop
            # ends up last (see the anchor further down).
            world.set_rule(world.multiworld.get_location("Complete Memories", world.player), CanReachLocation("Complete The Butcher"))

            world.set_rule(world.multiworld.get_location("Head back to the Security Room at the end of day 3", world.player), CanReachLocation("Complete Memories"))

            world.set_rule(world.multiworld.get_location("Witness Special Forces 10pm day 3", world.player), CanReachLocation("Complete Memories"))

        world.set_rule(world.multiworld.get_location("Ending A: Solve all of the cases and be on the helipad at 12pm", world.player), And(CanReachLocation("Complete Memories"), CanReachRegion("Heliport"), Has("DAY2_06_AM"), Has("DAY2_11_AM"), Has("DAY3_00_AM"), Has("DAY3_11_AM"), Has("DAY4_12_PM")))
        # Zombie Jessie waits in the Security Room once every case is done.
        if world.options.goal.value == 0:  # Overtime check: Ending S only
            world.set_rule(world.multiworld.get_location("Snuff Shot J - Kill Zombie Jessie", world.player),
                           And(CanReachLocation("Complete Memories"), CanReachRegion("Security Room")))

    # Overtime rules only apply when goal is Ending S
    if world.options.goal.value == 0:
        # Extra Overtime Keys decides whether any of this sits behind
        # an item. With it off every check still exists -- nothing holds them.
        _gating = bool(world.options.overtime_progression_gating.value)

        world.set_rule(world.multiworld.get_location("Get bit!", world.player), CanReachLocation("Ending A: Solve all of the cases and be on the helipad at 12pm"))

        # Where each ingredient actually is. The items were removed, so this is
        # what ties a hand-in to having been somewhere to pick it up -- Has()
        # used to do that job.
        _where = {
            "Blender": Or(CanReachRegion("Food Court"),
                          CanReachRegion("Al Fresca Plaza"),
                          CanReachRegion("Paradise Plaza")),
            "First Aid Kit": CanReachRegion("Seon's Food and Stuff"),
            "Coffee Filters": CanReachRegion("Security Room"),
            "Magnifying Glass": CanReachRegion("Wonderland Plaza"),
            "Camp Stove": CanReachRegion("Entrance Plaza"),
            "Perfume Bottle": CanReachRegion("Entrance Plaza"),
            "Developing Solution": CanReachRegion("Paradise Plaza"),
            "Cold Spray": CanReachRegion("Paradise Plaza"),
        }
        for _name, _where_rule in _where.items():
            world.set_rule(
                world.multiworld.get_location(f"Find the {_name}", world.player),
                And(CanReachLocation("Get bit!"), _where_rule))
            world.set_rule(
                world.multiworld.get_location(f"Give Isabela the {_name}",
                                              world.player),
                And(CanReachLocation("Get bit!"),
                    CanReachRegion("Carlito's Hideout"), _where_rule))


        # The mission needs all eight ingredients, and each is reachable
        # exactly when its own hand-in is.
        world.set_rule(world.multiworld.get_location("Scramble for a Suppressant", world.player),
                       And(*[CanReachLocation(f"Give Isabela the {_n}")
                             for _n in _where]))

        world.set_rule(world.multiworld.get_location("See the crashed helicopter", world.player), And(CanReachRegion("Leisure Park"), CanReachLocation("Get bit!")))
        # Not in a Spitter Only seed -- spit cannot shoot a helicopter down.
        if not world.spitter_only:
            world.set_rule(world.multiworld.get_location("Hella Copter - Shoot down the Special Forces Helicopter", world.player), CanReachLocation("See the crashed helicopter"))

        world.set_rule(world.multiworld.get_location("Frank sees a sick-ass RC Drone", world.player), CanReachLocation("Get bit!"))

        # She accepts them one at a time, so each hand-in is its own check
        # -- gated on the item, because the mod holds the pickup until then.
        world.set_rule(world.multiworld.get_location("Give Isabela the Generator", world.player), And(CanReachLocation("Scramble for a Suppressant"), CanReachRegion("Carlito's Hideout"), CanReachLocation("See the crashed helicopter")))

        # Queens are handed over after the serum is made.
        _needs_queen = (world.options.restricted_item_mode
                        or world.options.scoop_sanity)
        world.set_rule(world.multiworld.get_location("Give Isabela 1 Queen", world.player), And(CanReachLocation("Scramble for a Suppressant"), CanReachRegion("Carlito's Hideout"), Has("Queen") if _needs_queen else True_()))
        world.set_rule(world.multiworld.get_location("Give Isabela 2 Queens", world.player), And(CanReachLocation("Scramble for a Suppressant"), CanReachRegion("Carlito's Hideout"), Has("Queen") if _needs_queen else True_()))
        world.set_rule(world.multiworld.get_location("Give Isabela 3 Queens", world.player), And(CanReachLocation("Scramble for a Suppressant"), CanReachRegion("Carlito's Hideout"), Has("Queen") if _needs_queen else True_()))
        world.set_rule(world.multiworld.get_location("Give Isabela 4 Queens", world.player), And(CanReachLocation("Scramble for a Suppressant"), CanReachRegion("Carlito's Hideout"), Has("Queen") if _needs_queen else True_()))
        world.set_rule(world.multiworld.get_location("Honey Hunt", world.player), And(CanReachLocation("Scramble for a Suppressant"), Has("Queen") if _needs_queen else True_()))

        world.set_rule(world.multiworld.get_location("Proceed through the cave with Isabela", world.player), CanReachLocation("Honey Hunt"))

        # Isabela refuses to leave without the key, so the tunnel is behind it
        # however the player got to her.
        if _gating:
            for _entrance in ("Carlito's Hideout -> Clock Tower Tunnel",
                              "Leisure Park -> Clock Tower Tunnel"):
                world.set_rule(world.multiworld.get_entrance(_entrance, world.player),
                              Has("Clock Tower Tunnel Key"))

        # The tunnel in the order it is walked: Isabela crawls through the first
        # gate, opens the second, then the lever raises the last one.
        world.set_rule(world.multiworld.get_location("Open Gate 1 in the Clock Tower Tunnel", world.player), CanReachLocation("Proceed through the cave with Isabela"))
        world.set_rule(world.multiworld.get_location("Open Gate 2 in the Clock Tower Tunnel", world.player), CanReachLocation("Open Gate 1 in the Clock Tower Tunnel"))
        world.set_rule(world.multiworld.get_location("Raise the final gate", world.player), CanReachLocation("Open Gate 2 in the Clock Tower Tunnel"))

        world.set_rule(world.multiworld.get_location("Get to the Humvee", world.player), And(Has("Humvee Key") if _gating else True_(), CanReachLocation("Raise the final gate"), CanReachRegion("Clock Tower Tunnel")))

        world.set_rule(world.multiworld.get_location("Fight a tank and win", world.player), CanReachLocation("Get to the Humvee"))

        world.set_rule(world.multiworld.get_location("Ending S: Beat up Brock with your bare fists!", world.player), CanReachLocation("Fight a tank and win"))

        world.set_rule(world.multiworld.get_location("Legendary Soldier - Defeat 10 Special Forces", world.player), And(CanReachRegion("Paradise Plaza"), Has("DAY3_11_AM"), CanReachLocation("Get bit!"), CanReachLocation("Ending A: Solve all of the cases and be on the helipad at 12pm")))
        if "Primus - Defeat 30 Special Forces bare-handed" not in _dropped:
            world.set_rule(world.multiworld.get_location("Primus - Defeat 30 Special Forces bare-handed", world.player), And(CanReachRegion("Paradise Plaza"), Has("DAY3_11_AM"), CanReachLocation("Get bit!"), CanReachLocation("Ending A: Solve all of the cases and be on the helipad at 12pm")))


    # ScoopSanity: gate every event of every scoop uniformly on item
    # received, previous scoop's completion, scoop regions, and the
    # position-level gate. Replaces the vanilla event-to-event chain so
    # randomized order can't strand events behind the vanilla predecessor.
    # Day items aren't checked -- the engine sets time flags on chain advance.
    if world.options.scoop_sanity and world.scoop_order:
        for i, scoop_name in enumerate(world.scoop_order):
            # Any Order drops the chain link: every scoop answers only to
            # meeting Jessie, its own item, its regions and its level gate.
            if world.options.main_scoops_any_order or i == 0:
                prereq = "Meet Jessie in the Warehouse"
            else:
                prereq = SCOOP_COMPLETION_MAP[world.scoop_order[i - 1]]
            regions = SCOOP_REGION_REQUIREMENTS.get(scoop_name, [])
            # The level gates spread a CHAIN across spheres. Choosing the order
            # already does that, and the mod does not enforce them, so keeping
            # them would only put scoops in logic the player can already start.
            level_req = None
            if not world.options.main_scoops_any_order:
                level_req = (SCOOP_POSITION_LEVEL_GATES[i]
                             if i < len(SCOOP_POSITION_LEVEL_GATES)
                             else None)
            for event_name in SCOOP_EVENTS[scoop_name]:
                loc = world.multiworld.get_location(event_name, world.player)
                _scoop_rule = And(Has(scoop_name), CanReachLocation(prereq),
                                  *[CanReachRegion(r) for r in regions])
                if level_req is not None:
                    _scoop_rule = And(_scoop_rule,
                                      CanReachLocation(f"Reach Level {level_req}"))
                if world.options.split_keys:
                    _scoop_rule = And(_scoop_rule,
                                      *[Has(key) for key in
                                        SPLIT_KEY_SCOOP_DOORS.get(scoop_name, ())])
                world.set_rule(loc, _scoop_rule)

        # Complete Memories is the post-chain anchor. In a chain, finishing the
        # last scoop proves every earlier one is done, so it gates on that
        # alone. Any Order breaks that implication -- the last-placed scoop can
        # be taken first -- so there it has to name all of them.
        if world.options.main_scoops_any_order:
            _memories = And(*[CanReachLocation(SCOOP_COMPLETION_MAP[s])
                              for s in world.scoop_order])
        else:
            _memories = CanReachLocation(
                SCOOP_COMPLETION_MAP[world.scoop_order[-1]])
        world.set_rule(world.multiworld.get_location("Complete Memories", world.player),
                      _memories)


    # --------------------------------------------------------------------
    # Survivors
    # --------------------------------------------------------------------
    # Restricted Item Mode makes the player carry an item to some survivors
    # (Orange Juice for Ronald, the Japanese book for the tourists, Paul's
    # extinguisher) so they will follow. Psycho kills them instead, which
    # needs none of it.
    _escort_item_gate = (world.options.restricted_item_mode
                         and not getattr(world, "psycho_mode", False))

    # Survivors in Rooftop
    world.set_rule(_survivor_location(world, "Rescue Jeff Meyer"), CanReachRegion("Rooftop"))
    world.set_rule(_survivor_location(world, "Rescue Natalie Meyer"), CanReachRegion("Rooftop"))

    # Survivors in Paradise Plaza
    world.set_rule(_survivor_location(world, "Rescue Heather Tompkins"), And(CanReachRegion("Paradise Plaza"), (Has("Twin Sisters") if world.options.scoop_sanity else And(Has("DAY2_06_AM"), Has("DAY2_11_AM"), CanReachLocation(_survivor_name(world, "Rescue Ross Folk")), CanReachLocation(_survivor_name(world, "Rescue Tonya Waters"))))))
    world.set_rule(_survivor_location(world, "Rescue Pamela Tompkins"), And(CanReachRegion("Paradise Plaza"), (Has("Twin Sisters") if world.options.scoop_sanity else And(Has("DAY2_06_AM"), Has("DAY2_11_AM"), CanReachLocation(_survivor_name(world, "Rescue Ross Folk")), CanReachLocation(_survivor_name(world, "Rescue Tonya Waters"))))))
    world.set_rule(_survivor_location(world, "Rescue Ronald Shiner"), And(CanReachRegion("Paradise Plaza"), (Has("Orange Juice") if _escort_item_gate else True_()), (Has("Restaurant Man") if world.options.scoop_sanity else And(Has("DAY2_06_AM"), Has("DAY2_11_AM")))))
    world.set_rule(_survivor_location(world, "Rescue Jennifer Gorman"), And(CanReachRegion("Paradise Plaza"), (Has("The Cult") if world.options.scoop_sanity else And(Has("DAY2_06_AM"), Has("DAY2_11_AM")))))
    world.set_rule(_survivor_location(world, "Rescue Tad Hawthorne"), And(CanReachRegion("Paradise Plaza"), CanReachLocation("Defeat Kent on day 3"), (_kent_day("Photographer's Pride") if world.options.scoop_sanity else And(Has("DAY2_06_AM"), Has("DAY2_11_AM"), Has("DAY3_00_AM"), Has("DAY3_11_AM")))))
    world.set_rule(_survivor_location(world, "Rescue Simone Ravendark"), And(CanReachRegion("Paradise Plaza"), (Has("A Woman in Despair") if world.options.scoop_sanity else And(Has("DAY2_06_AM"), Has("DAY2_11_AM"), Has("DAY3_00_AM"), Has("DAY3_11_AM"), CanReachLocation("Complete Santa Cabeza")))))

    # Survivors in Leisure Park
    world.set_rule(_survivor_location(world, "Rescue Sophie Richard"), And(CanReachRegion("Leisure Park"), (Has("The Convicts") if world.options.scoop_sanity else True_())))

    # Survivors in Food Court
    world.set_rule(_survivor_location(world, "Rescue Gil Jiminez"), And(CanReachRegion("Food Court"), (Has("The Drunkard") if world.options.scoop_sanity else And(Has("DAY2_06_AM"), Has("DAY2_11_AM"), Has("DAY3_00_AM")))))

    # Survivors in Al Fresca Plaza
    world.set_rule(_survivor_location(world, "Rescue Aaron Swoop"), And(CanReachRegion("Al Fresca Plaza"), (Has("Barricade Pair") if world.options.scoop_sanity else True_())))
    world.set_rule(_survivor_location(world, "Rescue Burt Thompson"), And(CanReachRegion("Al Fresca Plaza"), (Has("Barricade Pair") if world.options.scoop_sanity else True_())))
    world.set_rule(_survivor_location(world, "Rescue Leah Stein"), And(CanReachRegion("Al Fresca Plaza"), (Has("A Mother's Lament") if world.options.scoop_sanity else True_())))
    world.set_rule(_survivor_location(world, "Rescue Gordon Stalworth"), And(CanReachRegion("Al Fresca Plaza"), (Has("The Coward") if world.options.scoop_sanity else Has("DAY2_06_AM"))))

    # Survivors in Entrance Plaza
    world.set_rule(_survivor_location(world, "Rescue Bill Brenton"), ep_shutter)
    world.set_rule(_survivor_location(world, "Rescue Wayne Blackwell"), And(ep_shutter, (Has("Mark of the Sniper") if world.options.scoop_sanity else And(Has("DAY2_06_AM"), Has("DAY2_11_AM"), CanReachLocation("Meet the Hall Family")))))
    world.set_rule(_survivor_location(world, "Rescue Jolie Wu"), And(ep_shutter, (Has("The Woman Who Didn't Make it") if world.options.scoop_sanity else And(Has("DAY2_06_AM"), Has("DAY2_11_AM")))))
    world.set_rule(_survivor_location(world, "Rescue Rachel Decker"), And(ep_shutter, (Has("The Woman Who Didn't Make it") if world.options.scoop_sanity else And(Has("DAY2_06_AM"), Has("DAY2_11_AM")))))
    world.set_rule(_survivor_location(world, "Rescue Floyd Sanders"), And(ep_shutter, (Has("Antique Lover") if world.options.scoop_sanity else And(Has("DAY2_06_AM"), Has("DAY2_11_AM")))))

    # Survivors in Wonderland Plaza
    # Greg is the one Wonderland survivor with extra logic: he only appears
    # once Adam is beaten, and he opens the passage. Under Split Keys the door
    # has its own key, and without it he will not join -- reaching both areas
    # by another route is not enough.
    # Psycho: the kill is open the moment the passage is, and under Psycho Greg only turns on Frank once he has shown it.
    # The rescue needs both areas and the split key because he has to be escorted; a kill does not. The passage check
    # asks for neither, so asking for them here shut the kill out while the passage was already in logic.
    if getattr(world, "psycho_mode", False):
        world.set_rule(_survivor_location(world, "Rescue Greg Simpson"), CanReachLocation("Mall Worker - Find the secret passageway"))
    else:
        world.set_rule(_survivor_location(world, "Rescue Greg Simpson"), And(CanReachRegion("Wonderland Plaza"), CanReachRegion("Paradise Plaza"), CanReachLocation("Defeat Adam"), (Has("Paradise Plaza - Wonderland Plaza Key") if world.options.split_keys else True_())))
    world.set_rule(_survivor_location(world, "Rescue Yuu Tanaka"), And(CanReachRegion("Wonderland Plaza"), (Has("Book [Japanese Conversation]") if _escort_item_gate else True_()), (Has("Japanese Tourists") if world.options.scoop_sanity else True_())))
    world.set_rule(_survivor_location(world, "Rescue Shinji Kitano"), And(CanReachRegion("Wonderland Plaza"), (Has("Book [Japanese Conversation]") if _escort_item_gate else True_()), (Has("Japanese Tourists") if world.options.scoop_sanity else True_())))
    world.set_rule(_survivor_location(world, "Rescue Tonya Waters"), And(CanReachRegion("Wonderland Plaza"), (Has("Lovers") if world.options.scoop_sanity else Has("DAY2_06_AM"))))
    world.set_rule(_survivor_location(world, "Rescue Ross Folk"), And(CanReachRegion("Wonderland Plaza"), (Has("Lovers") if world.options.scoop_sanity else Has("DAY2_06_AM"))))
    world.set_rule(_survivor_location(world, "Rescue Kay Nelson"), And(CanReachRegion("Wonderland Plaza"), (Has("Above the Law") if world.options.scoop_sanity else And(Has("DAY2_06_AM"), Has("DAY2_11_AM"), CanReachLocation("Defeat Jo")))))
    world.set_rule(_survivor_location(world, "Rescue Lilly Deacon"), And(CanReachRegion("Wonderland Plaza"), (Has("Above the Law") if world.options.scoop_sanity else And(Has("DAY2_06_AM"), Has("DAY2_11_AM"), CanReachLocation("Defeat Jo")))))
    world.set_rule(_survivor_location(world, "Rescue Kelly Carpenter"), And(CanReachRegion("Wonderland Plaza"), (Has("Above the Law") if world.options.scoop_sanity else And(Has("DAY2_06_AM"), Has("DAY2_11_AM"), CanReachLocation("Defeat Jo")))))
    world.set_rule(_survivor_location(world, "Rescue Janet Star"), And(CanReachRegion("Wonderland Plaza"), (Has("Above the Law") if world.options.scoop_sanity else And(Has("DAY2_06_AM"), Has("DAY2_11_AM"), CanReachLocation("Defeat Jo")))))
    world.set_rule(_survivor_location(world, "Rescue Sally Mills"), And(CanReachRegion("Wonderland Plaza"), (Has("Hanging by a Thread") if world.options.scoop_sanity else And(Has("DAY2_06_AM"), Has("DAY2_11_AM")))))
    world.set_rule(_survivor_location(world, "Rescue Nick Evans"), And(CanReachRegion("Wonderland Plaza"), (Has("Hanging by a Thread") if world.options.scoop_sanity else And(Has("DAY2_06_AM"), Has("DAY2_11_AM")))))
    world.set_rule(_survivor_location(world, "Rescue Mindy Baker"), And(CanReachRegion("Wonderland Plaza"), (Has("Long Haired Punk") if world.options.scoop_sanity else And(Has("DAY2_06_AM"), Has("DAY2_11_AM"), Has("DAY3_00_AM"), CanReachLocation("Defeat Paul")))))
    world.set_rule(_survivor_location(world, "Rescue Debbie Willet"), And(CanReachRegion("Wonderland Plaza"), (Has("Long Haired Punk") if world.options.scoop_sanity else And(Has("DAY2_06_AM"), Has("DAY2_11_AM"), Has("DAY3_00_AM"), CanReachLocation("Defeat Paul")))))
    if _survivor_name(world, "Rescue Paul Carson") not in _dropped:
        world.set_rule(_survivor_location(world, "Rescue Paul Carson"), And(CanReachRegion("Wonderland Plaza"), (Has("Fire Extinguisher") if _escort_item_gate and not world.spitter_only else True_()), (Has("Long Haired Punk") if world.options.scoop_sanity else And(Has("DAY2_06_AM"), Has("DAY2_11_AM"), Has("DAY3_00_AM"), CanReachLocation("Defeat Paul")))))
    world.set_rule(_survivor_location(world, "Rescue Leroy McKenna"), And(CanReachRegion("Wonderland Plaza"), (Has("A Sick Man") if world.options.scoop_sanity else And(Has("DAY2_06_AM"), Has("DAY2_11_AM"), Has("DAY3_00_AM")))))
    world.set_rule(_survivor_location(world, "Rescue Susan Walsh"), And(CanReachRegion("Wonderland Plaza"), (Has("The Woman Left Behind") if world.options.scoop_sanity else And(Has("DAY2_06_AM"), Has("DAY2_11_AM"), Has("DAY3_00_AM")))))

    # Survivors in North Plaza
    world.set_rule(_survivor_location(world, "Rescue David Bailey"), And(CanReachRegion("North Plaza"), (Has("Shadow of the North Plaza") if world.options.scoop_sanity else True_())))
    world.set_rule(_survivor_location(world, "Rescue Kindell Johnson"), And(CanReachRegion("North Plaza"), (Has("Dressed for Action") if world.options.scoop_sanity else And(Has("DAY2_06_AM"), Has("DAY2_11_AM"), Has("DAY3_00_AM")))))
    world.set_rule(_survivor_location(world, "Rescue Brett Styles"), And(*[CanReachRegion(_r) for _r in SCOOP_REGION_REQUIREMENTS["Gun Shop Standoff"]], (Has("Gun Shop Standoff") if world.options.scoop_sanity else And(Has("DAY2_06_AM"), Has("DAY2_11_AM"), Has("DAY3_00_AM")))))
    world.set_rule(_survivor_location(world, "Rescue Jonathan Picardson"), And(*[CanReachRegion(_r) for _r in SCOOP_REGION_REQUIREMENTS["Gun Shop Standoff"]], (Has("Gun Shop Standoff") if world.options.scoop_sanity else And(Has("DAY2_06_AM"), Has("DAY2_11_AM"), Has("DAY3_00_AM")))))
    world.set_rule(_survivor_location(world, "Rescue Alyssa Laurent"), And(*[CanReachRegion(_r) for _r in SCOOP_REGION_REQUIREMENTS["Gun Shop Standoff"]], (Has("Gun Shop Standoff") if world.options.scoop_sanity else And(Has("DAY2_06_AM"), Has("DAY2_11_AM"), Has("DAY3_00_AM")))))

    # Survivors locked behind Hatchet Man (requires both North Plaza and Crislip's Home Saloon)
    world.set_rule(_survivor_location(world, "Rescue Josh Manning"), And(CanReachRegion("North Plaza"), CanReachRegion("Crislip's Home Saloon"), (Has("The Hatchet Man") if world.options.scoop_sanity else And(Has("DAY2_06_AM"), CanReachLocation("Defeat Cliff")))))
    world.set_rule(_survivor_location(world, "Rescue Barbara Patterson"), And(CanReachRegion("North Plaza"), CanReachRegion("Crislip's Home Saloon"), (Has("The Hatchet Man") if world.options.scoop_sanity else And(Has("DAY2_06_AM"), CanReachLocation("Defeat Cliff")))))
    world.set_rule(_survivor_location(world, "Rescue Rich Atkins"), And(CanReachRegion("North Plaza"), CanReachRegion("Crislip's Home Saloon"), (Has("The Hatchet Man") if world.options.scoop_sanity else And(Has("DAY2_06_AM"), CanReachLocation("Defeat Cliff")))))

    # Survivors in Colby's Movieland
    world.set_rule(_survivor_location(world, "Rescue Beth Shrake"), And(CanReachRegion("Colby's Movieland"), (Has("A Strange Group") if world.options.scoop_sanity else And(Has("DAY2_06_AM"), Has("DAY2_11_AM"), Has("DAY3_00_AM"), CanReachLocation("Defeat Sean")))))
    world.set_rule(_survivor_location(world, "Rescue Michelle Feltz"), And(CanReachRegion("Colby's Movieland"), (Has("A Strange Group") if world.options.scoop_sanity else And(Has("DAY2_06_AM"), Has("DAY2_11_AM"), Has("DAY3_00_AM"), CanReachLocation("Defeat Sean")))))
    world.set_rule(_survivor_location(world, "Rescue Nathan Crabbe"), And(CanReachRegion("Colby's Movieland"), (Has("A Strange Group") if world.options.scoop_sanity else And(Has("DAY2_06_AM"), Has("DAY2_11_AM"), Has("DAY3_00_AM"), CanReachLocation("Defeat Sean")))))
    world.set_rule(_survivor_location(world, "Rescue Ray Mathison"), And(CanReachRegion("Colby's Movieland"), (Has("A Strange Group") if world.options.scoop_sanity else And(Has("DAY2_06_AM"), Has("DAY2_11_AM"), Has("DAY3_00_AM"), CanReachLocation("Defeat Sean")))))
    world.set_rule(_survivor_location(world, "Rescue Cheryl Jones"), And(CanReachRegion("Colby's Movieland"), (Has("A Strange Group") if world.options.scoop_sanity else And(Has("DAY2_06_AM"), Has("DAY2_11_AM"), Has("DAY3_00_AM"), CanReachLocation("Defeat Sean")))))

    # Each higher count also needs the one below it, so 2000 is never in logic
    # before 1000.
    # With Restricted Items or Car Keys the Tunnel alone is not enough to kill a
    # thousand, so the challenge takes the same rule as the Tunnel area check at
    # 1000 (points gate, plus the SMG under Restricted Items).
    if world.options.restricted_item_mode or world.options.car_keys:
        world.set_rule(world.multiworld.get_location("Zombie Hunter - Kill 1,000 zombies", world.player), _area_kill_rule("Maintenance Tunnel", 1000))
    else:
        world.set_rule(world.multiworld.get_location("Zombie Hunter - Kill 1,000 zombies", world.player), CanReachRegion("Maintenance Tunnel"))
    world.set_rule(world.multiworld.get_location("Zombie Slayer - Kill 2,000 zombies", world.player), And(CanReachRegion("Maintenance Tunnel"), CanReachRegion("North Plaza"), CanReachRegion("Entrance Plaza"), CanReachLocation("Zombie Hunter - Kill 1,000 zombies")))
    if "Zombie Exterminator - Kill 5,000 zombies" not in _dropped:
        world.set_rule(world.multiworld.get_location("Zombie Exterminator - Kill 5,000 zombies", world.player), And(CanReachRegion("Maintenance Tunnel"), CanReachRegion("North Plaza"), CanReachRegion("Entrance Plaza"), CanReachRegion("Wonderland Plaza"), CanReachRegion("Al Fresca Plaza"), CanReachLocation("Zombie Slayer - Kill 2,000 zombies")))
    if "Zombie Killer - Kill 10,000 zombies" not in _dropped:
        world.set_rule(world.multiworld.get_location("Zombie Killer - Kill 10,000 zombies", world.player), And(CanReachRegion("Maintenance Tunnel"), CanReachRegion("North Plaza"), CanReachRegion("Entrance Plaza"), CanReachRegion("Wonderland Plaza"), CanReachRegion("Al Fresca Plaza"), CanReachLocation("Zombie Exterminator - Kill 5,000 zombies"), ending_a_rule))
    # Glitched: the distance adds up wherever Frank walks, so getting out of
    # the Security Room and Rooftop is enough.
    world.set_rule(world.multiworld.get_location("Quarter Marathon Runner - Cover a distance of 6.55 miles", world.player), or_glitched(And(CanReachRegion("Leisure Park"), CanReachRegion("Al Fresca Plaza"), CanReachRegion("Wonderland Plaza"), CanReachRegion("North Plaza"), CanReachRegion("Entrance Plaza"), CanReachRegion("Food Court"), CanReachRegion("Paradise Plaza"), CanReachRegion("Seon's Food and Stuff"), CanReachRegion("Crislip's Home Saloon"), CanReachRegion("Colby's Movieland")), CanReachRegion("Warehouse")))
    # A PP Bonus check now, so it is absent when that option is off. The
    # plates are shot down from the tables. Spitter Only spits them down at
    # extra range and needs no gun; every other mode needs access to one, for
    # each plate and for the all-plates check.
    if world.options.pp_bonus_locations:
        _plate_rule = CanReachRegion("Food Court")
        if not world.spitter_only:
            _plate_rule = And(_plate_rule, _plate_gun_access(world))
        _plate_names = ["Destroy all of the wall plates in the Food Court"]
        for _pe in AP_TRIGGER_LOCATIONS:
            if _pe.get("id") == "pp_food_court_dish":
                _plate_names += [i["name"] for i in _pe.get("instances", []) if i.get("name")]
        for _pn in _plate_names:
            try:
                _pl = world.multiworld.get_location(_pn, world.player)
            except KeyError:
                continue
            world.set_rule(_pl, _plate_rule)

    # --------------------------------------------------------------------
    # --------------------------------------------------------------------
    # Psychopaths
    world.set_rule(world.multiworld.get_location("Watch the convicts kill that poor guy", world.player), And(CanReachRegion("Leisure Park"), (Has("The Convicts") if world.options.scoop_sanity else True_())))
    world.set_rule(world.multiworld.get_location("Defeat the convicts", world.player), CanReachLocation("Watch the convicts kill that poor guy"))

    world.set_rule(world.multiworld.get_location("Meet Cletus", world.player), And(CanReachRegion("North Plaza"), (Has("Cletus") if world.options.scoop_sanity else True_())))
    world.set_rule(world.multiworld.get_location("Defeat Cletus", world.player), CanReachLocation("Meet Cletus"))

    world.set_rule(world.multiworld.get_location("Meet Adam", world.player), And(CanReachRegion("Wonderland Plaza"), (Has("Out of Control") if world.options.scoop_sanity else True_())))
    world.set_rule(world.multiworld.get_location("Defeat Adam", world.player), CanReachLocation("Meet Adam"))

    world.set_rule(world.multiworld.get_location("Meet Cliff", world.player), (And(CanReachRegion("Crislip's Home Saloon"), CanReachRegion("North Plaza"), Has("The Hatchet Man")) if world.options.scoop_sanity else And(CanReachRegion("Crislip's Home Saloon"), Has("DAY2_06_AM"))))
    world.set_rule(world.multiworld.get_location("Defeat Cliff", world.player), CanReachLocation("Meet Cliff"))

    world.set_rule(world.multiworld.get_location("Meet Jo", world.player), And(CanReachRegion("Wonderland Plaza"), (Has("Above the Law") if world.options.scoop_sanity else And(Has("DAY2_06_AM"), Has("DAY2_11_AM")))))
    world.set_rule(world.multiworld.get_location("Defeat Jo", world.player), CanReachLocation("Meet Jo"))

    world.set_rule(world.multiworld.get_location("Meet the Hall Family", world.player), And(CanReachRegion("Entrance Plaza"), (Has("Mark of the Sniper") if world.options.scoop_sanity else And(Has("DAY2_06_AM"), Has("DAY2_11_AM")))))
    world.set_rule(world.multiworld.get_location("Defeat Roger and Jack (and Thomas if you want) and chat with Wayne", world.player), And(CanReachLocation("Meet the Hall Family"), (ep_shutter if world.options.scoop_sanity else True_())))

    world.set_rule(world.multiworld.get_location("Witness Sean in Paradise Plaza", world.player), And(CanReachRegion("Paradise Plaza"), (Or(Has("The Cult"), Has("A Strange Group")) if world.options.scoop_sanity else And(Has("DAY2_06_AM"), Has("DAY2_11_AM")))))
    world.set_rule(world.multiworld.get_location("Get grabbed by the raincoats", world.player), CanReachLocation("Witness Sean in Paradise Plaza"))
    world.set_rule(world.multiworld.get_location("Meet Sean", world.player), And(CanReachRegion("Colby's Movieland"), (Has("A Strange Group") if world.options.scoop_sanity else And(Has("DAY2_06_AM"), Has("DAY2_11_AM"), Has("DAY3_00_AM")))))
    world.set_rule(world.multiworld.get_location("Defeat Sean", world.player), CanReachLocation("Meet Sean"))

    world.set_rule(world.multiworld.get_location("Meet Paul", world.player), And(CanReachRegion("Wonderland Plaza"), (Has("Long Haired Punk") if world.options.scoop_sanity else And(Has("DAY2_06_AM"), Has("DAY2_11_AM"), Has("DAY3_00_AM")))))
    world.set_rule(world.multiworld.get_location("Defeat Paul", world.player), CanReachLocation("Meet Paul"))

    # Under ScoopSanity each of Kent's days needs only its own item and
    # Paradise Plaza: the mod plays them in whatever order they arrive.
    # Without ScoopSanity the vanilla schedule applies, so the days stay
    # chained on each other and on their time keys.
    world.set_rule(world.multiworld.get_location("Meet Kent on day 1", world.player), And(CanReachRegion("Paradise Plaza"), (_kent_day("Cut from the Same Cloth") if world.options.scoop_sanity else True_())))
    world.set_rule(world.multiworld.get_location("Complete Kent's day 1 photoshoot", world.player), CanReachLocation("Meet Kent on day 1"))
    # Day 2's shoot wants an OUTTAKE photo worth 500 PP, taken before Frank
    # talks to Kent. A novelty mask on a zombie is the usual way, but Spitter
    # Only cannot put one on. Three scoops
    # hand the player a shot instead: Ronald right after meeting him, Gil right
    # after meeting him, and Paul once he is beaten. Ronald and Gil turn
    # hostile in Psycho. Without ScoopSanity the shoot is at noon on day 2,
    # and Gil and Paul only appear on day 3, so only Ronald is in time.
    _outtake = [] if world.spitter_only else [
        Has("Novelty Mask (Bear)"), Has("Novelty Mask (Servbot)"), Has("Novelty Mask (Horse)"),
        And(Has("Novelty Mask (Ghoul)"), CanReachRegion("Entrance Plaza")),
    ]
    if not world.psycho_mode:
        _outtake.append(And(CanReachRegion("Paradise Plaza"),
                            Has("Restaurant Man") if world.options.scoop_sanity
                            else And(Has("DAY2_06_AM"), Has("DAY2_11_AM"))))
    if world.options.scoop_sanity:
        _outtake.append(CanReachLocation("Defeat Paul"))
        if not world.psycho_mode:
            _outtake.append(And(CanReachRegion("Food Court"), Has("The Drunkard")))
    world.set_rule(world.multiworld.get_location("Meet Kent on day 2", world.player), And(CanReachRegion("Paradise Plaza"), (Or(*_outtake) if world.options.restricted_item_mode else True_()), (_kent_day("Photo Challenge") if world.options.scoop_sanity else And(CanReachLocation("Complete Kent's day 1 photoshoot"), Has("DAY2_06_AM"), Has("DAY2_11_AM")))))
    world.set_rule(world.multiworld.get_location("Complete Kent's day 2 photoshoot", world.player), CanReachLocation("Meet Kent on day 2"))
    world.set_rule(world.multiworld.get_location("Meet Kent on day 3", world.player), And(CanReachRegion("Paradise Plaza"), (_kent_day("Photographer's Pride") if world.options.scoop_sanity else And(CanReachLocation("Complete Kent's day 2 photoshoot"), Has("DAY2_06_AM"), Has("DAY2_11_AM"), Has("DAY3_00_AM"), Has("DAY3_11_AM")))))
    world.set_rule(world.multiworld.get_location("Defeat Kent on day 3", world.player), CanReachLocation("Meet Kent on day 3"))

    # Psychopath encounter / photograph / kill lists.
    # Steven and Larry are MAIN_SCOOP-category locations (tied to the
    # Medicine Run and The Butcher story missions). When main scoops are
    # disabled (Savior+ScoopSanity), those locations don't exist, so we
    # drop them from these challenge rule lists. With 10 remaining
    # psycho events (7 meet + 3 Hall Family; or 7 kill + 3 Hall Family),
    # the psychopath photo and kill checks (up to 8 photos, 10 kills) remain
    # achievable.
    meet_psycho_names = [
        "Meet Cletus", "Meet Adam", "Meet Sean", "Meet Jo", "Meet Cliff",
        "Meet Paul", "Meet Kent on day 3",
    ]
    photograph_psychos = [
        ("Meet Cletus", 1), ("Meet Adam", 1), ("Meet Cliff", 1),
        ("Meet Jo", 1), ("Meet the Hall Family", 3), ("Meet Sean", 1),
        ("Meet Paul", 1), ("Meet Kent on day 3", 1),
    ]
    kill_psychos = [
        ("Defeat Cletus", 1), ("Defeat Adam", 1), ("Defeat Cliff", 1),
        ("Defeat Jo", 1), ("Defeat Roger and Jack (and Thomas if you want) and chat with Wayne", 3),
        ("Defeat Sean", 1), ("Defeat Paul", 1), ("Defeat Kent on day 3", 1),
    ]
    if world.main_scoops_enabled:
        meet_psycho_names.extend(["Meet Steven", "Meet Larry"])
        photograph_psychos.extend([("Meet Steven", 1), ("Meet Larry", 1)])
        kill_psychos.extend([("Clean up... Register 6!", 1), ("Complete The Butcher", 1)])

    world.set_rule(world.multiworld.get_location("Self Defense - Defeat a psychopath", world.player),
                  Or(*[CanReachLocation(n) for n in meet_psycho_names]))
    # AtLeast counts children that pass, so an encounter worth 3 psychos is
    # simply listed three times; a weight of 0 drops out on its own.
    for _name, _n in (("Psycho Photo - Photograph 4 psychopaths", 4), ("Mad House - Photograph 8 psychopaths", 8)):
        world.set_rule(world.multiworld.get_location(_name, world.player),
                       AtLeast(_n, *[CanReachLocation(p) for p, c in photograph_psychos for _ in range(c)]))
    # Ten is every psychopath without the main scoops (Thomas counted with
    # the Hall family; the game does count his kill), so Punisher needs them
    # all there. Where Thomas can be saved instead, he is not a sure kill and
    # Punisher needs another psychopath in his place.
    for _name, _n in (("Peace Keeper - Defeat 5 psychopaths", 5), ("Punisher - Defeat 10 psychopaths", 10)):
        world.set_rule(world.multiworld.get_location(_name, world.player),
                       AtLeast(_n, *[CanReachLocation(p) for p, c in kill_psychos for _ in range(c)]))
    # Rampage (100 kills with a rocket launcher). The Blender turns a Mega Buster and a Fire
    # Extinguisher, or a Propane Tank and a Handgun, into one long before
    # Overtime. With Blender Item Logic that is a normal route on every goal;
    # without it the launcher comes from Overtime alone, and a goal without
    # Overtime drops the check.
    #
    # Obtaining an ingredient differs by mode: without Restricted you can pick
    # one off the floor, so being sent it OR being able to walk to it is
    # enough. Restricted can only use what it was sent, and still has to go
    # and collect it, so it needs both.
    _restricted = bool(world.options.restricted_item_mode)

    # Every area a fire extinguisher is confirmed to stay in. NOT the
    # Warehouse: the one Frank drops in the Jessie cutscene despawns early in
    # the run, so a rule leaning on it promises something that is not there.
    FIRE_EXTINGUISHER_AREAS = ("Al Fresca Plaza", "Food Court",
                               "Crislip's Home Saloon",
                               "Seon's Food and Stuff", "Wonderland Plaza")

    def _obtainable(item_name, *regions):
        if len(regions) > 1:
            somewhere = Or(*[CanReachRegion(r) for r in regions])
        else:
            somewhere = CanReachRegion(regions[0])
        if _restricted:
            return And(Has(item_name), somewhere)
        return Or(Has(item_name), somewhere)

    # A hundred kills need an area that holds that many: one whose 100 kill
    # check exists even on the easy tier.
    _rpg_kill_area = Or(*[CanReachRegion(r) for r, tiers in ZOMBIE_KILL_TIERS.items()
                          if 100 in tiers.get("easy", [])])
    # Every blend needs the book, a Blender (past Jessie, as for the
    # ItemSanity blends), and under Restricted the launcher sent, since the
    # Blender's output cannot be picked up either.
    _rpg_common = [Has("Book [Blender Manual]"), CanReachLocation("Meet Jessie in the Warehouse"),
                   Or(*[CanReachRegion(r) for r in ITEM_SANITY_BLENDER_REGIONS])]
    if _restricted:
        _rpg_common.append(Has("Rocket Launcher"))
    # A Mega Buster and a Fire Extinguisher, carried to any Blender.
    _rpg_buster = And(_obtainable("Mega Buster", "Colby's Movieland"),
                      _obtainable("Fire Extinguisher", *FIRE_EXTINGUISHER_AREAS),
                      *_rpg_common, _rpg_kill_area)
    # A Propane Tank and a Handgun, both in Al Fresca Plaza and Colby's.
    # Restricted Items needs both sent: the tank cannot be picked up
    # otherwise, and a seed whose pool holds no tank has no such route. (The
    # Molotov Cocktail recipe is no extra route: a Molotov is itself blended.)
    _rpg_propane = [Or(CanReachRegion("Al Fresca Plaza"), CanReachRegion("Colby's Movieland"))]
    if _restricted:
        _rpg_propane += [Has("Propane Tank"), Has("Handgun")]
    _rpg_propane = And(*_rpg_propane, *_rpg_common, _rpg_kill_area)
    _rpg_blend = Or(_rpg_buster, _rpg_propane)

    if world.options.goal.value == 0:
        # Overtime is the other way to find one -- Ending S only, and naming
        # "Get bit!" on any other goal would not resolve.
        _rpg_ot = [CanReachLocation("Get bit!")]
        if _restricted:
            _rpg_ot.append(Has("Rocket Launcher"))
        _rpg_rule = _blender_route(And(*_rpg_ot), _rpg_blend)
    else:
        # Only reached with Blender Item Logic: without it the check is
        # dropped (_blender_dropped_names).
        _rpg_rule = _rpg_blend

    if "Rampage - Defeat 100 enemies with a rocket launcher" not in _dropped:
        world.set_rule(world.multiworld.get_location("Rampage - Defeat 100 enemies with a rocket launcher", world.player), _rpg_rule)

    if "Raining Zombies - Knock aside 10 zombies with a parasol" not in _dropped:
        world.set_rule(world.multiworld.get_location("Raining Zombies - Knock aside 10 zombies with a parasol", world.player), (And(Or(CanReachRegion("Entrance Plaza"), CanReachRegion("Al Fresca Plaza"), CanReachRegion("Crislip's Home Saloon")), Has("Parasol")) if world.options.restricted_item_mode else Or(CanReachRegion("Entrance Plaza"), CanReachRegion("Al Fresca Plaza"), CanReachRegion("Crislip's Home Saloon"), And(Has("Parasol"), CanReachRegion("Paradise Plaza")))))
    world.set_rule(world.multiworld.get_location("Not Interested - Defeat at least 50 cultists", world.player), And(CanReachRegion("Paradise Plaza"), CanReachLocation("Witness Sean in Paradise Plaza")))
    world.set_rule(world.multiworld.get_location("No, Thank You - Defeat at least 100 cultists", world.player), And(CanReachRegion("Paradise Plaza"), CanReachLocation("Witness Sean in Paradise Plaza")))
    # Needs survivors alive and willing to follow, which Psycho does
    # not allow. create_region drops these, so do not rule them either.
    if not world.psycho_mode:
        _escort_regions = And(CanReachRegion("Paradise Plaza"), CanReachRegion("Al Fresca Plaza"), CanReachLocation("Defeat Jo"), CanReachRegion("Food Court"), CanReachRegion("Entrance Plaza"))
        # Each survivor counts through their own rescue check, which already
        # holds their scoop (ScoopSanity), their area and any item or Camera
        # they need. Counting scoops alone let a seed pass with survivors
        # that could not be recruited.
        def _escort_pool(women_only):
            return [CanReachLocation("Rescue " + _n)
                    for _sc in SCOOP_SURVIVORS.values() for _n, _f in _sc
                    if (_f or not women_only) and "Rescue " + _n not in _dropped]
        _day_gate = And(Has("DAY2_06_AM"), Has("DAY2_11_AM"))
        world.set_rule(world.multiworld.get_location("Tour Guide - Escort 8 survivors at once", world.player), And(_escort_regions, _day_gate, AtLeast(8, *_escort_pool(False))))
        world.set_rule(world.multiworld.get_location("The Grateful Eight - Escort 8 female survivors at once", world.player), And(_escort_regions, _day_gate, AtLeast(8, *_escort_pool(True))))
    # Car Keys moves the vehicle challenges behind the key for a vehicle that
    # is actually in the region. Leisure Park parks the sports car and a
    # motorcycle; the Maintenance Tunnels have the sedan and the box truck; the
    # motorcycle also turns up in North Plaza (see _north_plaza_bike). Cars
    # that are not parked where they are needed do not count, except the one
    # drive over the Tunnel ramp that the jump allows.
    if world.options.car_keys:
        # The ramp is in Leisure Park and only these two can take it.
        _jump_alts = [And(Has("Sports Car Key"), CanReachRegion("Leisure Park")),
                      _north_plaza_bike()]
        if not world.options.door_randomizer:
            # The sedan or truck is fetched from the Tunnel and driven up the
            # ramp. Under Split Keys that ramp is the one door that counts.
            _ramp = (Has("Leisure Park - Maintenance Tunnel Key")
                     if world.options.split_keys else _ramp_to_park)
            _jump_alts.append(And(CanReachRegion("Maintenance Tunnel"),
                                  Or(Has("Sedan Key"), Has("Truck Key")),
                                  CanReachRegion("Leisure Park"), _ramp))
        _jump_rule = Or(*_jump_alts)
        _kill_rule = Or(_car_in("Leisure Park"), _car_in("Maintenance Tunnel"),
                        _north_plaza_bike())
    else:
        _jump_rule = CanReachRegion("Leisure Park")
        _kill_rule = Or(CanReachRegion("Maintenance Tunnel"), CanReachRegion("Leisure Park"),
                        _north_plaza_bike())
    world.set_rule(world.multiworld.get_location("Stunt Rider - Jump a vehicle 33 feet", world.player), _jump_rule)
    if "Strike! - Bowl over 5 zombies with one ball" not in _dropped:
        world.set_rule(world.multiworld.get_location("Strike! - Bowl over 5 zombies with one ball", world.player), (And(Or(CanReachRegion("Paradise Plaza"), CanReachRegion("Wonderland Plaza")), Has("Bowling Ball")) if world.options.restricted_item_mode else Or(CanReachRegion("Paradise Plaza"), CanReachRegion("Wonderland Plaza"), And(Has("Bowling Ball"), Or(CanReachRegion("Paradise Plaza"), CanReachRegion("Entrance Plaza"))))))
        world.set_rule(world.multiworld.get_location("Nice Shot! - Hit a golf ball 100 meters", world.player), (And(Or(CanReachRegion("Paradise Plaza"), CanReachRegion("Entrance Plaza")), Has("Golf Club")) if world.options.restricted_item_mode else Or(CanReachRegion("Paradise Plaza"), CanReachRegion("Entrance Plaza"), And(Has("Golf Club"), CanReachRegion("Rooftop")))))

    # --------------------------------------------------------------------
    # --------------------------------------------------------------------
    # Challenges
    world.set_rule(world.multiworld.get_location("Reach Level 10!", world.player), CanReachLocation("Reach Level 10"))
    world.set_rule(world.multiworld.get_location("Reach Level 20!", world.player), CanReachLocation("Reach Level 20"))
    world.set_rule(world.multiworld.get_location("Reach Level 30!", world.player), CanReachLocation("Reach Level 30"))
    world.set_rule(world.multiworld.get_location("Reach Level 40!", world.player), CanReachLocation("Reach Level 40"))
    world.set_rule(world.multiworld.get_location("Level Max - Reach level 50", world.player), CanReachLocation("Reach Level 50"))
    world.set_rule(world.multiworld.get_location("Road Rage - Kill 500 zombies with vehicles", world.player), _kill_rule)
    world.set_rule(world.multiworld.get_location("Road Warrior - Kill 1,000 zombies with vehicles", world.player), _kill_rule)
    if _kent_progressive:
        all_side_scoops = [_s for _s in SURVIVOR_SCOOP_NAMES + PSYCHOPATH_SCOOP_NAMES
                           if _s not in KENT_DAYS]
        all_side_scoops_rule = And(HasAll(*all_side_scoops), Has(PROGRESSIVE_KENT, len(KENT_DAYS)))
    else:
        all_side_scoops_rule = HasAll(*(SURVIVOR_SCOOP_NAMES + PSYCHOPATH_SCOOP_NAMES))
    # The survivor-count milestones need nearly every late-game scoop. The
    # two big ones are kept to filler, since they only open once most of the
    # run is solved.
    # Joining needs survivors alive and willing to follow, which Psycho does
    # not allow. create_region drops that one, so do not rule it either.
    # Spitter Only has 47 in place of 48: Paul cannot join there.
    _join_name = ("Pied Piper - Get 47 survivors to join" if world.spitter_only
                  else "Pied Piper - Get 48 survivors to join")
    if not world.psycho_mode:
        world.set_rule(world.multiworld.get_location(_join_name, world.player), And(CanReachRegion("Paradise Plaza"), Has("DAY2_06_AM"), Has("DAY2_11_AM"), Has("DAY3_00_AM"), Has("DAY3_11_AM"), CanReachLocation("Defeat Kent on day 3"), CanReachLocation("Defeat Cliff"), CanReachLocation("Defeat Jo"), CanReachLocation("Defeat Adam"), CanReachLocation("Defeat Sean"), CanReachLocation("Defeat Roger and Jack (and Thomas if you want) and chat with Wayne"), CanReachLocation("Defeat Paul"), (And(all_side_scoops_rule, ending_a_rule) if world.options.scoop_sanity else True_())))
        world.multiworld.get_location(_join_name, world.player).progress_type = LocationProgressType.EXCLUDED
    # Under ScoopSanity it is set with the rescue ladder below instead.
    if not world.options.scoop_sanity:
        world.set_rule(world.multiworld.get_location("Meet and Greet - Encounter 10 survivors", world.player), And(CanReachRegion("Paradise Plaza"), Has("DAY2_06_AM"), Has("DAY2_11_AM"), Has("DAY3_00_AM"), Has("DAY3_11_AM"), CanReachLocation("Defeat Kent on day 3"), CanReachLocation("Defeat Cliff"), CanReachLocation("Defeat Jo"), CanReachLocation("Defeat Adam"), CanReachLocation("Defeat Sean"), CanReachLocation("Defeat Roger and Jack (and Thomas if you want) and chat with Wayne"), CanReachLocation("Defeat Paul")))
    world.set_rule(world.multiworld.get_location("Social Butterfly - Encounter 50 survivors", world.player), And(CanReachRegion("Paradise Plaza"), Has("DAY2_06_AM"), Has("DAY2_11_AM"), Has("DAY3_00_AM"), Has("DAY3_11_AM"), CanReachLocation("Defeat Kent on day 3"), CanReachLocation("Defeat Cliff"), CanReachLocation("Defeat Jo"), CanReachLocation("Defeat Adam"), CanReachLocation("Defeat Sean"), CanReachLocation("Defeat Roger and Jack (and Thomas if you want) and chat with Wayne"), CanReachLocation("Defeat Paul"), (And(all_side_scoops_rule, ending_a_rule) if world.options.scoop_sanity else True_())))
    world.multiworld.get_location("Social Butterfly - Encounter 50 survivors", world.player).progress_type = LocationProgressType.EXCLUDED
    # The rescue ladder, or the kill ladder in its place. Only one of the two
    # sets of locations exists in a seed, and both count to the same numbers.
    if world.psycho_mode:
        _kill_locs = [CanReachLocation(_l) for _l in world.ALL_KILL_LOCATIONS
                      if _l not in _dropped]
        for _n in SURVIVOR_MILESTONES:
            world.set_rule(
                world.multiworld.get_location("Kill {} survivors".format(_n),
                                              world.player),
                AtLeast(_n, *_kill_locs))
            # The run ends the moment the kill goal is met, so a rung above
            # it cannot be earned: filler only, like rescues above the cap.
            if _n > world.options.number_of_kills.value:
                world.multiworld.get_location(
                    "Kill {} survivors".format(_n),
                    world.player).progress_type = LocationProgressType.EXCLUDED
        # Every target is met before it is killed.
        if world.options.scoop_sanity:
            world.set_rule(world.multiworld.get_location("Meet and Greet - Encounter 10 survivors", world.player),
                           AtLeast(10, *_kill_locs))
    else:
        # Paul is not rescuable in Spitter Only, so he cannot count toward
        # a milestone either.
        _rescue_locs = [CanReachLocation(_l) for _l in world.ALL_RESCUE_LOCATIONS
                        if _l not in _dropped]
        for _n in SURVIVOR_MILESTONES:
            if milestone_name("Rescue {} survivors".format(_n)) in _dropped:
                continue
            world.set_rule(
                world.multiworld.get_location(milestone_name("Rescue {} survivors".format(_n)),
                                              world.player),
                AtLeast(_n, *_rescue_locs))
        # Under ScoopSanity each survivor is armed by their own scoop, so ten
        # can be met long before the story is done. Every rescue is an
        # encounter first.
        if world.options.scoop_sanity:
            world.set_rule(world.multiworld.get_location("Meet and Greet - Encounter 10 survivors", world.player),
                           AtLeast(10, *_rescue_locs))

    # Photograph 10 / 30 survivors count survivors the way the rescue ladder
    # does: each survivor whose own check is reachable is one that can be
    # photographed. That already holds the scoop item (ScoopSanity), the day
    # and the area.
    #
    # Some people can be photographed without being among those: eleven in
    # the opening sequence who cannot be saved, and Otis and Jessie, who are
    # always in the Security Room. The eleven only count when the Camera is
    # in hand during the opening, which means no Camera Item or one the
    # player starts with. Otherwise it can arrive any time after, so only
    # the two in the Security Room are counted.
    _photo_locs = [CanReachLocation(_l) for _l in
                   (world.ALL_KILL_LOCATIONS if world.psycho_mode
                    else world.ALL_RESCUE_LOCATIONS)
                   if _l not in _dropped]
    _camera_start = (not world.options.camera_item) or _camera_from_the_start(world)
    _photo_free = SECURITY_ROOM_PHOTO_SUBJECTS + (
        OPENING_PHOTO_SUBJECTS if _camera_start else 0)
    if "Census Taker - Photograph 30 survivors" not in _dropped:
        world.set_rule(world.multiworld.get_location("Census Taker - Photograph 30 survivors", world.player),
                       AtLeast(30 - _photo_free, *_photo_locs))
    if _photo_free < 10 and "Portraiture - Photograph 10 survivors" not in _dropped:
        world.set_rule(world.multiworld.get_location("Portraiture - Photograph 10 survivors", world.player),
                       AtLeast(10 - _photo_free, *_photo_locs))

    # Challenge locations default to sphere 0 via the blanket rule above.
    # Falling far enough is awkward to arrange at the start, so this one is
    # pushed behind the Warehouse instead of being an early-game filler
    # slot nobody can identify (#14).
    # Glitched: the opening sequence has a drop high enough.
    world.set_rule(world.multiworld.get_location("Freefall - Drop from 16 feet", world.player), or_glitched(CanReachRegion("Warehouse"), True_()))
    # Bare-hand kills want the mall open and Jessie met, not a hundred
    # punches in the Warehouse. Any mall area with zombies counts: with Door
    # Randomizer on, Paradise Plaza can come late. 100 also wants a quick-kill
    # move or the levels for a stronger punch. With skills off the pool the
    # moves come from levels, so Level 20 is the only route.
    # Glitched: the Warehouse has zombies enough with nothing.
    _mall_zombies = Or(*[CanReachRegion(r) for r in ZOMBIE_KILL_TIERS if r != "Warehouse"])
    _hand_open = And(_mall_zombies, CanReachLocation("Meet Jessie in the Warehouse"))
    _hand_any = Or(*[CanReachRegion(r) for r in ZOMBIE_KILL_TIERS])
    _quick_kill = CanReachLocation("Reach Level 20")
    if bool(world.options.enable_skill_items) and world.options.vanilla_progression.value == 1:
        _quick_kill = Or(Has("Disembowel"), Has("Jump Kick"), Has("Roundhouse Kick"), _quick_kill)
    if "Karate Pro - Kill 50 zombies by hand" not in _dropped:
        world.set_rule(world.multiworld.get_location("Karate Pro - Kill 50 zombies by hand", world.player),
                       or_glitched(_hand_open, _hand_any))
    if "Karate Champ - Kill 100 zombies by hand" not in _dropped:
        world.set_rule(world.multiworld.get_location("Karate Champ - Kill 100 zombies by hand", world.player),
                       or_glitched(And(_hand_open, _quick_kill), _hand_any))
    # Ten zombies in novelty masks. The Ghoul mask is stocked in Entrance
    # Plaza, the other three in Paradise Plaza; either plaza has the zombies.
    if "Costume Party - Put novelty masks on 10 zombies" not in _dropped:
        world.set_rule(world.multiworld.get_location("Costume Party - Put novelty masks on 10 zombies", world.player),
                       (Or(And(CanReachRegion("Entrance Plaza"), Has("Novelty Mask (Ghoul)")),
                           And(CanReachRegion("Paradise Plaza"),
                               Or(Has("Novelty Mask (Bear)"), Has("Novelty Mask (Servbot)"), Has("Novelty Mask (Horse)"))))
                        if world.options.restricted_item_mode
                        else Or(CanReachRegion("Entrance Plaza"), CanReachRegion("Paradise Plaza"))))
    # The bullet counts also want the player out in the mall with Jessie met.
    # A gun item alone used to put both in logic from the Rooftop, which left
    # nothing to do there but shoot at the sky for minutes on end.
    if "Taking Aim - Fire 30 bullets" not in _dropped:
        _bullets_open = And(CanReachLocation("Meet Jessie in the Warehouse"),
                            Or(CanReachRegion("Paradise Plaza"), CanReachRegion("Entrance Plaza")))
        # Glitched: any zone that stocks a gun, with that gun to fire, and no
        # wait for Jessie. Restricted Items needs the gun sent as well; the
        # rest finds one on the floor. A Machine Gun blended from two SMGs is
        # covered by the SMG itself.
        _pistol_zones = ("Paradise Plaza", "Al Fresca Plaza", "Wonderland Plaza", "North Plaza")
        _smg_zones = SMG_AREAS
        _any_zone = sorted(set(_pistol_zones + _smg_zones))
        if world.options.restricted_item_mode:
            _gun_alts = [
                And(Has("Handgun"), Or(*[CanReachRegion(r) for r in _pistol_zones])),
                And(Or(Has("Shotgun"), Has("Sniper Rifle")), CanReachRegion("North Plaza")),
            ]
            if not world.options.door_randomizer:
                _gun_alts.append(And(Has("Submachine Gun"), Or(*[CanReachRegion(r) for r in _smg_zones])))
            _gun_loose = Or(*_gun_alts)
        else:
            _gun_loose = Or(*[CanReachRegion(r) for r in _any_zone])
        world.set_rule(world.multiworld.get_location("Taking Aim - Fire 30 bullets", world.player),
                       or_glitched(
                       And(_bullets_open,
                           Or(CanReachLocation("Bullet Point - Fire 300 bullets"),
                              And(Has("Handgun"), Or(CanReachRegion("North Plaza"), CanReachRegion("Wonderland Plaza"), CanReachRegion("Paradise Plaza"), CanReachRegion("Al Fresca Plaza")))
                              if world.options.restricted_item_mode
                              else Or(CanReachRegion("North Plaza"), CanReachRegion("Wonderland Plaza"), CanReachRegion("Paradise Plaza"), CanReachRegion("Al Fresca Plaza")))),
                       _gun_loose))
        world.set_rule(world.multiworld.get_location("Bullet Point - Fire 300 bullets", world.player),
                       or_glitched(
                       And(_bullets_open,
                           And(CanReachRegion("North Plaza"), Or(*[Has(g) for g in (("Handgun", "Shotgun", "Sniper Rifle") if world.options.door_randomizer else ("Handgun", "Submachine Gun", "Shotgun", "Sniper Rifle"))]))
                           if world.options.restricted_item_mode
                           else Or(CanReachRegion("North Plaza"), Or(*[Has(g) for g in ("Handgun", "Submachine Gun", "Shotgun", "Sniper Rifle", "Heavy Machine Gun", "Machine Gun")]))),
                       _gun_loose))
    # "Zombie Road - Ride zombies for 33 feet" requires Zombie Ride only when that
    # skill is actually in the AP item pool. BuildItemPool adds skills
    # only when enable_skill_items is on AND vanilla_progression is
    # "replace" (mode 1) -- under "vanilla_only" or "extra_buffs_only"
    # the engine grants skills on level-up and they aren't AP items,
    # so the location is reachable purely via region access.
    _zombie_ride_is_pool_item = bool(world.options.enable_skill_items) and world.options.vanilla_progression.value == 1
    # Whether Zombie Ride is in the pool is settled at generation time, so
    # the branch belongs here rather than inside the rule.
    _ride_rule = CanReachRegion("Maintenance Tunnel")
    if _zombie_ride_is_pool_item:
        # Glitched: there are zombies to ride all over the mall, so the move
        # alone is enough.
        _ride_rule = or_glitched(And(_ride_rule, Has("Zombie Ride")), Has("Zombie Ride"))
    world.set_rule(world.multiworld.get_location("Zombie Road - Ride zombies for 33 feet", world.player),
                  _ride_rule)
    # Glitched: the clothing layouts give Entrance, Paradise and Wonderland
    # Plaza exactly 46 different pieces between them. Entrance Plaza's are in
    # its stores, so the shutter has to be open.
    world.set_rule(world.multiworld.get_location("Clothes Horse - Change into every costume", world.player), or_glitched(
        And(CanReachRegion("Leisure Park"), CanReachRegion("Al Fresca Plaza"), CanReachRegion("Wonderland Plaza"), CanReachRegion("North Plaza"), CanReachRegion("Entrance Plaza"), CanReachRegion("Food Court"), CanReachRegion("Paradise Plaza"), CanReachRegion("Seon's Food and Stuff"), CanReachRegion("Crislip's Home Saloon"), CanReachRegion("Colby's Movieland")),
        And(ep_shutter, CanReachRegion("Paradise Plaza"), CanReachRegion("Wonderland Plaza"))))
    world.set_rule(world.multiworld.get_location("Sharp Dresser - Change into 5 different costumes", world.player), Or(CanReachRegion("Paradise Plaza"), CanReachRegion("Entrance Plaza"), CanReachRegion("Wonderland Plaza")))

    # --------------------------------------------------------------------
    # --------------------------------------------------------------------
    # Special Forces in the mall
    # --------------------------------------------------------------------
    # The two Special Forces checks are normally Overtime-only. When
    # special_forces_mode puts the soldiers in the mall during the 72 hours
    # they are reached there instead, so these rules REPLACE the Overtime ones
    # set above (same location, different way in -- the check itself is the
    # same accomplishment either way).
    #
    # Set after the Ending S block deliberately: set_rule overwrites, so with
    # the mode on the mall rule wins, and with it off the Overtime rule stands.
    if world.options.special_forces_mode.value and world.options.scoop_sanity:
        _sf_item_mode = world.options.special_forces_mode.value == 1

        # The helicopter is over Leisure Park and has to be SHOT down, so
        # reaching the park is not enough on its own -- under door
        # randomization the first door can open onto Leisure Park with no gun
        # anywhere behind the player.
        #
        # Any of three guns will do it (the Handgun turns out to be plenty),
        # and each is found in its own set of regions:
        _PISTOL_REGIONS = ("Paradise Plaza", "Al Fresca Plaza",
                           "Wonderland Plaza", "North Plaza")
        _SNIPER_REGIONS = ("North Plaza",)
        _SMG_REGIONS = ("Al Fresca Plaza", "Entrance Plaza",
                        "Paradise Plaza", "Food Court")

        if world.options.restricted_item_mode:
            # Restricted: a gun only exists once its item has arrived, and it
            # still has to be picked up where it spawns -- so both halves are
            # required, per gun.
            _armed = Or(
                And(Has("Handgun"),
                    Or(*[CanReachRegion(r) for r in _PISTOL_REGIONS])),
                And(Has("Sniper Rifle"),
                    Or(*[CanReachRegion(r) for r in _SNIPER_REGIONS])),
                And(Has("Submachine Gun"),
                    Or(*[CanReachRegion(r) for r in _SMG_REGIONS])),
            )
        else:
            # Otherwise guns lie around the mall, so reaching any region that
            # has one is enough -- or simply being sent one as an item.
            _gun_regions = sorted(set(_PISTOL_REGIONS + _SNIPER_REGIONS
                                      + _SMG_REGIONS))
            _armed = Or(
                Or(*[CanReachRegion(r) for r in _gun_regions]),
                Or(*[Has(g) for g in
                     ("Handgun", "Sniper Rifle", "Submachine Gun")]),
            )

        # Ten soldiers is a fight, not a stroll: out in the mall and armed the
        # same way as for the helicopter. Paradise or Entrance Plaza, since the
        # Security Room's own doorway can open Entrance Plaza before Paradise.
        # The item alone put it in logic while the player was still in the
        # Security Room (tester report, 2026-10-05). In item mode the scoop has
        # to have brought them; in permanent they are there from Jessie on.
        # Spitter Only has no guns in the pool -- the spit is the weapon there,
        # so being out in the mall is enough.
        _kill_reqs = [Or(CanReachRegion("Paradise Plaza"), CanReachRegion("Entrance Plaza"))]
        if not world.spitter_only:
            _kill_reqs.append(_armed)
        if _sf_item_mode:
            _kill_reqs.append(Has("Special Forces"))
        world.set_rule(
            world.multiworld.get_location("Legendary Soldier - Defeat 10 Special Forces", world.player),
            And(*_kill_reqs))

        # Spitter Only has no helicopter check at all: the location is
        # dropped in create_region, and the runtime completes the Special
        # Forces scoop on the ten kills alone.
        if not world.spitter_only:
            _heli_reqs = [CanReachRegion("Leisure Park"), _armed]
            if _sf_item_mode:
                _heli_reqs.append(Has("Special Forces"))
            world.set_rule(
                world.multiworld.get_location(
                    "Hella Copter - Shoot down the Special Forces Helicopter",
                    world.player),
                And(*_heli_reqs))

    # Overtime checks as filler
    # --------------------------------------------------------------------
    # Keyed off the category rather than the names: Overtime picks up checks
    # over time and a name list would quietly fall behind.
    #
    # Items are deliberately untouched. The Clock Tower Tunnel Key and Humvee
    # Key stay progression -- the ask was to stop needing what is IN Overtime,
    # not to stop needing a key to get through it.
    _overtime_names = {
        _d.name
        for _table in location_tables.values()
        for _d in _table
        if _d.category == DRLocationCategory.OVERTIME_SCOOP
        or (_d.category == DRLocationCategory.SPECIAL_FORCES_SCOOP
            and not world.options.special_forces_mode.value)
    }
    if getattr(world, "item_sanity", False):
        # With Blender Item Logic these can be blended on any goal, so
        # they hold real items.
        _overtime_names |= {"Pick up " + _n for _n in item_sanity_overtime_only
                            if not (_blender and "Pick up " + _n in ITEM_SANITY_BLENDED)}

    if world.options.overtime_checks_filler:
        if world.options.goal.value == 0:
            # Ending S: the Ending A check sits just before Overtime, so it
            # is filler-only too. On the Ending A goal it IS the goal.
            _overtime_names.add(
                "Ending A: Solve all of the cases and be on the helipad at 12pm")
        _overtime_names |= _overtime_only_names(world)
        # Memories is the chain's anchor and other rules read it, so it stays
        # a main scoop check and is only held to filler.
        _overtime_names.add("Complete Memories")
        for location in world.multiworld.get_locations(world.player):
            if location.name in _overtime_names:
                location.progress_type = LocationProgressType.EXCLUDED

    # --------------------------------------------------------------------
    # PP Stickers
    # --------------------------------------------------------------------
    # PP Stickers Filler code (make all PP sticker checks excluded)
    # With the Camera as an item, the psychopath photo checks only hold filler:
    # a psychopath met before the Camera arrives can't be photographed.
    for _photo in ("Psycho Photo - Photograph 4 psychopaths", "Mad House - Photograph 8 psychopaths"):
        if world.options.camera_item and _photo not in _dropped:
            world.multiworld.get_location(_photo, world.player).progress_type = LocationProgressType.EXCLUDED

    if world.options.pp_stickers_filler:
        for location in world.multiworld.get_locations(world.player):
            name = location.name

            # "Photograph PP Sticker 1" to "Photograph PP Sticker 100", and the
            # extra ones ("Photograph Extra PP Sticker - <Area> - <Name>")
            if re.match(r"Photograph PP Sticker \d+", name) or name.startswith("Photograph Extra PP Sticker - "):
                location.progress_type = LocationProgressType.EXCLUDED
                continue

            # Milestone checks
            if name in {
                "PP Photo - Photograph 10 PP Stickers",
                "PP Photo II - Photograph 20 PP Stickers",
                "PP Photo III - Photograph 30 PP Stickers",
                "PP Photo IV - Photograph 40 PP Stickers",
                "PP Photo V - Photograph 50 PP Stickers",
                "PP Photo VI - Photograph 60 PP Stickers",
                "PP Photo VII - Photograph 70 PP Stickers",
                "PP Photo VIII - Photograph 80 PP Stickers",
                "PP Photo IX - Photograph 90 PP Stickers",
                "PP Collector - Photograph 100 PP Stickers",
            } or re.fullmatch(r"(PP Photo X?[IVX]+ - Photograph 1[1-9]0|PP Collector II - Photograph 200) PP Stickers", name):
                location.progress_type = LocationProgressType.EXCLUDED

    
    # PP Stickers in Paradise Plaza
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 1", world.player), CanReachRegion("Paradise Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 2", world.player), CanReachRegion("Paradise Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 3", world.player), CanReachRegion("Paradise Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 4", world.player), CanReachRegion("Paradise Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 5", world.player), CanReachRegion("Paradise Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 6", world.player), CanReachRegion("Paradise Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 7", world.player), CanReachRegion("Paradise Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 8", world.player), CanReachRegion("Paradise Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 9", world.player), CanReachRegion("Paradise Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 10", world.player), CanReachRegion("Paradise Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 11", world.player), CanReachRegion("Paradise Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 12", world.player), CanReachRegion("Paradise Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 13", world.player), CanReachRegion("Paradise Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 14", world.player), CanReachRegion("Paradise Plaza"))

    # PP Stickers in Colby's Movieland. Glitched: these three can be shot from
    # Paradise Plaza through the theatre front (they are created in Paradise
    # Plaza for that, see DRWorld.COLBYS_FROM_PARADISE).
    for _n in (15, 16, 17):
        world.set_rule(world.multiworld.get_location(f"Photograph PP Sticker {_n}", world.player),
                       or_glitched(CanReachRegion("Colby's Movieland"), CanReachRegion("Paradise Plaza")))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 18", world.player), CanReachRegion("Colby's Movieland"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 19", world.player), CanReachRegion("Colby's Movieland"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 20", world.player), CanReachRegion("Colby's Movieland"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 21", world.player), CanReachRegion("Colby's Movieland"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 22", world.player), CanReachRegion("Colby's Movieland"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 23", world.player), CanReachRegion("Colby's Movieland"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 24", world.player), CanReachRegion("Colby's Movieland"))

    # PP Stickers in Entrance Plaza -- behind the shutters (25-34), as are
    # the EP survivors and Wayne's check further down. Glitched: 25-30 and 33
    # can be shot through the closed gates during the opening sequence, with
    # no key (OPENING_STICKERS in DRWorld puts them in the Security Room).
    # ep_shutter is
    # defined above, alongside the PP-bonus rules that also need it.
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 25", world.player), or_glitched(ep_shutter, True_()))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 26", world.player), or_glitched(ep_shutter, True_()))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 27", world.player), or_glitched(ep_shutter, True_()))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 28", world.player), or_glitched(ep_shutter, True_()))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 29", world.player), or_glitched(ep_shutter, True_()))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 30", world.player), or_glitched(ep_shutter, True_()))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 31", world.player), ep_shutter)
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 32", world.player), ep_shutter)
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 33", world.player), or_glitched(ep_shutter, True_()))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 34", world.player), ep_shutter)

    # PP Stickers in Al Fresca Plaza
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 35", world.player), CanReachRegion("Al Fresca Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 36", world.player), CanReachRegion("Al Fresca Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 37", world.player), CanReachRegion("Al Fresca Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 38", world.player), CanReachRegion("Al Fresca Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 39", world.player), CanReachRegion("Al Fresca Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 40", world.player), CanReachRegion("Al Fresca Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 41", world.player), CanReachRegion("Al Fresca Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 42", world.player), CanReachRegion("Al Fresca Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 43", world.player), CanReachRegion("Al Fresca Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 44", world.player), CanReachRegion("Al Fresca Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 45", world.player), CanReachRegion("Al Fresca Plaza"))

    # PP Stickers in Food Court
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 46", world.player), CanReachRegion("Food Court"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 47", world.player), CanReachRegion("Food Court"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 48", world.player), CanReachRegion("Food Court"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 49", world.player), CanReachRegion("Food Court"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 50", world.player), CanReachRegion("Food Court"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 51", world.player), CanReachRegion("Food Court"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 52", world.player), CanReachRegion("Food Court"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 53", world.player), CanReachRegion("Food Court"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 54", world.player), CanReachRegion("Food Court"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 55", world.player), CanReachRegion("Food Court"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 56", world.player), CanReachRegion("Food Court"))

    # PP Stickers in Wonderland Plaza
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 57", world.player), CanReachRegion("Wonderland Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 58", world.player), CanReachRegion("Wonderland Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 59", world.player), CanReachRegion("Wonderland Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 60", world.player), CanReachRegion("Wonderland Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 61", world.player), CanReachRegion("Wonderland Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 62", world.player), CanReachRegion("Wonderland Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 63", world.player), CanReachRegion("Wonderland Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 64", world.player), CanReachRegion("Wonderland Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 65", world.player), CanReachRegion("Wonderland Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 66", world.player), CanReachRegion("Wonderland Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 67", world.player), CanReachRegion("Wonderland Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 68", world.player), CanReachRegion("Wonderland Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 69", world.player), CanReachRegion("Wonderland Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 70", world.player), CanReachRegion("Wonderland Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 71", world.player), CanReachRegion("Wonderland Plaza"))

    # PP Stickers in North Plaza
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 72", world.player), CanReachRegion("North Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 73", world.player), CanReachRegion("North Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 76", world.player), CanReachRegion("North Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 77", world.player), CanReachRegion("North Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 78", world.player), CanReachRegion("North Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 79", world.player), CanReachRegion("North Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 80", world.player), CanReachRegion("North Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 81", world.player), CanReachRegion("North Plaza"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 82", world.player), CanReachRegion("North Plaza"))

    # PP Stickers in Seon's Food and Stuff
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 83", world.player), CanReachRegion("Seon's Food and Stuff"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 84", world.player), CanReachRegion("Seon's Food and Stuff"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 85", world.player), CanReachRegion("Seon's Food and Stuff"))

    # PP Stickers in Crislip's Home Saloon
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 74", world.player), CanReachRegion("Crislip's Home Saloon"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 75", world.player), CanReachRegion("Crislip's Home Saloon"))

    # PP Stickers in Leisure Park
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 86", world.player), CanReachRegion("Leisure Park"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 87", world.player), CanReachRegion("Leisure Park"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 88", world.player), CanReachRegion("Leisure Park"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 89", world.player), CanReachRegion("Leisure Park"))

    # PP Stickers in Maintenance Tunnel
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 90", world.player), CanReachRegion("Maintenance Tunnel"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 91", world.player), CanReachRegion("Maintenance Tunnel"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 92", world.player), CanReachRegion("Maintenance Tunnel"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 93", world.player), CanReachRegion("Maintenance Tunnel"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 94", world.player), CanReachRegion("Maintenance Tunnel"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 95", world.player), CanReachRegion("Meat Processing Area"))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 96", world.player), CanReachRegion("Meat Processing Area"))

    # PP Stickers in Security Room
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 97", world.player), CanReachRegion("Security Room"))

    # PP Stickers in Cultists' Hideout. The exit is redirected into Paradise
    # Plaza, so Leisure Park is no longer needed to get back out.
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 98", world.player), And(CanReachRegion("Paradise Plaza"), Has("DAY2_06_AM"), Has("DAY2_11_AM"), CanReachLocation("Get grabbed by the raincoats")))
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 99", world.player), And(CanReachRegion("Paradise Plaza"), Has("DAY2_06_AM"), Has("DAY2_11_AM"), CanReachLocation("Get grabbed by the raincoats")))

    # PP Stickers in Rooftop
    world.set_rule(world.multiworld.get_location("Photograph PP Sticker 100", world.player), CanReachRegion("Rooftop"))

    # Extra PP Stickers take their region's access (the default rule above),
    # with two gates: the Entrance Plaza storefronts, and Carlito's Hideout,
    # which opens with the escort in the vanilla story. Under ScoopSanity the
    # mod opens the Hideout on its own, so only the region is needed there.
    # The Entrance Plaza extras that can be photographed through the closed gates
    # during the opening sequence are made in the Security Room (OPENING_STICKERS in
    # DRWorld), like the vanilla ones: shutters in the normal logic, the Camera alone
    # in glitched logic.
    for _name in world.OPENING_STICKERS:
        if world.options.extra_pp_stickers and _name.startswith("Photograph Extra PP Sticker - "):
            world.set_rule(world.multiworld.get_location(_name, world.player), or_glitched(ep_shutter, True_()))
    for _region, _gate in (
            ("Entrance Plaza", ep_shutter),
            ("Carlito's Hideout", None if world.options.scoop_sanity
             else CanReachLocation("Escort Isabela to Carlito's Hideout and have a chat"))):
        if _gate is None:
            continue
        for _spot in world.multiworld.get_region(_region, world.player).locations:
            if _spot.category == DRLocationCategory.CUSTOM_STICKER:
                world.set_rule(_spot, And(CanReachRegion(_region), _gate))

    # PP Sticker group access for the "Photograph N PP Stickers"
    # challenge rules. Each group becomes (count, regions, locations,
    # predicate). The Brad-escort entry in the EP group (25-34) is a
    # marker for the EP shutter and is swapped for the mode-aware
    # ep_shutter predicate. Savior+SS additionally drops main-scoop
    # locations that don't exist in that mode.
    if not world.main_scoops_enabled:
        main_scoop_location_names = {
            loc.name
            for region_locs in location_tables.values()
            for loc in region_locs
            if loc.category == DRLocationCategory.MAIN_SCOOP
        }
    # Each group is a batch of stickers sharing one set of requirements.
    pp_sticker_group_rules = []
    for (count, regions, locs) in PP_STICKER_GROUPS:
        parts = []
        if "Escort Brad to see Dr Barnaby" in locs:
            locs = [l for l in locs if l != "Escort Brad to see Dr Barnaby"]
            parts.append(ep_shutter)
        if not world.main_scoops_enabled:
            locs = [l for l in locs if l not in main_scoop_location_names]
        parts.extend(CanReachRegion(r) for r in regions)
        parts.extend(CanReachLocation(l) for l in locs)
        pp_sticker_group_rules.append((count, And(*parts) if parts else True_()))

    # A milestone is a weighted count, so each group is listed once per
    # sticker it is worth and AtLeast does the summing.
    _sticker_children = [rule for count, rule in pp_sticker_group_rules
                         for _ in range(count)]

    # With Extra PP Stickers every extra counts too, one each, on the rule its
    # own location got above. The second set (100 to 190, and all at 200) exists only then.
    if world.options.extra_pp_stickers:
        _sticker_children = _sticker_children + [
            CanReachLocation(_loc.name)
            for _tbl in location_tables.values() for _loc in _tbl
            if _loc.category == DRLocationCategory.CUSTOM_STICKER
            and _loc.name.startswith("Photograph Extra PP Sticker - ")]

    _milestones = [
        (10, "PP Photo - Photograph 10 PP Stickers"), (20, "PP Photo II - Photograph 20 PP Stickers"),
        (30, "PP Photo III - Photograph 30 PP Stickers"), (40, "PP Photo IV - Photograph 40 PP Stickers"),
        (50, "PP Photo V - Photograph 50 PP Stickers"), (60, "PP Photo VI - Photograph 60 PP Stickers"),
        (70, "PP Photo VII - Photograph 70 PP Stickers"), (80, "PP Photo VIII - Photograph 80 PP Stickers"),
        (90, "PP Photo IX - Photograph 90 PP Stickers"), (100, "PP Collector - Photograph 100 PP Stickers"),
    ]
    if world.options.extra_pp_stickers:
        # PP Collector stays at 100; the extras run on to 190, and PP
        # Collector II is all 200.
        _milestones = _milestones + [
            (_n, milestone_name(f"Photograph {_n} PP Stickers")) for _n in range(110, 200, 10)
        ] + [(200, "PP Collector II - Photograph 200 PP Stickers")]
    for _n, _name in _milestones:
        world.set_rule(world.multiworld.get_location(_name, world.player),
                      AtLeast(_n, *_sticker_children))
    if not world.psycho_mode:  # dropped from Psycho seeds in create_region
        # 10,000 PP in one shot needs both camera books' PP bonuses, and any
        # part of the mall with zombies in it to photograph.
        # Glitched: the opening sequence has a 10,000 PP shot that needs
        # neither book. The Camera Item still applies.
        world.set_rule(world.multiworld.get_location("The Artiste - Score 10,000 PP in one photo", world.player),
                       or_glitched(And(Or(*[CanReachRegion(r) for r in ZOMBIE_KILL_TIERS]),
                                       Has("Book [Camera 1]"), Has("Book [Camera 2]")),
                                   True_()))
    # Fifty targets in one frame takes the Maintenance Tunnel's crowd.
    world.set_rule(world.multiworld.get_location("Group Photo - Get 50 targets in one photo", world.player),
                   CanReachRegion("Maintenance Tunnel"))

    world.set_rule(world.multiworld.get_location("Mall Worker - Find the secret passageway", world.player), CanReachLocation("Defeat Adam"))
    # Endings
    # set_rule(self.multiworld.get_location("Ending B: Don't solve all of the cases but be on the helipad at 12pm", self.player), lambda state: state.can_reach_region("Heliport", self.player) and state.has("DAY2_06_AM", self.player) and state.has("DAY2_11_AM", self.player) and state.has("DAY3_00_AM", self.player) and state.has("DAY3_11_AM", self.player) and state.has("DAY4_12_PM", self.player) and state.can_reach_location("Ending S: Beat up Brock with your bare fists!", self.player))
    # set_rule(self.multiworld.get_location("Ending C: Solve all of the cases but don't meet Isabela at 10am", self.player), lambda state: state.can_reach_location("Complete Memories", self.player) and state.can_reach_region("Heliport", self.player) and state.has("DAY2_06_AM", self.player) and state.has("DAY2_11_AM", self.player) and state.has("DAY3_00_AM", self.player) and state.has("DAY3_11_AM", self.player) and state.has("DAY4_12_PM", self.player) and state.can_reach_location("Ending S: Beat up Brock with your bare fists!", self.player))
    # set_rule(self.multiworld.get_location("Ending D: Be a prisoner when time runs out", self.player), lambda state: state.can_reach_location("Witness Special Forces 10pm day 3", self.player) and state.can_reach_region("Heliport", self.player) and state.has("DAY2_06_AM", self.player) and state.has("DAY2_11_AM", self.player) and state.has("DAY3_00_AM", self.player) and state.has("DAY3_11_AM", self.player) and state.has("DAY4_12_PM", self.player) and state.can_reach_location("Ending S: Beat up Brock with your bare fists!", self.player))
    # set_rule(self.multiworld.get_location("Ending E: Don't solve all of the cases and don't be on the helipad at 12pm", self.player), lambda state: state.has("DAY2_06_AM", self.player) and state.has("DAY2_11_AM", self.player) and state.has("DAY3_00_AM", self.player) and state.has("DAY3_11_AM", self.player) and state.has("DAY4_12_PM", self.player) and state.can_reach_location("Complete Backup for Brad", self.player) and state.can_reach_location("Ending S: Beat up Brock with your bare fists!", self.player))
    # set_rule(self.multiworld.get_location("Ending F: Fail to collect all of the bombs in time", self.player), lambda state: state.can_reach_location("Complete Bomb Collector", self.player))

    if not world.options.scoop_sanity:
        world.set_rule(world.multiworld.get_location("Survive until 7pm on day 1", world.player), CanReachRegion("Paradise Plaza"))


    # --------------------------------------------------------------------
    # PP bonus events
    # --------------------------------------------------------------------
    # Extra PP for using things around the mall. Most need only the region
    # they sit in, which the default rule already gives, so only the ones
    # asking for more are here -- treadmills, dishes and sandbags have no
    # rule on purpose. set_rule REPLACES that default, so each line below
    # names its own region.
    # The three key-item pickups are ordinary checks on every seed, so they
    # sit outside the PP Bonus option.
    # A player sent the Access Key opens that door without going down.
    world.set_rule(world.multiworld.get_location("Obtain Maintenance Tunnel Key", world.player), Or(CanReachRegion("Maintenance Tunnel"), Has("Maintenance Tunnel Access Key")))

    # Behind the Seon's register scoop, so it is not created on a seed
    # where main scoops are not checks.
    try:
        _first_aid = world.multiworld.get_location("Obtain First Aid Kit", world.player)
    except KeyError:
        _first_aid = None
    if _first_aid is not None:
        world.set_rule(_first_aid, And(CanReachRegion("Seon's Food and Stuff"), CanReachLocation("Clean up... Register 6!")))

    if world.options.pp_bonus_locations:
        restricted_mode_on = bool(world.options.restricted_item_mode.value)

        # An oven needs food. Seon's is where it comes from; being sent it
        # is just as good, except in restricted mode which needs both.
        if restricted_mode_on:
            microwave_food = And(CanReachRegion("Seon's Food and Stuff"),
                                 Or(Has("Uncooked Pizza"), Has("Raw Meat")))
        else:
            microwave_food = Or(CanReachRegion("Seon's Food and Stuff"),
                                Has("Uncooked Pizza"), Has("Raw Meat"))
        # Glitched: a frozen pizza from the Food Court stands in for Seon's.
        microwave_food = or_glitched(
            microwave_food,
            And(CanReachRegion("Food Court"), Has("Uncooked Pizza")) if restricted_mode_on
            else CanReachRegion("Food Court"))

        world.set_rule(world.multiworld.get_location("Use the Oven in Jill's Sandwiches", world.player), And(CanReachRegion("Paradise Plaza"), microwave_food))
        world.set_rule(world.multiworld.get_location("Use the Oven in Chris's Fine Foods", world.player), And(CanReachRegion("Food Court"), microwave_food))
        world.set_rule(world.multiworld.get_location("Use the Oven in That's a Spicy Meatball!", world.player), And(CanReachRegion("Food Court"), microwave_food))
        world.set_rule(world.multiworld.get_location("Use the Oven in Central Tacos", world.player), And(CanReachRegion("Food Court"), microwave_food))
        world.set_rule(world.multiworld.get_location("Use the Oven in Meaty's Burgers", world.player), And(CanReachRegion("Food Court"), microwave_food))
        world.set_rule(world.multiworld.get_location("Use the Oven in Jade Paradise", world.player), And(CanReachRegion("Food Court"), microwave_food))
        world.set_rule(world.multiworld.get_location("Use the Oven in Teresa's Oven", world.player), And(CanReachRegion("Food Court"), microwave_food))
        world.set_rule(world.multiworld.get_location("Use the Oven in Colombian Roastmasters - Al Fresca Plaza", world.player), And(CanReachRegion("Al Fresca Plaza"), microwave_food))
        world.set_rule(world.multiworld.get_location("Use the Oven in Hamburger Fiefdom", world.player), And(CanReachRegion("Al Fresca Plaza"), microwave_food))

        # Outside restricted mode a pan is always to hand. Spitter Only has
        # no pan at all, and drops the stove checks instead.
        if restricted_mode_on and not world.spitter_only:
            world.set_rule(world.multiworld.get_location("Heat a pan on the Stove in Colombian Roastmasters - Paradise Plaza", world.player), And(CanReachRegion("Paradise Plaza"), Has("Frying Pan")))
            world.set_rule(world.multiworld.get_location("Heat a pan on the Stove in Jill's Sandwiches", world.player), And(CanReachRegion("Paradise Plaza"), Has("Frying Pan")))
            world.set_rule(world.multiworld.get_location("Heat a pan on the Stove in Chris's Fine Foods", world.player), And(CanReachRegion("Food Court"), Has("Frying Pan")))
            world.set_rule(world.multiworld.get_location("Heat a pan on the Stove in That's a Spicy Meatball!", world.player), And(CanReachRegion("Food Court"), Has("Frying Pan")))
            world.set_rule(world.multiworld.get_location("Heat a pan on the Stove in Colombian Roastmasters - Al Fresca Plaza", world.player), And(CanReachRegion("Al Fresca Plaza"), Has("Frying Pan")))

        # The racks are inside Entrance Plaza's storefronts. ep_shutter
        # already carries CanReachRegion("Entrance Plaza").
        world.set_rule(world.multiworld.get_location("Spin the Display Rack at Shootingstar Sporting Goods Right", world.player), ep_shutter)
        world.set_rule(world.multiworld.get_location("Spin the Display Rack at Shootingstar Sporting Goods Left", world.player), ep_shutter)
        world.set_rule(world.multiworld.get_location("Spin the Display Rack at Jason Wayne's Sporting Goods Front", world.player), ep_shutter)
        world.set_rule(world.multiworld.get_location("Spin the Display Rack at Jason Wayne's Sporting Goods Back", world.player), ep_shutter)

        # Ovens and stoves are counted mall-wide, so these name every
        # region holding one. Their own region is the Security Room, which is
        # sphere 0 and adds nothing.
        world.set_rule(world.multiworld.get_location("Use All Ovens", world.player), And(CanReachRegion("Paradise Plaza"), CanReachRegion("Food Court"), CanReachRegion("Al Fresca Plaza"), microwave_food))
        if "Heat a pan on all stoves" not in _dropped:
            if restricted_mode_on:
                world.set_rule(world.multiworld.get_location("Heat a pan on all stoves", world.player), And(CanReachRegion("Paradise Plaza"), CanReachRegion("Food Court"), CanReachRegion("Al Fresca Plaza"), Has("Frying Pan")))
            else:
                world.set_rule(world.multiworld.get_location("Heat a pan on all stoves", world.player), And(CanReachRegion("Paradise Plaza"), CanReachRegion("Food Court"), CanReachRegion("Al Fresca Plaza")))
        world.set_rule(world.multiworld.get_location("Spin All Display Racks", world.player), ep_shutter)

    # --------------------------------------------------------------------
    # Goal and victory
    # --------------------------------------------------------------------
    # Victory condition based on goal
    goal_location_name = world.GOAL_LOCATIONS[world.options.goal.value]
    world.set_rule(world.multiworld.get_location("Victory", world.player),
                  CanReachLocation(goal_location_name))

    # Savior goal: the synthetic goal location is reachable once the
    # player can reach at least `number_of_survivors` "Rescue X" locations.
    # We capture the target in a local so the closure doesn't pay the
    # options-attribute-lookup cost on every rule evaluation.
    if world.options.goal.value == 2:
        savior_target = world.options.number_of_survivors.value
        savior_player = world.player
        savior_rescue_locations = [_l for _l in world.ALL_RESCUE_LOCATIONS
                                   if _l not in _dropped]

        savior_rule = AtLeast(savior_target,
                              *[CanReachLocation(l) for l in savior_rescue_locations])

        world.set_rule(world.multiworld.get_location(world.SAVIOR_GOAL_LOCATION, world.player),
                      savior_rule)

        # When main scoops are enabled under Savior, Ending A still exists
        # as filler — mark it excluded from progression so fill doesn't
        # place useful items there.
        # When main scoops are disabled (Savior+ScoopSanity), Ending A
        # isn't created at all, so there's nothing to mark.
        # Ending S is EVENT-category and skipped when it isn't the active
        # goal (see GOAL_ONLY_EVENT_LOCATIONS), so no handling needed.
        if world.main_scoops_enabled:
            world.multiworld.get_location(
                "Ending A: Solve all of the cases and be on the helipad at 12pm",
                world.player
            ).progress_type = LocationProgressType.EXCLUDED

    if world.psycho_mode:
        psycho_rule = AtLeast(world.options.number_of_kills.value,
                              *[CanReachLocation(l) for l in world.ALL_KILL_LOCATIONS
                                if l not in _dropped])

        world.set_rule(world.multiworld.get_location(world.PSYCHO_GOAL_LOCATION,
                                                     world.player),
                       psycho_rule)

        # Same treatment Savior gives Ending A: it still exists as filler when
        # main scoops are on, so keep progression out of it.
        if world.main_scoops_enabled:
            world.multiworld.get_location(
                "Ending A: Solve all of the cases and be on the helipad at 12pm",
                world.player
            ).progress_type = LocationProgressType.EXCLUDED

    # Victory Condition
    world.set_completion_rule(Has("Victory"))

    # Without the filler option, Overtime still never holds an item the 72
    # hours need: the checks there come after the point of no return, so an
    # item that opens a 72 Hour check (or is needed to reach Overtime) has to
    # be somewhere the player can still use it. Only the Overtime keys, items
    # that are not progression, and other games' items are allowed. Another
    # game's items cannot be steered from here. Last, so every rule is in.
    if not world.options.overtime_checks_filler:
        _ot_only_items = frozenset({"Clock Tower Tunnel Key", "Humvee Key"})
        _player = world.player

        def _overtime_item_rule(item, _player=_player, _ok=_ot_only_items):
            return (item.player != _player or not item.advancement
                    or item.name in _ok)

        for location in world.multiworld.get_locations(world.player):
            if location.address is not None and (
                    location.name in _overtime_names
                    or location.name in _overtime_only_names(world)):
                add_item_rule(location, _overtime_item_rule)
