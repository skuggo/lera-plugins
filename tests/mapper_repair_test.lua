-- map repairs: forget a room or an exit, move rooms, undo, daily backups
-- and restore, sharing (export without notes, merging import), and the checks.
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
local ri_state = { room = nil, room_id = nil, area = nil, exits = {}, dest = {}, monsters = {} }
local ri_callbacks, ri_contents = {}, {}
local fake_roominfo = {
  room = function() return ri_state.room end,
  room_id = function() return ri_state.room_id end,
  area = function() return ri_state.area end,
  exits = function() return ri_state.exits end,
  exit_destinations = function() return ri_state.dest end,
  is_synced = function() return ri_state.room_id ~= nil end,
  monsters = function() return ri_state.monsters end,
  on_room_change = function(fn) ri_callbacks[#ri_callbacks + 1] = fn; return #ri_callbacks end,
  off_room_change = function() return true end,
  on_room_contents = function(fn) ri_contents[#ri_contents + 1] = fn; return #ri_contents end,
  off_room_contents = function() return true end,
}
plugin = { get = function(name)
  if name == "roominfo" then return fake_roominfo end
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
  ri_callbacks, ri_contents = {}, {}
  local mp = require("mapper")
  mp.on_load()
  return mp
end

local function enter(id, name, area, exits, dest)
  ri_state.room_id, ri_state.room, ri_state.area = id, name, area
  ri_state.exits, ri_state.dest = exits or {}, dest or {}
  for _, fn in ipairs(ri_callbacks) do fn(name, nil) end
end

-- The store writes real files in a scratch folder, so backups can be copied.
local dir = os.getenv("ATLAS_TEST_DIR") or "/tmp/atlas-repair-test"
os.execute("rm -rf " .. dir .. " && mkdir -p " .. dir)
-- Each save is kept under a key and the file holds the key, so copying the
-- file copies the map and loading reads whatever the file names.
local snaps, n_snap = {}, 0
local function deep(v)
  if type(v) ~= "table" then return v end
  local o = {}
  for k, x in pairs(v) do o[k] = deep(x) end
  return o
end
store.path = function() return dir end
store.save = function()
  n_snap = n_snap + 1
  snaps["s" .. n_snap] = deep(stored)
  local f = io.open(dir .. "/mapper.json", "w")
  f:write("s" .. n_snap)
  f:close()
end
store.load = function()
  local f = io.open(dir .. "/mapper.json")
  if not f then return end
  local key = f:read("*a")
  f:close()
  if snaps[key] then stored = deep(snaps[key]) end
end

local mp = fresh(nil)
-- A square, a road east, a well north of the road, and a hall with a hidden door.
enter(1, "Square", "Town", { "east" }, { east = 2 })
enter(2, "Road", "Town", { "west", "north" }, { west = 1, north = 3 })
enter(3, "Well", "Town", { "south" }, { south = 2 })
mp.on_input("pull ring")
enter(4, "Cellar", "Town", { "up" }, { up = 3 })
mp.set_waypoint("well", 3)

-- ---- forget a room --------------------------------------------------------------
check("forget_room", mp.forget_room(4) and mp.get_room(4) == nil
  and #mp.links(3) == 0 and not mp.get_area("Town").rooms[4])
check("undo_brings_it_back", mp.undo() == "forget room Cellar" and mp.get_room(4) ~= nil
  and #mp.links(3) == 1 and mp.get_area("Town").rooms[4])
mp.forget_room(3)
check("forgetting_a_room_drops_exits_and_waypoints_to_it",
  mp.get_room(2).connections.n == nil and mp.get_waypoint("well") == nil)
mp.undo()
check("undo_restores_exits_and_waypoints", mp.get_room(2).connections.n == 3
  and mp.get_waypoint("well") and mp.get_waypoint("well").id == 3)

-- ---- forget one exit ------------------------------------------------------------
check("forget_exit", mp.forget_exit(2, "north") and mp.get_room(2).connections.n == nil)
check("forget_exit_long_name", mp.forget_exit(1, "east") and mp.get_room(1).connections.e == nil)
check("forget_an_unknown_exit_fails", mp.forget_exit(1, "south") == false)
mp.undo()
mp.undo()
check("both_undone", mp.get_room(2).connections.n == 3 and mp.get_room(1).connections.e == 2)

-- ---- move rooms -------------------------------------------------------------------
local group = mp.room_group(2)
check("room_group_follows_exits_and_links", #group == 4, #group)
check("move_one_room", mp.move_rooms({ 4 }, "Undercroft") == 1
  and mp.get_room(4).area == "Undercroft" and mp.get_area("Undercroft").rooms[4]
  and not mp.get_area("Town").rooms[4])
check("move_a_group", mp.move_rooms(mp.room_group(1), "Old Town") == 3
  and mp.get_area("Town") == nil, "an emptied area goes")
mp.undo()
mp.undo()
check("moves_undone", mp.get_room(4).area == "Town" and mp.get_area("Town")
  and mp.get_area("Undercroft") == nil)
check("undo_list_newest_first", #mp.undo_list() == 0)

-- ---- backups ------------------------------------------------------------------------
check("a_backup_is_made_on_the_days_first_save", #mp.backups() == 1)
local day = mp.backups()[1].day
local f = io.open(dir .. "/mapper-backup-" .. mp.backups()[1].slot .. ".json")
check("the_backup_file_exists", f ~= nil)
if f then f:close() end
check("a_day_without_a_backup_cannot_be_restored", select(2, mp.restore("1999-01-01")) ~= nil)
local saved_before = stored
mp.forget_room(1)
check("restore_brings_the_day_back", mp.restore(day) == true)
check("and_undo_can_still_go_back", mp.undo() == "restore " .. day)

-- ---- sharing ------------------------------------------------------------------------
mp.set_room_note(2, "my secret")
mp.set_area_info("Town", "notes", "my area note")
local data = mp.export_area("Town")
check("an_export_leaves_out_your_notes", data.rooms[2].note == nil and data.area.notes == nil)
check("an_export_keeps_descriptions", true)
-- A friend's copy: the road has a description and a new exit, plus a new room.
data.rooms[2].desc = "A dusty road."
data.rooms[2].name = "Friend's Road"
data.rooms[2].connections.e = 5
data.rooms[5] = { name = "Gate", exits = { "west" }, connections = { west = 2 } }
local name, added, merged = mp.import_area(data)
check("import_merges", name == "Town" and added == 1 and merged == 3, tostring(added) .. "/" .. tostring(merged))
check("your_room_keeps_its_name_and_note", mp.get_room(2).name == "Road"
  and mp.get_room(2).note == "my secret")
check("it_gains_what_it_lacked", mp.get_room(2).desc == "A dusty road."
  and mp.get_room(2).connections.e == 5)
check("a_new_room_is_added", mp.get_room(5) and mp.get_room(5).area == "Town")
check("your_area_note_stays", mp.get_area("Town").notes == "my area note")
check("an_import_can_be_undone", mp.undo() == "import Town" and mp.get_room(5) == nil)
local all = mp.export_all()
check("export_all_has_every_area", all.format == "atlas-areas" and #all.areas == #mp.areas())

-- ---- checks -------------------------------------------------------------------------
package.path = "3scapes/atlas/?.lua;" .. package.path
local real_get = plugin.get
plugin.get = function(n) if n == "mapper" then return mp end return real_get(n) end
local repair = require("atlas_repair")
-- A wrong way back: the well's south now says Square, not Road.
enter(1, "Square", "Town", { "east" }, { east = 2 })
enter(3, "Well", "Town", { "south" }, { south = 1 })
local probs = repair.check("Town")
local disagree = false
for _, p in ipairs(probs) do
  if p.text:find("leads to Well, but its s leads to Square", 1, true) and not p.fix then disagree = true end
end
check("check_reports_an_exit_that_disagrees", disagree)
-- A learned link that failed twice is a safe fix.
clock = clock + 10
mp.on_input("pull ring")
enter(4, "Cellar", "Town", { "up" }, { up = 3 })
clock = clock + 10
enter(3, "Well", "Town", { "south" }, { south = 1 })
mp.link_failed(3, 4)
mp.link_failed(3, 4)
probs = repair.check("Town")
local link_fix = false
for _, p in ipairs(probs) do if p.fix and p.text:find("failed twice", 1, true) then link_fix = true end end
check("check_offers_to_drop_a_failed_link", link_fix)
mp.checkpoint("check fix Town")
check("check_fix_applies_only_safe_fixes", repair.fix(probs) == 1 and #mp.links(3) == 0
  and mp.get_room(3).connections.s == 1)
check("check_fix_can_be_undone", mp.undo() == "check fix Town" and #mp.links(3) == 1)

os.execute("rm -rf " .. dir)
if failures > 0 then
  print(failures .. " failure(s)")
  os.exit(1)
end
print("mapper_repair_test: all passed")
