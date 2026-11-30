-- mapper room text: descriptions read from the game's output, monsters seen
-- in a room, room notes, and the room search the atlas library uses.
package.path = "3scapes/?.lua;generic/?.lua;" .. package.path

local failures = 0
local function check(name, ok, detail)
  print("CASE " .. name .. ": " .. (ok and "PASS" or ("FAIL" .. (detail and (" - " .. tostring(detail)) or ""))))
  if not ok then failures = failures + 1 end
end

-- ---- stubs ------------------------------------------------------------------
local clock = 1000
lera = { time = function() return clock end }
local stored = nil
store = {
  load = function() end,
  get = function() return stored end,
  set = function(d) stored = d end,
  save = function() end,
  path = function() return "/tmp" end,
}
local ri_state = { room = nil, room_id = nil, area = nil, exits = {}, dest = {}, monsters = {} }
local ri_callbacks, ri_contents = {}, {}
local fake_roominfo = {
  room = function() return ri_state.room end,
  room_id = function() return ri_state.room_id end,
  area = function() return ri_state.area end,
  exits = function() return ri_state.exits end,
  exit_destinations = function() return ri_state.dest end,
  is_synced = function() return ri_state.room_id ~= nil end,
  monsters = function() return ri_state.monsters end,
  on_room_change = function(fn) ri_callbacks[#ri_callbacks + 1] = fn; return #ri_callbacks end,
  off_room_change = function() return true end,
  on_room_contents = function(fn) ri_contents[#ri_contents + 1] = fn; return #ri_contents end,
  off_room_contents = function() return true end,
}
plugin = { get = function(name)
  if name == "roominfo" then return fake_roominfo end
end }
ui = { box = function() end, rect = function(x, y, w, h) return { x = x, y = y, w = w, h = h } end,
  text = function() end }
local real_require = require
require = function(name)
  if name == "command" then return { register = function() return 1 end, unregister = function() return true end } end
  return real_require(name)
end

local function fresh(saved)
  package.loaded["mapper"] = nil
  stored = saved
  ri_callbacks, ri_contents = {}, {}
  local mp = require("mapper")
  mp.on_load()
  return mp
end

local function enter(id, name, area, exits, dest)
  ri_state.room_id, ri_state.room, ri_state.area = id, name, area
  ri_state.exits, ri_state.dest = exits or {}, dest or {}
  for _, fn in ipairs(ri_callbacks) do fn(name, nil) end
end

local function lines(mp, list)
  for _, l in ipairs(list) do
    local back = mp.on_line(l)
    if back ~= l then error("on_line changed a line: " .. tostring(l)) end
  end
end

local function contents(monsters)
  ri_state.monsters = monsters
  for _, fn in ipairs(ri_contents) do fn() end
end

local mp = fresh(nil)

-- ---- look: the description of the room you stand in ------------------------
enter(10, "Road in the Forest", "Forest", { "south", "northeast" }, { south = 11 })
mp.on_input("look")
lines(mp, {
  "            O-",
  "           /",
  "          @",
  "\27[32mThe road winds between tall oaks whose crowns meet\27[0m",
  "overhead.  Moss covers the stones.",
  "    There are two obvious exits: south, northeast",
  "A wolf.",
})
local r = mp.get_room(10)
check("look_records_the_description_without_the_exit_art",
  r.desc == "The road winds between tall oaks whose crowns meet overhead. Moss covers the stones.",
  r.desc)
check("look_stamps_when_it_was_read", r.desc_at == 1000)

-- ---- a move whose Room.Info comes before the text --------------------------
clock = 1010
mp.on_input("south")
lines(mp, { "You walk south." })
enter(11, "Old Bridge", "Forest", { "north" }, { north = 10 })
lines(mp, {
  "d/fantasy/eforest/bridge Old Bridge (n) [2524]",
  "A bridge of grey stone spans the stream.",
  "    There is one obvious exit: north",
})
check("a_move_records_the_new_rooms_text_only",
  mp.get_room(11).desc == "A bridge of grey stone spans the stream.", mp.get_room(11).desc)
check("the_room_left_keeps_its_own", mp.get_room(10).desc:find("^The road") ~= nil)

-- ---- a move whose text comes before its Room.Info ---------------------------
clock = 1020
mp.on_input("east")
lines(mp, {
  "A quiet glade, sunlit and still.",
  "    No obvious exits.",
})
check("text_before_room_info_waits", mp.get_room(11).desc == "A bridge of grey stone spans the stream.")
clock = 1021
enter(12, "Glade", "Forest", {}, {})
check("text_before_room_info_goes_to_the_room_that_follows",
  mp.get_room(12) and mp.get_room(12).desc == "A quiet glade, sunlit and still.",
  mp.get_room(12) and mp.get_room(12).desc)

-- ---- too late: an old text goes nowhere ------------------------------------
clock = 1030
mp.on_input("climb")
lines(mp, { "Branches everywhere.", "    There is one obvious exit: down" })
clock = 1040
enter(13, "Treetop", "Forest", { "down" }, { down = 12 })
check("a_stale_text_is_not_given_to_a_later_room", mp.get_room(13).desc == nil)

-- ---- brief mode: only the room's name, no description ----------------------
clock = 1050
mp.on_input("down")
enter(12, "Glade", "Forest", {}, {})
lines(mp, { "Glade", "    No obvious exits." })
check("brief_mode_keeps_the_description_already_known",
  mp.get_room(12).desc == "A quiet glade, sunlit and still.")

-- ---- monsters seen ----------------------------------------------------------
clock = 1060
contents({ "a wolf", "a bear" })
local seen = mp.get_room(12).seen
check("monsters_seen_are_recorded_with_the_time",
  seen and seen["a wolf"] == 1060 and seen["a bear"] == 1060)
clock = 1070
contents({ "a wolf" })
check("seeing_one_again_moves_its_time", mp.get_room(12).seen["a wolf"] == 1070
  and mp.get_room(12).seen["a bear"] == 1060)
local many = {}
for i = 1, 20 do many[i] = "rat " .. i end
clock = 1080
contents(many)
local n = 0
for _ in pairs(mp.get_room(12).seen) do n = n + 1 end
check("a_room_keeps_at_most_twelve_monsters", n == 12, n)

-- ---- notes ------------------------------------------------------------------
check("set_room_note", mp.set_room_note(11, "troll under it") == true
  and mp.get_room(11).note == "troll under it")
mp.set_room_note(11, "")
check("an_empty_note_clears_it", mp.get_room(11).note == nil)
mp.set_room_note(11, "troll under it")
check("a_note_on_an_unknown_room_fails", mp.set_room_note(999, "x") == false)

-- ---- search -----------------------------------------------------------------
local hits = mp.search_rooms("grey stone")
check("search_finds_a_description", #hits == 1 and hits[1].id == 11 and hits[1].why == "description")
hits = mp.search_rooms("troll")
check("search_finds_a_note", #hits == 1 and hits[1].id == 11 and hits[1].why == "note")
hits = mp.search_rooms("RAT 15")
check("search_finds_a_monster_seen_ignoring_case", #hits == 1 and hits[1].id == 12
  and hits[1].why == "monster: rat 15")
hits = mp.search_rooms("bridge")
check("search_finds_a_name", #hits >= 1 and hits[1].id == 11 and hits[1].why == "name")

-- ---- saved and loaded -------------------------------------------------------
mp.save()
mp = fresh(stored)
r = mp.get_room(11)
check("text_and_notes_survive_a_reload", r.desc == "A bridge of grey stone spans the stream."
  and r.note == "troll under it" and mp.get_room(12).seen["rat 15"] == 1080)

if failures > 0 then
  print(failures .. " failure(s)")
  os.exit(1)
end
print("mapper_text_test: all passed")
