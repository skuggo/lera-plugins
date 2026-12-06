-- Changing layouts: the map notices when the game's exits differ from what
-- it holds (walked or shipped), flags the area as changing, and resets a
-- room, an area or every changing area.
package.path = "3scapes/?.lua;3scapes/atlas/?.lua;generic/?.lua;tests/?.lua;" .. package.path

local failures = 0
local out = print
local function check(name, ok, detail)
  out("CASE " .. name .. ": " .. (ok and "PASS" or ("FAIL" .. (detail and (" - " .. tostring(detail)) or ""))))
  if not ok then failures = failures + 1 end
end

lera = { time = function() return 1000 end }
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
plugin = { get = function(name) if name == "roominfo" then return fake_roominfo end end }
ui = { box = function() end, rect = function(x, y, w, h) return { x = x, y = y, w = w, h = h } end,
  text = function() end }
local real_require = require
require = function(name)
  if name == "command" then return { register = function() return 1 end, unregister = function() return true end } end
  return real_require(name)
end
print = function() end

local function fresh(saved)
  package.loaded["mapper"] = nil
  stored = saved
  callbacks = {}
  local mp = require("mapper")
  mp.on_load()
  return mp
end

local function enter(id, name, area, exits, dest)
  ri.room_id, ri.room, ri.area, ri.exits, ri.dest = id, name, area, exits or {}, dest or {}
  for _, fn in ipairs(callbacks) do fn(name, nil) end
end

local function count(t) local n = 0 for _ in pairs(t or {}) do n = n + 1 end return n end

-- Walked rooms.
local mp = fresh(nil)
enter(1, "Hall", "Cave", { "n", "e" }, { n = 2, e = 3 })
enter(2, "North", "Cave", { "s" }, { s = 1 })
check("first_visits_are_no_mismatch", count(mp.mismatches()) == 0)
enter(1, "Hall", "Cave", { "n", "e" }, { n = 2, e = 3 })
check("same_exits_again_are_no_mismatch", count(mp.mismatches()) == 0)
-- Exits that come and go (a door, a puzzle) are not a changed layout.
enter(1, "Hall", "Cave", { "n", "w" }, { n = 2, w = 4 })
check("an_exit_coming_or_going_is_no_mismatch", count(mp.mismatches()) == 0)
check("nor_does_it_flag_the_area", not mp.is_changing("Cave"))
-- An exit that now leads to another room is.
enter(1, "Hall", "Cave", { "n", "w" }, { n = 7, w = 4 })
local m = mp.mismatches()[1]
check("an_exit_leading_elsewhere_is_a_mismatch", m and m.area == "Cave", m and m.what)
check("the_area_is_flagged_changing", mp.is_changing("Cave"))
check("the_area_counts_its_mismatches", mp.mismatch_count("Cave") == 1)
enter(2, "North", "Cave", { "s" }, { s = 9 })
check("a_named_destination_that_moved_is_a_mismatch", mp.mismatches()[2] ~= nil)

-- A walk that lands somewhere else than the map says.
mp = fresh(nil)
enter(10, "A", "Grid", { "n" }, {})
mp.on_input("n")
enter(11, "B", "Grid", { "s" }, {})
enter(10, "A", "Grid", { "n" }, {})
check("a_learned_walk_is_no_mismatch", count(mp.mismatches()) == 0)
mp.on_input("n")
enter(12, "C", "Grid", { "s" }, {})
check("a_walk_somewhere_new_is_a_mismatch_on_the_room_left", mp.mismatches()[10] ~= nil)

-- Shipped rooms.
mp = fresh(nil)
mp.set_shipped(require("atlas_mudmap").new("fixtures.mudmap_changing."))
enter(501, "Well", "Town", { "n", "d" }, { n = 502 })
check("a_shipped_room_with_an_extra_exit_is_no_mismatch", mp.mismatches()[501] == nil)
enter(501, "Well", "Town", { "n" }, { n = 503 })
check("a_shipped_exit_leading_elsewhere_is_a_mismatch", mp.mismatches()[501] ~= nil)
mp = fresh(nil)
mp.set_shipped(require("atlas_mudmap").new("fixtures.mudmap_changing."))
enter(401, "Twisty", "Maze", { "e", "s" }, {})
check("a_changing_shipped_room_is_never_compared", mp.mismatches()[401] == nil)
check("a_shipped_changing_area_is_changing", mp.is_changing("Maze"))
package.loaded["fixtures.mudmap_changing.maze"] = nil
local loaded_before = package.loaded["fixtures.mudmap_changing.town"]
check("asking_loads_no_area_file", mp.is_changing("Town") == false
  and package.loaded["fixtures.mudmap_changing.town"] == loaded_before)
check("the_shipped_mode_is_one_the_mapper_knows", mp.get_area("Maze").mode == "fixed")
check("a_fixed_area_with_no_mismatch_is_not", not mp.is_changing("Elsewhere"))

-- Resets.
mp = fresh(nil)
enter(1, "Hall", "Cave", { "n" }, { n = 2 })
enter(2, "North", "Cave", { "s" }, { s = 1 })
enter(1, "Hall", "Cave", { "n" }, { n = 3 })
enter(20, "Inn", "Village", { "out" }, {})
check("reset_room_forgets_the_room", mp.reset_room(2) and mp.get_room(2) == nil)
check("reset_room_keeps_the_rest", mp.get_room(1) ~= nil)
check("reset_area_answers", mp.reset_area("Cave"))
check("reset_area_forgets_its_rooms", mp.get_room(1) == nil)
check("reset_area_clears_its_mismatches", mp.mismatch_count("Cave") == 0)
check("reset_area_keeps_it_changing", mp.is_changing("Cave"))
check("reset_area_leaves_other_areas", mp.get_room(20) ~= nil)
check("reset_can_be_undone", mp.undo() and mp.get_room(1) ~= nil)

mp = fresh(nil)
enter(1, "Hall", "Cave", { "n" }, { n = 2 })
enter(1, "Hall", "Cave", { "n" }, { n = 3 })
enter(20, "Inn", "Village", { "out" }, {})
check("reset_changing_counts_areas", mp.reset_changing() == 1)
check("reset_changing_resets_them", mp.get_room(1) == nil and mp.get_room(20) ~= nil)
check("an_already_reset_area_is_not_counted_again", mp.reset_changing() == 0)
check("resetting_a_room_never_walked_says_no", not mp.reset_room(999))

-- The changing flag is saved.
mp = fresh(nil)
enter(1, "Hall", "Cave", { "n" }, { n = 2 })
enter(1, "Hall", "Cave", { "n" }, { n = 3 })
mp.save()
local saved = stored
mp = fresh(saved)
check("changing_survives_a_reload", mp.is_changing("Cave"))
check("mismatches_do_not", count(mp.mismatches()) == 0)

out(failures == 0 and "ALL PASS" or (failures .. " FAILED"))
os.exit(failures == 0 and 0 or 1)
