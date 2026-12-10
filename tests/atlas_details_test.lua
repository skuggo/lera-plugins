-- atlas room details: the hover box, the route preview, area ratings read
-- from the game's 'rating' command, and the library's room search.
package.path = "3scapes/atlas/?.lua;3scapes/?.lua;generic/?.lua;" .. package.path

local failures = 0
local function check(name, ok, detail)
  print("CASE " .. name .. ": " .. (ok and "PASS" or ("FAIL" .. (detail and (" - " .. tostring(detail)) or ""))))
  if not ok then failures = failures + 1 end
end

local stubs = dofile("tests/atlas_stubs.lua")
local clock = 10000
lera = { time = function() return clock end }

-- ---- a small mapper ---------------------------------------------------------
local rooms, areas = {}, {}
local area_info = {}
local found = {}
local fake_mapper = {
  get_room = function(id) return rooms[id] end,
  get_area = function(name) return areas[name] end,
  areas = function()
    local out = {}
    for n in pairs(areas) do out[#out + 1] = n end
    table.sort(out)
    return out
  end,
  links = function() return {} end,
  list_waypoints = function() return {} end,
  generation = function() return 1 end,
  set_area_info = function(name, field, value)
    area_info[#area_info + 1] = { name, field, value }
    if areas[name] then areas[name][field] = value end
    return true
  end,
  search_rooms = function(q) return found[q] or {} end,
  shipped_about = function(id) return id == 1 and "Some exits are only there at times." or nil end,
  shipped_kind = function(id) return id == 1 and "shop" or nil end,
}
local town = { name = "Town", rooms = {}, mode = "fixed", submaps = {}, last_seen = 9000 }
areas.Town = town
local function room(id, name, conn, extra)
  rooms[id] = { id = id, name = name, area = "Town", connections = conn or {}, exits = {},
    x = 0, y = 0, last_seen = 9000 }
  for k, v in pairs(extra or {}) do rooms[id][k] = v end
  for dir in pairs(conn or {}) do table.insert(rooms[id].exits, dir) end
  table.sort(rooms[id].exits)
  town.rooms[id] = true
end
room(1, "Square", { e = 2, n = 99 }, { desc = "A wide square paved with old stones, busy "
  .. "with traders from every corner of the realm, loud and dusty all day long.",
  seen = { ["a guard"] = 9940, ["a rat"] = 6400 }, note = "bank is east" })
room(2, "Market", { w = 1 })

local sent = {}
mud = { send = function(c) sent[#sent + 1] = c end }
local atlas_stub = { focused = nil }
atlas_stub.focus = function(id) atlas_stub.focused = id; return true end
atlas_stub.open = function() end
plugin = { get = function(name)
  if name == "mapper" then return fake_mapper end
  if name == "atlas" then return atlas_stub end
end }

-- ---- hover box --------------------------------------------------------------
local hover = require("atlas_hover")
local w = hover.wrap("one two three four five", 9)
check("wrap_breaks_on_spaces", #w == 3 and w[1] == "one two" and w[2] == "three" and w[3] == "four five")
check("wrap_cuts_a_word_too_long", hover.wrap("abcdefghij", 4)[1] == "abcd")

local lines = hover.lines(fake_mapper, 1, { now = clock, current = 2,
  route = { steps = { "w" }, rooms = { 1 } } })
local all = {}
for _, l in ipairs(lines) do all[#all + 1] = l.text end
local text = table.concat(all, "\n")
check("box_starts_with_name_and_area", lines[1].text == "Square" and lines[2].text == "Town")
check("box_wraps_the_description", text:find("A wide square paved", 1, true) ~= nil
  and text:find("loud and dusty all day long.", 1, true) ~= nil)
for _, l in ipairs(lines) do
  if #l.text > hover.WIDTH - 4 then check("lines_fit_the_box", false, l.text) end
end
check("box_marks_an_exit_never_walked", text:find("Exits: e, n?", 1, true) ~= nil, text)
check("box_lists_monsters_newest_first_with_age",
  text:find("Seen: a guard (1m ago), a rat (1h ago)", 1, true) ~= nil, text)
check("box_shows_the_note", text:find("Note: bank is east", 1, true) ~= nil)
check("box_shows_the_maps_own_note", text:find("Map: Some exits are only there at times.", 1, true) ~= nil, text)
check("box_says_the_room_is_a_shop", text:find("A shop.", 1, true) ~= nil, text)
check("box_says_how_many_steps", text:find("Click to walk: 1 step", 1, true) ~= nil)
check("box_says_when_you_were_last_there", text:find("Last here 16m ago", 1, true) ~= nil, text)

lines = hover.lines(fake_mapper, 2, { now = clock, current = 2 })
all = {}
for _, l in ipairs(lines) do all[#all + 1] = l.text end
text = table.concat(all, "\n")
check("no_description_says_how_to_get_one", text:find("look here to record it", 1, true) ~= nil)
check("the_room_you_stand_in_says_so", text:find("You are here.", 1, true) ~= nil
  and not text:find("Click to walk", 1, true))
lines = hover.lines(fake_mapper, 2, { now = clock, current = 1, route = false })
check("no_way_there_says_so", lines[#lines].text == "No known way there from here.")

-- ---- the view draws the route preview, and no box over the map --------------
ui = stubs.ui()
local view = require("atlas_view")
view.set_source(fake_mapper)
local cam = view.camera()
local rect = ui.rect(0, 0, 80, 30)
view.draw(rect, "Town", nil, cam, { current = 2, hover = 1, path = { 2, 1 } })
local path_lines, floating = 0, 0
for _, d in ipairs(stubs.drawn("line")) do
  if d.opts.width == 2.5 then path_lines = path_lines + 1 end
end
for _, d in ipairs(stubs.drawn("polygon")) do
  -- Ghost boxes for exits never walked are drawn on purpose.
  if not d.opts.room and not d.opts.unwalked then floating = floating + 1 end
end
check("the_route_preview_draws_its_line", path_lines == 1, path_lines)
check("nothing_but_rooms_is_filled_on_the_map", floating == 0, floating)
check("strip_lines_fit_a_given_width", (function()
  for _, l in ipairs(hover.lines(fake_mapper, 1, { now = clock, width = 30 })) do
    if #l.text > 30 then return false end
  end
  return true
end)())
fake_mapper.list_waypoints = function() return { { name = "home", room_id = 1 } } end
check("room_marks_names_waypoints_and_places",
  view.room_marks(fake_mapper, 1, { [1] = ".bank .inn" }) == "waypoint home; places .bank, .inn",
  view.room_marks(fake_mapper, 1, { [1] = ".bank .inn" }))
check("room_marks_nil_for_an_unmarked_room", view.room_marks(fake_mapper, 2, {}) == nil)
local marked = hover.lines(fake_mapper, 1, { now = clock, width = 70, marks = "waypoint home" })
check("the_strip_shows_the_marks", marked[2].text == "Marked: waypoint home")
fake_mapper.list_waypoints = function() return {} end
local strip_lines = hover.lines(fake_mapper, 1, { now = clock, current = 2, width = 70,
  route = { steps = { "w", "n" }, rooms = { 1, 1 } } })
check("the_strip_puts_the_way_there_on_the_first_line",
  strip_lines[1].text:find("Square  -  Town", 1, true) == 1
  and strip_lines[1].text:find("click to walk: 2 steps", 1, true) ~= nil, strip_lines[1].text)

-- ---- ratings ----------------------------------------------------------------
local rating = require("atlas_rating")
check("an_unrated_area_is_wanted", rating.wants("Town", clock) == true)
rating.ask("Town", clock)
check("asking_sends_rating", sent[#sent] == "rating")
check("one_question_at_a_time", rating.wants("Town", clock) == false)
check("the_name_line_is_kept_out", rating.on_line("AREA NAME: Old Town [Skuggis]", clock) == true)
check("the_rating_line_is_kept_out", rating.on_line("AREA RATING -> Easy as Pie", clock) == true)
check("the_class_line_is_kept_out", rating.on_line(
  "Monster class range since inception: 1,200 to 45,000", clock) == true)
check("other_lines_go_through", rating.on_line("Bob says: hi", clock) == false)
check("the_boot_line_ends_it", rating.on_line(
  "Monster class range for this boot  : 1,300 to 44,000  (Average: 9,000)", clock) == true)
local got = area_info[#area_info]
check("the_answer_is_stored_on_the_area", got and got[1] == "Town" and got[2] == "rating"
  and got[3].words == "Easy as Pie" and got[3].low == 1200 and got[3].high == 45000
  and got[3].name == "Old Town" and got[3].coder == "Skuggis" and got[3].at == clock)
-- Players see no rating words or numbers in the atlas, only the name.
check("a_player_sees_no_rating_text", rating.text(town.rating) == nil)
check("a_rated_area_is_not_asked_again_soon", rating.wants("Town", clock + 60) == false)
rating.reset()
check("an_old_rating_is_asked_again", rating.wants("Town", clock + rating.REFRESH) == true)

-- An area with no rating, and a wizard's extra lines.
areas.Keep = { name = "Keep", rooms = {}, mode = "fixed", submaps = {} }
rating.ask("Keep", clock)
check("a_wizards_file_line_is_kept_out", rating.on_line("players/skuggis/keep/hall", clock) == true)
check("a_wizards_level_line_is_kept_out", rating.on_line("Recommended Player Level: 40", clock))
check("no_rating_is_kept_out", rating.on_line("This area has no rating.  Please use the idea "
  .. "command to request one.", clock) == true)
check("no_rating_is_stored_as_such", areas.Keep.rating and areas.Keep.rating.words == "No rating"
  and areas.Keep.rating.level == 40)
check("after_the_answer_lines_go_through", rating.on_line("AREA RATING -> x", clock) == false)

-- "Extreme Caution is Advised" goes on to its class lines, all kept out.
areas.Raven = { name = "Raven", rooms = {}, mode = "fixed", submaps = {} }
rating.ask("Raven", clock)
check("caution_line_kept_out", rating.on_line("AREA RATING -> Extreme Caution is Advised", clock))
check("its_class_line_kept_out_too", rating.on_line(
  "Monster class range since inception: 45 to 279,010", clock) == true)
check("and_the_boot_line", rating.on_line(
  "Monster class range for this boot  : 220 to 1,425  (Average: 652)", clock) == true)
check("caution_stored_with_its_range", areas.Raven.rating and areas.Raven.rating.low == 45
  and areas.Raven.rating.high == 279010)

-- An answer that never comes is given up.
areas.Moor = { name = "Moor", rooms = {}, mode = "fixed", submaps = {} }
rating.ask("Moor", clock)
rating.tick(clock + 10)
check("a_silent_answer_is_given_up", rating.is_asking() == false and areas.Moor.rating == nil)

-- ---- library ----------------------------------------------------------------
ui = stubs.ui()
local written = {}
ui.text = function(_, t) written[#written + 1] = t end
local library = require("atlas_library")
local e = library.entries()
local t
for _, x in ipairs(e) do if x.name == "Town" then t = x end end
check("library_counts_exits_left", t and t.left == 1, t and t.left)
found["paved"] = { { id = 1, name = "Square", area = "Town", why = "description" } }
library.set_query("paved")
library.render(ui.rect(0, 0, 100, 20))
local rows = library.rows()
local room_row
for i, r in ipairs(rows) do if r.room == 1 then room_row = i end end
check("a_search_lists_matching_rooms", room_row ~= nil
  and rows[room_row].text == "  Square (Town): description")
library.on_pointer({ kind = "up", button = "left", y = room_row })
check("clicking_a_room_shows_it_on_the_map", atlas_stub.focused == 1)
library.set_query(nil)
library.render(ui.rect(0, 0, 120, 20))
local town_line
for _, s in ipairs(written) do if s:find("^Town") then town_line = s end end
check("library_line_shows_exits_left_but_no_rating", town_line
  and town_line:find("%s1%s") and town_line:find("never%s+fixed") and not town_line:find("Easy as Pie", 1, true)
  and not town_line:find("class", 1, true), town_line)

-- Where the client draws ANSI the list is coloured: a bold header, and
-- two-thirds explored in cyan.
local coloured = {}
ui.text_ansi = function(_, t) coloured[#coloured + 1] = t end
library.render(ui.rect(0, 0, 120, 20))
ui.text_ansi = nil
local head, town_ansi = coloured[1], nil
for _, t in ipairs(coloured) do if t:find("Town", 1, true) then town_ansi = t end end
check("the_library_is_coloured", head and head:find("\27[1;4m", 1, true)
  and town_ansi and town_ansi:find("\27[96m  67%", 1, true),
  tostring(head) .. " | " .. tostring(town_ansi))

-- An area known only from the shipped map reads "unwalked" under Map.
do
  local real_areas = fake_mapper.areas
  fake_mapper.areas = function() return { "Faraway", "Town" } end
  fake_mapper.has_own_area = function(n) return n ~= "Faraway" end
  fake_mapper.shipped_room_count = function(n) return n == "Faraway" and 7 or nil end
  local lines = {}
  ui.text = function(_, t) lines[#lines + 1] = t end
  library.render(ui.rect(0, 0, 120, 20))
  local far
  for _, t in ipairs(lines) do if t:find("^Faraway") then far = t end end
  check("an_unwalked_area_says_unwalked", far and far:find("never%s+unwalked"), far)
  fake_mapper.areas, fake_mapper.has_own_area, fake_mapper.shipped_room_count = real_areas, nil, nil
end

-- Sorting and the map title's summary.
areas.Abyss = { name = "Abyss", rooms = {}, mode = "fixed", submaps = {}, last_seen = 9999,
  rating = { words = "Dangerous" } }
check("sort_takes_only_known_orders", library.set_sort("size") == false)
check("there_is_no_rating_sort", library.set_sort("rating") == false)
library.set_sort("visit")
local order = {}
for _, x in ipairs(library.entries()) do order[#order + 1] = x.name end
check("sorted_by_visit_newest_first", order[1] == "Abyss", table.concat(order, ","))
check("summary_for_the_map_title", library.summary("Town")
  == "2 rooms, 67% explored, 1 exit left", library.summary("Town"))
fake_mapper.shipped_info = function(name)
  if name == "Town" then return { realm = "Chaos", creator = "Isaiah" } end
end
check("summary_names_the_realm_and_creator", library.summary("Town")
  == "2 rooms, 67% explored, 1 exit left, Chaos, by Isaiah", library.summary("Town"))
local function names_for(q)
  local got = {}
  for _, x in ipairs(library.entries(q)) do got[#got + 1] = x.name end
  return table.concat(got, ",")
end
check("an_area_is_found_by_its_realm", names_for("chaos") == "Town", names_for("chaos"))
check("an_area_is_found_by_its_creator", names_for("isaiah") == "Town", names_for("isaiah"))
fake_mapper.shipped_info = nil

-- A room with several submaps gets one small "[+N]" tag; their names are
-- listed by entered_from, in label order.
room(5, "Inn", { out = 2 })
room(6, "Stable", { out = 2 })
rooms[2].connections.enter = 5
rooms[2].connections.stable = 6
fake_mapper.generation = function() return 2 end
ui = stubs.ui()
cam = view.camera()
view.draw(ui.rect(0, 0, 80, 30), "Town", nil, cam, { current = 1 })
local tags, texts = {}, 0
for _, d in ipairs(stubs.drawn("polygon")) do
  if not d.opts.room and not d.opts.unwalked and #d.pts == 8 then tags[#tags + 1] = d end
end
for _, d in ipairs(stubs.drawn("label")) do
  if d.text:find("Inn", 1, true) or d.text:find("Stable", 1, true) then texts = texts + 1 end
end
check("several_submaps_get_one_small_diamond", #tags == 1 and texts == 0, #tags)
local hit = tags[1] and view.pick(tags[1].pts[1], tags[1].pts[4])
check("the_diamond_picks_its_room", type(hit) == "table" and hit.entry == 2)
local l = require("atlas_layout").build("Town")
local subs = view.entered_from(l, 2, nil)
check("entered_from_lists_them_in_label_order", #subs == 2 and subs[1].label == "Inn"
  and subs[2].label == "Stable")

-- A player is not checked again on every frame, and only areas you walked
-- are looked at (never the shipped files of every area).
do
  local rating_mod = require("atlas_rating")
  rating_mod.set_wizard(nil)
  local calls = 0
  local many = {}
  for i = 1, 50 do many[i] = "Area" .. i end
  local probe = {
    areas = function() return many end,
    has_own_area = function(n) return n == "Area1" end,
    get_area = function(n) calls = calls + 1; return { name = n, rooms = {} } end,
  }
  local real_get = plugin.get
  plugin.get = function(n) if n == "mapper" then return probe end return real_get(n) end
  local w1 = rating_mod.is_wizard()
  local w2 = rating_mod.is_wizard()
  plugin.get = real_get
  check("a_player_is_not_a_wizard", w1 == false and w2 == false)
  check("only_walked_areas_are_checked_once", calls == 1, calls)
end

if failures > 0 then
  print(failures .. " failure(s)")
  os.exit(1)
end
print("atlas_details_test: all passed")
