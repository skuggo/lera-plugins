-- /atlas mudmap: status, import of shipped areas, and a check of the shipped
-- map against what the game reports as you walk.
package.path = "3scapes/?.lua;3scapes/atlas/?.lua;generic/?.lua;" .. package.path

local failures = 0
local out = print   -- results print even while a test captures print
local function check(name, ok, detail)
  out("CASE " .. name .. ": " .. (ok and "PASS" or ("FAIL" .. (detail and (" - " .. tostring(detail)) or ""))))
  if not ok then failures = failures + 1 end
end

for _, f in ipairs({ "index", "town", "wood", "ruin", "unknown", "unknown_keep", "unknown_shed" }) do
  package.loaded["data.mudmap." .. f] = dofile("tests/fixtures/mudmap/" .. f .. ".lua")
end
lera = { time = function() return 1000 end }
local stored = nil
store = { load = function() end, get = function() return stored end, set = function(d) stored = d end,
  save = function() end, path = function() return "/tmp" end }
local ri = { room = "Gate", room_id = 101, exits = { "n" }, dest = { n = 102 } }
local ri_cbs = {}
local fake_roominfo = {
  room = function() return ri.room end, room_id = function() return ri.room_id end,
  area = function() return "Town" end, exits = function() return ri.exits end,
  exit_destinations = function() return ri.dest end, is_synced = function() return true end,
  on_room_change = function(fn) ri_cbs[#ri_cbs + 1] = fn; return #ri_cbs end,
  off_room_change = function() return true end,
}
local mapper_mod
plugin = { get = function(n)
  if n == "roominfo" then return fake_roominfo end
  if n == "mapper" then return mapper_mod end
end }
ui = { box = function() end, rect = function(x, y, w, h) return { x = x, y = y, w = w, h = h } end,
  text = function() end, dirty = function() end }
bind = { add = function() return 1 end, remove = function() end }
mud = { send = function() end }
local real_require = require
require = function(name)
  if name == "command" then return { register = function() return 1 end, unregister = function() return true end } end
  return real_require(name)
end
local printed = {}
local real_print = print
print = function(s) printed[#printed + 1] = tostring(s) end
local function said(text)
  for _, s in ipairs(printed) do if s:find(text, 1, true) then return s end end
end

mapper_mod = require("mapper")
mapper_mod.on_load()
local atlas = require("init")
atlas.on_load()

printed = {}
atlas.command("mudmap")
check("status_line", said("6 areas") and said("8 rooms"), table.concat(printed, "|"))

printed = {}
atlas.command("mudmap import Town")
check("import_one_area_merges", mapper_mod.save_data().rooms["101"] ~= nil
  and said("1 area imported"), table.concat(printed, "|"))
printed = {}
atlas.command("mudmap import all")
check("import_all_counts", said("4 areas imported"), table.concat(printed, "|"))
check("import_all_skips_the_unknown_heap", mapper_mod.save_data().rooms["501"] == nil)

-- The check: walk two rooms; the second's exits differ from the data.
printed = {}
atlas.command("mudmap check")
check("check_starts", said("checking"))
for _, fn in ipairs(ri_cbs) do fn() end
ri.room, ri.room_id, ri.exits, ri.dest = "Square", 102, { "s", "e" }, { s = 101, e = 999 }
for _, fn in ipairs(ri_cbs) do fn() end
printed = {}
atlas.command("mudmap check")
local all = table.concat(printed, "\n")
check("check_lists_a_room_whose_exits_differ", all:find("Square", 1, true) and all:find("e", 1, true)
  and not all:find("Gate", 1, true), all)

print = real_print
if failures > 0 then print(failures .. " FAILURES"); os.exit(1) end
print("ALL PASS")
