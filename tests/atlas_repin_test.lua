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
pins.home = nil
check("without_home_it_waits", repin.run(m, sw, flatten) == nil)

if failures > 0 then print(failures .. " FAILURES"); os.exit(1) end
print("ALL PASS")
