-- atlas tree: waypoints and places by area and submap, click to go there,
-- and an info view per area.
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
local waypoints = {}
local fake_mapper = {
  get_room = function(id) return rooms[id] end,
  get_area = function(name) return areas[name] end,
  areas = function()
    local out = {}
    for name in pairs(areas) do out[#out + 1] = name end
    table.sort(out)
    return out
  end,
  links = function() return {} end,
  current_room = function() return rooms[current] end,
  list_waypoints = function() return waypoints end,
}
local function area(name)
  areas[name] = { name = name, rooms = {}, mode = "fixed", submaps = {}, last_seen = 1000 }
end
local function room(id, name, in_area, conn)
  rooms[id] = { id = id, name = name, area = in_area, connections = conn or {}, exits = {} }
  areas[in_area].rooms[id] = true
end
area("Town")
area("Wood")
room(1, "Square", "Town", { e = 2, enter = 3 })
room(2, "Market", "Town", { w = 1 })
room(3, "Inn", "Town", { out = 1 })
room(10, "Glade", "Wood", { n = 11 })
room(11, "Tower Gate", "Wood", { s = 10 })
waypoints = {
  { name = "square", room_id = 1 },
  { name = "bar", room_id = 3 },
  { name = "glade", room_id = 10 },
}

local sent = {}
mud = { send = function(c) sent[#sent + 1] = c end }
local timers = {}
timer = { after = function(ms, fn) timers[#timers + 1] = fn; return #timers end,
  cancel = function(id) timers[id] = nil end }
local function fire_timers()
  local pending = timers
  timers = {}
  for _, fn in pairs(pending) do fn() end
end
local ri_callbacks = {}
local fake_roominfo = {
  room_id = function() return current end,
  on_room_change = function(fn) ri_callbacks[#ri_callbacks + 1] = fn; return #ri_callbacks end,
  off_room_change = function() return true end,
}
local function arrive(id)
  current = id
  for _, fn in ipairs(ri_callbacks) do fn("room " .. id, nil) end
end
-- Speedwalk: places bank (pinned to Market), tower (never walked yet).
local current_place = nil
local pins = { bank = 2 }
local walked = {}
local routes = { ["bank>tower"] = true, ["tower>bank"] = true, ["guild>tower"] = true }
-- Routes: home -> bank -> tower, home -> guild; every route goes both ways.
local fake_graph = {
  places = function()
    return { { id = 1, name = "bank" }, { id = 2, name = "tower" }, { id = 3, name = "home" },
      { id = 4, name = "guild" } }
  end,
  edges = function()
    local e = {}
    for _, p in ipairs({ { 3, 1 }, { 1, 2 }, { 3, 4 } }) do
      e[#e + 1] = { from_id = p[1], to_id = p[2] }
      e[#e + 1] = { from_id = p[2], to_id = p[1] }
    end
    return e
  end,
  place_count = function() return 4 end,
  edge_count = function() return 6 end,
  find_path = function(_, a, b) return routes[a .. ">" .. b] and { 1, 2 } or nil end,
}
local fake_speedwalk = {
  place_rooms = function()
    local c = {}
    for k, v in pairs(pins) do c[k] = v end
    return c
  end,
  is_walking = function() return false end,
  pin_place = function(name, id) pins[name] = id; return true end,
  get_current_place = function() return current_place end,
  set_current_place = function(p) current_place = p end,
  get_graph = function() return fake_graph end,
  get_place_config = function(name)
    if name == "bank" then return { steps = "n|2e|s", targets = "orc,goblin" } end
  end,
  walk_between = function(a, b) walked[#walked + 1] = a .. ">" .. b; current_place = b; return true end,
}
local binds = {}
bind = { add = function(spec, fn) binds[spec] = fn; return #binds + 1 end, remove = function() end }
plugin = { get = function(name)
  if name == "mapper" then return fake_mapper end
  if name == "speedwalk" then return fake_speedwalk end
  if name == "roominfo" then return fake_roominfo end
end }
local real_require = require
require = function(name)
  if name == "command" then
    return { register = function() return 1 end, unregister = function() return true end }
  end
  return real_require(name)
end

ui = stubs.ui()
ui.dirty = function() end
local texts = {}
ui.text = function(r, s) texts[#texts + 1] = { y = r.y, x = r.x, text = s } end

local atlas = require("init")
atlas.on_load()
-- These cases are about submaps in the tree: keep interiors as submaps.
require("atlas_settings").set("interiors", false)
local tree = require("atlas_tree")
local real_print = print
local function quiet(fn)
  print = function() end
  local r = fn()
  print = real_print
  return r
end

-- The tree: areas with something to go to, the one you stand in open.
local rows = tree.rows()
local function find(pred)
  for i, r in ipairs(rows) do if pred(r) then return i, r end end
end
local _, town_row = find(function(r) return r.kind == "area" and r.area == "Town" end)
local _, wood_row = find(function(r) return r.kind == "area" and r.area == "Wood" end)
check("areas_with_waypoints_are_listed", town_row ~= nil and wood_row ~= nil)
check("the_area_you_stand_in_starts_open", town_row and town_row.open == true
  and wood_row and wood_row.open == false)
local _, sq = find(function(r) return r.kind == "waypoint" and r.name == "square" end)
local _, bank = find(function(r) return r.kind == "place" and r.name == "bank" end)
check("waypoints_and_places_sit_under_their_area", sq and sq.area == "Town" and bank
  and bank.room == 2)
local _, sub = find(function(r) return r.kind == "submap" and r.area == "Town" end)
local _, bar = find(function(r) return r.kind == "waypoint" and r.name == "bar" end)
check("a_submap_groups_its_waypoints", sub ~= nil and bar and bar.depth > sq.depth)
check("a_closed_area_hides_its_waypoints",
  find(function(r) return r.kind == "waypoint" and r.name == "glade" end) == nil)
-- Speedwalk places as a tree of their routes, from home.
local _, home = find(function(r) return r.kind == "place" and r.name == "home" end)
local _, guild = find(function(r) return r.kind == "place" and r.name == "guild" end)
local _, bank_sw = find(function(r) return r.kind == "place" and r.name == "bank" and r.speedwalk end)
check("places_hang_under_the_place_routed_from", home and guild and bank_sw
  and guild.depth == home.depth + 1 and bank_sw.depth == home.depth + 1, home and home.depth)
check("a_place_with_places_under_it_says_so", bank_sw and bank_sw.children == 1
  and bank_sw.text:find("(1)", 1, true) ~= nil and bank_sw.text:find("^%s*> ") ~= nil,
  bank_sw and bank_sw.text)
check("its_places_stay_hidden_until_opened",
  find(function(r) return r.name == "tower" and r.speedwalk end) == nil)
tree.toggle_place("bank")
rows = tree.rows()
local _, tower_sw = find(function(r) return r.name == "tower" and r.speedwalk end)
check("opening_a_place_shows_its_places", tower_sw and tower_sw.depth == bank_sw.depth + 1)
tree.toggle_place("bank")
rows = tree.rows()

-- Opening and closing an area.
tree.toggle("Wood")
rows = tree.rows()
check("an_area_opens", find(function(r) return r.kind == "waypoint" and r.name == "glade" end) ~= nil)
tree.toggle("Wood")

-- Going: at a place with a speedwalk route, speedwalk goes.
current = 2   -- standing in the bank's room
local how = quiet(function() return tree.go({ kind = "place", name = "tower" }) end)
check("from_a_place_speedwalk_goes", how == "speedwalk" and walked[1] == "bank>tower", how)
-- Speedwalk says you are at .guild, but nothing ties .guild to a room, and
-- the room you stand in is unknown: ask before sending a walk from there.
current, current_place, walked = 999, "guild", {}
how = quiet(function() return tree.go({ kind = "place", name = "tower" }) end)
check("an_unconfirmed_place_asks_first", how == "confirm" and #walked == 0, how)
how = quiet(function() return tree.go({ kind = "place", name = "tower" }) end)
check("a_second_click_confirms", how == "speedwalk" and walked[1] == "guild>tower", how)
-- Speedwalk's place is pinned elsewhere: you are not there, no speedwalk.
current, current_place, walked = 999, "bank", {}
local said = {}
print = function(s) said[#said + 1] = s end
how = tree.go({ kind = "place", name = "tower" })
print = real_print
check("away_from_a_pinned_place_no_speedwalk", how == nil and #walked == 0
  and table.concat(said, " "):find("Right-click", 1, true) ~= nil, table.concat(said, " "))
-- At a place the map knows but with no speedwalk route to the target.
current, current_place, walked, said = 2, nil, {}, {}
print = function(s) said[#said + 1] = s end
how = tree.go({ kind = "place", name = "guild" })
print = real_print
check("no_route_from_a_known_place_says_so", how == nil
  and table.concat(said, " "):find("no speedwalk route from .bank to .guild", 1, true) ~= nil,
  table.concat(said, " "))
-- The tree marks the place you stand at.
rows = tree.rows()
local _, at = find(function(r) return r.speedwalk and r.name == "bank" end)
check("the_place_you_stand_at_is_marked", at and at.text:find("@", 1, true) ~= nil, at and at.text)
current, current_place, walked = 2, nil, {}
-- Not at a place: the map walks to the place's room.
current = 1
current_place = nil
sent = {}
how = quiet(function() return tree.go({ kind = "place", name = "bank", room = 2 }) end)
check("elsewhere_the_map_walks", how == "map" and sent[1] == "e", how)
require("atlas_route").stop()
-- A place no walk pins (.hell6: its walk crosses the Hell cubes) takes
-- its room from the hook, and the map walks there.
sent = {}
tree.set_place_room_hook(function(name) return name == "deep" and 2 or nil end)
how = quiet(function() return tree.go({ kind = "place", name = "deep" }) end)
tree.set_place_room_hook(nil)
check("a_place_no_walk_pins_is_walked_by_the_map", how == "map" and sent[1] == "e", how)
require("atlas_route").stop()
-- Typed .place where speedwalk cannot confirm you: the map walks from
-- your room to the place's room; a place with no room is left to speedwalk.
current, current_place, sent = 1, "guild", {}
local went = quiet(function() return tree.go_typed("bank") end)
check("a_typed_place_is_walked_by_the_map_from_your_room", went == true and sent[1] == "e",
  tostring(went))
require("atlas_route").stop()
check("a_typed_place_with_no_room_is_left_to_speedwalk", tree.go_typed("nowhere") == nil)
current_place = nil
-- A waypoint always walks by the map.
sent = {}
how = quiet(function() return tree.go({ kind = "waypoint", name = "square", room = 1 }) end)
check("standing_there_goes_nowhere", how == "here" and #sent == 0, how)
current = 2
how = quiet(function() return tree.go({ kind = "waypoint", name = "square", room = 1 }) end)
check("a_waypoint_walks_by_map", how == "map" and sent[1] == "w", how)
require("atlas_route").stop()

-- Info: rooms, waypoints, places with their stepper route and targets.
local info = table.concat(tree.info_lines("Town"), "\n")
check("info_counts_rooms", info:find("3 rooms", 1, true) ~= nil, info)
check("info_shows_a_places_stepper", info:find("3 steps", 1, true) ~= nil
  and info:find("orc", 1, true) ~= nil, info)

-- In the panel: Alt-W opens the column; a click on a row goes there.
current = 1
local rect = ui.rect(0, 0, 80, 24)
check("the_tree_starts_hidden", not atlas.tree_open())
binds["alt-w"]()
check("alt_w_opens_the_tree", atlas.tree_open())
texts = {}
atlas.render(rect, {})
local market_y
for _, t in ipairs(texts) do
  -- The last .bank row is the one under Town; the speedwalk tree (first)
  -- has another.
  if t.text:find(".bank", 1, true) then market_y = t.y end
end
check("the_tree_draws_in_the_window", market_y ~= nil)
sent = {}
quiet(function()
  atlas.on_pointer({ kind = "down", button = "left", x = 4, y = market_y, fx = 4.5, fy = market_y + 0.5 })
  atlas.on_pointer({ kind = "up", button = "left", x = 4, y = market_y, fx = 4.5, fy = market_y + 0.5 })
end)
check("clicking_a_tree_row_goes_there", sent[1] == "e", tostring(sent[1]))
require("atlas_route").stop()
-- The map moves right of the column.
stubs.clear()
atlas.render(rect, {})
local min_x = math.huge
for _, d in ipairs(stubs.drawn("polygon")) do
  for i = 1, #d.pts, 2 do min_x = math.min(min_x, d.rect.x + d.pts[i]) end
end
check("the_map_sits_right_of_the_tree", min_x > tree.WIDTH, min_x)
-- The [Tree] button on the top border closes it again.
local bx = atlas.tree_button_x()
atlas.on_pointer({ kind = "down", button = "left", x = bx, y = 0, fx = bx + 0.5, fy = 0.5 })
atlas.on_pointer({ kind = "up", button = "left", x = bx, y = 0, fx = bx + 0.5, fy = 0.5 })
check("the_tree_button_closes_it", not atlas.tree_open())


-- A far room: speedwalk to the place nearest it, then the map the rest.
-- The Glade (10) has no map route from the bank; the tower place is
-- pinned beside it.
pins.tower = 11
current, current_place = 2, nil
walked, sent = {}, {}
how = quiet(function() return tree.travel(10) end)
check("a_far_room_speedwalks_to_the_nearest_place", how == "speedwalk"
  and walked[#walked] == "bank>tower", how)
quiet(function() arrive(11); fire_timers() end)
check("then_the_map_walks_the_rest", sent[#sent] == "s", tostring(sent[#sent]))
require("atlas_route").stop()
-- Near rooms walk by map even from a place.
current, current_place = 2, nil
sent = {}
how = quiet(function() return tree.travel(1) end)
check("a_near_room_walks_by_map", how == "map" and sent[1] == "w", how)
require("atlas_route").stop()
-- Clicking a room on the map travels the same way.
current, walked = 2, {}
quiet(function() atlas.on_room_click(10) end)
check("a_map_click_travels", walked[#walked] == "bank>tower")

-- Standing nowhere the map knows (the Chaos Sea is never mapped): the
-- window shows the area you were in last, and says so.
package.loaded["init"] = nil
current = 999
local fresh = require("init")
fresh.on_load()
texts = {}
fresh.render(ui.rect(0, 0, 80, 24), {})
check("off_the_map_the_last_visited_area_shows", (fresh.showing()) ~= nil
  and not fresh.is_pinned(), tostring(fresh.showing()))
-- With nothing mapped at all, the window says so instead of staying blank.
package.loaded["init"] = nil
local real_areas = fake_mapper.areas
fake_mapper.areas = function() return {} end
local empty = require("init")
empty.on_load()
texts = {}
empty.render(ui.rect(0, 0, 80, 24), {})
local said_so = false
for _, t in ipairs(texts) do if t.text:find("Nothing mapped", 1, true) then said_so = true end end
check("with_nothing_mapped_the_window_says_so", said_so)
fake_mapper.areas = real_areas

-- Right-clicking a place says "I am here": speedwalk's place is set and,
-- where the map knows the room, the place is tied to it.
current, current_place = 1, nil
pins.guild = nil
quiet(function() tree.set_here({ kind = "place", name = "guild" }) end)
check("set_here_sets_the_speedwalk_place", current_place == "guild")
check("set_here_ties_the_place_to_this_room", pins.guild == 1)
-- In the panel, a right click on a tree row does it.
package.loaded["init"] = nil
local panel = require("init")
panel.on_load()
require("atlas_settings").set("interiors", false)
panel.toggle_tree()
current, current_place = 1, nil
texts = {}
panel.render(ui.rect(0, 0, 80, 24), {})
local guild_y
for _, t in ipairs(texts) do
  if t.text:find(".guild", 1, true) and not guild_y then guild_y = t.y end
end
quiet(function()
  panel.on_pointer({ kind = "down", button = "right", x = 8, y = guild_y, fx = 8.5, fy = guild_y + 0.5 })
  panel.on_pointer({ kind = "up", button = "right", x = 8, y = guild_y, fx = 8.5, fy = guild_y + 0.5 })
end)
check("right_clicking_a_tree_place_sets_it_here", current_place == "guild", tostring(guild_y))

-- Every submap is listed under its area, nested under the one it opens
-- from, whether or not a waypoint is in it; clicking one shows it.
rooms[3].connections.trapdoor = 4
room(4, "Cellar", "Town", { out = 3 })
current = 1
local srows = tree.rows()
local inn_i, cellar_i, inn_row, cellar_row
for i, r in ipairs(srows) do
  if r.kind == "submap" and r.submap == "Inn" then inn_i, inn_row = i, r end
  if r.kind == "submap" and r.submap == "Cellar" then cellar_i, cellar_row = i, r end
end
check("every_submap_is_listed_nested", inn_row and cellar_row and cellar_i > inn_i
  and cellar_row.depth > inn_row.depth and cellar_row.text:find("Cellar", 1, true) ~= nil,
  tostring(inn_i) .. " " .. tostring(cellar_i))
tree.render(0, 0, tree.WIDTH, 80)
if cellar_i then tree.click(6, cellar_i - 1) end
-- The atlas the tree talks to is the one loaded last (the panel above).
local shown_area, shown_sub = package.loaded["init"].showing()
check("clicking_a_submap_in_the_tree_shows_it", shown_area == "Town" and shown_sub == "Cellar",
  tostring(shown_sub))

-- Lera's plugin environment has no `package` global: the area info and the
-- atlas lookups must not need it (a popup render error in game, 2026-12-02).
do
  local saved = package
  package = nil
  local ok, lines = pcall(tree.info_lines, "Town")
  package = saved
  check("area_info_works_without_the_package_global", ok and type(lines) == "table", lines)
end

-- The realm hubs and home stand out in colour; other places stay plain.
do
  tree.show_info(nil)
  local hub, plain
  for _, r in ipairs(tree.rows()) do
    if r.kind == "place" and r.name == "home" then hub = r end
    if r.kind == "place" and r.name == "bank" then plain = r end
  end
  check("home_is_coloured", hub and hub.color == "home", hub and hub.color)
  check("an_ordinary_place_is_not", plain and plain.color == nil)
  check("the_realm_hubs_are_coloured", tree.place_color("magic") == "fantasy"
    and tree.place_color("cha") == "chaos" and tree.place_color("sci") == "science"
    and tree.place_color("bank") == nil)
  local coloured = {}
  ui.text_ansi = function(r, s) coloured[#coloured + 1] = s end
  tree.render(0, 0, tree.WIDTH, 80)
  local found = false
  for _, s in ipairs(coloured) do
    if s:find(".home", 1, true) and s:find("\27%[") then found = true end
  end
  check("home_is_drawn_in_colour", found, table.concat(coloured, " | "))
  ui.text_ansi = nil
end

-- Areas the game calls "Unknown" sit under one group, closed at first.
do
  area("Unknown: Cellar")
  room(50, "Cellar", "Unknown: Cellar", {})
  table.insert(waypoints, { name = "cellar", room_id = 50 })
  local function rows_now()
    local out = {}
    for _, r in ipairs(tree.rows()) do out[#out + 1] = r end
    return out
  end
  local group, inside
  for _, r in ipairs(rows_now()) do
    if r.kind == "group" and r.area == "Unknown" then group = r end
    if r.kind == "area" and r.area == "Unknown: Cellar" then inside = r end
  end
  check("unknown_areas_have_a_group", group ~= nil and group.text:find("Unknown (1)", 1, true) ~= nil,
    group and group.text)
  check("the_group_starts_closed", group and group.open == false and inside == nil)
  tree.toggle("Unknown")
  for _, r in ipairs(rows_now()) do
    if r.kind == "area" and r.area == "Unknown: Cellar" then inside = r end
  end
  check("opening_shows_its_areas_one_deeper", inside and inside.depth == 1, inside and inside.depth)
  table.remove(waypoints)
end

-- Realm areas sit under their hub place (magic = Fantasy, cha = Chaos,
-- sci = Science), walked or not; other areas stay at the top. The
-- Speedwalk tree with home comes first.
do
  tree.show_info(nil)
  local real_places, real_edges, real_count = fake_graph.places, fake_graph.edges, fake_graph.place_count
  fake_graph.places = function()
    return { { id = 1, name = "bank" }, { id = 2, name = "tower" }, { id = 3, name = "home" },
      { id = 4, name = "guild" }, { id = 5, name = "magic" } }
  end
  fake_graph.edges = function()
    local e = {}
    for _, p in ipairs({ { 3, 1 }, { 1, 2 }, { 3, 4 }, { 3, 5 } }) do
      e[#e + 1] = { from_id = p[1], to_id = p[2] }
      e[#e + 1] = { from_id = p[2], to_id = p[1] }
    end
    return e
  end
  fake_graph.place_count = function() return 5 end
  area("Elf Wood")   -- never walked: no waypoints, still listed under its hub
  fake_mapper.shipped_info = function(name)
    if name == "Town" or name == "Elf Wood" then return { realm = "Fantasy" } end
  end
  tree.toggle_place("magic")
  local rows = tree.rows()
  local first_group, magic_at, town_under, town_top, elf_under
  for i, r in ipairs(rows) do
    if not first_group and r.kind == "group" then first_group = r end
    if r.kind == "place" and r.name == "magic" then magic_at = r end
    if r.kind == "area" and r.area == "Town" then
      if magic_at and r.depth > magic_at.depth then town_under = r else town_top = r end
    end
    if r.kind == "area" and r.area == "Elf Wood" and magic_at and r.depth > magic_at.depth then
      elf_under = r
    end
  end
  local sw_i, area_i
  for i, r in ipairs(rows) do
    if r.kind == "group" and r.area == "Speedwalk" and not sw_i then sw_i = i end
    if r.kind == "area" and r.depth == 0 and not area_i then area_i = i end
  end
  check("the_speedwalk_tree_comes_first", first_group and first_group.area == "Speedwalk"
    and sw_i and area_i and sw_i < area_i, tostring(sw_i) .. " " .. tostring(area_i))
  check("a_fantasy_area_sits_under_magic", town_under ~= nil and town_top == nil)
  check("an_unwalked_realm_area_is_listed_too", elf_under ~= nil)
  local wood_top
  for _, r in ipairs(rows) do if r.kind == "area" and r.area == "Wood" and r.depth == 0 then wood_top = r end end
  check("an_area_with_no_realm_stays_at_the_top", wood_top ~= nil)
  fake_graph.places, fake_graph.edges, fake_graph.place_count = real_places, real_edges, real_count
  fake_mapper.shipped_info = nil
  areas["Elf Wood"] = nil
end

-- A place pinned to a room in no named area shows the room's name, not
-- the "Unknown: ..." group it sits in.
do
  area("Unknown: Herring Facility")
  room(90, "Herring Facility", "Unknown: Herring Facility", {})
  local was = pins.guild
  pins.guild = 90
  local text
  for _, r in ipairs(tree.rows()) do
    if r.kind == "place" and r.name == "guild" then text = r.text end
  end
  check("a_place_in_an_unknown_area_shows_its_room", text ~= nil
    and text:find("Herring Facility", 1, true) ~= nil and not text:find("Unknown", 1, true),
    text)
  pins.guild = was
end

if failures > 0 then print(failures .. " FAILURES"); os.exit(1) end
print("ALL PASS")
