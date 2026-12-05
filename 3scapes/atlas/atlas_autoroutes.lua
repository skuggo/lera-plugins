-- atlas_autoroutes: a speedwalk place for every realm area that has none.
--
-- Each realm's areas (from the game's area list: Fantasy, Chaos, Science)
-- hang under a hub place (magic, cha, sci). For an area with no speedwalk
-- place in it, the route from its hub to the area's nearest room, and back,
-- is found on the map (walked rooms and the shipped map) and registered as
-- a place named after the area. Routes made are kept in the atlas store
-- and registered again each session (speedwalk keeps none itself).
local M = {}

local HUB_OF_REALM = { fantasy = "magic", chaos = "cha", science = "sci" }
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

-- The hub place for area `name` from its realm, or nil.
local function hub_of(m, name)
  local info = m.shipped_info and m.shipped_info(name)
  local realm = info and info.realm
  if type(realm) ~= "string" then return nil end
  return HUB_OF_REALM[(realm:match("^(%S+)") or ""):lower()]
end

-- A place name for area `name`: "Elf Wood" -> "elf_wood".
local function place_name(name)
  local s = name:lower():gsub("@[%w%+]+:", ""):gsub("[^%w]+", "_"):gsub("^_+", ""):gsub("_+$", "")
  return s
end

-- The routes to make: {hub, area, name, room, path, back} for each realm
-- area with no speedwalk place in it whose hub has a room and a known way
-- there and back.
function M.plan()
  local m, sw = mapper(), speedwalk()
  if not (m and sw and sw.place_rooms) then return {} end
  local pinned = sw.place_rooms()
  local has_place = {}
  for _, id in pairs(pinned) do
    local r = m.get_room(id)
    if r and r.area then has_place[r.area] = true end
  end
  local out = {}
  for _, area in ipairs(m.areas and m.areas() or {}) do
    local hub = hub_of(m, area)
    local hub_room = hub and pinned[hub]
    local name = place_name(area)
    if hub_room and not has_place[area] and name ~= "" and not pinned[name] then
      -- The nearest room of the area with a way back to the hub: one a
      -- way in leads to may have none (a portal's far side), so a few
      -- more are tried.
      local tried = {}
      for _ = 1, BACK_TRIES do
        local room, steps = walk_to(m, hub_room, function(r)
          return r.area == area and not tried[r.id]
        end)
        if not room then break end
        tried[room] = true
        local _, back = walk_to(m, room, function(r) return r.id == hub_room end)
        if back then
          out[#out + 1] = { hub = hub, area = area, name = name, room = room,
            path = M.path_string(steps), back = M.path_string(back) }
          break
        end
      end
    end
  end
  return out
end

-- Register `plans` as speedwalk places (hub -> place and back), pinned to
-- each area's room; kept for the next session. How many were made.
function M.make(plans)
  local sw = speedwalk()
  if not sw then return 0 end
  local n = 0
  for _, p in ipairs(plans) do
    if sw.register(p.hub, p.name, p.path, p.back) then
      if sw.pin_place then sw.pin_place(p.name, p.room) end
      -- Added to the kept routes (one of the same name is replaced).
      for i = #saved, 1, -1 do
        if saved[i].name == p.name then table.remove(saved, i) end
      end
      saved[#saved + 1] = { hub = p.hub, name = p.name, room = p.room, path = p.path, back = p.back }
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
      if sw.register(p.hub, p.name, p.path, p.back) and sw.pin_place and p.room then
        sw.pin_place(p.name, p.room)
      end
    end
  end
  return true
end

return M
