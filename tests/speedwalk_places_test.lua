-- speedwalk places pinned to the room their walk ends in (atlas, Task 10).
package.path = "3scapes/?.lua;generic/?.lua;" .. package.path
local failures = 0
local function check(name, ok, detail)
  print("CASE " .. name .. ": " .. (ok and "PASS" or ("FAIL" .. (detail and (" - " .. tostring(detail)) or ""))))
  if not ok then failures = failures + 1 end
end

-- A graph with two places, home -> bank, three steps apart.
local places = { { id = 1, name = "home" }, { id = 2, name = "bank" } }
local fake_graph = {
  add_place = function() end, place_count = function() return 2 end, edge_count = function() return 1 end,
  find_path = function(_, from, to) return { 1, 2 } end,
  get_edge = function() return { path = "3e" } end,
  get_place_by_id = function(_, id) return places[id] end,
}
speedwalk = { graph_create = function() return fake_graph end,
  flatten = function() return { "e", "e", "e" } end }
local clock = 1000
lera = { frame_reset = function() end, time = function() return clock end }
local stored = nil
store = { load = function() end, get = function() return stored end, set = function(d) stored = d end,
  save = function() end, path = function() return "/tmp" end }
alias = { add = function() return 1 end, remove = function() return true end }
local sent, told = {}, {}
mud = { send = function(cmd) sent[#sent + 1] = cmd end }
local timers = {}
timer = { after = function(ms, fn) timers[#timers + 1] = fn; return #timers end,
  cancel = function(id) timers[id] = nil end }
local function settle()
  local pending = timers
  timers = {}
  for _, fn in pairs(pending) do fn() end
end
local callbacks = {}
local current_id = 100
local fake_roominfo = {
  room_id = function() return current_id end,
  on_room_change = function(fn) callbacks[#callbacks + 1] = fn; return #callbacks end,
  off_room_change = function() return true end,
}
local fake_mapper = { client_sent = function(cmd) told[#told + 1] = cmd end }
plugin = { get = function(name)
  if name == "roominfo" then return fake_roominfo end
  if name == "mapper" then return fake_mapper end
end }
local function arrive(id)
  current_id = id
  for _, fn in ipairs(callbacks) do fn("Room " .. id, nil) end
end

local real_print = print
print = function() end
local sw = require("speedwalk")
sw.on_load()
sw.set_current_place("home")
sw.walk_between("home", "bank")
arrive(101)
arrive(102)
arrive(103)
settle()
print = real_print
check("a_place_is_pinned_where_its_walk_ends", sw.place_room("bank") == 103,
  tostring(sw.place_room("bank")))
check("an_unwalked_place_has_no_room", sw.place_room("home") == nil)
check("speedwalk_tells_the_mapper_what_it_sends", #sent > 0
  and table.concat(told, ",") == table.concat(sent, ","), #sent .. "/" .. #told)
local pins = sw.place_rooms()
check("place_rooms_lists_the_pins", pins.bank == 103)

-- Pins are kept with the rest of speedwalk's state.
print = function() end
sw.on_unload()
package.loaded["speedwalk"] = nil
callbacks = {}
local sw2 = require("speedwalk")
sw2.on_load()
print = real_print
check("pins_survive_a_reload", sw2.place_room("bank") == 103)

if failures > 0 then print(failures .. " FAILURES"); os.exit(1) end
print("ALL PASS")
