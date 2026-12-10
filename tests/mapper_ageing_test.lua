-- Ageing: what you walk in a room the shipped map says changes goes stale
-- by its kind ("boot": at the next reboot, "reset": after an hour, "time":
-- after ten minutes) and the room goes back to its shipped ways, so the
-- next walk maps it afresh. Rooms that do not change keep what you walked.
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
}
local fake_shipped = {
  available = function() return true end,
  room = function(id) return shipped_rooms[id] end,
  links = function() return {} end,
  area_of_room = function(id) return shipped_rooms[id] and "Maze" or nil end,
  area_changing = function(name) return name == "Maze" end,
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

-- Time: ten minutes.
local mp = fresh()
enter(701, "Twisty", "Maze", { "n" }, { n = 710 })
enter(800, "Road", "Town", { "s" }, { s = 801 })
check("a_walked_way_in_a_timed_room_is_kept_at_first", conn(mp, 701, "n") == 710)
now = now + 300
enter(801, "Road", "Town", {}, {})
check("it_holds_inside_ten_minutes", conn(mp, 701, "n") == 710)
now = now + 400
enter(800, "Road", "Town", { "s" }, { s = 801 })
check("after_ten_minutes_it_is_forgotten", conn(mp, 701, "n") == nil, conn(mp, 701, "n"))
check("a_room_that_does_not_change_keeps_its_ways", conn(mp, 800, "s") == 801)

-- A fixed way the shipped map knows comes back; the walked one goes.
mp = fresh()
now = 5000
enter(704, "Twisty", "Maze", { "u", "e" }, { u = 790, e = 711 })
now = now + 700
enter(800, "Road", "Town", {}, {})
check("the_shipped_fixed_way_stays", conn(mp, 704, "u") == 790)
check("the_walked_shifting_way_goes", conn(mp, 704, "e") == nil)

-- Reset: an hour.
mp = fresh()
now = 10000
enter(703, "Twisty", "Maze", { "w" }, { w = 712 })
now = now + 1800
enter(800, "Road", "Town", {}, {})
check("a_reset_room_holds_for_half_an_hour", conn(mp, 703, "w") == 712)
now = now + 1900
enter(801, "Road", "Town", {}, {})
check("a_reset_room_is_forgotten_after_an_hour", conn(mp, 703, "w") == nil)

-- Boot: until the next reboot, however long that is.
mp = fresh()
now, reboot_left = 20000, 50000
enter(702, "Twisty", "Maze", { "s" }, { s = 713 })
now = now + 20000
reboot_left = reboot_left - 20000
enter(800, "Road", "Town", {}, {})
check("a_boot_room_holds_through_the_boot", conn(mp, 702, "s") == 713)
-- The mud rebooted: a fresh countdown.
now, reboot_left = now + 100, 86000
enter(801, "Road", "Town", {}, {})
now = now + 61
enter(800, "Road", "Town", {}, {})
check("a_boot_room_is_forgotten_after_a_reboot", conn(mp, 702, "s") == nil, conn(mp, 702, "s"))

-- The seen moment is saved with the room.
mp = fresh()
now = 30000
enter(701, "Twisty", "Maze", { "n" }, { n = 710 })
mp.save()
local saved = stored and stored.rooms and stored.rooms["701"]
check("the_seen_moment_is_saved", saved and saved.ways_at == 30000, saved and saved.ways_at)

out(failures == 0 and "ALL PASS" or (failures .. " FAILED"))
os.exit(failures == 0 and 0 or 1)
