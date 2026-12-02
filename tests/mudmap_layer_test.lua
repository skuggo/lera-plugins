-- mudmap shipped layer: the atlas's map data answers for rooms not walked.
package.path = "3scapes/?.lua;3scapes/atlas/?.lua;generic/?.lua;tests/?.lua;" .. package.path

local failures = 0
local out = print   -- results print even while a test captures print
local function check(name, ok, detail)
  out("CASE " .. name .. ": " .. (ok and "PASS" or ("FAIL" .. (detail and (" - " .. tostring(detail)) or ""))))
  if not ok then failures = failures + 1 end
end

lera = { time = function() return 1000 end }
local stored = nil
store = { load = function() end, get = function() return stored end, set = function(d) stored = d end,
  save = function() end, path = function() return "/tmp" end }
plugin = { get = function() return nil end }
ui = { box = function() end, rect = function(x, y, w, h) return { x = x, y = y, w = w, h = h } end,
  text = function() end }
local real_require = require
local required = {}
require = function(name)
  if name == "command" then return { register = function() return 1 end, unregister = function() return true end } end
  required[name] = (required[name] or 0) + 1
  return real_require(name)
end
local printed = {}
local real_print = print
print = function(s) printed[#printed + 1] = tostring(s) end

local mp = require("mapper")
mp.on_load()
local data = require("atlas_mudmap").new("fixtures.mudmap.")
check("the_index_is_read", data.available() and data.area_of_room(101) == "Town")
mp.set_shipped(data)

required = {}
check("nothing_loads_before_it_is_asked", next(required) == nil)
local gate = mp.get_room(101)
check("an_unwalked_shipped_room_is_known", gate and gate.name == "Gate" and gate.area == "Town"
  and gate.connections.n == 102 and gate.desc == "The town gate.")
check("an_area_loads_only_when_asked", required["fixtures.mudmap.town"] == 1
  and required["fixtures.mudmap.wood"] == nil)
local names = table.concat(mp.areas(), ",")
check("shipped_areas_are_listed", names:find("Town", 1, true) and names:find("Wood", 1, true), names)
local town = mp.get_area("Town")
check("a_shipped_area_has_its_rooms", town and town.rooms[101] and town.rooms[102])

-- A walked room wins; its walked links stay and shipped ones join.
mp.import_area({ format = "atlas-area", version = 1, area = { name = "Town" },
  rooms = { [101] = { name = "Gate (walked)", exits = { "n", "w" }, connections = { n = 102 } } },
  links = { [101] = { { to = 102, command = "climb wall", kind = "special" } } } })
local walked = mp.get_room(101)
check("a_walked_room_wins", walked and walked.name == "Gate (walked)", walked and walked.name)
check("the_shipped_note_stays_for_a_walked_room",
  mp.shipped_about(101) == "Some exits are only there at times.", mp.shipped_about and mp.shipped_about(101))
check("a_room_without_a_shipped_note_has_none", mp.shipped_about(102) == nil)
local cmds = {}
for _, l in ipairs(mp.links(101)) do cmds[l.command] = (cmds[l.command] or 0) + 1 end
check("shipped_links_join_walked_ones", cmds["climb wall"] == 1 and cmds["knock"] == 1)
town = mp.get_area("Town")
check("a_walked_area_still_lists_shipped_rooms", town.rooms[101] and town.rooms[102])
town.display = "Old Town"
check("writes_to_an_area_reach_the_walked_area", mp.get_area("Town").display == "Old Town")

local saved = mp.save_data()
check("shipped_rooms_are_not_saved", saved.rooms["101"] ~= nil and saved.rooms["102"] == nil
  and saved.rooms["201"] == nil)

printed = {}
check("a_damaged_area_is_skipped", mp.get_room(301) == nil)
mp.get_room(301)
local said = 0
for _, s in ipairs(printed) do if s:find("Ruin", 1, true) then said = said + 1 end end
check("and_said_once", said == 1, said)

-- A wrong index version turns the layer off.
package.loaded["fixtures.mudmap.index"] = { format = "mudmap-index", version = 2, areas = {}, rooms = {} }
local bad = require("atlas_mudmap").new("fixtures.mudmap.")
check("wrong_index_version_disables_the_layer", not bad.available())

print = real_print
if failures > 0 then print(failures .. " FAILURES"); os.exit(1) end
print("ALL PASS")
