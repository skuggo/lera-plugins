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
-- A step refused at random is sent again this soon, at most MAX_TRIES times.
local RETRY_WAIT_MS = 1500
local MAX_TRIES = 20
-- How long a walk waits in place after sending what opens a way.
local OPEN_WAIT_MS = 1000

local function mapper()
  return plugin.get("mapper")
end

-- Whether walks may take ways only high mortals pass (the atlas setting).
local high_mortal = function() return false end
function M.set_high_mortal(fn) high_mortal = fn end

-- A gated way is a step only for a high mortal, through a high-mortal gate.
local function passable(link)
  return link.kind ~= "gated" or (link.hm == true and high_mortal() == true)
end

-- Each way out of room `id`: {to, command, learned, open, sometimes}. A
-- conditional link is there only sometimes: `open` is what opens it, when
-- the map knows.
local function moves(m, id, include_unusable)
  local out = {}
  local room = m.get_room(id)
  for dir, dest in pairs(room and room.connections or {}) do
    out[#out + 1] = { to = dest, command = dir, learned = false }
  end
  for _, link in ipairs(m.links and m.links(id) or {}) do
    -- A transport (board, wait, get off) is no step a walk can take, nor a
    -- gated way only some may pass (the newbie mirrors), unless it is a
    -- high mortal's and the atlas is in high-mortal mode.
    if link.kind ~= "transport" and passable(link)
        and (link.usable ~= false or include_unusable) then
      local sometimes = link.kind == "conditional" or nil
      out[#out + 1] = { to = link.to, command = link.command, learned = true,
        open = sometimes and link.open or nil, sometimes = sometimes, retry = link.retry }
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
-- rooms = rooms reached after each step, learned = per step, stay = steps
-- that open a way and leave you where you are, pause = steps taken only
-- once you say so (a way there only sometimes, its opener unknown)}. nil, a
-- reason and the nearest reachable room when there is none.
function M.find(from, to)
  local m = mapper()
  if not m then return nil, "mapper is not loaded" end
  if not m.get_room(to) then return nil, "that room is not on the map" end
  if from == to then return { steps = {}, rooms = {}, learned = {}, stay = {}, pause = {} } end
  local prev, how = search(m, from)
  if prev[to] == nil then
    local near = nearest(m, prev, to)
    local room = near and m.get_room(near)
    local reason = "no known way there"
    if room then reason = reason .. "; the nearest known room is " .. room.name end
    return nil, reason, near
  end
  local list = {}
  local id = to
  while id ~= from do
    local mv = how[id]
    table.insert(list, 1, { step = mv.command, room = id, learned = mv.learned,
      pause = mv.sometimes and not mv.open or nil, retry = mv.retry })
    if mv.open then
      table.insert(list, 1, { step = mv.open, room = prev[id], learned = false, stay = true })
    end
    id = prev[id]
  end
  local r = { steps = {}, rooms = {}, learned = {}, stay = {}, pause = {}, retry = {} }
  for i, e in ipairs(list) do
    r.steps[i], r.rooms[i], r.learned[i] = e.step, e.room, e.learned
    r.stay[i], r.pause[i], r.retry[i] = e.stay, e.pause, e.retry
  end
  return r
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
-- What a step becomes where you stand (the Hell cube's weekly words), or
-- nil and why it cannot be taken: set by the atlas.
local step_filter = nil

-- `fn(step, to)`: what to send for map step `step`, which should reach
-- room `to`; nil and why to stop the walk.
function M.set_step_filter(fn) step_filter = fn end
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
  -- A way there only sometimes, and nothing known that opens it: wait for
  -- you to open it and walk to the same room again.
  if walk.route.pause[i] and walk.resumed ~= i then
    walk.paused = i
    print("[atlas] walk paused before '" .. step .. "': that way is only there sometimes. "
      .. "Open it, then walk to the same room again.")
    return
  end
  if step_filter then
    local real, why = step_filter(step, walk.route.rooms[i])
    if not real then
      stop("walk stopped before '" .. step .. "': " .. tostring(why))
      return
    end
    step = real
  end
  mud.send(step)
  -- What opens a way leaves you where you are: go on after a moment.
  if walk.route.stay[i] then
    local this = walk
    local function go_on()
      if walk ~= this or walk.index ~= i then return end
      walk.index = i + 1
      walk.tries = nil
      send_next()
    end
    if timer and timer.after then walk.timer = timer.after(OPEN_WAIT_MS, go_on) else go_on() end
    return
  end
  if timer and timer.after then
    local this = walk
    local retry = walk.route.retry and walk.route.retry[i]
    walk.timer = timer.after(retry and RETRY_WAIT_MS or STEP_TIMEOUT_MS, function()
      if walk ~= this or walk.index ~= i then return end
      -- Refused at random ('disbelieve' works one time in five): again.
      if retry and (walk.tries or 0) < MAX_TRIES then
        walk.tries = (walk.tries or 0) + 1
        print("[atlas] '" .. step .. "' did not work; again (" .. walk.tries .. ")")
        send_next()
        return
      end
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
  -- A walk paused before a way that is only sometimes there goes on.
  if walk and walk.paused and walk.to == to then
    walk.resumed, walk.paused = walk.paused, nil
    send_next()
    return true
  end
  local r, why = M.find(from, to)
  if not r then
    print("[atlas] " .. why)
    return false, why
  end
  stop(nil)
  if #r.steps == 0 then return true end
  walk = { route = r, index = 1, from = from, to = to }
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
    walk.tries = nil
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
