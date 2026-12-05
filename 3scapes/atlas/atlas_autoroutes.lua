-- atlas_autoroutes: a speedwalk place for every realm area that has none.
--
-- For an area of the game's area list with no speedwalk place in it, the
-- route in starts from the closest place there is (any pinned speedwalk
-- place: one search from all of them at once finds the area's nearest room
-- and the place nearest to it), and the way back goes to whichever place is
-- nearest from that room, which may be another one. Both are found on the
-- map (walked rooms and the shipped map) and registered, the area's room
-- pinned as a place named after the area. Routes made are kept in the atlas
-- store and registered again each session (speedwalk keeps none itself).
local M = {}
-- Moves the speedwalk syntax writes as one letter (with a count).
local LETTER = { n = "n", s = "s", e = "e", w = "w", u = "u", d = "d", north = "n",
  south = "s", east = "e", west = "w", up = "u", down = "d" }

local saved = {}   -- the routes made: {hub, name, room, path, back}
-- Rooms of an area tried, nearest first, for one with a way back.
local BACK_TRIES = 6

local function mapper() return plugin.get("mapper") end
local function speedwalk() return plugin.get("speedwalk") end

-- Whether routes may take ways only high mortals pass (the atlas setting).
local high_mortal = function() return false end
function M.set_high_mortal(fn) high_mortal = fn end

-- Commands `steps` in speedwalk syntax: "2e(ne)(climb tree)d".
function M.path_string(steps)
  local out, i = {}, 1
  while steps[i] do
    local step = steps[i]
    local n = 1
    while steps[i + n] == step do n = n + 1 end
    local letter = LETTER[step]
    local count = n > 1 and tostring(n) or ""
    out[#out + 1] = count .. (letter or ("(" .. step .. ")"))
    i = i + n
  end
  return table.concat(out)
end

-- Each way out of room `id` on the map: {to, command}.
local function moves(m, id)
  local out = {}
  local room = m.get_room(id)
  for dir, dest in pairs(room and room.connections or {}) do
    out[#out + 1] = { to = dest, command = dir }
  end
  -- A transport (a train or shuttle you board and wait on) is boarded and
  -- the walk pauses until you go on ('..') when it arrives; a timed one
  -- ('wait') is only the pause. A gated way only some may pass (the newbie
  -- mirrors) is no step, unless a high mortal's in high-mortal mode.
  for _, link in ipairs(m.links and m.links(id) or {}) do
    local gate_ok = link.kind ~= "gated" or (link.hm == true and high_mortal() == true)
    if link.usable ~= false and link.kind == "transport" then
      if link.command == "wait" then
        out[#out + 1] = { to = link.to, command = ".pause" }
      else
        out[#out + 1] = { to = link.to, command = link.command, after = ".pause" }
      end
    elseif link.usable ~= false and gate_ok then
      -- A way there only sometimes: what opens it first, or a pause
      -- ('..' goes on) when the map does not know.
      local first = nil
      if link.kind == "conditional" then first = link.open or ".pause" end
      out[#out + 1] = { to = link.to, command = link.command, first = first }
    end
  end
  table.sort(out, function(a, b)
    if a.command ~= b.command then return a.command < b.command end
    return a.to < b.to
  end)
  return out
end

-- The fewest steps from room `from` to the first room `wanted(room)`
-- accepts: the room id and the commands, or nil.
local function walk_to(m, from, wanted)
  local prev, how = { [from] = false }, {}
  local queue, head = { from }, 1
  while queue[head] do
    local id = queue[head]
    head = head + 1
    local room = m.get_room(id)
    if id ~= from and room and wanted(room) then
      local steps = {}
      while id ~= from do
        if how[id].after then table.insert(steps, 1, how[id].after) end
        table.insert(steps, 1, how[id].command)
        if how[id].first then table.insert(steps, 1, how[id].first) end
        id = prev[id]
      end
      return queue[head - 1], steps
    end
    for _, mv in ipairs(moves(m, id)) do
      if prev[mv.to] == nil and m.get_room(mv.to) then
        prev[mv.to], how[mv.to] = id, mv
        queue[#queue + 1] = mv.to
      end
    end
  end
  return nil
end

-- Whether `name` is an area of the game's area list (it has a realm).
local function listed(m, name)
  local info = m.shipped_info and m.shipped_info(name)
  return info ~= nil and type(info.realm) == "string"
end

-- One search from every room of `sources` (room -> place) at once. For each
-- room reached: the room it was reached from and how, and the place the
-- search started at; and the rooms in the order reached (nearest first).
local function spread(m, sources)
  local prev, how, origin, order = {}, {}, {}, {}
  local starts = {}
  for id in pairs(sources) do starts[#starts + 1] = id end
  table.sort(starts)
  local queue, head = {}, 1
  for _, id in ipairs(starts) do
    prev[id], origin[id] = false, sources[id]
    queue[#queue + 1] = id
  end
  while queue[head] do
    local id = queue[head]
    head = head + 1
    order[#order + 1] = id
    for _, mv in ipairs(moves(m, id)) do
      if prev[mv.to] == nil and m.get_room(mv.to) then
        prev[mv.to], how[mv.to], origin[mv.to] = id, mv, origin[id]
        queue[#queue + 1] = mv.to
      end
    end
  end
  return prev, how, origin, order
end

-- The commands from the search's start to room `id`.
local function steps_to(prev, how, id)
  local steps = {}
  while prev[id] do
    if how[id].after then table.insert(steps, 1, how[id].after) end
    table.insert(steps, 1, how[id].command)
    if how[id].first then table.insert(steps, 1, how[id].first) end
    id = prev[id]
  end
  return steps
end

-- A place name for area `name`: "Elf Wood" -> "elf_wood".
local function place_name(name)
  local s = name:lower():gsub("@[%w%+]+:", ""):gsub("[^%w]+", "_"):gsub("^_+", ""):gsub("_+$", "")
  return s
end

-- The routes to make: {hub, back_to, area, name, room, path, back} for each
-- listed area with no speedwalk place in it: in from the closest place
-- (hub), back to the place nearest from there (back_to). Routes made
-- before are planned again (a closer place may be pinned since).
function M.plan()
  local m, sw = mapper(), speedwalk()
  if not (m and sw and sw.place_rooms) then return {} end
  local ours = {}
  for _, p in ipairs(saved) do ours[p.name] = true end
  -- The places to start from: every pinned place but the ones made here,
  -- that speedwalk can get to from home (when it lists its routes).
  local reach = nil
  if sw.routes then
    local from = {}
    for _, r in ipairs(sw.routes() or {}) do
      if r.from and r.to and not ours[r.to] then
        from[r.from] = from[r.from] or {}
        table.insert(from[r.from], r.to)
      end
    end
    reach = { home = true }
    local queue, head = { "home" }, 1
    while queue[head] do
      for _, to in ipairs(from[queue[head]] or {}) do
        if not reach[to] then reach[to] = true; queue[#queue + 1] = to end
      end
      head = head + 1
    end
  end
  local sources, has_place, taken = {}, {}, {}
  local pins, names = sw.place_rooms(), {}
  for name in pairs(pins) do names[#names + 1] = name end
  table.sort(names)
  for _, name in ipairs(names) do
    local id = pins[name]
    if not ours[name] then
      taken[name] = true
      local r = m.get_room(id)
      if r and (not reach or reach[name]) then
        sources[id] = sources[id] or name
        if r.area then has_place[r.area] = true end
      end
    end
  end
  if next(sources) == nil then return {} end
  local prev, how, origin, order = spread(m, sources)
  -- Each area's rooms, nearest to a place first.
  local by_area = {}
  for _, id in ipairs(order) do
    local r = m.get_room(id)
    if r and r.area then
      local list = by_area[r.area] or {}
      by_area[r.area] = list
      if #list < BACK_TRIES then list[#list + 1] = id end
    end
  end
  local out = {}
  for _, area in ipairs(m.areas and m.areas() or {}) do
    local name = place_name(area)
    if listed(m, area) and not has_place[area] and name ~= "" and not taken[name] then
      -- The nearest room of the area with a way back to some place: one a
      -- way in leads to may have none (a portal's far side), so a few
      -- more are tried.
      for _, room in ipairs(by_area[area] or {}) do
        local home, back = walk_to(m, room, function(r) return sources[r.id] ~= nil end)
        if home and prev[room] ~= nil and origin[room] ~= nil then
          out[#out + 1] = { hub = origin[room], back_to = sources[home], area = area,
            name = name, room = room, path = M.path_string(steps_to(prev, how, room)),
            back = M.path_string(back) }
          break
        end
      end
    end
  end
  return out
end

-- Register one route: both ways at once when the way back ends at the
-- place it started from, else a one-way walk each way.
local function register(sw, p)
  if not p.back_to or p.back_to == p.hub or not sw.register_oneway then
    return sw.register(p.hub, p.name, p.path, p.back)
  end
  local ok = sw.register_oneway(p.hub, p.name, p.path)
  if ok and p.back and p.back ~= "" then sw.register_oneway(p.name, p.back_to, p.back) end
  return ok
end

-- Register `plans` as speedwalk places (hub -> place and back), pinned to
-- each area's room; kept for the next session. How many were made.
function M.make(plans)
  local sw = speedwalk()
  if not sw then return 0 end
  local n = 0
  for _, p in ipairs(plans) do
    if register(sw, p) then
      if sw.pin_place then sw.pin_place(p.name, p.room) end
      -- Added to the kept routes (one of the same name is replaced).
      for i = #saved, 1, -1 do
        if saved[i].name == p.name then table.remove(saved, i) end
      end
      saved[#saved + 1] = { hub = p.hub, back_to = p.back_to, name = p.name, room = p.room,
        path = p.path, back = p.back }
      n = n + 1
    end
  end
  return n
end

-- The routes made, for the atlas store.
function M.saved()
  return saved
end

-- Register routes kept from an earlier session. Every kept route stays
-- kept, even one that does not register now (its hub not loaded yet).
-- False when speedwalk is not loaded: call again later.
function M.restore(list)
  local sw = speedwalk()
  if not sw then return false end
  saved = {}
  for _, p in ipairs(type(list) == "table" and list or {}) do
    if type(p) == "table" and p.hub and p.name and p.path then
      saved[#saved + 1] = p
      if register(sw, p) and sw.pin_place and p.room then
        sw.pin_place(p.name, p.room)
      end
    end
  end
  return true
end

return M
