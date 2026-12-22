-- Ageing: what you walk in a room the shipped map says changes goes stale
-- by its kind ("visit": every time you come in, "boot": at the next reboot,
-- "reset": after an hour, "time": after ten minutes), checked only as you
-- come into the area (the game leaves an area be while you are in it). A
-- room that no longer matches what you walked starts its area's changing
-- rooms afresh. Rooms that do not change keep what you walked.
package.path = "3scapes/?.lua;3scapes/atlas/?.lua;generic/?.lua;tests/?.lua;" .. package.path

local failures = 0
local out = print
local function check(name, ok, detail)
  out("CASE " .. name .. ": " .. (ok and "PASS" or ("FAIL" .. (detail and (" - " .. tostring(detail)) or ""))))
  if not ok then failures = failures + 1 end
end

local now = 1000
lera = { time = function() return now end }
local stored = nil
store = { load = function() end, get = function() return stored end, set = function(d) stored = d end,
  save = function() end, path = function() return "/tmp" end }
local ri = { room = nil, room_id = nil, area = nil, exits = {}, dest = {} }
local callbacks = {}
local fake_roominfo = {
  room = function() return ri.room end,
  room_id = function() return ri.room_id end,
  area = function() return ri.area end,
  exits = function() return ri.exits end,
  exit_destinations = function() return ri.dest end,
  is_synced = function() return ri.room_id ~= nil end,
  monsters = function() return {} end,
  on_room_change = function(fn) callbacks[#callbacks + 1] = fn; return #callbacks end,
  off_room_change = function() return true end,
  on_room_contents = function() return 1 end,
  off_room_contents = function() return true end,
}
-- The reboot countdown: a jump far past the predicted moment is a new boot.
local reboot_left = 50000
local fake_status = { reboot_left = function() return reboot_left end }
plugin = { get = function(name)
  if name == "roominfo" then return fake_roominfo end
  if name == "mudstatus" then return fake_status end
end }
ui = { box = function() end, rect = function(x, y, w, h) return { x = x, y = y, w = w, h = h } end,
  text = function() end }
local real_require = require
require = function(name)
  if name == "command" then return { register = function() return 1 end, unregister = function() return true end } end
  return real_require(name)
end
print = function() end

-- A shipped map with one room of each kind, and a plain one. Room 704 has
-- a fixed exit the shipped map knows (a maze room with stairs up).
local shipped_rooms = {
  [701] = { id = 701, area = "Maze", changes = "time", changing = true, connections = {} },
  [702] = { id = 702, area = "Maze", changes = "boot", changing = true, connections = {} },
  [703] = { id = 703, area = "Maze", changes = "reset", changing = true, connections = {} },
  [704] = { id = 704, area = "Maze", changes = "time", changing = true, connections = { u = 790 } },
  [705] = { id = 705, area = "Maze", connections = { s = 701 } },
  [750] = { id = 750, area = "Sea", changes = "visit", changing = true, connections = {} },
  [740] = { id = 740, area = "Sea", connections = { out = 800 } },
}
local fake_shipped = {
  available = function() return true end,
  room = function(id) return shipped_rooms[id] end,
  links = function() return {} end,
  area_of_room = function(id) return shipped_rooms[id] and "Maze" or nil end,
  area_changing = function(name) return name == "Maze" or name == "Sea" end,
  area_changes = function(name) return ({ Maze = "time", Sea = "visit" })[name] end,
  area_rooms = function(name) return ({ Maze = 5, Sea = 2, Town = 2 })[name] end,
}

local function fresh()
  package.loaded["mapper"] = nil
  stored, callbacks = nil, {}
  local mp = require("mapper")
  mp.on_load()
  mp.set_shipped(fake_shipped)
  return mp
end

local function enter(id, name, area, exits, dest)
  ri.room_id, ri.room, ri.area, ri.exits, ri.dest = id, name, area, exits or {}, dest or {}
  for _, fn in ipairs(callbacks) do fn(name, nil) end
end

local function conn(mp, id, dir)
  local r = mp.get_room(id)
  return r and r.connections and r.connections[dir]
end

-- Time: ten minutes, but only counted as you come back in.
local mp = fresh()
enter(800, "Road", "Town", { "n" }, { n = 701 })
enter(701, "Twisty", "Maze", { "n" }, { n = 710 })
check("a_walked_way_in_a_timed_room_is_kept_at_first", conn(mp, 701, "n") == 710)
now = now + 700
enter(705, "Hall", "Maze", { "s" }, { s = 701 })
check("nothing_ages_while_you_stay_in_the_area", conn(mp, 701, "n") == 710)
enter(800, "Road", "Town", { "n" }, { n = 701 })
now = now + 700
enter(705, "Hall", "Maze", { "s" }, { s = 701 })
check("coming_back_after_ten_minutes_forgets_it", conn(mp, 701, "n") == nil, conn(mp, 701, "n"))
check("a_room_that_does_not_change_keeps_its_ways", conn(mp, 800, "n") == 701)

-- Coming back soon keeps it.
mp = fresh()
now = 3000
enter(800, "Road", "Town", {}, {})
enter(701, "Twisty", "Maze", { "n" }, { n = 710 })
enter(800, "Road", "Town", {}, {})
now = now + 300
enter(705, "Hall", "Maze", {}, {})
check("coming_back_inside_ten_minutes_keeps_it", conn(mp, 701, "n") == 710)

-- A fixed way the shipped map knows comes back; the walked one goes.
mp = fresh()
now = 5000
enter(800, "Road", "Town", {}, {})
enter(704, "Twisty", "Maze", { "u", "e" }, { u = 790, e = 711 })
enter(800, "Road", "Town", {}, {})
now = now + 700
enter(705, "Hall", "Maze", {}, {})
check("the_shipped_fixed_way_stays", conn(mp, 704, "u") == 790)
check("the_walked_shifting_way_goes", conn(mp, 704, "e") == nil)

-- A room that no longer matches starts the changing rooms afresh, at once.
mp = fresh()
now = 7000
enter(800, "Road", "Town", {}, {})
enter(701, "Twisty", "Maze", { "n" }, { n = 710 })
enter(704, "Twisty", "Maze", { "e" }, { e = 711 })
enter(705, "Hall", "Maze", { "s" }, { s = 701 })
enter(701, "Twisty", "Maze", { "n" }, { n = 799 })
check("a_known_exit_leading_elsewhere_restarts", conn(mp, 701, "n") == 799, conn(mp, 701, "n"))
check("the_other_changing_rooms_start_afresh_too", conn(mp, 704, "e") == nil)
check("a_fixed_room_of_the_area_is_kept", mp.get_room(705) ~= nil and conn(mp, 705, "s") == 701)

-- Visit: a sea made per run is new every time you go in.
mp = fresh()
now = 8000
enter(800, "Road", "Town", {}, {})
enter(750, "Open sea", "Sea", { "e" }, { e = 751 })
enter(751, "Open sea", "Sea", { "w" }, { w = 750 })
check("a_sea_maps_as_you_sail", conn(mp, 750, "e") == 751 and mp.get_room(751) ~= nil)
enter(800, "Road", "Town", {}, {})
enter(750, "Open sea", "Sea", { "n" }, { n = 760 })
check("going_in_again_forgets_the_last_sea", mp.get_room(751) == nil)
check("and_maps_the_new_one", conn(mp, 750, "n") == 760 and conn(mp, 750, "e") == nil)

-- The dock is in the sea's own area: 'enter' from it starts a new sea too.
mp = fresh()
now = 9000
enter(740, "Dock", "Sea", {}, {})
enter(750, "Open sea", "Sea", { "e" }, { e = 751 })
enter(751, "Open sea", "Sea", { "w" }, { w = 750 })
enter(740, "Dock", "Sea", {}, {})
check("the_dock_is_kept", mp.get_room(740) ~= nil)
enter(750, "Open sea", "Sea", { "s" }, { s = 761 })
check("entering_from_the_dock_forgets_the_last_sea", mp.get_room(751) == nil and conn(mp, 750, "e") == nil)
check("sailing_on_inside_one_sea_keeps_it", (function()
  enter(761, "Open sea", "Sea", { "n" }, { n = 750 })
  return mp.get_room(750) ~= nil and conn(mp, 750, "s") == 761
end)())

-- Reset: an hour.
mp = fresh()
now = 10000
enter(800, "Road", "Town", {}, {})
enter(703, "Twisty", "Maze", { "w" }, { w = 712 })
enter(800, "Road", "Town", {}, {})
now = now + 1800
enter(705, "Hall", "Maze", {}, {})
check("a_reset_room_holds_for_half_an_hour", conn(mp, 703, "w") == 712)
enter(800, "Road", "Town", {}, {})
now = now + 1900
enter(705, "Hall", "Maze", {}, {})
check("a_reset_room_is_forgotten_after_an_hour", conn(mp, 703, "w") == nil)

-- Boot: until the next reboot, however long that is.
mp = fresh()
now, reboot_left = 20000, 50000
enter(800, "Road", "Town", {}, {})
enter(702, "Twisty", "Maze", { "s" }, { s = 713 })
enter(800, "Road", "Town", {}, {})
now = now + 20000
reboot_left = reboot_left - 20000
enter(705, "Hall", "Maze", {}, {})
check("a_boot_room_holds_through_the_boot", conn(mp, 702, "s") == 713)
enter(800, "Road", "Town", {}, {})
-- The mud rebooted: a fresh countdown.
now, reboot_left = now + 100, 86000
enter(705, "Hall", "Maze", {}, {})
check("a_boot_room_is_forgotten_after_a_reboot", conn(mp, 702, "s") == nil, conn(mp, 702, "s"))

-- The seen moment is saved with the room.
mp = fresh()
now = 30000
enter(701, "Twisty", "Maze", { "n" }, { n = 710 })
mp.save()
local saved = stored and stored.rooms and stored.rooms["701"]
check("the_seen_moment_is_saved", saved and saved.ways_at == 30000, saved and saved.ways_at)

-- The library's Resets column: the shipped kind, else "never".
check("area_changes_gives_the_shipped_kind", mp.area_changes("Maze") == "time"
  and mp.area_changes("Sea") == "visit" and mp.area_changes("Nowhere") == nil)

out(failures == 0 and "ALL PASS" or (failures .. " FAILED"))
os.exit(failures == 0 and 0 or 1)
