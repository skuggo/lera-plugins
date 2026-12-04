-- atlas_route: the shortest way between two mapped rooms, and walking it.
--
-- Every link costs one: listed exits, and learned links mapper still marks
-- usable (not failed twice, not from another boot in a per_boot area).
-- Submaps are only drawing, so a route crosses them freely. A walk sends
-- one step and waits for the room it should reach: arriving anywhere else
-- stops it and says where you are; a step that reaches no room in time
-- stops it too, and a learned link that did so is marked failed. A fight
-- (Char.Combat) stops it at once.
local M = {}

-- How long a step may take before the walk gives up on it.
local STEP_TIMEOUT_MS = 4000

local function mapper()
  return plugin.get("mapper")
end

-- Each way out of room `id`: {to, command, learned}.
local function moves(m, id, include_unusable)
  local out = {}
  local room = m.get_room(id)
  for dir, dest in pairs(room and room.connections or {}) do
    out[#out + 1] = { to = dest, command = dir, learned = false }
  end
  for _, link in ipairs(m.links and m.links(id) or {}) do
    -- A transport (board, wait, get off) is no step a walk can take.
    if link.kind ~= "transport" and (link.usable ~= false or include_unusable) then
      out[#out + 1] = { to = link.to, command = link.command, learned = true }
    end
  end
  -- A fixed order keeps the same route from one search to the next.
  table.sort(out, function(a, b)
    if a.command ~= b.command then return a.command < b.command end
    return a.to < b.to
  end)
  return out
end

-- Breadth first from `from`: the room before each reached room, and how.
local function search(m, from)
  local prev, how = { [from] = false }, {}
  local queue, head = { from }, 1
  while queue[head] do
    local id = queue[head]
    head = head + 1
    for _, mv in ipairs(moves(m, id, false)) do
      if prev[mv.to] == nil and m.get_room(mv.to) then
        prev[mv.to] = id
        how[mv.to] = mv
        queue[#queue + 1] = mv.to
      end
    end
  end
  return prev, how
end

-- Of the rooms `reached`, the one closest to `target`: fewest steps to it
-- counting links out of use, else nearest on the map in the same area.
local function nearest(m, reached, target)
  -- Rooms that lead to each room, all links counted.
  local into = {}
  for id in pairs(reached) do
    for _, mv in ipairs(moves(m, id, true)) do
      into[mv.to] = into[mv.to] or {}
      table.insert(into[mv.to], id)
    end
  end
  local seen, queue, head = { [target] = true }, { target }, 1
  while queue[head] do
    local id = queue[head]
    head = head + 1
    local sources = into[id] or {}
    table.sort(sources)
    for _, src in ipairs(sources) do
      if reached[src] ~= nil then return src end
      if not seen[src] then
        seen[src] = true
        queue[#queue + 1] = src
      end
    end
  end
  local t = m.get_room(target)
  local best, best_d = nil, math.huge
  for id in pairs(reached) do
    local r = m.get_room(id)
    if t and r and r.area == t.area then
      local d = (r.x - t.x) ^ 2 + (r.y - t.y) ^ 2
      if d < best_d or (d == best_d and id < best) then best, best_d = id, d end
    end
  end
  return best
end

-- The shortest route from room `from` to room `to`: {steps = commands,
-- rooms = rooms reached after each step, learned = per step}. nil, a reason
-- and the nearest reachable room when there is none.
function M.find(from, to)
  local m = mapper()
  if not m then return nil, "mapper is not loaded" end
  if not m.get_room(to) then return nil, "that room is not on the map" end
  if from == to then return { steps = {}, rooms = {}, learned = {} } end
  local prev, how = search(m, from)
  if prev[to] == nil then
    local near = nearest(m, prev, to)
    local room = near and m.get_room(near)
    local reason = "no known way there"
    if room then reason = reason .. "; the nearest known room is " .. room.name end
    return nil, reason, near
  end
  local steps, rooms, learned = {}, {}, {}
  local id = to
  while id ~= from do
    table.insert(steps, 1, how[id].command)
    table.insert(rooms, 1, id)
    table.insert(learned, 1, how[id].learned)
    id = prev[id]
  end
  return { steps = steps, rooms = rooms, learned = learned }
end

local DIRECTION = { n = true, s = true, e = true, w = true, ne = true, nw = true, se = true,
  sw = true, u = true, d = true }

-- The route as a step list: "n|2e|climb tree|s". Repeated compass moves
-- compress; anything else is sent exactly as typed.
function M.steps_string(r)
  local out = {}
  local i = 1
  while r.steps[i] do
    local step = r.steps[i]
    local n = 1
    while DIRECTION[step] and r.steps[i + n] == step do n = n + 1 end
    out[#out + 1] = (n > 1 and tostring(n) or "") .. step
    i = i + n
  end
  return table.concat(out, "|")
end

-- Walking ------------------------------------------------------------------

local walk = nil   -- {route, index, from, timer}
local fighting = nil   -- who you fight (Char.Combat), nil when nobody

local function stop(message)
  if walk and walk.timer and timer and timer.cancel then timer.cancel(walk.timer) end
  walk = nil
  if message then print("[atlas] " .. message) end
end

local function send_next()
  local i = walk.index
  local step = walk.route.steps[i]
  if not step then
    stop("arrived")
    return
  end
  mud.send(step)
  if timer and timer.after then
    local this = walk
    walk.timer = timer.after(STEP_TIMEOUT_MS, function()
      if walk ~= this or walk.index ~= i then return end
      local m = mapper()
      local from = i == 1 and walk.from or walk.route.rooms[i - 1]
      if walk.route.learned[i] and m and m.link_failed then
        m.link_failed(from, walk.route.rooms[i])
      end
      stop("'" .. step .. "' led nowhere; walk stopped")
    end)
  end
end

-- Walk from room `from` to room `to`. False and why when there is no route
-- or you are fighting.
function M.walk(from, to)
  if fighting then
    local why = "you are fighting " .. fighting .. "; walk when it is over"
    print("[atlas] " .. why)
    return false, why
  end
  local r, why = M.find(from, to)
  if not r then
    print("[atlas] " .. why)
    return false, why
  end
  stop(nil)
  if #r.steps == 0 then return true end
  walk = { route = r, index = 1, from = from }
  print("[atlas] walking " .. M.steps_string(r))
  send_next()
  return true
end

-- You arrived in room `rid`: the walk's next room sends the next step;
-- any other room stops the walk.
function M.on_room(rid)
  if not walk then return end
  local expected = walk.route.rooms[walk.index]
  if rid == expected then
    if walk.timer and timer and timer.cancel then timer.cancel(walk.timer) end
    walk.index = walk.index + 1
    send_next()
    return
  end
  local m = mapper()
  local room = m and m.get_room(rid)
  stop("walk stopped: you are in " .. (room and room.name or ("room " .. tostring(rid)))
    .. ", not where the map said")
end

-- Char.Combat: a fight stops a walk, and none starts until it is over.
function M.on_combat(data)
  if type(data) ~= "table" or type(data.attacker) ~= "string" then return end
  fighting = data.attacker ~= "" and data.attacker or nil
  if fighting and walk then stop("walk stopped: you are fighting " .. fighting) end
end

function M.is_walking()
  return walk ~= nil
end

-- Who you are fighting (Char.Combat), nil when nobody.
function M.fighting()
  return fighting
end

function M.stop()
  if walk then stop("walk stopped") end
end

return M
