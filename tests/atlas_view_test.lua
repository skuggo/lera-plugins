-- atlas view: the 3D map drawn with ui.line / ui.polygon / ui.label (Task 8).
package.path = "3scapes/atlas/?.lua;3scapes/?.lua;generic/?.lua;" .. package.path

local failures = 0
local function check(name, ok, detail)
  print("CASE " .. name .. ": " .. (ok and "PASS" or ("FAIL" .. (detail and (" - " .. tostring(detail)) or ""))))
  if not ok then failures = failures + 1 end
end

local stubs = dofile("tests/atlas_stubs.lua")
ui = stubs.ui()
lera = { time = function() return 1000 end }

-- A fake mapper: a square, a hall above it, a hidden door, an inn interior.
local rooms, areas, links = {}, {}, {}
local current = 1
local fake = {
  get_room = function(id) return rooms[id] end,
  get_area = function(name) return areas[name] end,
  links = function(id) return links[id] or {} end,
  current_room = function() return rooms[current] end,
  list_waypoints = function() return { { name = "home", room_id = 2 } } end,
}
local town = { name = "Town", rooms = {}, mode = "fixed", submaps = {} }
areas.Town = town
local function room(id, name, conn)
  rooms[id] = { id = id, name = name, area = "Town", connections = conn or {}, exits = {} }
  town.rooms[id] = true
end
room(1, "Square", { e = 2, up = 3, enter = 5 })
room(2, "Market", { w = 1, n = 9 })   -- 9 is seen through the exit, never visited
room(3, "Hall", { down = 1 })
room(4, "Vault", {})
room(5, "Inn", { out = 1 })
links[2] = { { to = 4, command = "push wall", kind = "hidden", usable = true } }
links[3] = { { to = 4, command = "jump", kind = "hidden", usable = false } }

local layout = require("atlas_layout")
layout.set_source(fake)
local view = require("atlas_view")
view.set_source(fake)

local rect = ui.rect(0, 0, 40, 20)
local cam = view.camera()
cam.w, cam.h = 40, 20
local px, py = view.project(cam, 0, 0, 0)
check("projection_of_the_origin_is_the_panel_centre", px == 20 and py == 10, px .. "," .. py)
cam.yaw = 1.0
cam.pitch = 0.7
local qx, qy = view.project(cam, 0, 0, 0)
check("the_origin_stays_centred_when_turned", math.abs(qx - 20) < 1e-9 and math.abs(qy - 10) < 1e-9)
local _, _, d0 = view.project(cam, 0, 0, 0)
local _, _, d1 = view.project(cam, 0, 0, 1)
check("a_higher_floor_is_nearer_the_viewer", d1 > d0)

cam = view.camera()
stubs.clear()
view.draw(rect, "Town", nil, cam, { current = 1 })
-- Rooms 1, 2, 3, 4 are on the main map; 5 is inside the Inn.
check("drawing_an_area_emits_one_box_per_room", #stubs.drawn("polygon") == 4,
  #stubs.drawn("polygon"))

local dashed, push_label, faded = nil, false, nil
for _, d in ipairs(stubs.drawn("line")) do
  if d.opts.dash and d.opts.dash > 0 then
    if not dashed then dashed = d end
    if d.opts.color and d.opts.color.a and d.opts.color.a < 128 then faded = d end
  end
end
for _, d in ipairs(stubs.drawn("label")) do
  if d.text == "push wall" then push_label = true end
end
check("hidden_links_draw_dashed_with_their_command", dashed ~= nil and push_label)
check("last_boots_links_draw_faded", faded ~= nil)

local inn_marker, home = false, false
for _, d in ipairs(stubs.drawn("label")) do
  if d.text:find("Inn", 1, true) then inn_marker = true end
  if d.text:find("home", 1, true) then home = true end
end
check("a_submap_shows_as_a_labelled_marker", inn_marker)
check("waypoints_are_labelled", home)

local named, hover_named, stairs = false, false, false
stubs.clear()
view.draw(rect, "Town", nil, cam, { current = 1, hover = 2 })
for _, d in ipairs(stubs.drawn("label")) do
  if d.text == "Square" then named = true end
  if d.text == "Market" then hover_named = true end
  if d.text == "^" then stairs = true end
end
check("the_room_you_stand_in_is_named", named)
check("the_room_under_the_pointer_is_named", hover_named)
check("a_room_with_stairs_up_is_marked", stairs)
local last_box, first_label = 0, math.huge
for i, d in ipairs(stubs.drawn()) do
  if d.kind == "polygon" then last_box = i end
  if d.kind == "label" and i < first_label then first_label = i end
end
check("labels_draw_over_every_box", first_label > last_box, first_label .. " " .. last_box)

-- Room 2 sits one step east of the origin: pick at its projected centre.
local rx, ry = view.project(cam, 1, 0, 0)
check("pick_returns_the_room_under_the_pointer", view.pick(rx, ry) == 2, tostring(view.pick(rx, ry)))
check("pick_far_from_anything_is_nil", view.pick(rx + 15, ry + 8) == nil)

cam.solo, cam.floor = true, 1
stubs.clear()
view.draw(rect, "Town", nil, cam, { current = 1 })
check("solo_floor_draws_only_that_floor", #stubs.drawn("polygon") == 1)

-- Inside the inn: only the inn's room.
stubs.clear()
local inn = layout.build("Town").rooms[5].submap
view.draw(rect, "Town", inn, view.camera(), { current = 5 })
check("a_submap_draws_its_own_rooms", #stubs.drawn("polygon") == 1)

-- Rooms are full squares facing you, whatever the angle: as wide in
-- pixels as they are tall (a cell is twice as tall as wide).
stubs.clear()
local turned = view.camera()
turned.yaw, turned.pitch = 1.0, 0.9
view.draw(rect, "Town", nil, turned, { current = 1 })
local sq = stubs.drawn("polygon")[1]
local xs, ys = {}, {}
for i = 1, #sq.pts, 2 do xs[#xs + 1] = sq.pts[i]; ys[#ys + 1] = sq.pts[i + 1] end
local w = math.max(unpack(xs)) - math.min(unpack(xs))
local h = math.max(unpack(ys)) - math.min(unpack(ys))
check("a_room_is_a_square_facing_you", #sq.pts == 8 and w > 0 and math.abs(h - w * 0.5) < 1e-9
  and sq.pts[1] == sq.pts[7] and sq.pts[2] == sq.pts[4], w .. "x" .. h)

if failures > 0 then print(failures .. " FAILURES"); os.exit(1) end
print("ALL PASS")
