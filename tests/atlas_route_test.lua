-- atlas routes and walking (Task 10).
package.path = "3scapes/atlas/?.lua;3scapes/?.lua;generic/?.lua;" .. package.path

local failures = 0
local function check(name, ok, detail)
  print("CASE " .. name .. ": " .. (ok and "PASS" or ("FAIL" .. (detail and (" - " .. tostring(detail)) or ""))))
  if not ok then failures = failures + 1 end
end

local clock = 1000
lera = { time = function() return clock end }
local sent = {}
mud = { send = function(cmd) sent[#sent + 1] = cmd end }
local timers = {}
timer = {
  after = function(ms, fn) timers[#timers + 1] = fn; return #timers end,
  cancel = function(id) timers[id] = nil end,
}
local function fire_timers()
  local pending = timers
  timers = {}
  for _, fn in pairs(pending) do fn() end
end

local rooms, links, failed = {}, {}, {}
local fake = {
  get_room = function(id) return rooms[id] end,
  get_rooms = function() return rooms end,
  links = function(id) return links[id] or {} end,
  link_failed = function(from, to) failed[#failed + 1] = from .. ">" .. to end,
}
plugin = { get = function(name) if name == "mapper" then return fake end end }
local printed = {}
local real_print = print
local function quiet(fn)
  print = function(s) printed[#printed + 1] = tostring(s) end
  local r = { fn() }
  print = real_print
  return table.unpack and table.unpack(r) or unpack(r)
end

local function room(id, name, area, x, y, conn)
  rooms[id] = { id = id, name = name, area = area, x = x, y = y, connections = conn or {} }
end
-- A street: 1 -e-> 2 -e-> 3, 3 enter -> 4 (inn), 4 n -> 5 (bar).
room(1, "West End", "Town", 0, 0, { e = 2 })
room(2, "Middle", "Town", 1, 0, { e = 3, w = 1 })
room(3, "East End", "Town", 2, 0, { w = 2, enter = 4 })
room(4, "Inn", "Town", 0, 0, { out = 3, n = 5 })
room(5, "Bar", "Town", 0, -1, { s = 4 })
-- A cellar reached only by a special link from the bar.
room(6, "Cellar", "Town", 0, 0, {})
links[5] = { { to = 6, command = "climb down hatch", kind = "special", usable = true } }
-- An island nobody reached.
room(9, "Island", "Town", 9, 9, {})

local route = require("atlas_route")

local r = route.find(1, 5)
check("shortest_route_crosses_submaps", r and #r.steps == 4 and r.steps[3] == "enter"
  and r.rooms[#r.rooms] == 5, r and table.concat(r.steps, ","))
check("consecutive_moves_compress", r and route.steps_string(r) == "2e|enter|n",
  r and route.steps_string(r))

r = route.find(1, 6)
check("special_commands_are_sent_as_typed", r and r.steps[#r.steps] == "climb down hatch"
  and route.steps_string(r) == "2e|enter|n|climb down hatch")

links[5][1].usable = false
local none, why, nearest = route.find(1, 6)
check("stale_links_are_skipped_in_per_boot_areas", none == nil and nearest == 5, why)
links[5][1].usable = true

local _, reason, near = route.find(1, 9)
check("no_route_names_the_nearest_known_room", near == 3 and reason:find("East End", 1, true) ~= nil,
  reason)

-- Walking: one step per arrival.
sent = {}
quiet(function() route.walk(1, 5) end)
check("a_walk_sends_its_first_step", #sent == 1 and sent[1] == "e")
quiet(function() route.on_room(2) end)
check("arriving_sends_the_next_step", #sent == 2 and sent[2] == "e")
quiet(function() route.on_room(3) end)
quiet(function() route.on_room(4) end)
quiet(function() route.on_room(5) end)
check("a_walk_finishes_where_it_was_going", #sent == 4 and not route.is_walking())

sent = {}
printed = {}
quiet(function() route.walk(1, 5) end)
quiet(function() route.on_room(9) end)
check("an_unexpected_room_stops_the_walk", not route.is_walking() and #sent == 1
  and table.concat(printed, " "):find("Island", 1, true) ~= nil)

-- A special link that leads nowhere counts as failed.
sent = {}
quiet(function() route.walk(5, 6) end)
quiet(fire_timers)
check("a_step_that_goes_nowhere_stops_and_marks_the_link", not route.is_walking()
  and failed[1] == "5>6")

-- A fight stops a walk, and no walk starts while one goes on.
sent = {}
quiet(function() route.walk(1, 5) end)
quiet(function() route.on_combat({ attacker = "an orc", rounds = 1 }) end)
check("a_fight_stops_the_walk", not route.is_walking())
quiet(function() route.on_room(2) end)
check("a_stopped_walk_sends_no_more", #sent == 1)
sent = {}
local started = quiet(function() return route.walk(1, 5) end)
check("no_walk_starts_during_a_fight", started == false and #sent == 0)
route.on_combat({ attacker = "" })
started = quiet(function() return route.walk(1, 5) end)
check("a_walk_starts_once_the_fight_is_over", started == true and #sent == 1)
route.stop()

-- A transport (board a train, wait, get off) is never a step of a route.
do
  local saved = links[5]
  links[5] = { { to = 6, command = "ride the train", kind = "transport", usable = true } }
  local none = route.find(1, 6)
  check("a_route_never_rides_a_transport", none == nil)
  links[5] = saved
end

-- A gated way (the newbie mirrors, level 1-4 only) is never a step either.
do
  local saved = links[5]
  links[5] = { { to = 6, command = "enter mirror 5", kind = "gated", usable = true } }
  check("a_route_never_takes_a_gated_way", route.find(1, 6) == nil)
  -- A high-mortal gate ('portal desert'): taken only in high-mortal mode.
  links[5] = { { to = 6, command = "portal desert", kind = "gated", hm = true, usable = true } }
  check("a_high_mortal_way_is_not_taken_by_default", route.find(1, 6) == nil)
  route.set_high_mortal(function() return true end)
  check("high_mortal_mode_takes_a_high_mortal_way", route.find(1, 6) ~= nil)
  links[5] = { { to = 6, command = "enter mirror 5", kind = "gated", usable = true } }
  check("high_mortal_mode_still_skips_other_gates", route.find(1, 6) == nil)
  route.set_high_mortal(function() return false end)
  links[5] = saved
end

-- A conditional link with a known opener: the walk sends the opener, waits
-- a moment in the same room, then takes the link.
do
  local saved = links[5]
  links[5] = { { to = 6, command = "down", kind = "conditional", open = "move pillar", usable = true } }
  local r = route.find(5, 6)
  check("a_route_opens_a_conditional_link_first", r and #r.steps == 2 and r.steps[1] == "move pillar"
    and r.steps[2] == "down" and r.rooms[1] == 5 and r.rooms[2] == 6, r and table.concat(r.steps, ","))
  sent, timers = {}, {}
  quiet(function() route.walk(5, 6) end)
  check("the_opener_is_sent_first", sent[1] == "move pillar" and #sent == 1)
  quiet(fire_timers)
  check("then_the_way_it_opened", sent[2] == "down" and route.is_walking())
  quiet(function() route.on_room(6) end)
  check("and_the_walk_arrives", not route.is_walking())
  links[5] = saved
end

-- A conditional link nobody knows how to open: the walk pauses before it,
-- and walking to the same room again goes on from there.
do
  local saved = links[5]
  links[5] = { { to = 6, command = "down", kind = "conditional", usable = true } }
  sent, timers, printed = {}, {}, {}
  quiet(function() route.walk(5, 6) end)
  check("a_walk_pauses_before_a_way_that_is_only_sometimes_there", #sent == 0 and route.is_walking()
    and table.concat(printed, " "):find("paused", 1, true) ~= nil, table.concat(printed, " "))
  quiet(function() route.walk(5, 6) end)
  check("walking_there_again_goes_on", sent[1] == "down")
  quiet(function() route.on_room(6) end)
  check("and_arrives", not route.is_walking())
  links[5] = saved
end

-- A way refused at random (Hell's 'disbelieve') is sent again until it
-- works, not given up on after one try.
do
  rooms[80] = { id = 80, connections = {} }
  rooms[81] = { id = 81, connections = {} }
  links[80] = { { to = 81, command = "disbelieve", kind = "hidden", usable = true, retry = true } }
  sent, timers, failed = {}, {}, {}
  quiet(function() route.walk(80, 81) end)
  quiet(fire_timers)
  quiet(fire_timers)
  local tries = #sent
  quiet(function() route.on_room(81) end)
  check("a_random_way_is_sent_again", tries == 3 and sent[3] == "disbelieve" and #failed == 0,
    tries)
  check("it_arrives_after_all", not route.is_walking())
  links[80] = nil
end

if failures > 0 then print(failures .. " FAILURES"); os.exit(1) end
print("ALL PASS")
