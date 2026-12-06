-- atlas_hell: the weekly words of Rastafan's Hell cubes.
--
-- The first five levels of Hell (underdark/rooms/hell111 .. hell333, then
-- rooms/HELL2/ .. HELL5/ the same) are each a 3x3x3 cube whose exits are
-- six words: yonder, thatway, thisway, anotherway, overthere and overhere.
-- hellbase.c, which every one of them inherits, shuffles which word means
-- which way once a week (time() / one week), the same for all five, so the
-- map's words are right only in a week whose shuffle happens to be the
-- unshuffled one. In the old days you dropped a coin and walked each word
-- to see where it went.
--
-- This learns the week's words from where they lead: room hellXYZ is at
-- x (east), y (south), z (down), so a word that leads from one room to the
-- next names one compass way. It learns from the room's Room.Info (exits
-- to rooms that are loaded have their number) and from every move, and
-- the button walks each word not yet known, then back to where you were.
-- Known words stand in for n/s/e/w/u/d while you are in the cube, and for
-- the map's words on a route through it.
local M = {}

local ROOMS = "players/rastafan/underdark/rooms/"
local WEEK = 7 * 24 * 60 * 60
local MAX_PROBE_STEPS = 24

-- Compass way -> the step it takes in the cube.
local STEP = {
  east = { 1, 0, 0 }, west = { -1, 0, 0 },
  south = { 0, 1, 0 }, north = { 0, -1, 0 },
  down = { 0, 0, 1 }, up = { 0, 0, -1 },
}
local ORDER = { "north", "south", "east", "west", "up", "down" }
-- The word each way has in the room files (their comments say which):
-- what the map was built with.
local SOURCE = {
  anotherway = "north", overthere = "south", yonder = "east",
  overhere = "west", thatway = "up", thisway = "down",
}
-- What you type -> compass way.
local TYPED = {
  n = "north", s = "south", e = "east", w = "west", u = "up", d = "down",
  north = "north", south = "south", east = "east", west = "west", up = "up", down = "down",
}

-- This week's words: way -> word, and word -> way.
local words, ways, week = {}, {}, nil
-- The walk the button started: {start = path, steps = n, last = word, from = path}.
local probe = nil
local save_hook = nil

-- The level folder ("" for the first, "HELL2/" ... "HELL5/") and position
-- of cube room `path`, or nil when it is not a cube room.
local function parse(path)
  if type(path) ~= "string" then return nil end
  path = path:gsub("^/", "")
  local rest = path:sub(1, #ROOMS) == ROOMS and path:sub(#ROOMS + 1)
  if not rest then return nil end
  local level = rest:match("^(HELL[2-5]/)") or ""
  local x, y, z = rest:sub(#level + 1):match("^hell([1-3])([1-3])([1-3])$")
  if not x then return nil end
  return level, tonumber(x), tonumber(y), tonumber(z)
end

-- The cube position of room `path` (x east, y south, z down), or nil.
function M.coords(path)
  local level, x, y, z = parse(path)
  if not level then return nil end
  return x, y, z
end

-- The path of the centre room of `path`'s cube, or nil.
local function centre_of(path)
  local level = parse(path)
  return level and (ROOMS .. level .. "hell222") or nil
end

function M.in_cube(path) return M.coords(path) ~= nil end

-- Where cube room `path` is drawn: its cube's map ("Hell cube", "Hell cube
-- 2" ...), x, y and the floor around the centre (the top floor 1, the
-- bottom -1), and whether it is the centre (the way in). nil off a cube.
function M.place(path)
  local level, x, y, z = parse(path)
  if not level then return nil end
  local n = level:match("HELL(%d)")
  return "Hell cube" .. (n and (" " .. n) or ""), x - 2, y - 2, 2 - z,
    x == 2 and y == 2 and z == 2
end

function M.week_of(now) return math.floor(now / WEEK) end

-- Forget the words when the week has turned (`now`: seconds since 1970,
-- the clock the game shuffles by).
function M.tick(now)
  local w = M.week_of(now)
  if week ~= w then
    words, ways, week = {}, {}, w
    probe = nil
  end
end

-- The way word `word` took you from `from` to `to`, when those are
-- neighbours in the cube.
local function way_between(from, to)
  local l1, x1, y1, z1 = parse(from)
  local l2, x2, y2, z2 = parse(to)
  if not (l1 and l2) or l1 ~= l2 then return nil end
  for way, d in pairs(STEP) do
    if x2 - x1 == d[1] and y2 - y1 == d[2] and z2 - z1 == d[3] then return way end
  end
  return nil
end

-- The compass way from cube room `from` to its neighbour `to` ("north",
-- ...), or nil: the same every week, whatever the words.
function M.way_to(from, to) return way_between(from, to) end

local SHORT = { north = "n", south = "s", east = "e", west = "w", up = "u", down = "d" }

-- The map direction ("n", "u", ...) of an exit between rooms `from` and
-- `to`, for placing the cubes, or nil when it is none of theirs: a step
-- inside a cube goes its compass way; a way into a cube, out of one or
-- from one level's cube to the next is an "enter", so each cube is drawn
-- whole on a map of its own (the Portal of Evil's hidden 'south' would
-- otherwise sit where the first cube's north room belongs).
function M.map_dir(from, to)
  local l1, l2 = parse(from), parse(to)
  if not (l1 or l2) then return nil end
  if l1 and l2 and l1 == l2 then
    local way = way_between(from, to)
    return way and SHORT[way] or nil
  end
  return "enter"
end

-- How to name an exit from cube room `from` to `to`: "north (yonder)",
-- "north (?)" while the week's word is not known, or nil off the cube.
function M.exit_label(from, to)
  local way = way_between(from, to)
  if not way then return nil end
  return way .. " (" .. (words[way] or "?") .. ")"
end

-- Learn that `word` leads from cube room `from` to `to`. True when it was new.
function M.learn_move(from, to, word)
  if not (word and SOURCE[word]) then return false end
  local way = way_between(from, to)
  if not way or words[way] == word then return false end
  -- A word means one way all week: a word taken for another way before was
  -- a mistake (a move the room forced on you), so the new one replaces it.
  if ways[word] then words[ways[word]] = nil end
  if words[way] then ways[words[way]] = nil end
  words[way], ways[word] = word, way
  if save_hook then save_hook() end
  return true
end

-- Learn from the exits of cube room `path`: `dests` maps word -> room
-- number (0 when the game did not say), `path_of` gives a number's path.
function M.learn_room(path, dests, path_of)
  local n = 0
  for word, dest in pairs(dests or {}) do
    local to = (tonumber(dest) or 0) > 0 and path_of(dest)
    if to and M.learn_move(path, to, word) then n = n + 1 end
  end
  return n
end

-- This week's word for compass way `way`, or nil.
function M.word(way) return words[way] end

-- What to send for typed `input` in the cube, or nil to send it as typed.
function M.translate(input)
  local way = TYPED[input]
  return way and words[way] or nil
end

-- What to send for a map step `step` taken in the cube, nil when this
-- week's word for it is not known. When the step goes from cube room
-- `from` to its neighbour `to`, it is the week's word for that way, whatever
-- word the map holds (the room files' for shipped rooms, an older week's
-- for walked ones). Else a word is taken as the room files'.
function M.route_step(step, from, to)
  local way = from and to and way_between(from, to)
  if way then return words[way] end
  if to and not M.in_cube(to) then return step end
  way = SOURCE[step]
  if not way then return step end
  return words[way]
end

-- The ways whose word is not known yet.
function M.missing()
  local out = {}
  for _, way in ipairs(ORDER) do
    if not words[way] then out[#out + 1] = way end
  end
  return out
end

function M.known_count() return 6 - #M.missing() end

-- "north=anotherway, ..." for what is known.
function M.describe()
  local out = {}
  for _, way in ipairs(ORDER) do
    if words[way] then out[#out + 1] = way .. "=" .. words[way] end
  end
  return table.concat(out, ", ")
end

-- Kept between sessions: {week = n, words = {way = word}}.
function M.export() return { week = week, words = words } end

function M.import(t, now)
  M.tick(now)
  if type(t) ~= "table" or t.week ~= week or type(t.words) ~= "table" then return end
  for way, word in pairs(t.words) do
    if STEP[way] and SOURCE[word] then words[way], ways[word] = word, way end
  end
end

function M.on_change(fn) save_hook = fn end

-- The button's walk -------------------------------------------------------

-- The word that takes you one step from cube room `path` towards `goal`
-- (a cube path), from the known words, or nil.
local function step_towards(path, goal)
  local l1, x, y, z = parse(path)
  local l2, gx, gy, gz = parse(goal)
  if not (l1 and l2) or l1 ~= l2 then return nil end
  local want = {
    gx > x and "east" or gx < x and "west" or nil,
    gy > y and "south" or gy < y and "north" or nil,
    gz > z and "down" or gz < z and "up" or nil,
  }
  for i = 1, 3 do
    if want[i] and words[want[i]] then return words[want[i]] end
  end
  return nil
end

-- The next word to send while finding the week's words from cube room
-- `path` with exits `dests` (word -> number): a word not known yet, else
-- a known one towards the centre (which has all six), else nil.
local function next_probe_word(path, dests)
  local unknown = {}
  for word in pairs(dests or {}) do
    if SOURCE[word] and not ways[word] then unknown[#unknown + 1] = word end
  end
  table.sort(unknown)
  if unknown[1] then return unknown[1] end
  return step_towards(path, centre_of(path))
end

function M.probing() return probe ~= nil end

-- Start the walk from cube room `path`. Returns the first word to send, or
-- nil with why not.
function M.start_probe(path, dests)
  if not M.in_cube(path) then return nil, "not in the Hell cube" end
  if #M.missing() == 0 then return nil, "already known" end
  probe = { start = path, steps = 0 }
  return M.probe_step(path, dests)
end

-- After arriving in room `path` (exits `dests`) during the walk: learn the
-- move just made and give the next word to send, or nil when it is done
-- (with "done", "back" or why it stopped).
function M.probe_step(path, dests, path_of)
  if not probe then return nil, "idle" end
  if probe.last and probe.from then M.learn_move(probe.from, path, probe.last) end
  if path_of then M.learn_room(path, dests, path_of) end
  if not M.in_cube(path) then
    probe = nil
    return nil, "left the cube"
  end
  if probe.steps >= MAX_PROBE_STEPS then
    probe = nil
    return nil, "gave up"
  end
  local word
  if #M.missing() > 0 then
    word = next_probe_word(path, dests)
  elseif path ~= probe.start then
    word = step_towards(path, probe.start)
  else
    probe = nil
    return nil, "back"
  end
  if not word then
    probe = nil
    return nil, "stuck"
  end
  probe.steps = probe.steps + 1
  probe.last, probe.from = word, path
  return word
end

function M.stop_probe() probe = nil end

-- Speedwalk places no walk can pin: their way in crosses the cubes, so
-- their walk is empty and the map walks you there. Place -> room path.
local PLACES = { hell6 = ROOMS .. "HELL6/hell60" }
function M.place_path(name) return PLACES[name] end

-- For tests: forget everything.
function M.reset()
  words, ways, week, probe = {}, {}, nil, nil
end

return M
