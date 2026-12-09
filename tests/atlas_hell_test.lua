-- atlas_hell: learning the Hell cube's weekly words and walking to learn them.
package.path = "3scapes/atlas/?.lua;3scapes/?.lua;" .. package.path
local failures = 0
local function check(name, ok, detail)
  print("CASE " .. name .. ": " .. (ok and "PASS" or ("FAIL" .. (detail and (" - " .. tostring(detail)) or ""))))
  if not ok then failures = failures + 1 end
end

local hell = require("atlas_hell")
local CUBE = "players/rastafan/underdark/rooms/hell"
local WEEK = 7 * 24 * 60 * 60
local NOW = 2970 * WEEK + 100

-- A fake cube: room number = the three digits (hell213 is 213). This
-- week's shuffle: north=yonder, south=thisway, east=overhere,
-- west=anotherway, up=overthere, down=thatway.
local SHUFFLE = { north = "yonder", south = "thisway", east = "overhere",
  west = "anotherway", up = "overthere", down = "thatway" }
local STEP = { east = { 1, 0, 0 }, west = { -1, 0, 0 }, south = { 0, 1, 0 },
  north = { 0, -1, 0 }, down = { 0, 0, 1 }, up = { 0, 0, -1 } }
local function path_of(n) return CUBE .. tostring(n) end
local function num(x, y, z) return x * 100 + y * 10 + z end
-- The exits of cube room `n`: word -> number, or 0 for rooms in `unloaded`.
local function exits(n, unloaded)
  local x, y, z = math.floor(n / 100), math.floor(n / 10) % 10, n % 10
  local out = {}
  for way, d in pairs(STEP) do
    local a, b, c = x + d[1], y + d[2], z + d[3]
    if a >= 1 and a <= 3 and b >= 1 and b <= 3 and c >= 1 and c <= 3 then
      local to = num(a, b, c)
      out[SHUFFLE[way]] = (unloaded and unloaded[to]) and 0 or to
    end
  end
  return out
end
local function goes(n, word)
  for w, to in pairs(exits(n)) do if w == word then return to end end
end

hell.reset()
hell.tick(NOW)
check("coords_read_the_digits", select(3, hell.coords("/" .. CUBE .. "213")) == 3)
check("a_room_outside_the_cube_has_none", hell.coords("players/rastafan/underdark/rooms/tport") == nil)

-- From the centre, with every neighbour loaded, all six are read at once.
check("the_centre_teaches_all_six", hell.learn_room(path_of(222), exits(222), path_of) == 6)
check("typed_north_sends_the_weeks_word", hell.translate("n") == "yonder" and hell.translate("down") == "thatway")
check("a_map_step_becomes_the_weeks_word", hell.route_step("anotherway") == "yonder"
  and hell.route_step("portal") == "portal")
check("other_input_is_left_alone", hell.translate("look") == nil)
-- A step whose target is known goes by where it leads, whatever word the
-- map holds: a walked room keeps an older week's words.
check("a_step_to_a_known_room_uses_the_way_there",
  hell.route_step("thisway", path_of(222), path_of(322)) == "overhere"
  and hell.route_step("whatever", path_of(222), path_of(221)) == "overthere")
check("a_step_out_of_the_cube_is_sent_as_it_is",
  hell.route_step("portal", path_of(222), "players/rastafan/underdark/rooms/tport") == "portal")

-- Placing and naming: by where an exit goes, whatever its word.
check("a_step_east_is_placed_east", hell.map_dir(path_of(111), path_of(211)) == "e")
check("a_step_down_the_cube_is_placed_down", hell.map_dir(path_of(111), path_of(112)) == "d")
check("a_way_out_of_the_cube_starts_a_map_of_its_own", hell.map_dir(path_of(222),
  "players/rastafan/underdark/rooms/tport") == "enter"
  and hell.map_dir("players/rastafan/underdark/rooms/tport", path_of(222)) == "enter")
check("rooms_off_the_cubes_are_left_alone", hell.map_dir("a/b", "a/c") == nil)
check("a_known_exit_is_named_with_its_word", hell.exit_label(path_of(222), path_of(212)) == "north (yonder)",
  hell.exit_label(path_of(222), path_of(212)))

-- The deeper levels are cubes too, with the same words; a step never
-- crosses from one level's cube to another's.
local L3 = "players/rastafan/underdark/rooms/HELL3/hell"
check("a_deeper_level_is_a_cube", hell.in_cube(L3 .. "222") and hell.map_dir(L3 .. "111", L3 .. "211") == "e")
check("one_levels_cube_leads_into_the_next_as_a_new_map", hell.map_dir(CUBE .. "111", L3 .. "211") == "enter")
check("level_six_is_no_cube", not hell.in_cube("players/rastafan/underdark/rooms/HELL6/hell611"))

-- A new week forgets them.
hell.tick(NOW + WEEK)
check("a_new_week_forgets", hell.known_count() == 0 and hell.translate("n") == nil)
check("an_unknown_exit_is_named_with_a_question_mark",
  hell.exit_label(path_of(222), path_of(212)) == "north (?)")

-- Nothing loaded: the walk finds them, then comes back to where it began.
hell.reset()
hell.tick(NOW)
local unloaded = {}
for x = 1, 3 do for y = 1, 3 do for z = 1, 3 do unloaded[num(x, y, z)] = true end end end
local at = 111
local word = hell.start_probe(path_of(at), exits(at, unloaded))
local steps, why = 0, nil
while word and steps < 40 do
  local to = goes(at, word)
  if not to then why = "bad word " .. word; break end
  steps = steps + 1
  local from = at
  at = to
  -- Arriving: the room just left is loaded, so its number comes through.
  local loaded = {}
  for k in pairs(unloaded) do loaded[k] = true end
  loaded[from] = nil
  word, why = hell.probe_step(path_of(at), exits(at, loaded), path_of)
end
check("the_walk_learns_all_six", hell.known_count() == 6, hell.describe())
check("the_walk_ends_where_it_began", at == 111 and why == "back", tostring(at) .. " " .. tostring(why))
check("the_walk_is_short", steps <= 12, steps)
check("what_it_learned_is_right", hell.word("east") == "overhere" and hell.word("up") == "overthere",
  hell.describe())

-- A walk is refused outside the cube and when all is known.
check("no_walk_when_all_known", hell.start_probe(path_of(111), exits(111)) == nil)
hell.reset()
hell.tick(NOW)
check("no_walk_outside_the_cube", hell.start_probe("players/rastafan/underdark/rooms/tport", {}) == nil)

-- Leaving the cube mid-walk stops it.
hell.start_probe(path_of(222), exits(222, unloaded))
local w2, why2 = hell.probe_step("players/rastafan/underdark/rooms/tport", {}, path_of)
check("leaving_the_cube_stops_the_walk", w2 == nil and why2 == "left the cube" and not hell.probing())

-- Kept between sessions for the same week only.
hell.reset()
hell.tick(NOW)
hell.learn_room(path_of(222), exits(222), path_of)
local saved = hell.export()
hell.reset()
hell.import(saved, NOW)
check("a_saved_week_comes_back", hell.known_count() == 6)
hell.reset()
hell.import(saved, NOW + WEEK)
check("a_saved_old_week_does_not", hell.known_count() == 0)

do
  local sub, x, y, z, centre = hell.place(path_of(222))
  local _, x2, y2, z2 = hell.place(path_of(313))
  local sub3 = hell.place(L3 .. "111")
  check("a_cube_room_is_placed_by_its_number", sub == "Hell cube" and x == 0 and y == 0
    and z == 0 and centre and x2 == 1 and y2 == -1 and z2 == -1 and sub3 == "Hell cube 3",
    tostring(sub3))
  check("a_room_off_the_cube_has_no_place", hell.place("players/rastafan/underdark/rooms/tport") == nil)
end
check("hell6_is_a_place_the_map_finds",
  hell.place_path("hell6") == "players/rastafan/underdark/rooms/HELL6/hell60"
  and hell.place_path("home") == nil)

if failures > 0 then print(failures .. " FAILURES"); os.exit(1) end
print("ALL PASS")
