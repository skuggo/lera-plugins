-- atlas library: list, search, pick, forget, export and import (Task 9).
package.path = "3scapes/atlas/?.lua;3scapes/?.lua;generic/?.lua;" .. package.path

local failures = 0
local function check(name, ok, detail)
  print("CASE " .. name .. ": " .. (ok and "PASS" or ("FAIL" .. (detail and (" - " .. tostring(detail)) or ""))))
  if not ok then failures = failures + 1 end
end

-- ---- stubs ------------------------------------------------------------------
-- These cases are about your own maps: the shipped map data (data/mudmap,
-- tested in mudmap_layer_test) stays out, or its rooms and areas would answer.
package.loaded["atlas_mudmap"] = { new = function() return { available = function() return false end } end }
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
  if name == "mapper" then return package.loaded["mapper"] end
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
local mp = fresh(nil)
ui = stubs.ui()
ui.dirty = function() end
bind = { add = function() return 1 end, remove = function() end }

clock = 1000
enter(1, "Square", "Haugheim", { "east", "north" }, { east = 2, north = 9 })
enter(2, "Market", "Haugheim", { "west", "enter" }, { west = 1, enter = 3 })
enter(3, "Inn", "Haugheim", { "out" }, { out = 2 })
clock = 2000
enter(10, "Dark Path", "Mirkwood", {}, {})
mp.get_area("Mirkwood").notes = "spiders, bring light"
mp.set_waypoint("inn", 3)

local library = require("atlas_library")
local list = library.entries()
local town = nil
for _, e in ipairs(list) do if e.name == "Haugheim" then town = e end end
check("areas_list_with_room_count_explored_share_last_visit_and_mode",
  #list == 2 and list[1].name == "Mirkwood" and town and town.rooms == 3
  and math.abs(town.explored - 3 / 4) < 1e-9 and town.last_seen == 1000 and town.mode == "fixed",
  town and town.explored)

check("search_matches_name_and_notes", #library.entries("haug") == 1
  and #library.entries("SPIDER") == 1 and library.entries("spider")[1].name == "Mirkwood"
  and #library.entries("nothing like it") == 0)

check("submaps_list_under_their_area", town and #town.submaps == 1 and town.submaps[1] == "Inn")

local atlas = require("init")
atlas.on_load()
-- These cases list and open submaps: keep interiors as submaps.
require("atlas_settings").set("interiors", false)
library.pick("Haugheim")
local shown_area = atlas.showing()
check("picking_an_area_pins_it_in_the_panel", shown_area == "Haugheim" and atlas.is_pinned())

local text = library.export("Haugheim")
check("export_is_text", type(text) == "string" and text:find("Haugheim", 1, true) ~= nil)

check("forget_this_map_removes_its_rooms", library.forget("Haugheim") == true
  and mp.get_area("Haugheim") == nil and mp.get_room(1) == nil and mp.get_room(10) ~= nil
  and mp.get_waypoint("inn") == nil)

local name, err = library.import(text)
check("export_then_import_round_trips", name == "Haugheim" and mp.get_room(2)
  and mp.get_room(2).name == "Market" and mp.get_area("Haugheim").rooms[3]
  and mp.get_room(1).connections.e == 2, err)

local bad, why = library.import("os.exit(1)")
check("import_refuses_code", bad == nil and type(why) == "string")
local bad2 = library.import("{ rooms = { [1] = { name = function() end } } }")
check("import_refuses_anything_but_plain_data", bad2 == nil)

-- The library popup lists the areas and a click on a row picks it.
atlas.unpin()
stubs.clear()
library.render(ui.rect(0, 0, 60, 12))
local row = nil
for i, r in ipairs(library.rows()) do if r.name == "Mirkwood" then row = i end end
-- Row i is drawn on pane row i, just under the header.
library.on_pointer({ kind = "down", button = "left", x = 3, y = row })
library.on_pointer({ kind = "up", button = "left", x = 3, y = row })
check("clicking_a_row_picks_its_area", (atlas.showing()) == "Mirkwood")

-- A submap's row opens that submap.
local sub_row = nil
for i, r in ipairs(library.rows()) do if r.submap then sub_row = i end end
library.on_pointer({ kind = "down", button = "left", x = 3, y = sub_row })
library.on_pointer({ kind = "up", button = "left", x = 3, y = sub_row })
local a_shown, s_shown = atlas.showing()
check("clicking_a_submap_row_opens_the_submap", a_shown == "Haugheim" and s_shown ~= nil,
  tostring(a_shown) .. "/" .. tostring(s_shown))

-- A list longer than the popup scrolls.
stubs.clear()
library.render(ui.rect(0, 0, 60, 3))   -- a header and two rows
library.scroll(1)
library.render(ui.rect(0, 0, 60, 3))
library.on_pointer({ kind = "down", button = "left", x = 3, y = 1 })
library.on_pointer({ kind = "up", button = "left", x = 3, y = 1 })
check("a_scrolled_library_clicks_the_row_it_shows", (atlas.showing()) == "Haugheim"
  and select(2, atlas.showing()) == nil)
library.scroll(-10)

-- The /atlas command copies an export to the clipboard (one line, so it
-- pastes into a command) and imports pasted text: the plugin sandbox has
-- no file access.
local copied = nil
clipboard = { write = function(t) copied = t end }
local said = atlas.command("export Haugheim")
check("atlas_export_copies_to_the_clipboard", copied ~= nil and not copied:find("\n", 1, true),
  said)
atlas.command("forget Haugheim")
check("atlas_forget_forgets", mp.get_area("Haugheim") == nil)
said = atlas.command("import " .. tostring(copied))
check("atlas_import_reads_it_back", mp.get_room(2) ~= nil, said)
clipboard = nil

if failures > 0 then print(failures .. " FAILURES"); os.exit(1) end
print("ALL PASS")
