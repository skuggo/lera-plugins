-- Resetting changed layouts from the atlas: /atlas reset room|area|changing,
-- the same actions a click on a "!" or the title's "[N changed]" offers, and
-- the settings column's "Reset all changing areas".
package.path = "3scapes/?.lua;3scapes/atlas/?.lua;generic/?.lua;" .. package.path
-- Resetting your own map: the shipped map data (tested in mudmap_layer_test)
-- stays out, or its rooms would answer for the ones reset.
package.loaded["atlas_mudmap"] = { new = function() return { available = function() return false end } end }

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
local ri_cbs = {}
local fake_roominfo = {
  room = function() return ri.room end, room_id = function() return ri.room_id end,
  area = function() return ri.area end, exits = function() return ri.exits end,
  exit_destinations = function() return ri.dest end, is_synced = function() return true end,
  monsters = function() return {} end,
  on_room_change = function(fn) ri_cbs[#ri_cbs + 1] = fn; return #ri_cbs end,
  off_room_change = function() return true end,
  on_room_contents = function() return 1 end, off_room_contents = function() return true end,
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
print = function(s) printed[#printed + 1] = tostring(s) end
local function said(text)
  for _, s in ipairs(printed) do if s:find(text, 1, true) then return s end end
end

mapper_mod = require("mapper")
mapper_mod.on_load()
local atlas = require("init")
atlas.on_load()

local function enter(id, name, area, exits, dest)
  ri.room_id, ri.room, ri.area, ri.exits, ri.dest = id, name, area, exits or {}, dest or {}
  for _, fn in ipairs(ri_cbs) do fn(name, nil) end
end

printed = {}
atlas.command("reset changing")
check("nothing_changing_says_so", said("no changing areas"), table.concat(printed, "|"))

enter(1, "Hall", "Cave", { "n" }, { n = 2 })
enter(2, "North", "Cave", { "s" }, { s = 1 })
enter(3, "Inn", "Village", { "out" }, {})
enter(1, "Hall", "Cave", { "n" }, { n = 4 })
check("the_change_was_seen", mapper_mod.mismatch_count("Cave") == 1)

printed = {}
atlas.command("reset room")
check("reset_room_resets_where_you_stand", mapper_mod.get_room(1) == nil and said("Hall"),
  table.concat(printed, "|"))

enter(1, "Hall", "Cave", { "n" }, { n = 4 })
printed = {}
atlas.command("reset area")
check("reset_area_resets_your_area", mapper_mod.get_room(2) == nil and mapper_mod.get_room(3) ~= nil
  and said("Cave"), table.concat(printed, "|"))

enter(5, "Den", "Cave", { "n" }, { n = 6 })
enter(5, "Den", "Cave", { "n" }, { n = 7 })
enter(3, "Inn", "Village", { "out" }, {})
printed = {}
atlas.command("reset changing")
check("reset_changing_resets_every_changing_area", mapper_mod.get_room(5) == nil
  and mapper_mod.get_room(3) ~= nil and said("1 changing area"), table.concat(printed, "|"))

check("resetting_a_room_the_map_lacks_says_so", atlas.reset("room", 999):find("no room", 1, true))

-- The settings column offers it too.
local panel = require("atlas_settings_panel")
local rows = panel.rows({ "Cave" })
local at = nil
for i, r in ipairs(rows) do if r.action == "reset_changing" then at = i end end
check("settings_lists_reset_all_changing", at ~= nil and rows[at].text:find("Reset all changing", 1, true))
check("clicking_it_names_the_action", at and panel.click(rows, at) == "reset_changing")

out(failures == 0 and "ALL PASS" or (failures .. " FAILED"))
os.exit(failures == 0 and 0 or 1)
