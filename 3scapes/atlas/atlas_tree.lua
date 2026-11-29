-- atlas_tree: a column beside the map listing, per area and submap, the
-- mapper waypoints (*name) and speedwalk places (.name) you can go to.
--
-- Clicking an entry goes there: from a speedwalk place with a route to the
-- target, speedwalk walks it; otherwise atlas walks along the map. Places
-- never walked with the map running have no room yet and are listed apart.
-- Each area row has an [i] button that swaps the tree for the area's info:
-- rooms, explored share, mode, notes, and each place's stepper route and
-- targets.
local layout = require("atlas_layout")

local M = {}

-- The column's width in cells, separator included.
M.WIDTH = 30

local expanded = {}     -- area name -> true/false once toggled
local info_area = nil   -- the area whose info shows instead of the tree
local offset = 0        -- rows scrolled off the top
local shown = {}        -- the rows on screen, by row number
local visible = 1

local UNPLACED = "Not on the map yet"
-- A speedwalk leg is taken when it saves more than this many map steps.
local SPEEDWALK_GAIN = 3
-- How long a speedwalk leg may take before its map leg is dropped, seconds.
local LEG_TIMEOUT = 300
-- How often to look whether the speedwalk leg has finished, ms.
local LEG_POLL_MS = 400

-- After a speedwalk leg: {room = where it ends, target = room, until}.
local leg = nil

local function mapper()
  return plugin.get("mapper")
end

local function speedwalk()
  return plugin.get("speedwalk")
end

local function atlas()
  return plugin.get("atlas") or package.loaded["init"]
end

local function area_of(m, id)
  local room = m.get_room(id)
  return room and (room.area or "Ungrouped") or nil
end

-- The label of the submap room `id` is drawn in ("Inn > Cellar"), or nil
-- on the area's main map.
local function submap_label(l, id)
  local r = l and l.rooms[id]
  local sub = r and r.submap
  local parts = {}
  while sub and l.submaps[sub] do
    table.insert(parts, 1, l.submaps[sub].label)
    sub = l.submaps[sub].parent
  end
  return #parts > 0 and table.concat(parts, " > ") or nil
end

-- Every waypoint and pinned place, by area: {area = {{kind, name, room}}},
-- and the places with no room yet.
local function collect()
  local m = mapper()
  local by_area, unplaced = {}, {}
  if not m then return by_area, unplaced end
  local function add(entry)
    local name = area_of(m, entry.room)
    if not name then return end
    by_area[name] = by_area[name] or {}
    table.insert(by_area[name], entry)
  end
  for _, wp in ipairs(m.list_waypoints and m.list_waypoints() or {}) do
    if not wp.place and wp.room_id then
      add({ kind = "waypoint", name = wp.name, room = wp.room_id })
    end
  end
  local sw = speedwalk()
  local pinned = sw and sw.place_rooms and sw.place_rooms() or {}
  for name, id in pairs(pinned) do add({ kind = "place", name = name, room = id }) end
  local graph = sw and sw.get_graph and sw.get_graph()
  if graph and graph.places then
    for _, p in ipairs(graph:places() or {}) do
      if p.name and not pinned[p.name] then
        unplaced[#unplaced + 1] = { kind = "place", name = p.name }
      end
    end
  end
  local function by_name(a, b)
    if a.kind ~= b.kind then return a.kind == "waypoint" end
    return a.name < b.name
  end
  for _, list in pairs(by_area) do table.sort(list, by_name) end
  table.sort(unplaced, by_name)
  return by_area, unplaced
end

local function is_open(area)
  if expanded[area] ~= nil then return expanded[area] end
  local m = mapper()
  local cur = m and m.current_room and m.current_room()
  return cur ~= nil and (cur.area or "Ungrouped") == area
end

-- The tree as rows: {kind = "area"|"submap"|"waypoint"|"place"|"group",
-- depth, text, area, name, room, open}.
function M.rows()
  local by_area, unplaced = collect()
  local names = {}
  for name in pairs(by_area) do names[#names + 1] = name end
  table.sort(names)
  local rows = {}
  for _, name in ipairs(names) do
    local list = by_area[name]
    local open = is_open(name)
    rows[#rows + 1] = { kind = "area", depth = 0, area = name, open = open,
      text = (open and "v " or "> ") .. name .. " (" .. #list .. ")" }
    if open then
      local l = layout.build(name)
      local main, subs, sub_names = {}, {}, {}
      for _, e in ipairs(list) do
        local label = submap_label(l, e.room)
        if label then
          if not subs[label] then
            subs[label] = {}
            sub_names[#sub_names + 1] = label
          end
          table.insert(subs[label], e)
        else
          main[#main + 1] = e
        end
      end
      local function leaf(e, depth)
        rows[#rows + 1] = { kind = e.kind, depth = depth, area = name, name = e.name,
          room = e.room, text = (e.kind == "place" and "." or "*") .. e.name }
      end
      for _, e in ipairs(main) do leaf(e, 1) end
      table.sort(sub_names)
      for _, label in ipairs(sub_names) do
        rows[#rows + 1] = { kind = "submap", depth = 1, area = name, name = label,
          text = "[" .. label .. "]" }
        for _, e in ipairs(subs[label]) do leaf(e, 2) end
      end
    end
  end
  if #unplaced > 0 then
    local open = expanded[UNPLACED] == true
    rows[#rows + 1] = { kind = "group", depth = 0, area = UNPLACED, open = open,
      text = (open and "v " or "> ") .. UNPLACED .. " (" .. #unplaced .. ")" }
    if open then
      for _, e in ipairs(unplaced) do
        rows[#rows + 1] = { kind = "place", depth = 1, name = e.name, text = "." .. e.name }
      end
    end
  end
  return rows
end

function M.toggle(area)
  expanded[area] = not is_open(area)
end

-- The speedwalk place you stand at: the one pinned to this room, else
-- speedwalk's own current place when that one has no room to disagree.
local function place_here(sw, cur)
  local pinned = sw.place_rooms and sw.place_rooms() or {}
  for name, id in pairs(pinned) do
    if cur and id == cur.id then return name end
  end
  local here = sw.get_current_place and sw.get_current_place()
  if here and not pinned[here] then return here end
  return nil
end

-- Go to `entry` (a tree row). Returns how: "speedwalk", "map", "here", or
-- nil when there is no known way.
function M.go(entry)
  local m = mapper()
  local cur = m and m.current_room and m.current_room()
  local sw = speedwalk()
  if entry.kind == "place" and sw then
    entry.room = entry.room or (sw.place_rooms and sw.place_rooms()[entry.name])
    local here = place_here(sw, cur)
    if here == entry.name then
      print("[atlas] you are at ." .. entry.name)
      return "here"
    end
    local graph = sw.get_graph and sw.get_graph()
    if here and graph and graph:find_path(here, entry.name) then
      if sw.get_current_place and sw.get_current_place() ~= here then sw.set_current_place(here) end
      sw.walk_between(here, entry.name)
      return "speedwalk"
    end
  end
  if entry.room then
    if cur and cur.id == entry.room then
      print("[atlas] you are there")
      return "here"
    end
    return M.travel(entry.room)
  end
  print("[atlas] no known way to ." .. tostring(entry.name)
    .. ": walk there once, or set your speedwalk place")
  return nil
end

-- Go to room `target` the quick way: from a speedwalk place, speedwalk to
-- the place nearest the target (by map steps) when that saves more than a
-- few steps, then walk the map the rest; otherwise walk the map. Returns
-- "speedwalk", "map", "here" or nil.
function M.travel(target)
  local m = mapper()
  local cur = m and m.current_room and m.current_room()
  if not cur then
    print("[atlas] where you stand is not on the map yet")
    return nil
  end
  if cur.id == target then return "here" end
  local route = require("atlas_route")
  leg = nil
  local direct = route.find(cur.id, target)
  local direct_len = direct and #direct.steps or math.huge
  local sw = speedwalk()
  local graph = sw and sw.get_graph and sw.get_graph()
  local here = sw and graph and place_here(sw, cur)
  if here then
    local best, best_d, best_room = nil, math.huge, nil
    for name, rid in pairs(sw.place_rooms and sw.place_rooms() or {}) do
      if name ~= here and graph:find_path(here, name) then
        local r = rid == target and { steps = {} } or route.find(rid, target)
        if r and (#r.steps < best_d or (#r.steps == best_d and name < best)) then
          best, best_d, best_room = name, #r.steps, rid
        end
      end
    end
    if best and best_d + SPEEDWALK_GAIN < direct_len then
      if sw.get_current_place and sw.get_current_place() ~= here then sw.set_current_place(here) end
      sw.walk_between(here, best)
      if best_room ~= target then
        leg = { room = best_room, target = target, ["until"] = lera.time() + LEG_TIMEOUT }
      end
      return "speedwalk"
    end
  end
  if direct then
    route.walk(cur.id, target)
    return "map"
  end
  local _, why = route.find(cur.id, target)
  print("[atlas] " .. tostring(why or "no known way there"))
  return nil
end

-- Once the speedwalk leg is over at its place, walk the map to the target.
local function finish_leg()
  if not leg then return end
  if lera.time() > leg["until"] then
    leg = nil
    return
  end
  local sw = speedwalk()
  local m = mapper()
  local cur = m and m.current_room and m.current_room()
  if sw and sw.is_walking and sw.is_walking() then
    if timer and timer.after then timer.after(LEG_POLL_MS, finish_leg) end
    return
  end
  if cur and cur.id == leg.room then
    local l = leg
    leg = nil
    require("atlas_route").walk(l.room, l.target)
  end
end

-- You arrived in room `rid`: at the speedwalk leg's end, go on by map.
function M.on_room(rid)
  if leg and rid == leg.room and timer and timer.after then
    timer.after(LEG_POLL_MS, finish_leg)
  end
end

-- Info ----------------------------------------------------------------------

local function count_steps(steps)
  local n = 0
  for seg in tostring(steps or ""):gmatch("[^|]+") do
    if seg:find("%S") then n = n + 1 end
  end
  return n
end

-- Lines describing area `name`.
function M.info_lines(name)
  local m = mapper()
  local a = m and m.get_area(name)
  if not a then return { name, "not mapped" } end
  local lines = { a.display or name }
  local rooms = 0
  for _ in pairs(a.rooms) do rooms = rooms + 1 end
  local lib = package.loaded["atlas_library"]
  local explored = nil
  for _, e in ipairs(lib and lib.entries and lib.entries(name) or {}) do
    if e.name == name then explored = e.explored end
  end
  lines[#lines + 1] = rooms .. " rooms" .. (explored and string.format(", %d%% explored",
    math.floor(explored * 100 + 0.5)) or "")
  lines[#lines + 1] = "mode " .. tostring(a.mode)
  if a.notes then lines[#lines + 1] = "note: " .. a.notes end
  local by_area = collect()
  local list = by_area[name] or {}
  local sw = speedwalk()
  lines[#lines + 1] = ""
  if #list == 0 then lines[#lines + 1] = "no waypoints or places" end
  for _, e in ipairs(list) do
    if e.kind == "waypoint" then
      lines[#lines + 1] = "*" .. e.name
    else
      local cfg = sw and sw.get_place_config and sw.get_place_config(e.name)
      local n = cfg and count_steps(cfg.steps) or 0
      lines[#lines + 1] = "." .. e.name .. (n > 0 and (": stepper, " .. n .. " steps") or ": no stepper")
      if cfg and cfg.targets and cfg.targets ~= "" then
        lines[#lines + 1] = "  targets: " .. cfg.targets
      end
    end
  end
  return lines
end

function M.show_info(name)
  info_area = name
  offset = 0
end

function M.info_showing()
  return info_area
end

-- Drawing and input ---------------------------------------------------------

local function cut(s, n)
  if n <= 0 then return "" end
  local out, count = {}, 0
  for ch in s:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
    count = count + 1
    if count > n then break end
    out[#out + 1] = ch
  end
  return table.concat(out)
end

-- Draw in `rect` (x, y, w, h): the tree, or the info of one area.
function M.render(x, y, w, h)
  visible = math.max(1, h)
  shown = {}
  local lines = {}
  if info_area then
    lines[1] = { text = "< back", back = true }
    for _, s in ipairs(M.info_lines(info_area)) do lines[#lines + 1] = { text = s } end
  else
    for _, r in ipairs(M.rows()) do
      local text = string.rep("  ", r.depth) .. r.text
      if r.kind == "area" then
        local room = w - 1 - 4
        text = cut(text, room) .. string.rep(" ", math.max(0, room - #text)) .. " [i]"
      end
      lines[#lines + 1] = { text = text, row = r }
    end
  end
  offset = math.max(0, math.min(offset, #lines - visible))
  for i = 1, visible do
    local line = lines[offset + i]
    if not line then break end
    shown[i] = line
    ui.text(ui.rect(x, y + i - 1, w - 1, 1), cut(line.text, w - 1))
  end
  -- The separator between tree and map.
  for i = 0, h - 1 do ui.text(ui.rect(x + w - 1, y + i, 1, 1), "|") end
end

-- A click at column cell (cx, cy), 0-based from the column's top-left.
function M.click(cx, cy)
  local line = shown[cy + 1]
  if not line then return end
  if line.back then
    info_area = nil
    return
  end
  local r = line.row
  if not r then return end
  if r.kind == "area" then
    if cx >= M.WIDTH - 5 then
      M.show_info(r.area)
    elseif cx < 2 then
      M.toggle(r.area)
    else
      expanded[r.area] = true
      local a = atlas()
      if a and a.pin then a.pin(r.area, nil) end
    end
  elseif r.kind == "group" then
    M.toggle(r.area)
  elseif r.kind == "waypoint" or r.kind == "place" then
    M.go(r)
  end
end

function M.scroll(lines)
  offset = math.max(0, offset + math.floor(lines or 0))
end

return M
