-- mapper learned links: hidden and special commands (atlas plan, Task 6).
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
local reboot_left = 7200
local fake_mudstatus = { reboot_left = function() return reboot_left end }
plugin = { get = function(name)
  if name == "roominfo" then return fake_roominfo end
  if name == "mudstatus" then return fake_mudstatus end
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


local mp = fresh(nil)
local function at(t) clock = t end

-- A clearing whose tree is no listed exit.
at(1000)
enter(10, "Clearing", "Wood", { "south" }, { south = 11 })
mp.on_input("climb tree")
at(1001)
enter(12, "Treetop", "Wood", { "down" }, { down = 10 })
local l = mp.links(10)
check("climb_tree_is_learned_as_special", #l == 1 and l[1].to == 12
  and l[1].command == "climb tree" and l[1].kind == "special" and l[1].learned_at == 1001
  and l[1].fails == 0)

-- North is not among the hall's listed exits.
at(1100)
enter(20, "Hall", "Wood", { "east" }, { east = 21 })
mp.on_input("north")
at(1101)
enter(22, "Secret Room", "Wood", { "south" }, { south = 20 })
l = mp.links(20)
check("an_unlisted_north_is_learned_as_hidden", #l == 1 and l[1].kind == "hidden"
  and l[1].command == "north")

-- A listed exit is a normal exit, not a learned link.
at(1200)
enter(21, "East Hall", "Wood", { "west" }, { west = 20 })
mp.on_input("west")
at(1201)
enter(20, "Hall", "Wood", { "east" }, { east = 21 })
check("a_listed_exit_is_not_learned", #mp.links(21) == 0)

at(1300)
enter(30, "Shrine", "Wood", {}, {})
at(1301)
enter(31, "Elsewhere", "Wood", {}, {})
check("a_move_without_a_command_teaches_nothing", #mp.links(30) == 0)

at(1400)
enter(40, "Stair", "Wood", {}, {})
mp.on_input("look")
mp.on_input("pull lever")
at(1401)
enter(41, "Vault", "Wood", {}, {})
check("a_second_command_in_between_teaches_nothing", #mp.links(40) == 0)

at(1500)
enter(50, "Well", "Wood", {}, {})
mp.on_input("jump in")
at(1503)
enter(51, "Bottom", "Wood", {}, {})
check("a_move_after_two_seconds_teaches_nothing", #mp.links(50) == 0)

-- An old command does not spoil a later one.
at(1600)
enter(60, "Gate", "Wood", {}, {})
mp.on_input("look")
at(1610)
mp.on_input("knock")
at(1611)
enter(61, "Courtyard", "Wood", {}, {})
check("a_stale_command_does_not_block_the_next", #mp.links(60) == 1)

-- Client commands (speedwalk, slash commands) move you without being the
-- way: they teach nothing.
at(1650)
enter(62, "Square", "Wood", {}, {})
mp.on_input(".bank")
at(1651)
enter(63, "Road", "Wood", {}, {})
mp.on_input("/atlas")
at(1653)
mp.on_input("n;n")
at(1654)
enter(64, "Lane", "Wood", {}, {})
check("client_commands_teach_nothing", #mp.links(62) == 0 and #mp.links(63) == 0)

-- One command that moves you twice (an alias, a follow) is not a link.
at(1660)
enter(65, "Stair Top", "Wood", {}, {})
mp.on_input("go home")
at(1660.5)
enter(66, "Stair Mid", "Wood", {}, {})
at(1661)
enter(67, "Stair Foot", "Wood", {}, {})
check("a_command_that_moves_twice_teaches_nothing", #mp.links(65) == 0, #mp.links(65))
-- A link learned earlier stays when a quick second move follows.
at(1670)
enter(10, "Clearing", "Wood", { "south" }, { south = 11 })
mp.on_input("climb tree")
at(1671)
enter(12, "Treetop", "Wood", { "down" }, { down = 10 })
at(1671.5)
enter(13, "Branch", "Wood", {}, {})
check("a_known_link_survives_a_quick_second_move", #mp.links(10) == 1)

-- Boots: a fresh countdown after a reboot starts the next boot.
local b1 = mp.current_boot()
check("per_boot_links_carry_the_boot", mp.links(10)[1].boot == b1)
at(1700)
reboot_left = 10000  -- a fresh countdown: the predicted reboot moves ~3500 s later
enter(70, "Glade", "Wood", {}, {})
mp.on_input("dig")
at(1701)
enter(71, "Burrow", "Wood", {}, {})
check("a_new_boot_is_seen", mp.current_boot() == b1 + 1 and mp.links(70)[1].boot == b1 + 1)
-- In a per_boot area, last boot's links stay but are not used.
mp.set_mode("Wood", "per_boot")
check("last_boots_links_are_not_used_in_per_boot",
  mp.links(10)[1].usable == false and mp.links(70)[1].usable == true)
mp.set_mode("Wood", "fixed")
check("fixed_areas_use_any_boot", mp.links(10)[1].usable == true)

mp.link_failed(20, 22)
check("one_failure_keeps_a_link", mp.links(20)[1].usable == true)
mp.link_failed(20, 22)
check("two_failures_drop_a_link_from_use", mp.links(20)[1].usable == false
  and mp.links(20)[1].fails == 2)

check("edit_link_changes_the_command", mp.edit_link(10, 12, "climb oak") == true
  and mp.links(10)[1].command == "climb oak")
check("delete_link_removes_it", mp.delete_link(10, 12) == true and #mp.links(10) == 0)

-- A typed command followed by a move the room's own exit explains (a map
-- walk, a speedwalk step) teaches nothing.
at(3000)
enter(30, "Lane", "Wood", { "east" }, { east = 31 })
mp.on_input("look")
at(3000.5)
enter(31, "Yard", "Wood", { "west" }, { west = 30 })
check("a_move_a_listed_exit_explains_teaches_nothing", #mp.links(30) == 0)
-- A command the client sends itself spoils the typed one before it.
at(3010)
enter(32, "Shed", "Wood", {}, {})
mp.on_input("look")
mp.client_sent("climb hatch")
at(3010.5)
enter(33, "Loft", "Wood", {}, {})
check("a_client_sent_command_spoils_a_typed_one", #mp.links(32) == 0)

-- Every automated send (triggers, autostepper, walkers) passes on_send:
-- it goes out unchanged and spoils a typed command before it.
at(3020)
enter(34, "Well", "Wood", {}, {})
mp.on_input("look")
check("on_send_lets_the_command_through", mp.on_send("climb rope") == "climb rope")
at(3020.5)
enter(35, "Shaft", "Wood", {}, {})
check("an_automated_send_spoils_a_typed_command", #mp.links(34) == 0)

-- A virtual grid sends exits with destination 0. Walking one records where
-- it led (and the way back, when that exit is listed with no destination):
-- the map can route back the way you came.
at(4000)
enter(80, "Forest 4,5", "Forest", { "east" }, { east = 0 })
mp.on_input("e")
at(4000.5)
enter(81, "Forest 5,5", "Forest", { "west", "north" }, { west = 0, north = 0 })
check("walking_an_unresolved_exit_records_where_it_leads", mp.get_room(80).connections.e == 81,
  tostring(mp.get_room(80).connections.e))
check("and_the_way_back", mp.get_room(81).connections.w == 80)
check("a_listed_exit_is_not_a_learned_link", #mp.links(80) == 0)
-- Seeing the rooms again with 0 destinations keeps what was walked.
enter(81, "Forest 5,5", "Forest", { "west", "north" }, { west = 0, north = 0 })
check("a_walked_exit_survives_a_zero_destination", mp.get_room(81).connections.w == 80)
-- A destination the game names is never overwritten by a walk.
enter(82, "Gate", "Forest", { "east" }, { east = 84 })
mp.on_input("e")
at(4001)
enter(83, "Elsewhere", "Forest", {}, {})
check("a_named_destination_wins", mp.get_room(82).connections.e == 84)

mp.save()
local mp2 = fresh(stored)
check("links_survive_a_reload", #mp2.links(20) == 1 and mp2.links(20)[1].fails == 2)

if failures > 0 then print(failures .. " FAILURES"); os.exit(1) end
print("ALL PASS")
