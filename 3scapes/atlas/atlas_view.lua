-- atlas_view: an area's map in 3D, drawn with ui.line / ui.polygon /
-- ui.label in a pane.
--
-- Rooms are shaded 3D boxes at (x, y, floor), only the faces turned to the
-- viewer drawn (lid brightest); floors stack with up/down links as vertical
-- lines. Normal exits are solid lines, hidden and special links dashed with
-- their command as a label, links from another boot faded. An exit to a
-- room never visited is a short faint stub. Zoomed out, stair marks, link
-- commands and waypoint names wait for the pointer. The camera orbits the
-- panel centre. Coordinates are fractional cells local to the pane, the unit
-- the vector API takes.
local layout = require("atlas_layout")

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
local DEFAULT = { names = "hover", borders = true, neighbours = true, waypoints = true,
  stairs = true, stubs = true, link_labels = true }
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
  faded = { r = 150, g = 150, b = 150, a = 80 },
  unvisited = { r = 120, g = 120, b = 120, a = 90 },
  jump = { r = 150, g = 160, b = 180, a = 55 },
  marker = { r = 240, g = 200, b = 120, a = 255 },
  label = { r = 230, g = 230, b = 230, a = 255 },
  north = { r = 235, g = 110, b = 100, a = 255 },
  east = { r = 120, g = 210, b = 120, a = 255 },
  up = { r = 120, g = 170, b = 240, a = 255 },
  path = { r = 120, g = 230, b = 140, a = 230 },
}

-- The hover box: its background, frame and the colour of each kind of line
-- (atlas_hover's colour keys).
local BOX_BG = { r = 18, g = 22, b = 30, a = 235 }
local BOX_FRAME = { r = 120, g = 135, b = 160, a = 255 }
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
function M.camera()
  return { yaw = 0, pitch = 0.55, zoom = 5, pan_x = 0, pan_y = 0, floor = 0, solo = false,
    w = 0, h = 0 }
end

-- Where world point (x, y, z) lands in the pane: px, py in cells from the
-- pane's top-left, and a depth that grows towards the viewer. The camera
-- looks at (pan_x, pan_y, floor), turned by yaw about the vertical and
-- tilted by pitch from straight down.
function M.project(cam, x, y, z)
  local wx, wy, wz = x - cam.pan_x, y - cam.pan_y, (z - cam.floor) * FLOOR_H
  local c, s = math.cos(cam.yaw), math.sin(cam.yaw)
  local rx, ry = wx * c - wy * s, wx * s + wy * c
  local cp, sp = math.cos(cam.pitch), math.sin(cam.pitch)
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
  local c, s = math.cos(cam.yaw), math.sin(cam.yaw)
  local ry = n[1] * s + n[2] * c
  return ry * math.sin(cam.pitch) + n[3] * math.cos(cam.pitch) > 1e-6
end

local function shaded(color, k)
  return { r = math.floor(color.r * k + 0.5), g = math.floor(color.g * k + 0.5),
    b = math.floor(color.b * k + 0.5), a = color.a }
end

-- Draw room `id`'s box at (x, y, z) in `color`: the faces turned to the
-- viewer, each shaded by the light it catches, the lid rimmed (in `rim`
-- when given: a border room's area colour).
local function draw_box(rect, cam, id, x, y, z, color, rim)
  for _, f in ipairs(FACES) do
    if facing(cam, f.n) then
      local pts = {}
      for _, c in ipairs(f.c) do
        local px, py = M.project(cam, x + c[1] * BOX, y + c[2] * BOX, z + c[3] * BOX_H)
        pts[#pts + 1] = px
        pts[#pts + 1] = py
      end
      ui.polygon(rect, pts, { color = shaded(color, f.shade), room = id, face = f.name })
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
  return r.submap == submap and (not cam.solo or r.z == cam.floor)
end

-- Link lines between shown rooms; a link into another submap is drawn as
-- that submap's marker instead.
local function draw_links(rect, cam, l, submap, hover)
  -- An exit and its way back are one line; learned links each draw.
  local drawn = {}
  for _, c in ipairs(l.connectors) do
    local a, b = l.rooms[c.from], l.rooms[c.to]
    local pair = math.min(c.from, c.to) .. ":" .. math.max(c.from, c.to)
    local twice = c.kind == "exit" and drawn[pair]
    if not c.cross and not twice and shown(cam, a, submap) and shown(cam, b, submap) then
      if c.kind == "exit" then drawn[pair] = true end
      local ax, ay = M.project(cam, a.x, a.y, a.z)
      local bx, by = M.project(cam, b.x, b.y, b.z)
      local learned = c.kind == "hidden" or c.kind == "special"
      local color = not c.usable and COLOR.faded
        or (c.kind == "hidden" and COLOR.hidden) or (c.kind == "special" and COLOR.special)
        or COLOR.edge
      -- A link between rooms that are not neighbours on the map is a jump:
      -- dashed, so it reads as "goes far" rather than as a road.
      local far = math.abs(a.x - b.x) > 1.5 or math.abs(a.y - b.y) > 1.5
      -- Far jumps are only a hint until the pointer is on either end.
      if far and c.kind == "exit" and c.usable ~= false and hover ~= c.from and hover ~= c.to then
        color = COLOR.jump
      end
      ui.line(rect, ax, ay, bx, by, { color = color, width = far and 1 or 1.5,
        dash = (learned or far) and 0.4 or 0 })
      if learned and c.command and cam.zoom >= LABEL_ZOOM and want("link_labels") then
        label(rect, (ax + bx) / 2, (ay + by) / 2, c.command, { color = color })
      end
    end
  end
end

local UP = { u = true, up = true }
local DOWN = { d = true, down = true }

-- A faint outline where an exit leads to a room never visited.
local STEP = { n = { 0, -1 }, s = { 0, 1 }, e = { 1, 0 }, w = { -1, 0 },
  ne = { 1, -1 }, nw = { -1, -1 }, se = { 1, 1 }, sw = { -1, 1 } }
local function draw_unvisited(rect, cam, l, m, submap)
  for id, r in pairs(l.rooms) do
    local room = m.get_room(id)
    if shown(cam, r, submap) and room then
      for dir, dest in pairs(room.connections or {}) do
        local step = STEP[dir]
        if step and not m.get_room(dest) then
          -- Half a step out of the room: enough to say "an exit goes on".
          local ax, ay = M.project(cam, r.x, r.y, r.z)
          local bx, by = M.project(cam, r.x + step[1] * 0.5, r.y + step[2] * 0.5, r.z)
          ui.line(rect, ax, ay, bx, by, { color = COLOR.unvisited })
        end
      end
    end
  end
end

-- Exits from shown rooms into another area: a stub in that area's colour,
-- its rooms across the border as faded boxes (where the spot is free), and
-- the area's name once per neighbouring area, clickable. Returns the set
-- of border room ids, which the caller rims in this area's colour.
local function draw_borders(rect, cam, l, m, area, submap, hover)
  local border, named, taken = {}, {}, {}
  for _, r in pairs(l.rooms) do taken[(r.submap or "") .. ":" .. r.x .. "," .. r.y .. "," .. r.z] = true end
  local ids = {}
  for id, r in pairs(l.rooms) do
    if shown(cam, r, submap) then ids[#ids + 1] = id end
  end
  table.sort(ids)
  for _, id in ipairs(ids) do
    local r, room = l.rooms[id], m.get_room(id)
    local dirs = {}
    for dir in pairs(room and room.connections or {}) do dirs[#dirs + 1] = dir end
    table.sort(dirs)
    for _, dir in ipairs(dirs) do
      local dest = m.get_room(room.connections[dir])
      local other = dest and dest.area
      if other and other ~= area then
        border[id] = true
        local colour = area_colour(other)
        local step = STEP[dir]
        local ax, ay = M.project(cam, r.x, r.y, r.z)
        local ex, ey = ax + 1, ay - 1
        if step then
          local nx, ny = r.x + step[1], r.y + step[2]
          ex, ey = M.project(cam, r.x + step[1] * 0.5, r.y + step[2] * 0.5, r.z)
          ui.line(rect, ax, ay, ex, ey, { color = colour, width = 1.5 })
          local spot = (r.submap or "") .. ":" .. nx .. "," .. ny .. "," .. r.z
          if want("neighbours") and not taken[spot] then
            taken[spot] = true
            local faded = { r = colour.r, g = colour.g, b = colour.b, a = 140 }
            draw_box(rect, cam, dest.id, nx, ny, r.z, faded)
          end
        end
        -- The name once per area, and on every border the pointer is on.
        if not named[other] or hover == id then
          named[other] = true
          local oa = m.get_area and m.get_area(other)
          local text = "> " .. (oa and oa.display or other)
          label(rect, ex, ey, text, { color = colour })
          hits[#hits + 1] = { x = ex + 1.5, y = ey, area = other }
        end
      end
    end
  end
  return border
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

-- The hover box: `lines` ({text, colour}) in a framed panel beside the
-- point (x, y), kept inside the pane.
local function draw_hover(rect, x, y, lines, width)
  if #lines == 0 then return end
  local rw = type(rect.w) == "function" and rect:w() or rect.w
  local rh = type(rect.h) == "function" and rect:h() or rect.h
  local w, h = width, #lines + 2
  local bx, by = x + 2, y - 1
  if bx + w > rw then bx = x - 2 - w end
  bx = math.max(0, math.min(bx, rw - w))
  by = math.max(0, math.min(by, rh - h))
  ui.polygon(rect, { bx, by, bx + w, by, bx + w, by + h, bx, by + h }, { color = BOX_BG })
  local corners = { bx, by, bx + w, by, bx + w, by + h, bx, by + h }
  for i = 1, 7, 2 do
    local j = i + 2 > 8 and 1 or i + 2
    ui.line(rect, corners[i], corners[i + 1], corners[j], corners[j + 1], { color = BOX_FRAME })
  end
  for i, line in ipairs(lines) do
    ui.label(rect, bx + 2, by + i, line.text, { color = HOVER_COLOUR[line.colour] or HOVER_COLOUR.text })
  end
  return bx, by
end

-- Markers for the submaps entered from this map, beside the room you
-- enter them from.
-- The submaps entered from a room: a small framed panel beside it titled
-- "Inside", one row per submap in label order, each row clickable. Drawn
-- after the rooms and labels so nothing prints over it.
local function draw_markers(rect, cam, l, submap)
  local done, by_room = {}, {}
  for _, c in ipairs(l.connectors) do
    local a, b = l.rooms[c.from], l.rooms[c.to]
    if c.cross and shown(cam, a, submap) and b.submap and not done[b.submap]
        and l.submaps[b.submap] and l.submaps[b.submap].parent == submap then
      done[b.submap] = true
      by_room[c.from] = by_room[c.from] or {}
      table.insert(by_room[c.from], b.submap)
    end
  end
  local froms = {}
  for from in pairs(by_room) do froms[#froms + 1] = from end
  table.sort(froms)
  for _, from in ipairs(froms) do
    local subs, a = by_room[from], l.rooms[from]
    table.sort(subs, function(p, q) return l.submaps[p].label < l.submaps[q].label end)
    local x, y = M.project(cam, a.x, a.y, a.z)
    local lines, width = { { text = "Inside", colour = "muted" } }, 10
    for _, key in ipairs(subs) do
      local text = "> " .. l.submaps[key].label
      lines[#lines + 1] = { text = text, colour = "title" }
      width = math.max(width, #text + 4)
    end
    local bx, by = draw_hover(rect, x, y, lines, width)
    for i, key in ipairs(subs) do
      hits[#hits + 1] = { x = bx + width / 2, y = by + 1 + i + 0.5, submap = key, wide = width / 2 }
    end
  end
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
  labels = {}
  local m = src()
  local l = m and layout.build(area)
  if not l then return false end
  local rw = type(rect.w) == "function" and rect:w() or rect.w
  local rh = type(rect.h) == "function" and rect:h() or rect.h
  cam.w, cam.h = rw, rh

  if want("stubs") then draw_unvisited(rect, cam, l, m, submap) end
  draw_links(rect, cam, l, submap, opts.hover)
  if opts.path then draw_path(rect, cam, l, submap, opts.path) end
  local border = want("borders") and draw_borders(rect, cam, l, m, area, submap, opts.hover)
    or {}
  local rim = area_colour(area)

  -- Rooms far to near, so nearer floors cover the ones behind.
  local order = {}
  for id, r in pairs(l.rooms) do
    if shown(cam, r, submap) then
      local _, _, depth = M.project(cam, r.x, r.y, r.z)
      order[#order + 1] = { id = id, r = r, depth = depth }
    end
  end
  table.sort(order, function(a, b)
    if a.depth ~= b.depth then return a.depth < b.depth end
    return a.id < b.id
  end)
  local marks = {}
  local wps = want("waypoints") and m.list_waypoints and m.list_waypoints() or {}
  for _, wp in ipairs(wps) do
    -- Places come in opts.marks from the panel; label waypoints only.
    if not wp.place then
      marks[wp.room_id] = (marks[wp.room_id] and marks[wp.room_id] .. " " or "") .. "*" .. wp.name
    end
  end
  for id, label in pairs(want("waypoints") and opts.marks or {}) do
    marks[id] = (marks[id] and marks[id] .. " " or "") .. label
  end
  -- Stairs: "^" up, "v" down, so floors stacked in the top view show.
  local stairs = {}
  for _, c in ipairs(l.connectors) do
    local mark = UP[c.dir] and "^" or DOWN[c.dir] and "v" or nil
    if mark then
      local have = stairs[c.from] or ""
      if not have:find(mark, 1, true) then
        stairs[c.from] = mark == "^" and mark .. have or have .. mark
      end
    end
  end
  local close = cam.zoom >= LABEL_ZOOM
  local margin = BOX * cam.zoom + 2
  for _, o in ipairs(order) do
    local cx, cy = M.project(cam, o.r.x, o.r.y, o.r.z)
    -- Off the pane: nothing to draw, and the scene's room is better spent.
    if cx > -margin and cx < rw + margin and cy > -margin and cy < rh + margin then
      draw_box(rect, cam, o.id, o.r.x, o.r.y, o.r.z,
        o.id == opts.current and COLOR.current or COLOR.room, border[o.id] and rim or nil)
      hits[#hits + 1] = { x = cx, y = cy, room = o.id }
      local pointed = o.id == opts.hover
      if marks[o.id] and (close or pointed) then
        label(rect, cx + 1, cy - 1, marks[o.id], { color = COLOR.marker })
      end
      if want("stairs") and stairs[o.id] and (close or pointed) then
        label(rect, cx + BOX * cam.zoom, cy - 1, stairs[o.id], { color = COLOR.label })
      end
      -- Names: "hover" where you stand and point; "all" every room once
      -- zoomed in (the pointer's only, zoomed out); "off" none.
      local names = want("names")
      if names ~= "off" and (o.id == opts.current or pointed or (names == "all" and close)) then
        local room = m.get_room(o.id)
        local name = room and room.name or tostring(o.id)
        label(rect, cx - #name / 2, cy + 1, name, { color = COLOR.label })
      end
    end
  end
  draw_compass(rect, cam)
  for _, a in ipairs(labels) do ui.label(a[1], a[2], a[3], a[4], a[5]) end
  labels = {}
  draw_markers(rect, cam, l, submap)
  -- The hover box last, over everything.
  if opts.hover_lines and opts.hover and l.rooms[opts.hover] then
    local r = l.rooms[opts.hover]
    local hx, hy = M.project(cam, r.x, r.y, r.z)
    draw_hover(rect, hx, hy, opts.hover_lines, opts.hover_width or 46)
  end
  return true
end

-- What the last draw put under pane cell (px, py): a room id, a submap
-- name, {area = name} for a border's area name, or nil.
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
    if d <= best_d then
      best, best_d = h.room or h.submap or (h.area and { area = h.area }), d
    end
  end
  return best
end

return M
