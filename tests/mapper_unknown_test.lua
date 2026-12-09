-- mapper generic areas: rooms the game files under "Unknown" split into
-- one area per connected group, on the walk and when an old save loads.
package.path = "3scapes/?.lua;generic/?.lua;" .. package.path

local failures = 0
local function check(name, ok, detail)
  print("CASE " .. name .. ": " .. (ok and "PASS" or ("FAIL" .. (detail and (" - " .. tostring(detail)) or ""))))
  if not ok then failures = failures + 1 end
end

-- ---- stubs ------------------------------------------------------------------
local clock = 1000
lera = { time = function() return clock end }
local stored = nil
store = {
  load = function() end,
  get = function() return stored end,
  set = function(d) stored = d end,
  save = function() end,
  path = function() return "/tmp" end,
}
local ri_state = { room = nil, room_id = nil, area = nil, exits = {}, dest = {}, monsters = {} }
local ri_callbacks, ri_contents = {}, {}
local fake_roominfo = {
  room = function() return ri_state.room end,
  room_id = function() return ri_state.room_id end,
  area = function() return ri_state.area end,
  exits = function() return ri_state.exits end,
  exit_destinations = function() return ri_state.dest end,
  is_synced = function() return ri_state.room_id ~= nil end,
  monsters = function() return ri_state.monsters end,
  on_room_change = function(fn) ri_callbacks[#ri_callbacks + 1] = fn; return #ri_callbacks end,
  off_room_change = function() return true end,
  on_room_contents = function(fn) ri_contents[#ri_contents + 1] = fn; return #ri_contents end,
  off_room_contents = function() return true end,
}
plugin = { get = function(name)
  if name == "roominfo" then return fake_roominfo end
end }
ui = { box = function() end, rect = function(x, y, w, h) return { x = x, y = y, w = w, h = h } end,
  text = function() end }
local real_require = require
require = function(name)
  if name == "command" then return { register = function() return 1 end, unregister = function() return true end } end
  return real_require(name)
end

local function fresh(saved)
  package.loaded["mapper"] = nil
  stored = saved
  ri_callbacks, ri_contents = {}, {}
  local mp = require("mapper")
  mp.on_load()
  return mp
end

local function enter(id, name, area, exits, dest)
  ri_state.room_id, ri_state.room, ri_state.area = id, name, area
  ri_state.exits, ri_state.dest = exits or {}, dest or {}
  for _, fn in ipairs(ri_callbacks) do fn(name, nil) end
end

local mp = fresh(nil)

-- ---- walking ------------------------------------------------------------------
enter(1, "Workroom", "Unknown", { "east" }, { east = 2 })
check("a_lone_unknown_room_is_its_own_area", mp.get_room(1).area == "Unknown: Workroom"
  and mp.get_room(1).raw_area == "Unknown")
enter(2, "Hallway", "Unknown", { "west" }, { west = 1 })
check("walking_on_keeps_the_group", mp.get_room(2).area == "Unknown: Workroom")
check("no_area_is_called_plain_unknown", mp.get_area("Unknown") == nil)
-- A teleport lands somewhere unrelated: a new group.
enter(7, "Castle Gate", "Unknown", {}, {})
check("a_teleport_starts_a_new_group", mp.get_room(7).area == "Unknown: Castle Gate")
-- A room with an exit into a known group joins it, however you got there.
enter(3, "Closet", "Unknown", { "out" }, { out = 2 })
check("an_exit_into_a_group_joins_it", mp.get_room(3).area == "Unknown: Workroom")
-- A hidden way just typed counts as a step.
enter(2, "Hallway", "Unknown", { "west" }, { west = 1 })
mp.on_input("pull lever")
enter(4, "Secret Lab", "Unknown", {}, {})
check("a_typed_hidden_way_joins_the_group", mp.get_room(4).area == "Unknown: Workroom")
-- Named areas stay as they are, and the step across is a border.
enter(5, "Town Gate", "Town", { "west" }, { west = 2 })
check("a_named_area_stays_named", mp.get_room(5).area == "Town")
-- Coming back keeps the room's group.
enter(2, "Hallway", "Unknown", { "west" }, { west = 1 })
check("a_known_room_keeps_its_group", mp.get_room(2).area == "Unknown: Workroom")
-- A name of your own.
check("a_group_can_be_named", mp.set_area_info("Unknown: Workroom", "display", "My Keep")
  and mp.get_area("Unknown: Workroom").display == "My Keep")

-- ---- an old save ----------------------------------------------------------------
local old = {
  version = 2,
  waypoints = { home = 12 },
  areas = { Unknown = { name = "Unknown", mode = "fixed" } },
  rooms = {
    ["11"] = { id = 11, name = "Porch", area = "Unknown", connections = { n = 12 } },
    ["12"] = { id = 12, name = "Hall", area = "Unknown", connections = { s = 11, e = 13 } },
    ["13"] = { id = 13, name = "Study", area = "Unknown", connections = { w = 12 } },
    ["21"] = { id = 21, name = "Crypt", area = "Unknown", connections = { d = 22 } },
    ["22"] = { id = 22, name = "Tomb", area = "Unknown", connections = { u = 21, e = 23 } },
    ["23"] = { id = 23, name = "Vault", area = "Unknown", connections = { w = 22 } },
    ["31"] = { id = 31, name = "Market", area = "Town", connections = {} },
  },
}
mp = fresh(old)
check("an_old_saves_groups_are_split", mp.get_room(11).area == mp.get_room(13).area
  and mp.get_room(21).area ~= mp.get_room(11).area)
check("a_group_with_a_waypoint_is_named_after_it", mp.get_room(11).area == "Unknown: Hall")
check("else_after_its_best_connected_room", mp.get_room(21).area == "Unknown: Tomb")
check("the_heap_area_is_gone", mp.get_area("Unknown") == nil
  and mp.get_area("Unknown: Hall") and mp.get_area("Unknown: Tomb"))
check("other_areas_are_untouched", mp.get_room(31).area == "Town")
mp.save()
mp = fresh(stored)
check("the_split_survives_a_save", mp.get_room(12).area == "Unknown: Hall"
  and mp.get_room(12).raw_area == "Unknown")

-- ---- only walking joins a group ------------------------------------------------
-- A workroom's named exits ("chaos", "smithy") lead across the world: they
-- join nothing, either way.
mp = fresh(nil)
enter(40, "Center of Town", "Unknown", { "chaos", "e" }, { chaos = 41, e = 43 })
enter(41, "Chaos Square", "Unknown", { "n", "home" }, { n = 42, home = 40 })
check("a_named_exit_starts_a_new_group", mp.get_room(41).area == "Unknown: Chaos Square",
  mp.get_room(41).area)
enter(42, "Chaos Road", "Unknown", { "s" }, { s = 41 })
check("walking_on_from_there_stays_in_it", mp.get_room(42).area == "Unknown: Chaos Square")
enter(43, "Herring Plant", "Unknown", { "w" }, { w = 40 })
check("a_walking_exit_still_joins", mp.get_room(43).area == "Unknown: Center of Town")
-- Typing a named exit the room lists ("smithy") is not a hidden way: no join.
enter(40, "Center of Town", "Unknown", { "chaos", "e", "smithy" }, { chaos = 41, e = 43 })
mp.on_input("smithy")
enter(44, "Smithy", "Unknown", { "out" }, {})
check("typing_a_listed_named_exit_starts_a_new_group", mp.get_room(44).area == "Unknown: Smithy",
  mp.get_room(44).area)

-- An old map whose group was chained by such exits is split on load; the
-- bigger part keeps the name (and its notes).
local chained = {
  version = 2,
  areas = { ["Unknown: Hub"] = { name = "Unknown: Hub", mode = "fixed", notes = "mine" } },
  rooms = {
    ["51"] = { id = 51, name = "Hub", area = "Unknown: Hub", raw_area = "Unknown", connections = { e = 52, chaos = 61 } },
    ["52"] = { id = 52, name = "Herring", area = "Unknown: Hub", raw_area = "Unknown", connections = { w = 51, e = 53 } },
    ["53"] = { id = 53, name = "Shed", area = "Unknown: Hub", raw_area = "Unknown", connections = { w = 52 } },
    ["61"] = { id = 61, name = "Chaos Square", area = "Unknown: Hub", raw_area = "Unknown", connections = { n = 62, home = 51 } },
    ["62"] = { id = 62, name = "Chaos Road", area = "Unknown: Hub", raw_area = "Unknown", connections = { s = 61 } },
  },
}
mp = fresh(chained)
check("a_chained_group_is_split_on_load", mp.get_room(61).area ~= mp.get_room(51).area
  and mp.get_room(61).area == mp.get_room(62).area, mp.get_room(61).area)
check("the_bigger_part_keeps_the_name", mp.get_room(51).area == "Unknown: Hub"
  and mp.get_room(53).area == "Unknown: Hub" and mp.get_area("Unknown: Hub").notes == "mine")

-- Many chained groups: each is split once, the bigger part keeps its name
-- every time, and no part gets a "2" by being split twice.
do
  local many = { version = 2, areas = {}, rooms = {} }
  for g = 1, 60 do
    local base = 1000 + g * 10
    local name = "Unknown: Hub" .. g
    many.areas[name] = { name = name, mode = "fixed" }
    many.rooms[tostring(base)] = { id = base, name = "Hub" .. g, area = name, raw_area = "Unknown",
      connections = { e = base + 1, chaos = base + 5 } }
    many.rooms[tostring(base + 1)] = { id = base + 1, name = "Yard" .. g, area = name, raw_area = "Unknown",
      connections = { w = base } }
    many.rooms[tostring(base + 5)] = { id = base + 5, name = "Far" .. g, area = name, raw_area = "Unknown",
      connections = {} }
  end
  mp = fresh(many)
  local ok, twice = true, false
  for g = 1, 60 do
    local base = 1000 + g * 10
    if mp.get_room(base).area ~= "Unknown: Hub" .. g or mp.get_room(base + 1).area ~= "Unknown: Hub" .. g
        or mp.get_room(base + 5).area ~= "Unknown: Far" .. g then
      ok = false
    end
    if mp.get_room(base + 5).area:find(" 2$") then twice = true end
  end
  check("every_chained_group_is_split_once_the_same_way", ok and not twice)
end

-- ---- the shipped map knows the area ---------------------------------------------
-- Rooms the game files under "Unknown" that the mudlib map places in a real
-- area (the Pinnacle's science entrance: Foundation) go there, not into a
-- one-room group of their own.
local shipped_rooms = {
  [50] = { id = 50, name = "Science Gate", area = "Foundation", connections = {} },
  [51] = { id = 51, name = "Odd Hut", area = "Unknown", connections = {} },
}
local layer = { available = function() return true end,
  room = function(id) return shipped_rooms[id] end,
  area = function() return nil end,
  area_of_room = function(id) return shipped_rooms[id] and shipped_rooms[id].area end }
mp = fresh(nil)
mp.set_shipped(layer)
enter(50, "Science Gate", "Unknown", { "w" }, { w = 52 })
check("a_shipped_area_wins_over_unknown", mp.get_room(50).area == "Foundation"
  and mp.get_room(50).raw_area == nil, mp.get_room(50).area)
check("no_one_room_group_is_made", mp.get_area("Unknown: Science Gate") == nil)
enter(51, "Odd Hut", "Unknown", {}, {})
check("a_shipped_unknown_room_still_splits", mp.get_room(51).area == "Unknown: Odd Hut",
  mp.get_room(51).area)
enter(53, "Nowhere", "Unknown", {}, {})
check("an_unshipped_room_still_splits", mp.get_room(53).area == "Unknown: Nowhere")

-- A map saved before: its one-room groups move once the shipped map is there.
local before = {
  version = 2,
  areas = {
    ["Unknown: Science Gate"] = { name = "Unknown: Science Gate", mode = "fixed" },
    ["Unknown: Marked"] = { name = "Unknown: Marked", mode = "fixed" },
  },
  rooms = {
    ["50"] = { id = 50, name = "Science Gate", area = "Unknown: Science Gate",
      raw_area = "Unknown", connections = {} },
    ["54"] = { id = 54, name = "Marked", area = "Unknown: Marked",
      raw_area = "Unknown", connections = {} },
  },
}
mp = fresh(before)
mp.set_shipped(layer)
check("a_saved_group_moves_to_its_shipped_area", mp.get_room(50).area == "Foundation"
  and mp.get_room(50).raw_area == nil, mp.get_room(50).area)
check("the_emptied_group_is_gone", mp.get_area("Unknown: Science Gate") == nil)
check("the_shipped_area_holds_the_room", mp.get_area("Foundation")
  and mp.get_area("Foundation").rooms[50])
check("an_unshipped_group_stays", mp.get_room(54).area == "Unknown: Marked"
  and mp.get_area("Unknown: Marked") ~= nil)
mp.save()
mp = fresh(stored)
check("the_move_survives_a_save", mp.get_room(50).area == "Foundation")

-- Entered by a portal or a goto, the game names a room's exits but every
-- neighbour is idle (0): a room new to the map keeps the shipped map's
-- destinations for them, so it is not drawn linked to nothing. An exit the
-- game no longer names is not kept.
shipped_rooms[60] = { id = 60, name = "Mists", area = "Hell", connections = { yonder = 61, gone = 62 } }
mp = fresh(nil)
mp.set_shipped(layer)
enter(60, "Mists", "Hell", { "yonder", "thisway" }, { yonder = 0, thisway = 0 })
local mists = mp.get_room(60).connections
check("a_new_room_keeps_the_shipped_destinations", mists.yonder == 61 and mists.gone == nil
  and mists.thisway == nil)
-- One saved bare before this is filled on the next visit.
mp.get_room(60).connections = {}
enter(60, "Mists", "Hell", { "yonder", "thisway" }, { yonder = 0, thisway = 0 })
check("a_saved_bare_room_is_filled_on_a_visit", mp.get_room(60).connections.yonder == 61)
enter(63, "Edge", "Hell", { "out" }, { out = 0 })
check("a_room_the_shipped_map_lacks_starts_bare", next(mp.get_room(63).connections) == nil)

-- A room whose words shuffle (the Hell cube) keeps the shipped ways: a
-- visit that learns only some exits leaves no dead end, an older week's
-- word is dropped, and a shuffle is no changed layout.
shipped_rooms[70] = { id = 70, name = "Cube", area = "Hell", changing = true,
  connections = { s = 71, e = 72 } }
mp = fresh(nil)
mp.set_shipped(layer)
enter(70, "Cube", "Hell", { "thisway", "yonder" }, { thisway = 0, yonder = 0 })
local cube = mp.get_room(70).connections
check("a_shuffling_room_has_the_shipped_ways", cube.s == 71 and cube.e == 72)
enter(70, "Cube", "Hell", { "thisway", "yonder" }, { thisway = 0, yonder = 71 })
cube = mp.get_room(70).connections
check("a_seen_word_does_not_sit_beside_them", cube.yonder == nil and cube.s == 71 and cube.e == 72)
check("a_shuffle_is_no_changed_layout", (mp.mismatches() or {})[70] == nil)
-- Saved before this as a dead end: set right when read.
local saved_cube = { version = 2, areas = { Hell = { name = "Hell", mode = "fixed" } },
  rooms = { ["70"] = { id = 70, name = "Cube", area = "Hell", connections = { overthere = 71 } } } }
mp = fresh(saved_cube)
mp.set_shipped(layer)
cube = mp.get_room(70).connections
check("a_saved_dead_end_gets_its_ways", cube.s == 71 and cube.e == 72 and cube.overthere == nil)

if failures > 0 then
  print(failures .. " failure(s)")
  os.exit(1)
end
print("mapper_unknown_test: all passed")
