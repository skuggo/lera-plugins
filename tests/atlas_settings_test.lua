-- atlas settings: room-name modes, area borders and colours, neighbour
-- boxes, display toggles, saved in the plugin store; the [Settings] panel.
package.path = "3scapes/atlas/?.lua;3scapes/?.lua;generic/?.lua;" .. package.path

local failures = 0
local function check(name, ok, detail)
  print("CASE " .. name .. ": " .. (ok and "PASS" or ("FAIL" .. (detail and (" - " .. tostring(detail)) or ""))))
  if not ok then failures = failures + 1 end
end

local stubs = dofile("tests/atlas_stubs.lua")
ui = stubs.ui()
lera = { time = function() return 1000 end }

-- A plugin store that keeps what was saved.
local saved = nil
store = {
  load = function() return true end,
  get = function() return saved and saved.data or {} end,
  set = function(d) saved = { data = d }; return true end,
  save = function() return true end,
}

-- ---- the settings module -------------------------------------------------
local settings = require("atlas_settings")
settings.load()
check("names_default_to_current_and_hovered", settings.get("names") == "hover")
check("borders_default_on", settings.get("borders") == true)
check("interiors_default_on_the_map", settings.get("interiors") == true)
check("neighbours_setting_is_gone", settings.get("neighbours") == nil)
settings.cycle("names")
check("names_cycle_to_all", settings.get("names") == "all")
settings.cycle("names")
check("names_cycle_to_off", settings.get("names") == "off")
settings.cycle("names")
check("names_cycle_back_to_hover", settings.get("names") == "hover")
settings.toggle("stairs")
check("a_toggle_flips", settings.get("stairs") == false)
check("toggles_are_saved", saved and saved.data.settings and saved.data.settings.stairs == false)
settings.toggle("stairs")

local a1, a2 = settings.colour_for("Pinnacle"), settings.colour_for("Pinnacle")
check("an_area_colour_is_stable", a1.r == a2.r and a1.g == a2.g and a1.b == a2.b)
local seen, distinct = {}, 0
for _, name in ipairs({ "Pinnacle", "Forest", "Chaos", "Science", "Shame", "Warfields" }) do
  local c = settings.colour_for(name)
  local k = c.r .. "," .. c.g .. "," .. c.b
  if not seen[k] then distinct = distinct + 1; seen[k] = true end
end
check("areas_mostly_get_different_colours", distinct >= 4, distinct)
check("a_colour_by_name_is_set", settings.set_colour("Forest", "red"))
local red = settings.colour_for("Forest")
check("the_set_colour_is_used", red.r > 180 and red.g < 120, red.r .. "," .. red.g)
check("set_colours_are_saved", saved.data.colours and saved.data.colours.Forest ~= nil)
check("a_hex_colour_is_set", settings.set_colour("Shame", "#10a0f0")
  and settings.colour_for("Shame").b == 240)
check("an_unknown_colour_is_refused", not settings.set_colour("Shame", "plaid"))
local before = settings.colour_for("Chaos")
settings.next_colour("Chaos")
local after = settings.colour_for("Chaos")
check("next_colour_changes_it", before.r ~= after.r or before.g ~= after.g or before.b ~= after.b)
settings.set_colour("Chaos", nil)
check("clearing_a_colour_returns_to_its_own", settings.colour_for("Chaos").r == before.r)

-- Reloading reads what was saved.
package.loaded.atlas_settings = nil
settings = require("atlas_settings")
settings.load()
check("saved_colours_survive_a_reload", settings.colour_for("Forest").r == red.r)

-- ---- the view with settings ---------------------------------------------
local rooms, areas = {}, {}
local fake = {
  get_room = function(id) return rooms[id] end,
  get_area = function(name) return areas[name] end,
  links = function() return {} end,
  list_waypoints = function() return { { name = "home", room_id = 2 } } end,
}
local function room(id, name, area, conn)
  areas[area] = areas[area] or { name = area, rooms = {}, mode = "fixed", submaps = {} }
  rooms[id] = { id = id, name = name, area = area, connections = conn or {}, exits = {} }
  areas[area].rooms[id] = true
end
room(1, "Square", "Town", { e = 2, up = 3 })
room(2, "Gate", "Town", { w = 1, n = 9 })
room(3, "Hall", "Town", { down = 1 })
room(9, "Edge of the Wood", "Forest", { s = 2 })

local layout = require("atlas_layout")
layout.set_source(fake)
local view = require("atlas_view")
view.set_source(fake)
view.set_settings(settings)

local rect = ui.rect(0, 0, 60, 30)
local cam = view.camera()
cam.pitch = view.TILT   -- 3D: the Hall upstairs shows too
cam.zoom = 8

local function labels()
  local out = {}
  for _, d in ipairs(stubs.drawn("label")) do out[#out + 1] = d.text end
  return table.concat(out, "|")
end
local function draw(opts)
  stubs.clear()
  view.draw(rect, "Town", nil, cam, opts or { current = 1 })
end

settings.set("names", "hover")
draw()
check("hover_mode_names_nothing_unpointed", not labels():find("Square", 1, true)
  and not labels():find("Gate", 1, true))
draw({ current = 1, hover = 1 })
check("hover_mode_names_the_pointed_room", labels():find("Square", 1, true)
  and not labels():find("Gate", 1, true))
settings.set("names", "all")
draw()
check("all_mode_names_every_room_when_zoomed_in", labels():find("Gate", 1, true)
  and labels():find("Hall", 1, true))
cam.zoom = 2
draw()
check("all_mode_waits_for_the_pointer_zoomed_out", not labels():find("Gate", 1, true))
cam.zoom = 8
settings.set("names", "off")
draw()
check("off_mode_names_nothing", not labels():find("Square", 1, true))
settings.set("names", "hover")

-- Borders: Gate's north exit leads into the Forest.
draw()
local forest = settings.colour_for("Forest")
local function same(c, d) return c and d and c.r == d.r and c.g == d.g and c.b == d.b end
local stub = nil
for _, d in ipairs(stubs.drawn("line")) do
  if same(d.opts.color, forest) then stub = d end
end
check("an_exit_into_another_area_is_drawn_in_its_colour", stub ~= nil)
check("the_border_names_the_next_area", labels():find("Forest", 1, true) ~= nil, labels())
local town_c = settings.colour_for("Town")
local rim = 0
for _, d in ipairs(stubs.drawn("line")) do
  if same(d.opts.color, town_c) then rim = rim + 1 end
end
check("a_border_room_is_outlined_in_its_area_colour", rim >= 4, rim)
local boxes = 0
for _, d in ipairs(stubs.drawn("polygon")) do
  if d.opts.room == 9 then boxes = boxes + 1 end
end
check("one_area_at_a_time_no_rooms_of_the_next", boxes == 0, boxes)

-- Clicking the area's name opens it.
local name_at = nil
for _, d in ipairs(stubs.drawn("label")) do
  if d.text:find("Forest", 1, true) then name_at = d end
end
local hit = name_at and view.pick(name_at.x + 1, name_at.y)
check("clicking_the_name_picks_its_area", type(hit) == "table" and hit.area == "Forest",
  type(hit) == "table" and hit.area or tostring(hit))

settings.set("borders", false)
draw()
check("borders_off_hides_the_area_name", not labels():find("Forest", 1, true))
settings.set("borders", true)

-- Waypoint rooms are coloured; the setting turns the colour off.
local function lid_red(id)
  for _, d in ipairs(stubs.drawn("polygon")) do
    if d.opts.room == id and d.opts.face == "top" then return d.opts.color.r end
  end
end
settings.set("waypoints", false)
draw()
check("waypoints_off_draws_the_room_plain", lid_red(2) == 96, lid_red(2))
settings.set("waypoints", true)
draw()
check("waypoints_on_colours_the_room", lid_red(2) == 70, lid_red(2))
check("waypoint_names_are_never_labelled", not labels():find("*home", 1, true))
settings.set("stairs", false)
draw()
check("stairs_off_hides_stair_marks", not labels():find("^", 1, true))
settings.set("stairs", true)

-- ---- the settings panel -------------------------------------------------
local panel = require("atlas_settings_panel")
local rows = panel.rows({ "Town", "Forest" })
local texts = {}
for _, r in ipairs(rows) do texts[#texts + 1] = r.text end
local joined = table.concat(texts, "|")
check("the_panel_lists_each_setting", joined:find("Room names", 1, true)
  and joined:find("Area borders", 1, true) and joined:find("Waypoints", 1, true))
check("the_panel_lists_the_areas_shown", joined:find("Town", 1, true)
  and joined:find("Forest", 1, true))
local names_row = nil
for i, r in ipairs(rows) do if r.text:find("Room names", 1, true) then names_row = i end end
panel.click(rows, names_row)
check("clicking_a_row_changes_its_setting", settings.get("names") == "all")
local forest_row = nil
for i, r in ipairs(rows) do if r.area == "Forest" then forest_row = i end end
local fb = settings.colour_for("Forest")
panel.click(rows, forest_row)
local fa = settings.colour_for("Forest")
check("clicking_an_area_row_changes_its_colour", not same(fa, fb))

do
  local listed = false
  for _, r in ipairs(require("atlas_settings_panel").rows({})) do
    if r.key == "interiors" then listed = true end
  end
  check("interiors_can_be_toggled_in_the_panel", listed)
end

-- A neighbouring area is named once on a floor, however many exits lead
-- there; its colour markup never shows.
do
  rooms[2].connections.e = 20
  room(20, "Road", "Town", { w = 2, e = 21 })
  room(21, "Road", "Town", { w = 20, e = 22 })
  room(22, "Road", "Town", { w = 21, e = 23 })
  room(23, "Road", "Town", { w = 22, e = 24 })
  room(24, "Far Gate", "Town", { w = 23, n = 25, s = 26 })
  room(25, "Deep Wood", "Forest", { s = 24 })
  room(26, "Shop", "@hired:Grocery Store@", { n = 24 })
  layout.forget("Town")
  cam.zoom = 3
  settings.set("legend", false)
  draw()
  local forests, raw, clean = 0, false, false
  for _, d in ipairs(stubs.drawn("label")) do
    if d.text == "Forest" then forests = forests + 1 end
    if d.text:find("@", 1, true) then raw = true end
    if d.text == "Grocery Store" then clean = true end
  end
  check("a_neighbour_is_named_once_a_floor", forests == 1, forests)
  check("colour_markup_is_not_shown", not raw and clean)
  -- The legend (default): a letter in the area's colour at each exit, and
  -- the names once, in a legend in the map's corner.
  settings.set("legend", true)
  draw()
  local forest_c = settings.colour_for("Forest")
  local letter, legend_line, bare = 0, nil, false
  for _, d in ipairs(stubs.drawn("label")) do
    if #d.text == 1 and d.text:match("%u") and d.opts and same(d.opts.color, forest_c) then
      letter = letter + 1
    end
    if d.text:match("^%u Forest$") then legend_line = d end
    if d.text == "Forest" then bare = true end
  end
  check("legend_is_on_by_default", settings.get("legend") == true)
  check("each_exit_gets_its_areas_letter", letter == 2, letter)
  check("the_legend_names_the_letter", legend_line ~= nil and not bare)
  local hit = legend_line and view.pick(legend_line.x + 2, legend_line.y)
  check("clicking_a_legend_line_picks_its_area", type(hit) == "table" and hit.area == "Forest")
  -- The legend sits on a solid backdrop drawn after every room box, so no
  -- box shows through it; the wheel over it scrolls it.
  local polys = stubs.drawn("polygon")
  local back_at, last_box = nil, 0
  for i, d in ipairs(polys) do
    if d.opts and d.opts.legend then back_at = i end
    if d.opts and d.opts.room then last_box = i end
  end
  check("the_legend_has_a_backdrop_over_the_boxes", back_at ~= nil and back_at > last_box,
    tostring(back_at) .. " " .. last_box)
  check("the_pointer_over_a_legend_line_is_over_the_legend",
    legend_line ~= nil and view.over_legend(legend_line.x + 1, legend_line.y))
  check("the_map_centre_is_not_the_legend", not view.over_legend(1, rect.h - 1))
  view.scroll_legend(5)
  draw()
  local first
  for _, d in ipairs(stubs.drawn("label")) do
    if d.text:match("^%u ") and d.y == 1 then first = d.text end
  end
  check("the_legend_scrolls_no_further_than_its_last_line", first ~= nil, first)
  view.scroll_legend(-5)
end

-- Routes made by '/atlas routes make' are kept in the store.
do
  settings.set_autoroutes({ { hub = "magic", name = "elf_wood", room = 2, path = "e", back = "w" } })
  settings.load()
  local kept = settings.autoroutes()
  check("made_routes_survive_a_reload", #kept == 1 and kept[1].name == "elf_wood" and kept[1].back == "w")
end

if failures > 0 then
  print("FAILED: " .. failures)
  os.exit(1)
end
print("ALL PASS")
