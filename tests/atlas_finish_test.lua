-- atlas finishing pass: places among waypoints, saving, layout cache,
-- popup zoom, /atlas place and /atlas go.
package.path = "3scapes/atlas/?.lua;3scapes/?.lua;generic/?.lua;" .. package.path

local failures = 0
local function check(name, ok, detail)
  print("CASE " .. name .. ": " .. (ok and "PASS" or ("FAIL" .. (detail and (" - " .. tostring(detail)) or ""))))
  if not ok then failures = failures + 1 end
end

-- ---- stubs ------------------------------------------------------------------
local clock = 1000
lera = { time = function() return clock end }
local stored = nil
saves = 0
store = {
  load = function() end,
  get = function() return stored end,
  set = function(d) stored = d end,
  save = function() saves = saves + 1 end,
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
local pins = {}
local fake_speedwalk = {
  place_rooms = function() local c = {} for k, v in pairs(pins) do c[k] = v end return c end,
  pin_place = function(name, id) pins[name] = id; return true end,
}
local reboot_left = 7200
local fake_mudstatus = { reboot_left = function() return reboot_left end }
local gmcp_handlers = {}
gmcp = {
  on = function(pkg, fn) gmcp_handlers[#gmcp_handlers + 1] = { pkg = pkg, fn = fn }; return #gmcp_handlers end,
  remove = function(id) gmcp_handlers[id] = nil end,
}
local function deliver(pkg, data)
  for _, h in pairs(gmcp_handlers) do if h.pkg == pkg then h.fn(pkg, data) end end
end
plugin = { get = function(name)
  if name == "roominfo" then return fake_roominfo end
  if name == "mudstatus" then return fake_mudstatus end
  if name == "mapper" then return package.loaded["mapper"] end
  if name == "speedwalk" then return fake_speedwalk end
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




local stubs = dofile("tests/atlas_stubs.lua")
ui = stubs.ui()
ui.dirty = function() end
bind = { add = function() return 1 end, remove = function() end }
local sent = {}
mud = { send = function(c) sent[#sent + 1] = c end }
timer = { after = function() return 1 end, cancel = function() end }
local popups = {}
package.loaded["wm"] = { popup = {
  open = function(r, o) popups[#popups + 1] = o.title end,
  close = function() end, is_open = function() return false end } }

local mp = fresh(nil)
clock = 1000
saves = 0
enter(1, "Square", "Haugheim", { "east" }, { east = 2 })
enter(2, "Market", "Haugheim", { "west" }, { west = 1 })
check("moves_do_not_save_every_time", saves == 0, saves)
clock = 1020
enter(1, "Square", "Haugheim", { "east", "north" }, { east = 2, north = 3 })
check("a_move_after_a_few_seconds_saves", saves == 1, saves)

pins.bank = 2
local found = nil
for _, wp in ipairs(mp.list_waypoints()) do if wp.name == ".bank" then found = wp end end
check("a_pinned_place_shows_among_waypoints", found and found.room_id == 2 and found.place == true)

local layout = require("atlas_layout")
local l1 = layout.build("Haugheim")
check("an_unchanged_area_reuses_its_layout", layout.build("Haugheim") == l1)
enter(3, "Lane", "Haugheim", { "west" }, { west = 1 })
local l2 = layout.build("Haugheim")
check("a_new_room_rebuilds_the_layout", l2 ~= l1 and l2.rooms[3] ~= nil)
layout.make_submap("Haugheim", { 3 }, "Lanes")
check("a_hand_edit_rebuilds_the_layout", layout.build("Haugheim").rooms[3].submap == "Lanes")

local atlas = require("init")
atlas.on_load()
local zoom = atlas.camera().zoom
atlas.scroll(-1)
check("the_wheel_zooms_in_a_popup", atlas.camera().zoom > zoom)

local library = require("atlas_library")
popups = {}
library.pick("Haugheim")
check("picking_from_the_library_opens_the_map", popups[1] == "Atlas")

-- /atlas place <name> pins a speedwalk place where a waypoint is.
mp.set_waypoint("inn", 3)
local real_print = print
print = function() end
atlas.command("place tavern inn")
print = real_print
check("a_waypoint_can_be_made_a_place", pins.tavern == 3)

-- /atlas go walks by map to a waypoint or a place.
enter(2, "Market", "Haugheim", { "west" }, { west = 1 })
sent = {}
print = function() end
atlas.command("go .bank")
print = real_print
check("go_to_the_room_you_stand_in_sends_nothing", #sent == 0)
print = function() end
atlas.command("go inn")
print = real_print
check("go_walks_to_a_waypoint", sent[1] == "w", tostring(sent[1]))
print = function() end
deliver("Char.Combat", { attacker = "a goblin", attacker_hp = 90, rounds = 1 })
print = real_print
check("char_combat_stops_a_map_walk", not require("atlas_route").is_walking())
deliver("Char.Combat", { attacker = "" })
-- Leave no walk running: the mapper learns nothing while one is.
print = function() end
require("atlas_route").stop()
print = real_print

-- Commands for what mapper and the layout already keep.
local function run(args)
  local said
  print = function() end
  said = atlas.command(args)
  print = real_print
  return said or ""
end
enter(1, "Square", "Haugheim", { "east", "north" }, { east = 2, north = 3 })
local said = run("mode")
check("mode_shows_the_mode_and_the_guess", said:find("fixed", 1, true) ~= nil, said)
run("mode per_boot")
check("mode_sets_the_current_area", mp.get_area("Haugheim").mode == "per_boot")
check("a_bad_mode_is_refused", run("mode sideways"):find("fixed", 1, true) ~= nil
  and mp.get_area("Haugheim").mode == "per_boot")
run("note spiders in the cellar")
run("name Haugheim Town")
check("note_and_name_set_the_area", mp.get_area("Haugheim").notes == "spiders in the cellar"
  and mp.get_area("Haugheim").display == "Haugheim Town")
run("submap Plaza")
check("submap_puts_the_room_you_stand_in_there", layout.build("Haugheim").rooms[1].submap == "Plaza")
run("submap main")
check("submap_main_puts_it_back", layout.build("Haugheim").rooms[1].submap == nil)
run("merge Lanes Plaza")
-- A learned link to list, change and drop.
mp.on_input("climb fountain")
clock = clock + 1
enter(4, "Fountain Top", "Haugheim", {}, {})
clock = clock + 5
enter(1, "Square", "Haugheim", { "east", "north" }, { east = 2, north = 3 })
said = run("links")
check("links_lists_the_rooms_learned_links", said:find("climb fountain", 1, true) ~= nil, said)
run("relink 4 climb the fountain")
check("relink_changes_the_command", mp.links(1)[1].command == "climb the fountain")
run("unlink 4")
check("unlink_drops_it", #mp.links(1) == 0)

if failures > 0 then print(failures .. " FAILURES"); os.exit(1) end
print("ALL PASS")
