-- atlas layout: rooms placed per area from directions, submaps (Task 7).
package.path = "3scapes/atlas/?.lua;" .. package.path

local failures = 0
local function check(name, ok, detail)
  print("CASE " .. name .. ": " .. (ok and "PASS" or ("FAIL" .. (detail and (" - " .. tostring(detail)) or ""))))
  if not ok then failures = failures + 1 end
end

-- A fake mapper: rooms with connections, areas, learned links.
local rooms, areas, links = {}, {}, {}
local fake = {
  get_room = function(id) return rooms[id] end,
  get_area = function(name) return areas[name] end,
  links = function(id) return links[id] or {} end,
}
local function area(name, mode)
  areas[name] = { name = name, rooms = {}, mode = mode or "fixed", submaps = {} }
  return areas[name]
end
local function room(a, id, name, conn)
  rooms[id] = { id = id, name = name, area = a.name, connections = conn or {}, exits = {} }
  for dir in pairs(conn or {}) do table.insert(rooms[id].exits, dir) end
  a.rooms[id] = true
end
local function at(l, id) local r = l.rooms[id]; return r and (r.x .. "," .. r.y .. "," .. r.z) end

local layout = require("atlas_layout")
layout.set_source(fake)

-- A cross: centre 1 with n, e, s, w and a ne diagonal.
local town = area("Town")
room(town, 1, "Square", { n = 2, e = 3, s = 4, w = 5, ne = 6 })
room(town, 2, "North St", { s = 1 })
room(town, 3, "East St", { w = 1 })
room(town, 4, "South St", { n = 1 })
room(town, 5, "West St", { e = 1 })
room(town, 6, "Corner", { sw = 1 })
local l = layout.build("Town")
check("exits_place_rooms_one_step_apart", at(l, 1) == "0,0,0" and at(l, 2) == "0,-1,0"
  and at(l, 3) == "1,0,0" and at(l, 4) == "0,1,0" and at(l, 5) == "-1,0,0" and at(l, 6) == "1,-1,0",
  at(l, 6))

-- Up and down are floors.
local tower = area("Tower")
room(tower, 10, "Base", { up = 11 })
room(tower, 11, "Middle", { down = 10, u = 12 })
room(tower, 12, "Top", { d = 11 })
l = layout.build("Tower")
check("up_and_down_change_z", at(l, 10) == "0,0,0" and at(l, 11) == "0,0,1" and at(l, 12) == "0,0,2")

-- A slope ("downsouthwest", "upnortheast") is one compass step and one
-- floor: it stays on the map, no submap.
local slope = area("Slope")
room(slope, 13, "Ledge", { downsouthwest = 14 })
room(slope, 14, "Shelf", { upnortheast = 13 })
l = layout.build("Slope")
check("a_slope_is_a_step_and_a_floor", at(l, 13) == "0,0,0" and at(l, 14) == "-1,1,-1"
  and l.rooms[14].submap == nil, at(l, 14))

-- An "in" into most of the area (a cave system behind its mouth) stays on
-- the main map; a small interior still gets its submap.
local cave = area("Cave")
room(cave, 70, "Mouth", { ["in"] = 71 })
room(cave, 71, "Tunnel", { out = 70, e = 72 })
room(cave, 72, "Tunnel", { w = 71, e = 73 })
room(cave, 73, "Hall", { w = 72 })
l = layout.build("Cave")
check("an_in_into_most_of_the_area_stays_on_the_map", l.rooms[71].submap == nil
  and l.rooms[73].submap == nil, l.rooms[71].submap)

-- A submap whose first room has no name of its own is named by the way in.
local pit = area("Pit")
room(pit, 80, "Ledge", { n = 81, s = 82, e = 83 })
room(pit, 81, "Rim", { s = 80 })
room(pit, 82, "Rim", { n = 80 })
room(pit, 83, "Edge", { w = 80 })
room(pit, 84, "Unknown", {})
links[83] = { { to = 84, command = "jump", kind = "special" } }
l = layout.build("Pit")
check("an_unnamed_submap_is_named_by_the_way_in", l.rooms[84].submap == "via jump",
  l.rooms[84].submap)
links[83] = nil

-- Two rooms that both claim east of 20.
local yard = area("Yard")
room(yard, 20, "Yard", { e = 21, s = 22 })
room(yard, 21, "Shed", { w = 20 })
room(yard, 22, "Path", { ne = 23 })
room(yard, 23, "Well", {})
l = layout.build("Yard")
local well = l.rooms[23]
local long = nil
for _, c in ipairs(l.connectors) do if c.from == 22 and c.to == 23 then long = c end end
check("a_taken_spot_moves_to_the_nearest_free_one", at(l, 21) == "1,0,0" and at(l, 23) ~= "1,0,0"
  and math.max(math.abs(well.x - 1), math.abs(well.y)) == 1 and long and long.long == true,
  at(l, 23))

-- A loop of four easts and three norths that never closes on its start.
local maze = area("Maze")
room(maze, 30, "A", { e = 31 })
room(maze, 31, "B", { n = 32 })
room(maze, 32, "C", { w = 33 })
room(maze, 33, "D", { s = 34 })
room(maze, 34, "E", { s = 35 })
room(maze, 35, "F", { e = 36 })
room(maze, 36, "G", { n = 37 })
room(maze, 37, "H", {})
l = layout.build("Maze")
local seen, overlap = {}, false
for id, r in pairs(l.rooms) do
  local key = (r.submap or "") .. ":" .. r.x .. "," .. r.y .. "," .. r.z
  if seen[key] then overlap = true end
  seen[key] = id
end
check("a_loop_that_does_not_close_never_overlaps", not overlap)

-- Enter leads into a building: its own submap, entrance at its origin.
local street = area("Street")
room(street, 40, "Street", { e = 41, enter = 42 })
room(street, 41, "Lane", { w = 40 })
room(street, 42, "Inn Hall", { out = 40, n = 43 })
room(street, 43, "Inn Bar", { s = 42 })
l = layout.build("Street")
local sub = l.rooms[42].submap
check("enter_starts_an_interior_submap", sub ~= nil and l.rooms[40].submap == nil
  and l.rooms[43].submap == sub and l.submaps[sub].entrance == 42
  and l.submaps[sub].label == "Inn Hall" and at(l, 42) == "0,0,0" and at(l, 43) == "0,-1,0")
-- A special link leads into a submap too.
links[41] = { { to = 44, command = "climb tree", kind = "special", usable = true } }
room(street, 44, "Treehouse", {})
l = layout.build("Street")
check("a_special_link_starts_a_submap", l.rooms[44].submap ~= nil
  and l.rooms[44].submap ~= l.rooms[42].submap)
links[41] = nil
-- So does a gated one (only some may pass: it was a special link first).
links[41] = { { to = 44, command = "enter mirror 1", kind = "gated", usable = true } }
room(street, 44, "Treehouse", { s = 41 })
l = layout.build("Street")
check("a_gated_link_starts_a_submap", l.rooms[44].submap ~= nil
  and l.rooms[44].submap ~= l.rooms[42].submap)
links[41] = nil

-- Hand edits: a submap made by hand outlives a rebuild and beats the rules.
check("make_submap_takes_rooms", layout.make_submap("Town", { 2, 6 }, "Northside") == true)
l = layout.build("Town")
check("a_hand_made_submap_survives_a_rebuild", l.rooms[2].submap == "Northside"
  and l.rooms[6].submap == "Northside" and l.rooms[1].submap == nil
  and l.submaps.Northside.label == "Northside")
layout.move_rooms("Street", { 42, 43 }, nil)
l = layout.build("Street")
check("moving_rooms_to_the_main_map_beats_enter", l.rooms[42].submap == nil
  and l.rooms[43].submap == nil)
layout.make_submap("Town", { 3 }, "Eastside")
layout.merge("Town", "Northside", "Eastside")
l = layout.build("Town")
check("merge_joins_two_submaps", l.rooms[3].submap == "Northside" and l.submaps.Eastside == nil)
local part = layout.split("Town", "Northside", { 6 })
l = layout.build("Town")
check("split_moves_rooms_to_a_new_submap", part and l.rooms[6].submap == part
  and l.rooms[2].submap == "Northside")

-- Grid mode: every room exactly where its steps say, enter included, no
-- moving aside.
local plains = area("Plains", "grid")
room(plains, 50, "P", { e = 51, s = 53 })
room(plains, 51, "P", { s = 52, enter = 54 })
room(plains, 52, "P", {})
room(plains, 53, "P", { e = 52 })
room(plains, 54, "P", {})
l = layout.build("Plains")
check("grid_mode_snaps_to_the_grid", at(l, 52) == "1,1,0" and at(l, 53) == "0,1,0"
  and l.rooms[54].submap == nil and next(l.submaps) == nil)

-- A filled 9 x 9 square; a room north of its centre has nowhere near to go.
local block = area("Block")
for i = 0, 8 do
  for j = 0, 8 do
    local conn = {}
    if i < 8 then conn.e = 100 + (i + 1) * 9 + j end
    if j < 8 then conn.s = 100 + i * 9 + j + 1 end
    room(block, 100 + i * 9 + j, "Cell", conn)
  end
end
rooms[100 + 4 * 9 + 4].connections.n = 300
room(block, 300, "Pocket", {})
l = layout.build("Block")
check("a_room_that_does_not_fit_starts_a_submap", l.rooms[300].submap == "Pocket"
  and at(l, 300) == "0,0,0", at(l, 300))

-- Stability: a new room never moves the rooms already drawn. A fresh
-- layout starts from the lowest id, so a newly seen room 10 west of 50
-- would otherwise shift every room one step.
local walk = area("Walk")
room(walk, 50, "Gate", { e = 51 })
room(walk, 51, "Road", { w = 50 })
local before = layout.build("Walk")
local g50, g51 = at(before, 50), at(before, 51)
room(walk, 10, "Field", { e = 50 })
rooms[50].connections.w = 10
local after = layout.build("Walk")
check("rooms_already_drawn_keep_their_place", at(after, 50) == g50 and at(after, 51) == g51,
  tostring(at(after, 50)) .. " " .. tostring(at(after, 51)))
check("a_new_room_goes_beside_them", at(after, 10) == "-1,0,0", at(after, 10))
check("their_links_are_still_drawn", (function()
  local n = 0
  for _, c in ipairs(after.connectors) do if c.from == 50 or c.to == 50 then n = n + 1 end end
  return n >= 2
end)())

-- The mapper records a link only on the room walked from. A walk east from
-- 71 into 70 (the first room, already known) and on from 72 into 71 leaves
-- 70 knowing nothing of 71: the rooms still sit one step apart, joined
-- by plain links, and a walk south out of 72 into 73 lands south of it.
local tunnel = area("Tunnel")
room(tunnel, 70, "Tunnel end", {})
room(tunnel, 71, "Tunnel", { e = 70 })
room(tunnel, 72, "Damp cavern", { e = 71 })
room(tunnel, 73, "Cavern", { n = 72 })
l = layout.build("Tunnel")
check("links_known_only_one_way_still_place_rooms_side_by_side",
  at(l, 71) == "-1,0,0" and at(l, 72) == "-2,0,0" and at(l, 73) == "-2,1,0",
  tostring(at(l, 71)) .. " " .. tostring(at(l, 72)) .. " " .. tostring(at(l, 73)))
local long_links = 0
for _, c in ipairs(l.connectors) do if c.long then long_links = long_links + 1 end end
check("one_way_links_are_not_long", long_links == 0, long_links)

-- An up that stays on this level: the loft (82) is also reached by walking
-- north from the yard (81), so it sits beside the yard on the same floor;
-- the cellar (83), reached only by down, is a floor below.
local farm = area("Farm")
room(farm, 80, "Farmhouse", { e = 81, u = 82, d = 83 })
room(farm, 81, "Yard", { w = 80, n = 82 })
room(farm, 82, "Loft", { s = 81, d = 80 })
room(farm, 83, "Cellar", { u = 80 })
l = layout.build("Farm")
check("an_up_that_compass_steps_also_reach_stays_on_the_floor", at(l, 82) == "1,-1,0",
  tostring(at(l, 82)))
check("a_down_only_reached_by_stairs_is_a_floor_below", at(l, 83) == "0,0,-1",
  tostring(at(l, 83)))
-- Two ways up from different rooms into one hall: one hall, one floor up.
local keep = area("Keep")
room(keep, 90, "Gate", { e = 91, u = 92 })
room(keep, 91, "Court", { w = 90, u = 92 })
room(keep, 92, "Hall", { d = 90 })
l = layout.build("Keep")
check("two_stairs_into_one_room_place_it_once", at(l, 92) == "0,0,1", tostring(at(l, 92)))

-- Shipped rooms the scan found no exits for (a virtual grid, say) and that
-- nothing leads to stay off the map until walked: a heap of loose boxes
-- would say nothing true.
local grid = area("Plains", "grid")
room(grid, 120, "Walked", { e = 121 })
room(grid, 121, "Shipped east", { w = 120 })
rooms[121].shipped = true
room(grid, 122, "Shipped alone", {})
rooms[122].shipped = true
room(grid, 123, "Walked alone", {})
l = layout.build("Plains")
check("a_lone_shipped_room_is_left_out", l.rooms[122] == nil)
check("a_connected_shipped_room_is_drawn", l.rooms[121] ~= nil)
check("a_lone_walked_room_is_still_drawn", l.rooms[123] ~= nil)
links[124] = { { to = 120, command = "climb", kind = "special" } }
room(grid, 124, "Shipped with a link", {})
rooms[124].shipped = true
layout.forget("Plains")
l = layout.build("Plains")
check("a_shipped_room_with_a_link_is_drawn", l.rooms[124] ~= nil)

-- Conditional links (exits there only some of the time): placed like a step,
-- and no second line when a walked exit already leads there.
local gate = area("Gate")
room(gate, 130, "Gate", { s = 131 })
room(gate, 131, "Road", { n = 130 })
room(gate, 132, "Yard", {})
links[130] = { { to = 132, command = "north", kind = "conditional", usable = true },
  { to = 131, command = "south", kind = "conditional", usable = true } }
l = layout.build("Gate")
check("a_conditional_compass_link_places_a_step", at(l, 132) == "0,-1,0", at(l, 132))
local to_road = 0
for _, c in ipairs(l.connectors) do
  if c.from == 130 and c.to == 131 and c.kind == "conditional" then to_road = to_road + 1 end
end
check("a_conditional_link_beside_a_walked_exit_draws_once", to_road == 0, to_road)
links[130] = nil

-- Interiors on the map: a small submap is drawn beside the room it opens
-- from, its shape kept, touching nothing else.
do
  local inn = area("Lane End")
  room(inn, 400, "Street", { e = 401, enter = 402 })
  room(inn, 401, "Lane", { w = 400 })
  room(inn, 402, "Inn Hall", { out = 400, n = 403 })
  room(inn, 403, "Inn Bar", { s = 402 })
  layout.set_inline(true)
  local li = layout.build("Lane End")
  local hall, bar, street = li.rooms[402], li.rooms[403], li.rooms[400]
  check("an_interior_joins_the_map", hall.submap == nil and bar.submap == nil
    and next(li.submaps) == nil)
  check("its_shape_is_kept", bar.x == hall.x and bar.y == hall.y - 1 and bar.z == hall.z)
  local d = math.max(math.abs(hall.x - street.x), math.abs(hall.y - street.y))
  check("it_sits_near_its_door", d >= 2 and d <= 6, d)
  local cells, clash, touch = {}, false, false
  for id, r in pairs(li.rooms) do
    local k = r.x .. "," .. r.y .. "," .. r.z
    if cells[k] then clash = true end
    cells[k] = id
  end
  for _, id in ipairs({ 402, 403 }) do
    local r = li.rooms[id]
    for dx = -1, 1 do for dy = -1, 1 do
      local other = cells[(r.x + dx) .. "," .. (r.y + dy) .. "," .. r.z]
      if other and other ~= 402 and other ~= 403 then touch = true end
    end end
  end
  check("it_overlaps_and_touches_nothing", not clash and not touch)
  local entry
  for _, c in ipairs(li.connectors) do if c.from == 400 and c.to == 402 then entry = c end end
  check("its_door_link_is_on_the_map", entry and entry.cross == false and entry.long == true)
  -- An interior that also leads out far from its door stays a submap: its
  -- links would cross the map.
  local long_st = area("Long Street")
  room(long_st, 500, "West End", { e = 501, enter = 530 })
  for i = 501, 519 do room(long_st, i, "Street", { w = i - 1, e = i + 1 }) end
  room(long_st, 520, "East End", { w = 519, enter = 531 })
  room(long_st, 530, "Hall", { out = 500, e = 531 })
  room(long_st, 531, "Back Hall", { w = 530, out = 520 })
  local ls = layout.build("Long Street")
  check("an_interior_with_a_far_second_door_stays_a_submap", ls.rooms[530].submap ~= nil,
    ls.rooms[530].submap)
  layout.set_inline(false)
  local plain = layout.build("Lane End")
  check("off_it_is_a_submap_again", plain.rooms[402].submap ~= nil)
  -- The setting can be read each build.
  local want = false
  layout.set_inline(function() return want end)
  check("a_function_setting_is_read_each_build", layout.build("Lane End").rooms[402].submap ~= nil)
  want = true
  check("and_follows_it_when_it_changes", layout.build("Lane End").rooms[402].submap == nil)
  -- A hand-made submap stays one.
  layout.set_inline(true)
  layout.make_submap("Lane End", { 401 }, "Back")
  li = layout.build("Lane End")
  check("a_hand_made_submap_stays", li.rooms[401].submap == "Back")
  layout.set_inline(false)
end

-- A grid area never stacks two rooms on one cell: one whose cell is taken
-- goes to the nearest free one.
do
  local g = area("Clash Grid", "grid")
  room(g, 700, "A", { e = 701, s = 702 })
  room(g, 701, "B", { w = 700, s = 703 })
  room(g, 702, "C", { n = 700, e = 704 })
  room(g, 703, "D", { n = 701 })
  room(g, 704, "E", { w = 702 })
  local lg = layout.build("Clash Grid")
  local cells, stacked = {}, false
  for _, r in pairs(lg.rooms) do
    local k = r.x .. "," .. r.y .. "," .. r.z
    if cells[k] then stacked = true end
    cells[k] = true
  end
  check("a_grid_never_stacks_rooms", not stacked)
end

-- A room with an empty name that does not fit starts a submap with a real
-- name ("" is the main map's key: the two would share cells).
do
  local blk = area("Block2")
  for i = 0, 8 do
    for j = 0, 8 do
      local conn = {}
      if i < 8 then conn.e = 1100 + (i + 1) * 9 + j end
      if j < 8 then conn.s = 1100 + i * 9 + j + 1 end
      room(blk, 1100 + i * 9 + j, "Cell", conn)
    end
  end
  rooms[1100 + 4 * 9 + 4].connections.n = 1300
  room(blk, 1300, "", {})
  local lb = layout.build("Block2")
  check("an_unnamed_room_never_starts_a_submap_called_nothing",
    lb.rooms[1300].submap ~= nil and lb.rooms[1300].submap ~= "", lb.rooms[1300].submap)
end

-- Rooms whose grid place the mudlib gives (shipped grid rooms) sit there,
-- not where their exits would push them.
do
  local ga = area("Lab Grid", "grid")
  room(ga, 1201, "Cell A", { e = 1202 })
  room(ga, 1202, "Cell B", { w = 1201 })
  room(ga, 1203, "Cell C", {})
  local at_of = { [1201] = { x = 0, y = 0, z = 0 }, [1202] = { x = 1, y = 0, z = 0 },
    [1203] = { x = 5, y = 3, z = 1 } }
  fake.grid_at = function(id) return at_of[id] end
  local lg = layout.build("Lab Grid")
  check("a_grid_room_sits_at_its_grid_place", at(lg, 1203) == "5,3,1" and at(lg, 1202) == "1,0,0",
    at(lg, 1203))
  fake.grid_at = nil
end

-- A book entered from the path ('open journal'): its pages turn by named
-- ways that lead back ('page2' on, 'page1' back): one submap, not one per page.
do
  local lib = area("Lib")
  -- The grounds are bigger than the book (a bigger submap is kept on the map).
  room(lib, 400, "Path", { e = 401 })
  room(lib, 401, "Courtyard", { w = 400, e = 402 })
  room(lib, 402, "Gate", { w = 401, e = 403 })
  room(lib, 403, "Lawn", { w = 402 })
  room(lib, 410, "Lore: Page 1", { page2 = 411, withdraw = 400 })
  room(lib, 411, "Lore: Page 2", {})
  room(lib, 412, "Lore: Page 3", {})
  links[400] = { { to = 410, command = "open journal", kind = "special", usable = true } }
  links[411] = { { to = 410, command = "page1", kind = "hidden", usable = true },
    { to = 412, command = "bugfree", kind = "hidden", usable = true } }
  links[412] = { { to = 411, command = "page2", kind = "hidden", usable = true } }
  local b = layout.build("Lib")
  local s1, s2, s3 = b.rooms[410].submap, b.rooms[411].submap, b.rooms[412].submap
  check("a_book_is_one_submap", s1 ~= nil and s1 == s2 and s2 == s3,
    tostring(s1) .. "/" .. tostring(s2) .. "/" .. tostring(s3))
  check("the_way_into_the_book_still_starts_it", b.rooms[400].submap == nil and s1 ~= nil)
end

-- An action that leaves you where you are draws no line.
do
  local spring = area("Spring")
  room(spring, 90, "Fountain", { n = 91 })
  room(spring, 91, "Lane", { s = 90 })
  links[90] = { { to = 90, command = "drink water", kind = "stay" } }
  local sl = layout.build("Spring")
  local self = 0
  for _, c in ipairs(sl.connectors) do if c.from == 90 and c.to == 90 then self = self + 1 end end
  check("a_stay_link_draws_nothing", self == 0 and sl.rooms[90].submap == nil, self)
  links[90] = nil
end

-- Fixed rooms (the Hell cubes): placed where the hook says, in a map of
-- their own, whatever their exits; the way in reaches them as they are.
do
  local pit = area("Pit")
  room(pit, 300, "Gate", { enter = 301 })
  room(pit, 301, "Mist A", { yonder = 302, out = 300 })   -- yonder really leads west
  room(pit, 302, "Mist B", { thisway = 301 })
  layout.set_fixed_hook(function(id)
    if id == 301 then return "Cube", 0, 0, 0, true end
    if id == 302 then return "Cube", -1, 0, 0, false end
    return nil
  end)
  local lp = layout.build("Pit")
  layout.set_fixed_hook(nil)
  check("fixed_rooms_sit_where_the_hook_says", lp.rooms[301].submap == "Cube"
    and at(lp, 301) == "0,0,0" and at(lp, 302) == "-1,0,0" and lp.submaps.Cube.entrance == 301,
    at(lp, 302))
  check("the_rest_is_laid_out_around_them", lp.rooms[300] and lp.rooms[300].submap == nil)
end

-- Places the shipped map gives (a shifting maze, Kyoto): false is the main
-- map, a name a submap of its own; the rest is laid out around them.
do
  local maze = area("Lair")
  room(maze, 900, "Gate", { d = 901 })
  room(maze, 901, "Shimmering chamber", {})
  room(maze, 902, "Shimmering chamber", {})
  room(maze, 903, "Street", {})
  local where = {
    [901] = { "Shimmering chamber", 1, 1 }, [902] = { "Shimmering chamber", 3, 2 },
    [903] = { false, 5, -4 },
  }
  layout.set_fixed_hook(function(id)
    local w = where[id]
    if w then return w[1], w[2], w[3], 0 end
  end)
  local lp = layout.build("Lair")
  local a, b, c = lp.rooms[901], lp.rooms[902], lp.rooms[903]
  check("a_named_place_goes_to_its_submap", a and a.submap == "Shimmering chamber" and a.x == 1 and a.y == 1)
  check("rooms_of_one_submap_keep_their_offsets", b and b.submap == a.submap and b.x == 3 and b.y == 2)
  check("a_false_place_is_on_the_main_map", c and c.submap == nil and c.x == 5 and c.y == -4)
  check("the_way_in_is_laid_out_beside_them", lp.rooms[900] and lp.rooms[900].submap == nil)
  layout.set_fixed_hook(nil)
end

if failures > 0 then print(failures .. " FAILURES"); os.exit(1) end
print("ALL PASS")
