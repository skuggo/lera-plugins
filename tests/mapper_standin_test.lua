-- mapper stand-ins: rooms nobody had entered when the map data was built
-- have a stand-in id; the first time you walk in, the number the game
-- sends takes its place, in the shipped data and your map, and is kept.
package.path = "3scapes/?.lua;3scapes/atlas/?.lua;generic/?.lua;" .. package.path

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

-- The shipped data: the Hall (10) leads north to an unvisited hallway
-- (stand-in 1000000001), which leads on north to another (1000000002).
local S1, S2 = 1000000001, 1000000002
local function data()
  package.loaded["sfx.index"] = { format = "mudmap-index", version = 1,
    areas = { War = { file = "war", rooms = 3 } },
    rooms = { [10] = "War", [S1] = "War", [S2] = "War" } }
  package.loaded["sfx.war"] = { format = "atlas-area", version = 1, mudmap = 1,
    area = { name = "War", mode = "fixed" },
    rooms = {
      [10] = { name = "The Hall of Gates", exits = { "n" }, connections = { n = S1 }, path = "w/gate" },
      [S1] = { name = "The north hall", exits = { "s", "n" }, connections = { s = 10, n = S2 },
        path = "w/hall_n", standin = true },
      [S2] = { name = "The far hall", exits = { "s" }, connections = { s = S1 }, path = "w/hall_n2",
        standin = true },
    }, links = {} }
  package.loaded["atlas_mudmap"] = nil
  return require("atlas_mudmap").new("sfx.")
end

local function fresh(saved, layer)
  package.loaded["mapper"] = nil
  stored = saved
  ri_callbacks, ri_contents = {}, {}
  local mp = require("mapper")
  mp.on_load()
  mp.set_shipped(layer)
  return mp
end

local function enter(id, name, area, exits, dest)
  ri_state.room_id, ri_state.room, ri_state.area = id, name, area
  ri_state.exits, ri_state.dest = exits or {}, dest or {}
  for _, fn in ipairs(ri_callbacks) do fn(name, nil) end
end

local layer = data()
local mp = fresh(nil, layer)
check("a_stand_in_is_on_the_map_before_anyone_enters", mp.get_room(S1) ~= nil
  and mp.get_room(S1).name == "The north hall")

enter(10, "The Hall of Gates", "War", { "north" }, { north = 0 })
mp.on_input("north")
clock = clock + 1
-- The game numbers the hallway 63000 as you walk in.
enter(63000, "The north hall", "War", { "south", "north" }, { south = 10, north = 0 })
check("the_number_the_game_sends_takes_the_stand_ins_place",
  mp.get_room(63000) and mp.get_room(S1) == nil and layer.room(63000)
  and layer.room(63000).path == "w/hall_n")
check("the_room_keeps_the_shipped_way_on", mp.get_room(63000).connections.n == S2,
  tostring(mp.get_room(63000).connections.n))
check("the_way_to_it_leads_to_the_number", mp.get_room(10).connections.n == 63000
  and layer.room(S2).connections.s == 63000, tostring(mp.get_room(10).connections.n))

-- Saved, and swapped in again in a new session.
mp.save()
local saved = stored
local layer2 = data()
local mp2 = fresh(saved, layer2)
check("the_number_is_kept_in_the_save", layer2.room(63000) and layer2.room(S1) == nil
  and mp2.get_room(10).connections.n == 63000)

-- A room typed into with no way known from the last room is left alone.
enter(63000, "The north hall", "War", { "south", "north" }, { south = 10, north = 0 })
clock = clock + 5
enter(64000, "Somewhere else", "War", {}, {})
check("an_unrelated_new_number_binds_nothing", layer2.room(S2) and layer2.room(S2).standin == true)

-- Without the command (a move the client did not see), the room's name
-- picks the stand-in.
enter(63000, "The north hall", "War", { "south", "north" }, { south = 10, north = 0 })
clock = clock + 5
enter(63001, "The far hall", "War", { "south" }, { south = 63000 })
check("the_name_picks_it_when_no_command_was_seen", layer2.room(63001)
  and layer2.room(63001).path == "w/hall_n2" and layer2.room(S2) == nil)

if failures > 0 then print(failures .. " FAILURES"); os.exit(1) end
print("ALL PASS")
