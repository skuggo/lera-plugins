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

-- Rooms drawn: each box's faces carry their room in opts.room.
local function boxes()
  local seen, n = {}, 0
  for _, d in ipairs(stubs.drawn("polygon")) do
    if d.opts.room and not seen[d.opts.room] then seen[d.opts.room] = true; n = n + 1 end
  end
  return n
end

cam = view.camera()
cam.pitch = view.TILT   -- the 3D view: every floor
stubs.clear()
view.draw(rect, "Town", nil, cam, { current = 1 })
-- Rooms 1, 2, 3, 4 are on the main map; 5 is inside the Inn.
check("drawing_an_area_emits_one_box_per_room", boxes() == 4, boxes())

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
check("hidden_links_draw_dashed", dashed ~= nil)
check("a_links_command_is_not_shown_unless_pointed_at", not push_label)
stubs.clear()
view.draw(rect, "Town", nil, cam, { current = 1, hover = 2 })
local pointed_label = false
for _, d in ipairs(stubs.drawn("label")) do
  if d.text == "push wall" then pointed_label = true end
end
check("pointing_at_its_room_shows_the_command", pointed_label)
stubs.clear()
view.draw(rect, "Town", nil, cam, { current = 1 })
check("last_boots_links_draw_faded", faded ~= nil)

local inn_text, home = false, false
for _, d in ipairs(stubs.drawn("label")) do
  if d.text:find("Inn", 1, true) then inn_text = true end
  if d.text:find("home", 1, true) then home = true end
end
local diamond = false
for _, d in ipairs(stubs.drawn("polygon")) do
  if not d.opts.room and #d.pts == 8 and d.opts.color.r == 240 then diamond = true end
end
check("a_submap_shows_as_a_small_diamond", diamond)
check("no_submap_name_on_the_map", not inn_text)
-- Waypoint rooms are coloured, not labelled: the market (waypoint "home")
-- gets the waypoint colour on its lid, and no "*home" label is drawn.
local wp_coloured = false
for _, d in ipairs(stubs.drawn("polygon")) do
  if d.opts.room == 2 and d.opts.face == "top" and d.opts.color.r == 70 then wp_coloured = true end
end
check("waypoint_rooms_are_coloured", wp_coloured)
check("waypoints_are_not_labelled_on_the_map", not home)

local named, hover_named, stairs = false, false, false
stubs.clear()
view.draw(rect, "Town", nil, cam, { current = 1, hover = 2 })
for _, d in ipairs(stubs.drawn("label")) do
  if d.text == "Square" then named = true end
  if d.text == "Market" then hover_named = true end
  if d.text == "^" then stairs = true end
end
check("the_room_you_stand_in_is_not_named_on_the_map", not named)
check("the_room_under_the_pointer_is_named", hover_named)
stubs.clear()
view.draw(rect, "Town", nil, cam, { current = 1, hover = 1 })
for _, d in ipairs(stubs.drawn("label")) do
  if d.text == "^" then stairs = true end
end
check("pointing_at_a_room_with_stairs_marks_them", stairs)
local last_box, first_label = 0, math.huge
for i, d in ipairs(stubs.drawn()) do
  if d.kind == "polygon" and d.opts.room then last_box = i end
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
check("solo_floor_draws_only_that_floor", boxes() == 1)

-- Inside the inn: only the inn's room.
stubs.clear()
local inn = layout.build("Town").rooms[5].submap
view.draw(rect, "Town", inn, view.camera(), { current = 5 })
check("a_submap_draws_its_own_rooms", boxes() == 1)

-- Rooms are 3D boxes: from above only the lid shows; tilted and turned,
-- the lid and two sides, the lid brightest.
local function faces_of(room)
  local out = {}
  for _, d in ipairs(stubs.drawn("polygon")) do
    if d.opts.room == room then out[#out + 1] = d end
  end
  return out
end
local function light(d) return d.opts.color.r + d.opts.color.g + d.opts.color.b end
stubs.clear()
local above = view.camera()
above.pitch = 0
view.draw(rect, "Town", nil, above, { current = 1 })
check("from_above_a_box_shows_its_lid", #faces_of(2) == 1)
stubs.clear()
local turned = view.camera()
turned.yaw, turned.pitch = 0.6, 0.9
view.draw(rect, "Town", nil, turned, { current = 1 })
local f2 = faces_of(2)
local brightest = f2[1]
for _, d in ipairs(f2) do if light(d) > light(brightest) then brightest = d end end
check("turned_a_box_shows_its_lid_and_two_sides", #f2 == 3, #f2)
check("the_lid_is_the_brightest_face", brightest.opts.face == "top",
  brightest.opts.face)
-- Seen from below (tumbled over), the floor of the box shows, not the lid.
stubs.clear()
local below = view.camera()
below.pitch = math.pi
view.draw(rect, "Town", nil, below, { current = 1 })
local fb = faces_of(2)
check("from_below_the_box_shows_its_floor", #fb == 1 and fb[1].opts.face == "bottom",
  #fb .. " " .. tostring(fb[1] and fb[1].opts.face))

-- Less clutter: an exit to a room never visited is a short faint stub, not
-- an empty box; zoomed out, stair marks and waypoint names wait for the
-- pointer.
stubs.clear()
view.draw(rect, "Town", nil, (function() local c = view.camera(); c.pitch = view.TILT; return c end)(), { current = 1 })
local ghost_n = false
for _, d in ipairs(stubs.drawn("polygon")) do
  if d.opts.unwalked == "2:n" then ghost_n = true end
end
check("unvisited_exits_lead_to_a_ghost_box", ghost_n and boxes() == 4, boxes())
stubs.clear()
local far = view.camera()
far.zoom = 2
far.pitch = view.TILT   -- 3D: marks wait for the pointer
view.draw(rect, "Town", nil, far, { current = 1 })
local marks = 0
for _, d in ipairs(stubs.drawn("label")) do
  if d.text == "^" or d.text:find("home", 1, true) then marks = marks + 1 end
end
check("zoomed_out_marks_wait_for_the_pointer", marks == 0, marks)

-- A compass in the corner turns with the map: N, E and U (up) arms.
stubs.clear()
local spun = view.camera()
spun.yaw, spun.pitch = 0, 0
view.draw(rect, "Town", nil, spun, { current = 1 })
local arms = {}
for _, d in ipairs(stubs.drawn("label")) do
  if d.text == "N" or d.text == "E" or d.text == "U" then arms[d.text] = d end
end
check("the_compass_shows_n_e_and_up", arms.N and arms.E and arms.U)
-- From straight above, north points up the screen and east to the right.
local cx, cy = view.compass_centre()
check("from_above_north_is_up_and_east_is_right", arms.N and arms.E
  and arms.N.y < cy and math.abs(arms.N.x - cx) < 1.5 and arms.E.x > cx,
  arms.N and (arms.N.x .. "," .. arms.N.y .. " c " .. cx .. "," .. cy))

-- Lera keeps at most 63 bytes of one label, so a longer line is drawn as
-- pieces side by side: every piece fits and together they are the line.
stubs.clear()
local long = string.rep("Skuggis Pickled Herring Packing Facility, ", 3) .. "\u{00e5}\u{00e4}\u{00f6} end"
view.draw_label(rect, 2, 4, long, { color = "x" })
local pieces, joined, ok_x, at = stubs.drawn("label"), "", true, 2
for _, d in ipairs(pieces) do
  if d.x ~= at or d.y ~= 4 or #d.text > 63 then ok_x = false end
  joined = joined .. d.text
  at = at + #d.text:gsub("[\128-\191]", "")
end
check("a_long_label_is_drawn_whole_in_pieces", #pieces > 1 and joined == long and ok_x,
  #pieces .. " pieces")

-- Unwalked compass exits: a line out to a ghost box with a "?" in it, in
-- their own colour, not counted as a room. The market's n leads to room 9
-- (never visited) and its listed s was never taken.
rooms[2].exits = { "w", "n", "s", "enter" }
cam = view.camera()
cam.pitch = view.TILT   -- the 3D view: every floor
stubs.clear()
view.draw(rect, "Town", nil, cam, { current = 1 })
local ghosts, qmarks = {}, 0
for _, d in ipairs(stubs.drawn("polygon")) do
  if d.opts.unwalked then ghosts[d.opts.unwalked] = true end
end
for _, d in ipairs(stubs.drawn("label")) do if d.text == "?" then qmarks = qmarks + 1 end end
check("unwalked_exits_draw_ghost_boxes_with_a_question_mark",
  ghosts["2:n"] and ghosts["2:s"] and not ghosts["2:enter"] and qmarks == 2, qmarks)
check("ghost_boxes_are_not_rooms", boxes() == 4, boxes())
local gx, gy = view.project(cam, 0 + 1, 1, 0)   -- the market sits at (1, 0): s is (1, 1)
local ghost_hit = view.pick(gx, gy)
check("a_ghost_box_can_be_clicked", type(ghost_hit) == "table" and ghost_hit.explore
  and ghost_hit.explore.room == 2 and ghost_hit.explore.dir == "s")
rooms[2].exits = {}

-- Inside a submap its entrance shows the way in: an arrow and label naming
-- the command and the room it is entered from; clicking it goes there.
stubs.clear()
view.draw(rect, "Town", "Inn", view.camera(), { current = 1 })
local way_in
for _, d in ipairs(stubs.drawn("label")) do
  if d.text:find("enter", 1, true) and d.text:find("Square", 1, true) then way_in = d end
end
check("a_submap_names_its_way_in", way_in ~= nil)
local up_hit = way_in and view.pick(way_in.x + 2, way_in.y)
check("clicking_the_way_in_leads_out", type(up_hit) == "table" and up_hit.up
  and up_hit.up.room == 1 and up_hit.up.submap == nil)

-- The Top view (the default) shows only your floor; 3D shows them all.
local flat = view.camera()
stubs.clear()
view.draw(rect, "Town", nil, flat, { current = 1 })
check("the_top_view_shows_only_your_floor", boxes() == 3, boxes())
flat.floor = 1
stubs.clear()
view.draw(rect, "Town", nil, flat, { current = 1 })
check("on_the_floor_above_only_the_hall_shows", boxes() == 1, boxes())
local tilted = view.camera()
tilted.pitch = view.TILT
stubs.clear()
view.draw(rect, "Town", nil, tilted, { current = 1 })
check("the_3d_view_shows_every_floor", boxes() == 4, boxes())

-- In the Top view a room with stairs to another floor always shows ^ / v.
local flat2 = view.camera()
stubs.clear()
view.draw(rect, "Town", nil, flat2, { current = 2 })
local square_up = false
for _, d in ipairs(stubs.drawn("label")) do if d.text == "^" then square_up = true end end
check("the_top_view_marks_stairs_without_pointing", square_up)

-- A magic link into a room deep in a submap (not its entrance) shows as a
-- purple arrow stub on the room it starts from: "touch rune" from the hall
-- upstairs into the inn's loft. Pointing names the command, a click is
-- {jump = room}. The square's plain "enter" into the inn's entrance keeps
-- its diamond and gets no stub.
rooms[6] = { id = 6, name = "Inn Loft", area = "Town", connections = { w = 5 }, exits = {} }
town.rooms[6] = true
rooms[5].connections.e = 6
local old_links3 = links[3]
links[3] = { { to = 4, command = "jump", kind = "hidden", usable = false },
  { to = 6, command = "touch rune", kind = "special", usable = true } }
local c3 = view.camera()
c3.pitch = view.TILT
stubs.clear()
view.draw(rect, "Town", nil, c3, { current = 1 })
local stub_to, stub_from_square = {}, false
for _, d in ipairs(stubs.drawn("line")) do
  if d.opts.jump then stub_to[d.opts.jump] = true end
end
check("a_jump_into_a_submaps_inner_room_draws_a_stub", stub_to[6] == true)
check("an_entrance_with_a_diamond_gets_no_stub", stub_to[5] == nil)
local named = false
stubs.clear()
view.draw(rect, "Town", nil, c3, { current = 1, hover = 3 })
for _, d in ipairs(stubs.drawn("label")) do if d.text:find("touch rune", 1, true) then named = true end end
check("pointing_at_the_room_names_the_jump", named)
local tip
for _, d in ipairs(stubs.drawn("line")) do if d.opts.jump == 6 then tip = d end end
local jump_hit = tip and view.pick(tip.x1, tip.y1)
check("clicking_the_stub_picks_the_jump", type(jump_hit) == "table" and jump_hit.jump == 6)
rooms[6], town.rooms[6], rooms[5].connections.e = nil, nil, nil
links[3] = old_links3

-- A one-way exit (a slide north of the square leads back down to it, but
-- the square has no way up to it) gets an arrowhead pointing the way it
-- goes; a two-way pair (square and market) has none.
rooms[7] = { id = 7, name = "Slide", area = "Town", connections = { s = 1 }, exits = { "s" } }
town.rooms[7] = true
rooms[1].connections.n = nil
local c4 = view.camera()
c4.pitch = view.TILT
stubs.clear()
view.draw(rect, "Town", nil, c4, { current = 1 })
local heads, two_way_head = 0, false
for _, d in ipairs(stubs.drawn("polygon")) do
  if d.opts.oneway then heads = heads + 1 end
end
for _, d in ipairs(stubs.drawn("line")) do
  if d.opts.oneway and d.opts.oneway ~= "7:1" then two_way_head = true end
end
check("a_one_way_exit_has_an_arrowhead", heads == 1, heads)
check("a_two_way_pair_has_none", not two_way_head)
rooms[7], town.rooms[7] = nil, nil

-- A room whose exits changed since it was mapped: a red "!" beside it, and
-- a click on the "!" asks what to reset.
fake.mismatches = function() return { [2] = { area = "Town", what = "gone: n" } } end
local c5 = view.camera()
c5.w, c5.h, c5.zoom = 40, 20, 6
stubs.clear()
view.draw(rect, "Town", nil, c5, { current = 1 })
local bang = nil
for _, d in ipairs(stubs.drawn("label")) do
  if d.text == "!" then bang = d end
end
check("a_changed_room_has_a_bang", bang ~= nil)
check("the_bang_is_red", bang and bang.opts.color and bang.opts.color.r > 200 and bang.opts.color.g < 100)
local bang_hit = bang and view.pick(bang.x, bang.y)
check("clicking_the_bang_asks_about_room_2", type(bang_hit) == "table" and bang_hit.changed == 2,
  tostring(bang_hit))
fake.mismatches = nil
stubs.clear()
view.draw(rect, "Town", nil, c5, { current = 1 })
local any = false
for _, d in ipairs(stubs.drawn("label")) do if d.text == "!" then any = true end end
check("no_mismatches_no_bang", not any)

-- A conditional link (an exit there only some of the time) draws dashed in
-- its own colour.
links[1] = { { to = 4, command = "north", kind = "conditional", usable = true } }
layout.forget("Town")
stubs.clear()
view.draw(rect, "Town", nil, cam, { current = 1 })
local cond = false
for _, d in ipairs(stubs.drawn("line")) do
  local c = d.opts.color
  if d.opts.dash and d.opts.dash > 0 and c and c.r == 235 and c.g == 200 and c.b == 90 then cond = true end
end
check("conditional_links_draw_dashed_in_their_colour", cond)
links[1] = nil
layout.forget("Town")

-- A slope ("upnortheast") is a stair too: the Top view marks it.
do
  local hill = { name = "Hill", rooms = {}, mode = "fixed", submaps = {} }
  areas.Hill = hill
  rooms[60] = { id = 60, name = "Foot", area = "Hill", connections = { upnortheast = 61 }, exits = {} }
  rooms[61] = { id = 61, name = "Brow", area = "Hill", connections = { downsouthwest = 60 }, exits = {} }
  hill.rooms[60], hill.rooms[61] = true, true
  stubs.clear()
  view.draw(rect, "Hill", nil, view.camera(), { current = 60 })
  local up = false
  for _, d in ipairs(stubs.drawn("label")) do if d.text == "^" then up = true end end
  check("a_slope_up_is_marked_as_stairs", up)
end

-- A link that would cross more than six cells is a short stub at each end
-- until you point at one of them; then the whole line shows.
do
  local road = { name = "Long Road", rooms = {}, mode = "fixed", submaps = {} }
  areas["Long Road"] = road
  for i = 0, 9 do
    local conn = {}
    if i > 0 then conn.w = 900 + i - 1 end
    if i < 9 then conn.e = 900 + i + 1 end
    rooms[900 + i] = { id = 900 + i, name = "Road " .. i, area = "Long Road", connections = conn, exits = {} }
    road.rooms[900 + i] = true
  end
  links[900] = { { to = 909, command = "teleport", kind = "special", usable = true } }
  local cam9 = view.camera()
  cam9.zoom = 2
  local function spans(hover)
    stubs.clear()
    view.draw(rect, "Long Road", nil, cam9, { current = 905, hover = hover })
    local l9 = layout.build("Long Road")
    local ax, ay = view.project(cam9, l9.rooms[900].x, l9.rooms[900].y, l9.rooms[900].z)
    local bx, by = view.project(cam9, l9.rooms[909].x, l9.rooms[909].y, l9.rooms[909].z)
    local full = false
    for _, d in ipairs(stubs.drawn("line")) do
      local ends = { { d.x0, d.y0 }, { d.x1, d.y1 } }
      local hit_a, hit_b = false, false
      for _, e in ipairs(ends) do
        if e[1] and math.abs(e[1] - ax) < 0.01 and math.abs(e[2] - ay) < 0.01 then hit_a = true end
        if e[1] and math.abs(e[1] - bx) < 0.01 and math.abs(e[2] - by) < 0.01 then hit_b = true end
      end
      if hit_a and hit_b then full = true end
    end
    return full
  end
  check("a_far_link_is_a_stub_until_pointed_at", spans(nil) == false)
  check("pointing_at_its_end_shows_the_whole_line", spans(900) == true)
  links[900] = nil
end

-- A transport link (board, wait, get off) draws dashed in its own colour.
do
  local tl = { name = "Rail Town", rooms = {}, mode = "fixed", submaps = {} }
  areas["Rail Town"] = tl
  rooms[950] = { id = 950, name = "Platform A", area = "Rail Town", connections = { e = 951 }, exits = {} }
  rooms[951] = { id = 951, name = "Platform B", area = "Rail Town", connections = { w = 950 }, exits = {} }
  tl.rooms[950], tl.rooms[951] = true, true
  links[950] = { { to = 951, command = "ride the tram", kind = "transport", usable = true } }
  stubs.clear()
  view.draw(rect, "Rail Town", nil, view.camera(), { current = 950 })
  local dashed = false
  for _, d in ipairs(stubs.drawn("line")) do
    if d.opts and d.opts.dash and d.opts.dash > 0 and d.opts.color and view.colour_of_kind
      and d.opts.color == view.colour_of_kind("transport") then dashed = true end
  end
  check("a_transport_draws_dashed_in_its_colour", dashed)
  links[950] = nil
end

-- Shops, pubs and guild rooms: the box takes the kind's colour and its
-- letter sits inside the box, with any stairs mark, not beside it.
do
  fake.shipped_kind = function(id) return ({ [1] = "guild", [2] = "shop" })[id] end
  cam.zoom = 6
  stubs.clear()
  view.draw(rect, "Town", nil, cam, { current = 4, hover = 1 })
  local lid = {}
  for _, d in ipairs(stubs.drawn("polygon")) do
    if d.opts.face == "top" and d.opts.room then lid[d.opts.room] = d end
  end
  local function inside(id, text)
    local b = lid[id]
    if not b then return false end
    local lo, hi, ylo, yhi = math.huge, -math.huge, math.huge, -math.huge
    for i = 1, #b.pts, 2 do
      lo, hi = math.min(lo, b.pts[i]), math.max(hi, b.pts[i])
      ylo, yhi = math.min(ylo, b.pts[i + 1]), math.max(yhi, b.pts[i + 1])
    end
    -- Centred on the box: the text's middle (its top-left plus half its
    -- size) within a quarter cell of the box's middle.
    local mx, my = (lo + hi) / 2, (ylo + yhi) / 2
    for _, d in ipairs(stubs.drawn("label")) do
      if d.text == text and math.abs(d.x + #text / 2 - mx) <= 0.25
          and math.abs(d.y + 0.5 - my) <= 0.25 then
        return true
      end
    end
    return false
  end
  check("a_shop_box_is_coloured_as_a_shop", lid[2] and lid[2].opts.color.g == 160
    and lid[2].opts.color.r == 80, lid[2] and lid[2].opts.color.r)
  check("a_guild_box_is_coloured_as_a_guild", lid[1] and lid[1].opts.color.r == 175,
    lid[1] and lid[1].opts.color.r)
  check("the_shop_letter_is_inside_its_box", inside(2, "$"))
  check("kind_and_stairs_share_the_box", inside(1, "G^"))
  check("an_ordinary_room_keeps_its_colour", lid[3] and lid[3].opts.color.r == 96)
  fake.shipped_kind = nil
end

-- A room on this map filed under another name (the game calls the area
-- one thing, the shipped map another) is no border; a room of another
-- area off this map is.
do
  -- An exit into another area names it (in the legend, "A Old Town").
  local function named()
    local n = 0
    for _, d in ipairs(stubs.drawn("label")) do
      if tostring(d.text):find("Old Town", 1, true) then n = n + 1 end
    end
    return n
  end
  cam.zoom = 2
  stubs.clear()
  view.draw(rect, "Town", nil, cam, { current = 1 })
  local before = named()
  rooms[6] = { id = 6, name = "Annex", area = "Old Town", connections = { n = 2 }, exits = {} }
  town.rooms[6] = true
  rooms[2].connections.s = 6
  cam.zoom = 2
  stubs.clear()
  view.draw(rect, "Town", nil, cam, { current = 1 })
  check("a_room_on_this_map_under_another_name_is_no_border", named() == before,
    named() .. " vs " .. before)
  town.rooms[6] = nil
  stubs.clear()
  view.draw(rect, "Town", nil, cam, { current = 1 })
  check("a_room_of_another_area_still_is", named() > before, named() .. " vs " .. before)
  rooms[2].connections.s = nil
  rooms[6] = nil
end

-- An exit into another area takes a free cell for its letter: never the
-- cell of a box already on the map.
do
  local blocked = { ["1,0"] = true, ["1,-1"] = true }
  local free = function(dx, dy) return not blocked[dx .. "," .. dy] end
  local st = view.free_step({ 1, 0 }, free)
  check("a_blocked_exit_letter_moves_to_a_free_cell", not blocked[st[1] .. "," .. st[2]]
    and st[1] == 1 and st[2] == 1, st[1] .. "," .. st[2])
  st = view.free_step({ 0, -1 }, free)
  check("a_free_exit_cell_is_kept", st[1] == 0 and st[2] == -1)
  st = view.free_step({ 1, 0 }, function() return false end)
  check("with_no_free_cell_the_letter_takes_a_half_step", st[1] == 0.5 and st[2] == 0)
end

-- An area letter sits just past the end of its line, whichever way the
-- line runs, so it is never drawn on the line itself.
do
  local ok = true
  for _, d in ipairs({ { 4, 0 }, { -4, 0 }, { 0, 2 }, { 0, -2 }, { 3, 2 }, { -3, -2 } }) do
    local ex, ey = 10 + d[1], 10 + d[2]
    local lx, ly = view.beyond(10, 10, ex, ey)
    -- Further from the start than the line's end, along the same way.
    local along = (lx - ex) * d[1] + (ly - ey) * 2 * d[2] * 2
    if along <= 0 then ok = false end
  end
  check("a_letter_sits_past_its_line_end_every_way", ok)
end

-- A shop with stairs both ways: "^v" fills the box, the colour says shop.
do
  room(11, "Cellar", { up = 1 })
  rooms[1].connections.down = 11
  fake.shipped_kind = function(id) return id == 1 and "shop" or nil end
  cam = view.camera()
  cam.zoom = 6
  stubs.clear()
  view.draw(rect, "Town", nil, cam, { current = 4, hover = 1 })
  local both, overfull = false, false
  for _, d in ipairs(stubs.drawn("label")) do
    if d.text == "^v" then both = true end
    if d.text == "$^v" then overfull = true end
  end
  check("both_stairs_show_without_the_kind_letter", both and not overfull)
  fake.shipped_kind = nil
  rooms[1].connections.down = nil
  rooms[11], town.rooms[11] = nil, nil
end

-- Nothing of the map is written over the legend.
do
  rooms[6] = { id = 6, name = "Annex", area = "Old Town", connections = { n = 2 }, exits = {} }
  rooms[2].connections.s = 6
  cam = view.camera()
  cam.zoom = 6
  local small = ui.rect(0, 0, 24, 12)
  cam.w, cam.h = 24, 12
  stubs.clear()
  view.draw(small, "Town", nil, cam, { current = 1, hover = 2 })
  -- Pan so the pointed room's name falls where the legend is drawn.
  local name
  for _, d in ipairs(stubs.drawn("label")) do
    if d.text == "Market" then name = d end
  end
  cam.pan_x = cam.pan_x - (20 - (name.x + 3)) / cam.zoom
  cam.pan_y = cam.pan_y - (1 - name.y) / (cam.zoom * 0.5)
  stubs.clear()
  view.draw(small, "Town", nil, cam, { current = 1, hover = 2 })
  local box
  for _, d in ipairs(stubs.drawn("polygon")) do
    if d.opts.legend then box = d end
  end
  local x0, y0, x1, y1 = box and box.pts[1], box and box.pts[2], box and box.pts[3], box and box.pts[6]
  local under = 0
  for _, d in ipairs(stubs.drawn("label")) do
    local lx1 = d.x + #tostring(d.text)
    local legend_line = tostring(d.text):find("Old Town", 1, true)
    if box and not legend_line and lx1 > x0 and d.x < x1 and d.y + 1 > y0 and d.y < y1 then
      under = under + 1
    end
  end
  check("the_legend_is_drawn", box ~= nil)
  check("no_map_label_lies_on_the_legend", under == 0, under)
  rooms[2].connections.s = nil
  rooms[6] = nil
end

-- With a map generation the view keeps what it worked out between frames
-- (which ghosts, which lines); a change to the map moves the generation on
-- and the next frame shows it.
do
  local gen = 1
  fake.generation = function() return gen end
  local zoomed = view.camera()
  local origin = layout.build("Town").rooms[1]
  zoomed.pan_x, zoomed.pan_y, zoomed.floor = origin.x, origin.y, origin.z
  zoomed.zoom = 20
  view.draw(rect, "Town", nil, zoomed)
  check("entire_zoomed_face_is_selectable", view.pick(25, 12) == 1)
  check("outside_zoomed_face_is_clear", view.pick(27, 10) ~= 1)
  local sort, sorts = table.sort, 0
  table.sort = function(list, cmp)
    if list[1] and type(list[1]) == "table" and list[1].depth then sorts = sorts + 1 end
    return sort(list, cmp)
  end
  zoomed.pan_x = zoomed.pan_x + 0.1
  view.draw(rect, "Town", nil, zoomed)
  check("pan_reuses_depth_order", sorts == 0)
  zoomed.yaw = 0.3
  view.draw(rect, "Town", nil, zoomed)
  table.sort = sort
  check("rotation_rebuilds_depth_order", sorts == 1)
  local saved = rooms[2].exits
  rooms[2].exits = { "w", "n" }
  local function ghost_set()
    stubs.clear()
    local c = view.camera()
    c.pitch = view.TILT
    view.draw(rect, "Town", nil, c, { current = 1 })
    local g = {}
    for _, d in ipairs(stubs.drawn("polygon")) do
      if d.opts.unwalked then g[d.opts.unwalked] = true end
    end
    return g
  end
  local first = ghost_set()
  check("a_cached_frame_draws_the_same", first["2:n"] and not first["2:s"])
  check("a_second_frame_reuses_the_plan", ghost_set()["2:n"] == true)
  rooms[2].exits = { "w", "n", "s" }
  gen = gen + 1
  local after = ghost_set()
  check("a_new_generation_shows_a_map_change", after["2:s"] == true)
  rooms[2].exits = saved
  fake.generation = nil
end

if failures > 0 then print(failures .. " FAILURES"); os.exit(1) end
print("ALL PASS")
