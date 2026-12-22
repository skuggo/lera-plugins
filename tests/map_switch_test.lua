-- map_switch: one map pane showing mapview's map or the atlas, switched
-- by a button on its bottom border; the choice is kept, and the atlas
-- gives way while its own popup is open.
package.path = "3scapes/?.lua;" .. package.path

local failures = 0
local function check(name, ok, detail)
  print("CASE " .. name .. ": " .. (ok and "PASS" or ("FAIL" .. (detail and (" - " .. tostring(detail)) or ""))))
  if not ok then failures = failures + 1 end
end

local drawn, texts = nil, {}
local saved = nil
store = { load = function() end, get = function() return saved end,
  set = function(d) saved = d end, save = function() end }
ui = {
  rect = function(x, y, w, h) return { x = x, y = y, w = w, h = h } end,
  text = function(r, t) texts[#texts + 1] = { x = r.x, y = r.y, t = t } end,
  dirty = function() end,
}
local popup = false
local fake_atlas = {
  render = function() drawn = "atlas" end,
  on_pointer = function() return "atlas got it" end,
  is_open = function() return popup end,
}
local fake_mapview = {
  render = function() drawn = "mapview" end,
  on_pointer = function() return "mapview got it" end,
}
local have_atlas = true
plugin = { get = function(name)
  if name == "atlas" then return have_atlas and fake_atlas or nil end
  if name == "mapview" then return fake_mapview end
end }
package.loaded["command"] = { register = function() return 1 end, unregister = function() end }

local sw = require("map_switch")
sw.on_load()
local rect = { x = 0, y = 0, w = 40, h = 12 }

local function draw() texts = {}; sw.pane.render(rect, {}) end
local function last_text() return texts[#texts] and texts[#texts].t end

draw()
check("it_starts_on_the_normal_map", drawn == "mapview" and sw.title() == "Map")
check("with_a_switch_to_the_atlas_on_the_bottom_border", last_text() == "[Atlas]"
  and texts[#texts].y == 11)
local bx = texts[#texts].x
-- A click on the switch.
sw.pane.on_pointer({ kind = "down", button = "left", x = bx + 1, y = 11 })
sw.pane.on_pointer({ kind = "up", button = "left", x = bx + 1, y = 11 })
draw()
check("a_click_shows_the_atlas", drawn == "atlas" and sw.title() == "Atlas")
check("and_offers_the_way_back", last_text() == "[Map]")
check("the_choice_is_saved", saved and saved.mode == "atlas")
check("other_clicks_go_to_the_atlas",
  sw.pane.on_pointer({ kind = "down", button = "left", x = 5, y = 5 }) == "atlas got it")

-- The atlas open in its popup: the pane shows the normal map meanwhile.
popup = true
draw()
check("the_open_popup_takes_the_atlas", drawn == "mapview")
check("clicks_then_go_to_mapview",
  sw.pane.on_pointer({ kind = "down", button = "left", x = 5, y = 5 }) == "mapview got it")
popup = false
draw()
check("closing_it_brings_the_atlas_back", drawn == "atlas")

-- Kept across a reload.
package.loaded["map_switch"] = nil
sw = require("map_switch")
sw.on_load()
draw()
check("a_reload_keeps_the_atlas", drawn == "atlas")

-- No atlas loaded: the normal map, and no switch.
have_atlas = false
draw()
check("without_the_atlas_the_normal_map_shows", drawn == "mapview")
check("and_no_switch_is_drawn", #texts == 0)

if failures > 0 then print(failures .. " FAILURES"); os.exit(1) end
print("ALL PASS")
