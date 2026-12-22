-- mudmap shipped layer: the atlas's map data answers for rooms not walked.
package.path = "3scapes/?.lua;3scapes/atlas/?.lua;generic/?.lua;tests/?.lua;" .. package.path

local failures = 0
local out = print   -- results print even while a test captures print
local function check(name, ok, detail)
  out("CASE " .. name .. ": " .. (ok and "PASS" or ("FAIL" .. (detail and (" - " .. tostring(detail)) or ""))))
  if not ok then failures = failures + 1 end
end

lera = { time = function() return 1000 end }
local stored = nil
store = { load = function() end, get = function() return stored end, set = function(d) stored = d end,
  save = function() end, path = function() return "/tmp" end }
plugin = { get = function() return nil end }
ui = { box = function() end, rect = function(x, y, w, h) return { x = x, y = y, w = w, h = h } end,
  text = function() end }
local real_require = require
local required = {}
require = function(name)
  if name == "command" then return { register = function() return 1 end, unregister = function() return true end } end
  required[name] = (required[name] or 0) + 1
  return real_require(name)
end
local printed = {}
local real_print = print
print = function(s) printed[#printed + 1] = tostring(s) end

local mp = require("mapper")
mp.on_load()
local data = require("atlas_mudmap").new("fixtures.mudmap.")
check("the_index_is_read", data.available() and data.area_of_room(101) == "Town")
mp.set_shipped(data)

required = {}
check("nothing_loads_before_it_is_asked", next(required) == nil)
local gate = mp.get_room(101)
check("an_unwalked_shipped_room_is_known", gate and gate.name == "Gate" and gate.area == "Town"
  and gate.connections.n == 102 and gate.desc == "The town gate.")
check("an_area_loads_only_when_asked", required["fixtures.mudmap.town"] == 1
  and required["fixtures.mudmap.wood"] == nil)
local names = table.concat(mp.areas(), ",")
check("shipped_areas_are_listed", names:find("Town", 1, true) and names:find("Wood", 1, true), names)
local town = mp.get_area("Town")
check("a_shipped_area_has_its_rooms", town and town.rooms[101] and town.rooms[102])

-- A walked room wins; its walked links stay and shipped ones join.
mp.import_area({ format = "atlas-area", version = 1, area = { name = "Town" },
  rooms = { [101] = { name = "Gate (walked)", exits = { "n", "w" }, connections = { n = 102 } } },
  links = { [101] = { { to = 102, command = "climb wall", kind = "special" } } } })
local walked = mp.get_room(101)
check("a_walked_room_wins", walked and walked.name == "Gate (walked)", walked and walked.name)
check("the_shipped_note_stays_for_a_walked_room",
  mp.shipped_about(101) == "Some exits are only there at times.", mp.shipped_about and mp.shipped_about(101))
check("a_room_without_a_shipped_note_has_none", mp.shipped_about(102) == nil)
check("a_shipped_room_kind_is_known", mp.shipped_kind(102) == "shop" and mp.shipped_kind(101) == nil)
local cmds = {}
for _, l in ipairs(mp.links(101)) do cmds[l.command] = (cmds[l.command] or 0) + 1 end
check("shipped_links_join_walked_ones", cmds["climb wall"] == 1 and cmds["knock"] == 1)
town = mp.get_area("Town")
check("a_walked_area_still_lists_shipped_rooms", town.rooms[101] and town.rooms[102])
town.display = "Old Town"
check("writes_to_an_area_reach_the_walked_area", mp.get_area("Town").display == "Old Town")

local saved = mp.save_data()
check("shipped_rooms_are_not_saved", saved.rooms["101"] ~= nil and saved.rooms["102"] == nil
  and saved.rooms["201"] == nil)

printed = {}
check("a_damaged_area_is_skipped", mp.get_room(301) == nil)
mp.get_room(301)
local said = 0
for _, s in ipairs(printed) do if s:find("Ruin", 1, true) then said = said + 1 end end
check("and_said_once", said == 1, said)

-- A wrong index version turns the layer off.
package.loaded["fixtures.mudmap.index"] = { format = "mudmap-index", version = 2, areas = {}, rooms = {} }
local bad = require("atlas_mudmap").new("fixtures.mudmap.")
check("wrong_index_version_disables_the_layer", not bad.available())

print = real_print
-- Rooms never walked are searched by name, or by kind ("shop"), from the
-- search index: no area file is read for it.
required = {}
local function found_ids(q)
  local ids = {}
  for _, f in ipairs(mp.search_rooms(q)) do ids[#ids + 1] = f.id .. "=" .. f.why end
  return table.concat(ids, ",")
end
check("an_unwalked_room_is_found_by_name", found_ids("grove") == "201=map", found_ids("grove"))
check("the_search_reads_no_area_file", required["fixtures.mudmap.wood"] == nil)
check("a_room_is_found_by_its_kind", found_ids("shop") == "102=map: shop", found_ids("shop"))
check("a_walked_room_is_found_once", found_ids("gate") == "101=name", found_ids("gate"))

-- Area levels from the index (each area's .rating), no area file read.
check("an_area_level_comes_from_the_index", data.area_level("Town") == 30
  and data.area_level("Ruin") == nil)
check("the_mapper_answers_a_shipped_level", mp.shipped_level("Wood") == 8
  and mp.shipped_level("Nowhere") == nil)

-- Realm and creator from the game's area list, carried in the index.
local town_info = data.area_info("Town")
check("an_area_realm_and_creator_come_from_the_index", town_info and town_info.realm == "Fantasy"
  and town_info.creator == "Amy" and data.area_info("Wood") == nil)
local shipped_town = mp.shipped_info("Town")
check("the_mapper_answers_a_shipped_realm", shipped_town and shipped_town.realm == "Fantasy"
  and mp.shipped_info("Nowhere") == nil)

-- The library shows levels, sorts by them and filters on a level range,
-- for a wizard only: players never see an area's level in the game.
plugin = { get = function(name) if name == "mapper" then return mp end end }
local lib = require("atlas_library")
local rating = require("atlas_rating")
check("a_player_cannot_sort_by_level", lib.set_sort("level") == false)
local player_search = {}
for _, e in ipairs(lib.entries("20-40")) do player_search[#player_search + 1] = e.name end
check("a_players_number_search_is_no_level_range", #player_search == 0,
  table.concat(player_search, ","))
rating.set_wizard(true)

-- An area never walked is listed from the index alone: its file stays
-- unread, and none of it counts as explored.
required = {}
local listed = {}
for _, e in ipairs(lib.entries()) do listed[e.name] = e end
check("an_unwalked_area_is_listed_without_loading_it", listed.Wood
  and listed.Wood.rooms == 1 and required["fixtures.mudmap.wood"] == nil)
check("an_unwalked_area_is_not_explored", listed.Wood and listed.Wood.explored == 0,
  listed.Wood and listed.Wood.explored)
-- Town: one of its two map rooms walked (101, imported above).
check("explored_counts_walked_rooms_of_the_map", listed.Town
  and listed.Town.explored == 0.5, listed.Town and listed.Town.explored)
check("the_library_sorts_by_level", lib.set_sort("level"))
-- A walked area with no shipped level sorts after the levelled ones.
mp.import_area({ format = "atlas-area", version = 1, area = { name = "Glade" },
  rooms = { [901] = { name = "Clearing", exits = {}, connections = {} } }, links = {} })
local order = {}
for _, e in ipairs(lib.entries()) do
  if e.name == "Town" or e.name == "Wood" or e.name == "Glade" then order[#order + 1] = e.name end
end
check("level_order_is_low_first_unknown_last", table.concat(order, ",") == "Wood,Town,Glade",
  table.concat(order, ","))
local town_entry
for _, e in ipairs(lib.entries()) do if e.name == "Town" then town_entry = e end end
check("an_entry_carries_its_level", town_entry and town_entry.level == 30)
local ranged = {}
for _, e in ipairs(lib.entries("20-40")) do ranged[#ranged + 1] = e.name end
check("a_level_range_filters_the_list", table.concat(ranged, ",") == "Town", table.concat(ranged, ","))
local one = {}
for _, e in ipairs(lib.entries("8")) do one[#one + 1] = e.name end
check("a_single_level_is_a_range_of_one", table.concat(one, ",") == "Wood", table.concat(one, ","))

-- The game names an area differently from the shipped map (another .rating
-- than the mirror had): the shipped area its walked rooms are in still fills
-- the map. "Unknown" never does: it is many unrelated rooms.
mp.import_area({ format = "atlas-area", version = 1, area = { name = "Town Gate" },
  rooms = { [102] = { name = "Shop (walked)", exits = {}, connections = {} } }, links = {} })
local edge = mp.get_area("Town Gate")
check("a_renamed_area_finds_its_shipped_map_by_room", edge and edge.rooms[102] and edge.rooms[101])
check("its_name_stays_the_games", edge and edge.name == "Town Gate")

mp.import_area({ format = "atlas-area", version = 1, area = { name = "Unknown: Cellar" },
  rooms = { [301] = { name = "Cellar", exits = {}, connections = {} } }, links = {} })
local cellar = mp.get_area("Unknown: Cellar")
check("an_unknown_group_takes_no_shipped_map", cellar and not cellar.rooms[102])

-- Walked under the game's name, the shipped name is not listed again.
mp.import_area({ format = "atlas-area", version = 1, area = { name = "Wood's Edge" },
  rooms = { [201] = { name = "Clearing", exits = {}, connections = {} } }, links = {} })
local listed_names = {}
for _, n in ipairs(mp.areas()) do listed_names[n] = true end
check("the_shipped_name_is_not_listed_twice", listed_names["Wood's Edge"] and not listed_names["Wood"])

-- The shipped "Unknown" is every room the game names no area for, not an
-- area: it is never listed, and an area you walked called "Unknown" does
-- not take its rooms.
local names_now = {}
for _, n in ipairs(mp.areas()) do names_now[n] = true end
check("the_shipped_unknown_is_not_listed", not names_now["Unknown"])
mp.import_area({ format = "atlas-area", version = 1, area = { name = "Unknown" },
  rooms = { [600] = { name = "Hub", exits = {}, connections = {} } }, links = {} })
local unk = mp.get_area("Unknown")
check("a_walked_unknown_takes_no_shipped_rooms", unk and unk.rooms[600] and not unk.rooms[501])

-- A shipped grid room's place on its grid reaches the layout.
local g102 = mp.grid_at(102)
check("a_grid_rooms_place_is_known", g102 and g102.x == 0 and g102.y == -1 and g102.z == 0)
check("a_room_off_any_grid_has_none", mp.grid_at(201) == nil)

-- A group you walked that the game calls Unknown takes the shipped Unknown
-- group holding the same rooms (mudmap splits them the same way).
mp.import_area({ format = "atlas-area", version = 1, area = { name = "Unknown: My Keep" },
  rooms = { [701] = { name = "Keep Hall", exits = {}, connections = {}, raw_area = "Unknown" } },
  links = {} })
local keep = mp.get_area("Unknown: My Keep")
check("a_walked_unknown_group_gets_its_shipped_rooms", keep and keep.rooms[701] and keep.rooms[702])

-- The library skips shipped Unknown groups you never walked (a room or two
-- each, workrooms and the like) unless you search for them.
do
  local fresh = {}
  for _, e in ipairs(lib.entries()) do fresh[e.name] = true end
  check("an_unwalked_unknown_group_is_not_listed", not fresh["Unknown: Lone Shed"])
  local found = {}
  for _, e in ipairs(lib.entries("shed")) do found[e.name] = true end
  check("searching_finds_it", found["Unknown: Lone Shed"])
end

-- One shared room (an entrance the shipped map files under a neighbour) is
-- not enough: most of the area's rooms must be in that shipped area.
mp.import_area({ format = "atlas-area", version = 1, area = { name = "Unknown: Hut Row" },
  rooms = { [702] = { name = "Keep Yard", exits = {}, connections = {}, raw_area = "Unknown" },
    [991] = { name = "Hut", exits = {}, connections = {}, raw_area = "Unknown" },
    [992] = { name = "Hut", exits = {}, connections = {}, raw_area = "Unknown" } }, links = {} })
local hut = mp.get_area("Unknown: Hut Row")
check("a_single_shared_room_takes_no_shipped_map", hut and hut.rooms[991] and hut.rooms[702]
  and not hut.rooms[701])

-- A room reached through a moving Chaos object: no link into it from
-- outside its area is kept (it would point at last boot's spot).
check("a_moving_entry_is_known", mp.shipped_room(201) and mp.shipped_room(201).moving_entry == true)
check("no_link_into_a_moving_entry_from_another_area", mp.keeps_link(101, 201) == false)
check("links_inside_an_area_are_kept", mp.keeps_link(101, 102) == true)

if failures > 0 then print(failures .. " FAILURES"); os.exit(1) end
print("ALL PASS")
