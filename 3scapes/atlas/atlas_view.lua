-- atlas_view: an area's map in 3D, drawn with ui.line / ui.polygon /
-- ui.label in a pane.
--
-- Rooms are shaded 3D boxes at (x, y, floor), only the faces turned to the
-- viewer drawn (lid brightest); floors stack with up/down links as vertical
-- lines. Normal exits are solid lines, hidden, special and conditional (an
-- exit there only some of the time) links dashed with their command as a
-- label, links from another boot faded. An exit to a
-- room never visited is a short faint stub. Zoomed out, stair marks, link
-- commands and waypoint names wait for the pointer. The camera orbits the
-- panel centre. Coordinates are fractional cells local to the pane, the unit
-- the vector API takes.
local layout = require("atlas_layout")
local area_names = require("atlas_names")

local M = {}

local source = nil
-- What to draw (atlas_settings, or a stand-in); nil draws as before.
local settings = nil

function M.set_source(src)
  source = src
end

function M.set_settings(s)
  settings = s
end

-- A display setting, or its default when there are no settings.
local DEFAULT = { names = "hover", borders = true, waypoints = true,
  stairs = true, stubs = true, link_labels = true, legend = true, kinds = true }

-- Letters for the neighbouring areas in the legend, in order.
local LETTERS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"
local function want(key)
  if settings and settings.get then
    local v = settings.get(key)
    if v ~= nil then return v end
  end
  return DEFAULT[key]
end

-- Area `name`'s colour; a plain grey without settings.
local function area_colour(name)
  if settings and settings.colour_for then return settings.colour_for(name) end
  return { r = 150, g = 150, b = 150, a = 255 }
end

local function src()
  return source or (plugin and plugin.get and plugin.get("mapper"))
end

-- How far apart floors sit, in room steps.
local FLOOR_H = 1.6
-- Half a room box, in room steps; half its height, in floors.
local BOX = 0.3
local BOX_H = 0.15
-- Below this zoom, marks and labels show only on the room under the pointer.
local LABEL_ZOOM = 4
-- Cells are about twice as tall as wide: a room step down the screen is
-- half as many cells as one across.
local ASPECT = 0.5
-- How close (in cells) a click must land to pick a room or marker.
local PICK_RADIUS = 2.5

local COLOR = {
  room = { r = 96, g = 120, b = 156, a = 255 },
  current = { r = 230, g = 190, b = 60, a = 255 },
  edge = { r = 185, g = 195, b = 210, a = 230 },
  rim = { r = 210, g = 220, b = 235, a = 200 },
  hidden = { r = 120, g = 200, b = 230, a = 255 },
  special = { r = 220, g = 140, b = 230, a = 255 },
  -- An exit there only some of the time (a door, a check): from the mudlib.
  conditional = { r = 235, g = 200, b = 90, a = 255 },
  -- A train or shuttle between stations: board, wait, get off.
  transport = { r = 110, g = 190, b = 140, a = 255 },
  -- A way only some may pass (the newbie mirrors): drawn, never walked.
  gated = { r = 170, g = 150, b = 210, a = 255 },
  faded = { r = 150, g = 150, b = 150, a = 80 },
  unvisited = { r = 120, g = 120, b = 120, a = 90 },
  -- A compass exit never walked: a ghost box with a "?" where it leads.
  unwalked = { r = 215, g = 150, b = 70, a = 110 },
  unwalked_line = { r = 215, g = 150, b = 70, a = 150 },
  jump = { r = 150, g = 160, b = 180, a = 55 },
  marker = { r = 240, g = 200, b = 120, a = 255 },
  label = { r = 230, g = 230, b = 230, a = 255 },
  north = { r = 235, g = 110, b = 100, a = 255 },
  east = { r = 120, g = 210, b = 120, a = 255 },
  up = { r = 120, g = 170, b = 240, a = 255 },
  path = { r = 120, g = 230, b = 140, a = 230 },
  -- Rooms with a waypoint, a speedwalk place, or both: coloured, not labelled.
  waypoint = { r = 70, g = 175, b = 170, a = 255 },
  place = { r = 150, g = 110, b = 200, a = 255 },
  both = { r = 105, g = 140, b = 200, a = 255 },
  -- A room whose exits differed from the map's on a visit: a "!" beside it.
  changed = { r = 235, g = 70, b = 60, a = 255 },
  -- A shop, pub or guild room (the shipped map): its box in the kind's
  -- colour, its letter inside.
  shop = { r = 80, g = 160, b = 90, a = 255 },
  pub = { r = 195, g = 125, b = 55, a = 255 },
  guild = { r = 175, g = 75, b = 95, a = 255 },
  -- Marks inside a box: light on a dark lid, dark on a bright one.
  mark_light = { r = 245, g = 245, b = 245, a = 255 },
  mark_dark = { r = 25, g = 25, b = 30, a = 255 },
}

-- The letter inside a room the shipped map knows the kind of.
local KIND_MARK = { shop = "$", pub = "P", guild = "G" }

-- The colour marks inside a box of colour `fill` are written in.
local function mark_colour(fill)
  local lum = 0.3 * fill.r + 0.59 * fill.g + 0.11 * fill.b
  return lum > 150 and COLOR.mark_dark or COLOR.mark_light
end

-- The details strip's colour for each kind of line (atlas_hover's keys).
local HOVER_COLOUR = {
  title = { r = 240, g = 225, b = 160, a = 255 },
  muted = { r = 150, g = 155, b = 165, a = 255 },
  text = { r = 220, g = 220, b = 220, a = 255 },
  monster = { r = 235, g = 140, b = 120, a = 255 },
  note = { r = 150, g = 210, b = 240, a = 255 },
  here = { r = 230, g = 190, b = 60, a = 255 },
  route = { r = 120, g = 230, b = 140, a = 255 },
}

-- A fresh camera: centred, tilted a little, all floors.
-- The 3D view's tilt; a camera looking straight down (pitch near 0) is the
-- Top view, which shows one floor.
M.TILT = 0.55

-- A new camera: the Top view, straight down on your floor.
function M.camera()
  return { yaw = 0, pitch = 0, zoom = 5, pan_x = 0, pan_y = 0, floor = 0, solo = false,
    w = 0, h = 0 }
end

-- Whether `cam` shows only its own floor: the Top view, or 3D with the
-- floor kept on its own (Alt-F).
function M.one_floor(cam)
  return cam.solo or math.abs(cam.pitch or 0) < 0.05
end

-- Where world point (x, y, z) lands in the pane: px, py in cells from the
-- pane's top-left, and a depth that grows towards the viewer. The camera
-- looks at (pan_x, pan_y, floor), turned by yaw about the vertical and
-- tilted by pitch from straight down.
-- The camera's turn and tilt as sines and cosines, worked out again only
-- when yaw or pitch moved: a frame projects thousands of points.
local function trig(cam)
  local t = cam._trig
  if not t or t.yaw ~= cam.yaw or t.pitch ~= cam.pitch then
    t = { yaw = cam.yaw, pitch = cam.pitch, c = math.cos(cam.yaw), s = math.sin(cam.yaw),
      cp = math.cos(cam.pitch), sp = math.sin(cam.pitch) }
    cam._trig = t
  end
  return t
end

function M.project(cam, x, y, z)
  local wx, wy, wz = x - cam.pan_x, y - cam.pan_y, (z - cam.floor) * FLOOR_H
  local t = trig(cam)
  local c, s = t.c, t.s
  local rx, ry = wx * c - wy * s, wx * s + wy * c
  local cp, sp = t.cp, t.sp
  local sy = ry * cp - wz * sp
  local depth = ry * sp + wz * cp
  return cam.w / 2 + rx * cam.zoom, cam.h / 2 + sy * cam.zoom * ASPECT, depth
end

-- What the last draw put where, for pick().
local hits = {}

-- Labels wait until every box is drawn, so no box covers a name.
local labels = {}
local function label(rect, x, y, text, opts)
  labels[#labels + 1] = { rect, x, y, text, opts }
end

-- A box's faces: the outward normal, the light it catches, and its four
-- corners as signs of (x, y, z) from the centre.
local FACES = {
  { name = "top", n = { 0, 0, 1 }, shade = 1.0,
    c = { { -1, -1, 1 }, { 1, -1, 1 }, { 1, 1, 1 }, { -1, 1, 1 } } },
  { name = "bottom", n = { 0, 0, -1 }, shade = 0.45,
    c = { { -1, -1, -1 }, { -1, 1, -1 }, { 1, 1, -1 }, { 1, -1, -1 } } },
  { name = "north", n = { 0, -1, 0 }, shade = 0.78,
    c = { { -1, -1, -1 }, { 1, -1, -1 }, { 1, -1, 1 }, { -1, -1, 1 } } },
  { name = "south", n = { 0, 1, 0 }, shade = 0.78,
    c = { { -1, 1, -1 }, { -1, 1, 1 }, { 1, 1, 1 }, { 1, 1, -1 } } },
  { name = "east", n = { 1, 0, 0 }, shade = 0.62,
    c = { { 1, -1, -1 }, { 1, 1, -1 }, { 1, 1, 1 }, { 1, -1, 1 } } },
  { name = "west", n = { -1, 0, 0 }, shade = 0.62,
    c = { { -1, -1, -1 }, { -1, -1, 1 }, { -1, 1, 1 }, { -1, 1, -1 } } },
}

-- Whether a face with world normal n is turned towards the viewer: the
-- same turn and tilt project() applies, read along the depth axis.
local function facing(cam, n)
  local t = trig(cam)
  local ry = n[1] * t.s + n[2] * t.c
  return ry * t.sp + n[3] * t.cp > 1e-6
end

-- The faces turned to the viewer, for the camera's current angle.
local function faces_shown(cam)
  local t = trig(cam)
  if not t.faces then
    t.faces = {}
    for _, f in ipairs(FACES) do
      if facing(cam, f.n) then t.faces[#t.faces + 1] = f end
    end
  end
  return t.faces
end

-- A colour shaded by k, made once per colour and shade: every box face
-- asked for a new table each frame. The source's values are kept beside
-- it, so a colour changed in place is shaded afresh.
local shades = setmetatable({}, { __mode = "k" })
local function shaded(color, k)
  local per = shades[color]
  if not per then per = {}; shades[color] = per end
  local e = per[k]
  if not e or e.r ~= color.r or e.g ~= color.g or e.b ~= color.b or e.a ~= color.a then
    e = { r = color.r, g = color.g, b = color.b, a = color.a,
      out = { r = math.floor(color.r * k + 0.5), g = math.floor(color.g * k + 0.5),
        b = math.floor(color.b * k + 0.5), a = color.a } }
    per[k] = e
  end
  return e.out
end

-- Draw room `id`'s box at (x, y, z) in `color`: the faces turned to the
-- viewer, each shaded by the light it catches, the lid rimmed (in `rim`
-- when given: a border room's area colour).
-- Orthographic projection gives every room the same silhouette. Save the
-- first box's faces relative to its centre for picking the entire frame.
local room_faces, room_radius
local function draw_box(rect, cam, id, x, y, z, color, rim, extra)
  local capture = id and #room_faces == 0
  local cx, cy
  if capture then cx, cy = M.project(cam, x, y, z) end
  for _, f in ipairs(faces_shown(cam)) do
    do
      local pts = {}
      for _, c in ipairs(f.c) do
        local px, py = M.project(cam, x + c[1] * BOX, y + c[2] * BOX, z + c[3] * BOX_H)
        pts[#pts + 1] = px
        pts[#pts + 1] = py
      end
      local o = { color = shaded(color, f.shade), room = id, face = f.name }
      for k, v in pairs(extra or {}) do o[k] = v end
      ui.polygon(rect, pts, o)
      if capture then
        local face = {}
        for i = 1, 7, 2 do
          face[i], face[i + 1] = pts[i] - cx, pts[i + 1] - cy
        end
        room_faces[#room_faces + 1] = face
      end
      if f.name == "top" or f.name == "bottom" then
        for i = 1, 7, 2 do
          local j = i + 2 > 8 and 1 or i + 2
          ui.line(rect, pts[i], pts[i + 1], pts[j], pts[j + 1], { color = rim or COLOR.rim,
            width = rim and 1.5 or nil })
        end
      end
    end
  end
end

local function shown(cam, r, submap)
  return r.submap == submap and (not M.one_floor(cam) or r.z == cam.floor)
end

-- What part of a layout a frame shows: the submap and, with one floor
-- shown, which.
local function view_key(cam, submap)
  return tostring(submap) .. "|" .. (M.one_floor(cam) and tostring(cam.floor) or "*")
end

-- Plans: what a frame draws that does not depend on the camera's angle,
-- zoom or pan (which rooms, which ways, where a ghost or a letter goes),
-- worked out once per layout, map generation and `key` (the view, and any
-- setting it reads); a frame then only projects and draws. Without a
-- generation to tell a change by, every frame plans afresh.
local plans = setmetatable({}, { __mode = "k" })
local function plan(l, what, key, build)
  local m = src()
  local gen = m and m.generation and m.generation()
  if gen == nil then return build() end
  local per = plans[l]
  if not per then per = {}; plans[l] = per end
  local k = tostring(gen) .. "|" .. key
  local p = per[what]
  if not p or p.k ~= k then
    p = { k = k, v = build() }
    per[what] = p
  end
  return p.v
end

-- Link lines between shown rooms; a link into another submap is drawn as
-- that submap's marker instead.
-- Whether room `from` really leads to `to` (an exit or a learned link), by
-- the map's own data, not the layout's inferred ways back.
local function leads(m, from, to)
  local r = m.get_room(from)
  for _, dest in pairs(r and r.connections or {}) do
    if dest == to then return true end
  end
  for _, link in ipairs(m.links and m.links(from) or {}) do
    if link.to == to then return true end
  end
  return false
end

-- A small arrowhead 70% along a -> b, pointing at b: a one-way exit.
local function arrowhead(rect, ax, ay, bx, by, color, key)
  local dx, dy = bx - ax, by - ay
  local len = math.sqrt(dx * dx + dy * dy)
  if len < 0.5 then return end
  dx, dy = dx / len, dy / len
  local px, py = ax + (bx - ax) * 0.7, ay + (by - ay) * 0.7
  local s = 0.55
  ui.polygon(rect, { px + dx * s, py + dy * s, px - dx * s - dy * s * 0.8,
    py - dy * s + dx * s * 0.8, px - dx * s + dy * s * 0.8, py - dy * s - dx * s * 0.8 },
    { color = color, oneway = key })
end

-- Links longer than this many cells are drawn as stubs (see draw_links).
local FAR_LINK = 6

-- The links a view draws, in order, with what does not change with the
-- camera: { c, fa, fb, arrow (a one-way exit: an arrowhead), line (the
-- line itself: an exit and its way back are one line), back (the far end
-- leads back), learned, far, cells, key }.
local function links_plan(cam, l, submap, m)
  local items = {}
  local drawn = {}
  for _, c in ipairs(l.connectors) do
    local fa, fb = l.rooms[c.from], l.rooms[c.to]
    local arrow = m and c.kind == "exit" and not c.cross and fa and fb and shown(cam, fa, submap)
        and shown(cam, fb, submap) and leads(m, c.from, c.to) and not leads(m, c.to, c.from)
    local pair = math.min(c.from, c.to) .. ":" .. math.max(c.from, c.to)
    local twice = c.kind == "exit" and drawn[pair]
    local line = not c.cross and not twice and shown(cam, fa, submap) and shown(cam, fb, submap)
    if line and c.kind == "exit" then drawn[pair] = true end
    if arrow or line then
      local it = { c = c, fa = fa, fb = fb, arrow = arrow, line = line,
        key = c.from .. ":" .. c.to,
        cells = math.max(math.abs(fa.x - fb.x), math.abs(fa.y - fb.y)) }
      if line then
        it.learned = c.kind == "hidden" or c.kind == "special" or c.kind == "conditional"
          or c.kind == "transport" or c.kind == "gated"
        it.far = math.abs(fa.x - fb.x) > 1.5 or math.abs(fa.y - fb.y) > 1.5
        it.back = c.kind == "exit" and it.cells > FAR_LINK and leads(m, c.to, c.from)
      end
      items[#items + 1] = it
    end
  end
  return items
end

local function draw_links(rect, cam, l, submap, hover, m)
  local items = plan(l, "links", view_key(cam, submap), function()
    return links_plan(cam, l, submap, m)
  end)
  for _, it in ipairs(items) do
    local c, a, b = it.c, it.fa, it.fb
    local cells = it.cells
    local pointed = hover == c.from or hover == c.to
    -- A real exit with no way back: an arrowhead the way it goes.
    if it.arrow then
      local ax, ay = M.project(cam, a.x, a.y, a.z)
      local bx, by = M.project(cam, b.x, b.y, b.z)
      -- A long link drawn as stubs carries its arrowhead on the stub, not
      -- out in the gap where no line is drawn.
      if cells > FAR_LINK and not pointed then
        bx, by = ax + (bx - ax) / cells * 0.6, ay + (by - ay) / cells * 0.6
      end
      arrowhead(rect, ax, ay, bx, by, COLOR.edge, it.key)
    end
    if it.line then
      local ax, ay = M.project(cam, a.x, a.y, a.z)
      local bx, by = M.project(cam, b.x, b.y, b.z)
      local learned, far = it.learned, it.far
      local color = not c.usable and COLOR.faded
        or (c.kind ~= "exit" and COLOR[c.kind]) or COLOR.edge
      -- A link between rooms that are not neighbours on the map is a jump:
      -- dashed, so it reads as "goes far" rather than as a road. Far jumps
      -- are only a hint until the pointer is on either end.
      if far and c.kind == "exit" and c.usable ~= false and not pointed then
        color = COLOR.jump
      end
      -- A link that would cross more than FAR_LINK cells (a maze that does
      -- not fit the grid, many rooms linking to one hub) is a short stub at
      -- each end until you point at one: whole, they tangle the map.
      if cells > FAR_LINK and not pointed then
        local sx, sy = ax + (bx - ax) / cells * 0.6, ay + (by - ay) / cells * 0.6
        ui.line(rect, ax, ay, sx, sy, { color = color, width = 1, dash = 0.4 })
        hits[#hits + 1] = { x = sx, y = sy, jump = c.to }
        if it.back then
          local tx, ty = bx + (ax - bx) / cells * 0.6, by + (ay - by) / cells * 0.6
          ui.line(rect, bx, by, tx, ty, { color = color, width = 1, dash = 0.4 })
          hits[#hits + 1] = { x = tx, y = ty, jump = c.from }
        end
      else
        ui.line(rect, ax, ay, bx, by, { color = color, width = far and 1 or 1.5,
          dash = (learned or far) and 0.4 or 0 })
      end
      if learned and c.command and want("link_labels") and pointed then
        label(rect, (ax + bx) / 2, (ay + by) / 2, c.command, { color = color })
      end
    end
  end
end

local UP = { u = true, up = true }
local DOWN = { d = true, down = true }
-- Slopes ("upnortheast", "downsw") climb or drop a floor as well.
for _, dir in ipairs({ "n", "s", "e", "w", "ne", "nw", "se", "sw", "north", "south", "east",
    "west", "northeast", "northwest", "southeast", "southwest" }) do
  UP["up" .. dir], DOWN["down" .. dir] = true, true
end

-- Exits never walked: a compass exit whose room was never visited, or a
-- listed compass exit with no known room. Each gets a line out to a ghost
-- box with a "?" in the next cell (only a half-step stub when that cell
-- holds a room); the ghost is clickable ({explore = {room, dir}}).
local STEP = { n = { 0, -1 }, s = { 0, 1 }, e = { 1, 0 }, w = { -1, 0 },
  ne = { 1, -1 }, nw = { -1, -1 }, se = { 1, 1 }, sw = { -1, 1 } }

-- Room `room`'s compass exits that lead nowhere known, sorted.
local function unwalked_dirs(m, room)
  local out, seen = {}, {}
  for dir, dest in pairs(room.connections or {}) do
    if STEP[dir] and not m.get_room(dest) then out[#out + 1] = dir; seen[dir] = true end
  end
  for _, dir in ipairs(room.exits or {}) do
    if STEP[dir] and not seen[dir] and not (room.connections or {})[dir] then
      out[#out + 1] = dir
      seen[dir] = true
    end
  end
  table.sort(out)
  return out
end

-- The ghosts and stubs of the shown rooms' unwalked exits, in drawing
-- order: { r, dir, step, id, half } (half: the next cell holds a room).
local function unvisited_plan(cam, l, m, submap)
  local items = {}
  local taken = {}
  for _, r in pairs(l.rooms) do
    taken[(r.submap or "") .. ":" .. r.x .. "," .. r.y .. "," .. r.z] = true
  end
  local ids = {}
  for id in pairs(l.rooms) do ids[#ids + 1] = id end
  table.sort(ids)
  for _, id in ipairs(ids) do
    local r, room = l.rooms[id], m.get_room(id)
    if shown(cam, r, submap) and room then
      for _, dir in ipairs(unwalked_dirs(m, room)) do
        local step = STEP[dir]
        local spot = (r.submap or "") .. ":" .. (r.x + step[1]) .. "," .. (r.y + step[2]) .. "," .. r.z
        items[#items + 1] = { r = r, dir = dir, step = step, id = id, half = taken[spot] }
        taken[spot] = true
      end
    end
  end
  return items
end

local function draw_unvisited(rect, cam, l, m, submap)
  local items = plan(l, "unvisited", view_key(cam, submap), function()
    return unvisited_plan(cam, l, m, submap)
  end)
  for _, it in ipairs(items) do
    local r, step = it.r, it.step
    local ax, ay = M.project(cam, r.x, r.y, r.z)
    if it.half then
      -- Half a step out of the room: enough to say "an exit goes on".
      local bx, by = M.project(cam, r.x + step[1] * 0.5, r.y + step[2] * 0.5, r.z)
      ui.line(rect, ax, ay, bx, by, { color = COLOR.unvisited })
    else
      local gx, gy = r.x + step[1], r.y + step[2]
      local bx, by = M.project(cam, gx, gy, r.z)
      ui.line(rect, ax, ay, bx, by, { color = COLOR.unwalked_line, dash = 0.4 })
      draw_box(rect, cam, nil, gx, gy, r.z, COLOR.unwalked, COLOR.unwalked_line,
        { unwalked = it.id .. ":" .. it.dir })
      label(rect, bx - 0.5, by - 0.5, "?", { color = COLOR.label })
      hits[#hits + 1] = { x = bx, y = by, explore = { room = it.id, dir = it.dir } }
    end
  end
end

-- Exits from shown rooms into another area. The map shows one area at a
-- time: such an exit is a line one step out in the other area's colour,
-- with that area's name at its end (clickable: it opens the area). Each
-- neighbour is named once a floor, however many exits lead there, so the
-- map does not fill with its name. Returns the set of border room ids,
-- which the caller rims in this area's colour.
-- The way to draw an exit into another area: `step` itself when its cell
-- is free, else the free neighbouring cell nearest its direction, else a
-- half step (the letter then sits in the gap between two boxes).
local AROUND = { { 0, -1 }, { 1, -1 }, { 1, 0 }, { 1, 1 }, { 0, 1 }, { -1, 1 }, { -1, 0 }, { -1, -1 } }
local function free_step(step, free)
  if free(step[1], step[2]) then return step end
  local best, best_d = nil, math.huge
  for _, d in ipairs(AROUND) do
    local dx, dy = d[1] - step[1], d[2] - step[2]
    local dist = dx * dx + dy * dy
    if free(d[1], d[2]) and dist < best_d then best, best_d = d, dist end
  end
  return best or { step[1] / 2, step[2] / 2 }
end

M.free_step = free_step

-- The middle of the cell just past a line's end (ex, ey), going on the way
-- the line from (ax, ay) runs. A row is about two columns tall, so the step
-- is measured with rows doubled: one column sideways, half a row up or down.
local function beyond(ax, ay, ex, ey)
  local dx, dy = ex - ax, (ey - ay) * 2
  local len = math.sqrt(dx * dx + dy * dy)
  if len < 1e-6 then return ex + 1, ey end
  return ex + dx / len * 1.2, ey + dy / len * 0.6
end
M.beyond = beyond

-- Exits from the shown rooms into other areas, worked out without the
-- camera: { border = set of border rooms, order, letter_of, legend, items },
-- each item { r, other, nx, ny, named (the first exit to the neighbour on
-- its floor, when there is no legend) }. Colours and names are looked up
-- each frame: the settings can change them.
local function borders_plan(cam, l, m, area, submap)
  local border, named, items = {}, {}, {}
  local ids = {}
  for id, r in pairs(l.rooms) do
    if shown(cam, r, submap) then ids[#ids + 1] = id end
  end
  table.sort(ids)
  -- With the legend, each neighbour gets a letter (in name order) drawn at
  -- every exit into it; the names are listed once in the legend.
  local legend = want("legend")
  local letter_of, order = {}, {}
  if legend then
    local seen = {}
    for _, id in ipairs(ids) do
      local room = m.get_room(id)
      for _, to in pairs(room and room.connections or {}) do
        local dest = m.get_room(to)
        local other = dest and dest.area
        -- A room laid out on this map is this area's, whatever it is filed
        -- under: the game's name for an area (The Drow Kingdom...) and
        -- the shipped map's (Underdark) can differ.
        if other and other ~= area and not l.rooms[to] and not seen[other] then
          seen[other] = true
          order[#order + 1] = other
        end
      end
    end
    table.sort(order, function(a, b)
      return area_names.label(m, a):lower() < area_names.label(m, b):lower()
    end)
    for i, other in ipairs(order) do
      local k = (i - 1) % #LETTERS + 1
      letter_of[other] = LETTERS:sub(k, k)
    end
  end
  -- Cells holding a box of this map, and cells a letter already took: an
  -- exit's letter goes to a free cell next to its room.
  local taken = {}
  local function cell(x, y, z) return math.floor(x + 0.5) .. "," .. math.floor(y + 0.5) .. "," .. z end
  for _, id in ipairs(ids) do
    local r = l.rooms[id]
    taken[cell(r.x, r.y, r.z)] = true
  end
  for _, id in ipairs(ids) do
    local r, room = l.rooms[id], m.get_room(id)
    local dirs = {}
    for dir in pairs(room and room.connections or {}) do dirs[#dirs + 1] = dir end
    table.sort(dirs)
    for _, dir in ipairs(dirs) do
      local dest = m.get_room(room.connections[dir])
      local other = dest and dest.area
      if other and other ~= area and not l.rooms[room.connections[dir]] then
        border[id] = true
        -- A compass exit points its way; any other leads up and right.
        local step = free_step(STEP[dir] or { 0.7, -0.7 }, function(dx, dy)
          return not taken[cell(r.x + dx, r.y + dy, r.z)]
        end)
        local nx, ny = r.x + step[1], r.y + step[2]
        taken[cell(nx, ny, r.z)] = true
        local it = { r = r, other = other, nx = nx, ny = ny }
        -- Each neighbour is named once a floor; its other exits keep their
        -- coloured line (pointing at one names it).
        local near = legend
        for _, n in ipairs(named) do
          if n.area == other and n.z == r.z then near = true end
        end
        if not near then
          named[#named + 1] = { area = other, x = nx, y = ny, z = r.z }
          it.named = true
        end
        items[#items + 1] = it
      end
    end
  end
  return { border = border, order = order, letter_of = letter_of, legend = legend, items = items }
end

local function draw_borders(rect, cam, l, m, area, submap, hover)
  local key = view_key(cam, submap) .. "|" .. tostring(area) .. "|" .. tostring(want("legend"))
  local p = plan(l, "borders", key, function() return borders_plan(cam, l, m, area, submap) end)
  for _, it in ipairs(p.items) do
    local r, other = it.r, it.other
    local colour = area_colour(other)
    local ax, ay = M.project(cam, r.x, r.y, r.z)
    local ex, ey = M.project(cam, it.nx, it.ny, r.z)
    ui.line(rect, ax, ay, ex, ey, { color = colour, width = 1.5 })
    local lx, ly = beyond(ax, ay, ex, ey)
    if p.legend then
      label(rect, lx - 0.5, ly - 0.5, p.letter_of[other], { color = colour })
      hits[#hits + 1] = { x = lx, y = ly, area = other }
    end
    if it.named then
      -- The name starts past the line's end: to its left when the line
      -- points left, so the text never runs back over it.
      local text = area_names.label(m, other)
      local tx = lx < ex and lx - #text + 0.5 or lx - 0.5
      label(rect, tx, ly - 0.5, text, { color = colour })
      hits[#hits + 1] = { x = tx + #text / 2, y = ly, area = other }
    end
    hits[#hits + 1] = { x = ex, y = ey, area = other }
  end
  return p.border, p.legend and p.order or nil, p.letter_of
end

-- The legend: each neighbour's letter and name in its colour, top right of
-- the map, as many as fit (then "+N more"). A line is clickable like a
-- name on the map.
-- Where the legend was last drawn (map cells) and how far it is scrolled.
local legend_box, legend_top, legend_lines = nil, 0, 0
-- The map behind the legend is covered with this, so no box shows through.
local LEGEND_BG = { r = 14, g = 15, b = 18, a = 255 }

-- Whether a label of `n` characters at (x, y) would touch the legend.
local function covered(x, y, n)
  local b = legend_box
  return b ~= nil and x + n > b.x and x < b.x + b.w and y + 1 > b.y and y < b.y + b.h
end

local function draw_legend(rect, m, rw, rh, order, letter_of)
  legend_box = nil
  if not order or #order == 0 then return end
  local all = {}
  for _, other in ipairs(order) do
    all[#all + 1] = { text = letter_of[other] .. " " .. area_names.label(m, other), area = other }
  end
  -- As many as fit from the scrolled-to line; the wheel scrolls the rest in.
  local room = math.max(1, rh - 3)
  legend_lines = #all
  legend_top = math.max(0, math.min(legend_top, #all - room))
  local lines = {}
  for i = legend_top + 1, math.min(#all, legend_top + room) do lines[#lines + 1] = all[i] end
  if legend_top + room < #all then
    lines[#lines] = { text = "+" .. (#all - legend_top - room + 1) .. " more" }
  end
  local width = 0
  for _, ln in ipairs(all) do width = math.max(width, #ln.text) end
  local x = math.max(1, rw - width - 2)
  local x0, y0, x1, y1 = x - 1, 0.5, rw, #lines + 1.5
  if ui.polygon then
    ui.polygon(rect, { x0, y0, x1, y0, x1, y1, x0, y1 }, { color = LEGEND_BG, legend = true })
  end
  legend_box = { x = x0, y = y0, w = x1 - x0, h = y1 - y0 }
  for i, ln in ipairs(lines) do
    local colour = ln.area and area_colour(ln.area) or COLOR.label
    label(rect, x, i, ln.text, { color = colour, legend = true })
    if ln.area then
      hits[#hits + 1] = { x = x + #ln.text / 2, y = i, area = ln.area, wide = #ln.text / 2 }
    end
  end
end

-- "waypoint home, place .bank": the waypoints of room `id` (from mapper)
-- and the places `marks` (the panel's ".name" labels) pins to it; nil when
-- none.
-- Whether map cell (fx, fy) is over the legend.
function M.over_legend(fx, fy)
  local b = legend_box
  return b ~= nil and fx >= b.x and fx < b.x + b.w and fy >= b.y and fy < b.y + b.h
end

-- Scroll the legend by `lines` (positive = down).
function M.scroll_legend(lines)
  legend_top = math.max(0, math.min(legend_top + (lines or 0), legend_lines - 1))
end

function M.room_marks(m, id, marks)
  local wps = {}
  for _, wp in ipairs(m and m.list_waypoints and m.list_waypoints() or {}) do
    if wp.room_id == id and not wp.place then wps[#wps + 1] = wp.name end
  end
  table.sort(wps)
  local parts = {}
  if #wps > 0 then parts[#parts + 1] = (#wps == 1 and "waypoint " or "waypoints ") .. table.concat(wps, ", ") end
  if marks and marks[id] then
    local places = {}
    for p in marks[id]:gmatch("%S+") do places[#places + 1] = p end
    parts[#parts + 1] = (#places == 1 and "place " or "places ") .. table.concat(places, ", ")
  end
  return #parts > 0 and table.concat(parts, "; ") or nil
end

-- The colour for details line kind `key` (atlas_hover's colour keys).
-- Lera keeps at most 63 bytes of one label and cuts the rest, so a longer
-- `text` is drawn as pieces side by side, each cut on a character boundary
-- and placed one cell per character after the last.
local LABEL_BYTES = 60
function M.draw_label(rect, x, y, text, opts)
  text = tostring(text or "")
  local i, at = 1, x
  while i <= #text do
    local j = math.min(#text, i + LABEL_BYTES - 1)
    -- Do not end inside a character: back off while the next byte continues one.
    while j < #text and text:byte(j + 1) >= 128 and text:byte(j + 1) < 192 do j = j - 1 end
    local piece = text:sub(i, j)
    ui.label(rect, at, y, piece, opts)
    at = at + #piece:gsub("[\128-\191]", "")
    i = j + 1
  end
end

-- The colour a link of kind `kind` draws in ("transport", "special", ...).
function M.colour_of_kind(kind)
  return COLOR[kind] or COLOR.edge
end

function M.colour(key)
  return HOVER_COLOUR[key] or HOVER_COLOUR.text
end

-- The way a click would walk, from where you stand to the room under the
-- pointer: a bright line through its rooms on this map.
local function draw_path(rect, cam, l, submap, path)
  for i = 1, #path - 1 do
    local a, b = l.rooms[path[i]], l.rooms[path[i + 1]]
    if a and b and shown(cam, a, submap) and shown(cam, b, submap) then
      local ax, ay = M.project(cam, a.x, a.y, a.z)
      local bx, by = M.project(cam, b.x, b.y, b.z)
      ui.line(rect, ax, ay, bx, by, { color = COLOR.path, width = 2.5 })
    end
  end
end

-- The submaps entered from room `from` on map `submap`: {key, label},
-- sorted by label.
function M.entered_from(l, from, submap)
  local out, done = {}, {}
  for _, c in ipairs(l.connectors) do
    local b = l.rooms[c.to]
    if c.cross and c.from == from and b and b.submap and not done[b.submap]
        and l.submaps[b.submap] and l.submaps[b.submap].parent == submap then
      done[b.submap] = true
      out[#out + 1] = { key = b.submap, label = l.submaps[b.submap].label }
    end
  end
  table.sort(out, function(p, q) return p.label < q.label end)
  return out
end

-- A small diamond beside each room that leads into submaps, no text. A
-- click opens the submap when there is one; with several it picks the room,
-- and the details strip lists them by name.
-- The shown rooms that lead into submaps, with those submaps: { from, subs }.
local function markers_plan(cam, l, submap)
  local froms, seen_from = {}, {}
  for _, c in ipairs(l.connectors) do
    local a = l.rooms[c.from]
    if c.cross and not seen_from[c.from] and shown(cam, a, submap) then
      seen_from[c.from] = true
      froms[#froms + 1] = c.from
    end
  end
  table.sort(froms)
  local items = {}
  for _, from in ipairs(froms) do
    local subs = M.entered_from(l, from, submap)
    if #subs > 0 then items[#items + 1] = { from = from, subs = subs } end
  end
  return items
end

local function draw_markers(rect, cam, l, submap)
  local items = plan(l, "markers", view_key(cam, submap), function()
    return markers_plan(cam, l, submap)
  end)
  for _, it in ipairs(items) do
    local from, subs = it.from, it.subs
    do
      local a = l.rooms[from]
      local x, y = M.project(cam, a.x, a.y, a.z)
      -- A small diamond, no text: the strip lists the submaps by name.
      local one = #subs == 1
      local tx, s = x + BOX * cam.zoom + 1, 0.6
      ui.polygon(rect, { tx, y - s, tx + s * 1.6, y, tx, y + s, tx - s * 1.6, y },
        { color = COLOR.marker })
      hits[#hits + 1] = { x = tx, y = y, submap = one and subs[1].key or nil,
        entry = not one and from or nil }
    end
  end
end

-- Links into another map that no diamond covers: a magic link into a room
-- deep inside a submap, out of a submap other than by its way out, into a
-- sibling submap. Each draws a short purple arrow off its room (stacked
-- round it when there are several), the command named when the room is
-- pointed at; a click is {jump = room}, shown on its own map.
local OUT_OF = { out = true, leave = true, exit = true }
-- The shown rooms' jumps into other maps: { froms (sorted), per_room }.
local function jumps_plan(cam, l, submap)
  local per_room = {}
  for _, c in ipairs(l.connectors) do
    local a, b = l.rooms[c.from], l.rooms[c.to]
    if c.cross and a and b and shown(cam, a, submap) and not OUT_OF[c.dir] then
      local sub = b.submap and l.submaps[b.submap]
      local diamond = sub and sub.parent == submap and sub.entrance == c.to
      if not diamond then
        per_room[c.from] = per_room[c.from] or {}
        table.insert(per_room[c.from], c)
      end
    end
  end
  local froms = {}
  for id in pairs(per_room) do froms[#froms + 1] = id end
  table.sort(froms)
  return { froms = froms, per_room = per_room }
end

local function draw_jumps(rect, cam, l, m, submap, hover)
  local p = plan(l, "jumps", view_key(cam, submap), function()
    return jumps_plan(cam, l, submap)
  end)
  local per_room = p.per_room
  for _, from in ipairs(p.froms) do
    local a = l.rooms[from]
    local x, y = M.project(cam, a.x, a.y, a.z)
    for i, c in ipairs(per_room[from]) do
      -- Up and to the right, fanning round for each further jump.
      local ang = -0.6 - (i - 1) * 0.7
      local tx = x + math.cos(ang) * (BOX * cam.zoom + 2.2)
      local ty = y + math.sin(ang) * (BOX * cam.zoom + 1.1)
      ui.line(rect, x, y, tx, ty, { color = COLOR.special, width = 1.5, jump = c.to })
      ui.polygon(rect, { tx - 0.35, ty - 0.35, tx + 0.35, ty - 0.35, tx + 0.35, ty + 0.35,
        tx - 0.35, ty + 0.35 }, { color = COLOR.special, jump = c.to })
      hits[#hits + 1] = { x = tx, y = ty, jump = c.to }
      if hover == from then
        local to_room = m.get_room(c.to)
        label(rect, tx + 0.8, ty - 0.5, tostring(c.command or c.dir) .. " \u{2192} "
          .. tostring(to_room and to_room.name or c.to), { color = COLOR.special })
      end
    end
  end
end

-- Inside a submap: above its entrance, an arrow and the way in ("climb
-- tree from Forest Path"), clickable to show that room on its own map
-- ({up = {room, submap}}).
local function draw_way_in(rect, cam, l, m, submap)
  local info = l.submaps[submap]
  local entrance = info and info.entrance
  local r = entrance and l.rooms[entrance]
  if not (r and shown(cam, r, submap)) then return end
  local via = nil
  for _, c in ipairs(l.connectors) do
    local from = l.rooms[c.from]
    if c.to == entrance and from and from.submap ~= submap
        and (not via or c.from < via.from) then
      via = c
    end
  end
  if not via then return end
  local from_room = m.get_room(via.from)
  local text = "\u{2191} " .. tostring(via.command or via.dir) .. " from "
    .. tostring(from_room and from_room.name or via.from)
  local cx, cy = M.project(cam, r.x, r.y, r.z)
  local lx, ly = cx - 1, cy - BOX * cam.zoom - 2
  label(rect, lx, ly, text, { color = COLOR.marker })
  local cells = #text:gsub("[\128-\191]", "")
  hits[#hits + 1] = { x = lx + cells / 2, y = ly, wide = cells / 2,
    up = { room = via.from, submap = l.rooms[via.from].submap } }
end

-- The compass in the pane's top-left corner: where its arms meet, in pane
-- cells, and how long they are.
local COMPASS_X, COMPASS_Y, COMPASS_LEN = 5, 3, 3

function M.compass_centre()
  return COMPASS_X, COMPASS_Y
end

-- North, east and up as the camera sees them, so the map never loses
-- which way is which however it is turned or tumbled.
local function draw_compass(rect, cam)
  local c = { yaw = cam.yaw, pitch = cam.pitch, zoom = COMPASS_LEN, pan_x = 0, pan_y = 0,
    floor = 0, w = COMPASS_X * 2, h = COMPASS_Y * 2 }
  local arms = {
    { "N", 0, -1, 0, COLOR.north },
    { "E", 1, 0, 0, COLOR.east },
    { "U", 0, 0, 1 / FLOOR_H, COLOR.up },
  }
  for _, a in ipairs(arms) do
    local x, y = M.project(c, a[2], a[3], a[4])
    ui.line(rect, COMPASS_X, COMPASS_Y, x, y, { color = a[5], width = 2 })
    -- The letter sits just past the arm's tip.
    label(rect, x + (x - COMPASS_X) * 0.3 - 0.5, y + (y - COMPASS_Y) * 0.3 - 0.5, a[1],
      { color = a[5] })
  end
end

-- Draw area `area` (submap `submap`, nil for its main map) in `rect` with
-- camera `cam`. opts.current is the room you stand in.
function M.draw(rect, area, submap, cam, opts)
  opts = opts or {}
  hits = {}
  room_faces = {}
  room_radius = cam.zoom * math.sqrt(2 * BOX * BOX + (BOX_H * FLOOR_H) ^ 2)
  labels = {}
  local m = src()
  local l = m and layout.build(area)
  if not l then return false end
  local rw = type(rect.w) == "function" and rect:w() or rect.w
  local rh = type(rect.h) == "function" and rect:h() or rect.h
  cam.w, cam.h = rw, rh

  if want("stubs") then draw_unvisited(rect, cam, l, m, submap) end
  draw_links(rect, cam, l, submap, opts.hover, m)
  if opts.path then draw_path(rect, cam, l, submap, opts.path) end
  local border, legend_order, letter_of = false, nil, nil
  if want("borders") then
    border, legend_order, letter_of = draw_borders(rect, cam, l, m, area, submap, opts.hover)
  end
  border = border or {}
  local rim = area_colour(area)

  -- Rooms far to near, so nearer floors cover the ones behind.
  local showing = plan(l, "rooms", view_key(cam, submap), function()
    local list = {}
    for id, r in pairs(l.rooms) do
      if shown(cam, r, submap) then list[#list + 1] = { id = id, r = r } end
    end
    return list
  end)
  -- Panning shifts every depth by the same amount. Only the visible set
  -- and viewing angles affect the order.
  local angle = string.format("%s|%.17g|%.17g", view_key(cam, submap), cam.yaw, cam.pitch)
  local order = plan(l, "order", angle, function()
    local list = {}
    for i, o in ipairs(showing) do
      local _, _, depth = M.project(cam, o.r.x, o.r.y, o.r.z)
      list[i] = { id = o.id, r = o.r, depth = depth }
    end
    table.sort(list, function(a, b)
      if a.depth ~= b.depth then return a.depth < b.depth end
      return a.id < b.id
    end)
    return list
  end)
  -- Waypoint and place rooms are coloured; their names show in the details
  -- strip when pointed at (M.room_marks).
  local kinds = {}
  if want("waypoints") then
    for _, wp in ipairs(m.list_waypoints and m.list_waypoints() or {}) do
      if not wp.place then kinds[wp.room_id] = (kinds[wp.room_id] == "place") and "both" or "waypoint" end
    end
    for id in pairs(opts.marks or {}) do
      kinds[id] = (kinds[id] == "waypoint" or kinds[id] == "both") and "both" or "place"
    end
  end
  -- Stairs: "^" up, "v" down, so floors stacked in the top view show.
  local stairs = plan(l, "stairs", "", function()
    local marks = {}
    for _, c in ipairs(l.connectors) do
      local mark = UP[c.dir] and "^" or DOWN[c.dir] and "v" or nil
      -- Only stairs that really change floor: an "up" a slope stays level.
      local a, b = l.rooms[c.from], l.rooms[c.to]
      if mark and a and b and a.z == b.z then mark = nil end
      if mark then
        local have = marks[c.from] or ""
        if not have:find(mark, 1, true) then
          marks[c.from] = mark == "^" and mark .. have or have .. mark
        end
      end
    end
    return marks
  end)
  local close = cam.zoom >= LABEL_ZOOM
  local margin = BOX * cam.zoom + 2
  local changed = m.mismatches and m.mismatches() or {}
  for _, o in ipairs(order) do
    local cx, cy = M.project(cam, o.r.x, o.r.y, o.r.z)
    -- Off the pane: nothing to draw, and the scene's room is better spent.
    if cx > -margin and cx < rw + margin and cy > -margin and cy < rh + margin then
      -- Fill: where you stand, else a shop, pub or guild, else a waypoint
      -- or place, else a plain room.
      local kind = want("kinds") and m.shipped_kind and m.shipped_kind(o.id)
      local fill = o.id == opts.current and COLOR.current
        or (KIND_MARK[kind or ""] and COLOR[kind]) or COLOR[kinds[o.id] or "room"]
      draw_box(rect, cam, o.id, o.r.x, o.r.y, o.r.z, fill, border[o.id] and rim or nil)
      hits[#hits + 1] = { x = cx, y = cy, room = o.id }
      -- Its exits changed since it was mapped: a red "!", a click on it
      -- asks what to reset.
      if changed[o.id] then
        local bx, by = cx - BOX * cam.zoom - 1, cy - 1
        label(rect, bx, by, "!", { color = COLOR.changed })
        hits[#hits + 1] = { x = bx, y = by, changed = o.id }
      end
      local pointed = o.id == opts.hover
      -- Inside the box: a shop, pub or guild letter once close enough to
      -- read, then the stairs. One floor shown: every stair is marked, the
      -- floors it leads to are hidden. In 3D only the pointed room's.
      local mark = ((close or pointed) and KIND_MARK[kind or ""]) or ""
      if want("stairs") and stairs[o.id] and (pointed or M.one_floor(cam)) then
        -- Two marks fill a box: with both stairs the kind letter gives way
        -- (the box's colour already says shop, pub or guild).
        mark = #stairs[o.id] > 1 and stairs[o.id] or mark .. stairs[o.id]
      end
      if mark ~= "" then
        -- On the lid's middle (tilted, the lid sits above the room's
        -- centre); ui.label puts the text's top-left at (x, y), so half a
        -- row up and half the text left.
        local lx, ly = M.project(cam, o.r.x, o.r.y, o.r.z + BOX_H)
        label(rect, lx - #mark / 2, ly - 0.5, mark, { color = mark_colour(fill) })
      end
      -- Names: "hover" where you stand and point; "all" every room once
      -- zoomed in (the pointer's only, zoomed out); "off" none.
      local names = want("names")
      if names ~= "off" and (pointed or (names == "all" and close)) then
        local room = m.get_room(o.id)
        local name = room and room.name or tostring(o.id)
        label(rect, cx - #name / 2, cy + 1, name, { color = COLOR.label })
      end
    end
  end
  draw_markers(rect, cam, l, submap)
  draw_jumps(rect, cam, l, m, submap, opts.hover)
  if submap then draw_way_in(rect, cam, l, m, submap) end
  draw_compass(rect, cam)
  draw_legend(rect, m, rw, rh, legend_order, letter_of)
  -- Labels wait for the legend, so none lands on top of it.
  for _, a in ipairs(labels) do
    if (a[5] and a[5].legend) or not covered(a[2], a[3], #tostring(a[4] or "")) then
      M.draw_label(a[1], a[2], a[3], a[4], a[5])
    end
  end
  labels = {}
  return true
end

-- A projected box face is a convex quad. Its edges must all put the
-- pointer on the same side, including when the map is upside down.
local function on_face(points, x, y)
  local positive, negative = false, false
  for i = 1, 7, 2 do
    local j = i == 7 and 1 or i + 2
    local cross = (points[j] - points[i]) * (y - points[i + 1])
      - (points[j + 1] - points[i + 1]) * (x - points[i])
    if cross > 0 then positive = true elseif cross < 0 then negative = true end
    if positive and negative then return false end
  end
  return positive or negative
end

-- What the last draw put under pane cell (px, py): a room id, a submap
-- name, {area = name} for a border's area name, {entry = room} for a
-- room's "[+N]" submap tag, or nil.
function M.pick(px, py)
  local best, best_d = nil, PICK_RADIUS
  for _, h in ipairs(hits) do
    -- Measure in room-ish units: a cell down is about two across.
    local dx, dy = h.x - px, (h.y - py) * 2
    -- A panel row is hit anywhere along it, but only on its own row.
    if h.wide then
      dx = math.max(0, math.abs(dx) - h.wide)
      dy = math.abs(h.y - py) < 0.5 and 0 or PICK_RADIUS * 2
    end
    local d = math.sqrt(dx * dx + dy * dy)
    -- Keep the generous near-centre target for small rooms. A painted
    -- face wins over a nearby centre, with later (nearer) boxes on top.
    if h.room and d <= room_radius then
      for _, face in ipairs(room_faces) do
        if on_face(face, px - h.x, py - h.y) then d = 0; break end
      end
    end
    if d <= best_d then
      best, best_d = h.room or h.submap or (h.area and { area = h.area })
        or (h.entry and { entry = h.entry }) or (h.explore and { explore = h.explore })
        or (h.up and { up = h.up }) or (h.jump and { jump = h.jump })
        or (h.changed and { changed = h.changed }), d
    end
  end
  return best
end

return M
