-- atlas_repin: places pinned where their walks from home end on the map.
package.path = "3scapes/atlas/?.lua;3scapes/?.lua;" .. package.path
local failures = 0
local function check(name, ok, detail)
  print("CASE " .. name .. ": " .. (ok and "PASS" or ("FAIL" .. (detail and (" - " .. tostring(detail)) or ""))))
  if not ok then failures = failures + 1 end
end

-- home(1) -chaos-> vortex(2) -enter-> centre(3) -e-> road(4); a hidden
-- [east] link from 4 to 5.
local rooms = {
  [1] = { id = 1, connections = { chaos = 2 } },
  [2] = { id = 2, connections = { enter = 3, s = 6 } },
  [3] = { id = 3, connections = { e = 4 } },
  [4] = { id = 4, connections = {} },
  [5] = { id = 5, connections = {} },
  [6] = { id = 6, connections = { portal = 7 } },
  [7] = { id = 7, connections = {} },
}
local links = { [4] = { { to = 5, command = "east", kind = "hidden" } } }
local m = { get_room = function(id) return rooms[id] end,
  links = function(id) return links[id] or {} end }
local pins = { home = 1, cha = 6, shop = 99 }
local routes = {
  { from = "home", to = "cha", path_str = "chaos enter" },
  { from = "cha", to = "road", path_str = "e" },
  { from = "road", to = "hut", path_str = "e" },
  { from = "home", to = "shop", path_str = "chaos dance s" },
  { from = "home", to = "fan", path_str = "chaos s portal_way" },
}
local sw = { routes = function() return routes end,
  place_rooms = function() local c = {} for k, v in pairs(pins) do c[k] = v end return c end,
  pin_place = function(n, id) pins[n] = id end }
-- The test's flatten: words split on spaces, "_" for a space inside one.
local function flatten(p)
  local out = {}
  for w in p:gmatch("%S+") do out[#out + 1] = (w:gsub("_", " ")) end
  return out
end

local repin = require("atlas_repin")
local n = repin.run(m, sw, flatten)
check("a_wrong_pin_moves_to_where_the_walk_ends", pins.cha == 3, pins.cha)
check("places_further_on_follow", pins.road == 4 and pins.hut == 5, tostring(pins.road) .. " " .. tostring(pins.hut))
check("a_walk_with_an_unknown_command_keeps_its_pin", pins.shop == 99, pins.shop)
check("an_exit_taken_with_a_word_is_followed", pins.fan == 7, pins.fan)
check("it_says_how_many_changed", n == 4, n)
check("a_second_run_changes_nothing", repin.run(m, sw, flatten) == 0)
-- A pause waits out a ride: the room's 'wait' way is taken.
rooms[8] = { id = 8, connections = { board = 9 } }
rooms[9] = { id = 9, connections = {} }
rooms[10] = { id = 10, connections = {} }
links[9] = { { to = 10, command = "wait", kind = "transport" } }
rooms[1].connections.docks = 8
routes[#routes + 1] = { from = "home", to = "isle", path_str = "docks board .pause" }
repin.run(m, sw, flatten)
check("a_pause_rides_to_where_the_ride_ends", pins.isle == 10, pins.isle)
-- 'guild' from home lands in the guild's hall (the house guild portal):
-- a place named after a guild is that guild's hall; any other walk through
-- 'guild' is the walking character's own guild.
rooms[20] = { id = 20, connections = { d = 21 } }
rooms[21] = { id = 21, connections = {} }
rooms[30] = { id = 30, connections = {} }
local halls = { knight = 20, witch = 30, changeling = 31 }
routes[#routes + 1] = { from = "home", to = "knights", path_str = "nofollow_guild" }
routes[#routes + 1] = { from = "home", to = "witches", path_str = "nofollow_guild" }
routes[#routes + 1] = { from = "knights", to = "cellar", path_str = "d" }
routes[#routes + 1] = { from = "home", to = "aregen", path_str = "nofollow_guild d" }
repin.run(m, sw, flatten, halls)
check("a_guild_place_is_its_hall", pins.knights == 20 and pins.witches == 30,
  tostring(pins.knights) .. " " .. tostring(pins.witches))
check("places_past_a_hall_follow", pins.cellar == 21, pins.cellar)
check("another_walk_through_guild_waits_for_the_characters_guild", pins.aregen == nil, pins.aregen)
repin.run(m, sw, flatten, halls, "Knight")
check("with_the_characters_guild_it_is_followed", pins.aregen == 21, pins.aregen)
check("guild_names", repin.guild_of("morphs", halls) == "changeling"
  and repin.guild_of("warders", halls) == nil and repin.guild_of("mages", halls) == nil
  and repin.guild_of("knights", halls) == "knight" and repin.guild_of("witches", halls) == "witch",
  repin.guild_of("morphs", halls))

-- A walk that ends in a room that moves you on by itself (Hell's freefall)
-- ends where it drops you: the next walk starts there.
rooms[40] = { id = 40, connections = {} }
rooms[41] = { id = 41, connections = { nw = 42 } }
rooms[42] = { id = 42, connections = {} }
links[40] = { { to = 41, command = "wait", kind = "transport" } }
rooms[1].connections.fall = 40
routes[#routes + 1] = { from = "home", to = "pit", path_str = "fall" }
routes[#routes + 1] = { from = "pit", to = "lair", path_str = "nw" }
repin.run(m, sw, flatten)
check("a_walk_ending_in_a_drop_ends_below", pins.pit == 41 and pins.lair == 42,
  tostring(pins.pit) .. " " .. tostring(pins.lair))

-- A timed move only some players get (Pinnacle's prison) is not taken.
rooms[50] = { id = 50, connections = {} }
links[50] = { { to = 51, command = "wait", kind = "gated" } }
rooms[1].connections.gate = 50
routes[#routes + 1] = { from = "home", to = "gatehouse", path_str = "gate" }
repin.run(m, sw, flatten)
check("a_gated_drop_is_not_taken", pins.gatehouse == 50, pins.gatehouse)

-- A shaft whose climb exit loops back until a handler lets you out: a run
-- of climbs stays put and the last one goes out; one climb too few stays.
rooms[60] = { id = 60, connections = { climb = 60 } }
rooms[61] = { id = 61, connections = {} }
links[60] = { { to = 61, command = "climb", kind = "action" } }
rooms[1].connections.shaft = 60
routes[#routes + 1] = { from = "home", to = "top", path_str = "shaft climb climb climb" }
repin.run(m, sw, flatten)
check("a_run_of_climbs_goes_out_on_the_last", pins.top == 61, pins.top)
check("one_climb_in_a_loop_is_the_way_out", repin.replay(m, 60, { "climb" }) == 61)
check("a_climb_then_a_step_leaves_first", repin.replay(m, 60, { "climb", "climb", "x" }) == nil)

-- An action that leaves you where you are (drink water): the walk goes on.
rooms[70] = { id = 70, connections = { n = 71 } }
rooms[71] = { id = 71, connections = {} }
links[70] = { { to = 70, command = "drink water", kind = "stay" } }
check("a_stay_action_keeps_the_walk_going",
  repin.replay(m, 70, { "drink water", "drink water", "n" }) == 71)

check("home_goes_home_from_anywhere", repin.replay(m, 71, { "home" }, nil, 1) == 1
  and repin.replay(m, 71, { "home" }) == nil)

links[71] = { { to = 71, command = "sit", kind = "stay" } }
check("a_stay_verb_takes_any_words", repin.replay(m, 71, { "sit chair", "sit" }) == 71
  and repin.replay(m, 71, { "jump chair" }) == nil)
links[71] = nil

check("a_blank_step_is_no_move", repin.replay(m, 70, { " ", "n" }) == 71)

pins.home = nil
check("without_home_it_waits", repin.run(m, sw, flatten) == nil)

if failures > 0 then print(failures .. " FAILURES"); os.exit(1) end
print("ALL PASS")
