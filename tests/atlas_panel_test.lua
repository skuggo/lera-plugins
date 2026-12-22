-- atlas plugin panel: fallback, follow, camera input, submaps (Task 8).
package.path = "3scapes/atlas/?.lua;3scapes/?.lua;generic/?.lua;" .. package.path

local failures = 0
local function check(name, ok, detail)
  print("CASE " .. name .. ": " .. (ok and "PASS" or ("FAIL" .. (detail and (" - " .. tostring(detail)) or ""))))
  if not ok then failures = failures + 1 end
end

local stubs = dofile("tests/atlas_stubs.lua")
lera = { time = function() return 1000 end }

local rooms, areas = {}, {}
local current = 1
local fake_mapper = {
  get_room = function(id) return rooms[id] end,
  get_area = function(name) return areas[name] end,
  links = function() return {} end,
  current_room = function() return rooms[current] end,
  list_waypoints = function() return {} end,
}
local town = { name = "Town", rooms = {}, mode = "fixed", submaps = {} }
areas.Town = town
local function room(id, name, conn)
  rooms[id] = { id = id, name = name, area = "Town", connections = conn or {}, exits = {} }
  town.rooms[id] = true
end
room(1, "Square", { e = 2, enter = 3 })
room(2, "Market", { w = 1 })
room(3, "Inn", { out = 1 })

local sent = {}
mud = { send = function(c) sent[#sent + 1] = c end }
local fake_speedwalk = { place_rooms = function() return { bank = 2 } end }
local text_map_drawn = 0
local fake_mapview = { render = function() text_map_drawn = text_map_drawn + 1 end }
local binds = {}
bind = { add = function(spec, fn) binds[spec] = fn; return #binds + 1 end, remove = function() end }
plugin = { get = function(name)
  if name == "mapper" then return fake_mapper end
  if name == "mapview" then return fake_mapview end
  if name == "speedwalk" then return fake_speedwalk end
end }
local real_require = require
require = function(name)
  if name == "command" then
    return { register = function() return 1 end, unregister = function() return true end }
  end
  return real_require(name)
end

-- A terminal: no vector drawing, so the text map draws instead.
ui = stubs.ui({ vectors = false })
ui.dirty = function() end
local atlas = require("init")
atlas.on_load()
-- These cases are about submaps: keep interiors as submaps, not on the map.
require("atlas_settings").set("interiors", false)
-- The layout cases below click at fixed spots of a map that fills the pane;
-- the details strip (tested at the end) is off for them.
require("atlas_settings").set("details", false)
local rect = ui.rect(0, 0, 42, 22)
atlas.render(rect, {})
check("a_terminal_without_vectors_falls_back_to_the_text_map", text_map_drawn == 1)

ui = stubs.ui()
ui.dirty = function() end
atlas.render(rect, {})
local panel_rooms = {}
for _, d in ipairs(stubs.drawn("polygon")) do if d.opts.room then panel_rooms[d.opts.room] = true end end
local panel_n = 0
for _ in pairs(panel_rooms) do panel_n = panel_n + 1 end
check("the_panel_draws_the_current_area", panel_n == 2 and text_map_drawn == 1, panel_n)
local area, sub = atlas.showing()
check("it_follows_the_area_you_stand_in", area == "Town" and sub == nil)

-- Hovering names the room under the pointer.
stubs.clear()
atlas.render(rect, {})
local market = nil
for _, d in ipairs(stubs.drawn("polygon")) do market = d end
atlas.on_pointer({ kind = "move", x = 0, y = 0, fx = 21.5 + 6, fy = 11.5 })
check("hover_picks_a_room", atlas.hovered() == 2, tostring(atlas.hovered()))

-- Drag to rotate, wheel to zoom.
local cam = atlas.camera()
do
  local clicked, previous = 0, atlas.on_room_click
  atlas.on_room_click = function() clicked = clicked + 1 end
  local start = cam.yaw
  atlas.on_pointer({ kind = "down", button = "left", fx = 17, fy = 11 })
  for i = 1, 16 do
    atlas.on_pointer({ kind = "move", fx = 17 + i / 4, fy = 11 })
  end
  atlas.render(rect, {})
  atlas.on_pointer({ kind = "up", button = "left", fx = 21, fy = 11 })
  check("slow_rotation_does_not_start_travel", clicked == 0 and cam.yaw ~= start)
  atlas.on_pointer({ kind = "down", button = "left", fx = 21, fy = 11 })
  atlas.on_pointer({ kind = "up", button = "left", fx = 21, fy = 11 })
  check("click_after_drag_still_works", clicked == 1)
  atlas.on_room_click, cam.yaw = previous, start
end
local yaw, zoom = cam.yaw, cam.zoom
atlas.on_pointer({ kind = "down", button = "left", x = 10, y = 5, fx = 10.5, fy = 5.5 })
atlas.on_pointer({ kind = "move", button = "left", x = 14, y = 5, fx = 14.5, fy = 5.5 })
atlas.on_pointer({ kind = "up", button = "left", x = 14, y = 5, fx = 14.5, fy = 5.5 })
check("dragging_turns_the_map", cam.yaw ~= yaw)
atlas.on_wheel({ x = 10, y = 5, lines = -1 })
check("the_wheel_zooms_in", cam.zoom > zoom)
cam.pitch = 0.4   -- tilted, so Alt-T has something to undo
local pitch = cam.pitch
binds["alt-t"]()
check("alt_t_gives_the_top_view", cam.pitch == 0 and cam.yaw == 0 and pitch ~= 0)
binds["alt-pageup"]()
check("alt_pageup_moves_up_a_floor", cam.floor == 1)
binds["alt-pagedown"]()
binds["alt-f"]()
check("alt_f_shows_one_floor", cam.solo == true)
binds["alt-f"]()

-- Shift + drag moves the map instead of turning it.
local pan_x, pan_y, yaw2 = cam.pan_x, cam.pan_y, cam.yaw
ui.pointer_mods = function() return true, false, false end
atlas.on_pointer({ kind = "down", button = "left", x = 10, y = 5, fx = 10.5, fy = 5.5 })
atlas.on_pointer({ kind = "move", button = "left", x = 14, y = 7, fx = 14.5, fy = 7.5 })
atlas.on_pointer({ kind = "up", button = "left", x = 14, y = 7, fx = 14.5, fy = 7.5 })
ui.pointer_mods = nil
check("shift_drag_moves_the_map", (cam.pan_x ~= pan_x or cam.pan_y ~= pan_y) and cam.yaw == yaw2)

-- The map tumbles all the way round: no stop at the side view.
atlas.on_pointer({ kind = "down", button = "left", x = 10, y = 2, fx = 10.5, fy = 2.5 })
atlas.on_pointer({ kind = "move", button = "left", x = 10, y = 40, fx = 10.5, fy = 40.5 })
atlas.on_pointer({ kind = "up", button = "left", x = 10, y = 40, fx = 10.5, fy = 40.5 })
check("dragging_tumbles_past_the_side_view", cam.pitch > 1.6, cam.pitch)

-- The drawn view glides to the camera rather than jumping.
binds["alt-t"]()
atlas.render(rect, {})
local before = atlas.shown_camera().yaw
atlas.on_pointer({ kind = "down", button = "left", x = 10, y = 5, fx = 10.5, fy = 5.5 })
atlas.on_pointer({ kind = "move", button = "left", x = 20, y = 5, fx = 20.5, fy = 5.5 })
atlas.on_pointer({ kind = "up", button = "left", x = 20, y = 5, fx = 20.5, fy = 5.5 })
atlas.render(rect, {})
local mid = atlas.shown_camera().yaw
for _ = 1, 60 do atlas.render(rect, {}) end
check("the_view_glides_to_the_camera", mid ~= before and mid ~= cam.yaw
  and math.abs(atlas.shown_camera().yaw - cam.yaw) < 1e-3, before .. " " .. mid .. " " .. cam.yaw)
binds["alt-t"]()
for _ = 1, 60 do atlas.render(rect, {}) end

-- Clicking the inn's marker opens it; the top row leads back.
stubs.clear()
atlas.render(rect, {})
-- The marker is a small diamond beside the square, no text.
local function diamond()
  for _, d in ipairs(stubs.drawn("polygon")) do
    if not d.opts.room and #d.pts == 8 then return d end
  end
end
local marker = diamond()
check("the_inn_has_a_marker", marker ~= nil)
if marker then
  -- Its centre, in pane cells: inner rect + border.
  local mx, my = marker.pts[1] + 1, marker.pts[4] + 1
  atlas.on_pointer({ kind = "down", button = "left", x = math.floor(mx), y = math.floor(my),
    fx = mx, fy = my })
  atlas.on_pointer({ kind = "up", button = "left", x = math.floor(mx), y = math.floor(my),
    fx = mx, fy = my })
end
area, sub = atlas.showing()
check("clicking_a_marker_opens_the_submap", sub == "Inn", tostring(sub))
check("the_breadcrumb_names_the_way_back", atlas.breadcrumb() == "Town > Inn")
atlas.on_pointer({ kind = "down", button = "left", x = 5, y = 0, fx = 5.5, fy = 0.5 })
atlas.on_pointer({ kind = "up", button = "left", x = 5, y = 0, fx = 5.5, fy = 0.5 })
area, sub = atlas.showing()
check("the_top_row_leads_back", sub == nil)

-- Walking into the inn follows you in; pinning stops following.
current = 3
atlas.render(rect, {})
area, sub = atlas.showing()
check("the_panel_follows_you_into_a_submap", sub == "Inn")
atlas.pin("Town", nil)
atlas.render(rect, {})
atlas.render(rect, {})
area, sub = atlas.showing()
check("a_pinned_map_stays_while_you_stand_still", sub == nil and atlas.is_pinned())
-- Moving on lets the map follow you again.
current = 1
atlas.render(rect, {})
current = 3
atlas.render(rect, {})
area, sub = atlas.showing()
check("moving_lets_the_map_follow_you_again", sub == "Inn" and not atlas.is_pinned())

-- Pinned speedwalk places show on the map; clicking a room walks there.
atlas.unpin()
current = 1
stubs.clear()
atlas.render(rect, {})
-- The market is the place .bank: its room is coloured as a place.
local place_coloured = false
for _, d in ipairs(stubs.drawn("polygon")) do
  if d.opts.room == 2 and d.opts.face == "top" and d.opts.color.r == 150 then place_coloured = true end
end
check("pinned_places_show_on_the_map", place_coloured)
local view = require("atlas_view")
local cam2 = atlas.shown_camera()   -- screen positions come from the drawn view
local px, py = view.project(cam2, 1, 0, 0)
local real_print = print
print = function() end
atlas.on_pointer({ kind = "down", button = "left", x = 0, y = 0, fx = px + 1, fy = py + 1 })
atlas.on_pointer({ kind = "up", button = "left", x = 0, y = 0, fx = px + 1, fy = py + 1 })
print = real_print
check("clicking_a_room_walks_there", sent[1] == "e", tostring(sent[1]))

-- Following you, the view centres on the room you stand in.
atlas.unpin()
current = 2
atlas.render(rect, {})
local lay = require("atlas_layout").build("Town").rooms[2]
check("following_centres_on_your_room", cam.pan_x == lay.x and cam.pan_y == lay.y,
  cam.pan_x .. "," .. cam.pan_y .. " vs " .. lay.x .. "," .. lay.y)
-- Opening an area centres on it.
atlas.pin("Town", nil)
local sum_x, n = 0, 0
for _, r in pairs(require("atlas_layout").build("Town").rooms) do
  if r.submap == nil then sum_x, n = sum_x + r.x, n + 1 end
end
check("opening_an_area_centres_on_it", math.abs(cam.pan_x - sum_x / n) < 1e-9, cam.pan_x)
current = 1

-- [Top] and [3D] on the top border give the standard views.
cam.yaw, cam.pitch = 2.3, 2.9
atlas.render(rect, {})
local tx = atlas.view_button_x("top")
atlas.on_pointer({ kind = "down", button = "left", x = tx, y = 0, fx = tx + 0.5, fy = 0.5 })
atlas.on_pointer({ kind = "up", button = "left", x = tx, y = 0, fx = tx + 0.5, fy = 0.5 })
check("the_top_button_gives_the_top_view", cam.yaw == 0 and cam.pitch == 0)
cam.yaw, cam.pitch = 2.3, 2.9
local dx = atlas.view_button_x("3d")
atlas.on_pointer({ kind = "down", button = "left", x = dx, y = 0, fx = dx + 0.5, fy = 0.5 })
atlas.on_pointer({ kind = "up", button = "left", x = dx, y = 0, fx = dx + 0.5, fy = 0.5 })
check("the_3d_button_gives_the_standard_view", cam.yaw == 0
  and math.abs(cam.pitch - require("atlas_view").TILT) < 1e-9, cam.pitch)

-- [Settings]: opens the column, a row click changes its setting.
local function tap(fx, fy)
  atlas.on_pointer({ kind = "down", button = "left", x = math.floor(fx), y = math.floor(fy),
    fx = fx, fy = fy })
  atlas.on_pointer({ kind = "up", button = "left", x = math.floor(fx), y = math.floor(fy),
    fx = fx, fy = fy })
end
local wide = ui.rect(0, 0, 90, 30)
atlas.render(wide, {})
local sx = atlas.settings_button_x()
check("there_is_a_settings_button", sx ~= nil)
tap(sx + 0.5, 0.5)
check("the_settings_button_opens_the_column", atlas.settings_open())
local texts = {}
ui.text = function(_, t) texts[#texts + 1] = t end
ui.text_ansi = function(_, t) texts[#texts + 1] = t end
atlas.render(wide, {})
local all = table.concat(texts, "|")
check("the_column_lists_the_settings", all:find("Room names", 1, true) ~= nil)
local settings = require("atlas_settings")
local before = settings.get("names")
tap(90 - 1 - 30 + 2.5, 2.5)   -- row 2: Room names
check("a_row_click_changes_the_setting", settings.get("names") ~= before, settings.get("names"))
tap(sx + 0.5, 0.5)
check("the_settings_button_closes_it", not atlas.settings_open())

-- Room details: the hover box and route preview, a right click, room
-- notes, and the rating answer kept out of the output.
fake_mapper.set_room_note = function(id, t) rooms[id].note = t; return true end
fake_mapper.generation = function() return 1 end
rooms[2].desc = "Stalls and shouting."
current = 1
atlas.focus(2)
local lines, path = atlas.hover_info(rooms[1])
check("hover_info_gives_the_box_and_the_route", lines and lines[1].text == "Market"
  and path and path[1] == 1 and path[#path] == 2, lines and lines[1] and lines[1].text)
local said = atlas.room_details(2)
check("a_right_click_prints_the_rooms_details", said and said:find("Stalls and shouting.", 1, true)
  and said:find("roomnote", 1, true))
atlas.command("roomnote bring coins")
check("roomnote_notes_the_right_clicked_room", rooms[2].note == "bring coins")
check("focus_shows_a_room", atlas.focus(3) and atlas.hovered() == 3 and atlas.is_pinned())
atlas.unpin()
atlas.command("rating")
check("rating_asks_the_game", sent[#sent] == "rating")
check("the_answer_is_kept_out_of_the_output", atlas.on_line("AREA RATING -> Easy as Pie") == nil)
check("other_lines_go_through_while_asking", atlas.on_line("Bob says: hi") == "Bob says: hi")

town.display = "Old Town"
atlas.unpin()
atlas.pin("Town", nil)
check("the_title_uses_your_own_name_for_the_area", atlas.breadcrumb() == "Old Town",
  atlas.breadcrumb())
town.display = nil
atlas.unpin()

-- Repairs: the commands hand the right room to mapper's repairs.
local calls = {}
fake_mapper.forget_room = function(id) calls[#calls + 1] = "forget " .. id; return true end
fake_mapper.move_rooms = function(ids, area) calls[#calls + 1] = "move " .. #ids .. " " .. area; return #ids end
fake_mapper.room_group = function(id) return { 1, 2, 3 } end
fake_mapper.forget_exit = function(id, dir) calls[#calls + 1] = "exit " .. id .. " " .. dir; return true end
fake_mapper.undo = function() calls[#calls + 1] = "undo"; return "forget room Inn" end
require("atlas_settings").add_backup("2026-11-30", 1, { rooms = {} })
fake_mapper.restore_data = function(data, what) calls[#calls + 1] = what; return true end
fake_mapper.checkpoint = function() end
fake_mapper.clear_hand = function(a) calls[#calls + 1] = "hand " .. a; return true end
atlas.room_details(3)
said = atlas.command("room forget")
check("room_forget_takes_the_right_clicked_room", calls[#calls] == "forget 3"
  and said:find("forgot Inn", 1, true))
atlas.room_details(2)
atlas.command("room move Old Town group")
check("room_move_group_moves_the_group", calls[#calls] == "move 3 Old Town")
atlas.command("room move Back Alley")
check("room_move_moves_one_room", calls[#calls] == "move 1 Back Alley")
atlas.command("room exit north forget")
check("room_exit_forget", calls[#calls] == "exit 2 north")
check("undo_says_what_it_undid", atlas.command("undo") == "[atlas] undid: forget room Inn")
check("backups_lists_the_days", atlas.command("backups"):find("2026-11-30", 1, true) ~= nil)
atlas.command("restore 2026-11-30")
check("restore_hands_mapper_the_days_copy", calls[#calls] == "restore 2026-11-30")
atlas.pin("Town", nil)
check("relayout_lays_out_afresh", atlas.command("relayout"):find("laid out afresh", 1, true) ~= nil)
check("routes_reports_what_it_would_make", (atlas.command("routes") or ""):find("route", 1, true) ~= nil,
  atlas.command("routes"))
atlas.command("relayout hand")
check("relayout_hand_clears_hand_edits", calls[#calls] == "hand Town")
check("check_says_when_all_is_well", atlas.command("check"):find("no problems", 1, true) ~= nil,
  atlas.command("check"))
atlas.unpin()

-- The details strip: the room under the pointer, else where you stand; the
-- pointer over the strip keeps it; a room's submaps are listed, clickable.
require("atlas_settings").set("details", true)
atlas.unpin()
current = 1
rooms[1].desc = "The town square, wide and busy."
local strip = {}
ui = stubs.ui()
ui.dirty = function() end
ui.text = function() end
local big = ui.rect(0, 0, 60, 30)
atlas.render(big, {})
-- Point at nothing (an empty corner of the map).
atlas.on_pointer({ kind = "move", x = 0, y = 0, fx = 58, fy = 2.5 })
stubs.clear()
atlas.render(big, {})
for _, d in ipairs(stubs.drawn("label")) do strip[#strip + 1] = d.text end
local all_strip = table.concat(strip, "|")
check("with_nothing_pointed_at_the_strip_shows_where_you_stand",
  all_strip:find("Square  -  Town", 1, true) ~= nil and all_strip:find("you are here", 1, true)
  and all_strip:find("The town square, wide and busy.", 1, true), all_strip)
check("no_floating_box_covers_the_map", (function()
  -- Only rooms and the small submap diamonds are filled.
  for _, d in ipairs(stubs.drawn("polygon")) do
    if not d.opts.room and #d.pts ~= 8 then return false end
  end
  return true end)())
check("the_inn_has_no_text_on_the_map", all_strip:find("[Inn]", 1, true) == nil)
-- Point at the square: its submap (the inn) is listed in the strip.
atlas.focus(1)
atlas.unpin()
stubs.clear()
atlas.render(big, {})
local inside
for _, d in ipairs(stubs.drawn("label")) do if d.text == "> Inn" then inside = d end end
check("the_strip_lists_the_rooms_submaps", inside ~= nil)
-- Moving down onto the strip keeps the room; clicking the name opens it.
local strip_row_y = inside and (inside.rect.y + inside.y + 0.5) or 0
atlas.on_pointer({ kind = "move", x = 0, y = 0, fx = 5, fy = strip_row_y })
check("the_pointer_over_the_strip_keeps_the_room", atlas.hovered() == 1)
if inside then
  local fx = inside.rect.x + inside.x + 1.5
  atlas.on_pointer({ kind = "down", button = "left", x = 0, y = 0, fx = fx, fy = strip_row_y })
  atlas.on_pointer({ kind = "up", button = "left", x = 0, y = 0, fx = fx, fy = strip_row_y })
end
local _, sub_now = atlas.showing()
check("clicking_a_submap_in_the_strip_opens_it", sub_now == "Inn", tostring(sub_now))
atlas.focus(2)
atlas.unpin()
stubs.clear()
atlas.render(big, {})
local marked_line = false
for _, d in ipairs(stubs.drawn("label")) do
  if d.text == "Marked: place .bank" then marked_line = true end
end
check("pointing_at_a_place_names_it_in_the_strip", marked_line)

-- The title's path is clickable: each part shows that level.
local texts_drawn = {}
ui.text = function(r, t) texts_drawn[#texts_drawn + 1] = { rect = r, text = t } end
rooms[3].connections.trapdoor = 4
rooms[4] = { id = 4, name = "Cellar", area = "Town", connections = { out = 3 }, exits = {} }
town.rooms[4] = true
fake_mapper.generation = function() return 2 end   -- the map changed
current = 1
atlas.pin("Town", "Cellar")
stubs.clear()
atlas.render(big, {})
local title
for _, d in ipairs(texts_drawn) do
  if d.text:find("Town > Inn > Cellar", 1, true) then title = d end
end
check("the_title_shows_the_whole_path", title ~= nil)
if title then
  local col = title.rect.x + title.text:find("Inn", 1, true) - 1 + 0.5
  atlas.on_pointer({ kind = "down", button = "left", x = 0, y = 0, fx = col, fy = 0.5 })
  atlas.on_pointer({ kind = "up", button = "left", x = 0, y = 0, fx = col, fy = 0.5 })
end
local _, crumb_sub = atlas.showing()
check("clicking_a_part_of_the_path_shows_that_level", crumb_sub == "Inn", tostring(crumb_sub))

-- The strip lists exits never taken that are not compass steps; clicking
-- one sends it.
rooms[1].exits = { "e", "enter", "shop" }
current = 1
atlas.focus(1)   -- point at the square
stubs.clear()
atlas.render(big, {})
local shop
for _, d in ipairs(stubs.drawn("label")) do if d.text == "> shop" then shop = d end end
check("the_strip_lists_unwalked_special_exits", shop ~= nil)
sent = {}
mud.send = function(c) sent[#sent + 1] = c end
if shop then
  local fx, fy = shop.rect.x + shop.x + 1.5, shop.rect.y + shop.y + 0.5
  atlas.on_pointer({ kind = "move", x = 0, y = 0, fx = fx, fy = fy })
  atlas.on_pointer({ kind = "down", button = "left", x = 0, y = 0, fx = fx, fy = fy })
  atlas.on_pointer({ kind = "up", button = "left", x = 0, y = 0, fx = fx, fy = fy })
end
check("clicking_an_unwalked_exit_sends_it", sent[#sent] == "shop", tostring(sent[#sent]))
rooms[1].exits = {}

-- The daily backup goes into the atlas's own store (no file access).
fake_mapper.save_data = function() return { rooms = { ["1"] = { name = "Square" } } } end
local settings_mod = require("atlas_settings")
local before_n = #settings_mod.backups()
atlas.maybe_backup()
local newest = settings_mod.backups()[1]
check("a_days_first_move_keeps_a_backup", newest and newest.data.rooms["1"].name == "Square"
  and newest.day == os.date("%Y-%m-%d", lera.time()))
atlas.maybe_backup()
check("only_one_a_day", #settings_mod.backups() == math.min(before_n + 1, settings_mod.BACKUPS_KEPT))

-- [Areas] on the top border opens the area list (the library popup), to
-- show a map of somewhere you are not.
do
  local opened = nil
  package.loaded["wm"] = { popup = {
    open = function(_, opts) opened = opts and opts.title end,
    is_open = function() return opened ~= nil end,
    close = function() opened = nil end,
  } }
  atlas.render(ui.rect(0, 0, 90, 30), {})
  local ax = atlas.areas_button_x()
  check("there_is_an_areas_button", ax ~= nil and ax < atlas.settings_button_x())
  tap(ax + 0.5, 0.5)
  check("the_areas_button_opens_the_area_list", opened == "Atlas library", opened)
  package.loaded["wm"] = nil
end

if failures > 0 then print(failures .. " FAILURES"); os.exit(1) end
print("ALL PASS")
