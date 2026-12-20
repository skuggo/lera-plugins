-- atlas_tree: a column beside the map listing, per area and submap, the
-- mapper waypoints (*name) and speedwalk places (.name) you can go to.
--
-- Clicking an entry goes there: from a speedwalk place with a route to the
-- target, speedwalk walks it; otherwise atlas walks along the map. Below
-- the areas, every speedwalk place hangs in a tree of its routes from home;
-- a place with places under it opens with its arrow.
-- Each area row has an [i] button that swaps the tree for the area's info:
-- rooms, explored share, mode, notes, and each place's stepper route and
-- targets.
local layout = require("atlas_layout")
local area_names = require("atlas_names")

local M = {}

-- Lera's C speedwalk module (parse/flatten), taken before the local
-- speedwalk() below hides its global name; not the speedwalk plugin.
local SPEEDWALK_C = speedwalk
local function speedwalk_c()
  return SPEEDWALK_C
end

-- The column's width in cells, separator included.
M.WIDTH = 30

local expanded = {}     -- area name -> true/false once toggled
local info_area = nil   -- the area whose info shows instead of the tree
local offset = 0        -- rows scrolled off the top
local shown = {}        -- the rows on screen, by row number
local visible = 1

local SPEEDWALK = "Speedwalk"
local place_open = {}    -- speedwalk place name -> true when opened
local speed_cache = nil  -- {key, roots, total}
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
  return plugin.get("atlas") or (rawget(_G, "package") and rawget(_G, "package").loaded["init"])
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

-- Every waypoint and pinned place, by area: {area = {{kind, name, room}}}.
local function collect()
  local m = mapper()
  local by_area = {}
  if not m then return by_area end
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
  local function by_name(a, b)
    if a.kind ~= b.kind then return a.kind == "waypoint" end
    return a.name < b.name
  end
  for _, list in pairs(by_area) do table.sort(list, by_name) end
  return by_area
end

-- The group holding the areas the game calls "Unknown" (one per
-- connected group of rooms: "Unknown: <a room's name>").
local UNKNOWN = "Unknown"
local function is_unknown(name)
  return name == UNKNOWN or name:sub(1, #UNKNOWN + 2) == UNKNOWN .. ": "
end

local function is_open(area)
  if expanded[area] ~= nil then return expanded[area] end
  local m = mapper()
  local cur = m and m.current_room and m.current_room()
  local here = cur and (cur.area or "Ungrouped")
  -- The Unknown group opens by itself when you stand in one of its areas.
  if area == UNKNOWN then return here ~= nil and is_unknown(here) end
  return here == area
end

-- Speedwalk places as a tree of their routes: each place hangs under the
-- place it is reached from on the fewest hops from "home" (or, for places
-- home cannot reach, from the best-connected place of their group). Nodes
-- are {name, children, size} with size counting the node itself. Rebuilt
-- only when the route graph changes.
function M.speed_tree()
  local sw = speedwalk()
  local graph = sw and sw.get_graph and sw.get_graph()
  if not (graph and graph.places and graph.edges) then return {}, 0 end
  local key = (graph.place_count and graph:place_count() or 0) .. "/"
    .. (graph.edge_count and graph:edge_count() or 0)
  if speed_cache and speed_cache.key == key then return speed_cache.roots, speed_cache.total end
  local names, links, degree = {}, {}, {}
  for _, p in ipairs(graph:places() or {}) do
    names[p.id] = p.name
    links[p.id] = {}
    degree[p.id] = 0
  end
  for _, e in ipairs(graph:edges() or {}) do
    if links[e.from_id] and links[e.to_id] and e.from_id ~= e.to_id then
      links[e.from_id][#links[e.from_id] + 1] = e.to_id
      degree[e.from_id] = degree[e.from_id] + 1
    end
  end
  local by_name = function(a, b) return names[a] < names[b] end
  for _, list in pairs(links) do table.sort(list, by_name) end
  local seen, roots, total = {}, {}, 0
  local function grow(root_id)
    local root = { name = names[root_id], children = {}, size = 1 }
    seen[root_id] = root
    local queue, head = { root_id }, 1
    while queue[head] do
      local id = queue[head]
      head = head + 1
      for _, next_id in ipairs(links[id]) do
        if not seen[next_id] then
          local node = { name = names[next_id], children = {}, size = 1, parent = seen[id] }
          seen[next_id] = node
          table.insert(seen[id].children, node)
          queue[#queue + 1] = next_id
        end
      end
    end
    roots[#roots + 1] = root
  end
  local ids = {}
  for id in pairs(names) do ids[#ids + 1] = id end
  -- home first, then the best-connected place of each group left over.
  table.sort(ids, function(a, b)
    local ha, hb = names[a] == "home", names[b] == "home"
    if ha ~= hb then return ha end
    if degree[a] ~= degree[b] then return degree[a] > degree[b] end
    return names[a] < names[b]
  end)
  for _, id in ipairs(ids) do
    if not seen[id] then grow(id) end
  end
  -- Sizes, from the leaves up.
  local function size(node)
    local n = 1
    for _, c in ipairs(node.children) do n = n + size(c) end
    node.size = n
    node.parent = nil
    return n
  end
  for _, r in ipairs(roots) do total = total + size(r) end
  speed_cache = { key = key, roots = roots, total = total }
  return roots, total
end

-- Places drawn in colour so they stand out: home and the realm hubs.
-- The hubs go by the speedwalk names (magic, cha, sci) or the realm's.
local PLACE_COLOR = { home = "home", magic = "fantasy", fantasy = "fantasy", cha = "chaos",
  chaos = "chaos", sci = "science", science = "science" }
local ANSI = { home = "\27[1;33m", science = "\27[1;36m", chaos = "\27[1;31m",
  fantasy = "\27[1;32m" }

-- The hub place each realm's areas hang under in the tree.
local HUB_OF_REALM = { fantasy = "magic", chaos = "cha", science = "sci" }

-- The hub place for area `name` from its realm in the game's area list
-- ("Fantasy and Newbieland" counts as Fantasy), or nil.
local function hub_of(m, name)
  local info = m and m.shipped_info and m.shipped_info(name)
  local realm = info and info.realm
  if type(realm) ~= "string" then return nil end
  return HUB_OF_REALM[(realm:match("^(%S+)") or ""):lower()]
end

-- The colour place `name` is drawn in ("home", "fantasy", "chaos",
-- "science"), or nil.
function M.place_color(name)
  return PLACE_COLOR[tostring(name):lower()]
end

-- The tree as rows: {kind = "area"|"submap"|"waypoint"|"place"|"group",
-- depth, text, area, name, room, open, color}.
function M.rows()
  local by_area = collect()
  local names = {}
  for name in pairs(by_area) do names[#names + 1] = name end
  table.sort(names)
  local rows = {}
  -- One area's row at `base`, and when open its places and submaps under it.
  local function add_area(name, base)
    local list = by_area[name] or {}
    local open = is_open(name)
    rows[#rows + 1] = { kind = "area", depth = base, area = name, open = open,
      text = (open and "v " or "> ") .. area_names.label(mapper(), name) .. " (" .. #list .. ")" }
    if open then
      local l = layout.build(name)
      local main, in_sub = {}, {}
      for _, e in ipairs(list) do
        local r = l and l.rooms[e.room]
        if r and r.submap then
          in_sub[r.submap] = in_sub[r.submap] or {}
          table.insert(in_sub[r.submap], e)
        else
          main[#main + 1] = e
        end
      end
      local function leaf(e, depth)
        rows[#rows + 1] = { kind = e.kind, depth = depth, area = name, name = e.name,
          room = e.room, text = (e.kind == "place" and "." or "*") .. e.name }
      end
      for _, e in ipairs(main) do leaf(e, base + 1) end
      -- Every submap, nested under the one it opens from, with its own
      -- waypoints and places under it.
      local function submaps_of(parent, depth)
        local keys = {}
        for key, info in pairs(l and l.submaps or {}) do
          if info.parent == parent then keys[#keys + 1] = key end
        end
        table.sort(keys, function(a, b)
          local la, lb = l.submaps[a].label, l.submaps[b].label
          if la ~= lb then return la < lb end
          return a < b
        end)
        for _, key in ipairs(keys) do
          rows[#rows + 1] = { kind = "submap", depth = depth, area = name, submap = key,
            name = submap_label(l, l.submaps[key].entrance) or l.submaps[key].label,
            text = "[" .. l.submaps[key].label .. "]" }
          for _, e in ipairs(in_sub[key] or {}) do leaf(e, depth + 1) end
          submaps_of(key, depth + 1)
        end
      end
      submaps_of(nil, base + 1)
    end
  end
  -- Realm areas hang under their hub place in the Speedwalk tree (every
  -- area of the realm, walked or not); the rest are listed after it.
  local roots, total = M.speed_tree()
  local in_tree = {}
  local function mark(node)
    in_tree[node.name] = true
    for _, c in ipairs(node.children) do mark(c) end
  end
  for _, r in ipairs(roots) do mark(r) end
  local m = mapper()
  local hub_areas = {}
  for _, name in ipairs(m and m.areas and m.areas() or {}) do
    local hub = not is_unknown(name) and hub_of(m, name)
    if hub and in_tree[hub] then
      hub_areas[hub] = hub_areas[hub] or {}
      table.insert(hub_areas[hub], name)
    end
  end
  local under_hub = {}
  for _, list in pairs(hub_areas) do
    table.sort(list, function(a, b)
      return area_names.label(m, a):lower() < area_names.label(m, b):lower()
    end)
    for _, name in ipairs(list) do under_hub[name] = true end
  end
  if #roots > 0 then
    local open = expanded[SPEEDWALK] ~= false
    rows[#rows + 1] = { kind = "group", depth = 0, area = SPEEDWALK, open = open,
      text = (open and "v " or "> ") .. SPEEDWALK .. " (" .. total .. ")" }
    if open then
      local sw = speedwalk()
      local pinned = sw and sw.place_rooms and sw.place_rooms() or {}
      local cur = m and m.current_room and m.current_room()
      local function add(node, depth)
        local realm = hub_areas[node.name] or {}
        local kids = #node.children + #realm
        local opened = kids > 0 and M.place_is_open(node.name, depth == 1)
        local arrow = kids == 0 and "  " or (opened and "v " or "> ")
        local where = pinned[node.name] and m and area_of(m, pinned[node.name])
        -- A room in no named area ("Unknown: Skuggis Pickled ..."): its name.
        if where and (where:match("^Unknown") or where == "Ungrouped") then
          local r = m.get_room(pinned[node.name])
          where = r and r.name or nil
        end
        rows[#rows + 1] = { kind = "place", speedwalk = true, depth = depth, name = node.name,
          room = pinned[node.name], children = kids, open = opened,
          color = M.place_color(node.name),
          text = arrow .. "." .. node.name .. (kids > 0 and (" (" .. kids .. ")") or "")
            .. ((cur and pinned[node.name] == cur.id) and " @" or "")
            .. (where and ("  " .. where) or "") }
        if opened then
          for _, child in ipairs(node.children) do add(child, depth + 1) end
          for _, name in ipairs(realm) do add_area(name, depth + 1) end
        end
      end
      for _, root in ipairs(roots) do add(root, 1) end
    end
  end
  -- Areas the game calls "Unknown" go under one group of their own.
  local unknown = {}
  for _, name in ipairs(names) do
    if is_unknown(name) then
      unknown[#unknown + 1] = name
    elseif not under_hub[name] then
      add_area(name, 0)
    end
  end
  if #unknown > 0 then
    local open = is_open(UNKNOWN)
    rows[#rows + 1] = { kind = "group", depth = 0, area = UNKNOWN, open = open,
      text = (open and "v " or "> ") .. UNKNOWN .. " (" .. #unknown .. ")" }
    if open then
      for _, name in ipairs(unknown) do add_area(name, 1) end
    end
  end
  return rows
end

function M.toggle(area)
  if area == SPEEDWALK then
    expanded[SPEEDWALK] = expanded[SPEEDWALK] == false
    return
  end
  expanded[area] = not is_open(area)
end

-- Whether speedwalk place `name` shows its places; a top place starts open.
function M.place_is_open(name, top)
  if place_open[name] == nil then
    if top == nil then
      for _, r in ipairs(speed_cache and speed_cache.roots or {}) do
        if r.name == name then top = true end
      end
    end
    return top == true
  end
  return place_open[name]
end

-- Open or close speedwalk place `name` in the tree.
function M.toggle_place(name)
  place_open[name] = not M.place_is_open(name)
end

-- The speedwalk place you stand at, as the map confirms it: the one pinned
-- to the room you are in.
local function place_here(sw, cur)
  for name, id in pairs(sw.place_rooms and sw.place_rooms() or {}) do
    if cur and id == cur.id then return name end
  end
  return nil
end

-- Speedwalk's own idea of where you are, when the map can neither confirm
-- nor deny it (that place has no room yet).
local function place_guess(sw)
  local guess = sw.get_current_place and sw.get_current_place()
  local pinned = sw.place_rooms and sw.place_rooms() or {}
  if guess and not pinned[guess] then return guess end
  return nil
end

-- The room of a speedwalk place no walk can pin (fn(name) -> id or nil).
local place_room_hook = nil
function M.set_place_room_hook(fn) place_room_hook = fn end

-- The room of speedwalk place `name`: its pin, else the hook's; nil.
function M.place_room(name)
  local sw = speedwalk()
  local pinned = sw and sw.place_rooms and sw.place_rooms()[name]
  return pinned or (place_room_hook and place_room_hook(name)) or nil
end

-- A ".place" typed where speedwalk cannot confirm you stand: go to the
-- place's room from the room you are in. True going, false refused (said
-- why), nil when the place has no room known (speedwalk walks as before).
function M.go_typed(name)
  local room = M.place_room(name)
  local m = mapper()
  local cur = m and m.current_room and m.current_room()
  if not (room and cur) then return nil end
  local how = M.travel(room)
  if how == "here" then print("[atlas] you are at ." .. name) end
  return how ~= nil
end

-- How long a "click again to confirm" stays armed, seconds.
local CONFIRM_SECONDS = 10
local armed = nil   -- {name, from, at}

-- Go to `entry` (a tree row). Returns how: "speedwalk", "map", "here", or
-- nil when there is no known way.
function M.go(entry)
  local m = mapper()
  local cur = m and m.current_room and m.current_room()
  local sw = speedwalk()
  if entry.kind == "place" and sw then
    entry.room = entry.room or (sw.place_rooms and sw.place_rooms()[entry.name])
      or (place_room_hook and place_room_hook(entry.name))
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
    -- Speedwalk believes you are somewhere the map cannot check: a walk
    -- sent from the wrong place goes astray, so ask first.
    local guess = not here and place_guess(sw)
    if guess and guess ~= entry.name and graph and graph:find_path(guess, entry.name) then
      local now = lera.time()
      if armed and armed.name == entry.name and armed.from == guess
          and now - armed.at <= CONFIRM_SECONDS then
        armed = nil
        sw.walk_between(guess, entry.name)
        return "speedwalk"
      end
      armed = { name = entry.name, from = guess, at = now }
      print("[atlas] speedwalk thinks you are at ." .. guess .. ", but the map cannot "
        .. "confirm it. Click ." .. entry.name .. " again within " .. CONFIRM_SECONDS
        .. " s to speedwalk from ." .. guess .. ".")
      return "confirm"
    end
    if not entry.room then
      if here then
        print("[atlas] no speedwalk route from ." .. here .. " to ." .. entry.name)
      elseif cur then
        print("[atlas] " .. tostring(cur.name) .. " is on the map, but not tied to a speedwalk "
          .. "place yet. Right-click the place it is in the tree (I am here); from then on "
          .. "clicks here speedwalk. Then click ." .. entry.name .. " again.")
      else
        print("[atlas] the map does not know where you are. Right-click your speedwalk place "
          .. "in the tree (I am here), or /speedwalk set <place>, then click ." .. entry.name
          .. " again.")
      end
      return nil
    end
  end
  if entry.room then
    if cur and cur.id == entry.room then
      print("[atlas] you are there")
      return "here"
    end
    return M.travel(entry.room)
  end
  print("[atlas] no known way to ." .. tostring(entry.name) .. " from here: you are not at "
    .. "a speedwalk place the map knows (walk to one, or /speedwalk set <place>)")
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

-- Tying places to rooms -------------------------------------------------------

local LONG_DIR = { north = "n", south = "s", east = "e", west = "w", northeast = "ne",
  northwest = "nw", southeast = "se", southwest = "sw", up = "u", down = "d" }

-- Where `command` leads from room `id` on the map: a listed exit, or a
-- usable learned link with that command. nil when the map does not know.
local function step_from(m, id, command)
  local room = m.get_room(id)
  if not room then return nil end
  local cmd = tostring(command):lower():gsub("^%s+", ""):gsub("%s+$", "")
  local dest = (room.connections or {})[LONG_DIR[cmd] or cmd]
  if dest then return dest end
  for _, link in ipairs(m.links and m.links(id) or {}) do
    if link.command == cmd and link.usable ~= false then return link.to end
  end
  return nil
end

-- Jump commands: a learned link command ("fantasy", "home") that leads to
-- the same room from at least two different rooms is taken to work from
-- anywhere. command -> room id.
local function jumps_of(m)
  local dest, origins, mixed = {}, {}, {}
  for id in pairs(m.get_rooms and m.get_rooms() or {}) do
    for _, link in ipairs(m.links and m.links(id) or {}) do
      local c = link.command
      if c and link.usable ~= false then
        if dest[c] == nil then
          dest[c], origins[c] = link.to, {}
        elseif dest[c] ~= link.to then
          mixed[c] = true
        end
        origins[c][id] = true
      end
    end
  end
  local jumps = {}
  for c, to in pairs(dest) do
    local n = 0
    for _ in pairs(origins[c]) do n = n + 1 end
    if not mixed[c] and n >= 2 then jumps[c] = to end
  end
  return jumps
end

-- Tie speedwalk places to room ids without walking them: from each place
-- already tied, follow each of its routes through the map step by step; a
-- route whose every step the map knows ties the place at its end to the
-- room it reaches. New ties are followed in turn. Returns how many places
-- were tied.
function M.tie_places()
  local m = mapper()
  local sw = speedwalk()
  local graph = sw and sw.get_graph and sw.get_graph()
  local api = speedwalk_c()
  local flatten = api and api.flatten
  if not (m and graph and graph.edges and graph.places and sw.pin_place and flatten) then
    return 0
  end
  local names = {}
  for _, p in ipairs(graph:places() or {}) do names[p.id] = p.name end
  local edges = graph:edges() or {}
  local pinned = sw.place_rooms and sw.place_rooms() or {}
  local jumps = jumps_of(m)
  local tied, changed = 0, true
  while changed do
    changed = false
    for _, e in ipairs(edges) do
      local from, to = names[e.from_id], names[e.to_id]
      local at = from and pinned[from]
      if to and not pinned[to] and e.path then
        local ok, commands = pcall(flatten, e.path)
        if ok and type(commands) == "table" and #commands > 0 then
          -- A route starting with a jump needs no tied start.
          for i, cmd in ipairs(commands) do
            local key = tostring(cmd):lower()
            if at then
              at = step_from(m, at, cmd) or jumps[key]
            elseif i == 1 then
              at = jumps[key]
            end
            if not at then break end
          end
          if at and m.get_room(at) then
            sw.pin_place(to, at)
            pinned[to] = at
            tied = tied + 1
            changed = true
          end
        end
      end
    end
  end
  return tied
end

-- What tie_places last saw: the ties and the map's generation.
local tie_key = nil

-- tie_places, when a tie or the map changed since it last ran.
function M.maybe_tie()
  local m = mapper()
  local sw = speedwalk()
  if not (m and sw and sw.place_rooms) then return 0 end
  local count = 0
  for _ in pairs(sw.place_rooms()) do count = count + 1 end
  local key = count .. "/" .. tostring(m.generation and m.generation() or 0)
  if key == tie_key then return 0 end
  local tied = M.tie_places()
  -- Ties made just now are part of what was seen.
  tie_key = (count + tied) .. "/" .. tostring(m.generation and m.generation() or 0)
  return tied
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
  local lines = { a.display or area_names.plain(name) }
  local rooms = 0
  for _ in pairs(a.rooms) do rooms = rooms + 1 end
  -- require, not package.loaded: Lera's plugin environment has no `package`.
  local ok_lib, lib = pcall(require, "atlas_library")
  if not ok_lib then lib = nil end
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
    local code = line.row and ANSI[line.row.color or ""]
    if code and ui.text_ansi then
      ui.text_ansi(ui.rect(x, y + i - 1, w - 1, 1), code .. cut(line.text, w - 1) .. "\27[0m")
    else
      ui.text(ui.rect(x, y + i - 1, w - 1, 1), cut(line.text, w - 1))
    end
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
  elseif r.speedwalk and r.children > 0 and cx < r.depth * 2 + 2 then
    M.toggle_place(r.name)
  elseif r.kind == "submap" then
    local a = atlas()
    if a and a.pin then a.pin(r.area, r.submap) end
  elseif r.kind == "waypoint" or r.kind == "place" then
    M.go(r)
  end
end

-- "I am here" for speedwalk place `entry`: speedwalk's place is set, and
-- where the map knows the room you stand in, the place is tied to it.
function M.set_here(entry)
  local sw = speedwalk()
  if not (sw and entry and entry.kind == "place") then return false end
  armed = nil
  if sw.set_current_place then sw.set_current_place(entry.name) end
  local m = mapper()
  local cur = m and m.current_room and m.current_room()
  if cur and sw.pin_place then
    sw.pin_place(entry.name, cur.id)
    local more = M.maybe_tie()
    if more > 0 then print("[atlas] traced " .. more .. " more places from there") end
    print("[atlas] you are at ." .. entry.name .. " (tied to " .. tostring(cur.name) .. ")")
  else
    print("[atlas] speedwalk now has you at ." .. entry.name
      .. " (this room is not on the map, so it is not tied to a room)")
  end
  return true
end

-- A right click at column cell (cx, cy): on a place, "I am here".
function M.right_click(cx, cy)
  local line = shown[cy + 1]
  local r = line and line.row
  if r and r.kind == "place" then M.set_here(r) end
end

function M.scroll(lines)
  offset = math.max(0, offset + math.floor(lines or 0))
end

return M
