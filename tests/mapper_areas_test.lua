-- mapper areas, map modes and storage v2 (atlas plan, Task 5).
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
local ri_state = { room = nil, room_id = nil, area = nil, exits = {}, dest = {} }
local ri_callbacks = {}
local fake_roominfo = {
  room = function() return ri_state.room end,
  room_id = function() return ri_state.room_id end,
  area = function() return ri_state.area end,
  exits = function() return ri_state.exits end,
  exit_destinations = function() return ri_state.dest end,
  is_synced = function() return ri_state.room_id ~= nil end,
  on_room_change = function(fn) ri_callbacks[#ri_callbacks + 1] = fn; return #ri_callbacks end,
  off_room_change = function() return true end,
}
plugin = { get = function(name) if name == "roominfo" then return fake_roominfo end end }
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
  ri_callbacks = {}
  local mp = require("mapper")
  mp.on_load()
  return mp
end

local function enter(id, name, area, exits, dest)
  ri_state.room_id, ri_state.room, ri_state.area = id, name, area
  ri_state.exits, ri_state.dest = exits or {}, dest or {}
  local previous = ri_state.previous
  ri_state.previous = name
  for _, fn in ipairs(ri_callbacks) do fn(name, previous) end
end

-- ---- rooms group into their area -------------------------------------------
local mp = fresh(nil)
enter(101, "Town Square", "Haugheim", { "east" }, { east = 102 })
enter(102, "Market Lane", "Haugheim", { "west" }, { west = 101 })
enter(201, "Dark Path", "Mirkwood", {}, {})
local town = mp.get_area("Haugheim")
check("rooms_group_into_their_area",
  town and town.rooms[101] and town.rooms[102] and not town.rooms[201]
  and mp.get_area("Mirkwood").rooms[201] ~= nil)
check("areas_lists_every_area", #mp.areas() == 2)
check("an_area_starts_fixed", town.mode == "fixed")
check("an_area_keeps_its_visits", town.first_seen == 1000 and town.last_seen == 1000)
clock = 1500
enter(101, "Town Square", "Haugheim", { "east" }, { east = 102 })
check("a_return_moves_last_seen", mp.get_area("Haugheim").last_seen == 1500)

-- ---- don't map ---------------------------------------------------------------
-- An area that reports room id 0 cannot be mapped room by room.
enter(0, "Open Water", "Chaos Wash", {}, {})
local mode, reason = mp.suggest_mode("Chaos Wash")
check("dont_map_is_suggested_for_id_zero", mode == "dont_map", reason)
-- One id under two different names: rooms change between visits.
enter(301, "Shifting Hall", "Maze of Doors", {}, {})
enter(301, "Glass Hall", "Maze of Doors", {}, {})
mode = mp.suggest_mode("Maze of Doors")
check("per_boot_is_suggested_for_renamed_rooms", mode == "per_boot", mode)
check("set_mode_rejects_unknown_modes", mp.set_mode("Maze of Doors", "bogus") == false)
check("set_mode_accepts_dont_map", mp.set_mode("Maze of Doors", "dont_map") == true)
local before = mp.stats().rooms
enter(302, "Another Hall", "Maze of Doors", {}, {})
check("dont_map_records_nothing", mp.stats().rooms == before and mp.get_room(302) == nil)

-- ---- grid --------------------------------------------------------------------
for i = 1, 201 do
  enter(5000 + i, "Plains", "The Plains", { "east" }, { east = 5000 + i + 1 })
end
check("grid_is_suggested_for_single_step_areas", mp.suggest_mode("The Plains") == "grid")
check("a_small_area_stays_fixed", mp.suggest_mode("Haugheim") == "fixed")

-- ---- storage v2 --------------------------------------------------------------
mp.save()
check("saves_version_2", stored and stored.version == 2 and stored.areas ~= nil)
local mp2 = fresh(stored)
check("areas_survive_a_reload", mp2.get_area("Haugheim") ~= nil
  and mp2.get_area("Maze of Doors").mode == "dont_map")
-- The atlas keeps its hand edits on the area record.
mp2.get_area("Haugheim").hand = { ["101"] = "Hall" }
mp2.get_area("Haugheim").submaps = { Hall = { label = "Town Hall", hand = true } }
mp2.save()
local mp4 = fresh(stored)
check("hand_edits_survive_a_reload", mp4.get_area("Haugheim").hand
  and mp4.get_area("Haugheim").hand["101"] == "Hall"
  and mp4.get_area("Haugheim").submaps.Hall.label == "Town Hall")

-- A save from today's mapper: rooms carry an area, there is no version.
local v1 = {
  rooms = {
    ["11"] = { id = 11, name = "Gate", area = "Old Town", exits = { "n" }, connections = { n = 12 },
      x = 0, y = 0, layer = "default", last_seen = 50 },
    ["12"] = { id = 12, name = "Yard", area = "Old Town", exits = {}, connections = {},
      x = 0, y = -1, layer = "default", last_seen = 60 },
    ["13"] = { id = 13, name = "Somewhere", exits = {}, connections = {},
      x = 0, y = 0, layer = "default", last_seen = 70 },
  },
  current_layer = "default",
  waypoints = { home = 11 },
}
local mp3 = fresh(v1)
local old = mp3.get_area("Old Town")
check("an_old_save_upgrades",
  old and old.rooms[11] and old.rooms[12] and mp3.get_area("Ungrouped").rooms[13]
  and mp3.get_waypoint("home").id == 11 and mp3.get_room(12).name == "Yard"
  and old.last_seen == 60)


-- Layouts are cached per area: walking known rooms, or mapping another
-- area, must not throw them away.
local mp4 = fresh(nil)
enter(401, "Gate", "Burg", { "north" }, { north = 402 })
enter(402, "Keep", "Burg", { "south" }, { south = 401 })
local g_burg = mp4.generation("Burg")
enter(401, "Gate", "Burg", { "north" }, { north = 402 })
enter(402, "Keep", "Burg", { "south" }, { south = 401 })
check("walking_known_rooms_keeps_the_area_generation", mp4.generation("Burg") == g_burg)
enter(501, "Bog", "Fen", {}, {})
check("mapping_another_area_keeps_this_one", mp4.generation("Burg") == g_burg)
local g_fen = mp4.generation("Fen")
enter(502, "Pool", "Fen", { "west" }, { west = 501 })
check("a_new_room_moves_its_area_on", mp4.generation("Fen") ~= g_fen)
enter(402, "Keep", "Burg", { "south", "east" }, { south = 401, east = 403 })
check("a_changed_exit_moves_its_area_on", mp4.generation("Burg") ~= g_burg)
g_burg = mp4.generation("Burg")
mp4.set_area_info("Burg", "notes", "old castle")
check("area_edits_move_it_on", mp4.generation("Burg") ~= g_burg)

-- Room.Info with a blank area names no area: such rooms go to Ungrouped,
-- also when an older save stored the blank name.
local mp5 = fresh(nil)
enter(601, "Void", "", {}, {})
enter(602, "Rift", "   ", {}, {})
check("a_blank_area_name_is_ungrouped", mp5.get_area("") == nil and mp5.get_area("   ") == nil
  and mp5.get_area("Ungrouped") and mp5.get_area("Ungrouped").rooms[601]
  and mp5.get_area("Ungrouped").rooms[602])
local blank = { version = 2, current_layer = "default", waypoints = {}, links = {},
  rooms = { [701] = { id = 701, name = "Gap", area = "", exits = {}, connections = {}, x = 0, y = 0,
    layer = "default", last_seen = 5 } },
  areas = { [""] = { name = "", mode = "fixed", first_seen = 5, last_seen = 5 } } }
local mp6 = fresh(blank)
check("a_saved_blank_area_loads_ungrouped", mp6.get_area("") == nil
  and mp6.get_area("Ungrouped") and mp6.get_area("Ungrouped").rooms[701])

if failures > 0 then print(failures .. " FAILURES"); os.exit(1) end
print("ALL PASS")
