-- atlas autoroutes: a speedwalk place for each realm area that has none,
-- from its hub (magic/cha/sci) to the area's nearest room and back, found
-- on the map; saved and registered again each session.
package.path = "3scapes/atlas/?.lua;3scapes/?.lua;generic/?.lua;" .. package.path

local failures = 0
local function check(name, ok, detail)
  print("CASE " .. name .. ": " .. (ok and "PASS" or ("FAIL" .. (detail and (" - " .. tostring(detail)) or ""))))
  if not ok then failures = failures + 1 end
end

-- A hub room (1) in Hubtown; Elf Wood (2, 3) east of it, two steps; Orc Pit
-- (4) north, which already has a place; Deep Wood (6) behind a "climb tree"
-- link from 3.
local rooms = {
  [1] = { id = 1, name = "Hub", area = "Hubtown", connections = { e = 2, n = 4 } },
  [2] = { id = 2, name = "Wood Edge", area = "Elf Wood", connections = { w = 1, e = 3 } },
  [3] = { id = 3, name = "Wood", area = "Elf Wood", connections = { w = 2, ne = 5 } },
  [4] = { id = 4, name = "Pit", area = "Orc Pit", connections = { s = 1 } },
  [5] = { id = 5, name = "Glade", area = "Elf Wood", connections = { sw = 3 } },
  [6] = { id = 6, name = "Deep", area = "Deep Wood", connections = { down = 5 } },
}
local links = { [5] = { { to = 6, command = "climb tree", kind = "special", usable = true } } }
local realm = { ["Elf Wood"] = "Fantasy", ["Orc Pit"] = "Fantasy", ["Deep Wood"] = "Fantasy and Newbieland",
  Hubtown = "Fantasy" }
local fake_mapper = {
  get_room = function(id) return rooms[id] end,
  links = function(id) return links[id] or {} end,
  areas = function() return { "Deep Wood", "Elf Wood", "Hubtown", "Orc Pit" } end,
  shipped_info = function(name) return realm[name] and { realm = realm[name] } end,
}
local registered, pinned = {}, { magic = 1, orcs = 4 }
local fake_sw = {
  place_rooms = function() local c = {} for k, v in pairs(pinned) do c[k] = v end return c end,
  register = function(from, to, path, back) registered[#registered + 1] = { from, to, path, back }; return true end,
  pin_place = function(name, id) pinned[name] = id; return true end,
}
plugin = { get = function(n)
  if n == "mapper" then return fake_mapper end
  if n == "speedwalk" then return fake_sw end
end }

local auto = require("atlas_autoroutes")
check("compass_runs_compress_and_the_rest_is_in_parens",
  auto.path_string({ "e", "e", "ne", "climb tree", "d" }) == "2e(ne)(climb tree)d",
  auto.path_string({ "e", "e", "ne", "climb tree", "d" }))

local plans = auto.plan()
local by_area = {}
for _, p in ipairs(plans) do by_area[p.area] = p end
check("an_area_with_a_place_needs_none", by_area["Orc Pit"] == nil)
check("the_hub_area_itself_needs_none", by_area["Hubtown"] == nil)
local elf = by_area["Elf Wood"]
check("a_route_goes_to_the_areas_nearest_room", elf and elf.hub == "magic" and elf.room == 2
  and elf.path == "e" and elf.back == "w", elf and (elf.path .. " / " .. tostring(elf.back)))
check("the_place_is_named_after_the_area", elf and elf.name == "elf_wood")
local deep = by_area["Deep Wood"]
check("a_route_can_use_links", deep and deep.path == "2e(ne)(climb tree)", deep and deep.path)
check("the_way_back_is_found_too", deep and deep.back == "d(sw)2w", deep and tostring(deep.back))

local made = auto.make(plans)
local elf_reg
for _, r in ipairs(registered) do if r[2] == "elf_wood" then elf_reg = r end end
check("making_registers_and_pins_each", made == 2 and pinned.elf_wood == 2
  and elf_reg and elf_reg[1] == "magic" and elf_reg[3] == "e" and elf_reg[4] == "w")
-- Saved routes come back next session.
registered, pinned = {}, { magic = 1, orcs = 4 }
auto.restore(auto.saved())
check("saved_routes_are_registered_again", #registered == made and pinned.elf_wood == 2, #registered)

-- A route that cannot register yet (its hub not loaded) is kept, not lost,
-- and making new routes adds to the kept ones.
do
  local real_register = fake_sw.register
  fake_sw.register = function() return false end
  auto.restore({ { hub = "magic", name = "kept_one", room = 3, path = "2e", back = "2w" } })
  fake_sw.register = real_register
  check("a_route_that_fails_to_register_is_kept", #auto.saved() == 1 and auto.saved()[1].name == "kept_one")
  pinned = { magic = 1, orcs = 4 }
  auto.make(auto.plan())
  local names = {}
  for _, r in ipairs(auto.saved()) do names[r.name] = true end
  check("making_adds_to_the_kept_routes", names.kept_one and names.elf_wood)
end
check("restore_says_whether_speedwalk_was_there", auto.restore({}) == true)

-- A transport (a train you board and wait on) is boarded, then the walk
-- pauses until you go on ('..') when it arrives; a timed one ('wait') is
-- only the pause.
do
  rooms[7] = { id = 7, name = "Far Station", area = "Far Isle", connections = {} }
  realm["Far Isle"] = "Fantasy"
  local real_areas = fake_mapper.areas
  fake_mapper.areas = function() return { "Deep Wood", "Elf Wood", "Far Isle", "Hubtown", "Orc Pit" } end
  links[1] = { { to = 7, command = "ride the train", kind = "transport", usable = true } }
  links[7] = { { to = 1, command = "ride the train", kind = "transport", usable = true } }
  pinned = { magic = 1, orcs = 4 }
  local far
  for _, p in ipairs(auto.plan()) do if p.area == "Far Isle" then far = p end end
  check("a_ride_is_boarded_then_paused", far and far.path == "(ride the train)(.pause)",
    far and far.path)
  check("the_way_back_rides_too", far and far.back == "(ride the train)(.pause)", far and far.back)
  links[1] = { { to = 7, command = "wait", kind = "transport", usable = true } }
  far = nil
  for _, p in ipairs(auto.plan()) do if p.area == "Far Isle" then far = p end end
  check("a_timed_ride_is_only_the_pause", far and far.path == "(.pause)", far and far.path)
  links[1], links[7] = nil, nil
  fake_mapper.areas = real_areas
end

-- A gated way (newbie mirrors) is never part of a route.
do
  rooms[9] = { id = 9, name = "Mirror Land", area = "Mirror Land", connections = {} }
  realm["Mirror Land"] = "Fantasy"
  local real_areas = fake_mapper.areas
  fake_mapper.areas = function() return { "Deep Wood", "Elf Wood", "Hubtown", "Mirror Land", "Orc Pit" } end
  links[1] = { { to = 9, command = "enter mirror 1", kind = "gated", usable = true } }
  links[9] = { { to = 1, command = "out", kind = "special", usable = true } }
  pinned = { magic = 1, orcs = 4 }
  local hit
  for _, p in ipairs(auto.plan()) do if p.area == "Mirror Land" then hit = p end end
  check("no_route_takes_a_gated_way", hit == nil)
  links[1] = { { to = 9, command = "portal desert", kind = "gated", hm = true, usable = true } }
  auto.set_high_mortal(function() return true end)
  hit = nil
  for _, p in ipairs(auto.plan()) do if p.area == "Mirror Land" then hit = p end end
  check("high_mortal_mode_routes_through_a_high_mortal_way", hit ~= nil)
  auto.set_high_mortal(function() return false end)
  -- The portal's far side has no way back; the area's other room, a walk
  -- further, has one: the route goes there.
  rooms[10] = { id = 10, name = "Mirror Gate", area = "Mirror Land", connections = { s = 1 } }
  rooms[1].connections.n = 10
  links[9] = nil
  links[1] = { { to = 9, command = "enter portal", kind = "gated", hm = true, usable = true } }
  auto.set_high_mortal(function() return true end)
  hit = nil
  for _, p in ipairs(auto.plan()) do if p.area == "Mirror Land" then hit = p end end
  check("a_room_with_no_way_back_is_passed_over", hit ~= nil and hit.room == 10,
    hit and hit.room)
  auto.set_high_mortal(function() return false end)
  rooms[1].connections.n, rooms[10] = nil, nil
  links[1], links[9] = nil, nil
  fake_mapper.areas = real_areas
end

-- A conditional link: its opener goes first, or a pause when none is known.
do
  check("a_path_opens_a_conditional_link_first",
    auto.path_string({ "e", "move pillar", "d" }) == "e(move pillar)d", auto.path_string({ "e", "move pillar", "d" }))
  rooms[7] = { id = 7, name = "Crypt", area = "Crypt", connections = {} }
  rooms[8] = { id = 8, name = "Vault", area = "Vault", connections = {} }
  realm["Crypt"], realm["Vault"] = "Fantasy", "Fantasy"
  local real_areas = fake_mapper.areas
  fake_mapper.areas = function() return { "Crypt", "Deep Wood", "Elf Wood", "Hubtown", "Orc Pit", "Vault" } end
  links[1] = { { to = 7, command = "down", kind = "conditional", open = "move pillar", usable = true },
    { to = 8, command = "up", kind = "conditional", usable = true } }
  links[7] = { { to = 1, command = "up", kind = "special", usable = true } }
  links[8] = { { to = 1, command = "down", kind = "special", usable = true } }
  pinned = { magic = 1, orcs = 4 }
  local got = {}
  for _, p in ipairs(auto.plan()) do got[p.area] = p.path end
  check("a_route_sends_the_opener_before_a_conditional_link", got.Crypt == "(move pillar)d", got.Crypt)
  check("a_route_pauses_before_a_conditional_link_with_no_opener", got.Vault == "(.pause)u", got.Vault)
  links[1], links[7], links[8] = nil, nil, nil
  fake_mapper.areas = real_areas
end

-- The closest place, not the realm hub: a far hub (10) and a place (12)
-- next to the Marsh (13); the Marsh's way back runs one way to a third
-- place (14) nearer from it.
do
  local real_areas = fake_mapper.areas
  rooms[10] = { id = 10, name = "Far Hub", area = "Hubtown", connections = { e = 11 } }
  rooms[11] = { id = 11, name = "Road", area = "Road", connections = { e = 12, w = 10 } }
  rooms[12] = { id = 12, name = "Inn", area = "Inn", connections = { e = 13, w = 11 } }
  rooms[13] = { id = 13, name = "Marsh", area = "Marsh", connections = { s = 14, w = 12 } }
  rooms[14] = { id = 14, name = "Ferry", area = "Ferry", connections = { n = 13 } }
  realm["Marsh"], realm["Inn"], realm["Road"], realm["Ferry"] = "Fantasy", "Fantasy", "Fantasy", "Fantasy"
  fake_mapper.areas = function() return { "Marsh" } end
  pinned = { far = 10, inn = 12, ferry = 14 }
  -- The Inn and the Ferry are both one step from the Marsh: in from the
  -- Inn (the search meets lower room ids first), back south to the Ferry
  -- (moves are tried in command order).
  local p = auto.plan()[1]
  check("the_route_starts_at_the_closest_place", p and p.hub == "inn" and p.path == "e",
    p and (p.hub .. " " .. p.path))
  check("the_way_back_ends_at_the_nearest_place", p and p.back_to == "ferry" and p.back == "s",
    p and (tostring(p.back_to) .. " " .. p.back))
  -- A way back to another place than the way in: two one-way walks.
  local oneways = {}
  fake_sw.register_oneway = function(a, b, path) oneways[#oneways + 1] = a .. ">" .. b .. ":" .. path; return true end
  registered = {}
  auto.make({ { hub = "inn", back_to = "ferry", name = "marsh", room = 13, path = "e", back = "s" } })
  check("a_way_back_to_another_place_is_two_one_way_walks", #oneways == 2 and #registered == 0
    and oneways[1] == "inn>marsh:e" and oneways[2] == "marsh>ferry:s", table.concat(oneways, " "))
  -- Made before (pinned as 'marsh' now): planned again, not taken as a place.
  pinned.marsh = 13
  local again = auto.plan()[1]
  check("a_route_made_before_is_planned_again", again and again.name == "marsh", again and again.name)
  -- A place speedwalk cannot get to from home is no start: with routes
  -- home -> far only, the Marsh is reached from the far hub.
  fake_sw.routes = function() return { { from = "home", to = "far" } } end
  pinned = { far = 10, inn = 12, ferry = 14 }
  local cut = auto.plan()[1]
  check("only_places_reached_from_home_are_starts", cut and cut.hub == "far" and cut.path == "3e",
    cut and (cut.hub .. " " .. cut.path))
  fake_sw.routes = nil
  fake_sw.register_oneway = nil
  fake_mapper.areas = real_areas
  for i = 10, 14 do rooms[i] = nil end
end

if failures > 0 then print(failures .. " FAILURES"); os.exit(1) end
print("ALL PASS")
