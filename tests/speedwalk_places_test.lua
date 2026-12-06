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
mud = { send = function() end }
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
plugin = { get = function(name) if name == "roominfo" then return fake_roominfo end end }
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

-- Walking on yourself before the walk settles: the place stays where the
-- walk ended (the Nexus is one step past the entrance to Fantasy).
print = function() end
sw2.set_current_place("home")
sw2.walk_between("home", "bank")
arrive(201)
arrive(202)
arrive(203)
sw2.on_input("w")
arrive(204)
settle()
print = real_print
check("a_command_you_type_after_the_walk_pins_where_it_ended", sw2.place_room("bank") == 203,
  tostring(sw2.place_room("bank")))

-- /speedwalk pin and unpin: set a pin by hand to where you stand, or drop it.
print = function() end
current_id = 300
sw2.pin_here("magic")
local after_pin = sw2.place_room("magic")
sw2.unpin("magic")
local after_unpin = sw2.place_room("magic")
sw2.unpin("all")
print = real_print
check("pin_sets_the_place_to_where_you_stand", after_pin == 300, tostring(after_pin))
check("unpin_drops_it", after_unpin == nil)
check("unpin_all_drops_every_pin", next(sw2.place_rooms()) == nil)
check("pins_are_saved_at_once", stored and stored.place_rooms and next(stored.place_rooms) == nil)

-- Left a place some other way (a goto, a portal): ".bank" does not walk
-- from it; the away handler (the atlas) gets the request, else it is
-- refused. A room pinned to a place starts the walk from that place.
local sent = 0
mud.send = function() sent = sent + 1 end
print = function() end
current_id = 400
sw2.pin_here("home")
sw2.set_current_place("home")
current_id = 999
local walked = sw2.walk_path("bank")
print = real_print
check("a_walk_from_a_place_you_left_is_refused", walked == false and sent == 0, sent)
local asked = nil
sw2.set_away_handler(function(dest) asked = dest; return true end)
print = function() end
sw2.walk_path("bank")
print = real_print
check("the_away_handler_gets_it", asked == "bank" and sent == 0, tostring(asked))
sw2.set_away_handler(nil)
print = function() end
current_id = 500
sw2.pin_here("bank")
sw2.set_current_place("home")
sw2.walk_path("bank")
print = real_print
check("a_pinned_room_is_the_start", sw2.get_current_place() == "bank" and sent > 0,
  sw2.get_current_place())

-- Arriving in a place's room by any way (a goto, walking by hand) makes
-- it the current place.
print = function() end
arrive(500)   -- the walk to .bank above ends here
settle()
sw2.set_current_place("home")
arrive(777)
arrive(500)
print = real_print
check("entering_a_pinned_room_sets_the_place", sw2.get_current_place() == "bank",
  sw2.get_current_place())
print = function() end
arrive(777)
print = real_print
check("an_unpinned_room_leaves_it", sw2.get_current_place() == "bank")

-- Speedwalk says you are at an unpinned place already (a walk there that
-- never arrived): asked for it again, the atlas finds it.
local asked2 = nil
sw2.set_away_handler(function(dest) asked2 = dest; return true end)
print = function() end
sw2.set_current_place("deep")
sw2.walk_path("deep")
print = real_print
sw2.set_away_handler(nil)
check("an_unpinned_place_you_are_said_to_be_at_goes_to_the_atlas", asked2 == "deep",
  tostring(asked2))

-- Stood in a place's own room, speedwalk walks; elsewhere the atlas is
-- asked first, and when it knows no room for the place speedwalk walks
-- from the place it last knew.
local asked3 = 0
sw2.set_away_handler(function() asked3 = asked3 + 1; return nil end)
sent = 0
print = function() end
arrive(500)
sw2.set_current_place("bank")
sw2.walk_path("home")
local at_place = asked3
arrive(888)
sw2.set_current_place("deep")
sent = 0
sw2.walk_path("bank")
print = real_print
sw2.set_away_handler(nil)
check("at_a_confirmed_place_the_atlas_is_not_asked", at_place == 0)
check("the_atlas_not_knowing_lets_speedwalk_walk", asked3 == 1 and sent > 0, asked3 .. " " .. sent)

-- A route whose last leg has no walk (.hell to .hell6) stops a place
-- short, so the place not reached is not pinned where the walk ends.
do
  local fp, ge, fl = fake_graph.find_path, fake_graph.get_edge, speedwalk.flatten
  places[3] = { id = 3, name = "deep2" }
  fake_graph.find_path = function() return { 1, 2, 3 } end
  fake_graph.get_edge = function(_, a, b) return { path = b == 3 and "" or "3e" } end
  speedwalk.flatten = function(p) if p == "" then return {} end return { "e", "e", "e" } end
  print = function() end
  sw2.walk_between("home", "deep2")
  print = real_print
  check("an_empty_last_leg_stops_a_place_short", sw2.get_current_place() == "bank",
    sw2.get_current_place())
  fake_graph.find_path, fake_graph.get_edge, speedwalk.flatten = fp, ge, fl
  places[3] = nil
end

if failures > 0 then print(failures .. " FAILURES"); os.exit(1) end
print("ALL PASS")
