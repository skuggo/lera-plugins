-- atlas_layout: where each room of an area sits on its map.
--
-- The layout is computed from mapper's rooms and links every time, never
-- stored: the first room at the origin, compass steps one cell, up/down one
-- floor. A room whose spot is taken moves to the nearest free one and its
-- link draws as a long connector. Rooms reached by enter/in or a special
-- link form an interior submap; out/leave return to the parent. Hand edits
-- (area.hand: room id -> submap name, "" for the main map, and
-- area.submaps: name -> {label}) persist in mapper's area record and win
-- over every automatic rule.
local M = {}

local source = nil
-- Layouts are rebuilt only when mapper's map or a hand edit changed:
-- area name -> {gen, hand_gen, layout}.
local cache = {}
-- area name -> {hand_gen, mode, layout}: the last layout, which the next one
-- starts from so rooms keep their place.
local previous = {}
local hand_gen = 0
-- Area name -> {room id = true}: rooms an "enter" or magic link reaches that
-- stay on their map, because the submap they would start holds more of
-- the area than the map it opens from (an "in" into a whole cave system).
local kept_in = {}
-- Whether small interiors are drawn on the map they open from (M.inline):
-- a boolean, or a function giving one.
local inline_on = false
local function inline_now()
  if type(inline_on) == "function" then return inline_on() == true end
  return inline_on == true
end

-- Forget area `name`'s layout and the places its rooms kept, so the next
-- draw lays it out afresh ('/atlas relayout').
function M.forget(name)
  cache[name] = nil
  previous[name] = nil
  kept_in[name] = nil
end

-- The room source: mapper, or a stand-in for tests.
function M.set_source(src)
  source = src
end

local function src()
  return source or (plugin and plugin.get and plugin.get("mapper"))
end

local STEP = {
  n = { 0, -1, 0 }, s = { 0, 1, 0 }, e = { 1, 0, 0 }, w = { -1, 0, 0 },
  ne = { 1, -1, 0 }, nw = { -1, -1, 0 }, se = { 1, 1, 0 }, sw = { -1, 1, 0 },
  north = { 0, -1, 0 }, south = { 0, 1, 0 }, east = { 1, 0, 0 }, west = { -1, 0, 0 },
  northeast = { 1, -1, 0 }, northwest = { -1, -1, 0 },
  southeast = { 1, 1, 0 }, southwest = { -1, 1, 0 },
  u = { 0, 0, 1 }, up = { 0, 0, 1 }, d = { 0, 0, -1 }, down = { 0, 0, -1 },
}
-- Slopes: "up"/"down" joined to a compass point ("downsouthwest",
-- "upne") are one step and one floor.
local COMPASS = { n = "s", s = "n", e = "w", w = "e", ne = "sw", sw = "ne", nw = "se", se = "nw",
  north = "south", south = "north", east = "west", west = "east", northeast = "southwest",
  southwest = "northeast", northwest = "southeast", southeast = "northwest" }
for dir, back in pairs(COMPASS) do
  local flat = STEP[dir]
  STEP["up" .. dir] = { flat[1], flat[2], 1 }
  STEP["down" .. dir] = { flat[1], flat[2], -1 }
end
local INTO = { enter = true, ["in"] = true }
local OUT_OF = { out = true, leave = true, exit = true }
-- A room pushed further than this from where its link points does not fit
-- its map: it starts a submap of its own.
local TANGLE = 3
-- Compass order keeps the layout the same from one build to the next.
local RANK = { n = 1, ne = 2, e = 3, se = 4, s = 5, sw = 6, w = 7, nw = 8, u = 9, up = 9,
  d = 10, down = 10 }

local function key(sub, x, y, z)
  return (sub or "") .. ":" .. x .. "," .. y .. "," .. z
end

local BACK = { n = "s", s = "n", e = "w", w = "e", ne = "sw", sw = "ne", nw = "se", se = "nw",
  north = "s", south = "n", east = "w", west = "e", northeast = "sw", southwest = "ne",
  northwest = "se", southeast = "nw", u = "d", up = "d", d = "u", down = "u" }
for dir, back in pairs(COMPASS) do
  BACK["up" .. dir] = "down" .. back
  BACK["down" .. dir] = "up" .. back
end
-- While an area is laid out: room id -> the compass links other rooms
-- record into it ({dir back, from}). The mapper keeps a link only on the
-- room walked from, so a room entered from the far side would otherwise
-- know nothing of its neighbour.
local incoming = {}

-- Every way out of room `id`: listed exits, the way back along compass links
-- recorded only on the other room, then learned links.
-- What an exit's direction really is, for placing (the Hell cube's words
-- go a fixed compass way whatever they are called this week): set by the
-- atlas, (room, dir, dest) -> dir.
local dir_hook = nil
function M.set_dir_hook(fn) dir_hook = fn end

-- Rooms whose place the atlas fixes (the Hell cubes, from their room
-- numbers): (room) -> submap, x, y, z, is_entrance, or nil.
local fixed_hook = nil
function M.set_fixed_hook(fn)
  fixed_hook = fn
  cache, previous = {}, {}
end

-- A room's exit words in a fixed order: the compass round, up, down, then
-- the rest by name. pairs() order changes from run to run (string hashing
-- is seeded per process), and the first way is placed first, so the same
-- area came out differently each time (Buried Trailer, Kimlark).
local WORD_RANK = {}
for i, w in ipairs({ "north", "n", "northeast", "ne", "east", "e", "southeast", "se",
                     "south", "s", "southwest", "sw", "west", "w", "northwest", "nw",
                     "up", "u", "down", "d" }) do
  WORD_RANK[w] = i
end

local function sorted_words(conn)
  local words = {}
  for word in pairs(conn) do words[#words + 1] = word end
  table.sort(words, function(a, b)
    local ra, rb = WORD_RANK[a] or 1000, WORD_RANK[b] or 1000
    if ra ~= rb then return ra < rb end
    return tostring(a) < tostring(b)
  end)
  return words
end

local function edges_of(m, id)
  local out = {}
  local room = m.get_room(id)
  local conn = room and room.connections or {}
  local taken = {}
  for _, word in ipairs(sorted_words(conn)) do
    local dest = conn[word]
    local dir = dir_hook and dir_hook(id, word, dest) or word
    out[#out + 1] = { dir = dir, to = dest, kind = "exit" }
    -- BACK twice turns "north" into "n", the form the way back uses.
    taken[BACK[dir] and BACK[BACK[dir]] or dir] = true
    taken[dest] = true
  end
  for _, b in ipairs(incoming[id] or {}) do
    if not taken[b.dir] and not taken[b.to] then
      out[#out + 1] = { dir = b.dir, to = b.to, kind = "exit" }
      taken[b.dir] = true
    end
  end
  for _, link in ipairs(m.links and m.links(id) or {}) do
    -- An exit there only some of the time, already walked: the exit is the line.
    -- An action that leaves you here (drink water) is no way anywhere.
    if link.kind ~= "stay" and not (link.kind == "conditional" and taken[link.to]) then
      local dir = dir_hook and dir_hook(id, link.command, link.to) or link.command
      out[#out + 1] = { dir = dir, to = link.to, kind = link.kind,
        command = link.command, usable = link.usable }
    end
  end
  table.sort(out, function(a, b)
    local ra, rb = RANK[a.dir] or 50, RANK[b.dir] or 50
    if ra ~= rb then return ra < rb end
    if a.dir ~= b.dir then return a.dir < b.dir end
    return a.to < b.to
  end)
  return out
end

-- The cells r steps out from a spot, closest first in a fixed order; built
-- once per distance.
local rings = {}
local function ring_of(r)
  if rings[r] then return rings[r] end
  local ring = {}
  for dy = -r, r do
    for dx = -r, r do
      if math.max(math.abs(dx), math.abs(dy)) == r then ring[#ring + 1] = { dx, dy } end
    end
  end
  table.sort(ring, function(a, b)
    local da, db = a[1] * a[1] + a[2] * a[2], b[1] * b[1] + b[2] * b[2]
    if da ~= db then return da < db end
    if a[2] ~= b[2] then return a[2] < b[2] end
    return a[1] < b[1]
  end)
  rings[r] = ring
  return ring
end

-- The free cell nearest (x, y) on floor z of `sub`: rings outward, closest
-- first, in a fixed order.
local function nearest_free(occ, sub, x, y, z)
  if not occ[key(sub, x, y, z)] then return x, y end
  for r = 1, 64 do
    for _, d in ipairs(ring_of(r)) do
      if not occ[key(sub, x + d[1], y + d[2], z)] then return x + d[1], y + d[2] end
    end
  end
  return x, y
end

-- The hand-set submap of room `id`: a name, false for the main map, nil
-- when the automatic rules decide.
local function hand_of(area, id)
  local h = area.hand and area.hand[tostring(id)]
  if h == nil then return nil end
  if h == "" then return false end
  return h
end

-- A submap name not used yet in this layout, from a room name.
local function fresh_name(l, base)
  local name, n = base, 1
  while l.submaps[name] do
    n = n + 1
    name = base .. " " .. n
  end
  return name
end

-- Which submap room `to` belongs in when reached from `from` by edge `e`,
-- and whether it starts that submap. Hand edits first; grid areas keep
-- everything on one map.
-- A submap's name: its first room's, or for a room with no name of its own
-- (one the game names at random) the way in: "via east".
local function submap_base(m, e)
  local room = m.get_room(e.to)
  local name = room and room.name
  if name and name ~= "" and name ~= "Unknown" then return name end
  return "via " .. (e.command or e.dir or tostring(e.to))
end

-- Whether room `to` leads straight back to room `from` by a way that is not
-- a way out ('page1' back from page 2, not a cellar's 'out').
local function leads_back(m, to, from)
  local r = m.get_room(to)
  for dir, dest in pairs(r and r.connections or {}) do
    if dest == from and not OUT_OF[dir] then return true end
  end
  for _, link in ipairs(m.links and m.links(to) or {}) do
    if link.to == from and not OUT_OF[link.command] then return true end
  end
  return false
end

-- Whether room `id` has no compass or up/down exit: a page of a book.
local function no_steps(m, id)
  local r = m.get_room(id)
  for dir in pairs(r and r.connections or {}) do
    if STEP[dir] then return false end
  end
  return true
end

local function target_submap(l, area, m, from, e, grid)
  local hand = hand_of(area, e.to)
  if hand == false then return nil, false end
  if hand then return hand, l.submaps[hand] == nil end
  local here = l.rooms[from].submap
  if grid then return here, false end
  if OUT_OF[e.dir] then return here and l.submaps[here].parent or nil, false end
  if kept_in[area.name] and kept_in[area.name][e.to] then return here, false end
  -- Inside a submap, a named way between rooms with no compass exits that
  -- leads straight back (a book's 'page2' and 'page1') turns a page, not
  -- into a submap of its own. Rooms with steps (an ocean's 'dive' and
  -- 'swim') keep their own way.
  if here and not INTO[e.dir] and e.kind ~= "gated" and no_steps(m, from) and no_steps(m, e.to)
      and leads_back(m, e.to, from) then
    return here, false
  end
  if INTO[e.dir] or e.kind == "special" or e.kind == "gated" or (not STEP[e.dir] and e.kind == "exit") then
    return fresh_name(l, submap_base(m, e)), true
  end
  return here, false
end

local function new_submap(l, area, name, entrance, parent)
  local saved = area.submaps and area.submaps[name]
  l.submaps[name] = { rooms = {}, entrance = entrance, parent = parent,
    label = saved and saved.label or name, hand = saved and saved.hand or nil }
end

-- Put room `id` at (x, y, z) of `sub`.
local function place(l, occ, id, sub, x, y, z)
  l.rooms[id] = { x = x, y = y, z = z, submap = sub }
  occ[key(sub, x, y, z)] = id
  if sub then l.submaps[sub].rooms[id] = true end
end

-- Where room `e.to` goes when reached from `id` by edge `e`: its submap,
-- the spot its link points at, and whether that submap starts with it.
local function aim(l, occ, area, m, id, e, grid)
  local here = l.rooms[id]
  local sub, starts = target_submap(l, area, m, id, e, grid)
  if starts then return sub, 0, 0, 0, true end
  if sub ~= here.submap then
    local x, y = nearest_free(occ, sub, 0, 0, 0)
    return sub, x, y, 0, false
  end
  local step = STEP[e.dir] or { 1, 0, 0 }
  return sub, here.x + step[1], here.y + step[2], here.z + step[3], false
end

local function connect(l, id, e)
  local here, placed = l.rooms[id], l.rooms[e.to]
  local step = STEP[e.dir]
  local exact = step and placed.submap == here.submap and placed.x == here.x + step[1]
    and placed.y == here.y + step[2] and placed.z == here.z + step[3]
  l.connectors[#l.connectors + 1] = { from = id, to = e.to, kind = e.kind,
    command = e.command, dir = e.dir, long = not exact and placed.submap == here.submap,
    cross = placed.submap ~= here.submap, usable = e.usable ~= false }
end

-- Place the rooms reachable from `start` (a room, or a list of rooms) inside
-- `area`, breadth first. A room whose spot is taken waits in `waiting` until
-- everything that fits has been placed, so it moves aside only as far as it
-- really must. Compass steps go first; stairs, "enter" and magic links are
-- followed only once no compass step is left. So a room that compass steps
-- also reach stays on that floor and in that map (an "up" a slope, a portal
-- into a room you can also walk to), and only rooms reached by stairs alone
-- start a new floor, by enter or magic alone a new submap.
local function level(e)
  local step = STEP[e.dir]
  return step and step[3] == 0 and not INTO[e.dir]
end
local function flood(l, occ, area, m, start, grid, waiting)
  -- A copy of the start list (unpack fails past a few thousand rooms).
  local queue = {}
  if type(start) == "table" then
    for i = 1, #start do queue[i] = start[i] end
  else
    queue[1] = start
  end
  local head = 1
  local stairs = {}
  local function take(id, e)
    local sub, x, y, z, starts = aim(l, occ, area, m, id, e, grid)
    if starts then new_submap(l, area, sub, e.to, l.rooms[id].submap) end
    if starts or not occ[key(sub, x, y, z)] then
      place(l, occ, e.to, sub, x, y, z)
      queue[#queue + 1] = e.to
    elseif grid then
      -- A grid keeps every room on its map; a taken cell moves it aside.
      local fx, fy = nearest_free(occ, sub, x, y, z)
      place(l, occ, e.to, sub, fx, fy, z)
      queue[#queue + 1] = e.to
    else
      waiting[#waiting + 1] = { from = id, edge = e }
    end
  end
  repeat
    while queue[head] do
      local id = queue[head]
      head = head + 1
      for _, e in ipairs(edges_of(m, id)) do
        if area.rooms[e.to] and e.to ~= id then
          if not l.rooms[e.to] then
            if not level(e) then
              stairs[#stairs + 1] = { id = id, e = e }
            else
              take(id, e)
            end
          end
          if l.rooms[e.to] then connect(l, id, e) end
        end
      end
    end
    -- No compass step left: climb the stairs whose room is still unplaced.
    local pending = stairs
    stairs = {}
    for _, s in ipairs(pending) do
      if not l.rooms[s.e.to] then take(s.id, s.e) end
      if l.rooms[s.e.to] then connect(l, s.id, s.e) end
    end
  until not queue[head]
end

-- Place the rooms that waited: the nearest free spot, or a submap of their
-- own when that is too far from where their link points.
local function place_waiting(l, occ, area, m, grid, waiting)
  local i = 1
  while waiting[i] do
    local w = waiting[i]
    i = i + 1
    local id, e = w.from, w.edge
    if not l.rooms[e.to] then
      local sub, x, y, z = aim(l, occ, area, m, id, e, grid)
      local fx, fy = nearest_free(occ, sub, x, y, z)
      if math.max(math.abs(fx - x), math.abs(fy - y)) > TANGLE and hand_of(area, e.to) == nil then
        sub = fresh_name(l, submap_base(m, e))
        new_submap(l, area, sub, e.to, l.rooms[id].submap)
        fx, fy, z = 0, 0, 0
      end
      place(l, occ, e.to, sub, fx, fy, z)
      connect(l, id, e)
      flood(l, occ, area, m, e.to, grid, waiting)
    else
      connect(l, id, e)
    end
  end
end

-- The layout of area `name`: rooms {id = {x, y, z, submap}}, submaps
-- {name = {rooms, entrance, label, parent}}, connectors {{from, to, kind,
-- command, dir, long, cross}}. nil for an unknown area.
function M.build(name)
  local m = src()
  local area = m and m.get_area(name)
  if not area then return nil end
  -- The panel asks several times a frame; reuse until something changed.
  local gen = m.generation and m.generation(name)
  local hit = cache[name]
  local on = inline_now()
  if gen and hit and hit.gen == gen and hit.hand_gen == hand_gen and hit.inline == on then
    return hit.layout
  end
  local l = M.compute(name, m, area)
  -- The next layout starts from this one, before interiors are moved in.
  previous[name] = { hand_gen = hand_gen, mode = area.mode, layout = l }
  if on then l = M.inline(l) end
  if gen then cache[name] = { gen = gen, hand_gen = hand_gen, layout = l, inline = on } end
  return l
end

-- Draw small interiors on the map they open from (setting "interiors"):
-- true, false, or a function read at each build.
function M.set_inline(on)
  inline_on = on
end

-- How far from its door an interior may be placed, in cells.
local INLINE_REACH = 6

-- Where interior `cells` (offsets from its entrance) fits on map `target`
-- near `o` (the door room): an entrance spot whose every cell is free with
-- a free cell all round it, nearest first. nil when none within reach.
local function inline_spot(occ, target, o, cells, ok)
  local near = {}
  for _, c in ipairs(cells) do
    for dx = -1, 1 do
      for dy = -1, 1 do near[#near + 1] = { c[1] + dx, c[2] + dy, c[3] } end
    end
  end
  for r = 2, INLINE_REACH do
    local ring = {}
    for dx = -r, r do
      for dy = -r, r do
        if math.max(math.abs(dx), math.abs(dy)) == r then ring[#ring + 1] = { dx, dy } end
      end
    end
    -- Nearest first, then a fixed order so the map is the same each build.
    table.sort(ring, function(a, b)
      local da, db = a[1] * a[1] + a[2] * a[2], b[1] * b[1] + b[2] * b[2]
      if da ~= db then return da < db end
      if a[2] ~= b[2] then return a[2] < b[2] end
      return a[1] < b[1]
    end)
    for _, d in ipairs(ring) do
      local ax, ay = o.x + d[1], o.y + d[2]
      local fits = true
      for _, c in ipairs(near) do
        if occ[key(target, ax + c[1], ay + c[2], o.z + c[3])] then fits = false; break end
      end
      if fits and ok(ax, ay, o.z) then return ax, ay, o.z end
    end
  end
  return nil
end

-- Layout `l` with its automatic submaps moved onto the map they open from,
-- each beside its door room with its shape kept; one that does not fit
-- (or a hand-made one) stays a submap. A new table; `l` is not changed.
function M.inline(l)
  local out = { rooms = {}, submaps = {}, connectors = {} }
  for id, r in pairs(l.rooms) do
    out.rooms[id] = { x = r.x, y = r.y, z = r.z, submap = r.submap }
  end
  for sub, info in pairs(l.submaps) do
    out.submaps[sub] = { rooms = {}, entrance = info.entrance, parent = info.parent,
      label = info.label, hand = info.hand }
  end
  local occ = {}
  for id, r in pairs(out.rooms) do occ[key(r.submap, r.x, r.y, r.z)] = id end
  -- Outer submaps first, so an inner one can follow its parent onto a map.
  local function depth(sub)
    local d, p = 0, out.submaps[sub] and out.submaps[sub].parent
    while p and d < 50 do d = d + 1; p = out.submaps[p] and out.submaps[p].parent end
    return d
  end
  local order = {}
  for sub in pairs(out.submaps) do order[#order + 1] = sub end
  table.sort(order, function(a, b)
    local da, db = depth(a), depth(b)
    if da ~= db then return da < db end
    return a < b
  end)
  for _, sub in ipairs(order) do
    local info = out.submaps[sub]
    local entrance = info.entrance and out.rooms[info.entrance]
    -- The door: the first room on the parent's map with a link into it.
    local door
    if entrance and not info.hand then
      for _, c in ipairs(l.connectors) do
        local from = out.rooms[c.from]
        if c.to == info.entrance and from and from.submap == info.parent
            and (not door or c.from < door) then
          door = c.from
        end
      end
    end
    if door then
      local cells, ids = {}, {}
      for id, r in pairs(out.rooms) do
        if r.submap == sub then
          ids[#ids + 1] = id
          cells[#cells + 1] = { r.x - entrance.x, r.y - entrance.y, r.z - entrance.z }
        end
      end
      local o = out.rooms[door]
      -- Every link between the interior and the map it joins must stay
      -- short, not only the door's: one that leads out far away would
      -- cross the map.
      local inside = {}
      for _, id in ipairs(ids) do inside[id] = true end
      local outer = {}
      for _, c in ipairs(l.connectors) do
        local a, b = c.from, c.to
        if inside[b] and not inside[a] then a, b = b, a end
        local other = out.rooms[b]
        if inside[a] and not inside[b] and other and other.submap == info.parent then
          outer[#outer + 1] = { a, other }
        end
      end
      local function short(ax, ay, az)
        for _, pair in ipairs(outer) do
          local r = out.rooms[pair[1]]
          local x, y = ax + (r.x - entrance.x), ay + (r.y - entrance.y)
          if math.max(math.abs(x - pair[2].x), math.abs(y - pair[2].y)) > INLINE_REACH then
            return false
          end
        end
        return true
      end
      local ax, ay, az = inline_spot(occ, info.parent, o, cells, short)
      if ax then
        local ex, ey, ez = entrance.x, entrance.y, entrance.z
        for _, id in ipairs(ids) do
          local r = out.rooms[id]
          occ[key(r.submap, r.x, r.y, r.z)] = nil
          r.x, r.y, r.z = ax + (r.x - ex), ay + (r.y - ey), az + (r.z - ez)
          r.submap = info.parent
          occ[key(r.submap, r.x, r.y, r.z)] = id
        end
        for _, other in pairs(out.submaps) do
          if other.parent == sub then other.parent = info.parent end
        end
        out.submaps[sub] = nil
      end
    end
  end
  for id, r in pairs(out.rooms) do
    if r.submap and out.submaps[r.submap] then out.submaps[r.submap].rooms[id] = true end
  end
  for _, c in ipairs(l.connectors) do
    local here, placed = out.rooms[c.from], out.rooms[c.to]
    local n = {}
    for k, v in pairs(c) do n[k] = v end
    if here and placed then
      local step = STEP[c.dir]
      local exact = step and placed.submap == here.submap and placed.x == here.x + step[1]
        and placed.y == here.y + step[2] and placed.z == here.z + step[3]
      n.long = not exact and placed.submap == here.submap
      n.cross = placed.submap ~= here.submap
    end
    out.connectors[#out.connectors + 1] = n
  end
  return out
end

-- Lay area `name` out afresh.
-- Room id -> the compass links other rooms of `area` record into it.
local function incoming_of(m, area)
  local back = {}
  for id in pairs(area.rooms) do
    local room = m.get_room(id)
    for dir, dest in pairs(room and room.connections or {}) do
      if BACK[dir] and area.rooms[dest] and dest ~= id then
        back[dest] = back[dest] or {}
        table.insert(back[dest], { dir = BACK[dir], to = id })
      end
    end
  end
  -- A fixed order, so the layout is the same from one build to the next.
  for _, list in pairs(back) do
    table.sort(list, function(a, b) return a.to < b.to end)
  end
  return back
end

-- A shipped room you have not walked that connects to nothing and that
-- nothing leads to (a virtual grid room: the scan cannot know its exits).
-- Left off the map: a heap of loose boxes would say nothing true.
local function lone_shipped(m, id)
  local r = m.get_room(id)
  if not (r and r.shipped) or next(r.connections or {}) ~= nil or incoming[id] then
    return false
  end
  return #(m.links and m.links(id) or {}) == 0
end

local compute_once

-- Lay area `name` out; a top-level submap that came out bigger than the map
-- it opens from is folded into that map and the area laid out again.
function M.compute(name, m, area)
  local l = compute_once(name, m, area, false)
  local main = 0
  for _, r in pairs(l.rooms) do if r.submap == nil then main = main + 1 end end
  local again = false
  for sub, info in pairs(l.submaps) do
    local count = 0
    for _ in pairs(info.rooms) do count = count + 1 end
    local hand = area.submaps and area.submaps[sub] and area.submaps[sub].hand
    if info.parent == nil and not hand and info.entrance and count > main then
      kept_in[name] = kept_in[name] or {}
      kept_in[name][info.entrance] = true
      again = true
    end
  end
  if again then l = compute_once(name, m, area, true) end
  return l
end

compute_once = function(name, m, area, fresh)
  incoming = incoming_of(m, area)
  local l = { rooms = {}, submaps = {}, connectors = {} }
  local occ = {}
  local grid = area.mode == "grid"
  -- Hand-made submaps exist even before a room of theirs is reached.
  for sub, info in pairs(area.submaps or {}) do
    if info.hand then new_submap(l, area, sub, nil, nil) end
  end
  -- Fixed rooms first, each set in its map of its own; nothing floods
  -- from them, the ways in reach them as they are.
  if fixed_hook then
    local all = {}
    for id in pairs(area.rooms) do all[#all + 1] = id end
    table.sort(all)
    for _, id in ipairs(all) do
      local sub, x, y, z, entrance = fixed_hook(id)
      -- sub false: a place on the main map.
      if sub == false then sub = nil elseif sub == nil then x = nil end
      if x and hand_of(area, id) == nil and not occ[key(sub, x, y, z)] then
        if sub and not l.submaps[sub] then new_submap(l, area, sub, id, nil) end
        place(l, occ, id, sub, x, y, z)
        if sub and entrance then l.submaps[sub].entrance = id end
      end
    end
  end
  -- Rooms already drawn keep their place: start from the last layout (unless
  -- a hand edit or a new mode asks for a fresh one) and add only new rooms
  -- around them, so walking into a new room never shuffles the map.
  local prev = not fresh and previous[name]
  if prev and prev.hand_gen == hand_gen and prev.mode == area.mode then
    for sub, info in pairs(prev.layout.submaps) do
      if not l.submaps[sub] then new_submap(l, area, sub, info.entrance, info.parent) end
    end
    local seeds = {}
    for id, r in pairs(prev.layout.rooms) do
      if area.rooms[id] and not l.rooms[id] and (r.submap == nil or l.submaps[r.submap])
          and not occ[key(r.submap, r.x, r.y, r.z)] then
        place(l, occ, id, r.submap, r.x, r.y, r.z)
        seeds[#seeds + 1] = id
      end
    end
    table.sort(seeds)
    local waiting = {}
    -- One flood from every kept room, so compass steps from any of them
    -- come before stairs and magic links from the others.
    if #seeds > 0 then flood(l, occ, area, m, seeds, grid, waiting) end
    place_waiting(l, occ, area, m, grid, waiting)
  end
  local ids = {}
  for id in pairs(area.rooms) do ids[#ids + 1] = id end
  table.sort(ids)
  -- Rooms whose grid place the mudlib gives (shipped grid rooms) go there
  -- first: worked out from exits, several grids of one area collide.
  if m.grid_at then
    local seeds = {}
    for _, id in ipairs(ids) do
      local g = not l.rooms[id] and hand_of(area, id) == nil and m.grid_at(id)
      if g and not occ[key(nil, g.x, g.y, g.z or 0)] then
        place(l, occ, id, nil, g.x, g.y, g.z or 0)
        seeds[#seeds + 1] = id
      end
    end
    if #seeds > 0 then
      local waiting = {}
      flood(l, occ, area, m, seeds, grid, waiting)
      place_waiting(l, occ, area, m, grid, waiting)
    end
  end
  for _, id in ipairs(ids) do
    if not l.rooms[id] and not lone_shipped(m, id) then
      -- Each unconnected piece starts beside what is already drawn.
      local sub = hand_of(area, id) or nil
      if sub and not l.submaps[sub] then new_submap(l, area, sub, id, nil) end
      local x, y = nearest_free(occ, sub, 0, 0, 0)
      if next(l.rooms) then
        local maxx = 0
        for _, r in pairs(l.rooms) do
          if r.submap == sub and r.x > maxx then maxx = r.x end
        end
        x, y = nearest_free(occ, sub, maxx + 2, 0, 0)
      end
      place(l, occ, id, sub, x, y, 0)
      if sub and not l.submaps[sub].entrance then l.submaps[sub].entrance = id end
      local waiting = {}
      flood(l, occ, area, m, id, grid, waiting)
      place_waiting(l, occ, area, m, grid, waiting)
    end
  end
  for sub, info in pairs(l.submaps) do
    if not next(info.rooms) then l.submaps[sub] = nil end
  end
  return l
end

local function area_of(name)
  local m = src()
  return m and m.get_area(name)
end

-- Hand edits ---------------------------------------------------------------

-- Put rooms `ids` into submap `sub` (nil: the main map), by hand.
function M.move_rooms(name, ids, sub)
  local area = area_of(name)
  if not area then return false end
  hand_gen = hand_gen + 1
  area.hand = area.hand or {}
  area.submaps = area.submaps or {}
  if sub and not area.submaps[sub] then area.submaps[sub] = { label = sub, hand = true } end
  for _, id in ipairs(ids) do area.hand[tostring(id)] = sub or "" end
  return true
end

-- A new hand-made submap `sub` holding rooms `ids`.
function M.make_submap(name, ids, sub)
  if type(sub) ~= "string" or sub == "" then return false end
  local area = area_of(name)
  if not area then return false end
  area.submaps = area.submaps or {}
  area.submaps[sub] = { label = sub, hand = true }
  hand_gen = hand_gen + 1
  return M.move_rooms(name, ids, sub)
end

-- The rooms of submap `sub` in the current layout.
local function rooms_in(name, sub)
  local l = M.build(name)
  local ids = {}
  for id, r in pairs(l and l.rooms or {}) do
    if r.submap == sub then ids[#ids + 1] = id end
  end
  table.sort(ids)
  return ids
end

-- Move every room of submap `b` into `a`; `b` is gone.
function M.merge(name, a, b)
  local area = area_of(name)
  if not area or a == b then return false end
  local ids = rooms_in(name, b)
  M.make_submap(name, rooms_in(name, a), a)
  M.move_rooms(name, ids, a)
  if area.submaps then area.submaps[b] = nil end
  hand_gen = hand_gen + 1
  return true
end

-- Move rooms `ids` out of submap `sub` into a new one; returns its name.
function M.split(name, sub, ids)
  local area = area_of(name)
  if not area then return nil end
  local new, n = sub .. " 2", 2
  while area.submaps and area.submaps[new] do
    n = n + 1
    new = sub .. " " .. n
  end
  M.make_submap(name, rooms_in(name, sub), sub)
  M.make_submap(name, ids, new)
  return new
end

return M
