-- atlas tree: tying speedwalk places to room ids by tracing their routes
-- through the map from places already tied.
package.path = "3scapes/atlas/?.lua;3scapes/?.lua;generic/?.lua;" .. package.path

local failures = 0
local function check(name, ok, detail)
  print("CASE " .. name .. ": " .. (ok and "PASS" or ("FAIL" .. (detail and (" - " .. tostring(detail)) or ""))))
  if not ok then failures = failures + 1 end
end

lera = { time = function() return 1000 end }
local rooms, links = {}, {}
local function room(id, conn) rooms[id] = { id = id, name = "R" .. id, area = "Town", connections = conn } end
room(1, { e = 2 })            -- home
room(2, { w = 1, n = 3 })     -- market
room(3, { s = 2 })            -- tower
room(4, {})                   -- loft, up a rope from the tower
room(7, { e = 8 })            -- the Fantasy gate, where typing "fantasy" lands
room(8, { w = 7 })
links[3] = { { to = 4, command = "climb rope", kind = "special", usable = true },
  { to = 7, command = "fantasy", kind = "special", usable = true } }
links[2] = { { to = 7, command = "fantasy", kind = "special", usable = true },
  { to = 3, command = "portal", kind = "special", usable = true } }
links[1] = { { to = 4, command = "portal", kind = "special", usable = true } }
local fake_mapper = {
  get_room = function(id) return rooms[id] end,
  get_rooms = function() return rooms end,
  links = function(id) return links[id] or {} end,
}

-- Routes: home -e-> market -n-> tower -climb rope-> loft; home -say open-> cave;
-- market -2w-> far (the second west leads nowhere on the map).
local names = { "home", "market", "tower", "loft", "cave", "far", "nowhere", "magic", "gate2",
  "warp" }
local routes = {
  { 1, 2, { "e" } }, { 2, 3, { "n" } }, { 3, 4, { "climb rope" } },
  { 1, 5, { "say open" } }, { 2, 6, { "w", "w" } },
  -- From a place tied to nothing: "fantasy" lands on the gate wherever it
  -- is typed, so magic ties; "portal" lands in different rooms, so not.
  { 7, 8, { "fantasy" } }, { 8, 9, { "e" } }, { 7, 10, { "portal" } },
}
local fake_graph = {
  places = function()
    local out = {}
    for id, n in ipairs(names) do out[#out + 1] = { id = id, name = n } end
    return out
  end,
  edges = function()
    local out = {}
    for _, r in ipairs(routes) do out[#out + 1] = { from_id = r[1], to_id = r[2], path = r[3] } end
    return out
  end,
  place_count = function() return #names end,
  edge_count = function() return #routes end,
}
-- The C speedwalk module: a path flattens to its commands.
speedwalk = { flatten = function(path) return path end }
local pins = { home = 1 }
local fake_sw = {
  get_graph = function() return fake_graph end,
  place_rooms = function()
    local c = {}
    for k, v in pairs(pins) do c[k] = v end
    return c
  end,
  pin_place = function(name, id) pins[name] = id; return true end,
}
plugin = { get = function(n)
  if n == "mapper" then return fake_mapper end
  if n == "speedwalk" then return fake_sw end
end }

local tree = require("atlas_tree")
local tied = tree.tie_places()
check("a_route_of_moves_ties_its_place", pins.market == 2 and pins.tower == 3)
check("a_learned_link_counts_as_a_step", pins.loft == 4)
check("an_unknown_command_ties_nothing", pins.cave == nil)
check("a_step_off_the_map_ties_nothing", pins.far == nil)
check("a_jump_that_always_lands_in_one_room_ties", pins.magic == 7 and pins.gate2 == 8,
  tostring(pins.magic))
check("a_jump_landing_in_different_rooms_ties_nothing", pins.warp == nil and pins.nowhere == nil)
check("tie_places_counts_what_it_tied", tied == 5, tied)
check("tying_again_finds_nothing_new", tree.tie_places() == 0)

-- maybe_tie runs only when a tie or the map changed since last time.
local runs = 0
local real = tree.tie_places
tree.tie_places = function() runs = runs + 1; return real() end
fake_mapper.generation = function() return 7 end
tree.maybe_tie()
tree.maybe_tie()
check("maybe_tie_skips_when_nothing_changed", runs == 1, runs)
pins.cave = 9
tree.maybe_tie()
check("a_new_tie_runs_it_again", runs == 2, runs)
tree.tie_places = real

if failures > 0 then print(failures .. " FAILURES"); os.exit(1) end
print("ALL PASS")
