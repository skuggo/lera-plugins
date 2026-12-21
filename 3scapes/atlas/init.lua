-- Atlas Plugin for Lera
-- Per-area maps in 3D, built from mapper's rooms and learned links.
--
-- As a pane (wm.assign("map", atlas)) or a popup (/atlas), the map follows
-- the area and submap you stand in unless one is pinned. Drag to turn and
-- tumble, wheel to zoom, Shift-drag, right-drag or Alt-arrows to move the
-- map (the view glides after each), Alt-PgUp/PgDn for the
-- floor, Alt-F for one floor alone, Alt-T for the flat top view, Alt-W or the
-- [Tree] button for the waypoint tree. Click a
-- submap's [marker] to open it and the top row to go back. [Settings]
-- opens a column of display settings and area colours; an area's name on a
-- border opens that area's map. A strip under the map shows the room under
-- the pointer (else the one you stand in): its description, exits, monsters
-- seen and note, and the submaps it leads into, clickable. A terminal
-- without the GUI's vector drawing gets mapview's text map instead.
local layout = require("atlas_layout")
local view = require("atlas_view")
local library = require("atlas_library")
local tree = require("atlas_tree")
local route = require("atlas_route")
local settings = require("atlas_settings")
local settings_panel = require("atlas_settings_panel")
local hover = require("atlas_hover")
local rating = require("atlas_rating")
local autoroutes = require("atlas_autoroutes")
local area_names = require("atlas_names")
local repair = require("atlas_repair")
local repin = require("atlas_repin")
local hell = require("atlas_hell")
-- Lera's C speedwalk module: flatten turns a path string into commands.
local SPEEDWALK_C = speedwalk
local function speedwalk_flatten()
  return type(SPEEDWALK_C) == "table" and SPEEDWALK_C.flatten or nil
end
local perf = require("atlas_perf")

local M = {}
M.name = "atlas"
M.version = "1.0"
M.priority = 65
-- In the Windows launcher: a click opens the full atlas.
M.window_launcher = { label = "Atlas", compact_label = "Atlas", order = 5 }

local command
do
  local ok, mod = pcall(require, "command")
  if ok then command = mod end
end

local cam = view.camera()
-- What the panel shows, and whether it follows you.
local shown = { area = nil, submap = nil, pinned = false, last_room = nil }
local drag = nil
local hovered = nil   -- the room under the pointer, named on the map
-- The route to the hovered room, worked out once per room, place and map
-- change: {key, route} (route false when there is none).
local hover_route = nil
-- The room a right click picked: '/atlas roomnote' notes it.
local note_room = nil
-- The details strip under the map: how tall it is (frame line included),
-- where it starts (pane rows below the top border, nil when not drawn) and
-- its submap names, clickable: {x0, x1, key} on row `strip_sub_row`.
local STRIP_H, STRIP_H_SMALL = 8, 4
local strip_top = nil
local strip_hits, strip_sub_row = {}, nil
local bind_ids = {}
local command_id = nil
local popup_open = false

-- Turning and panning speeds, per cell of pointer travel.
local YAW_PER_CELL = 0.08
local PITCH_PER_CELL = 0.15
local MIN_ZOOM, MAX_ZOOM = 1.5, 20
-- The drawn view closes this share of its distance to the camera each
-- frame, so turning, zooming and panning glide instead of jumping.
local GLIDE = 0.4
local GLIDE_KEYS = { "yaw", "pitch", "zoom", "pan_x", "pan_y" }
local GLIDE_FRAME_MS = 16

local function mapper()
  return plugin.get("mapper")
end

-- The map data built from the mudlib, handed to the mapper once both are
-- loaded (the mapper may load after the atlas: also tried on each draw
-- until it takes).
local mudmap = nil
local mudmap_given = false
local function give_mudmap()
  if mudmap_given then return end
  local m = mapper()
  if not (m and m.set_shipped) then return end
  if mudmap == nil then
    local ok, mod = pcall(require, "atlas_mudmap")
    mudmap = ok and mod.new() or false
  end
  if mudmap and mudmap.available() then
    m.set_shipped(mudmap)
    area_names.set_shipped(mudmap)
  end
  mudmap_given = true
end

function M.mudmap()
  return mudmap or nil
end

local function redraw()
  if ui.dirty then ui.dirty() end
end

-- The camera the map is drawn with. Input moves `cam`; each frame this
-- one closes in on it.
local seen = nil
local glide_timer = nil

-- The tree column: whether it shows, how wide it was drawn, where the
-- [Tree] button sits on the top border (pane columns), and where the
-- pointer last was (a popup's wheel carries no position).
local tree_on = false
local map_dx = 0
local button_x = nil
local last_fx = nil
local last_fy = nil
local TREE_BUTTON = "[Tree]"
-- The standard views, as buttons beside [Tree]: label, camera yaw/pitch.
local VIEW_BUTTONS = {
  { key = "top", text = "[Top]", yaw = 0, pitch = 0 },
  { key = "3d", text = "[3D]", yaw = 0, pitch = view.TILT },
}
local view_x = {}   -- button key -> its column on the top border
-- The settings column (right of the map): open or not, where its button
-- sits, where the column starts, and the rows it drew.
local settings_on = false
local settings_x = nil
local settings_dx = nil
local settings_rows = {}
local SETTINGS_BUTTON = "[Settings]"
-- [Areas] opens the area list (the library) to show a map of somewhere else.
local areas_x = nil
local AREAS_BUTTON = "[Areas]"
-- [Hell n/6] while you stand in the Hell cube: learns this week's words.
local hell_x = nil
local hell_text = nil
local AREAS_MIN_WIDTH = 80

-- Move `seen` a step towards `cam`; true while it is still on its way.
local function glide()
  if not seen then
    seen = {}
    for k, v in pairs(cam) do seen[k] = v end
    return false
  end
  local moving = false
  for _, k in ipairs(GLIDE_KEYS) do
    local d = cam[k] - seen[k]
    if math.abs(d) < 1e-4 then
      seen[k] = cam[k]
    else
      seen[k] = seen[k] + d * GLIDE
      moving = true
    end
  end
  seen.floor, seen.solo = cam.floor, cam.solo
  return moving
end

-- Ask for the next frame while the view is still gliding.
local function keep_gliding()
  if glide_timer or not (timer and timer.after) then return end
  glide_timer = timer.after(GLIDE_FRAME_MS, function()
    glide_timer = nil
    redraw()
  end)
end

local function rect_xywh(rect)
  if type(rect.x) == "function" then return rect:x(), rect:y(), rect:w(), rect:h() end
  return rect.x, rect.y, rect.w, rect.h
end

-- Follow the room you stand in: when it changes, show its area and the
-- submap it belongs to. Between moves, what you browsed to stays.
-- Point the camera at the middle of `area`'s map (`submap`, nil for main).
local function centre_on(area, submap)
  local l = area and layout.build(area)
  if not l then return end
  local sx, sy, n = 0, 0, 0
  for _, r in pairs(l.rooms) do
    if r.submap == submap then sx, sy, n = sx + r.x, sy + r.y, n + 1 end
  end
  if n > 0 then cam.pan_x, cam.pan_y = sx / n, sy / n end
end

-- The room you stand in, or nil off the map.
local function current_id()
  local m = mapper()
  local cur = m and m.current_room and m.current_room()
  return cur and cur.id or nil
end

-- The mudlib path of room number `id` (from the shipped map), or nil.
local function path_of(id)
  local m = mapper()
  local r = m and m.shipped_room and m.shipped_room(id)
  return r and r.path or nil
end

-- The path of the room you stand in, or nil.
local function current_path()
  local id = current_id()
  return id and path_of(id) or nil
end

-- The exits of the room you stand in, word -> number, straight from its
-- last Room.Info (the mapper keeps old numbers, which in the Hell cube are
-- last week's).
local function fresh_exits()
  local ri = plugin.get("roominfo")
  return ri and ri.exit_destinations and ri.exit_destinations() or {}
end

-- The Hell cube: learn from the room you came into, and take the button's
-- walk on a step.
local HELL_STEP_WAIT = 10   -- seconds a walk step may take before the walk gives up
local hell_sent_at = nil
-- A ".place" typed where speedwalk cannot confirm you stand (after a goto,
-- a portal, a walk a monster cut short) comes here: the map knows where
-- you are and walks there from your room. Set again on room changes, as
-- speedwalk may load after the atlas.
local away_set = false
local function set_away()
  local sw = plugin.get("speedwalk")
  if away_set or not (sw and sw.set_away_handler) then return end
  sw.set_away_handler(function(dest) return tree.go_typed(dest) end)
  away_set = true
end

local function hell_on_room(rid)
  hell.tick(os.time())
  local path = path_of(rid)
  local dests = fresh_exits()
  -- A step that never arrived (no such way after all): a later move is not
  -- its answer.
  if hell.probing() and hell_sent_at and os.time() - hell_sent_at > HELL_STEP_WAIT then
    hell.stop_probe()
    print("[atlas] Hell walk stopped (a step did not arrive); known: "
      .. (hell.describe() ~= "" and hell.describe() or "nothing"))
  end
  if hell.probing() then
    local word, why = hell.probe_step(path, dests, path_of)
    if word then
      hell_sent_at = os.time()
      mud.send(word)
    elseif why == "back" then
      print("[atlas] Hell this week: " .. hell.describe())
    else
      print("[atlas] Hell walk stopped (" .. tostring(why) .. "); known: "
        .. (hell.describe() ~= "" and hell.describe() or "nothing"))
    end
  elseif path and hell.in_cube(path) then
    hell.learn_room(path, dests, path_of)
  end
end

-- The [Hell] button and '/atlas hell': say what is known, or walk the
-- words not known yet and come back.
function M.hell_press()
  hell.tick(os.time())
  local path = current_path()
  if not (path and hell.in_cube(path)) then
    return "[atlas] stand in the Hell cube (the Swirling Mists) first"
  end
  local dests = fresh_exits()
  hell.learn_room(path, dests, path_of)
  if hell.known_count() == 6 then
    return "[atlas] Hell this week: " .. hell.describe()
      .. ". n/s/e/w/u/d use them while you are in the cube."
  end
  if route.is_walking() then return "[atlas] finish or stop the walk first" end
  local word, why = hell.start_probe(path, dests)
  if not word then return "[atlas] cannot learn the Hell words here (" .. tostring(why) .. ")" end
  hell_sent_at = os.time()
  mud.send(word)
  return "[atlas] walking the Hell words not known yet ("
    .. table.concat(hell.missing(), ", ") .. "), then back here"
end

-- Typed n/s/e/w/u/d (and the long forms) in the cube: this week's word.
local hell_alias = nil
local function hell_alias_add()
  if hell_alias or not (alias and alias.add) then return end
  hell_alias = alias.add("^(n|s|e|w|u|d|north|south|east|west|up|down)$", function(text)
    local path = current_path()
    if path and hell.in_cube(path) then
      hell.tick(os.time())
      local word = hell.translate(text)
      if word then return word end
    end
    return text
  end)
end

-- Show `area`/`submap` and keep it there until you move.
local function hold(area, submap)
  shown.area, shown.submap, shown.pinned = area, submap, true
  shown.pin_room = current_id()
end

local function follow()
  local m = mapper()
  local cur = m and m.current_room and m.current_room()
  if shown.pinned then
    -- What you browsed to stays until you move; then the map follows you.
    if not (cur and cur.id ~= shown.pin_room) then return end
    shown.pinned = false
  end
  if not cur then
    -- Somewhere the map does not know (an unmapped area, the Chaos Sea):
    -- with nothing shown yet, show the area you were in last.
    if not shown.area then
      local last = library.entries()[1]
      if last then
        shown.area, shown.submap, shown.last_visited = last.name, nil, true
      end
    end
    return
  end
  if cur.id == shown.last_room then return end
  shown.last_room = cur.id
  shown.last_visited = false
  shown.area = cur.area or "Ungrouped"
  local l = layout.build(shown.area)
  local r = l and l.rooms[cur.id]
  shown.submap = r and r.submap or nil
  -- Keep your room in the middle; the view glides there.
  if r then
    cam.pan_x, cam.pan_y, cam.floor = r.x, r.y, r.z
  end
end

-- The way from the area's main map to the one shown: {text, submap} each,
-- the main map's submap false.
local function crumb_parts()
  if not shown.area then return {} end
  local parts = {}
  local l = shown.submap and layout.build(shown.area)
  local sub = shown.submap
  while sub and l and l.submaps[sub] do
    table.insert(parts, 1, { text = l.submaps[sub].label, submap = sub })
    sub = l.submaps[sub].parent
  end
  -- Your own name for the area ('/atlas name') when it has one.
  local m = mapper()
  local a = m and m.get_area and m.get_area(shown.area)
  table.insert(parts, 1, { text = a and a.display or area_names.plain(shown.area), submap = false })
  return parts
end

-- "Town > Hall > Cellar": the way from the area's main map to this one.
function M.breadcrumb()
  local out = {}
  for _, p in ipairs(crumb_parts()) do out[#out + 1] = p.text end
  return table.concat(out, " > ")
end

-- A click on a room's red "!" or on the title's "[N changed]" asks what to
-- reset: {room = id or nil, area = name}, answered on a bar under the
-- title ({x0, x1, act} per button, in pane columns).
local reset_ask = nil
local reset_hits = {}

-- Reset a changed layout: "room" (room_id, else where you stand), "area"
-- (area_name, else that room's area, else the one shown) or "changing"
-- (every changing area). Returns what it reports.
function M.reset(what, room_id, area_name)
  local m = mapper()
  if not (m and m.reset_room) then return "[atlas] this mapper cannot reset rooms" end
  if what == "changing" then
    local n = m.reset_changing()
    if n == 0 then return "[atlas] no changing areas with walked rooms to reset" end
    return "[atlas] reset " .. n .. (n == 1 and " changing area" or " changing areas")
      .. "; they map afresh as you walk (/atlas undo takes it back)"
  end
  local cur = m.current_room and m.current_room()
  local id = room_id or (cur and cur.id)
  local room = id and m.get_room(id)
  if what == "room" then
    if not room then return "[atlas] no room to reset" end
    if not m.reset_room(id) then return "[atlas] nothing walked in " .. room.name .. " to reset" end
    return "[atlas] reset " .. room.name .. "; it maps afresh as you walk (/atlas undo takes it back)"
  end
  if what == "area" then
    local name = area_name or (room and room.area) or shown.area
    if not name then return "[atlas] no area to reset" end
    if not m.reset_area(name) then
      return "[atlas] nothing walked in " .. tostring(name) .. " to reset"
    end
    return "[atlas] reset " .. name .. "; it maps afresh as you walk (/atlas undo takes it back)"
  end
  return "[atlas] /atlas reset room|area|changing"
end

-- The bar under the title while reset_ask is open.
local function draw_reset_bar(x, y, dx)
  reset_hits = {}
  if not reset_ask then return end
  local parts = { { text = "Exits changed:" } }
  if reset_ask.room then parts[#parts + 1] = { text = "[Reset room]", act = "room" } end
  parts[#parts + 1] = { text = "[Reset area]", act = "area" }
  parts[#parts + 1] = { text = "[Cancel]", act = "cancel" }
  local at = dx + 2
  for _, p in ipairs(parts) do
    ui.text(ui.rect(x + at, y, #p.text, 1), p.text)
    if p.act then reset_hits[#reset_hits + 1] = { x0 = at, x1 = at + #p.text, act = p.act } end
    at = at + #p.text + 1
  end
end

-- The title on the top border, drawn by hand so each part of the path can
-- be clicked: {x0, x1, submap} per part, in pane columns.
local crumb_hits = {}
local function draw_title(x, y, width, opts)
  crumb_hits = {}
  if not shown.area then
    ui.text(ui.rect(x + 2, y, math.max(1, width), 1), " " .. (opts.title or "Atlas") .. " ")
    return
  end
  local text, at = " ", 3
  for i, p in ipairs(crumb_parts()) do
    if i > 1 then
      text = text .. " > "
      at = at + 3
    end
    crumb_hits[#crumb_hits + 1] = { x0 = at, x1 = at + #p.text, submap = p.submap }
    text = text .. p.text
    at = at + #p.text
  end
  -- Rooms whose exits changed since they were mapped: click to reset.
  local m = mapper()
  local n = m and m.mismatch_count and m.mismatch_count(shown.area) or 0
  if n > 0 then
    local tag = "[" .. n .. " changed]"
    crumb_hits[#crumb_hits + 1] = { x0 = at + 2, x1 = at + 2 + #tag, changed = true }
    text = text .. "  " .. tag
    at = at + 2 + #tag
  end
  local summary = library.summary(shown.area)
  text = text .. (shown.last_visited and " (last visited)" or "")
    .. (summary and ("  [" .. summary .. "]") or "") .. " "
  if #text > width then text = text:sub(1, math.max(0, width)) end
  ui.text(ui.rect(x + 2, y, math.max(1, #text), 1), text)
end

function M.render(rect, opts)
  opts = opts or {}
  if not ui.line then
    -- No vector drawing here: the text map stands in.
    local text = plugin.get("mapview") or mapper()
    if text and text.render then text.render(rect, opts) end
    return
  end
  give_mudmap()
  follow()
  local x, y, w, h = rect_xywh(rect)
  ui.box(rect, "single")
  if w <= 2 or h <= 2 then return end
  button_x = w - #TREE_BUTTON - 2
  ui.text(ui.rect(x + button_x, y, #TREE_BUTTON, 1), TREE_BUTTON)
  local bx = button_x
  for i = #VIEW_BUTTONS, 1, -1 do
    local b = VIEW_BUTTONS[i]
    bx = bx - #b.text - 1
    view_x[b.key] = bx
    ui.text(ui.rect(x + bx, y, #b.text, 1), b.text)
  end
  settings_x = bx - #SETTINGS_BUTTON - 1
  ui.text(ui.rect(x + settings_x, y, #SETTINGS_BUTTON, 1), SETTINGS_BUTTON)
  -- [Areas] only where the title keeps its room ('/atlas library' works anywhere).
  areas_x = nil
  if w >= AREAS_MIN_WIDTH then
    areas_x = settings_x - #AREAS_BUTTON - 1
    ui.text(ui.rect(x + areas_x, y, #AREAS_BUTTON, 1), AREAS_BUTTON)
  end
  -- [Hell n/6] only in the Hell cube.
  hell_x, hell_text = nil, nil
  local here = current_path()
  if here and hell.in_cube(here) then
    hell.tick(os.time())
    hell_text = "[Hell " .. hell.known_count() .. "/6]"
    hell_x = (areas_x or settings_x) - #hell_text - 1
    ui.text(ui.rect(x + hell_x, y, #hell_text, 1), hell_text)
  end
  draw_title(x, y, (hell_x or areas_x or settings_x) - 3, opts)
  map_dx = 0
  if tree_on then
    map_dx = math.min(tree.WIDTH, math.max(0, w - 12))
    tree.render(x + 1, y + 1, map_dx, h - 2)
  end
  -- The settings column on the right, when it fits beside the map.
  local set_w = 0
  settings_dx = nil
  if settings_on and w - 2 - map_dx > settings_panel.WIDTH + 12 then
    set_w = settings_panel.WIDTH
    settings_dx = w - 1 - set_w
    settings_rows = settings_panel.rows(M.areas_shown())
    settings_panel.render(settings_rows, x + settings_dx, y + 1, set_w, h - 2)
  end
  if not shown.area then
    ui.text(ui.rect(x + 1 + map_dx + 2, y + 2, math.max(1, w - 4 - map_dx), 1),
      "Nothing mapped yet: walk somewhere with room ids to start a map.")
    return
  end
  local m = mapper()
  local cur = m and m.current_room and m.current_room()
  -- Speedwalk places pinned to their rooms show beside the waypoints.
  local marks = {}
  local sw = plugin.get("speedwalk")
  for name, id in pairs(sw and sw.place_rooms and sw.place_rooms() or {}) do
    marks[id] = (marks[id] and marks[id] .. " " or "") .. "." .. name
  end
  -- A speedwalk that just ended may have tied its place: trace from it
  -- (cheap when nothing changed).
  tree.maybe_tie()
  if glide() then keep_gliding() end
  local _, path = M.hover_info(cur)
  local inner_w = w - 2 - map_dx - set_w
  local strip_h = 0
  if settings.get("details") then
    strip_h = (h - 2 >= 20) and STRIP_H or ((h - 2 >= 10) and STRIP_H_SMALL or 0)
  end
  local map_h = h - 2 - strip_h
  strip_top = strip_h > 0 and map_h or nil
  view.draw(ui.rect(x + 1 + map_dx, y + 1, inner_w, map_h), shown.area,
    shown.submap, seen,
    { current = cur and cur.id, hover = hovered, marks = marks, path = path })
  if strip_h > 0 then M.draw_strip(x + 1 + map_dx, y + 1 + map_h, inner_w, strip_h, cur, marks) end
  draw_reset_bar(x, y + 1, map_dx)
end

-- The way from where you stand to the hovered room, cached until you move
-- or the map changes. False when there is none.
local function route_to_hovered(cur)
  if not (cur and hovered) or cur.id == hovered then return nil end
  local m = mapper()
  local key = cur.id .. ":" .. hovered .. ":" .. (m and m.generation and m.generation() or 0)
  if hover_route and hover_route.key == key then return hover_route.route end
  local r = route.find(cur.id, hovered)
  hover_route = { key = key, route = r or false }
  return hover_route.route
end

-- The hover box's lines and the route preview's rooms for the room under
-- the pointer, as the settings allow; nil, nil when nothing is pointed at.
function M.hover_info(cur)
  if not hovered then return nil, nil end
  local m = mapper()
  local r = route_to_hovered(cur)
  local lines = hover.lines(m, hovered, { now = lera.time(), current = cur and cur.id, route = r })
  local path = nil
  if r and settings.get("route_preview") then
    path = { cur.id }
    for _, id in ipairs(r.rooms) do path[#path + 1] = id end
  end
  return lines, path
end

-- The details strip: a rule, then the room under the pointer (else the one
-- you stand in): name, area and the way there on the first line, then its
-- description, exits, monsters seen and note, as many lines as fit. A
-- room that leads into submaps lists them on the last row, clickable.
function M.draw_strip(sx, sy, sw, sh, cur, marks)
  strip_hits, strip_sub_row = {}, nil
  local rect = ui.rect(sx, sy, sw, sh)
  ui.text(ui.rect(sx, sy, sw, 1), string.rep("-", sw))
  local m = mapper()
  local id = hovered or (cur and cur.id)
  if not id or not (m and m.get_room(id)) then
    view.draw_label(rect, 1, 1, "Point at a room to see its details here.", { color = view.colour("muted") })
    return
  end
  local l = shown.area and layout.build(shown.area)
  local subs = l and l.rooms[id] and view.entered_from(l, id, shown.submap) or {}
  local leads = M.leads_to(id)
  local untaken = M.unwalked_special(id)
  local links_row = #subs > 0 or #leads > 0 or #untaken > 0
  local rows = sh - 1 - (links_row and 1 or 0)
  local r = (id == hovered and settings.get("route_preview")) and route_to_hovered(cur) or nil
  local marked = view.room_marks(m, id, marks)
  local lines = hover.lines(m, id, { now = lera.time(), current = cur and cur.id, route = r,
    width = math.max(10, sw - 2), desc_lines = math.max(1, rows - 2 - (marked and 1 or 0)),
    marks = marked })
  for i = 1, math.min(rows, #lines) do
    view.draw_label(rect, 1, i, lines[i].text, { color = view.colour(lines[i].colour) })
  end
  if links_row then
    strip_sub_row = sh - 1
    local at = 1
    -- One clickable row: the submaps entered here, then the areas its
    -- exits lead into.
    local function heading(text)
      view.draw_label(rect, at, strip_sub_row, text, { color = view.colour("muted") })
      at = at + #text + 2
    end
    local function segment(text, hit)
      if at + #text > sw - 1 then return false end
      view.draw_label(rect, at, strip_sub_row, text, { color = view.colour("title") })
      hit.x0, hit.x1 = at, at + #text
      strip_hits[#strip_hits + 1] = hit
      at = at + #text + 3
      return true
    end
    if #subs > 0 then
      heading("Inside:")
      for _, s in ipairs(subs) do
        if not segment("> " .. s.label, { key = s.key }) then break end
      end
    end
    if #leads > 0 then
      if #subs > 0 then at = at + 1 end
      heading("Leads to:")
      for _, lt in ipairs(leads) do
        if not segment("> " .. lt.label .. " (" .. lt.dir .. ")", { area = lt.area }) then break end
      end
    end
    if #untaken > 0 then
      if #subs > 0 or #leads > 0 then at = at + 1 end
      heading("Not walked:")
      for _, cmd in ipairs(untaken) do
        if not segment("> " .. cmd, { explore = { room = id, dir = cmd } }) then break end
      end
    end
  end
end

-- Directions the map draws itself (ghost boxes for compass steps, floors
-- for up and down); every other listed exit is a special one.
local MAP_DIRS = { n = true, s = true, e = true, w = true, ne = true, nw = true, se = true,
  sw = true, u = true, d = true, up = true, down = true, north = true, south = true,
  east = true, west = true, northeast = true, northwest = true, southeast = true,
  southwest = true }

-- Room `id`'s listed exits that are not compass steps and were never taken
-- (no known room behind them, no learned link by that command), sorted.
function M.unwalked_special(id)
  local m = mapper()
  local room = m and m.get_room(id)
  if not room then return {} end
  local learned = {}
  for _, link in ipairs(m.links and m.links(id) or {}) do learned[link.command or ""] = true end
  local out = {}
  for _, ex in ipairs(room.exits or {}) do
    local dest = (room.connections or {})[ex]
    if not MAP_DIRS[ex] and not learned[ex] and not (dest and m.get_room(dest)) then
      out[#out + 1] = ex
    end
  end
  table.sort(out)
  return out
end

-- Go through exit `dir` of room `room_id`: send it when you stand there,
-- else walk to the room first.
function M.explore(room_id, dir)
  if current_id() == room_id then
    mud.send(dir)
    return true
  end
  print("[atlas] walking to the room first; then take '" .. dir .. "' from there")
  return M.walk_to(room_id)
end

-- The areas room `id`'s exits lead into, other than its own: {area, label
-- (your name for it, else its own), dir}, by direction.
function M.leads_to(id)
  local m = mapper()
  local room = m and m.get_room(id)
  if not room then return {} end
  local out, seen_area = {}, {}
  local dirs = {}
  for dir in pairs(room.connections or {}) do dirs[#dirs + 1] = dir end
  table.sort(dirs)
  for _, dir in ipairs(dirs) do
    local dest = m.get_room(room.connections[dir])
    if dest and dest.area and dest.area ~= room.area and not seen_area[dest.area] then
      seen_area[dest.area] = true
      local a = m.get_area and m.get_area(dest.area)
      out[#out + 1] = { area = dest.area, label = a and a.display or area_names.plain(dest.area), dir = dir }
    end
  end
  return out
end

-- Go up from a submap to its parent map.
local function go_back()
  if not shown.submap then return end
  local l = layout.build(shown.area)
  local info = l and l.submaps[shown.submap]
  shown.submap = info and info.parent or nil
  centre_on(shown.area, shown.submap)
end

-- A click that did not drag: the top row leads back, a marker opens its
-- submap, a room is handed to M.on_room_click.
local function click(fx, fy)
  -- The reset bar under the title, while it is open.
  if reset_ask and fy >= 1 and fy < 2 then
    for _, b in ipairs(reset_hits) do
      if fx >= b.x0 and fx < b.x1 then
        local ask = reset_ask
        reset_ask = nil
        if b.act ~= "cancel" then print(M.reset(b.act, ask.room, ask.area)) end
        return
      end
    end
  end
  if fy < 1 then
    if button_x and fx >= button_x and fx < button_x + #TREE_BUTTON then
      tree_on = not tree_on
      return
    end
    if settings_x and fx >= settings_x and fx < settings_x + #SETTINGS_BUTTON then
      settings_on = not settings_on
      return
    end
    if areas_x and fx >= areas_x and fx < areas_x + #AREAS_BUTTON then
      M.open_library()
      return
    end
    if hell_x and hell_text and fx >= hell_x and fx < hell_x + #hell_text then
      print(M.hell_press())
      return
    end
    for _, b in ipairs(VIEW_BUTTONS) do
      local bx = view_x[b.key]
      if bx and fx >= bx and fx < bx + #b.text then
        cam.yaw, cam.pitch = b.yaw, b.pitch
        return
      end
    end
    for _, c in ipairs(crumb_hits) do
      if fx >= c.x0 and fx < c.x1 and c.changed then
        local m = mapper()
        local cur = m and m.current_room and m.current_room()
        reset_ask = { area = shown.area, room = cur and cur.area == shown.area and cur.id or nil }
        return
      end
      if fx >= c.x0 and fx < c.x1 then
        M.pin(shown.area, c.submap or nil)
        return
      end
    end
    go_back()
    return
  end
  if tree_on and fx - 1 < map_dx then
    tree.click(math.floor(fx - 1), math.floor(fy - 1))
    return
  end
  if settings_dx and fx >= settings_dx then
    local act = settings_panel.click(settings_rows, math.floor(fy))
    if act == "reset_changing" then print(M.reset("changing")) end
    return
  end
  -- The details strip: a submap name opens that submap.
  if strip_top and fy - 1 >= strip_top then
    local row, col = math.floor(fy - 1 - strip_top), fx - 1 - map_dx
    if strip_sub_row and row == strip_sub_row then
      for _, s in ipairs(strip_hits) do
        if col >= s.x0 and col < s.x1 then
          if s.explore then
            M.explore(s.explore.room, s.explore.dir)
          elseif s.area then
            M.pin(s.area, nil)
          else
            shown.submap = s.key
            centre_on(shown.area, s.key)
          end
          return
        end
      end
    end
    return
  end
  local hit = view.pick(fx - 1 - map_dx, fy - 1)
  if type(hit) == "table" and hit.changed then
    -- A red "!": ask whether to reset the room or its area.
    local m = mapper()
    local r = m and m.get_room(hit.changed)
    reset_ask = { room = hit.changed, area = r and r.area or shown.area }
  elseif type(hit) == "table" and hit.entry then
    -- A "[+N]" tag: this room's submaps are listed in the strip.
    hovered = hit.entry
  elseif type(hit) == "table" and hit.area then
    -- A border's area name: open that area's map.
    M.pin(hit.area, nil)
  elseif type(hit) == "table" and hit.explore then
    M.explore(hit.explore.room, hit.explore.dir)
  elseif type(hit) == "table" and hit.jump then
    -- A link into another map: show where it lands.
    M.focus(hit.jump)
  elseif type(hit) == "table" and hit.up then
    -- A submap's way in: show the room it is entered from.
    M.focus(hit.up.room)
  elseif type(hit) == "string" then
    shown.submap = hit
    centre_on(shown.area, hit)
  elseif type(hit) == "number" and M.on_room_click then
    M.on_room_click(hit)
  end
end

local function pan_by(dx, dy)
  -- Screen travel back into the map's own directions.
  local c, s = math.cos(cam.yaw), math.sin(cam.yaw)
  cam.pan_x = cam.pan_x - (dx * c + dy * s)
  cam.pan_y = cam.pan_y - (-dx * s + dy * c)
end

function M.on_pointer(event)
  local fx = event.fx or (event.x + 0.5)
  local fy = event.fy or (event.y + 0.5)
  last_fx, last_fy = fx, fy
  if event.kind == "down" then
    -- Right drag, or left drag with shift held, moves the map. In the tree
    -- column or on the top border a press is only ever a click.
    local shift = ui.pointer_mods and ui.pointer_mods()
    drag = { button = event.button, x = fx, y = fy, start_x = fx, start_y = fy, moved = false,
      still = fy < 1 or (tree_on and fx - 1 < map_dx),
      pan = event.button == "right" or event.button == "middle" or shift == true }
    return true
  end
  if not drag then
    -- Moving with no button held: name the room under the pointer.
    if event.kind == "move" then
      -- Over the details strip the room stays as it was, to read and click.
      if strip_top and fy - 1 >= strip_top then return true end
      local hit = view.pick(fx - 1 - map_dx, fy - 1)
      local room = type(hit) == "number" and hit or nil
      if room ~= hovered then
        hovered = room
        redraw()
      end
      return true
    end
    return false
  end
  if event.kind == "move" and drag.still then return true end
  if not drag.still and math.abs(fx - drag.start_x) + math.abs(fy - drag.start_y) > 0.5 then
    drag.moved = true
  end
  if event.kind == "move" then
    local dx, dy = fx - drag.x, fy - drag.y
    if drag.pan then
      pan_by(dx / cam.zoom, dy * 2 / cam.zoom)
    else
      -- No stops: the map turns and tumbles all the way round.
      cam.yaw = cam.yaw + dx * YAW_PER_CELL
      cam.pitch = cam.pitch + dy * PITCH_PER_CELL
    end
    drag.x, drag.y = fx, fy
    redraw()
    return true
  end
  if event.kind == "up" then
    if not drag.moved and drag.button == "left" then click(fx, fy) end
    -- A right click on a tree place: "I am here".
    if drag.button == "right" and drag.still and tree_on and fx - 1 < map_dx and fy >= 1 then
      tree.right_click(math.floor(fx - 1), math.floor(fy - 1))
    elseif drag.button == "right" and not drag.moved and not drag.still then
      local hit = view.pick(fx - 1 - map_dx, fy - 1)
      if type(hit) == "number" then M.room_details(hit) end
    end
    drag = nil
    redraw()
    return true
  end
  if event.kind == "cancel" then drag = nil end
  return true
end

-- Zoom by wheel lines (negative = in). A pane calls on_wheel, a popup
-- calls scroll.
local function zoom_by(lines)
  cam.zoom = math.max(MIN_ZOOM, math.min(MAX_ZOOM, cam.zoom * (1.15 ^ (-(lines or 0)))))
  redraw()
  return true
end

-- The wheel over the tree or the legend scrolls it; over the map it zooms.
local function wheel(lines, fx, fy)
  if tree_on and fx and fx - 1 < map_dx then
    tree.scroll(lines)
    redraw()
    return true
  end
  if fx and fy and view.over_legend(fx - 1 - map_dx, fy - 1) then
    view.scroll_legend(lines)
    redraw()
    return true
  end
  return zoom_by(lines)
end

function M.on_wheel(event)
  return wheel(event.lines, event.fx or (event.x and event.x + 0.5) or last_fx,
    event.fy or (event.y and event.y + 0.5) or last_fy)
end

function M.scroll(lines)
  return wheel(lines, last_fx, last_fy)
end

-- The tree column beside the map.
function M.tree_open()
  return tree_on
end

function M.toggle_tree()
  tree_on = not tree_on
  redraw()
end

-- Where the [Top] or [3D] button ("top", "3d") starts on the top border.
function M.view_button_x(key)
  return view_x[key]
end

-- Where the [Tree] button starts on the top border, in pane columns.
function M.tree_button_x()
  return button_x
end

-- Print room `id`'s details to your output and make it the room
-- '/atlas roomnote' notes (a right click on the map).
function M.room_details(id)
  local m = mapper()
  local room = m and m.get_room(id)
  if not room then return nil end
  note_room = id
  local cur = m.current_room and m.current_room()
  local out = {}
  for _, l in ipairs(hover.lines(m, id, { now = lera.time(), current = cur and cur.id })) do
    out[#out + 1] = "  " .. l.text
  end
  local text = "[atlas] room " .. id .. ":\n" .. table.concat(out, "\n")
    .. "\n  '/atlas roomnote <text>' notes this room, '/atlas roomnote' clears it."
    .. "\n  Wrong? '/atlas room forget', '/atlas room move <area> [group]',"
    .. " '/atlas room exit <dir> forget'; '/atlas undo' takes a repair back."
  print(text)
  return text
end

-- Show room `id`: its area and submap pinned, the camera on it, its box up.
function M.focus(id)
  local m = mapper()
  local room = m and m.get_room(id)
  if not room then return false end
  local area = room.area or "Ungrouped"
  local l = layout.build(area)
  local r = l and l.rooms[id]
  hold(area, r and r.submap or nil)
  if r then cam.pan_x, cam.pan_y, cam.floor = r.x, r.y, r.z end
  hovered = id
  redraw()
  return true
end

-- Walk the map's route from where you stand to room `room_id`.
function M.walk_to(room_id)
  local m = mapper()
  local cur = m and m.current_room and m.current_room()
  if not cur then
    print("[atlas] where you stand is not on the map yet")
    return false
  end
  return route.walk(cur.id, room_id)
end

-- A click on a room travels there: speedwalk to a near place first when
-- that is quicker, then the map.
M.on_room_click = function(room_id) return tree.travel(room_id) end

-- Keys --------------------------------------------------------------------

local KEYS = {
  ["alt-t"] = function() cam.yaw, cam.pitch = 0, 0 end,
  ["alt-w"] = function() tree_on = not tree_on end,
  ["alt-f"] = function() cam.solo = not cam.solo end,
  ["alt-pageup"] = function() cam.floor = cam.floor + 1 end,
  ["alt-pagedown"] = function() cam.floor = cam.floor - 1 end,
  ["alt-left"] = function() pan_by(-1, 0) end,
  ["alt-right"] = function() pan_by(1, 0) end,
  ["alt-up"] = function() pan_by(0, -1) end,
  ["alt-down"] = function() pan_by(0, 1) end,
}

-- Key bindings come from the host's `bind`, which the plugin sandbox does not
-- provide: rawget keeps this a plain nil there (no pan keys) instead of a
-- global read the sandbox policy test rejects.
local function host_bind() return rawget(_G, "bind") end

local function bind_keys()
  local bind = host_bind()
  if not (bind and bind.add) then return end
  for spec, fn in pairs(KEYS) do
    local id = bind.add(spec, function()
      fn()
      redraw()
    end)
    if id then bind_ids[#bind_ids + 1] = id end
  end
end

-- Public state --------------------------------------------------------------

function M.camera()
  return cam
end

-- The camera the map was last drawn with (it glides towards M.camera()).
function M.shown_camera()
  return seen or cam
end

function M.hovered()
  return hovered
end

-- The area and submap on show.
function M.showing()
  return shown.area, shown.submap
end

-- The areas on the map shown: its own, then every area an exit from it
-- leads into, sorted.
function M.areas_shown()
  if not shown.area then return {} end
  local m = mapper()
  local a = m and m.get_area(shown.area)
  local seen_areas, others = {}, {}
  for id in pairs(a and a.rooms or {}) do
    local room = m.get_room(id)
    for _, dest in pairs(room and room.connections or {}) do
      local d = m.get_room(dest)
      if d and d.area and d.area ~= shown.area and not seen_areas[d.area] then
        seen_areas[d.area] = true
        others[#others + 1] = d.area
      end
    end
  end
  table.sort(others)
  table.insert(others, 1, shown.area)
  return others
end

function M.settings_open()
  return settings_on
end

function M.settings_button_x()
  return settings_x
end

-- Show `area` (and `submap`) and stop following.
function M.pin(area, submap)
  hold(area, submap)
  centre_on(area, submap)
  redraw()
end

-- Follow the room you stand in again.
function M.unpin()
  shown.pinned = false
  shown.last_room = nil
  redraw()
end

function M.is_pinned()
  return shown.pinned
end

-- Popup and command ---------------------------------------------------------

local function open_popup(wm)
  wm.popup.open(M, { title = "Atlas", width = 0.7, height = 0.7,
    on_close = function() popup_open = false end })
  popup_open = true
end

local function toggle_popup()
  local ok, wm = pcall(require, "wm")
  if not ok then return end
  if popup_open and wm.popup.is_open() then
    wm.popup.close()
    popup_open = false
  else
    open_popup(wm)
  end
end

-- Show the map popup (the library uses it after a pick).
function M.open()
  local ok, wm = pcall(require, "wm")
  if ok then open_popup(wm) end
end

-- Whether the map popup is open (the Windows launcher and the map switch
-- ask: the atlas draws in one place at a time).
function M.is_open()
  if not popup_open then return false end
  local ok, wm = pcall(require, "wm")
  return ok and wm.popup.is_open() or false
end

function M.close()
  local ok, wm = pcall(require, "wm")
  if popup_open and ok and wm.popup.is_open() then wm.popup.close() end
  popup_open = false
end

local library_open = false

local function toggle_library(q)
  local ok, wm = pcall(require, "wm")
  library.set_query(q)
  if not ok then return end
  if library_open and wm.popup.is_open() then
    wm.popup.close()
    library_open = false
  end
  wm.popup.open(library, { title = q and ("Atlas library: " .. q) or "Atlas library",
    width = 0.7, height = 0.6,
    on_close = function() library_open = false end })
  library_open = true
end

-- The area list, as the [Areas] button opens it: click an area to show it.
function M.open_library()
  toggle_library(nil)
end

-- Where the [Areas] button starts on the top border, in pane columns.
function M.areas_button_x()
  return areas_x
end

-- /atlas export <area|all>: the map as one line of text, copied to the
-- clipboard (the plugin sandbox has no file access). Paste it to a friend;
-- '/atlas import <text>' reads it back.
local function export_area(area)
  local text = area == "all" and library.export_all() or library.export(area)
  if not text then return "[atlas] no map of " .. area end
  if not (clipboard and clipboard.write) then return "[atlas] no clipboard here" end
  clipboard.write(text)
  return "[atlas] " .. area .. " copied to the clipboard (" .. #text .. " characters); "
    .. "the other player types /atlas import and pastes it after"
end

-- The room a waypoint or ".place" names: mapper's waypoints include pinned
-- places, so one lookup answers both; a bare place name works too.
local function room_named(name)
  local m = mapper()
  for _, wp in ipairs(m and m.list_waypoints and m.list_waypoints() or {}) do
    if wp.name == name or wp.name == "." .. name then return wp.room_id end
  end
  return nil
end

-- /atlas place <name> [waypoint]: make a speedwalk place of a waypoint's
-- room, or of the room you stand in.
local function make_place(name, waypoint)
  local sw = plugin.get("speedwalk")
  if not (sw and sw.pin_place) then return "[atlas] speedwalk is not loaded" end
  local m = mapper()
  local rid
  if waypoint then
    rid = room_named(waypoint)
    if not rid then return "[atlas] no waypoint " .. waypoint end
  else
    local cur = m and m.current_room and m.current_room()
    rid = cur and cur.id
    if not rid then return "[atlas] where you stand is not on the map yet" end
  end
  sw.pin_place(name, rid)
  redraw()
  return "[atlas] place ." .. name .. " is room " .. rid
end

-- /atlas import <text>: a map pasted from someone's /atlas export.
local function import_text(text)
  local name, added, merged = library.import(text)
  if not name then return "[atlas] import failed: " .. tostring(added) end
  redraw()
  return "[atlas] imported " .. name .. ": " .. (added or 0) .. " new rooms, "
    .. (merged or 0) .. " you already had (kept yours, missing exits added); "
    .. "/atlas undo takes it back"
end

-- The room you stand in and its area, or nil and why not.
local function here()
  local m = mapper()
  local cur = m and m.current_room and m.current_room()
  if not cur then return nil, nil, "[atlas] where you stand is not on the map yet" end
  return cur, cur.area or "Ungrouped"
end

local MODE_NAMES = "fixed, grid, per_boot, dont_map"

-- /atlas mode [mode]: show or set the map mode of the area you are in.
local function mode_command(arg)
  local cur, area, why = here()
  if not cur then return why end
  local m = mapper()
  if arg and m.set_mode(area, arg) then
    redraw()
    return "[atlas] " .. area .. " is now mapped " .. arg
  end
  local guess, reason = m.suggest_mode(area)
  local a = m.get_area(area)
  local text = "[atlas] " .. area .. ": mode " .. (a and a.mode or "fixed")
    .. " (looks like " .. guess .. ": " .. reason .. "). Modes: " .. MODE_NAMES
  if arg then text = "[atlas] no mode '" .. arg .. "'. " .. text end
  return text
end

-- /atlas links: the learned links out of the room you stand in.
local function links_command()
  local cur, _, why = here()
  if not cur then return why end
  local m = mapper()
  local lines = {}
  for _, link in ipairs(m.links(cur.id)) do
    local to = m.get_room(link.to)
    lines[#lines + 1] = string.format("  %d %s: %s (%s%s)", link.to,
      to and to.name or "?", link.command, link.kind, link.usable and "" or ", not used")
  end
  if #lines == 0 then return "[atlas] no learned links from " .. cur.name end
  return "[atlas] learned links from " .. cur.name .. ":\n" .. table.concat(lines, "\n")
end

-- The room a repair works on: the one you right-clicked last, else the
-- one you stand in. Returns the room, or nil and why.
local function repair_target()
  local m = mapper()
  local id = note_room
  if not (id and m.get_room(id)) then
    local cur = m and m.current_room and m.current_room()
    id = cur and cur.id
  end
  local room = id and m.get_room(id)
  if not room then return nil, "[atlas] right-click a room on the map, or stand in one" end
  return room
end

-- /atlas room forget | room move <area> [group] | room exit <dir> forget
local function room_command(words)
  local m = mapper()
  local room, why = repair_target()
  if not room then return why end
  local sub = words[2]
  if sub == "forget" then
    m.forget_room(room.id)
    if note_room == room.id then note_room = nil end
    return "[atlas] forgot " .. room.name .. " (" .. room.id .. "); walk in to map it again"
  elseif sub == "move" and words[3] then
    local group = words[#words] == "group"
    local area = table.concat(words, " ", 3, group and #words - 1 or #words)
    local ids = group and m.room_group(room.id) or { room.id }
    local n = m.move_rooms(ids, area)
    return "[atlas] moved " .. n .. " room(s) to " .. area
  elseif sub == "exit" and words[3] and words[4] == "forget" then
    if m.forget_exit(room.id, words[3]) then
      return "[atlas] " .. room.name .. ": where " .. words[3] .. " leads is forgotten"
    end
    return "[atlas] " .. room.name .. " has no recorded exit " .. words[3]
  end
  return "[atlas] /atlas room forget | room move <area> [group] | room exit <dir> forget"
end

-- /atlas check [fix]: the area on show (or you stand in).
local function check_command(fix)
  local area = shown.area
  if not area then
    local cur = mapper() and mapper().current_room()
    area = cur and (cur.area or "Ungrouped")
  end
  if not area then return "[atlas] no area on show" end
  local problems = repair.check(area)
  if #problems == 0 then return "[atlas] " .. area .. ": no problems found" end
  if fix then
    mapper().checkpoint("check fix " .. area)
    local n = repair.fix(problems)
    redraw()
    return "[atlas] " .. area .. ": fixed " .. n .. " of " .. #problems
      .. " (the rest need you: /atlas check lists them; /atlas undo takes the fixes back)"
  end
  local lines, safe = {}, 0
  for _, p in ipairs(problems) do
    lines[#lines + 1] = "  " .. (p.fix and "[fix] " or "") .. p.text
    if p.fix then safe = safe + 1 end
  end
  return "[atlas] " .. area .. ": " .. #problems .. " problem(s)"
    .. (safe > 0 and (", " .. safe .. " fixed by '/atlas check fix'") or "") .. ":\n"
    .. table.concat(lines, "\n")
end

-- /atlas [library [search]|pin <area>|follow|top|forget <area>|export <area>|
-- import <file>|mode|note|name|submap|merge|links|relink|unlink]; returns
-- what it reports.
-- '/atlas mudmap check': differences between the shipped map and what the
-- game reports, newest first.
local mudmap_check = nil

-- Compare the room you just entered with the shipped map; note what differs.
local function check_room()
  if not (mudmap_check and mudmap) then return end
  local ri = plugin.get("roominfo")
  local rid = ri and ri.room_id and ri.room_id()
  if not rid or rid <= 0 then return end
  local r = mudmap.room(rid)
  local name = ri.room and ri.room() or "?"
  local diffs = {}
  if not r then
    diffs[1] = "not in the map data"
  else
    if r.name ~= name then diffs[#diffs + 1] = "named \"" .. tostring(r.name) .. "\" in the data" end
    local game, data = {}, {}
    for _, e in ipairs(ri.exits and ri.exits() or {}) do game[e] = true end
    for _, e in ipairs(r.exits or {}) do data[e] = true end
    local missing, extra = {}, {}
    for e in pairs(game) do if not data[e] then missing[#missing + 1] = e end end
    for e in pairs(data) do if not game[e] then extra[#extra + 1] = e end end
    table.sort(missing)
    table.sort(extra)
    if #missing > 0 then diffs[#diffs + 1] = "exits not in the data: " .. table.concat(missing, ", ") end
    if #extra > 0 then diffs[#diffs + 1] = "exits the game lacks: " .. table.concat(extra, ", ") end
    for dir, dest in pairs(ri.exit_destinations and ri.exit_destinations() or {}) do
      local want = r.connections and r.connections[dir]
      if dest and dest > 0 and want and want ~= dest then
        diffs[#diffs + 1] = dir .. " leads to " .. dest .. ", the data says " .. want
      end
    end
  end
  if #diffs > 0 then
    table.insert(mudmap_check, 1, name .. " [" .. rid .. "]: " .. table.concat(diffs, "; "))
  end
end

-- '/atlas mudmap [import <area>|all | check]'.
local function mudmap_command(words)
  local sub = words[2]
  if not (mudmap and mudmap.available()) then
    return "[atlas] there is no map data in this atlas"
  end
  if not sub then
    local areas, rooms = mudmap.summary()
    return "[atlas] map data from the mudlib: " .. areas .. " areas, " .. rooms .. " rooms; "
      .. "'/atlas mudmap import <area>|all' copies areas into your map, '/atlas mudmap check' "
      .. "compares it with the game as you walk"
  end
  if sub == "import" and words[3] then
    local m = mapper()
    local which = table.concat(words, " ", 3)
    local names = { which }
    if which == "all" then
      -- Every area but the shipped "Unknown" heap (rooms with no area name,
      -- unrelated to each other): its walking groups come in on their own.
      names = {}
      for _, name in ipairs(mudmap.area_names()) do
        if name ~= "Unknown" then names[#names + 1] = name end
      end
    end
    local n, added, merged = 0, 0, 0
    for _, name in ipairs(names) do
      local data = mudmap.export(name)
      local ok, a, mg = false, 0, 0
      if data and m and m.import_area then ok, a, mg = m.import_area(data) end
      if ok then n, added, merged = n + 1, added + (a or 0), merged + (mg or 0) end
    end
    if n == 0 then return "[atlas] no such area in the map data: " .. which end
    redraw()
    return "[atlas] " .. n .. (n == 1 and " area" or " areas") .. " imported: " .. added
      .. " new rooms, " .. merged .. " joined yours"
  end
  if sub == "check" then
    if not mudmap_check then
      mudmap_check = {}
      return "[atlas] checking the map data against the game as you walk; "
        .. "'/atlas mudmap check' again lists what differs"
    end
    local list = mudmap_check
    mudmap_check = nil
    if #list == 0 then return "[atlas] the map data matched every room you walked" end
    local out = { "[atlas] " .. #list .. " rooms differ from the map data (newest first):" }
    for i = 1, math.min(20, #list) do out[#out + 1] = "  " .. list[i] end
    if #list > 20 then out[#out + 1] = "  ... and " .. (#list - 20) .. " more" end
    return table.concat(out, "\n")
  end
  return "[atlas] /atlas mudmap [import <area>|all | check]"
end

local function handle_command(args)
  local words = {}
  for word in tostring(args or ""):gmatch("%S+") do words[#words + 1] = word end
  local cmd = words[1]
  local rest = #words > 1 and table.concat(words, " ", 2) or nil
  local said = nil
  if cmd == "mudmap" then
    said = mudmap_command(words)
  elseif cmd == "reset" then
    said = M.reset(words[2] or "")
  elseif cmd == "perf" then
    if perf.running() then
      said = table.concat(perf.stop(), "\n")
    else
      local m = mapper()
      perf.start({
        { M, "render", "panel draw" }, { view, "draw", "  map" },
        { M, "draw_strip", "  details strip" }, { tree, "render", "  tree column" },
        { tree, "maybe_tie", "  place check" }, { tree, "tie_places", "  place tying" },
        { library, "summary", "  title summary" }, { M, "on_line", "line hook (atlas)" },
        { m or {}, "on_line", "line hook (mapper)" }, { route, "find", "route finding" },
        { layout, "compute", "layout rebuild" },
      })
      said = "[atlas] timing; play a while (walk, open the map, explore), then '/atlas perf' "
        .. "again for the report"
    end
  elseif cmd == "hell" then
    said = M.hell_press()
  elseif cmd == "follow" or cmd == "unpin" then
    M.unpin()
  elseif cmd == "top" then
    KEYS["alt-t"]()
    redraw()
  elseif cmd == "pin" and rest then
    M.pin(rest, nil)
  elseif cmd == "library" or cmd == "find" then
    toggle_library(rest)
  elseif cmd == "sort" then
    said = library.set_sort(words[2] or "") and ("[atlas] library sorted by " .. words[2])
      or "[atlas] sort by visit or name (a wizard also by level)"
    redraw()
  elseif cmd == "forget" and rest then
    said = library.forget(rest) and ("[atlas] forgot " .. rest) or ("[atlas] no map of " .. rest)
    redraw()
  elseif cmd == "export" and rest then
    said = export_area(rest)
  elseif cmd == "import" and rest then
    -- The pasted text, untouched by the word split.
    said = import_text((tostring(args):gsub("^%s*import%s+", "")))
  elseif cmd == "place" and words[2] then
    said = make_place(words[2], words[3])
  elseif cmd == "mode" then
    said = mode_command(words[2])
  elseif (cmd == "note" or cmd == "name") then
    local cur, area, why = here()
    if not cur then said = why else
      mapper().set_area_info(area, cmd == "note" and "notes" or "display", rest)
      said = "[atlas] " .. area .. " " .. cmd .. (rest and (": " .. rest) or " cleared")
      redraw()
    end
  elseif cmd == "submap" and rest then
    -- Put the room you stand in into a submap by hand ("main": back out).
    local cur, area, why = here()
    if not cur then said = why else
      local m = mapper()
      local a = m.get_area(area)
      if rest == "main" then
        layout.move_rooms(area, { cur.id }, nil)
      elseif a and a.submaps and a.submaps[rest] then
        layout.move_rooms(area, { cur.id }, rest)
      else
        layout.make_submap(area, { cur.id }, rest)
      end
      m.save()
      said = "[atlas] " .. cur.name .. " is in " .. (rest == "main" and "the main map" or rest)
      redraw()
    end
  elseif cmd == "merge" and words[3] then
    local cur, area, why = here()
    if not cur then said = why else
      layout.merge(area, words[2], words[3])
      mapper().save()
      said = "[atlas] " .. words[3] .. " merged into " .. words[2]
      redraw()
    end
  elseif cmd == "links" then
    said = links_command()
  elseif (cmd == "relink" and words[3]) or (cmd == "unlink" and words[2]) then
    local cur, _, why = here()
    local to = tonumber(words[2])
    if not cur then said = why
    elseif not to then said = "[atlas] give the room number from /atlas links"
    elseif cmd == "relink" then
      local command = table.concat(words, " ", 3)
      said = mapper().edit_link(cur.id, to, command) and ("[atlas] link now: " .. command)
        or "[atlas] no learned link to " .. to
    else
      said = mapper().delete_link(cur.id, to) and "[atlas] link dropped"
        or "[atlas] no learned link to " .. to
    end
    redraw()
  elseif (cmd == "colour" or cmd == "color") and words[3] then
    -- /atlas colour <area> <colour|#rrggbb|clear>: the last word is the colour.
    local spec = words[#words]
    local area = table.concat(words, " ", 2, #words - 1)
    if spec == "clear" then spec = nil end
    if settings.set_colour(area, spec) then
      said = "[atlas] " .. area .. (spec and (" is now " .. spec) or " has its own colour again")
    else
      said = "[atlas] colours: " .. table.concat(settings.colour_names(), ", ")
        .. ", or #rrggbb"
    end
    redraw()
  elseif cmd == "roomnote" then
    -- The room a right click picked, else the one you stand in.
    local m = mapper()
    local cur = m and m.current_room and m.current_room()
    local id = note_room or (cur and cur.id)
    local room = id and m.get_room(id)
    if not room then said = "[atlas] right-click a room on the map, or stand in one"
    else
      m.set_room_note(id, rest)
      said = "[atlas] " .. room.name .. (rest and (": " .. rest) or ": note cleared")
      redraw()
    end
  elseif cmd == "routes" then
    -- A speedwalk place for each listed area with none: in from the closest
    -- place, back to the place nearest from there.
    local plans = autoroutes.plan()
    if words[2] == "make" then
      local n = autoroutes.make(plans)
      settings.set_autoroutes(autoroutes.saved())
      said = "[atlas] made " .. n .. " route" .. (n == 1 and "" or "s") .. " from the closest places"
    else
      local names = {}
      for i = 1, math.min(8, #plans) do names[#names + 1] = plans[i].hub .. " -> " .. plans[i].name end
      said = "[atlas] " .. #plans .. " area route" .. (#plans == 1 and "" or "s")
        .. " can be made" .. (#names > 0 and (": " .. table.concat(names, ", ")
        .. (#plans > #names and ", ..." or "")) or "") .. "; '/atlas routes make' makes them"
    end
  elseif cmd == "rating" then
    -- Ask the game again for the area you stand in.
    local cur, area, why = here()
    if not cur then said = why else
      rating.reset()
      rating.ask(area, lera.time())
      said = "[atlas] asking the game about " .. area
    end
  elseif cmd == "room" then
    said = room_command(words)
    redraw()
  elseif cmd == "relayout" then
    local area = shown.area
    if not area then said = "[atlas] no area on show" else
      if words[2] == "hand" then mapper().clear_hand(area) end
      layout.forget(area)
      said = "[atlas] " .. area .. " laid out afresh" .. (words[2] == "hand"
        and ", hand-made submaps cleared (/atlas undo brings them back)" or "")
      redraw()
    end
  elseif cmd == "check" then
    said = check_command(words[2] == "fix")
  elseif cmd == "undo" then
    local what = mapper().undo()
    said = what and ("[atlas] undid: " .. what) or "[atlas] nothing to undo"
    redraw()
  elseif cmd == "backups" then
    local list = settings.backups()
    if #list == 0 then said = "[atlas] no backups yet (one is made each day you play)" else
      local lines = {}
      for _, bk in ipairs(list) do lines[#lines + 1] = "  " .. bk.day end
      said = "[atlas] backups (/atlas restore <day>):\n" .. table.concat(lines, "\n")
    end
  elseif cmd == "restore" and words[2] then
    local found
    for _, bk in ipairs(settings.backups()) do
      if bk.day == words[2] then found = bk end
    end
    if not found then said = "[atlas] no backup from " .. words[2] .. " (/atlas backups lists them)"
    else
      local ok, why = mapper().restore_data(found.data, "restore " .. words[2])
      said = ok and ("[atlas] map restored from " .. words[2] .. "; /atlas undo goes back")
        or ("[atlas] " .. tostring(why))
    end
    redraw()
  elseif cmd == "go" and rest then
    local rid = room_named(rest)
    if rid then tree.travel(rid) else said = "[atlas] no waypoint or place " .. rest end
  else
    toggle_popup()
  end
  if said then print(said) end
  return said
end

M.command = handle_command

local function register_command()
  if not command then return end
  local id = command.register({
    name = "/atlas",
    usage = "/atlas [library [search]|go <waypoint|.place>|place <name> [waypoint]|pin <area>|"
      .. "follow|top|perf|mudmap|hell|reset room|area|changing|mode [mode]|note <text>|name <text>|roomnote [text]|rating|"
      .. "sort <visit|name|level>|routes [make]|room forget|room move <area> [group]|"
      .. "room exit <dir> forget|relayout [hand]|check [fix]|undo|backups|restore <day>|"
      .. "submap <name|main>|merge <a> <b>|"
      .. "links|relink <room> <command>|unlink <room>|forget <area>|export <area|all>|"
      .. "import <pasted text>]",
    summary = "Area maps in 3D",
    description = "Opens the area map. 'library' lists every mapped area, 'pin' keeps one "
      .. "area on show, 'follow' goes back to the area you stand in, 'top' gives the flat "
      .. "top view. 'hell' (or the [Hell] button in the Hell cube) learns this week's "
      .. "words for the cube's exits, walking the unknown ones and back; n/s/e/w/u/d and "
      .. "map walks then use them in the cube. "
      .. "'go' walks by map to a waypoint or place; 'place' makes the room you "
      .. "stand in (or a waypoint's) a speedwalk place. 'forget' drops an area's map; "
      .. "'export' and 'import' share one as a file. 'mode' shows or sets how the area you "
      .. "are in is mapped; 'note' and 'name' label it (rooms the game files under "
      .. "'Unknown' are split into one area per connected group: 'name' gives one a name "
      .. "of your own); 'roomnote' notes the room you last "
      .. "right-clicked (or stand in); 'rating' asks the game the area's name again; "
      .. "'sort' orders the library by last visit or name (a wizard also by level); "
      .. "'routes' lists the speedwalk routes it can make to areas with no place yet, in from "
      .. "the closest place and back to the nearest one; 'routes make' makes them; "
      .. "'room' mends the room you right-clicked (or stand in): forget it, move it (or its "
      .. "group) to another area, or forget where one exit leads; 'relayout' lays the area "
      .. "out afresh ('hand' also clears hand-made submaps); 'check' lists what looks wrong "
      .. "and 'check fix' mends the safe things; 'undo' takes back the last repair; "
      .. "'backups' and 'restore' bring back a day's map; 'export <area|all>' copies a map "
      .. "to the clipboard to share (without your notes) and 'import <pasted text>' "
      .. "merges a shared one into yours; "
      .. "'submap' puts the room you stand in "
      .. "into a named submap ('main' takes it out) and 'merge' joins two; 'links' lists "
      .. "the room's learned links, 'relink' and 'unlink' fix or drop one.",
    accepts_args = true,
    handler = handle_command,
  })
  command_id = id
end

local roominfo_cb = nil
local combat_handler = nil

-- A fight stops a map walk (Char.Combat names who you fight).
local function watch_combat()
  if combat_handler or not (gmcp and gmcp.on) then return end
  combat_handler = gmcp.on("Char.Combat", function(_, data) route.on_combat(data) end)
end

-- A new area with no rating: ask the game, once you have stood in it a
-- moment and are neither walking a route nor fighting.
local RATING_DELAY_MS = 2000
local rating_timer = nil
local autoroutes_restored = false
local repinned = false
function M.maybe_ask_rating()
  local m = mapper()
  local cur = m and m.current_room and m.current_room()
  rating.tick(lera.time())
  if not cur or not cur.area or rating_timer then return end
  if not rating.wants(cur.area, lera.time()) then return end
  local area = cur.area
  local function try()
    rating_timer = nil
    local now_room = m.current_room and m.current_room()
    if not now_room or now_room.area ~= area then return end
    if route.is_walking() or route.fighting() then return end
    local sw = plugin.get("speedwalk")
    if sw and sw.is_walking and sw.is_walking() then return end
    if rating.wants(area, lera.time()) then rating.ask(area, lera.time()) end
  end
  if timer and timer.after then rating_timer = timer.after(RATING_DELAY_MS, try) else try() end
end

-- Lines from the MUD: the answer to a 'rating' the atlas sent is read and
-- kept out of your output; every other line goes through unchanged.
function M.on_line(line)
  if type(line) ~= "string" or not rating.is_asking() then return line end
  local p = line:gsub("\27%[[0-9;?]*[ -/]*[@-~]", ""):gsub("\r", "")
  -- Whatever goes wrong reading it, the line itself always goes through.
  local ok, answer = pcall(rating.on_line, p, lera.time())
  if not ok then
    print("[atlas] rating: " .. tostring(answer))
    return line
  end
  if answer then return nil end
  return line
end

-- Once a day, on the first move, the map as it stands is kept in the
-- atlas's store (the last BACKUPS_KEPT days).
function M.maybe_backup()
  local m = mapper()
  if not (m and m.save_data and os and os.date) then return end
  local day = os.date("%Y-%m-%d", lera.time())
  local have = settings.backups()[1]
  if have and have.day == day then return end
  settings.add_backup(day, lera.time(), m.save_data())
end

-- Room changes drive a walk in progress.
local function watch_rooms()
  if roominfo_cb then return end
  local roominfo = plugin.get("roominfo")
  if roominfo and roominfo.on_room_change then
    roominfo_cb = roominfo.on_room_change(function()
      local rid = roominfo.room_id and roominfo.room_id()
      if rid and rid > 0 then
        check_room()
        if not autoroutes_restored then
          -- Register the routes kept, once speedwalk is loaded (tried again
          -- on each room until it is).
          autoroutes_restored = autoroutes.restore(settings.autoroutes())
        end
        if not repinned then
          -- Pin each speedwalk place where its walk from home really ends,
          -- once speedwalk has its routes (tried again on each room).
          local sw = plugin.get("speedwalk")
          local flatten = speedwalk_flatten()
          -- 'guild' lands in the hall of the character's guild.
          give_mudmap()
          local halls = mudmap and mudmap.guild_halls and mudmap.guild_halls() or {}
          local stats = plugin.get("player_stats")
          local guild = stats and stats.guild and stats.guild()
          local n = flatten and repin.run(mapper(), sw, flatten, halls, guild)
          if n then
            repinned = true
            if n > 0 then print("[atlas] " .. n .. " speedwalk places pinned where their walks end") end
          end
        end
        set_away()
        hell_on_room(rid)
        route.on_room(rid)
        tree.on_room(rid)
        tree.maybe_tie()
        M.maybe_ask_rating()
        M.maybe_backup()
      end
      redraw()
    end)
  end
end

function M.on_setup()
  watch_rooms()
end

function M.on_load()
  give_mudmap()
  settings.load()
  view.set_settings(settings)
  layout.set_inline(function() return settings.get("interiors") == true end)
  local function hm() return settings.get("high_mortal") == true end
  route.set_high_mortal(hm)
  autoroutes.set_high_mortal(hm)
  bind_keys()
  register_command()
  watch_rooms()
  watch_combat()
  hell.import(settings.hell(), os.time())
  hell.on_change(function() settings.set_hell(hell.export()) end)
  route.set_step_filter(function(step, to)
    local path = current_path()
    if not (path and hell.in_cube(path)) then return step end
    hell.tick(os.time())
    -- By where the step goes: the map holds the room files' words for the
    -- shipped rooms and the week's words for rooms you walked.
    local real = hell.route_step(step, path, to and path_of(to))
    if real then return real end
    return nil, "this week's Hell word is not known yet; press [Hell] on the map"
  end)
  hell_alias_add()
  -- .hell6 has no pin (its walk from .hell is empty): the map finds it.
  tree.set_place_room_hook(function(name)
    local want = hell.place_path(name)
    local m = mapper()
    local area = want and m and m.get_area and m.get_area("Hell")
    for id in pairs(area and area.rooms or {}) do
      if path_of(id) == want then return id end
    end
    return nil
  end)
  -- The cube placed by where its exits go, and named by this week's words.
  layout.set_dir_hook(function(id, dir, dest)
    return hell.map_dir(path_of(id), path_of(dest))
  end)
  -- Each cube drawn whole from its room numbers, on a map of its own; a
  -- room the shipped map gives a place (a shifting maze, Kyoto) goes
  -- there (false: the main map).
  layout.set_fixed_hook(function(id)
    local m = mapper()
    local r = m and m.shipped_room and m.shipped_room(id)
    if r and r.place then return r.place.map or false, r.place.x, r.place.y, 0 end
    return hell.place(r and r.path)
  end)
  hover.set_exit_label(function(id, dir, dest)
    local from = path_of(id)
    if not (from and hell.in_cube(from)) then return nil end
    hell.tick(os.time())
    return hell.exit_label(from, path_of(dest))
  end)
end

function M.on_unload()
  route.stop()
  hell.stop_probe()
  route.set_step_filter(nil)
  tree.set_place_room_hook(nil)
  local sw = plugin.get("speedwalk")
  if away_set and sw and sw.set_away_handler then sw.set_away_handler(nil) end
  away_set = false
  layout.set_dir_hook(nil)
  layout.set_fixed_hook(nil)
  hover.set_exit_label(nil)
  if hell_alias and alias and alias.remove then pcall(alias.remove, hell_alias) end
  hell_alias = nil
  if combat_handler and gmcp and gmcp.remove then gmcp.remove(combat_handler) end
  combat_handler = nil
  local roominfo = plugin.get("roominfo")
  if roominfo_cb and roominfo and roominfo.off_room_change then
    roominfo.off_room_change(roominfo_cb)
  end
  roominfo_cb = nil
  local bind = host_bind()
  if bind and bind.remove then
    for _, id in ipairs(bind_ids) do pcall(bind.remove, id) end
  end
  bind_ids = {}
  if command and command_id then
    pcall(command.unregister, command_id)
    command_id = nil
  end
end

return M
