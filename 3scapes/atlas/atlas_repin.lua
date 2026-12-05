-- atlas_repin: speedwalk places pinned where their walks really end.
--
-- From the place pinned at home, every speedwalk route is replayed on the
-- map, step by step. A route the map can follow to its end pins its place
-- to the room it ends in, and the routes from that place are replayed in
-- turn. A route with a command the map does not know (an action, a guild
-- teleport) keeps the pin it had: where it ends cannot be known.
local M = {}

-- The long names of the short compass commands, both ways.
local FULL = { n = "north", s = "south", e = "east", w = "west", u = "up", d = "down",
  ne = "northeast", nw = "northwest", se = "southeast", sw = "southwest" }
local SHORT = {}
for k, v in pairs(FULL) do SHORT[v] = k end

-- The room one command leads to from room `id`, or nil.
local function step(m, id, cmd)
  local room = m.get_room(id)
  local c = room and room.connections or {}
  local to = c[cmd] or c[FULL[cmd] or ""] or c[SHORT[cmd] or ""]
  if to then return to end
  for _, link in ipairs(m.links and m.links(id) or {}) do
    if link.command == cmd or link.command == FULL[cmd] or link.command == SHORT[cmd] then
      return link.to
    end
  end
  -- An exit taken with a word after it ('portal way'): the exit ignores it.
  local verb = cmd:match("^(%S+) ")
  return verb and c[verb] or nil
end

-- The room a timed ride from room `id` ends in (its one 'wait' way), or nil.
local function ride(m, id)
  for _, link in ipairs(m.links and m.links(id) or {}) do
    if link.command == "wait" then return link.to end
  end
end

-- Where `commands` from room `from` end, or nil when a step cannot be
-- followed on the map. A pause waits out a ride (a ferry, a portal's
-- drift): where the room has a 'wait' way, it is taken.
function M.replay(m, from, commands)
  local at = from
  for _, cmd in ipairs(commands) do
    if cmd == ".pause" then
      at = ride(m, at) or at
    elseif cmd:sub(1, 1) ~= "." then
      local to = step(m, at, cmd)
      if not to then return nil end
      at = to
    end
  end
  return at
end

-- Re-pin every place a route from home reaches. `flatten` turns a path
-- string into commands. Returns the number of pins changed, or nil when
-- speedwalk has no routes or home is not pinned yet.
function M.run(m, sw, flatten)
  if not (m and sw and sw.routes and sw.place_rooms and sw.pin_place) then return nil end
  local routes = sw.routes()
  local pins = sw.place_rooms()
  if #routes == 0 or not pins.home then return nil end
  local from = {}
  for _, r in ipairs(routes) do
    from[r.from] = from[r.from] or {}
    table.insert(from[r.from], r)
  end
  local found, queue, changed = { home = pins.home }, { "home" }, 0
  local i = 1
  while queue[i] do
    local place = queue[i]
    i = i + 1
    for _, r in ipairs(from[place] or {}) do
      if not found[r.to] then
        local ok, commands = pcall(flatten, r.path_str or "")
        local at = ok and type(commands) == "table" and M.replay(m, found[place], commands)
        if at then
          found[r.to] = at
          queue[#queue + 1] = r.to
          if pins[r.to] ~= at then
            sw.pin_place(r.to, at)
            changed = changed + 1
          end
        end
      end
    end
  end
  return changed
end

return M
