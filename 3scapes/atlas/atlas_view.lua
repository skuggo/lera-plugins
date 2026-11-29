-- atlas_view: an area's map in 3D, drawn with ui.line / ui.polygon /
-- ui.label in a pane.
--
-- Rooms are flat boxes at (x, y, floor); floors stack with up/down links as
-- vertical lines. Normal exits are solid lines, hidden and special links
-- dashed with their command as a label, links from another boot faded.
-- Rooms seen through an exit but never visited are faint outlines. The
-- camera orbits the panel centre. Coordinates are fractional cells local to
-- the pane, the unit the vector API takes.
local layout = require("atlas_layout")

local M = {}

local source = nil

function M.set_source(src)
  source = src
end

local function src()
  return source or (plugin and plugin.get and plugin.get("mapper"))
end

-- How far apart floors sit, in room steps.
local FLOOR_H = 1.6
-- Half a room box, in room steps.
local BOX = 0.3
-- Cells are about twice as tall as wide: a room step down the screen is
-- half as many cells as one across.
local ASPECT = 0.5
-- How close (in cells) a click must land to pick a room or marker.
local PICK_RADIUS = 2.5

local COLOR = {
  room = { r = 90, g = 110, b = 140, a = 255 },
  current = { r = 230, g = 190, b = 60, a = 255 },
  edge = { r = 200, g = 200, b = 200, a = 255 },
  hidden = { r = 120, g = 200, b = 230, a = 255 },
  special = { r = 220, g = 140, b = 230, a = 255 },
  faded = { r = 150, g = 150, b = 150, a = 80 },
  unvisited = { r = 120, g = 120, b = 120, a = 90 },
  marker = { r = 240, g = 200, b = 120, a = 255 },
  label = { r = 230, g = 230, b = 230, a = 255 },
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

-- The room box at (x, y, z): a full square facing the viewer at the
-- room's projected centre, so a room reads the same from any angle. A cell
-- is twice as tall as wide, so the square is half as many cells tall.
local function box_points(cam, x, y, z)
  local cx, cy = M.project(cam, x, y, z)
  local hw = BOX * cam.zoom
  local hh = hw * ASPECT
  return { cx - hw, cy - hh, cx + hw, cy - hh, cx + hw, cy + hh, cx - hw, cy + hh }
end

local function outline(rect, pts, color)
  for i = 1, 7, 2 do
    local j = i + 2 > 8 and 1 or i + 2
    ui.line(rect, pts[i], pts[i + 1], pts[j], pts[j + 1], { color = color })
  end
end

local function shown(cam, r, submap)
  return r.submap == submap and (not cam.solo or r.z == cam.floor)
end

-- Link lines between shown rooms; a link into another submap is drawn as
-- that submap's marker instead.
local function draw_links(rect, cam, l, submap)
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
      ui.line(rect, ax, ay, bx, by, { color = color, dash = learned and 0.4 or 0 })
      if learned and c.command then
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
          local pts = box_points(cam, r.x + step[1], r.y + step[2], r.z)
          outline(rect, pts, COLOR.unvisited)
        end
      end
    end
  end
end

-- Markers for the submaps entered from this map, beside the room you
-- enter them from.
local function draw_markers(rect, cam, l, submap)
  local done = {}
  for _, c in ipairs(l.connectors) do
    local a, b = l.rooms[c.from], l.rooms[c.to]
    if c.cross and shown(cam, a, submap) and b.submap and not done[b.submap]
        and l.submaps[b.submap] and l.submaps[b.submap].parent == submap then
      done[b.submap] = true
      local x, y = M.project(cam, a.x + 0.5, a.y + 0.5, a.z)
      local text = "[" .. l.submaps[b.submap].label .. "]"
      label(rect, x, y, text, { color = COLOR.marker })
      hits[#hits + 1] = { x = x + #text / 2, y = y + 0.5, submap = b.submap }
    end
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

  draw_unvisited(rect, cam, l, m, submap)
  draw_links(rect, cam, l, submap)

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
  for _, wp in ipairs(m.list_waypoints and m.list_waypoints() or {}) do
    -- Places come in opts.marks from the panel; label waypoints only.
    if not wp.place then
      marks[wp.room_id] = (marks[wp.room_id] and marks[wp.room_id] .. " " or "") .. "*" .. wp.name
    end
  end
  for id, label in pairs(opts.marks or {}) do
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
  for _, o in ipairs(order) do
    local pts = box_points(cam, o.r.x, o.r.y, o.r.z)
    ui.polygon(rect, pts, { color = o.id == opts.current and COLOR.current or COLOR.room })
    outline(rect, pts, COLOR.edge)
    local cx, cy = M.project(cam, o.r.x, o.r.y, o.r.z)
    hits[#hits + 1] = { x = cx, y = cy, room = o.id }
    if marks[o.id] then
      label(rect, cx + 1, cy - 1, marks[o.id], { color = COLOR.marker })
    end
    if stairs[o.id] then
      label(rect, cx + BOX * cam.zoom, cy - 1, stairs[o.id], { color = COLOR.label })
    end
    -- Names only where you stand and where you point: all of them would
    -- bury the map.
    if o.id == opts.current or o.id == opts.hover then
      local room = m.get_room(o.id)
      local name = room and room.name or tostring(o.id)
      label(rect, cx - #name / 2, cy + 1, name, { color = COLOR.label })
    end
  end
  draw_markers(rect, cam, l, submap)
  for _, a in ipairs(labels) do ui.label(a[1], a[2], a[3], a[4], a[5]) end
  labels = {}
  return true
end

-- What the last draw put under pane cell (px, py): a room id, a submap
-- name, or nil.
function M.pick(px, py)
  local best, best_d = nil, PICK_RADIUS
  for _, h in ipairs(hits) do
    -- Measure in room-ish units: a cell down is about two across.
    local dx, dy = h.x - px, (h.y - py) * 2
    local d = math.sqrt(dx * dx + dy * dy)
    if d <= best_d then
      best, best_d = h.room or h.submap, d
    end
  end
  return best
end

return M
