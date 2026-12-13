from enum import IntEnum
from typing import Optional, NamedTuple, Dict, List

from BaseClasses import Location, Region
from .Items import DRItem
from .shared_data import ZOMBIE_KILL_TIERS as SHARED_ZOMBIE_KILL_TIERS
from .shared_data import ITEM_SANITY


KILL_SANITY_BASE_ID = 1251000
# After the last KillSanity id (1304593). Frozen like the KillSanity base.
ITEM_SANITY_BASE_ID = 1310000


class DRLocationCategory(IntEnum):
    SKIP = 0,
    EVENT = 1,
    SURVIVOR = 2,
    LEVEL_UP = 3,
    PP_STICKER = 4,
    MAIN_SCOOP = 5,
    OVERTIME_SCOOP = 6,
    PSYCHO_SCOOP = 7,
    CHALLENGE = 8,
    PP_BONUS = 9,
    ZOMBIE_KILL = 10,
    KILL_SURVIVOR = 11,
    # The two Special Forces checks. Their own category because
    # they are reachable two different ways: in Overtime on the
    # Ending S goal, or during the 72 hours when
    # special_forces_mode puts the soldiers in the mall. Either
    # condition enables them; the access rule decides which.
    SPECIAL_FORCES_SCOOP = 12
    # The three camera upgrades sitting in camera shops. Standalone pickups
    # with no scoop behind them, so they get their own category rather than
    # borrowing a scoop's and inheriting its gating.
    CAMERA_PART = 13
    # KillSanity: one location per zombie kill, per area. Its own table,
    # far past the 1000-per-table slot, so it takes the ID range after
    # every other table.
    KILL_SANITY = 14
    # Otis's first call in an area. One flag per call, read as a level.
    OTIS_CALL = 15
    # Custom PP stickers: DRAP's own stickers, placed from a survey of the mall
    # (drdr_shared.json custom_stickers). Only with the Extra PP Stickers
    # option.
    CUSTOM_STICKER = 16
    # ItemSanity: the first pickup of each item type (drdr_shared.json
    # item_sanity). Only with the ItemSanity option.
    ITEM_SANITY = 17


class DRLocationData(NamedTuple):
    name: str
    default_item: str
    category: DRLocationCategory


class DRLocation(Location):
    game: str = "Dead Rising Deluxe Remaster"
    category: DRLocationCategory
    default_item_name: str

    def __init__(
            self,
            player: int,
            name: str,
            category: DRLocationCategory,
            default_item_name: str,
            address: Optional[int] = None,
            parent: Optional[Region] = None
    ):
        super().__init__(player, name, address, parent)
        self.default_item_name = default_item_name
        self.category = category
        self.name = name

    @staticmethod
    def get_name_to_id() -> dict:
        base_id = 1230000
        table_offset = 1000

        table_order = [
            "Heliport",
            "Security Room",
            "Rooftop",
            "Warehouse",
            "Paradise Plaza",
            "Entrance Plaza",
            "Al Fresca Plaza",
            "Leisure Park",
            "Wonderland Plaza",
            "North Plaza",
            "Seon's Food and Stuff",
            "Food Court",
            "Crislip's Home Saloon",
            "Colby's Movieland",
            "Maintenance Tunnel",
            "Carlito's Hideout",
            "Clock Tower Tunnel",
            "Level Ups",
            "Challenges",
            "Meat Processing Area",
            "Zombie Kills"
        ]

        output = {}
        for i, region_name in enumerate(table_order):
            if len(location_tables[region_name]) > table_offset:
                raise Exception("A location table has {} entries, that is more than {} entries (table #{})".format(
                    len(location_tables[region_name]), table_offset, i))

            output.update({location_data.name: id for id, location_data in
                           enumerate(location_tables[region_name], base_id + (table_offset * i))})

        # KillSanity is 53,594 entries in one table, so it sits after the
        # last ordinary slot and nothing may ever be appended behind it.
        # The base is frozen (it equals base_id + 21 * table_offset today):
        # deriving it from len(table_order) renumbered every kill id, in seeds
        # already generated, whenever a region was added.
        output.update({location_data.name: id for id, location_data in
                       enumerate(location_tables["Kill Sanity"],
                                 KILL_SANITY_BASE_ID)})
        output.update({location_data.name: id for id, location_data in
                       enumerate(location_tables["Item Sanity"],
                                 ITEM_SANITY_BASE_ID)})

        return output

    def place_locked_item(self, item: DRItem):
        self.item = item
        self.locked = True
        item.location = self


# To ensure backwards compatibility, do not reorder locations or insert new ones in the middle of a list.
location_tables = {
    "Heliport": [
        DRLocationData("Victory", "Victory", DRLocationCategory.EVENT),
        # Events in Heliport
        DRLocationData("Get bit!", "Milk", DRLocationCategory.OVERTIME_SCOOP),
        DRLocationData("Ending A: Solve all of the cases and be on the helipad at 12pm", "Milk", DRLocationCategory.MAIN_SCOOP),
        # DRLocationData("Ending B: Don't solve all of the cases but be on the helipad at 12pm", "Milk", DRLocationCategory.MAIN_SCOOP),
        # DRLocationData("Ending C: Solve all of the cases but don't meet Isabela at 10am", "Milk", DRLocationCategory.MAIN_SCOOP),
        # Appended: Extra PP Stickers (option extra_pp_stickers).
        DRLocationData("Photograph Extra PP Sticker - Helipad - Behind Carlito", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Helipad - Windsock", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Helipad - Big H", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Helipad - That's Where I Left My Barrel of Sticks", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Helipad - One Man's Trash Is Another Man's Trash", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),

    ],

    "Security Room": [
        # Events in Security Room
        # First events in Entrance Plaza
        DRLocationData("Entrance Plaza Cutscene 1", "Milk", DRLocationCategory.MAIN_SCOOP),
        DRLocationData("Help barricade the door!", "Milk", DRLocationCategory.MAIN_SCOOP),
        DRLocationData("Get to the stairs!", "Milk", DRLocationCategory.MAIN_SCOOP),

        # Main Events
        DRLocationData("Complete Temporary Agreement", "Milk", DRLocationCategory.MAIN_SCOOP),
        DRLocationData("Survive until 7pm on day 1", "Milk", DRLocationCategory.MAIN_SCOOP),
        DRLocationData("Meet back at the Security Room at 6am day 2", "Milk", DRLocationCategory.MAIN_SCOOP),
        DRLocationData("Complete Image in the Monitor", "Milk", DRLocationCategory.MAIN_SCOOP),
        DRLocationData("Complete Medicine Run", "Milk", DRLocationCategory.MAIN_SCOOP),
        DRLocationData("Complete Professor's Past", "Milk", DRLocationCategory.MAIN_SCOOP),
        DRLocationData("Complete Transporting Isabela", "Milk", DRLocationCategory.MAIN_SCOOP),
        DRLocationData("Carry Isabela back to the Security Room", "Milk", DRLocationCategory.MAIN_SCOOP),
        DRLocationData("Complete Santa Cabeza", "Milk", DRLocationCategory.MAIN_SCOOP),
        DRLocationData("Meet back at the Security Room at 11am day 3", "Milk", DRLocationCategory.MAIN_SCOOP),
        DRLocationData("Meet back at the Security Room at 5pm day 3", "Milk", DRLocationCategory.MAIN_SCOOP),
        DRLocationData("Complete Jessie's Discovery", "Milk", DRLocationCategory.MAIN_SCOOP),
        DRLocationData("Head back to the Security Room at the end of day 3", "Milk", DRLocationCategory.MAIN_SCOOP),
        # DRLocationData("Ending E: Don't solve all of the cases and don't be on the helipad at 12pm", "Milk", DRLocationCategory.MAIN_SCOOP),
        # DRLocationData("Ending F: Fail to collect all of the bombs in time", "Milk", DRLocationCategory.MAIN_SCOOP),

        # PP Stickers in Security Room
        DRLocationData("Photograph PP Sticker 97", "Coffee Creamer", DRLocationCategory.PP_STICKER),

        # Synthetic goal location for the Savior goal. Only populated as a real
        # checkable location when Goal == Savior; otherwise created as an event
        # with no ID. Lua sends this check once the player has rescued their
        # target number of survivors.
        DRLocationData("Savior: Rescue enough survivors to escape", "Victory", DRLocationCategory.EVENT),


        # Overtime suppressant ingredients. Named "Find the ..." so the
        # Overtime First Aid Kit cannot be confused with the story one,
        # which is also in Seon's.
        DRLocationData("Find the Coffee Filters", "Milk", DRLocationCategory.OVERTIME_SCOOP),
        DRLocationData("Obtain Mall Map and Transceiver", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Use All Microwaves", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Heat a pan on all stoves", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Psycho: Kill enough survivors to escape", "Victory", DRLocationCategory.EVENT),
        # Appended: Extra PP Stickers (option extra_pp_stickers).
        DRLocationData("Photograph Extra PP Sticker - Security Room - Blue Screen", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Security Room - Barnaby Closet", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Security Room - Vent", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Security Room - Nice Doodles, Brad", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Security Room - Lockers", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Security Room - Helipad Door", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
    ],

    "Rooftop": [
        # Survivors rescued from Heliport
        DRLocationData("Rescue Jeff Meyer", "Orange Juice", DRLocationCategory.SURVIVOR),
        DRLocationData("Rescue Natalie Meyer", "Uncooked Pizza", DRLocationCategory.SURVIVOR),

        # PP Stickers in Rooftop
        DRLocationData("Photograph PP Sticker 100", "Yogurt", DRLocationCategory.PP_STICKER),

        DRLocationData("Kill Jeff Meyer", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill Natalie Meyer", "Milk", DRLocationCategory.KILL_SURVIVOR),
        # Appended: Extra PP Stickers (option extra_pp_stickers).
        DRLocationData("Photograph Extra PP Sticker - Rooftop - Elevator Button", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Rooftop - Side Entrance", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Rooftop - Vent Filter", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
    ],

    "Warehouse": [
        # Events in Warehouse
        # DRLocationData("Stomp the queen", "Milk", DRLocationCategory.MAIN_SCOOP),
        DRLocationData("Meet Jessie in the Warehouse", "Milk", DRLocationCategory.MAIN_SCOOP),
        DRLocationData("Witness Special Forces 10pm day 3", "Milk", DRLocationCategory.MAIN_SCOOP),

        # Appended: the first radio call Otis makes on entering the area.
        DRLocationData("Answer Otis's Call in Warehouse", "Milk", DRLocationCategory.OTIS_CALL),
        # Appended: Extra PP Stickers (option extra_pp_stickers).
        DRLocationData("Photograph Extra PP Sticker - Warehouse - Upper Entrance", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Warehouse - Elevator Button", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
    ],


    "Paradise Plaza": [
        # Events in Paradise Plaza
        DRLocationData("Witness Sean in Paradise Plaza", "Milk", DRLocationCategory.PSYCHO_SCOOP),
        DRLocationData("Meet Kent on day 1", "Milk", DRLocationCategory.PSYCHO_SCOOP),
        DRLocationData("Complete Kent's day 1 photoshoot", "Milk", DRLocationCategory.PSYCHO_SCOOP),
        DRLocationData("Meet Kent on day 2", "Milk", DRLocationCategory.PSYCHO_SCOOP),
        DRLocationData("Complete Kent's day 2 photoshoot", "Milk", DRLocationCategory.PSYCHO_SCOOP),
        DRLocationData("Meet Kent on day 3", "Milk", DRLocationCategory.PSYCHO_SCOOP),
        DRLocationData("Defeat Kent on day 3", "Milk", DRLocationCategory.PSYCHO_SCOOP),
        DRLocationData("Get grabbed by the raincoats", "Milk", DRLocationCategory.PSYCHO_SCOOP),

        # Survivors rescued from Paradise Plaza
        DRLocationData("Rescue Heather Tompkins", "Milk", DRLocationCategory.SURVIVOR),
        DRLocationData("Rescue Pamela Tompkins", "Coffee Creamer", DRLocationCategory.SURVIVOR),
        DRLocationData("Rescue Ronald Shiner", "Wine", DRLocationCategory.SURVIVOR),
        DRLocationData("Rescue Jennifer Gorman", "Well Done Steak", DRLocationCategory.SURVIVOR),
        DRLocationData("Rescue Tad Hawthorne", "Yogurt", DRLocationCategory.SURVIVOR),
        DRLocationData("Rescue Simone Ravendark", "Apple", DRLocationCategory.SURVIVOR),

        # PP Stickers in Paradise Plaza
        DRLocationData("Photograph PP Sticker 1", "Pie", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 2", "Pie", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 3", "Baguette", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 4", "Orange Juice", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 5", "Uncooked Pizza", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 6", "Milk", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 7", "Coffee Creamer", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 8", "Wine", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 9", "Well Done Steak", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 10", "Yogurt", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 11", "Apple", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 12", "Pie", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 13", "Baguette", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 14", "Orange Juice", DRLocationCategory.PP_STICKER),


        # Overtime suppressant ingredients. Named "Find the ..." so the
        # Overtime First Aid Kit cannot be confused with the story one,
        # which is also in Seon's.
        DRLocationData("Find the Developing Solution", "Milk", DRLocationCategory.OVERTIME_SCOOP),
        DRLocationData("Find the Cold Spray", "Milk", DRLocationCategory.OVERTIME_SCOOP),
        DRLocationData("Camera Part [Flash]", "Milk", DRLocationCategory.CAMERA_PART),
        DRLocationData("Realign Servbot Head", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Use the Microwave in Jill's Sandwiches", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Heat a pan on the Stove in Colombian Roastmasters - Paradise Plaza", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Heat a pan on the Stove in Jill's Sandwiches", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Kill Heather Tompkins", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill Pamela Tompkins", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill Ronald Shiner", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill Jennifer Gorman", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill Tad Hawthorne", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill Simone Ravendark", "Milk", DRLocationCategory.KILL_SURVIVOR),
        # Appended: Extra PP Stickers (option extra_pp_stickers).
        DRLocationData("Photograph Extra PP Sticker - Paradise Plaza - Boat Wheel", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Paradise Plaza - Jellyfish", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Paradise Plaza - Welcome Aboard Life Preserver", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Paradise Plaza - Balloon Smiley Face", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Paradise Plaza - Clocktower Painting", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Paradise Plaza - Whale's Blowhole", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Paradise Plaza - Those Aren't Real Constellations", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Paradise Plaza - Lady About Town", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Paradise Plaza - Who Brings an SMG to the Mall?", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
    ],

    "Entrance Plaza": [
        # Events in Entrance Plaza
        DRLocationData("Escort Brad to see Dr Barnaby", "Milk", DRLocationCategory.MAIN_SCOOP),
        DRLocationData("Complete Rescue the Professor", "Milk", DRLocationCategory.MAIN_SCOOP),
        DRLocationData("Meet the Hall Family", "Milk", DRLocationCategory.PSYCHO_SCOOP),
        DRLocationData("Defeat Roger and Jack (and Thomas if you want) and chat with Wayne", "Milk", DRLocationCategory.PSYCHO_SCOOP),

        # Survivors rescued from Entrance Plaza
        DRLocationData("Rescue Bill Brenton", "Milk", DRLocationCategory.SURVIVOR),
        DRLocationData("Rescue Wayne Blackwell", "Coffee Creamer", DRLocationCategory.SURVIVOR),
        DRLocationData("Rescue Jolie Wu", "Wine", DRLocationCategory.SURVIVOR),
        DRLocationData("Rescue Rachel Decker", "Well Done Steak", DRLocationCategory.SURVIVOR),
        DRLocationData("Rescue Floyd Sanders", "Yogurt", DRLocationCategory.SURVIVOR),

        # PP Stickers in Entrance Plaza
        DRLocationData("Photograph PP Sticker 25", "Uncooked Pizza", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 26", "Milk", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 27", "Coffee Creamer", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 28", "Wine", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 29", "Well Done Steak", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 30", "Yogurt", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 31", "Apple", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 32", "Pie", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 33", "Baguette", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 34", "Orange Juice", DRLocationCategory.PP_STICKER),


        # Overtime suppressant ingredients. Named "Find the ..." so the
        # Overtime First Aid Kit cannot be confused with the story one,
        # which is also in Seon's.
        DRLocationData("Find the Camp Stove", "Milk", DRLocationCategory.OVERTIME_SCOOP),
        DRLocationData("Find the Perfume Bottle", "Milk", DRLocationCategory.OVERTIME_SCOOP),
        DRLocationData("Spin the Display Rack at Shootingstar Sporting Goods Right", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Spin the Display Rack at Shootingstar Sporting Goods Left", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Spin the Display Rack at Jason Wayne's Sporting Goods Front", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Spin the Display Rack at Jason Wayne's Sporting Goods Back", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Spin All Display Racks", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Kill Bill Brenton", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill Wayne Blackwell", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill Jolie Wu", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill Rachel Decker", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill Floyd Sanders", "Milk", DRLocationCategory.KILL_SURVIVOR),
        # Appended: Extra PP Stickers (option extra_pp_stickers).
        DRLocationData("Photograph Extra PP Sticker - Entrance Plaza - Macaroon Sign", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Entrance Plaza - Everyone Luvs Books", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Entrance Plaza - Everyone Luvs Books German Poster", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Entrance Plaza - Lower Balloon Smiley Face", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Entrance Plaza - Someone Check That Guy's Camera", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Entrance Plaza - Basketball", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Entrance Plaza - Tennis Ball", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Entrance Plaza - Golf Ball", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Entrance Plaza - Fashion Fiesta", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Entrance Plaza - Mannequin Butt", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Entrance Plaza - Gold Sphere", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Entrance Plaza - Gryffindor Shield", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Entrance Plaza - Bikezip", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
    ],

    "Al Fresca Plaza": [
        # Survivors rescued from Al Fresca Plaza
        DRLocationData("Rescue Aaron Swoop", "Milk", DRLocationCategory.SURVIVOR),
        DRLocationData("Rescue Burt Thompson", "Coffee Creamer", DRLocationCategory.SURVIVOR),
        DRLocationData("Rescue Leah Stein", "Wine", DRLocationCategory.SURVIVOR),
        DRLocationData("Rescue Gordon Stalworth", "Well Done Steak", DRLocationCategory.SURVIVOR),

        # PP Stickers in Al Fresca Plaza
        DRLocationData("Photograph PP Sticker 35", "Uncooked Pizza", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 36", "Milk", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 37", "Coffee Creamer", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 38", "Wine", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 39", "Well Done Steak", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 40", "Yogurt", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 41", "Apple", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 42", "Pie", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 43", "Baguette", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 44", "Orange Juice", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 45", "Uncooked Pizza", DRLocationCategory.PP_STICKER),
        DRLocationData("Walk on Treadmill 1", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Walk on Treadmill 2", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Walk on Treadmill 3", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Walk on Treadmill 4", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Walk on Treadmill 5", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Walk on Treadmill 6", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Walk on All Treadmills", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Destroy Sandbag 1", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Destroy Sandbag 2", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Destroy Sandbag 3", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Destroy Sandbag 4", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Destroy All Sandbags", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Use the Microwave in Colombian Roastmasters - Al Fresca Plaza", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Use the Microwave in Hamburger Fiefdom", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Heat a pan on the Stove in Colombian Roastmasters - Al Fresca Plaza", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Kill Aaron Swoop", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill Burt Thompson", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill Leah Stein", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill Gordon Stalworth", "Milk", DRLocationCategory.KILL_SURVIVOR),
        # Appended: Extra PP Stickers (option extra_pp_stickers).
        DRLocationData("Photograph Extra PP Sticker - Al Fresca Plaza - McHandy's Hardware", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Al Fresca Plaza - Riverfield Jewelry Necklace", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Al Fresca Plaza - What You Lookin' Up There For?", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Al Fresca Plaza - Feeling Hungry Billboard", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Al Fresca Plaza - Toys Gone Mad! Sign", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
    ],

    "Leisure Park": [
        # Events in Leisure Park
        DRLocationData("Watch the convicts kill that poor guy", "Milk", DRLocationCategory.PSYCHO_SCOOP),

        # Survivors rescued from Leisure Park
        DRLocationData("Rescue Sophie Richard", "Milk", DRLocationCategory.SURVIVOR),

        # Events in Leisure Park
        DRLocationData("See the crashed helicopter", "Milk", DRLocationCategory.OVERTIME_SCOOP),
        DRLocationData("Hella Copter - Shoot down the Special Forces Helicopter", "Milk", DRLocationCategory.SPECIAL_FORCES_SCOOP),
        # DRLocationData("Ending D: Be a prisoner when time runs out", "Milk", DRLocationCategory.MAIN_SCOOP),

        # PP Stickers in Leisure Park
        DRLocationData("Photograph PP Sticker 86", "Milk", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 87", "Coffee Creamer", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 88", "Wine", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 89", "Well Done Steak", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 98", "Wine", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 99", "Well Done Steak", DRLocationCategory.PP_STICKER),

        # Appended rather than filed with the other convict entry above, since
        # ids come from list position.
        DRLocationData("Defeat the convicts", "Milk", DRLocationCategory.PSYCHO_SCOOP),
        DRLocationData("Kill Sophie Richard", "Milk", DRLocationCategory.KILL_SURVIVOR),
        # Appended: Extra PP Stickers (option extra_pp_stickers).
        DRLocationData("Photograph Extra PP Sticker - Leisure Park - Atomic Billboard", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Leisure Park - Food Court Mascot", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Leisure Park - Parking Sign", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Leisure Park - Ye Olde Toybox Billboard", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
    ],

    "Wonderland Plaza": [
        # Events in Wonderland Plaza
        DRLocationData("Meet Paul", "Milk", DRLocationCategory.PSYCHO_SCOOP),
        DRLocationData("Defeat Paul", "Milk", DRLocationCategory.PSYCHO_SCOOP),
        DRLocationData("Meet Adam", "Milk", DRLocationCategory.PSYCHO_SCOOP),
        DRLocationData("Defeat Adam", "Milk", DRLocationCategory.PSYCHO_SCOOP),
        DRLocationData("Meet Jo", "Milk", DRLocationCategory.PSYCHO_SCOOP),
        DRLocationData("Defeat Jo", "Milk", DRLocationCategory.PSYCHO_SCOOP),
        DRLocationData("Mall Worker - Find the secret passageway", "Milk", DRLocationCategory.PSYCHO_SCOOP),

        # Survivors rescued from Wonderland Plaza
        DRLocationData("Rescue Greg Simpson", "Milk", DRLocationCategory.SURVIVOR),
        DRLocationData("Rescue Yuu Tanaka", "Coffee Creamer", DRLocationCategory.SURVIVOR),
        DRLocationData("Rescue Shinji Kitano", "Wine", DRLocationCategory.SURVIVOR),
        DRLocationData("Rescue Tonya Waters", "Well Done Steak", DRLocationCategory.SURVIVOR),
        DRLocationData("Rescue Ross Folk", "Yogurt", DRLocationCategory.SURVIVOR),
        DRLocationData("Rescue Kay Nelson", "Apple", DRLocationCategory.SURVIVOR),
        DRLocationData("Rescue Lilly Deacon", "Milk", DRLocationCategory.SURVIVOR),
        DRLocationData("Rescue Kelly Carpenter", "Coffee Creamer", DRLocationCategory.SURVIVOR),
        DRLocationData("Rescue Janet Star", "Wine", DRLocationCategory.SURVIVOR),
        DRLocationData("Rescue Sally Mills", "Well Done Steak", DRLocationCategory.SURVIVOR),
        DRLocationData("Rescue Nick Evans", "Yogurt", DRLocationCategory.SURVIVOR),
        DRLocationData("Rescue Mindy Baker", "Apple", DRLocationCategory.SURVIVOR),
        DRLocationData("Rescue Debbie Willet", "Milk", DRLocationCategory.SURVIVOR),
        DRLocationData("Rescue Paul Carson", "Coffee Creamer", DRLocationCategory.SURVIVOR),
        DRLocationData("Rescue Leroy McKenna", "Wine", DRLocationCategory.SURVIVOR),
        DRLocationData("Rescue Susan Walsh", "Well Done Steak", DRLocationCategory.SURVIVOR),

        # PP Stickers in Wonderland Plaza
        DRLocationData("Photograph PP Sticker 57", "Coffee Creamer", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 58", "Wine", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 59", "Well Done Steak", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 60", "Yogurt", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 61", "Apple", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 62", "Pie", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 63", "Baguette", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 64", "Orange Juice", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 65", "Uncooked Pizza", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 66", "Milk", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 67", "Coffee Creamer", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 68", "Wine", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 69", "Well Done Steak", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 70", "Yogurt", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 71", "Apple", DRLocationCategory.PP_STICKER),


        # Overtime suppressant ingredients. Named "Find the ..." so the
        # Overtime First Aid Kit cannot be confused with the story one,
        # which is also in Seon's.
        DRLocationData("Find the Magnifying Glass", "Milk", DRLocationCategory.OVERTIME_SCOOP),
        DRLocationData("Camera Part [Brightness]", "Milk", DRLocationCategory.CAMERA_PART),
        DRLocationData("Ride the Space Rider", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Kill Greg Simpson", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill Yuu Tanaka", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill Shinji Kitano", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill Tonya Waters", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill Ross Folk", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill Kay Nelson", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill Lilly Deacon", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill Kelly Carpenter", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill Janet Star", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill Sally Mills", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill Nick Evans", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill Mindy Baker", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill Debbie Willet", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill Paul Carson", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill Leroy McKenna", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill Susan Walsh", "Milk", DRLocationCategory.KILL_SURVIVOR),
        # Appended: the first radio call Otis makes on entering the area.
        DRLocationData("Answer Otis's Call in Wonderland Plaza", "Milk", DRLocationCategory.OTIS_CALL),
        # Appended: Extra PP Stickers (option extra_pp_stickers).
        DRLocationData("Photograph Extra PP Sticker - Wonderland Plaza - Toys Gone Mad! Sign", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Wonderland Plaza - Balloon Smiley Face", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Wonderland Plaza - Shoes of a Lifetime", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Wonderland Plaza - These Have Magic Healing Powers", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Wonderland Plaza - Lipstick", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Wonderland Plaza - Fanfare Fashion Dressing Room", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Wonderland Plaza - Greg's Secret Passage", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Wonderland Plaza - Sunglasses in the Urinal", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Wonderland Plaza - Bunny Tail", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Wonderland Plaza - Gryffindor Shield", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Wonderland Plaza - I Wouldn't Touch That If I Were You", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Wonderland Plaza - He Asked You Not to Take a Picture of Him", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
    ],

    "North Plaza": [
        # Events in North Plaza
        DRLocationData("Complete Girl Hunting", "Milk", DRLocationCategory.MAIN_SCOOP),
        DRLocationData("Beat up Isabela", "Milk", DRLocationCategory.MAIN_SCOOP),
        DRLocationData("Complete Promise to Isabela", "Milk", DRLocationCategory.MAIN_SCOOP),
        DRLocationData("Save Isabela from the zombie", "Milk", DRLocationCategory.MAIN_SCOOP),
        DRLocationData("Frank sees a sick-ass RC Drone", "Milk", DRLocationCategory.OVERTIME_SCOOP),
        DRLocationData("Meet Cletus", "Milk", DRLocationCategory.PSYCHO_SCOOP),
        DRLocationData("Defeat Cletus", "Milk", DRLocationCategory.PSYCHO_SCOOP),

        # Survivors rescued from North Plaza
        DRLocationData("Rescue David Bailey", "Milk", DRLocationCategory.SURVIVOR),
        DRLocationData("Rescue Josh Manning", "Coffee Creamer", DRLocationCategory.SURVIVOR),
        DRLocationData("Rescue Barbara Patterson", "Well Done Steak", DRLocationCategory.SURVIVOR),
        DRLocationData("Rescue Rich Atkins", "Yogurt", DRLocationCategory.SURVIVOR),
        DRLocationData("Rescue Kindell Johnson", "Apple", DRLocationCategory.SURVIVOR),
        DRLocationData("Rescue Brett Styles", "Milk", DRLocationCategory.SURVIVOR),
        DRLocationData("Rescue Jonathan Picardson", "Coffee Creamer", DRLocationCategory.SURVIVOR),
        DRLocationData("Rescue Alyssa Laurent", "Well Done Steak", DRLocationCategory.SURVIVOR),

        # PP Stickers in North Plaza
        DRLocationData("Photograph PP Sticker 72", "Pie", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 73", "Baguette", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 76", "Milk", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 77", "Coffee Creamer", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 78", "Wine", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 79", "Well Done Steak", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 80", "Yogurt", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 81", "Apple", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 82", "Pie", DRLocationCategory.PP_STICKER),

        DRLocationData("Camera Part [Focus]", "Milk", DRLocationCategory.CAMERA_PART),
        DRLocationData("Kill David Bailey", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill Josh Manning", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill Barbara Patterson", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill Rich Atkins", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill Kindell Johnson", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill Brett Styles", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill Jonathan Picardson", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill Alyssa Laurent", "Milk", DRLocationCategory.KILL_SURVIVOR),
        # Appended: the first radio call Otis makes on entering the area.
        DRLocationData("Answer Otis's Call in North Plaza", "Milk", DRLocationCategory.OTIS_CALL),
        # Appended: Extra PP Stickers (option extra_pp_stickers).
        DRLocationData("Photograph Extra PP Sticker - North Plaza - DVD/Video Sign", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - North Plaza - Bet Greg Has a Secret Passage Here Too", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - North Plaza - Under Construction Sign", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - North Plaza - Look at the Pretty Flowers in Leisure Park", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - North Plaza - Boxes to Carlito's Hideout", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - North Plaza - Is That Banjo?", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - North Plaza - Isn't That Where Isabela Almost Got Eaten?", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - North Plaza - Ew", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - North Plaza - Bet You Didn't Know You Could Enter From This Side", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
    ],
    "Seon's Food and Stuff": [
        # Events in Seon's Food and Stuff
        DRLocationData("Meet Steven", "Milk", DRLocationCategory.MAIN_SCOOP),
        DRLocationData("Clean up... Register 6!", "Milk", DRLocationCategory.MAIN_SCOOP),

        # PP Stickers in Seon's Food and Stuff
        DRLocationData("Photograph PP Sticker 83", "Baguette", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 84", "Orange Juice", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 85", "Uncooked Pizza", DRLocationCategory.PP_STICKER),


        # Overtime suppressant ingredients. Named "Find the ..." so the
        # Overtime First Aid Kit cannot be confused with the story one,
        # which is also in Seon's.
        DRLocationData("Find the First Aid Kit", "Milk", DRLocationCategory.OVERTIME_SCOOP),
        DRLocationData("Obtain First Aid Kit", "Milk", DRLocationCategory.CHALLENGE),
    ],
    "Food Court": [
        # Events in Food Court
        DRLocationData("Complete Backup for Brad", "Milk", DRLocationCategory.MAIN_SCOOP),

        # Survivors rescued from the Food Court
        DRLocationData("Rescue Gil Jiminez", "Milk", DRLocationCategory.SURVIVOR),

        # PP Stickers in Food Court
        DRLocationData("Photograph PP Sticker 46", "Milk", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 47", "Coffee Creamer", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 48", "Wine", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 49", "Well Done Steak", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 50", "Yogurt", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 51", "Pie", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 52", "Pie", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 53", "Baguette", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 54", "Orange Juice", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 55", "Uncooked Pizza", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 56", "Milk", DRLocationCategory.PP_STICKER),


        # Overtime suppressant ingredients. Named "Find the ..." so the
        # Overtime First Aid Kit cannot be confused with the story one,
        # which is also in Seon's.
        DRLocationData("Find the Blender", "Milk", DRLocationCategory.OVERTIME_SCOOP),
        DRLocationData("Break Dish 1 in Row 1 in Chris's Fine Foods", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Break Dish 2 in Row 1 in Chris's Fine Foods", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Break Dish 3 in Row 1 in Chris's Fine Foods", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Break Dish 4 in Row 1 in Chris's Fine Foods", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Break Dish 5 in Row 1 in Chris's Fine Foods", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Break Dish 1 in Row 2 in Chris's Fine Foods", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Break Dish 2 in Row 2 in Chris's Fine Foods", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Break Dish 3 in Row 2 in Chris's Fine Foods", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Break Dish 4 in Row 2 in Chris's Fine Foods", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Break Dish 1 in Row 3 in Chris's Fine Foods", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Break Dish 2 in Row 3 in Chris's Fine Foods", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Break Dish 3 in Row 3 in Chris's Fine Foods", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Break Dish 4 in Row 3 in Chris's Fine Foods", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Break Dish 1 in Row 4 in Chris's Fine Foods", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Break Dish 2 in Row 4 in Chris's Fine Foods", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Break Dish 3 in Row 4 in Chris's Fine Foods", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Break Dish 4 in Row 4 in Chris's Fine Foods", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Break Dish 5 in Row 4 in Chris's Fine Foods", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Use the Microwave in Chris's Fine Foods", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Use the Microwave in That's a Spicy Meatball!", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Use the Microwave in Central Tacos", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Use the Microwave in Meaty's Burgers", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Use the Microwave in Jade Paradise", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Use the Microwave in Teresa's Oven", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Heat a pan on the Stove in Chris's Fine Foods", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Heat a pan on the Stove in That's a Spicy Meatball!", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Kill Gil Jiminez", "Milk", DRLocationCategory.KILL_SURVIVOR),
        # Appended: Extra PP Stickers (option extra_pp_stickers).
        DRLocationData("Photograph Extra PP Sticker - Food Court - That's a Spicy Meatball", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Food Court - Meaty's Habanero Burger Sign", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Food Court - Chris's Giant Steak", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Food Court - Bull", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Food Court - El No A You Smoko", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
    ],
    "Crislip's Home Saloon": [
        # Events in Crislip's Home Saloon
        DRLocationData("Meet Cliff", "Milk", DRLocationCategory.PSYCHO_SCOOP),
        DRLocationData("Defeat Cliff", "Milk", DRLocationCategory.PSYCHO_SCOOP),

        # PP Stickers in Crislip's Home Saloon
        DRLocationData("Photograph PP Sticker 74", "Orange Juice", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 75", "Uncooked Pizza", DRLocationCategory.PP_STICKER),
        # Appended: Extra PP Stickers (option extra_pp_stickers).
        DRLocationData("Photograph Extra PP Sticker - Crislip's Home Saloon - Cliff's Secret Passage", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Crislip's Home Saloon - Pot", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Crislip's Home Saloon - Map", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
    ],

    "Colby's Movieland": [
        # Events in Colby's Movieland
        DRLocationData("Meet Sean", "Milk", DRLocationCategory.PSYCHO_SCOOP),
        DRLocationData("Defeat Sean", "Milk", DRLocationCategory.PSYCHO_SCOOP),

        # Survivors rescued from Colby's Movieland
        DRLocationData("Rescue Beth Shrake", "Milk", DRLocationCategory.SURVIVOR),
        DRLocationData("Rescue Michelle Feltz", "Coffee Creamer", DRLocationCategory.SURVIVOR),
        DRLocationData("Rescue Nathan Crabbe", "Well Done Steak", DRLocationCategory.SURVIVOR),
        DRLocationData("Rescue Ray Mathison", "Yogurt", DRLocationCategory.SURVIVOR),
        DRLocationData("Rescue Cheryl Jones", "Apple", DRLocationCategory.SURVIVOR),

        # PP Stickers in Colby's Movieland
        DRLocationData("Photograph PP Sticker 15", "Uncooked Pizza", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 16", "Milk", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 17", "Coffee Creamer", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 18", "Wine", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 19", "Well Done Steak", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 20", "Yogurt", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 21", "Apple", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 22", "Pie", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 23", "Baguette", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 24", "Orange Juice", DRLocationCategory.PP_STICKER),
        DRLocationData("Kill Beth Shrake", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill Michelle Feltz", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill Nathan Crabbe", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill Ray Mathison", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill Cheryl Jones", "Milk", DRLocationCategory.KILL_SURVIVOR),
        # Appended: Extra PP Stickers (option extra_pp_stickers).
        DRLocationData("Photograph Extra PP Sticker - Colby's Movieland - Fox Poster", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Colby's Movieland - You Wouldn't Download a Car", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Colby's Movieland - Best Seat in the House", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Colby's Movieland - Where'd All the Seats Go?", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Colby's Movieland - Number 3 My Lord", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Colby's Movieland - Fire Exit Sign", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Colby's Movieland - Toilet Sign", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Colby's Movieland - How Old Do You Think That Popcorn Is?", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Colby's Movieland - Bet It's Out of Order", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
    ],

    "Maintenance Tunnel": [
        # Events in Maintenance Tunnel
        DRLocationData("Complete Bomb Collector", "Milk", DRLocationCategory.MAIN_SCOOP),
        DRLocationData("Beat Drivin Carlito", "Milk", DRLocationCategory.MAIN_SCOOP),

        # PP Stickers in Maintenance Tunnel
        DRLocationData("Photograph PP Sticker 90", "Yogurt", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 91", "Apple", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 92", "Pie", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 93", "Baguette", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 94", "Orange Juice", DRLocationCategory.PP_STICKER),

        # The five Bomb Collector trucks, named for the plaza each sits under.
        # Flags EV_TIMER_BOM00..04 (2066-2070), set on COLLECTING each bomb.
        # Appended last: location IDs are position-based per region.
        DRLocationData("Bomb Collector - Entrance Plaza Truck", "Milk", DRLocationCategory.MAIN_SCOOP),
        DRLocationData("Bomb Collector - North Plaza Truck", "Coffee Creamer", DRLocationCategory.MAIN_SCOOP),
        DRLocationData("Bomb Collector - Al Fresca Plaza Truck", "Yogurt", DRLocationCategory.MAIN_SCOOP),
        DRLocationData("Bomb Collector - Wonderland Plaza Truck", "Apple", DRLocationCategory.MAIN_SCOOP),
        DRLocationData("Bomb Collector - Seon's Food and Stuff Truck", "Orange Juice", DRLocationCategory.MAIN_SCOOP),
        DRLocationData("Obtain Maintenance Tunnel Key", "Milk", DRLocationCategory.CHALLENGE),
        # Appended: the first radio call Otis makes on entering the area.
        DRLocationData("Answer Otis's Call in Maintenance Tunnel", "Milk", DRLocationCategory.OTIS_CALL),
        # Appended: Extra PP Stickers (option extra_pp_stickers).
        DRLocationData("Photograph Extra PP Sticker - Maintenance Tunnel - Seon's Food & Stuff Sign", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Maintenance Tunnel - Wonderland Plaza Sign", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Maintenance Tunnel - Food Court Sign", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Maintenance Tunnel - Al Fresca Plaza Sign", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Maintenance Tunnel - Entrance Plaza Sign", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Maintenance Tunnel - Paradise Plaza Sign", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Maintenance Tunnel - North Plaza Sign", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Maintenance Tunnel - Maintenance Tunnel Key", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
    ],

    # Off the Maintenance Tunnel and nothing else, so its key gates all four.
    "Meat Processing Area": [
        # Events in the Meat Processing Area
        DRLocationData("Meet Larry", "Milk", DRLocationCategory.MAIN_SCOOP),
        DRLocationData("Complete The Butcher", "Milk", DRLocationCategory.MAIN_SCOOP),

        # PP Stickers in the Meat Processing Area
        DRLocationData("Photograph PP Sticker 95", "Uncooked Pizza", DRLocationCategory.PP_STICKER),
        DRLocationData("Photograph PP Sticker 96", "Milk", DRLocationCategory.PP_STICKER),
        # Appended: Extra PP Stickers (option extra_pp_stickers).
        DRLocationData("Photograph Extra PP Sticker - Meat Processing Area - Cuts of Beef Sign", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Meat Processing Area - Beef Round", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Meat Processing Area - Beef Chuck", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
    ],

    "Carlito's Hideout":[
        # Events in Carlito's Hideout
        DRLocationData("Escort Isabela to Carlito's Hideout and have a chat", "Milk", DRLocationCategory.MAIN_SCOOP),
        DRLocationData("Complete Memories", "Milk", DRLocationCategory.MAIN_SCOOP),
        DRLocationData("Scramble for a Suppressant", "Milk", DRLocationCategory.OVERTIME_SCOOP),
        DRLocationData("Honey Hunt", "Milk", DRLocationCategory.OVERTIME_SCOOP),


        # The Generator is the ninth cooking-equipment entry and is not
        # gated: it can arrive by cutscene instead of being picked up, and
        # that path sets no flags. Only its delivery is a check.
        DRLocationData("Give Isabela the Generator", "Milk", DRLocationCategory.OVERTIME_SCOOP),
        DRLocationData("Give Isabela the Blender", "Milk", DRLocationCategory.OVERTIME_SCOOP),
        DRLocationData("Give Isabela the First Aid Kit", "Milk", DRLocationCategory.OVERTIME_SCOOP),
        DRLocationData("Give Isabela the Coffee Filters", "Milk", DRLocationCategory.OVERTIME_SCOOP),
        DRLocationData("Give Isabela the Magnifying Glass", "Milk", DRLocationCategory.OVERTIME_SCOOP),
        DRLocationData("Give Isabela the Camp Stove", "Milk", DRLocationCategory.OVERTIME_SCOOP),
        DRLocationData("Give Isabela the Developing Solution", "Milk", DRLocationCategory.OVERTIME_SCOOP),
        DRLocationData("Give Isabela the Perfume Bottle", "Milk", DRLocationCategory.OVERTIME_SCOOP),
        DRLocationData("Give Isabela the Cold Spray", "Milk", DRLocationCategory.OVERTIME_SCOOP),

        # Queens one to four. The fifth is Honey Hunt, which the game
        # already marks with its own flag.
        DRLocationData("Give Isabela 1 Queen", "Milk", DRLocationCategory.OVERTIME_SCOOP),
        DRLocationData("Give Isabela 2 Queens", "Milk", DRLocationCategory.OVERTIME_SCOOP),
        DRLocationData("Give Isabela 3 Queens", "Milk", DRLocationCategory.OVERTIME_SCOOP),
        DRLocationData("Give Isabela 4 Queens", "Milk", DRLocationCategory.OVERTIME_SCOOP),
        # Appended: Extra PP Stickers (option extra_pp_stickers).
        DRLocationData("Photograph Extra PP Sticker - Carlito's Hideout - Do Kids Even Know What These Are?", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Carlito's Hideout - And This Is Where I'd Put My Suppressants, If I Had Any!", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Carlito's Hideout - Exit", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("Photograph Extra PP Sticker - Carlito's Hideout - There's a Second Exit?", "Orange Juice", DRLocationCategory.CUSTOM_STICKER),
    ],

    "Clock Tower Tunnel": [
        DRLocationData("Proceed through the cave with Isabela", "Milk", DRLocationCategory.OVERTIME_SCOOP),
        DRLocationData("Open Gate 1 in the Clock Tower Tunnel", "Milk", DRLocationCategory.OVERTIME_SCOOP),
        DRLocationData("Open Gate 2 in the Clock Tower Tunnel", "Milk", DRLocationCategory.OVERTIME_SCOOP),
        DRLocationData("Raise the final gate", "Milk", DRLocationCategory.OVERTIME_SCOOP),
        DRLocationData("Get to the Humvee", "Milk", DRLocationCategory.OVERTIME_SCOOP),
        DRLocationData("Fight a tank and win", "Milk", DRLocationCategory.OVERTIME_SCOOP),
        DRLocationData("Ending S: Beat up Brock with your bare fists!", "Victory", DRLocationCategory.EVENT),
    ],

    "Level Ups": [
        # Level up rewards (50 levels)
        DRLocationData("Reach Level 2", "Pie", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 3", "Baguette", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 4", "Orange Juice", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 5", "Uncooked Pizza", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 6", "Milk", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 7", "Coffee Creamer", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 8", "Wine", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 9", "Well Done Steak", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 10", "Yogurt", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 11", "Apple", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 12", "Pie", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 13", "Baguette", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 14", "Orange Juice", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 15", "Uncooked Pizza", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 16", "Milk", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 17", "Coffee Creamer", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 18", "Wine", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 19", "Well Done Steak", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 20", "Yogurt", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 21", "Apple", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 22", "Pie", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 23", "Baguette", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 24", "Orange Juice", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 25", "Uncooked Pizza", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 26", "Milk", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 27", "Coffee Creamer", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 28", "Wine", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 29", "Well Done Steak", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 30", "Yogurt", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 31", "Apple", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 32", "Pie", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 33", "Baguette", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 34", "Orange Juice", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 35", "Uncooked Pizza", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 36", "Milk", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 37", "Coffee Creamer", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 38", "Wine", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 39", "Well Done Steak", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 40", "Yogurt", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 41", "Apple", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 42", "Pie", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 43", "Baguette", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 44", "Orange Juice", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 45", "Uncooked Pizza", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 46", "Milk", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 47", "Coffee Creamer", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 48", "Wine", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 49", "Well Done Steak", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 50", "Milk", DRLocationCategory.LEVEL_UP),

        # Secondary level up rewards
        DRLocationData("Reach Level 10!", "Milk", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 20!", "Milk", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 30!", "Milk", DRLocationCategory.LEVEL_UP),
        DRLocationData("Reach Level 40!", "Milk", DRLocationCategory.LEVEL_UP),
    ],

    "Challenges": [
        DRLocationData("Level Max - Reach level 50", "Milk", DRLocationCategory.CHALLENGE),
        # DRLocationData("Kill 50 zombies by hand", "Milk", DRLocationCategory.CHALLENGE),
        # DRLocationData("Kill 100 zombies by hand", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Road Rage - Kill 500 zombies with vehicles", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Road Warrior - Kill 1,000 zombies with vehicles", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Quarter Marathon Runner - Cover a distance of 6.55 miles", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Sharp Dresser - Change into 5 different costumes", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Clothes Horse - Change into every costume", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Meet and Greet - Encounter 10 survivors", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Social Butterfly - Encounter 50 survivors", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Pied Piper - Get 48 survivors to join", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Zombie Hunter - Kill 1,000 zombies", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Zombie Slayer - Kill 2,000 zombies", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Zombie Exterminator - Kill 5,000 zombies", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Zombie Killer - Kill 10,000 zombies", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Legendary Soldier - Defeat 10 Special Forces", "Milk", DRLocationCategory.SPECIAL_FORCES_SCOOP),
        DRLocationData("Destroy all of the wall plates in the Food Court", "Milk", DRLocationCategory.PP_BONUS),
        DRLocationData("Taking Aim - Fire 30 bullets", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Bullet Point - Fire 300 bullets", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Zombie Road - Ride zombies for 33 feet", "Milk", DRLocationCategory.CHALLENGE),
        # DRLocationData("Indoorsman - Spend 12 hours indoors", "Milk", DRLocationCategory.CHALLENGE),
        # DRLocationData("Outdoorsman - Spend 12 hours outdoors", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Self Defense - Defeat a psychopath", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Peace Keeper - Defeat 5 psychopaths", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Not Interested - Defeat at least 50 cultists", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Raining Zombies - Knock aside 10 zombies with a parasol", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Rampage - Defeat 100 enemies with a rocket launcher", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Portraiture - Photograph 10 survivors", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Census Taker - Photograph 30 survivors", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Mad House - Photograph 8 psychopaths", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("PP Photo - Photograph 10 PP Stickers", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("PP Photo II - Photograph 20 PP Stickers", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("PP Photo III - Photograph 30 PP Stickers", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("PP Photo IV - Photograph 40 PP Stickers", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("PP Photo V - Photograph 50 PP Stickers", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("PP Photo VI - Photograph 60 PP Stickers", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("PP Photo VII - Photograph 70 PP Stickers", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("PP Photo VIII - Photograph 80 PP Stickers", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("PP Photo IX - Photograph 90 PP Stickers", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("PP Collector - Photograph 100 PP Stickers", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Tour Guide - Escort 8 survivors at once", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("The Grateful Eight - Escort 8 female survivors at once", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Good Samaritan - Rescue 5 survivors", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Humanist - Rescue 10 survivors", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Lifeguard - Rescue 15 survivors", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Rescuer - Rescue 20 survivors", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Protector - Rescue 25 survivors", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Hero - Rescue 30 survivors", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Guardian - Rescue 35 survivors", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Guardian Angel - Rescue 40 survivors", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Shepherd - Rescue 45 survivors", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Saint - Rescue 48 survivors", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("The Artiste - Score 10,000 PP in one photo", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Group Photo - Get 50 targets in one photo", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Freefall - Drop from 16 feet", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Strike! - Bowl over 5 zombies with one ball", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Stunt Rider - Jump a vehicle 33 feet", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Nice Shot! - Hit a golf ball 100 meters", "Milk", DRLocationCategory.CHALLENGE),
        # Appended, never inserted: ids are positional within the table.
        # Both are sphere 0 by way of the Challenges blanket rule.
        DRLocationData("Welcome to Hell - Visit the Willamette Parkview Mall", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Photojournalist - Take your first photograph", "Milk", DRLocationCategory.CHALLENGE),

        DRLocationData("Kill 5 survivors", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill 10 survivors", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill 15 survivors", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill 20 survivors", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill 25 survivors", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill 30 survivors", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill 35 survivors", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill 40 survivors", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill 45 survivors", "Milk", DRLocationCategory.KILL_SURVIVOR),
        DRLocationData("Kill 48 survivors", "Milk", DRLocationCategory.KILL_SURVIVOR),
        # Appended (2026-09-11): the Costume Party achievement, counted from
        # the save's mask counter by ChallengeTracker like the strike.
        DRLocationData("Costume Party - Put novelty masks on 10 zombies", "Milk", DRLocationCategory.CHALLENGE),
        # Appended: the second set of PP sticker milestones, counting the extra
        # stickers too: 110 to 190, and PP Collector II for all 200 (the first
        # row). PP Collector stays at 100. Only with the Extra PP Stickers option.
        DRLocationData("PP Collector II - Photograph 200 PP Stickers", "Milk", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("PP Photo XI - Photograph 110 PP Stickers", "Milk", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("PP Photo XII - Photograph 120 PP Stickers", "Milk", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("PP Photo XIII - Photograph 130 PP Stickers", "Milk", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("PP Photo XIV - Photograph 140 PP Stickers", "Milk", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("PP Photo XV - Photograph 150 PP Stickers", "Milk", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("PP Photo XVI - Photograph 160 PP Stickers", "Milk", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("PP Photo XVII - Photograph 170 PP Stickers", "Milk", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("PP Photo XVIII - Photograph 180 PP Stickers", "Milk", DRLocationCategory.CUSTOM_STICKER),
        DRLocationData("PP Photo XIX - Photograph 190 PP Stickers", "Milk", DRLocationCategory.CUSTOM_STICKER),
        # Appended: Spitter Only takes the place of "Pied Piper - Get 48 survivors to join".
        # Paul cannot be rescued there, so 47 is the most that can join.
        DRLocationData("Pied Piper - Get 47 survivors to join", "Milk", DRLocationCategory.CHALLENGE),
        # Appended: the No, Thank You achievement, from the same cult kill counter.
        DRLocationData("No, Thank You - Defeat at least 100 cultists", "Milk", DRLocationCategory.CHALLENGE),
        # Appended: the Punisher and Psycho Photo achievements, from the same
        # psychopath kill and photo counters as their neighbours.
        DRLocationData("Punisher - Defeat 10 psychopaths", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Psycho Photo - Photograph 4 psychopaths", "Milk", DRLocationCategory.CHALLENGE),
        # Appended: Zombie Jessie killed in the Security Room, the end of The Facts.
        # An Overtime check: it exists on Ending S only and goes with the rest
        # of them under Exclude OT Checks.
        DRLocationData("Snuff Shot J - Kill Zombie Jessie", "Milk", DRLocationCategory.OVERTIME_SCOOP),
        # Appended: bare-hand kills, from the save's own counter. The original
        # rows near the top stay commented out so no ID moves.
        DRLocationData("Karate Pro - Kill 50 zombies by hand", "Milk", DRLocationCategory.CHALLENGE),
        DRLocationData("Karate Champ - Kill 100 zombies by hand", "Milk", DRLocationCategory.CHALLENGE),
        # Appended: the Primus achievement, from the game's own count of Special
        # Forces killed bare-handed. Overtime only: the Special Forces option
        # sends the soldiers home after ten kills and the helicopter, which
        # could leave it unfinishable.
        DRLocationData("Primus - Defeat 30 Special Forces bare-handed", "Milk", DRLocationCategory.OVERTIME_SCOOP),
    ]
}

location_dictionary: Dict[str, DRLocationData] = {}
for location_table in location_tables.values():
    location_dictionary.update({location_data.name: location_data for location_data in location_table})


# ----------------------------------------------------------------------------
# Zombie Kills
#
# Kills are counted per area at runtime by hooking the engine's own increment,
# so a check lands the moment the kill happens rather than on the way out of
# the area. There is no engine-side per-area counter -- these are DRAP's.
#
# Each area's top threshold is what it takes to clear: 6 mains at 2000, 4
# minors at 1000, Leisure Park at 10000 and the Tunnels at 27594 come to
# 53594, the Zombie Genocider number.
# ----------------------------------------------------------------------------

# Indexed by ZombieKillTiers.value, so the order is the option order.
ZOMBIE_KILL_TIER_NAMES = ["none", "easy", "normal", "nightmare", "genocide"]

# region -> {tier: [thresholds]}, from drdr_shared.json so the runtime can
# read the same numbers. A tier lists every threshold active at it, not just
# the ones it adds.
ZOMBIE_KILL_TIERS: Dict[str, Dict[str, List[int]]] = SHARED_ZOMBIE_KILL_TIERS


# The whole-game "Kill N zombies" milestones. Above 2000 they only exist with
# a tier that already has checks that high: 5000 from normal up, 10000 at
# genocide.
KILL_MILESTONES = (1000, 2000, 5000, 10000)

# Milestones that are also achievements carry the achievement's name. Code that
# builds a milestone's name from its number goes through milestone_name().
ACHIEVEMENT_MILESTONES = {
    "Kill 1000 zombies": "Zombie Hunter - Kill 1,000 zombies",
    "Kill 10000 zombies": "Zombie Killer - Kill 10,000 zombies",
    "Rescue 10 survivors": "Humanist - Rescue 10 survivors",
    "Photograph 10 PP Stickers": "PP Photo - Photograph 10 PP Stickers",
    "Photograph 20 PP Stickers": "PP Photo II - Photograph 20 PP Stickers",
    "Photograph 30 PP Stickers": "PP Photo III - Photograph 30 PP Stickers",
    "Photograph 40 PP Stickers": "PP Photo IV - Photograph 40 PP Stickers",
    "Photograph 50 PP Stickers": "PP Photo V - Photograph 50 PP Stickers",
    "Photograph 60 PP Stickers": "PP Photo VI - Photograph 60 PP Stickers",
    "Photograph 70 PP Stickers": "PP Photo VII - Photograph 70 PP Stickers",
    "Photograph 80 PP Stickers": "PP Photo VIII - Photograph 80 PP Stickers",
    "Photograph 90 PP Stickers": "PP Photo IX - Photograph 90 PP Stickers",
    "Photograph 110 PP Stickers": "PP Photo XI - Photograph 110 PP Stickers",
    "Photograph 120 PP Stickers": "PP Photo XII - Photograph 120 PP Stickers",
    "Photograph 130 PP Stickers": "PP Photo XIII - Photograph 130 PP Stickers",
    "Photograph 140 PP Stickers": "PP Photo XIV - Photograph 140 PP Stickers",
    "Photograph 150 PP Stickers": "PP Photo XV - Photograph 150 PP Stickers",
    "Photograph 160 PP Stickers": "PP Photo XVI - Photograph 160 PP Stickers",
    "Photograph 170 PP Stickers": "PP Photo XVII - Photograph 170 PP Stickers",
    "Photograph 180 PP Stickers": "PP Photo XVIII - Photograph 180 PP Stickers",
    "Photograph 190 PP Stickers": "PP Photo XIX - Photograph 190 PP Stickers",
    "Rescue 48 survivors": "Saint - Rescue 48 survivors",
    "Kill 2000 zombies": "Zombie Slayer - Kill 2,000 zombies",
    "Kill 5000 zombies": "Zombie Exterminator - Kill 5,000 zombies",
    "Rescue 5 survivors": "Good Samaritan - Rescue 5 survivors",
    "Rescue 15 survivors": "Lifeguard - Rescue 15 survivors",
    "Rescue 20 survivors": "Rescuer - Rescue 20 survivors",
    "Rescue 25 survivors": "Protector - Rescue 25 survivors",
    "Rescue 30 survivors": "Hero - Rescue 30 survivors",
    "Rescue 35 survivors": "Guardian - Rescue 35 survivors",
    "Rescue 40 survivors": "Guardian Angel - Rescue 40 survivors",
    "Rescue 45 survivors": "Shepherd - Rescue 45 survivors",
}


def milestone_name(plain: str) -> str:
    return ACHIEVEMENT_MILESTONES.get(plain, plain)
KILL_MILESTONE_CAPS = {"none": 2000, "easy": 2000, "normal": 5000,
                       "nightmare": 5000, "genocide": 10000}


def kill_milestone_dropped(tier: str) -> List[str]:
    """Whole-game kill milestone names a tier leaves out."""
    cap = KILL_MILESTONE_CAPS.get(tier, 2000)
    return [milestone_name(f"Kill {n} zombies") for n in KILL_MILESTONES if n > cap]


def zombie_kill_location_name(threshold: int, region: str) -> str:
    return f"Kill {threshold} zombies in {region}"


def zombie_kill_locations(tier: str) -> List[str]:
    """Every kill location active at a tier, in table order."""
    out: List[str] = []
    for region, tiers in ZOMBIE_KILL_TIERS.items():
        for threshold in tiers.get(tier, []):
            out.append(zombie_kill_location_name(threshold, region))
    return out


# Kill locations live in their own table rather than in each area's, because
# their rules are not just "can you reach this area" -- they also carry
# mall-progress, car and weapon requirements. A location cannot escape its
# region's reachability, so the region is a neutral one and Rules.py writes
# out every rule.
#
# Every threshold is listed; the ZombieKillTiers option decides which are
# created, in __init__.create_regions.
location_tables["Zombie Kills"] = [
    DRLocationData("Kill 10 zombies in Paradise Plaza", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 25 zombies in Paradise Plaza", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 50 zombies in Paradise Plaza", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 100 zombies in Paradise Plaza", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 250 zombies in Paradise Plaza", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 500 zombies in Paradise Plaza", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 1000 zombies in Paradise Plaza", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 2000 zombies in Paradise Plaza", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 10 zombies in Entrance Plaza", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 25 zombies in Entrance Plaza", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 50 zombies in Entrance Plaza", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 100 zombies in Entrance Plaza", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 250 zombies in Entrance Plaza", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 500 zombies in Entrance Plaza", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 1000 zombies in Entrance Plaza", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 2000 zombies in Entrance Plaza", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 10 zombies in Al Fresca Plaza", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 25 zombies in Al Fresca Plaza", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 50 zombies in Al Fresca Plaza", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 100 zombies in Al Fresca Plaza", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 250 zombies in Al Fresca Plaza", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 500 zombies in Al Fresca Plaza", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 1000 zombies in Al Fresca Plaza", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 2000 zombies in Al Fresca Plaza", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 10 zombies in Food Court", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 25 zombies in Food Court", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 50 zombies in Food Court", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 100 zombies in Food Court", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 250 zombies in Food Court", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 500 zombies in Food Court", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 1000 zombies in Food Court", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 2000 zombies in Food Court", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 10 zombies in Wonderland Plaza", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 25 zombies in Wonderland Plaza", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 50 zombies in Wonderland Plaza", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 100 zombies in Wonderland Plaza", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 250 zombies in Wonderland Plaza", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 500 zombies in Wonderland Plaza", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 1000 zombies in Wonderland Plaza", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 2000 zombies in Wonderland Plaza", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 10 zombies in North Plaza", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 25 zombies in North Plaza", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 50 zombies in North Plaza", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 100 zombies in North Plaza", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 250 zombies in North Plaza", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 500 zombies in North Plaza", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 1000 zombies in North Plaza", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 2000 zombies in North Plaza", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 10 zombies in Crislip's Home Saloon", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 25 zombies in Crislip's Home Saloon", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 50 zombies in Crislip's Home Saloon", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 100 zombies in Crislip's Home Saloon", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 250 zombies in Crislip's Home Saloon", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 500 zombies in Crislip's Home Saloon", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 1000 zombies in Crislip's Home Saloon", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 10 zombies in Seon's Food and Stuff", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 25 zombies in Seon's Food and Stuff", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 50 zombies in Seon's Food and Stuff", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 100 zombies in Seon's Food and Stuff", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 250 zombies in Seon's Food and Stuff", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 500 zombies in Seon's Food and Stuff", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 1000 zombies in Seon's Food and Stuff", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 10 zombies in Colby's Movieland", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 25 zombies in Colby's Movieland", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 50 zombies in Colby's Movieland", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 100 zombies in Colby's Movieland", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 250 zombies in Colby's Movieland", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 500 zombies in Colby's Movieland", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 1000 zombies in Colby's Movieland", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 10 zombies in Leisure Park", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 25 zombies in Leisure Park", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 50 zombies in Leisure Park", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 100 zombies in Leisure Park", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 250 zombies in Leisure Park", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 500 zombies in Leisure Park", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 1000 zombies in Leisure Park", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 2000 zombies in Leisure Park", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 5000 zombies in Leisure Park", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 10000 zombies in Leisure Park", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 10 zombies in Maintenance Tunnel", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 25 zombies in Maintenance Tunnel", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 50 zombies in Maintenance Tunnel", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 100 zombies in Maintenance Tunnel", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 250 zombies in Maintenance Tunnel", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 500 zombies in Maintenance Tunnel", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 1000 zombies in Maintenance Tunnel", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 2000 zombies in Maintenance Tunnel", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 5000 zombies in Maintenance Tunnel", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 10000 zombies in Maintenance Tunnel", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 15000 zombies in Maintenance Tunnel", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 20000 zombies in Maintenance Tunnel", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 27594 zombies in Maintenance Tunnel", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Zombie Genocider: Kill 53,594 zombies across the mall", "Victory", DRLocationCategory.EVENT),
    # The Warehouse came later (2026-09-11) and sits behind the event so the
    # rows above keep their ids.
    DRLocationData("Kill 10 zombies in Warehouse", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 25 zombies in Warehouse", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 50 zombies in Warehouse", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 100 zombies in Warehouse", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 250 zombies in Warehouse", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 500 zombies in Warehouse", "Milk", DRLocationCategory.ZOMBIE_KILL),
    DRLocationData("Kill 1000 zombies in Warehouse", "Milk", DRLocationCategory.ZOMBIE_KILL),
]


# KillSanity: every kill in an area up to its genocide threshold is a
# location. Built in full so IDs are stable; the option and the tier decide
# how many are created. The area tops sum to the Genocider count.
KILL_SANITY_TOPS: Dict[str, int] = {
    _region: max(_tiers["genocide"]) for _region, _tiers in ZOMBIE_KILL_TIERS.items()
}
KILL_SANITY_MAX = sum(KILL_SANITY_TOPS.values())


def kill_sanity_location_name(n: int, region: str) -> str:
    return f"Zombie Kill {n} in {region}"


location_tables["Kill Sanity"] = [
    DRLocationData(kill_sanity_location_name(_n, _region), "Milk", DRLocationCategory.KILL_SANITY)
    for _region, _top in KILL_SANITY_TOPS.items()
    for _n in range(1, _top + 1)
]

# Name groups for the KillSanity locations: one per area and one for all of
# them. The option pickers do not offer the 53,594 individual names (they
# hung the Options Creator, #60), so these are how a player excludes or
# prioritises kills.
KILL_SANITY_GROUP_ALL = "KillSanity"


def kill_sanity_group_name(region: str) -> str:
    return f"KillSanity - {region}"


kill_sanity_location_groups: Dict[str, set] = {KILL_SANITY_GROUP_ALL: set()}
for _loc in location_tables["Kill Sanity"]:
    _area = _loc.name.split(" in ", 1)[1]
    kill_sanity_location_groups.setdefault(kill_sanity_group_name(_area), set()).add(_loc.name)
    kill_sanity_location_groups[KILL_SANITY_GROUP_ALL].add(_loc.name)

# ItemSanity: one location per item type, in drdr_shared.json order so the
# ids stay put. Like the kills it sits in a neutral region; Rules.py asks for
# any of the areas that place the item.
location_tables["Item Sanity"] = [
    DRLocationData(_entry["location_name"], "Milk", DRLocationCategory.ITEM_SANITY)
    for _entry in ITEM_SANITY
]
ITEM_SANITY_REGIONS: Dict[str, List[str]] = {
    _entry["location_name"]: list(_entry["regions"]) for _entry in ITEM_SANITY
}
# Pickups that also wait on something besides an area: another location
# reached first (a cooked dish needs its raw food, a mannequin part its
# mannequin, a drop its carrier) and AP items the player holds.
ITEM_SANITY_REQUIRES_LOCATIONS: Dict[str, List[str]] = {
    _entry["location_name"]: list(_entry["requires_locations"])
    for _entry in ITEM_SANITY if _entry.get("requires_locations")
}
ITEM_SANITY_REQUIRES_ITEMS: Dict[str, List[str]] = {
    _entry["location_name"]: list(_entry["requires_items"])
    for _entry in ITEM_SANITY if _entry.get("requires_items")
}

# The area each kill location counts for. The region above is a neutral one,
# so the name is the only place the area survives -- Rules.py needs it back.
ZOMBIE_KILL_REGION_OF = {
    zombie_kill_location_name(_threshold, _region): _region
    for _region, _tiers in ZOMBIE_KILL_TIERS.items()
    for _threshold in _tiers["genocide"]
}

# ---------------------------------------------------------------------------
# Psycho goal
# ---------------------------------------------------------------------------
# There is one "Kill <name>" beside every "Rescue <name>", in the same region.
# This maps a survivor's name to their kill location so the rules can be built
# from the rescue rules rather than written out twice.
KILL_LOCATION_OF: dict = {
    _d.name[len("Kill "):]: _d.name
    for _table in location_tables.values()
    for _d in _table
    if _d.category == DRLocationCategory.KILL_SURVIVOR
    and not _d.name.endswith(" survivors")
}

# The survivor ladder. Psycho counts kills where a normal seed counts
# rescues, so both use these numbers -- 48 rather than 50 because Brad,
# Barnaby and Isabela cannot be counted.
SURVIVOR_MILESTONES = [5, 10, 15, 20, 25, 30, 35, 40, 45, 48]


location_dictionary.update({
    location_data.name: location_data
    for location_table in location_tables.values()
    for location_data in location_table
})
