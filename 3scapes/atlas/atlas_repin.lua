-- atlas_repin: speedwalk places pinned where their walks really end.
--
-- From the place pinned at home, every speedwalk route is replayed on the
-- map, step by step. A route the map can follow to its end pins its place
-- to the room it ends in, and the routes from that place are replayed in
-- turn. A route with a command the map does not know (an action) keeps the
-- pin it had: where it ends cannot be known.
--
-- 'guild' (or 'nofollow guild') from home is the house guild portal: it
-- lands in the walking character's guild hall. A place named after a guild
-- ('knights', 'morphs') is that guild's hall; any other walk through it is
-- followed only when the character's guild is known.
local M = {}

-- The long names of the short compass commands, both ways.
local FULL = { n = "north", s = "south", e = "east", w = "west", u = "up", d = "down",
  ne = "northeast", nw = "northwest", se = "southeast", sw = "southwest" }
local SHORT = {}
for k, v in pairs(FULL) do SHORT[v] = k end

-- The room one command leads to from room `id`, or nil.
local function step(m, id, cmd, next_cmd)
  local room = m.get_room(id)
  local c = room and room.connections or {}
  local to = c[cmd] or c[FULL[cmd] or ""] or c[SHORT[cmd] or ""]
  -- An exit back to the same room with a handler of that verb leading out
  -- (a shaft that lets you out on the 31st climb): a run of the verb stays
  -- until its last one, which goes out.
  if to == id and next_cmd ~= cmd then
    for _, link in ipairs(m.links and m.links(id) or {}) do
      if link.command == cmd and link.to ~= id then return link.to end
    end
  end
  if to then return to end
  for _, link in ipairs(m.links and m.links(id) or {}) do
    if link.command == cmd or link.command == FULL[cmd] or link.command == SHORT[cmd] then
      return link.to
    end
  end
  -- An exit taken with a word after it ('portal way'): the exit ignores it.
  local verb = cmd:match("^(%S+) ")
  if verb and c[verb] then return c[verb] end
  -- A verb that leaves you here whatever follows it ('sit chair').
  for _, link in ipairs(verb and m.links and m.links(id) or {}) do
    if link.command == verb and link.kind == "stay" then return id end
  end
  return nil
end

-- The room a timed ride from room `id` ends in (its one 'wait' way), or
-- nil. One only some players get (a prison) is gated and not taken.
local function ride(m, id)
  for _, link in ipairs(m.links and m.links(id) or {}) do
    if link.command == "wait" and link.kind ~= "gated" then return link.to end
  end
end

-- Place names that are not the guild's name with an s.
local GUILD_ALIAS = { morph = "changeling", morphs = "changeling" }

-- The guild place `name` is the hall of, from `halls` (guild -> room), or nil.
function M.guild_of(name, halls)
  name = tostring(name or ""):lower()
  if not halls then return nil end
  local plain = name:gsub("s$", "")
  local plain_es = name:gsub("es$", "")
  for _, g in ipairs({ GUILD_ALIAS[name] or name, name, plain, plain_es }) do
    if halls[g] then return g end
  end
end

-- Where `commands` from room `from` end, or nil when a step cannot be
-- followed on the map. A pause waits out a ride (a ferry, a portal's
-- drift): where the room has a 'wait' way, it is taken. A guild step goes
-- to room `hall` (nil when not known); 'home', which works from anywhere,
-- to room `home`.
function M.replay(m, from, commands, hall, home)
  local at = from
  for k, cmd in ipairs(commands) do
    if cmd == "guild" or cmd == "nofollow guild" then
      if not hall then return nil end
      at = hall
    elseif cmd == "home" then
      if not home then return nil end
      at = home
    elseif not cmd:find("%S") then
      -- A blank step ("(say land/ )" back) sends an empty line: no move.
    elseif cmd == ".pause" then
      at = ride(m, at) or at
    elseif cmd:sub(1, 1) ~= "." then
      local to = step(m, at, cmd, commands[k + 1])
      if not to then return nil end
      at = to
    end
  end
  return at
end

-- Re-pin every place a route from home reaches. `flatten` turns a path
-- string into commands; `halls` (guild -> room) and `my_guild` (the
-- character's) place guild steps. Returns the number of pins changed, or
-- nil when speedwalk has no routes or home is not pinned yet.
function M.run(m, sw, flatten, halls, my_guild)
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
        local g = M.guild_of(r.to, halls) or M.guild_of(my_guild, halls)
        local hall = g and halls[g]
        local at = ok and type(commands) == "table" and M.replay(m, found[place], commands, hall, pins.home)
        -- A room that moves you on by itself (a timed drop) has done so
        -- before the next walk starts; a walk ending in a pause rode already.
        if at and commands[#commands] ~= ".pause" then at = ride(m, at) or at end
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
