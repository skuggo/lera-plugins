-- Mapper Plugin for Lera
-- Tracks rooms via GMCP Room.Info and renders a minimal ASCII map

local M = {}
M.name = "mapper"
M.version = "1.0"
M.priority = 60

--------------------------------------------------------------------------------
-- State
--------------------------------------------------------------------------------

local map = {
  rooms = {},           -- id -> room table
  current_room_id = nil,
  current_layer = "default",
  waypoints = {},       -- name -> room_id
  areas = {},           -- name -> area table (see ensure_area)
  -- from room id -> list of learned links {to, command, kind, boot,
  -- learned_at, fails}; kind is "hidden" (an unlisted direction),
  -- "special" (any other command) or, shipped from the mudlib only,
  -- "conditional" (an exit there only some of the time).
  links = {},
  boot = 1,             -- boot counter, see current_boot
  boot_end = nil,       -- predicted reboot moment of the current boot
  -- Shipped stand-ins learned: real number -> {id = stand-in id, path}
  -- (see bind_standin).
  bound = {},
}

-- A command followed within this many seconds by a room change, with no
-- other command between, teaches a link.
local LEARN_WINDOW = 2
-- Ids from here up are the shipped data's stand-ins (mudmap STANDIN_BASE).
local STANDIN_BASE = 1000000000
-- Two failed walks take a link out of use until it is walked again.
local MAX_FAILS = 2
-- A predicted reboot this much later than the last one is a new boot: a
-- fresh countdown after a reboot.
local BOOT_JUMP = 1800
-- The player's last command, waiting for a room change: {command, at, from,
-- several}. `several` is set when another command came within the window.
local pending = nil
-- The link the last room change taught: {from, to, command, at, new}. A
-- second room change hard on its heels with nothing typed means the
-- command moved you more than once -- an alias, a follow -- so a link it
-- just created is taken back.
local last_learned = nil
local QUICK_SECOND_MOVE = 1.0
-- Moves save the map at most this often (and always on quit), so a crash
-- loses little without writing the whole map on every step.
local SAVE_EVERY = 10
local last_save = nil
-- Moves on whenever the map changes; the atlas caches layouts against it.
-- `generation` moves on for every change, `area_generation[name]` only for
-- changes to that area, so walking one area keeps every other's layout.
local generation = 0
local area_generation = {}
local function changed(area)
  generation = generation + 1
  if area then
    area_generation[area] = (area_generation[area] or 0) + 1
  else
    -- A change of unknown reach moves every area on: each reads `base`,
    -- which is past any value an area had before.
    local base = generation
    area_generation = setmetatable({}, { __index = function() return base end })
  end
end

-- Rooms whose Room.Info names no area are kept together under this name.
local UNGROUPED = "Ungrouped"
-- Area names the game gives rooms that set none ("Unknown" is room.c's
-- default). Every wizard's workroom and castle reports it, so as one area
-- it is a heap of unrelated places. Each connected group of such rooms is
-- its own area instead, "Unknown: <a room's name>"; room.raw_area keeps
-- the name the game gave.
local GENERIC_AREAS = { unknown = true }
local function is_generic(area)
  return type(area) == "string" and GENERIC_AREAS[area:lower()] == true
end
-- Exits you walk through. Only these join rooms of a generic area into one
-- group: a workroom's named exits ("chaos", "smithy", "login") lead across
-- the world and would chain unrelated places together.
local WALK = { ["in"] = true, out = true, enter = true, leave = true, exit = true }
for _, d in ipairs({ "n", "s", "e", "w", "ne", "nw", "se", "sw", "north", "south", "east",
    "west", "northeast", "northwest", "southeast", "southwest" }) do
  WALK[d] = true
  WALK["up" .. d], WALK["down" .. d] = true, true
end
for _, d in ipairs({ "u", "d", "up", "down" }) do WALK[d] = true end
local function walks(dir)
  return WALK[tostring(dir):lower()] == true
end
-- How an area is mapped. fixed: learn and keep. grid: VR areas, strict grid
-- layout. per_boot: rooms change between reboots. dont_map: record nothing.
local MODES = { fixed = true, grid = true, per_boot = true, dont_map = true }
-- An area this big whose every link is one grid step is a VR grid.
local GRID_MIN_ROOMS = 200

-- The area named `name`, created on first sight. `rooms` is derived from the
-- rooms' own `area` and rebuilt on load; `obs` keeps what the mode guess
-- reads: whether the area reported room id 0, and how often a known id came
-- back under another name.
local function ensure_area(name)
  local a = map.areas[name]
  if not a then
    local now = lera.time()
    a = { name = name, rooms = {}, first_seen = now, last_seen = now, mode = "fixed",
      display = nil, notes = nil, submaps = {}, obs = { zero = false, renamed = 0 } }
    map.areas[name] = a
  end
  return a
end

-- Put room `id` in the area its `area` field names, out of any other.
local function file_room(id, room)
  local name = room.area or UNGROUPED
  for other, a in pairs(map.areas) do
    if other ~= name then a.rooms[id] = nil end
  end
  ensure_area(name).rooms[id] = true
end

local command_id = nil
local roominfo_callback_id = nil
local contents_callback_id = nil
local frame_callback_id = nil

-- require("command") is optional: a profile that never required 'commands' has
-- no registry, and the mapping itself still works.
local command
do
  local ok, mod = pcall(require, "command")
  if ok then command = mod end
end

-- Room names matching one of these (case-insensitive plain substring, not a
-- Lua pattern) come from an area that reports no per-room identity -- see
-- process_room's is_ignored check below for why mapping such an area
-- corrupts the rest of the map. Ships with one entry covering the Chaos Sea.
local ignore_patterns = { "of the sea of chaos" }
-- True while the sea tracker places one of its own cells (see sea_step).
local sea_placing = false
-- sea_line(line): a line from the MUD, read for moves that failed in the sea.
local sea_line
-- The area each Sea of Chaos layer is drawn under: "Sea of Chaos: layer 2".
local SEA_AREA_PREFIX = "Sea of Chaos: layer "

--------------------------------------------------------------------------------
-- Direction mappings
--------------------------------------------------------------------------------

-- Only cardinal directions can be mapped on a 2D grid
local cardinal_offsets = {
  n = {0, -1}, s = {0, 1}, e = {1, 0}, w = {-1, 0},
  ne = {1, -1}, nw = {-1, -1}, se = {1, 1}, sw = {-1, 1},
}

-- Normalize long direction names to short form
local dir_short = {
  north = "n", south = "s", east = "e", west = "w",
  northeast = "ne", northwest = "nw", southeast = "se", southwest = "sw",
}

local function normalize_dir(dir)
  return dir_short[dir] or dir
end

-- Check if direction is cardinal (can be mapped on 2D grid)
local function is_cardinal(dir)
  local d = normalize_dir(dir)
  return cardinal_offsets[d] ~= nil
end

-- The opposite of a direction: the room we just walked into tells us which
-- way we came. It writes a connection only in learn_from_move, and only for
-- an exit the room itself lists with no destination (a virtual grid's 0):
-- inventing a reverse edge for an exit that is not there is the bug this
-- design removed.
local dir_reverse = {
  n = "s", s = "n", e = "w", w = "e",
  ne = "sw", sw = "ne", nw = "se", se = "nw",
  u = "d", d = "u",
}

-- Compass order, used only to make the direction search below deterministic
-- when a room has two exits to the same destination. pairs() order is
-- unspecified, so without this a two-exit room could be positioned differently
-- from one run to the next.
local dir_rank = {
  n = 1, ne = 2, e = 3, se = 4, s = 5, sw = 6, w = 7, nw = 8, u = 9, d = 10,
}

local function dir_before(a, b)
  local ra, rb = dir_rank[a], dir_rank[b]
  if ra and rb then return ra < rb end
  if ra then return true end
  if rb then return false end
  return a < b
end

-- The compass-first direction in `connections` that leads to `target`, or nil.
local function direction_to(connections, target)
  local best = nil
  for dir, dest in pairs(connections or {}) do
    if dest == target and (best == nil or dir_before(dir, best)) then
      best = dir
    end
  end
  return best
end

--------------------------------------------------------------------------------
-- Persistence (requires store API - currently in-memory only)
--------------------------------------------------------------------------------

-- Check if store API is available
local has_store = (type(store) == "table" and type(store.get) == "function")

-- The whole map as the plain data the store keeps.
local function build_save_data()
  local saved_links = {}
  for from, list in pairs(map.links) do saved_links[tostring(from)] = list end

  local save_data = {
    version = 2,
    rooms = {},
    areas = {},
    current_layer = map.current_layer,
    waypoints = map.waypoints,
    links = saved_links,
    boot = map.boot,
    boot_end = map.boot_end,
    bound = map.bound,
  }
  -- Area membership is not saved: it is rebuilt from each room's area.
  for name, a in pairs(map.areas) do
    save_data.areas[name] = { name = name, first_seen = a.first_seen, last_seen = a.last_seen,
      mode = a.mode, display = a.display, notes = a.notes, submaps = a.submaps, obs = a.obs,
      hand = a.hand, rating = a.rating, changing = a.changing or nil }
  end

  for id, room in pairs(map.rooms) do
    save_data.rooms[tostring(id)] = {
      id = room.id,
      name = room.name,
      area = room.area,
      exits = room.exits,
      connections = room.connections,
      x = room.x,
      y = room.y,
      layer = room.layer,
      virtual = room.virtual,
      last_seen = room.last_seen,
      raw_area = room.raw_area,
      desc = room.desc,
      desc_at = room.desc_at,
      seen = room.seen,
      note = room.note,
      ways_at = room.ways_at,
      ways_boot = room.ways_boot,
    }
  end

  return save_data
end

local function save_map()
  if not has_store then return end
  store.set(build_save_data())
  store.save()
end

-- A save from before generic areas were split: each connected group of
-- rooms still filed under a generic name becomes its own area, named after
-- its waypoint room if it has one, else its best-connected room (lowest id
-- on a tie). The generic area's own record goes.
local function split_saved_generic()
  local pending, wp_rooms = {}, {}
  for _, id in pairs(map.waypoints or {}) do
    if type(id) == "number" then wp_rooms[id] = true end
  end
  for id, room in pairs(map.rooms) do
    if is_generic(room.area) and not room.raw_area then pending[id] = room.area end
  end
  -- Walking exits both ways between rooms of the same generic name.
  local near = {}
  for id, raw in pairs(pending) do
    for dir, dest in pairs(map.rooms[id].connections or {}) do
      if pending[dest] == raw and walks(dir) then
        near[id] = near[id] or {}
        near[dest] = near[dest] or {}
        table.insert(near[id], dest)
        table.insert(near[dest], id)
      end
    end
  end
  local ids = {}
  for id in pairs(pending) do ids[#ids + 1] = id end
  table.sort(ids)
  local done, raws = {}, {}
  for _, start in ipairs(ids) do
    if not done[start] then
      local raw = pending[start]
      raws[raw] = true
      local group, queue, head = {}, { start }, 1
      done[start] = true
      while queue[head] do
        local id = queue[head]
        head = head + 1
        group[#group + 1] = id
        for _, n in ipairs(near[id] or {}) do
          if not done[n] then done[n] = true; queue[#queue + 1] = n end
        end
      end
      local anchor, best = nil, -1
      for _, id in ipairs(group) do
        local score = (wp_rooms[id] and 1000 or 0) + #(near[id] or {})
        if score > best or (score == best and id < anchor) then anchor, best = id, score end
      end
      local name = raw .. ": " .. map.rooms[anchor].name
      for _, id in ipairs(group) do
        map.rooms[id].area, map.rooms[id].raw_area = name, raw
      end
    end
  end
  for raw in pairs(raws) do map.areas[raw] = nil end
end

-- Groups split from a generic area that only named exits (a workroom's
-- "chaos", "smithy") held together are split again by walking exits: the
-- biggest part keeps the group's name (and its notes and waypoints), each
-- other part is named after its best-connected room.
local function split_chained_generic()
  local by_group = {}
  for id, room in pairs(map.rooms) do
    if room.raw_area and is_generic(room.raw_area) and room.area then
      by_group[room.area] = by_group[room.area] or {}
      by_group[room.area][id] = true
    end
  end
  -- Names given out while splitting go here, not into by_group: adding keys
  -- to the table being walked could skip groups or visit them twice.
  local new_names = {}
  local group_names = {}
  for group_name in pairs(by_group) do group_names[#group_names + 1] = group_name end
  table.sort(group_names)
  for _, group_name in ipairs(group_names) do
    local members = by_group[group_name]
    local near = {}
    for id in pairs(members) do
      for dir, dest in pairs(map.rooms[id].connections or {}) do
        if members[dest] and walks(dir) then
          near[id] = near[id] or {}
          near[dest] = near[dest] or {}
          table.insert(near[id], dest)
          table.insert(near[dest], id)
        end
      end
    end
    local ids = {}
    for id in pairs(members) do ids[#ids + 1] = id end
    table.sort(ids)
    local done, parts = {}, {}
    for _, start in ipairs(ids) do
      if not done[start] then
        local part, queue, head = {}, { start }, 1
        done[start] = true
        while queue[head] do
          local id = queue[head]
          head = head + 1
          part[#part + 1] = id
          for _, n in ipairs(near[id] or {}) do
            if not done[n] then done[n] = true; queue[#queue + 1] = n end
          end
        end
        parts[#parts + 1] = part
      end
    end
    if #parts > 1 then
      table.sort(parts, function(a, b)
        if #a ~= #b then return #a > #b end
        return a[1] < b[1]
      end)
      local raw = map.rooms[parts[1][1]].raw_area
      for i = 2, #parts do
        local anchor, best = nil, -1
        for _, id in ipairs(parts[i]) do
          local score = #(near[id] or {})
          if score > best or (score == best and id < anchor) then anchor, best = id, score end
        end
        local name = raw .. ": " .. map.rooms[anchor].name
        local n = 1
        while map.areas[name] or by_group[name] or new_names[name] do
          n = n + 1
          name = raw .. ": " .. map.rooms[anchor].name .. " " .. n
        end
        for _, id in ipairs(parts[i]) do map.rooms[id].area = name end
        new_names[name] = true
      end
    end
  end
end

local load_from
-- The shipped map layer (atlas_mudmap), once set_shipped gives one.
local shipped = nil
local apply_bindings
local function load_map()
  if not has_store then return end
  store.load()
  local data = store.get()
  if not data then return end
  load_from(data)
end

-- Rebuild the map from saved data (the store's, an undo copy, a backup).
load_from = function(data)
  generation = generation + 1

  map.rooms = {}
  if data.rooms then
    for id_str, room in pairs(data.rooms) do
      local id = tonumber(id_str) or tonumber(room.id)
      if id then
        map.rooms[id] = {
          id = id,
          name = room.name or "Unknown",
          area = room.area,
          exits = room.exits or {},
          connections = room.connections or {},
          x = room.x or 0,
          y = room.y or 0,
          layer = room.layer or "default",
          virtual = room.virtual or false,
          last_seen = room.last_seen or 0,
          raw_area = type(room.raw_area) == "string" and room.raw_area or nil,
          desc = type(room.desc) == "string" and room.desc or nil,
          desc_at = tonumber(room.desc_at),
          seen = type(room.seen) == "table" and room.seen or nil,
          note = type(room.note) == "string" and room.note or nil,
          -- When (and in which boot) a changing room's ways were seen.
          ways_at = tonumber(room.ways_at),
          ways_boot = tonumber(room.ways_boot),
        }
      end
    end
  end

  map.current_layer = data.current_layer or "default"
  map.waypoints = data.waypoints or {}
  map.boot, map.boot_end = data.boot or 1, data.boot_end
  map.bound = {}
  for real, b in pairs(type(data.bound) == "table" and data.bound or {}) do
    if tonumber(real) and type(b) == "table" and tonumber(b.id) then
      map.bound[tonumber(real)] = { id = tonumber(b.id), path = b.path }
    end
  end
  map.links = {}
  for from, list in pairs(type(data.links) == "table" and data.links or {}) do
    local id = tonumber(from)
    if id and type(list) == "table" then map.links[id] = list end
  end

  -- Version 2 saves carry area settings; a version 1 save has none and gets
  -- its areas from the names its rooms carry, below.
  map.areas = {}
  if data.version == 2 and type(data.areas) == "table" then
    for name, a in pairs(data.areas) do
      local area = ensure_area(name)
      area.first_seen = a.first_seen or area.first_seen
      area.last_seen = a.last_seen or area.last_seen
      area.mode = MODES[a.mode] and a.mode or "fixed"
      area.display, area.notes = a.display, a.notes
      area.rating = type(a.rating) == "table" and a.rating or nil
      area.submaps = a.submaps or {}
      -- The atlas's hand edits: room id -> submap name ("" = main map).
      area.hand = type(a.hand) == "table" and a.hand or nil
      -- Seen to change its layout (a visit's exits differed from the map's).
      area.changing = a.changing == true or nil
      area.obs = { zero = a.obs and a.obs.zero or false, renamed = a.obs and a.obs.renamed or 0 }
    end
  end

  -- Repair a map saved before unmappable areas were refused: drop any node whose
  -- name matches an ignore pattern, then drop every edge that pointed at one of
  -- them, plus any self-referential edge. A dangling edge is worse than a
  -- missing one -- pathfinding would target a node that no longer exists.
  local removed = {}
  for id, room in pairs(map.rooms) do
    if M.is_ignored(room.name) then
      map.rooms[id] = nil
      removed[id] = true
    end
  end
  for id, room in pairs(map.rooms) do
    for dir, dest in pairs(room.connections) do
      if dest == id or removed[dest] then
        room.connections[dir] = nil
      end
    end
  end

  -- A sea's layers are only ever this run's: their rooms went with the
  -- purge above, and the empty areas go too.
  for name in pairs(map.areas) do
    if name:sub(1, #SEA_AREA_PREFIX) == SEA_AREA_PREFIX then map.areas[name] = nil end
  end

  split_saved_generic()
  split_chained_generic()

  -- Group rooms into areas. An area a v1 save never stored spans the visits
  -- of its rooms.
  -- A blank area name (older saves kept it) is no area.
  for name in pairs(map.areas) do
    if not name:find("%S") then map.areas[name] = nil end
  end
  local fresh = {}
  for name in pairs(map.areas) do fresh[name] = false end
  for id, room in pairs(map.rooms) do
    if type(room.area) == "string" and not room.area:find("%S") then room.area = nil end
    local name = room.area or UNGROUPED
    if fresh[name] == nil then
      fresh[name] = true
      local a = ensure_area(name)
      a.first_seen, a.last_seen = room.last_seen, room.last_seen
    end
    local a = ensure_area(name)
    a.rooms[id] = true
    if fresh[name] then
      a.first_seen = math.min(a.first_seen, room.last_seen)
      a.last_seen = math.max(a.last_seen, room.last_seen)
    end
  end
  if shipped and shipped.bind then apply_bindings() end
end

--------------------------------------------------------------------------------
-- Room Processing (fed by roominfo's GMCP Room.Info snapshot)
--------------------------------------------------------------------------------

--------------------------------------------------------------------------------
-- Boots and learned links
--------------------------------------------------------------------------------

local learn_from_move
local bind_standin
local walked_exit
local text_on_room

-- The current boot number. mudstatus counts down to the next reboot; the
-- moment it predicts stays put within one boot, so a moment much later than
-- the saved one means the mud rebooted and the countdown started again.
-- Without mudstatus the boot never moves.
local function current_boot()
  local ms = plugin.get("mudstatus")
  local left = ms and ms.reboot_left and ms.reboot_left()
  if type(left) ~= "number" then return map.boot end
  local predicted = lera.time() + left
  if not map.boot_end then
    map.boot_end = predicted
  elseif predicted > map.boot_end + BOOT_JUMP then
    map.boot = map.boot + 1
    map.boot_end = predicted
  end
  return map.boot
end

-- Commands that are directions: an unlisted one is a hidden exit.
local DIRECTIONS = {
  n = true, s = true, e = true, w = true, ne = true, nw = true, se = true, sw = true,
  u = true, d = true, up = true, down = true, ["in"] = true, out = true,
}

local function is_listed(room, command)
  local short = normalize_dir(command)
  if short == "up" then short = "u" elseif short == "down" then short = "d" end
  for _, dir in ipairs(room.exits or {}) do
    if dir == short or dir == command then return true end
  end
  return false
end

-- Exits the game named a destination for on the room's last visit: a walk
-- never overrides those. Not saved; a visit refills it.
local named_exits = {}

-- Rooms whose exits on a visit this session differed from the map's:
-- id -> {area, what, at}. Not saved; a reset clears them. The area is
-- flagged changing (saved), so "reset all changing areas" finds it.
local mismatches = {}

-- The shipped map's room `id` (atlas_mudmap), once set_shipped gives one.
local shipped_room_of = function() return nil end

-- The area the shipped map files room `id` under, for a room the game calls
-- "Unknown": nil when it has none, or only a generic one itself.
local function shipped_area_of(id)
  local s = shipped_room_of(tonumber(id))
  local name = s and s.area
  if type(name) ~= "string" or is_generic(name) then return nil end
  return name
end
-- The shipped map's rooms matching a search (atlas_mudmap search), once set.
local shipped_search = function() return {} end

local function note_mismatch(id, area, what)
  area = area or UNGROUPED
  mismatches[id] = { area = area, what = what, at = lera.time() }
  ensure_area(area).changing = true
end

-- The exits a visit names (`destinations`) that lead somewhere else than
-- the map held (`old_conn`), as "n leads elsewhere"; nil when none do. An
-- exit coming or going (a door, a puzzle) is no changed layout: only a
-- known exit to a different room is.
local function exits_differ(old_conn, destinations)
  local parts = {}
  for dir, dest in pairs(destinations or {}) do
    local d = normalize_dir(dir)
    local was = old_conn and old_conn[d]
    if dest and dest > 0 and was and was > 0 and was ~= dest then
      parts[#parts + 1] = d .. " leads elsewhere"
    end
  end
  table.sort(parts)
  return #parts > 0 and table.concat(parts, "; ") or nil
end

-- You walked listed exit `command` from `room` (id `from`) into `to`. A
-- virtual grid sends such exits with destination 0, so the walk is the
-- only way to learn where they lead: record it, unless the game named a
-- destination. The room reached gets the way back when it lists the
-- opposite exit with no destination of its own.
-- Whether room `rid`'s exits change by themselves (the shipped map says so:
-- the Hell cubes' words are shuffled every week).
local ways_checked = {}   -- walked room id -> true once shuffled_ways ran

local function changing_room(rid)
  local s = shipped_room_of(rid)
  return s and s.changing or false
end

-- Such a room keeps the shipped map's ways: where its exits lead never
-- changes, only what they are called, and a visit learns only the exits
-- whose neighbour is loaded (a cube room walked through would be left a
-- dead end). A walked way to a room the shipped map also leads to is
-- dropped (an older week's word). True when room `rid` is one.
local function shuffled_ways(room, rid)
  local s = shipped_room_of(rid)
  if not (room and s and s.changing) then return false end
  local dests = {}
  for _, d in pairs(s.connections or {}) do dests[d] = true end
  local conn = {}
  for k, d in pairs(room.connections or {}) do
    if not dests[d] then conn[k] = d end
  end
  for k, d in pairs(s.connections or {}) do conn[k] = d end
  room.connections = conn
  return true
end

walked_exit = function(room, from, to, command)
  if shuffled_ways(room, from) then return end
  local dir = normalize_dir(command)
  if dir == "up" then dir = "u" elseif dir == "down" then dir = "d" end
  local named = named_exits[from] or {}
  if not named[dir] and room.connections[dir] ~= to then
    -- It led somewhere else last time: the layout has changed.
    local was = room.connections[dir]
    if was and was > 0 then note_mismatch(from, room.area, dir .. " leads elsewhere") end
    room.connections[dir] = to
    changed()
  end
  local back = dir_reverse[dir]
  local there = map.rooms[to]
  local there_named = named_exits[to] or {}
  if back and there and is_listed(there, back) and not there_named[back]
      and not there.connections[back] then
    there.connections[back] = from
    changed()
  end
end

-- Record (or refresh) the link from -> to by `command`. Walking a link
-- again clears its failures.
local function add_link(from, to, command, kind)
  local list = map.links[from] or {}
  map.links[from] = list
  for _, link in ipairs(list) do
    if link.to == to and link.command == command then
      link.kind, link.boot, link.learned_at, link.fails = kind, current_boot(), lera.time(), 0
      return false
    end
  end
  list[#list + 1] = { to = to, command = command, kind = kind, boot = current_boot(),
    learned_at = lera.time(), fails = 0 }
  changed()
  return true
end

-- Take back the link just learned when it was new.
local function retract(l)
  local list = map.links[l.from]
  if not (l.new and list) then return end
  for i = #list, 1, -1 do
    if list[i].to == l.to and list[i].command == l.command then table.remove(list, i) end
  end
  if #list == 0 then map.links[l.from] = nil end
  changed()
end

-- A room change from `from` to `to`: learn a link when the player's own
-- command, alone and within the window, led here by no listed exit.
-- Teleports, deaths, summons and follows come with no such command.
learn_from_move = function(from, to)
  local l = last_learned
  last_learned = nil
  if l and lera.time() - l.at <= QUICK_SECOND_MOVE then retract(l) end
  local p = pending
  pending = nil
  if not p or p.several or not from or from == to or p.from ~= from then return end
  if lera.time() - p.at > LEARN_WINDOW then return end
  local room = map.rooms[from]
  if not room then return end
  if is_listed(room, p.command) then
    walked_exit(room, from, to, p.command)
    return
  end
  -- A listed exit that leads there explains the move (a map walk, a
  -- speedwalk step) better than whatever was typed just before.
  for _, dest in pairs(room.connections or {}) do
    if dest == to then return end
  end
  -- Into a room whose way in is a moving Chaos object: last boot's spot.
  if not M.keeps_link(from, to) then return end
  local kind = DIRECTIONS[normalize_dir(p.command)] and "hidden" or "special"
  local new = add_link(from, to, p.command, kind)
  last_learned = { from = from, to = to, command = p.command, at = lera.time(), new = new }
end

-- What a layout reads of a room, as text to compare.
local function room_signature(room)
  local parts = { tostring(room.name), tostring(room.area), tostring(room.x), tostring(room.y),
    tostring(room.layer), tostring(room.virtual) }
  local dirs = {}
  for dir in pairs(room.connections or {}) do dirs[#dirs + 1] = dir end
  table.sort(dirs)
  for _, dir in ipairs(dirs) do parts[#parts + 1] = dir .. "=" .. tostring(room.connections[dir]) end
  local exits = {}
  for _, e in ipairs(room.exits or {}) do exits[#exits + 1] = e end
  table.sort(exits)
  parts[#parts + 1] = table.concat(exits, ",")
  return table.concat(parts, "|")
end

-- Core room processing logic - called when we detect a room change
-- The area a room the game files under generic area `raw` belongs to: the
-- one it already has, else the group of the room you came from or of a
-- known neighbour in the same generic area, else a new group named after it.
local function split_area(rid, name, raw, destinations)
  local known = map.rooms[rid]
  if known and known.raw_area == raw and known.area then return known.area end
  -- The room you came from counts only through an exit between the two
  -- (either way) or a learned link: a teleport or a summon joins nothing.
  local prev = map.current_room_id and map.rooms[map.current_room_id]
  local joined = false
  if prev then
    for dir, dest in pairs(prev.connections or {}) do
      if dest == rid and walks(dir) then joined = true end
    end
    for dir, dest in pairs(destinations or {}) do
      if dest == prev.id and walks(dir) then joined = true end
    end
    -- A named exit the room lists ("chaos", "smithy" in a workroom) leads
    -- across the world: typed or learned, it joins nothing. A hidden way
    -- ("pull lever") the room does not list does.
    local listed = {}
    for _, e in ipairs(prev.exits or {}) do listed[tostring(e):lower()] = true end
    local function hidden_way(command)
      local c = tostring(command or ""):lower()
      return walks(c) or not listed[c]
    end
    for _, l in ipairs(map.links[prev.id] or {}) do
      if l.to == rid and hidden_way(l.command) then joined = true end
    end
    -- A command you just typed moved you: a hidden way, not learned yet.
    if pending and not pending.several and pending.from == prev.id
        and lera.time() - pending.at <= LEARN_WINDOW and hidden_way(pending.command) then
      joined = true
    end
  end
  if joined and prev.raw_area == raw and prev.area then return prev.area end
  local dests = {}
  for dir, dest in pairs(destinations or {}) do
    if walks(dir) then dests[#dests + 1] = dest end
  end
  table.sort(dests)
  for _, dest in ipairs(dests) do
    local n = map.rooms[dest]
    if n and n.raw_area == raw and n.area then return n.area end
  end
  return raw .. ": " .. name
end

-- How long what you walk in a changing room holds, by the shipped map's
-- kind for it: "visit" until you next come in (a sea made per run),
-- "boot" until the next reboot, "reset" an hour (the room re-rolls its
-- ways at reset), "time" ten minutes (a timer re-links them). The game
-- leaves an area be while someone is in it, so nothing ages while you
-- are: only as you come in from elsewhere.
local STALE_AFTER = { reset = 3600, time = 600 }

-- Whether ways seen at `at` in boot `seen_boot` are stale for `kind`.
local function stale(kind, at, seen_boot, now, boot)
  if kind == "visit" then return true end
  if kind == "boot" then return seen_boot ~= nil and seen_boot ~= boot end
  local span = STALE_AFTER[kind]
  return span ~= nil and at ~= nil and at > 0 and now - at > span
end

-- Forget walked rooms `ids` (a set) of area `a`: the rooms, their links,
-- links and waypoints into them and their mismatches.
local function forget_rooms(a, ids)
  for id in pairs(ids) do
    map.rooms[id] = nil
    map.links[id] = nil
    mismatches[id] = nil
    a.rooms[id] = nil
    if map.current_room_id == id then map.current_room_id = nil end
  end
  for from, list in pairs(map.links) do
    local kept = {}
    for _, link in ipairs(list) do
      if not ids[link.to] then kept[#kept + 1] = link end
    end
    map.links[from] = #kept > 0 and kept or nil
  end
  for wp, rid in pairs(map.waypoints) do
    if ids[rid] then map.waypoints[wp] = nil end
  end
end

-- How walked room `id` of area `name` changes: the shipped room's kind; a
-- room the shipped map lacks in a "visit" area (a new run's sea) changes
-- with every visit. nil: it stays (an area only you have seen change keeps
-- its walked map; its mismatches are listed for a reset by hand).
local function room_change(id, name)
  local s = shipped_room_of(id)
  if s then return s.changes end
  local ak = shipped and shipped.area_changes and shipped.area_changes(name)
  return ak == "visit" and "visit" or nil
end

-- Area `a` (`name`) starts afresh where it changes: each changing room
-- that is stale (`all`: every changing room) goes back to its shipped
-- ways, or is forgotten when the shipped map has none.
local function refresh_changing(a, name, all)
  local now, boot = lera.time(), current_boot()
  local gone = {}
  for id in pairs(a.rooms) do
    local room = map.rooms[id]
    local kind = room and room_change(id, name)
    if kind and (all or stale(kind, room.ways_at, room.ways_boot, now, boot)) then
      local s = shipped_room_of(id)
      if s and kind ~= "visit" then
        local conn = {}
        for k, d in pairs(s.connections or {}) do conn[k] = d end
        room.connections = conn
        room.ways_at, room.ways_boot = nil, nil
        map.links[id] = nil
      else
        gone[id] = true
      end
    end
  end
  if next(gone) then forget_rooms(a, gone) end
  changed(name)
end

local function process_room(rid, name, exits, destinations, area)
  if not rid or rid == 0 then return end
  -- Room.Info with a blank area names no area.
  if type(area) == "string" and not area:find("%S") then area = nil end

  -- An area that reports no per-room identity cannot be mapped, and mapping it
  -- corrupts the map of everywhere else. Refuse the room, and also drop the
  -- positioning anchor: leaving current_room_id pointing into an unmappable
  -- area is what makes the first real room entered on the way out position
  -- itself relative to a node that is not a room.
  if M.is_ignored(name) and not sea_placing then
    map.current_room_id = nil
    return
  end

  name = name or "Unknown"
  -- Strip exits from name if present: "Room Name (exits)" -> "Room Name"
  name = name:gsub("%s*%([^)]*%)%s*$", "")
  -- Collapse multiple spaces into single space and trim
  name = name:gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")

  -- A generic area name ("Unknown") becomes the area the shipped map gives
  -- the room (the Pinnacle's science entrance is Foundation), else the
  -- room's own group.
  local raw_area = is_generic(area) and area or nil
  if raw_area then
    local shipped_name = shipped_area_of(rid)
    if shipped_name then
      area, raw_area = shipped_name, nil
    else
      area = split_area(rid, name, raw_area, destinations)
    end
  end

  bind_standin(rid, name)

  -- The room's area decides whether it is recorded at all. Room.Info that
  -- names no area keeps the area an earlier visit learned.
  local known = map.rooms[rid]
  local area_name = area or (known and known.area) or UNGROUPED
  local a = ensure_area(area_name)
  a.last_seen = lera.time()
  if a.mode == "dont_map" then
    map.current_room_id = nil
    return
  end
  -- A changing area: aged as you come in from elsewhere, and started
  -- afresh where it no longer matches what you walked (a new sea, a maze
  -- re-rolled): a room under another name, or a known exit leading
  -- somewhere else.
  if M.is_changing(area_name) then
    local prev = map.current_room_id and map.rooms[map.current_room_id]
    -- Coming in: from another area, or from a fixed room into a room made
    -- per run (the Sea of Chaos dock's 'enter' starts a new sea).
    local into_run = prev and room_change(rid, area_name) == "visit"
      and room_change(prev.id, area_name) ~= "visit"
    if not prev or (prev.area or UNGROUPED) ~= area_name or into_run then
      refresh_changing(a, area_name, false)
      known = map.rooms[rid]
    end
    if known and room_change(rid, area_name) then
      local held = {}
      for d, to in pairs(known.connections or {}) do held[normalize_dir(d)] = to end
      if known.name ~= name or exits_differ(held, destinations) then
        refresh_changing(a, area_name, true)
        known = map.rooms[rid]
      end
    end
  end
  -- A known id under a new name means the area's rooms change: a hint for
  -- the mode guess, nothing more.
  if known and known.name ~= name and (known.area or UNGROUPED) == area_name then
    a.obs.renamed = a.obs.renamed + 1
  end

  -- Get or create room
  local room = map.rooms[rid]
  local is_new_room = (room == nil)
  local known_sig = room and { text = room_signature(room), area = room.area or UNGROUPED }

  if not room then
    room = {
      id = rid,
      name = name,
      area = area,
      exits = {},
      connections = {},
      x = 0,
      y = 0,
      layer = map.current_layer,
      virtual = false,
      last_seen = lera.time(),
      raw_area = raw_area,
    }
    map.rooms[rid] = room
  else
    room.name = name
    if area then room.area = area end
    if area then room.raw_area = raw_area end
    room.last_seen = lera.time()
  end

  -- What the map held for this room before this visit: your walked room,
  -- else the shipped one (unless the shipped data says its exits change).
  local before = not is_new_room and room or nil
  if not before then
    local s = shipped_room_of(rid)
    if s and not s.changing then before = s end
  end
  local old_conn = nil
  if before then
    old_conn = {}
    for d, to in pairs(before.connections or {}) do old_conn[normalize_dir(d)] = to end
  end

  -- Exits and their destinations come straight from Room.Info: there is nothing
  -- to learn by walking, so no mapping mode and no pending move.
  local exit_set = {}
  room.exits = {}
  for _, dir in ipairs(exits or {}) do
    local short = normalize_dir(dir)
    exit_set[short] = true
    table.insert(room.exits, short)
  end
  if before and not changing_room(rid) then
    local what = exits_differ(old_conn, destinations)
    if what then note_mismatch(rid, area_name, what) end
  end

  -- Rebuild connections from the snapshot, but delete only what the snapshot
  -- actually contradicts. A destination of 0 means "this exit exists, but the
  -- server could not resolve where it goes right now" -- find_object does not
  -- load an idle room -- so an exit that is still an exit keeps whatever
  -- destination an earlier visit learned. Dropping it would push the graph
  -- towards backward-only edges, which is the one direction mapview's
  -- correlation cannot follow. A direction that has left the exit set entirely
  -- is gone for real, which is what still sheds the invented reverse edges an
  -- older map carries: an invented direction was never an exit.
  local kept = {}
  for dir, dest in pairs(room.connections) do
    if exit_set[dir] then kept[dir] = dest end
  end
  -- An exit with no destination known yet takes the shipped map's:
  -- entered by a portal or a goto, every neighbour is idle and comes
  -- through as 0, and the room would sit on the map linked to nothing.
  -- A room whose words shuffle takes them only while it knows none: the
  -- room file's words would sit beside this week's as twins.
  local shipped_here = shipped_room_of(rid)
  local fill = shipped_here
  for dir, dest in pairs(fill and shipped_here.connections or {}) do
    local d = normalize_dir(dir)
    if exit_set[d] and kept[d] == nil then kept[d] = dest end
  end
  room.connections = kept

  local named = {}
  named_exits[rid] = named
  for dir, dest in pairs(destinations or {}) do
    -- A destination of 0 means the server reported the exit but no usable id.
    -- Recording it would point pathfinding at a room that does not exist. A
    -- destination equal to this room's OWN id is equally useless -- a
    -- self-referential edge cannot move you anywhere -- and it is the signature
    -- of an area whose rooms all share one id.
    if dest and dest > 0 and dest ~= rid then
      room.connections[normalize_dir(dir)] = dest
      named[normalize_dir(dir)] = true
    end
  end
  shuffled_ways(room, rid)

  learn_from_move(map.current_room_id, rid)
  text_on_room(rid)

  -- Position the room on first sight, relative to where we came from.
  local previous_id = map.current_room_id
  if is_new_room and previous_id and previous_id ~= rid then
    local prev = map.rooms[previous_id]
    if prev then
      -- First ask the room we came from where it thought this exit led. That
      -- answer is systematically missing on first discovery: the mudlib resolves
      -- a destination with find_object, which does not load an object, and an
      -- idle room destructs itself -- so a quiet area reports 0 for the room
      -- ahead exactly when it is new to us, and a 0 is never recorded as a
      -- connection.
      local dir = direction_to(prev.connections, rid)
      if not dir then
        -- Fall back to the back-edge in the room we just entered. Its snapshot
        -- was built while the previous room was certainly loaded, so the
        -- destination pointing back at it is reliably present. Inverting it
        -- yields the direction travelled -- a direction only; no connection is
        -- written from it.
        local back = direction_to(room.connections, previous_id)
        if back then dir = dir_reverse[back] end
      end
      if dir and is_cardinal(dir) and not room.virtual then
        local offset = cardinal_offsets[dir]
        room.x = prev.x + offset[1]
        room.y = prev.y + offset[2]
        room.layer = prev.layer
      elseif dir then
        room.layer = prev.layer .. "_" .. dir
        room.x = 0
        room.y = 0
        map.current_layer = room.layer
      end
    end
  end

  local old_area = known_sig and known_sig.area
  file_room(rid, room)
  map.current_room_id = rid
  -- Only a room that is new or looks different changes the map: walking
  -- known rooms keeps every cached layout.
  local sig = room_signature(room)
  if not known_sig or known_sig.text ~= sig then
    changed(old_area or room.area or UNGROUPED)
    changed(room.area or UNGROUPED)
    -- A neighbour in another area draws this room as its way across.
    for _, dest in pairs(room.connections) do
      local n = map.rooms[dest]
      if n and (n.area or UNGROUPED) ~= (room.area or UNGROUPED) then
        changed(n.area or UNGROUPED)
      end
    end
  end
  local now = lera.time()
  -- What this visit saw of a changing room's ways, and when (age_changing).
  local sr = shipped_room_of(rid)
  if sr and sr.changes then
    room.ways_at, room.ways_boot = now, current_boot()
  end
  last_save = last_save or now
  if now - last_save >= SAVE_EVERY then
    last_save = now
    save_map()
  end

  if room.layer then
    map.current_layer = room.layer
  end
end

--------------------------------------------------------------------------------
-- Room text: descriptions read from the game's output, monsters seen, notes
--------------------------------------------------------------------------------

-- Room.Info carries no description, so it is read from the text: the game
-- prints a room as its little exit map (brief 0 or 1), the description and
-- what lies in it, then the exits line ("    There are two obvious exits:
-- s, ne" or "    No obvious exits."). Lines are kept from the last command
-- or room change; the exits line closes them as the description of the
-- room you stand in. When a move's text comes before its Room.Info, it
-- waits TEXT_WAIT seconds for the room that follows. Brief mode prints no
-- description: the one already known stays.
local text_lines = {}
local TEXT_MAX_LINES = 60
local text_fresh = false     -- a room change or a look since the last command
local text_pending = nil     -- {lines, at}: closed before its Room.Info came
local TEXT_WAIT = 2
local DESC_MAX = 2000
-- Monsters kept per room, newest kept when there are more.
local SEEN_MAX = 12
local LOOKS = { l = true, look = true, ["look here"] = true, ["l here"] = true }

-- `line` without colour or other escape codes.
local function plain(line)
  return (line:gsub("\27%][^\7\27]*\7", ""):gsub("\27%][^\27]*\27\\", "")
    :gsub("\27%[[0-9;?]*[ -/]*[@-~]", ""):gsub("\27.", ""):gsub("\r", ""))
end

local function is_exits_line(p)
  return p:find("^%s*There %a+ %a+ obvious exits?:") ~= nil
    or p:find("^%s*No obvious exits%.") ~= nil
end

-- The description in `lines` for `room`: the exit map (no word in it), a
-- wizard's file line ("... [2523]"), the room's name and prompts left out,
-- the rest one paragraph. nil when nothing is left (brief mode).
local function description_of(lines, room)
  local out = {}
  for _, p in ipairs(lines) do
    local t = p:gsub("^%s+", ""):gsub("%s+$", "")
    if t ~= "" and t:find("%a%a%a") and t ~= room.name and not t:find("%[%d+%]$")
        and not t:find("^>") then
      out[#out + 1] = t
    end
  end
  if #out == 0 then return nil end
  local d = table.concat(out, " "):gsub("%s+", " ")
  return d:sub(1, DESC_MAX)
end

local function set_description(id, lines)
  local room = map.rooms[id]
  if not room then return end
  local d = description_of(lines, room)
  if not d then return end
  room.desc, room.desc_at = d, lera.time()
end

-- A room change: a text that came first is this room's; lines from before
-- the move are not.
text_on_room = function(rid)
  if text_pending and lera.time() - text_pending.at <= TEXT_WAIT then
    set_description(rid, text_pending.lines)
  end
  text_pending = nil
  text_lines = {}
  text_fresh = true
end

-- Lera calls this for every line from the MUD; it is only read, and always
-- comes back unchanged.
function M.on_line(line)
  if type(line) ~= "string" then return line end
  local p = plain(line)
  sea_line(p)
  if is_exits_line(p) then
    local lines = text_lines
    text_lines = {}
    if text_fresh and map.current_room_id then
      set_description(map.current_room_id, lines)
    else
      text_pending = { lines = lines, at = lera.time() }
    end
    text_fresh = false
  else
    text_lines[#text_lines + 1] = p
    if #text_lines > TEXT_MAX_LINES then table.remove(text_lines, 1) end
  end
  return line
end

-- A command: what follows is its answer, not the room's text, unless it is
-- a look.
local function text_on_input(command)
  text_lines = {}
  text_pending = nil
  text_fresh = LOOKS[command] == true
end

--------------------------------------------------------------------------------
-- The Sea of Chaos, by dead reckoning
--------------------------------------------------------------------------------
-- Every room of the sea reports one shared number (explorer_d cuts a virtual
-- room's path at its ':'), so the sea cannot be mapped by number. It is a
-- grid, though: each move's direction says where you are. Each run is drawn
-- afresh on cells of its own (ids from SEA_BASE up, never a game number),
-- one area per layer, and nothing of it is kept: load_map purges it.
-- Room.Info is skipped when two sea rooms look alike, so moves are counted
-- on Room.Contents, which the game marks on every room entry.
local SEA_BASE = 9e12
local sea_offsets = {
  n = { 0, -1, 0 }, s = { 0, 1, 0 }, e = { 1, 0, 0 }, w = { -1, 0, 0 },
  ne = { 1, -1, 0 }, nw = { -1, -1, 0 }, se = { 1, 1, 0 }, sw = { -1, 1, 0 },
  u = { 0, 0, 1 }, d = { 0, 0, -1 }, up = { 0, 0, 1 }, down = { 0, 0, -1 },
}
local sea = nil        -- { layer, pos = {x, y, z}, cell, exits, fresh }
local sea_moves = {}   -- { d, at }: direction commands sent since the last sea room
-- A queued direction older than this moved you nowhere (blocked, refused).
local SEA_MOVE_TTL = 10

local function sea_dir(c)
  local d = normalize_dir(c)
  if d == "up" then d = "u" elseif d == "down" then d = "d" end
  return d
end

local SEA_NUMBERS = { one = 1, two = 2, three = 3, four = 4, five = 5, six = 6,
  seven = 7, eight = 8, nine = 9, ten = 10, eleven = 11, twelve = 12, thirteen = 13,
  fourteen = 14, fifteen = 15, sixteen = 16, seventeen = 17, eighteen = 18,
  nineteen = 19, twenty = 20 }

-- The layer a sea room's name gives ("Layer four of the Sea of Chaos": 4),
-- 0 for a sea room that names none, nil for a room outside the sea.
local function sea_layer_of(name)
  if not M.is_ignored(name) then return nil end
  local word = tostring(name):lower():match("layer%s+(%w+)")
  return word and (tonumber(word) or SEA_NUMBERS[word]) or 0
end

-- The last few things the sea tracker did, for '/map sea'.
local sea_trace = {}
local function sea_log(text)
  sea_trace[#sea_trace + 1] = os.date("%H:%M:%S") .. " " .. text
  if #sea_trace > 30 then table.remove(sea_trace, 1) end
end

local function sea_id(layer, x, y, z)
  return SEA_BASE + layer * 1e8 + (z + 50) * 1e6 + (y + 500) * 1e3 + (x + 500)
end

-- Note a sent command that may move you in the sea.
local function sea_note(c)
  local d, named = sea_dir(c), c == "portal"
  for _, e in ipairs(sea and sea.exits or {}) do
    if e == c then named = true end
  end
  if sea_offsets[d] or named then
    sea_moves[#sea_moves + 1] = { d = d, at = lera.time() }
    if #sea_moves > 40 then table.remove(sea_moves, 1) end
  end
end

-- Drop the rooms of one layer's area, or of every layer when `layer` is nil.
local function sea_clear(layer)
  for name, a in pairs(map.areas) do
    if name:sub(1, #SEA_AREA_PREFIX) == SEA_AREA_PREFIX
        and (layer == nil or name == SEA_AREA_PREFIX .. layer) then
      local ids = {}
      for id in pairs(a.rooms or {}) do ids[id] = true end
      if next(ids) then forget_rooms(a, ids) end
    end
  end
end

-- The move just made: the oldest queued one sent in the last few seconds.
-- Exit lists are not trusted to judge it: Room.Info can come after the
-- entry, or not at all for a lookalike room. Moves that failed are taken
-- off the queue by sea_line, or age out.
local function sea_walked()
  local now = lera.time()
  while #sea_moves > 0 do
    local m = table.remove(sea_moves, 1)
    if now - m.at <= SEA_MOVE_TTL then return m.d end
  end
end

-- Put you on the cell at sea.pos and record it, with an exit to each
-- neighbouring cell (drawn unvisited until walked).
local function sea_place(name, exits)
  local p, layer = sea.pos, sea.layer
  local id = sea_id(layer, p[1], p[2], p[3])
  local dests = {}
  for _, d in ipairs(exits) do
    local o = sea_offsets[sea_dir(d)]
    if o then dests[d] = sea_id(layer, p[1] + o[1], p[2] + o[2], p[3] + o[3]) end
  end
  sea_placing = true
  local ok, err = pcall(process_room, id, name, exits, dests, SEA_AREA_PREFIX .. layer)
  sea_placing = false
  if not ok then error(err, 0) end
  sea.cell, sea.exits = id, exits
end

-- Lines that answer a move that did not happen: a sea monster blocking
-- the exit (the oldest move queued), or a command the game refused (the
-- oldest one that is no exit here: a real exit never answers "What?").
local SEA_BLOCKED = { "blocks your way", "can't go that way", "cannot go that way" }
local SEA_REFUSED = "^What ?%?"

-- Whether `d` is a way out of the cell you stand on: a compass step, a
-- portal, or one of its named exits.
local function sea_way(d)
  if sea_offsets[d] or d == "portal" then return true end
  for _, e in ipairs(sea and sea.exits or {}) do
    if e == d then return true end
  end
  return false
end

-- The last "<name> leaves <way>." seen where you stand: { d, at }. A
-- follower sends nothing; the game moves them the way the leader went,
-- right after this line.
local sea_left = nil

sea_line = function(p)
  if not (sea and map.current_room_id == sea.cell) then return end
  local who, way = p:match("^(.-) leaves (%a+)%.$")
  if who and sea_way(sea_dir(way:lower())) then
    sea_left = { d = sea_dir(way:lower()), at = lera.time() }
    return
  end
  if #sea_moves == 0 then return end
  for _, pat in ipairs(SEA_BLOCKED) do
    if p:find(pat) then
      local m = table.remove(sea_moves, 1)
      sea_log("dropped " .. m.d .. ": " .. p)
      return
    end
  end
  if p:find(SEA_REFUSED) then
    local here = {}
    for _, e in ipairs(sea.exits or {}) do here[sea_dir(e)] = true end
    for i, m in ipairs(sea_moves) do
      if not here[m.d] then
        table.remove(sea_moves, i)
        sea_log("dropped " .. m.d .. ": no exit here")
        return
      end
    end
  end
end

-- A new run where you stand: from the dock, or loaded in the sea. The room
-- you came from is no room of this sea; never link to it.
local function sea_start(name, exits, fresh)
  sea_clear(nil)
  sea = { layer = sea_layer_of(name), pos = { 0, 0, 0 }, fresh = fresh }
  sea_moves = {}
  map.current_room_id = nil
  sea_log("new run on layer " .. sea.layer)
  sea_place(name, exits)
end

-- Every room entry in the sea (`start`: the mapper just loaded there).
local function sea_step(name, exits, start)
  local layer = sea_layer_of(name)
  if start or not (sea and map.current_room_id == sea.cell) then
    return sea_start(name, exits)
  end
  local d = sea_walked()
  -- No move of your own: following someone, you go the way they left.
  if not d and sea_left and lera.time() - sea_left.at <= SEA_MOVE_TTL then
    d = sea_left.d
    sea_log("followed " .. d)
  end
  sea_left = nil
  local o = d and sea_offsets[d]
  -- A run Room.Info just started: this entry is the one that brought you.
  local fresh = sea.fresh
  sea.fresh = nil
  if fresh and not d then
    sea_log("entered")
  elseif layer ~= sea.layer then
    -- Through a portal: the game keeps x and y on the next layer.
    sea_log("layer " .. sea.layer .. " -> " .. layer .. " by " .. tostring(d))
    sea.layer = layer
  elseif o then
    sea.pos = { sea.pos[1] + o[1], sea.pos[2] + o[2], sea.pos[3] + o[3] }
    sea_log("moved " .. d)
  elseif d then
    -- A named exit (a portal) whose Room.Info has not come yet: the cell
    -- stays until it names the new layer (sea_on_info).
    sea_log("took " .. d)
  else
    -- Moved without a direction sent (a flee, a push): lost. Start this
    -- layer afresh where you are.
    sea_log("lost: an entry with no move queued; layer " .. layer .. " starts again")
    sea_clear(layer)
    sea.pos = { 0, 0, 0 }
    map.current_room_id = nil
  end
  sea_place(name, exits)
end

-- Every Room.Info frame. Entering the sea starts a run here when Room.Info
-- comes first; on a sea cell with no move pending, the frame is this room's
-- own (late, or refreshed): it corrects the exits and the layer.
local function sea_on_info()
  local roominfo = plugin.get("roominfo")
  local name = roominfo and roominfo.room and roominfo.room()
  local layer = sea_layer_of(name)
  if not layer then return end
  local exits = roominfo.exits and roominfo.exits() or {}
  if not (sea and map.current_room_id == sea.cell) then
    return sea_start(name, exits, true)
  end
  -- A move pending (yours, or a leader's just seen leaving): this frame is
  -- the next room's, which its entry places.
  if #sea_moves > 0 then return end
  if sea_left and lera.time() - sea_left.at <= SEA_MOVE_TTL then return end
  if layer ~= sea.layer then
    sea_log("layer " .. sea.layer .. " -> " .. layer .. " (late Room.Info)")
    sea.layer = layer
  end
  sea_place(name, exits)
end

-- '/map sea': where the tracker thinks you are and what it did last.
function M.sea_trace()
  local out = {}
  if sea then
    out[1] = string.format("layer %d at %d,%d,%d; %d moves queued", sea.layer,
      sea.pos[1], sea.pos[2], sea.pos[3], #sea_moves)
  else
    out[1] = "not in a sea run"
  end
  for _, t in ipairs(sea_trace) do out[#out + 1] = t end
  return out
end

-- Whether room `id` is one of the sea tracker's cells.
function M.is_sea_cell(id)
  return type(id) == "number" and id >= SEA_BASE
end

-- Room.Contents marked as an entry: a move, which in the sea is placed here.
local function sea_on_entry(info)
  if type(info) ~= "table" or not info.entry then return end
  local roominfo = plugin.get("roominfo")
  local name = roominfo and roominfo.room and roominfo.room()
  if not sea_layer_of(name) then return end
  sea_step(name, roominfo.exits and roominfo.exits() or {})
end

-- Room.Contents for the room you stand in: note each monster and when.
local function on_contents(info)
  sea_on_entry(info)
  local roominfo = plugin.get("roominfo")
  local room = map.current_room_id and map.rooms[map.current_room_id]
  if not room or not (roominfo and roominfo.monsters) then return end
  local now = lera.time()
  room.seen = room.seen or {}
  for _, name in ipairs(roominfo.monsters() or {}) do
    if type(name) == "string" and name ~= "" then room.seen[name] = now end
  end
  -- Keep the newest SEEN_MAX.
  local names = {}
  for name in pairs(room.seen) do names[#names + 1] = name end
  if #names > SEEN_MAX then
    table.sort(names, function(a, b)
      if room.seen[a] ~= room.seen[b] then return room.seen[a] > room.seen[b] end
      return a < b
    end)
    for i = SEEN_MAX + 1, #names do room.seen[names[i]] = nil end
  end
end

-- Note `text` on room `id` ("" or nil clears it); false for an unknown room.
function M.set_room_note(id, text)
  local room = map.rooms[id]
  if not room then return false end
  if type(text) ~= "string" or not text:find("%S") then text = nil end
  room.note = text
  save_map()
  return true
end

-- Rooms whose name, note, description or monsters seen hold `q` (any case),
-- {id, name, area, why}: names first, then notes, descriptions, monsters;
-- by name within each.
function M.search_rooms(q)
  if type(q) ~= "string" or not q:find("%S") then return {} end
  q = q:lower()
  local rank = { name = 1, note = 2, description = 3 }
  local out = {}
  for id, room in pairs(map.rooms) do
    local why
    if (room.name or ""):lower():find(q, 1, true) then why = "name"
    elseif room.note and room.note:lower():find(q, 1, true) then why = "note"
    elseif room.desc and room.desc:lower():find(q, 1, true) then why = "description"
    else
      local names = {}
      for name in pairs(room.seen or {}) do names[#names + 1] = name end
      table.sort(names)
      for _, name in ipairs(names) do
        if name:lower():find(q, 1, true) then why = "monster: " .. name break end
      end
    end
    if why then out[#out + 1] = { id = id, name = room.name, area = room.area, why = why } end
  end
  -- Rooms you never walked, from the shipped map: by name or kind.
  for _, f in ipairs(shipped_search(q)) do
    if not map.rooms[f.id] then
      out[#out + 1] = { id = f.id, name = f.name, area = f.area,
        why = f.kind and ("map: " .. f.kind) or "map" }
    end
  end
  table.sort(out, function(a, b)
    local ra, rb = rank[a.why] or 4, rank[b.why] or 4
    if ra ~= rb then return ra < rb end
    if a.name ~= b.name then return (a.name or "") < (b.name or "") end
    return a.id < b.id
  end)
  return out
end

--------------------------------------------------------------------------------
-- Command handler (/map commands)
--------------------------------------------------------------------------------

local function handle_map_command(args)
  local cmd = args[1] or "help"

  if cmd == "start" or cmd == "on" then
    M.start_mapping()

  elseif cmd == "stop" or cmd == "off" then
    M.stop_mapping()

  elseif cmd == "toggle" then
    M.toggle_mapping()

  elseif cmd == "status" then
    print("[mapper] Mapping: always on")
    local room = map.rooms[map.current_room_id]
    if room then
      print("[mapper] Room: " .. room.name .. " (id=" .. room.id .. ")")
      print("[mapper] Position: " .. room.x .. "," .. room.y .. " layer=" .. room.layer)
      print("[mapper] Exits: " .. table.concat(room.exits or {}, ", "))
      local conn_count = 0
      for _ in pairs(room.connections) do conn_count = conn_count + 1 end
      print("[mapper] Connections: " .. conn_count)
    end

  elseif cmd == "resync" then
    print("[mapper] Resync is unnecessary - GMCP exit destinations keep the map in sync")

  elseif cmd == "wp" or cmd == "waypoint" then
    local name = args[2]
    if not name then
      print("[mapper] Usage: /map wp <name>")
    else
      M.set_waypoint(name)
    end

  elseif cmd == "wps" or cmd == "waypoints" then
    local wps = M.list_waypoints()
    if #wps == 0 then
      print("[mapper] No waypoints set")
    else
      print("[mapper] Waypoints:")
      for _, wp in ipairs(wps) do
        print("  " .. wp.name .. " -> " .. wp.room_name .. " (id=" .. wp.room_id .. ")")
      end
    end

  elseif cmd == "delwp" then
    local name = args[2]
    if not name then
      print("[mapper] Usage: /map delwp <name>")
    else
      if M.remove_waypoint(name) then
        -- already prints
      else
        print("[mapper] Waypoint '" .. name .. "' not found")
      end
    end

  elseif cmd == "virtual" then
    M.mark_virtual()

  elseif cmd == "unvirtual" then
    M.unmark_virtual()

  elseif cmd == "sea" then
    for _, line in ipairs(M.sea_trace()) do print("[mapper] " .. line) end

  elseif cmd == "stats" then
    local s = M.stats()
    print("[mapper] Rooms: " .. s.rooms .. " (" .. s.virtual_rooms .. " virtual)")
    print("[mapper] Connections: " .. s.connections)
    print("[mapper] Waypoints: " .. s.waypoints)
    print("[mapper] Layers: " .. #s.layers)
    print("[mapper] Mapping: always on")

  elseif cmd == "clear" then
    print("[mapper] Are you sure? Type: /map clear confirm")
    if args[2] == "confirm" then
      M.clear()
    end

  elseif cmd == "find" then
    local pattern = args[2]
    if not pattern then
      print("[mapper] Usage: /map find <name>")
    else
      local results = M.find(pattern)
      if #results == 0 then
        print("[mapper] No rooms matching '" .. pattern .. "'")
      else
        print("[mapper] Found " .. #results .. " rooms:")
        for i, room in ipairs(results) do
          if i > 10 then
            print("  ... and " .. (#results - 10) .. " more")
            break
          end
          print("  " .. room.name .. " (id=" .. room.id .. ") " .. room.layer)
        end
      end
    end

  else
    print("[mapper] Commands:")
    print("  /map                    - mapping is always on (GMCP)")
    print("  /map status             - show current room info")
    print("  /map resync             - unnecessary now, kept for old habits")
    print("  /map wp <name>          - set waypoint here")
    print("  /map wps                - list waypoints")
    print("  /map delwp <name>       - delete waypoint")
    print("  /map find <name>        - search rooms by name")
    print("  /map virtual/unvirtual  - mark room as virtual")
    print("  /map stats              - show map statistics")
    print("  /map clear confirm      - delete all map data")
  end
end

-- Shared numbers: the game reports one number for every cell of a server
-- the explorer counts as one room (all 400 cells of the mages' astral
-- plane are 60500). The shipped map has each cell; which one you are in
-- follows from the commands sent, in order, since the last room.
local shared_moves = {}
local SHARED_QUEUE = 40

-- Note command `text` (typed or sent by the client) as a possible move.
local function note_shared_move(text)
  for part in tostring(text or ""):gmatch("[^;]+") do
    local c = part:gsub("^%s+", ""):gsub("%s+$", ""):lower()
    if c ~= "" and not c:match("^[%./]") then
      sea_note(c)
      shared_moves[#shared_moves + 1] = c
      if #shared_moves > SHARED_QUEUE then table.remove(shared_moves, 1) end
    end
  end
end

-- The cell of `cells` (a set) a way from room `from` named `command` leads
-- to, or nil.
local function shared_step(from, command, cells)
  local want = normalize_dir(command)
  local function hit(dir, to)
    to = tonumber(to)
    if to and cells[to] and (dir == command or normalize_dir(dir) == want) then return to end
  end
  local walked = map.rooms[from]
  local s = shipped_room_of(from)
  for _, conns in ipairs({ walked and walked.connections or {}, s and s.connections or {} }) do
    for dir, to in pairs(conns) do
      local c = hit(dir, to)
      if c then return c end
    end
  end
  for _, l in ipairs(M.links(from)) do
    local c = hit(l.command, l.to)
    if c then return c end
  end
end

-- The shipped cell the game's shared number `rid` stands for now, or nil
-- when `rid` is no shared number. The first queued command that leads from
-- where you were to one of its cells is the move just made; commands before
-- it moved you nowhere. With none, you are where you were (a refreshed
-- snapshot), else the one cell with the room's name.
local function shared_cell(rid, name)
  local cells = shipped and shipped.cells_sharing and shipped.cells_sharing(rid)
  if not cells then return nil end
  local from = map.current_room_id
  while from and #shared_moves > 0 do
    local c = table.remove(shared_moves, 1)
    local to = shared_step(from, c, cells)
    if to then return to end
  end
  if from and cells[from] then return from end
  local want, pick = (name or ""):lower(), nil
  for id in pairs(cells) do
    local r = shipped.room(id)
    if r and (r.name or ""):lower() == want then
      if pick then return nil end
      pick = id
    end
  end
  return pick
end

-- roominfo is the sole GMCP Room.* subscriber; mapper reads the snapshot it
-- publishes whenever the room changes.
local function on_roominfo_change(new_room, old_room)
  local roominfo = plugin.get("roominfo")
  if not roominfo or not roominfo.room_id then return end
  local rid = roominfo.room_id()
  -- A shared number is placed per frame (on_shared_frame): moving between
  -- its cells changes neither the number nor, often, the name.
  if rid and shipped and shipped.cells_sharing and shipped.cells_sharing(rid) then return end
  -- A sea room is placed by sea_step on its entry; out of the sea, the cell
  -- you left is no room to link the next one to.
  if sea_layer_of(new_room) then
    if not M.is_sea_cell(map.current_room_id) then map.current_room_id = nil end
    return
  end
  if M.is_sea_cell(map.current_room_id) then map.current_room_id = nil end
  shared_moves = {}
  if not rid or rid <= 0 then
    -- An area that reports id 0 cannot be mapped room by room: remember it
    -- for the mode guess, and drop the anchor the way an ignored room does.
    local area = roominfo.area and roominfo.area() or nil
    if rid == 0 and area then ensure_area(area).obs.zero = true end
    map.current_room_id = nil
    return
  end
  process_room(rid, new_room,
    roominfo.exits and roominfo.exits() or {},
    roominfo.exit_destinations and roominfo.exit_destinations() or {},
    roominfo.area and roominfo.area() or nil)
end

-- Every Room.Info frame: one with a shared number is placed on the cell
-- the commands sent lead to, and the neighbours' shared number is dropped
-- from its exits (it names no cell).
local function on_shared_frame(info)
  sea_on_info()
  local roominfo = plugin.get("roominfo")
  if not roominfo or not roominfo.room_id then return end
  local rid = roominfo.room_id()
  if not rid or rid <= 0 then return end
  local name = roominfo.room and roominfo.room() or (type(info) == "table" and info.room)
  local cell = shared_cell(rid, name)
  if not cell then return end
  local dests = {}
  for dir, to in pairs(roominfo.exit_destinations and roominfo.exit_destinations() or {}) do
    if to ~= rid then dests[dir] = to end
  end
  process_room(cell, name or (shipped.room(cell) or {}).name,
    roominfo.exits and roominfo.exits() or {}, dests,
    roominfo.area and roominfo.area() or nil)
end

--------------------------------------------------------------------------------
-- Rendering
--------------------------------------------------------------------------------

local chars = {
  room = "#",
  current = "@",
  waypoint = "*",
  virtual = "~",
  unknown = "?",
  h_line = "-",
  v_line = "|",
  ne_line = "/",
  nw_line = "\\",
  se_line = "\\",
  sw_line = "/",
  empty = " ",
}

-- Helper to get external plugin info
local function get_info_lines(rw)
  local lines = {}

  -- Get speedwalk info
  local speedwalk = plugin.get("speedwalk")
  if speedwalk then
    local place = speedwalk.get_current_place()
    if place then
      local info = speedwalk.step_info()
      local step_str = ""
      if info.total > 0 then
        step_str = string.format(" [%d/%d]", info.current, info.total)
      end
      local place_line = place .. step_str
      if #place_line > rw then place_line = place_line:sub(1, rw - 1) .. "~" end
      table.insert(lines, place_line)

      -- Show targets - first try active targets, then fall back to place config
      local targets = speedwalk.get_targets()
      if #targets == 0 then
        -- Try to get from place config
        local place_config = speedwalk.get_place_config(place)
        if place_config and place_config.targets and place_config.targets ~= "" then
          for target in place_config.targets:gmatch("[^,]+") do
            target = target:match("^%s*(.-)%s*$")
            if target ~= "" then
              table.insert(targets, target)
            end
          end
        end
      end
      if #targets > 0 then
        local tgt_line = "T:" .. table.concat(targets, ",")
        if #tgt_line > rw then tgt_line = tgt_line:sub(1, rw - 1) .. "~" end
        table.insert(lines, tgt_line)
      end
    end
  end

  -- Get roominfo (monsters/players in room)
  local roominfo = plugin.get("roominfo")
  if roominfo then
    local monsters = roominfo.monsters()
    local players = roominfo.players()

    if #monsters > 0 then
      local mon_line = "M:" .. table.concat(monsters, ",")
      if #mon_line > rw then mon_line = mon_line:sub(1, rw - 1) .. "~" end
      table.insert(lines, mon_line)
    end

    if #players > 0 then
      local ply_line = "P:" .. table.concat(players, ",")
      if #ply_line > rw then ply_line = ply_line:sub(1, rw - 1) .. "~" end
      table.insert(lines, ply_line)
    end
  end

  return lines
end

function M.render(rect, opts)
  opts = opts or {}
  local show_border = opts.show_border ~= false
  local title = opts.title or "Map"

  local rx, ry, rw, rh
  if type(rect.x) == "function" then
    rx, ry, rw, rh = rect:x(), rect:y(), rect:w(), rect:h()
  else
    rx, ry, rw, rh = rect.x, rect.y, rect.w, rect.h
  end

  if show_border then
    ui.box(rect, "single", title)
    rx, ry, rw, rh = rx + 1, ry + 1, rw - 2, rh - 2
  end

  if rw <= 0 or rh <= 0 then return end

  -- Get info lines to display below map
  local info_lines = get_info_lines(rw)
  local info_height = #info_lines
  local map_height = rh - info_height
  if map_height < 3 then map_height = 3 end  -- minimum map height

  if not map.current_room_id or not map.rooms[map.current_room_id] then
    ui.text(ui.rect(rx, ry, rw, 1), "No map data")
    ui.text(ui.rect(rx, ry + 1, rw, 1), "id=" .. tostring(map.current_room_id))
    -- Still show info lines
    for i, line in ipairs(info_lines) do
      ui.text(ui.rect(rx, ry + map_height + i - 1, rw, 1), line)
    end
    return
  end

  local current = map.rooms[map.current_room_id]

  -- Check if current room is virtual - show info instead of map
  if current.virtual then
    ui.text(ui.rect(rx, ry, rw, 1), "[Virtual Room]")
    ui.text(ui.rect(rx, ry + 2, rw, 1), current.name:sub(1, rw))
    ui.text(ui.rect(rx, ry + 3, rw, 1), "ID: " .. current.id)
    if current.exits and #current.exits > 0 then
      ui.text(ui.rect(rx, ry + 5, rw, 1), "Exits:")
      ui.text(ui.rect(rx, ry + 6, rw, 1), "  " .. table.concat(current.exits, ", "))
    end
    ui.text(ui.rect(rx, ry + rh - 1, rw, 1), "(/map unvirtual to unmark)")
    return
  end

  -- Build reverse waypoint lookup
  local room_waypoints = {}
  for name, rid in pairs(map.waypoints) do
    room_waypoints[rid] = name
  end

  -- Check if current room is unmapped (no connections yet)
  local current_is_unmapped = true
  for _, _ in pairs(current.connections) do
    current_is_unmapped = false
    break
  end

  -- Find all rooms in current layer
  local layer_rooms = {}
  if current_is_unmapped then
    -- Only show current room in isolation
    layer_rooms[map.current_room_id] = current
  else
    for id, room in pairs(map.rooms) do
      if room.layer == current.layer and not room.virtual then
        layer_rooms[id] = room
      end
    end
  end

  -- Grid setup - rooms at even positions, connections at odd
  local grid_w = rw
  local grid_h = map_height
  local center_gx = math.floor(grid_w / 2)
  local center_gy = math.floor(grid_h / 2)
  -- Make center even so rooms land on even positions
  if center_gx % 2 == 1 then center_gx = center_gx - 1 end
  if center_gy % 2 == 1 then center_gy = center_gy - 1 end

  local grid = {}
  for y = 1, grid_h do
    grid[y] = {}
    for x = 1, grid_w do
      grid[y][x] = chars.empty
    end
  end

  local function room_to_grid(room)
    local gx = center_gx + (room.x - current.x) * 2
    local gy = center_gy + (room.y - current.y) * 2
    return gx, gy
  end

  -- Place rooms
  for id, room in pairs(layer_rooms) do
    local gx, gy = room_to_grid(room)
    if gx >= 1 and gx <= grid_w and gy >= 1 and gy <= grid_h then
      if id == map.current_room_id then
        grid[gy][gx] = chars.current
      elseif room_waypoints[id] then
        grid[gy][gx] = chars.waypoint
      else
        grid[gy][gx] = chars.room
      end
    end
  end

  -- Helper to get connection character for a direction
  local function get_conn_char(offset)
    if offset[1] == 0 then
      return chars.v_line
    elseif offset[2] == 0 then
      return chars.h_line
    elseif offset[1] > 0 and offset[2] < 0 then
      return chars.ne_line
    elseif offset[1] < 0 and offset[2] < 0 then
      return chars.nw_line
    elseif offset[1] > 0 and offset[2] > 0 then
      return chars.se_line
    else
      return chars.sw_line
    end
  end

  -- Draw exits and connections
  for id, room in pairs(layer_rooms) do
    local gx, gy = room_to_grid(room)

    -- Draw all exits as connection lines
    for _, exit in ipairs(room.exits or {}) do
      local offset = cardinal_offsets[exit]
      if offset then
        local cx = gx + offset[1]
        local cy = gy + offset[2]

        if cx >= 1 and cx <= grid_w and cy >= 1 and cy <= grid_h then
          grid[cy][cx] = get_conn_char(offset)
        end

        -- Check if this exit leads to an unexplored room
        local target_id = room.connections[exit]
        if not target_id then
          -- Unexplored exit - show ? where the room would be
          local rx = gx + offset[1] * 2
          local ry = gy + offset[2] * 2
          if rx >= 1 and rx <= grid_w and ry >= 1 and ry <= grid_h then
            if grid[ry][rx] == chars.empty then
              grid[ry][rx] = chars.unknown
            end
          end
        end
      end
    end
  end

  -- Render grid
  for y = 1, grid_h do
    local line = ""
    for x = 1, grid_w do
      line = line .. grid[y][x]
    end
    ui.text(ui.rect(rx, ry + y - 1, rw, 1), line)
  end

  -- Render info lines below map
  for i, line in ipairs(info_lines) do
    ui.text(ui.rect(rx, ry + map_height + i - 1, rw, 1), line)
  end
end

--------------------------------------------------------------------------------
-- Public API
--------------------------------------------------------------------------------

-- Ignore list: rooms whose name matches one of these are refused by
-- process_room and purged by load_map. See the ignore_patterns declaration
-- near the top of the file for why.
function M.ignore_pattern(pat)
  if type(pat) ~= "string" or pat == "" then return false end
  for _, p in ipairs(ignore_patterns) do
    if p == pat then return true end
  end
  table.insert(ignore_patterns, pat)
  return true
end

function M.ignored_patterns()
  local copy = {}
  for i, p in ipairs(ignore_patterns) do copy[i] = p end
  return copy
end

function M.is_ignored(name)
  if type(name) ~= "string" then return false end
  local lname = name:lower()
  for _, p in ipairs(ignore_patterns) do
    -- Defensive: ignore_pattern's own type check is meant to be the only way
    -- into this list, but this guard means a hole there (or a future direct
    -- writer) can only ever no-op a stray entry, never crash every caller of
    -- is_ignored/process_room that runs after it.
    if type(p) == "string" and lname:find(p:lower(), 1, true) then return true end
  end
  return false
end

-- Mapping mode is retired: Room.Info names every exit's destination, so
-- connections are learned on sight and there is nothing to switch on. These
-- remain so /map start|stop|toggle and any profile calling them keep working.
function M.start_mapping()
  print("[mapper] Mapping is always on (GMCP Room.Info carries exit destinations)")
end

function M.stop_mapping()
  save_map()
  print("[mapper] Mapping is always on; map saved")
end

function M.is_mapping()
  return true
end

function M.toggle_mapping()
  print("[mapper] Mapping is always on (GMCP Room.Info carries exit destinations)")
  return true
end

-- Waypoint management
function M.set_waypoint(name, room_id)
  room_id = room_id or map.current_room_id
  if not room_id then
    print("[mapper] No current room")
    return false
  end
  local room = map.rooms[room_id]
  if not room then
    print("[mapper] Room not found")
    return false
  end
  map.waypoints[name] = room_id
  save_map()
  print("[mapper] Waypoint '" .. name .. "' set to: " .. room.name)
  return true
end

function M.remove_waypoint(name)
  if map.waypoints[name] then
    map.waypoints[name] = nil
    save_map()
    print("[mapper] Waypoint '" .. name .. "' removed")
    return true
  end
  return false
end

function M.get_waypoint(name)
  local rid = map.waypoints[name]
  if rid then
    return map.rooms[rid]
  end
  return nil
end

function M.list_waypoints()
  local result = {}
  for name, rid in pairs(map.waypoints) do
    local room = map.rooms[rid]
    table.insert(result, {
      name = name,
      room_id = rid,
      room_name = room and room.name or "Unknown",
      layer = room and room.layer or "unknown",
    })
  end
  -- Speedwalk places pinned to a room show here too, as ".place".
  local sw = plugin and plugin.get and plugin.get("speedwalk")
  for place, rid in pairs(sw and sw.place_rooms and sw.place_rooms() or {}) do
    local room = map.rooms[rid]
    table.insert(result, { name = "." .. place, room_id = rid, place = true,
      room_name = room and room.name or "Unknown", layer = room and room.layer or "unknown" })
  end
  table.sort(result, function(a, b) return a.name < b.name end)
  return result
end

-- Room info
function M.current_room()
  if map.current_room_id then
    return map.rooms[map.current_room_id]
  end
  return nil
end

-- The shipped map (atlas_mudmap): rooms built from the mudlib, answering
-- for rooms you have not walked. Never saved; your walked map wins.
local shipped_loaded = {}   -- area name -> true once its data has loaded
local shipped_views = {}    -- area name -> {gen, view}
local alias_cache = {}      -- area name -> {gen, alias} (shipped_alias)

-- Note that a shipped area's data has just loaded: layouts redraw.
local function shipped_seen(name)
  if name and not shipped_loaded[name] then
    shipped_loaded[name] = true
    changed(name)
  end
end

-- The shipped map's room `id`, or nil.
function M.shipped_room(id)
  return shipped_room_of(tonumber(id))
end

-- Whether a link from room `from` to room `to` is worth keeping: not one
-- from another area into a room reached through a Chaos object that lies in
-- a random Chaos town room each boot or wanders (shipped moving_entry). Such
-- a link points at last boot's spot: no line, no route.
function M.keeps_link(from, to)
  local t = shipped_room_of(tonumber(to))
  if not (t and t.moving_entry) then return true end
  local f = map.rooms[from] or shipped_room_of(tonumber(from))
  local into = (map.rooms[to] and map.rooms[to].area) or t.area
  return f ~= nil and f.area == into
end

-- Use `layer` (atlas_mudmap.new()) for rooms not walked; nil turns it off.
-- Rooms saved under a group split from a generic area move to the area the
-- shipped map gives them. A group left empty goes, unless you named it or
-- kept notes on it.
local function regroup_by_shipped()
  local emptied = {}
  for id, room in pairs(map.rooms) do
    if room.raw_area and is_generic(room.raw_area) then
      local name = shipped_area_of(id)
      if name then
        emptied[room.area or UNGROUPED] = true
        room.area, room.raw_area = name, nil
        file_room(id, room)
      end
    end
  end
  for group in pairs(emptied) do
    local a = map.areas[group]
    if a and next(a.rooms) == nil and not a.notes and not a.display then
      map.areas[group] = nil
    end
  end
end

-- Every way in your map to stand-in `sid` leads to `real` instead.
local function renumber_walked(sid, real)
  for _, room in pairs(map.rooms) do
    for dir, to in pairs(room.connections or {}) do
      if to == sid then room.connections[dir] = real end
    end
  end
  for _, list in pairs(map.links) do
    for _, l in ipairs(list) do
      if l.to == sid then l.to = real end
    end
  end
  for name, id in pairs(map.waypoints) do
    if id == sid then map.waypoints[name] = real end
  end
end

-- The shipped stand-ins learned before (map.bound), swapped in again;
-- ways in your map to a stand-in the data no longer has (the game has
-- numbered it since, and the data says so) are dropped, to be filled
-- from the shipped room again.
apply_bindings = function()
  for real, b in pairs(map.bound) do
    local s = shipped.room(b.id)
    if shipped.room(real) and not (s and s.standin) then
      map.bound[real] = nil
    elseif s and s.standin and (not b.path or s.path == b.path) then
      shipped.bind(real, b.id)
      renumber_walked(b.id, real)
    end
  end
  for _, room in pairs(map.rooms) do
    for dir, to in pairs(room.connections or {}) do
      if type(to) == "number" and to >= STANDIN_BASE and not shipped.room(to) then
        room.connections[dir] = nil
      end
    end
  end
end

-- A room nobody had entered when the map data was built has a stand-in id
-- there: the game gives a room its number the first time someone walks
-- in. When the game sends a number the map has never had, and the way
-- just taken (the command sent, else the room's name) leads from the last
-- room to a stand-in, that stand-in is this room: the shipped data and
-- your map use the number from now on, and it is kept in the save.
bind_standin = function(rid, name)
  if not shipped or not shipped.bind or map.rooms[rid] or shipped_room_of(rid) then return end
  local from = map.current_room_id
  if not from or from == rid then return end
  local ways = {}
  local function consider(command, to)
    to = tonumber(to)
    if to and to >= STANDIN_BASE and shipped.is_standin(to) then
      ways[#ways + 1] = { command = command, to = to }
    end
  end
  local here = map.rooms[from]
  for dir, to in pairs(here and here.connections or {}) do consider(dir, to) end
  local s = shipped_room_of(from)
  for dir, to in pairs(s and s.connections or {}) do consider(dir, to) end
  for _, l in ipairs(M.links(from)) do consider(l.command, l.to) end
  local function only(test)
    local pick = nil
    for _, w in ipairs(ways) do
      if test(w) then
        if pick and pick ~= w.to then return nil end
        pick = w.to
      end
    end
    return pick
  end
  local sent = pending and pending.from == from and pending.command or nil
  local pick = sent and only(function(w)
    return w.command == sent or normalize_dir(w.command) == normalize_dir(sent)
  end)
  if not pick then
    local want = (name or ""):lower()
    pick = only(function(w)
      local r = shipped.room(w.to)
      return r and (r.name or ""):lower() == want
    end)
  end
  if not pick then return end
  local path = shipped.room(pick).path
  if not shipped.bind(rid, pick) then return end
  map.bound[rid] = { id = pick, path = path }
  renumber_walked(pick, rid)
  shipped_loaded, shipped_views, alias_cache = {}, {}, {}
  changed(shipped_area_of(rid) or UNGROUPED)
end

function M.set_shipped(layer)
  shipped = (layer and layer.available and layer.available()) and layer or nil
  shipped_room_of = function(id) return shipped and shipped.room(id) or nil end
  if shipped and shipped.bind then apply_bindings() end
  regroup_by_shipped()
  -- Links learned before into a moving way in go (see keeps_link).
  for from, list in pairs(map.links) do
    for i = #list, 1, -1 do
      if not M.keeps_link(from, list[i].to) then table.remove(list, i) end
    end
    if #list == 0 then map.links[from] = nil end
  end
  shipped_search = function(q) return shipped and shipped.search and shipped.search(q) or {} end
  shipped_loaded, shipped_views, alias_cache = {}, {}, {}
  ways_checked = {}
  changed()
end

-- How many rooms the shipped map has in area `name`, or nil (no file read).
function M.shipped_room_count(name)
  return shipped and shipped.area_rooms and shipped.area_rooms(name) or nil
end

-- Whether you have walked (or kept notes on) area `name` yourself.
function M.has_own_area(name)
  return map.areas[name] ~= nil
end

-- What the shipped map says room `id` is: "shop", "pub" or "guild" (from
-- the standard room it is built on), or nil.
function M.shipped_kind(id)
  local s = shipped_room_of(tonumber(id))
  return s and s.kind or nil
end

-- How area `name` changes its layout: the shipped index's kind ("visit",
-- "boot", "reset", "time"), "boot" for an area you marked per_boot,
-- "changes" for one seen to change in no known way, nil when it stays.
function M.area_changes(name)
  local kind = shipped and shipped.area_changes and shipped.area_changes(name)
  if kind then return kind end
  local a = map.areas[name]
  if a and a.mode == "per_boot" then return "boot" end
  return M.is_changing(name) and "changes" or nil
end

-- Shipped area `name`'s level (from its .rating), or nil.
function M.shipped_level(name)
  return shipped and shipped.area_level and shipped.area_level(name) or nil
end

-- Shipped area `name`'s { realm =, creator = } from the game's area list,
-- or nil.
function M.shipped_info(name)
  return shipped and shipped.area_info and shipped.area_info(name) or nil
end

-- Room `id`'s place on its grid ({x, y, z}) when the shipped map knows it
-- (a grid room of a virtual server), else nil.
function M.grid_at(id)
  local s = shipped_room_of(tonumber(id))
  if s and s.grid then return { x = s.x or 0, y = s.y or 0, z = s.z or 0 } end
  return nil
end

-- The shipped map's own note on room `id` (what it cannot show: exits or
-- texts that change), or nil. Kept for rooms you have walked too.
function M.shipped_about(id)
  local s = shipped_room_of(tonumber(id))
  return s and s.about or nil
end

function M.get_room(id)
  local room = map.rooms[id]
  -- A walked room whose words shuffle, saved before its ways were kept:
  -- set right once a session.
  if room and shipped and not ways_checked[id] then
    ways_checked[id] = true
    shuffled_ways(room, id)
  end
  if room or not shipped then return room end
  room = shipped.room(id)
  if room then shipped_seen(room.area) end
  return room
end

function M.get_rooms()
  return map.rooms
end

-- Get freshness of a room (0.0 = very old, 1.0 = just seen)
-- age_thresholds: { fresh = seconds, stale = seconds, old = seconds }
-- Returns: freshness (0.0-1.0), age_seconds
function M.get_freshness(room_id, age_thresholds)
  age_thresholds = age_thresholds or { fresh = 300, stale = 3600, old = 86400 }
  local room = map.rooms[room_id]
  if not room or not room.last_seen or room.last_seen == 0 then
    return 0.0, math.huge
  end

  local now = lera.time()
  local age = now - room.last_seen

  if age <= age_thresholds.fresh then
    -- Fresh: 1.0 to 0.7
    return 1.0 - (age / age_thresholds.fresh) * 0.3, age
  elseif age <= age_thresholds.stale then
    -- Stale: 0.7 to 0.4
    local t = (age - age_thresholds.fresh) / (age_thresholds.stale - age_thresholds.fresh)
    return 0.7 - t * 0.3, age
  elseif age <= age_thresholds.old then
    -- Old: 0.4 to 0.1
    local t = (age - age_thresholds.stale) / (age_thresholds.old - age_thresholds.stale)
    return 0.4 - t * 0.3, age
  else
    -- Ancient: 0.1
    return 0.1, age
  end
end

function M.get_layer()
  return map.current_layer
end

-- Find rooms by name
function M.find(name_pattern)
  local results = {}
  local pattern = name_pattern:lower()
  for id, room in pairs(map.rooms) do
    if room.name:lower():find(pattern, 1, true) then
      table.insert(results, room)
    end
  end
  return results
end

-- Mark current room as virtual (unmappable)
function M.mark_virtual(room_id)
  room_id = room_id or map.current_room_id
  local room = map.rooms[room_id]
  if room then
    room.virtual = true
    save_map()
    print("[mapper] Marked as virtual: " .. room.name)
    return true
  end
  return false
end

-- Clear virtual flag
function M.unmark_virtual(room_id)
  room_id = room_id or map.current_room_id
  local room = map.rooms[room_id]
  if room then
    room.virtual = false
    save_map()
    return true
  end
  return false
end

-- Clear all map data
function M.clear()
  map.rooms = {}
  map.areas = {}
  map.links = {}
  map.current_room_id = nil
  map.current_layer = "default"
  map.waypoints = {}
  map.bound = {}
  save_map()
  print("[mapper] Map cleared")
end

-- Export/stats
function M.export()
  return {
    rooms = map.rooms,
    current_room_id = map.current_room_id,
    current_layer = map.current_layer,
    waypoints = map.waypoints,
  }
end

--------------------------------------------------------------------------------
-- Areas and map modes
--------------------------------------------------------------------------------

-- Set an area's notes or display name (nil clears it).
function M.set_area_info(name, field, value)
  -- rating: what the game's 'rating' command said, read by the atlas.
  if field ~= "notes" and field ~= "display" and field ~= "rating" then return false end
  local a = map.areas[name]
  if not a then return false end
  a[field] = value
  changed(name)
  save_map()
  return true
end

-- A number that moves on whenever the map changes.
-- With `area`, the generation of that area alone; without, of the map.
function M.generation(area)
  if area then return area_generation[area] or 0 end
  return generation
end

-- The client sends `command` itself (a map walk, a speedwalk, a trigger): a
-- command typed just before is not what moves you, so it teaches nothing.
function M.client_sent(command)
  pending = { command = tostring(command or ""), at = lera.time(),
    from = map.current_room_id, several = true }
  last_learned = nil
end

-- Lera calls this for every automated send (mud.send from any plugin):
-- note it and let it through unchanged.
function M.on_send(text)
  M.client_sent(text)
  note_shared_move(text)
  return text
end

-- The shipped area most of walked area `name`'s rooms are in, when the
-- shipped map has none by that name: the game can name an area from a
-- .rating the mirror lacked. A group split from "Unknown" takes only a
-- shipped group split the same way. Kept per area generation.
local function shipped_alias(name)
  local real = map.areas[name]
  if not (shipped and shipped.area_of_room and real) or is_generic(name) or name == UNGROUPED then
    return nil
  end
  -- A group split from a generic area ("Unknown: ...") takes only a shipped
  -- group split the same way, never a named area.
  local generic_group = is_generic((name:match("^(.-):") or ""))
  local gen = area_generation[name] or 0
  local hit = alias_cache[name]
  if hit and hit.gen == gen then return hit.alias end
  local votes, best, most, total = {}, nil, 0, 0
  for id in pairs(real.rooms or {}) do
    total = total + 1
    local other = shipped.area_of_room(id)
    local other_group = other and is_generic((other:match("^(.-):") or ""))
    if other and not is_generic(other) and (not generic_group or other_group) then
      votes[other] = (votes[other] or 0) + 1
      if votes[other] > most or (votes[other] == most and other < best) then
        best, most = other, votes[other]
      end
    end
  end
  -- Most of the area's rooms must be in it: one shared room (an entrance
  -- filed under the neighbour) would draw the neighbour's whole map.
  if most * 2 <= total then best = nil end
  alias_cache[name] = { gen = gen, alias = best }
  return best
end

-- The area named `name`, or nil.
function M.get_area(name)
  -- The shipped "Unknown" is every room with no area name, not an area.
  local s = shipped and not is_generic(name) and shipped.area(name)
  if not s then
    local alias = shipped_alias(name)
    s = alias and shipped.area(alias)
  end
  if not s then return map.areas[name] end
  shipped_seen(name)
  -- A view: its rooms are yours and the shipped ones; every other field is
  -- read from your area and written to it (made on the first write).
  local gen = area_generation[name] or 0
  local cached = shipped_views[name]
  if cached and cached.gen == gen then return cached.view end
  local rooms = {}
  for id in pairs(s.rooms) do rooms[id] = true end
  local real = map.areas[name]
  for id in pairs(real and real.rooms or {}) do rooms[id] = true end
  local view = setmetatable({ rooms = rooms }, {
    __index = function(_, k)
      local r = map.areas[name]
      if r then return r[k] end
      if k == "name" then return name end
      if k == "mode" then return s.mode end
      return nil
    end,
    __newindex = function(_, k, v)
      local r = ensure_area(name)
      if r.mode == "fixed" and s.mode ~= "fixed" and k ~= "mode" then r.mode = s.mode end
      r[k] = v
    end,
  })
  shipped_views[name] = { gen = gen, view = view }
  return view
end

-- Every known area name, sorted: walked and shipped.
function M.areas()
  local names, seen = {}, {}
  for name in pairs(map.areas) do names[#names + 1] = name; seen[name] = true end
  -- A shipped area you walked under the game's other name is listed once.
  for name in pairs(map.areas) do
    if not (shipped and shipped.area_rooms and shipped.area_rooms(name)) then
      local alias = shipped_alias(name)
      if alias then seen[alias] = true end
    end
  end
  for _, name in ipairs(shipped and shipped.area_names() or {}) do
    if not seen[name] and not is_generic(name) then names[#names + 1] = name end
  end
  table.sort(names)
  return names
end

-- Set how `area` is mapped; false for an unknown mode.
function M.set_mode(area, mode)
  if not MODES[mode] then return false end
  ensure_area(area).mode = mode
  changed(area)
  return true
end

-- True when every recorded link in the area is one grid step: a cardinal
-- direction whose destination sits exactly one cell that way.
local function all_single_steps(a)
  for id in pairs(a.rooms) do
    local room = map.rooms[id]
    for dir, dest in pairs(room and room.connections or {}) do
      local to, off = map.rooms[dest], cardinal_offsets[dir]
      if to and a.rooms[dest] then
        if not off or to.x - room.x ~= off[1] or to.y - room.y ~= off[2] then return false end
      end
    end
  end
  return true
end

-- The player typed a command: it may be the one that moves them.
local function note_input(text)
  local command = tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", ""):lower()
  if command == "" then return end
  local now = lera.time()
  last_learned = nil
  -- Client commands (".place" speedwalks, "/commands") and several commands
  -- on one line move you without being the way there: they teach nothing,
  -- and like any command they spoil one typed just before.
  if command:match("^[%./]") or command:find(";", 1, true) then
    pending = { command = command, at = now, from = map.current_room_id, several = true }
    return
  end
  if pending and now - pending.at <= LEARN_WINDOW then
    pending.several, pending.at = true, now
    return
  end
  pending = { command = command, at = now, from = map.current_room_id, several = false }
end

-- Lera calls this for every typed command and drops it on a nil return, so
-- the command always comes back unchanged.
function M.on_input(text)
  note_input(text)
  note_shared_move(text)
  text_on_input(tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", ""):lower())
  return text
end

function M.current_boot()
  return current_boot()
end

-- The learned links out of `room_id`. Each carries `usable`: false after two
-- failed walks, or in a per_boot area when it was learned in another boot.
function M.links(room_id)
  local out = {}
  local room = map.rooms[room_id]
  local area = room and map.areas[room.area or UNGROUPED]
  local boot = current_boot()
  local have = {}
  local shipped_list = shipped and shipped.links(room_id) or {}
  -- What the shipped map knows of a way stays with your copy of it: a
  -- command refused at random is sent again (retry).
  local retry = {}
  for _, link in ipairs(shipped_list) do
    if link.retry then retry[tostring(link.to) .. "|" .. tostring(link.command)] = true end
  end
  for _, link in ipairs(map.links[room_id] or {}) do
    local copy = {}
    for k, v in pairs(link) do copy[k] = v end
    copy.retry = copy.retry or retry[tostring(link.to) .. "|" .. tostring(link.command)]
    copy.usable = link.fails < MAX_FAILS
      and not (area and area.mode == "per_boot" and link.boot ~= boot)
    out[#out + 1] = copy
    have[tostring(link.to) .. "|" .. tostring(link.command)] = true
  end
  -- Shipped links you have not learned yourself join them.
  for _, link in ipairs(shipped_list) do
    if not have[tostring(link.to) .. "|" .. tostring(link.command)] then
      out[#out + 1] = { to = link.to, command = link.command, kind = link.kind or "special",
        open = link.open, hm = link.hm, boot = 0, learned_at = 0, fails = 0, usable = true,
        shipped = true, retry = link.retry }
    end
  end
  return out
end

local function find_links(from, to)
  local found = {}
  for _, link in ipairs(map.links[from] or {}) do
    if link.to == to then found[#found + 1] = link end
  end
  return found
end

-- Change the command of the link(s) from -> to; false when there is none.
function M.edit_link(from, to, command)
  local found = find_links(from, to)
  for _, link in ipairs(found) do link.command = command end
  changed()
  return #found > 0
end

-- Forget the link(s) from -> to; false when there is none.
function M.delete_link(from, to)
  local list, kept = map.links[from] or {}, {}
  for _, link in ipairs(list) do
    if link.to ~= to then kept[#kept + 1] = link end
  end
  map.links[from] = #kept > 0 and kept or nil
  changed()
  return #kept < #list
end

-- A walk along from -> to did not arrive.
function M.link_failed(from, to)
  for _, link in ipairs(find_links(from, to)) do link.fails = link.fails + 1 end
  changed()
end

-- Forget area `name`: its rooms, the links and waypoints into or out of
-- them, and its record. False when there is no such area.
function M.forget_area(name)
  local a = map.areas[name]
  if not a then return false end
  for id in pairs(a.rooms) do
    map.rooms[id] = nil
    map.links[id] = nil
    if map.current_room_id == id then map.current_room_id = nil end
  end
  for from, list in pairs(map.links) do
    local kept = {}
    for _, link in ipairs(list) do
      if not a.rooms[link.to] then kept[#kept + 1] = link end
    end
    map.links[from] = #kept > 0 and kept or nil
  end
  for wp, rid in pairs(map.waypoints) do
    if a.rooms[rid] then map.waypoints[wp] = nil end
  end
  map.areas[name] = nil
  changed()
  save_map()
  return true
end

--------------------------------------------------------------------------------
-- Repairs: forget a room or an exit, move rooms between areas, undo
--------------------------------------------------------------------------------

-- Each repair keeps a copy of the map first; undo takes the newest back.
local UNDO_MAX = 10
local undo_stack = {}

local function deep_copy(v)
  if type(v) ~= "table" then return v end
  local out = {}
  for k, x in pairs(v) do out[k] = deep_copy(x) end
  return out
end

-- Keep a copy of the map as it is, labelled with what is about to change.
local function before_repair(what)
  undo_stack[#undo_stack + 1] = { what = what, data = deep_copy(build_save_data()) }
  if #undo_stack > UNDO_MAX then table.remove(undo_stack, 1) end
end

-- After a repair: every layout redraws, and the map is saved.
local function after_repair()
  changed()
  save_map()
end

-- Forget room `id`: the room, every exit and learned link to it, and any
-- waypoint on it. It is mapped afresh the next time you walk in.
function M.forget_room(id)
  local room = map.rooms[id]
  if not room then return false end
  before_repair("forget room " .. room.name)
  map.rooms[id] = nil
  map.links[id] = nil
  for _, r in pairs(map.rooms) do
    for dir, dest in pairs(r.connections or {}) do
      if dest == id then r.connections[dir] = nil end
    end
  end
  for from, list in pairs(map.links) do
    local kept = {}
    for _, link in ipairs(list) do
      if link.to ~= id then kept[#kept + 1] = link end
    end
    map.links[from] = #kept > 0 and kept or nil
  end
  for wp, rid in pairs(map.waypoints) do
    if rid == id then map.waypoints[wp] = nil end
  end
  for _, a in pairs(map.areas) do a.rooms[id] = nil end
  if map.current_room_id == id then map.current_room_id = nil end
  after_repair()
  return true
end

--------------------------------------------------------------------------------
-- Changing layouts: rooms whose exits differed from the map's, and resets
--------------------------------------------------------------------------------

-- Rooms whose exits differed from the map's this session: id -> {area, what, at}.
function M.mismatches()
  return mismatches
end

-- How many rooms of area `name` differed this session.
function M.mismatch_count(name)
  local n = 0
  for _, m in pairs(mismatches) do if m.area == name then n = n + 1 end end
  return n
end

-- Whether area `name` changes its layout: seen to (a mismatch, saved), or
-- the shipped index says so (no area file is loaded to answer).
function M.is_changing(name)
  local a = map.areas[name]
  if a and a.changing then return true end
  return shipped ~= nil and shipped.area_changing ~= nil and shipped.area_changing(name)
end

-- Drop area `a`'s walked rooms (and the links and waypoints into them) but
-- keep its record: name, colour, notes and the changing flag stay.
local function clear_area_rooms(a)
  local all = {}
  for id in pairs(a.rooms) do all[id] = true end
  forget_rooms(a, all)
  for id, m in pairs(mismatches) do
    if m.area == a.name then mismatches[id] = nil end
  end
  a.rooms = {}
end

-- Reset room `id`: forget it (undoable); the next visit maps it afresh.
function M.reset_room(id)
  mismatches[id] = nil
  return M.forget_room(id)
end

-- Reset area `name`: forget its walked layout (undoable). A shipped area
-- shows its shipped rooms again.
function M.reset_area(name)
  local a = map.areas[name]
  if not a then return false end
  before_repair("reset area " .. name)
  clear_area_rooms(a)
  after_repair()
  return true
end

-- Reset every changing area with walked rooms at once (one undo); how many
-- were reset.
function M.reset_changing()
  local names = {}
  for name, a in pairs(map.areas) do
    if next(a.rooms) ~= nil and M.is_changing(name) then names[#names + 1] = name end
  end
  if #names == 0 then return 0 end
  table.sort(names)
  before_repair("reset " .. #names .. " changing areas")
  for _, name in ipairs(names) do clear_area_rooms(map.areas[name]) end
  after_repair()
  return #names
end

-- Forget where room `id`'s exit `dir` leads; the next walk records it again.
function M.forget_exit(id, dir)
  local room = map.rooms[id]
  dir = dir and normalize_dir(dir)
  if not room or not room.connections[dir] then return false end
  before_repair("forget exit " .. dir .. " of " .. room.name)
  room.connections[dir] = nil
  after_repair()
  return true
end

-- The rooms connected to `id` within its area, `id` included.
function M.room_group(id)
  local room = map.rooms[id]
  if not room then return {} end
  local area = room.area
  local near = {}
  for rid, r in pairs(map.rooms) do
    if r.area == area then
      for _, dest in pairs(r.connections or {}) do
        local d = map.rooms[dest]
        if d and d.area == area then
          near[rid] = near[rid] or {}
          near[dest] = near[dest] or {}
          table.insert(near[rid], dest)
          table.insert(near[dest], rid)
        end
      end
      for _, l in ipairs(map.links[rid] or {}) do
        local d = map.rooms[l.to]
        if d and d.area == area then
          near[rid] = near[rid] or {}
          near[l.to] = near[l.to] or {}
          table.insert(near[rid], l.to)
          table.insert(near[l.to], rid)
        end
      end
    end
  end
  local out, seen, queue, head = {}, { [id] = true }, { id }, 1
  while queue[head] do
    local r = queue[head]
    head = head + 1
    out[#out + 1] = r
    for _, n in ipairs(near[r] or {}) do
      if not seen[n] then seen[n] = true; queue[#queue + 1] = n end
    end
  end
  table.sort(out)
  return out
end

-- Move rooms `ids` into area `name` (made if new). An area left with no
-- rooms is dropped. Returns how many moved.
function M.move_rooms(ids, name)
  if type(name) ~= "string" or not name:find("%S") then return 0 end
  local moving = {}
  for _, id in ipairs(ids or {}) do
    if map.rooms[id] and map.rooms[id].area ~= name then moving[#moving + 1] = id end
  end
  if #moving == 0 then return 0 end
  before_repair("move " .. #moving .. " room(s) to " .. name)
  local left = {}
  for _, id in ipairs(moving) do
    local room = map.rooms[id]
    left[room.area or UNGROUPED] = true
    room.area = name
    file_room(id, room)
  end
  for old in pairs(left) do
    local a = map.areas[old]
    if a and not next(a.rooms) then map.areas[old] = nil end
  end
  after_repair()
  return #moving
end

-- Keep a copy for undo before a repair made outside the mapper (the atlas's
-- check fixes, its relayout).
function M.checkpoint(what)
  before_repair(tostring(what or "repair"))
end

-- Clear area `name`'s hand-made submaps and room moves, so the layout's
-- own rules decide again.
function M.clear_hand(name)
  local a = map.areas[name]
  if not a then return false end
  before_repair("clear hand edits of " .. name)
  a.hand = nil
  for key, info in pairs(a.submaps or {}) do
    if type(info) == "table" and info.hand then a.submaps[key] = nil end
  end
  after_repair()
  return true
end

-- Take back the newest repair. Returns what it undid, or nil.
function M.undo()
  local top = table.remove(undo_stack)
  if not top then return nil end
  load_from(top.data)
  changed()
  save_map()
  return top.what
end

function M.undo_list()
  local out = {}
  for i = #undo_stack, 1, -1 do out[#out + 1] = undo_stack[i].what end
  return out
end

-- The whole map as plain data, a copy (the atlas keeps daily backups of
-- it in its own store: the plugin sandbox has no file access).
function M.save_data()
  return deep_copy(build_save_data())
end

-- Bring back the map in `data` (from M.save_data). The map as it is now can
-- still be had with undo, labelled `what`. False and why for bad data.
function M.restore_data(data, what)
  if type(data) ~= "table" or type(data.rooms) ~= "table" then return false, "not a saved map" end
  before_repair(tostring(what or "restore"))
  load_from(deep_copy(data))
  changed()
  save_map()
  return true
end

-- Area `name` as plain data to share: its record, rooms and learned links.
-- Your own notes (the area's and each room's) and the monsters you saw stay
-- out of it.
function M.export_area(name)
  local a = map.areas[name]
  if not a then return nil end
  local out = { format = "atlas-area", version = 1, rooms = {}, links = {},
    area = { name = name, mode = a.mode, display = a.display, rating = a.rating,
      submaps = a.submaps, hand = a.hand, first_seen = a.first_seen, last_seen = a.last_seen } }
  for id in pairs(a.rooms) do
    local r = map.rooms[id]
    out.rooms[id] = { name = r.name, exits = r.exits, connections = r.connections,
      x = r.x, y = r.y, layer = r.layer, last_seen = r.last_seen, desc = r.desc,
      raw_area = r.raw_area }
    if map.links[id] then out.links[id] = map.links[id] end
  end
  return out
end

-- Load an area exported by export_area; its rooms replace any of the same
-- id. Returns the area name, or nil and why.
function M.import_area(data)
  if type(data) ~= "table" or data.format ~= "atlas-area" or type(data.area) ~= "table"
      or type(data.area.name) ~= "string" or type(data.rooms) ~= "table" then
    return nil, "not an exported area map"
  end
  local name = data.area.name
  before_repair("import " .. name)
  local fresh = map.areas[name] == nil
  local a = ensure_area(name)
  -- A new area takes the shared settings; your own area keeps yours.
  if fresh then
    a.mode = MODES[data.area.mode] and data.area.mode or "fixed"
    a.display, a.hand = data.area.display, data.area.hand
    a.submaps = type(data.area.submaps) == "table" and data.area.submaps or {}
    a.first_seen = data.area.first_seen or a.first_seen
    a.last_seen = data.area.last_seen or a.last_seen
  end
  a.rating = a.rating or (type(data.area.rating) == "table" and data.area.rating or nil)
  local added, merged = 0, 0
  for id, r in pairs(data.rooms) do
    id = tonumber(id)
    if id and type(r) == "table" then
      local have = map.rooms[id]
      if have then
        -- A room you know keeps everything of yours; it only gains exits
        -- and a description it lacks.
        merged = merged + 1
        for dir, dest in pairs(type(r.connections) == "table" and r.connections or {}) do
          if have.connections[dir] == nil and tonumber(dest) then have.connections[dir] = tonumber(dest) end
        end
        local known = {}
        for _, dir in ipairs(have.exits or {}) do known[dir] = true end
        for _, dir in ipairs(type(r.exits) == "table" and r.exits or {}) do
          if not known[dir] then table.insert(have.exits, dir) end
        end
        if not have.desc and type(r.desc) == "string" then have.desc = r.desc end
      else
        added = added + 1
        map.rooms[id] = { id = id, name = tostring(r.name or "Unknown"), area = name,
          exits = type(r.exits) == "table" and r.exits or {},
          connections = type(r.connections) == "table" and r.connections or {},
          x = tonumber(r.x) or 0, y = tonumber(r.y) or 0, layer = r.layer or "default",
          virtual = false, last_seen = tonumber(r.last_seen) or 0,
          desc = type(r.desc) == "string" and r.desc or nil,
          raw_area = type(r.raw_area) == "string" and r.raw_area or nil }
        file_room(id, map.rooms[id])
      end
    end
  end
  -- Learned links join yours; one you already have (same room, same
  -- command) is kept as it is.
  for from, list in pairs(type(data.links) == "table" and data.links or {}) do
    from = tonumber(from)
    if from and type(list) == "table" then
      map.links[from] = map.links[from] or {}
      for _, l in ipairs(list) do
        local dup = false
        for _, mine in ipairs(map.links[from]) do
          if mine.to == l.to and mine.command == l.command then dup = true end
        end
        if not dup and type(l) == "table" and tonumber(l.to) and type(l.command) == "string" then
          table.insert(map.links[from], { to = tonumber(l.to), command = l.command,
            kind = l.kind, boot = l.boot, learned_at = l.learned_at, fails = 0 })
        end
      end
      if #map.links[from] == 0 then map.links[from] = nil end
    end
  end
  changed()
  save_map()
  return name, added, merged
end

-- Every area as one shared file's data.
function M.export_all()
  local out = { format = "atlas-areas", version = 1, areas = {} }
  for _, name in ipairs(M.areas()) do
    out.areas[#out.areas + 1] = M.export_area(name)
  end
  return out
end

-- The mode `area` looks like it needs, and why. The player confirms it.
function M.suggest_mode(area)
  local a = map.areas[area]
  if not a then return "fixed", "not seen yet" end
  if a.obs.zero then return "dont_map", "the area reports no room ids" end
  if a.obs.renamed > 0 then
    return "per_boot", "rooms came back under other names; the area changes"
  end
  local count = 0
  for _ in pairs(a.rooms) do count = count + 1 end
  if count > GRID_MIN_ROOMS and all_single_steps(a) then
    return "grid", "a large area of single grid steps"
  end
  return "fixed", "rooms stay the same"
end

function M.stats()
  local room_count = 0
  local connection_count = 0
  local virtual_count = 0
  local layers = {}

  for id, room in pairs(map.rooms) do
    room_count = room_count + 1
    if room.virtual then virtual_count = virtual_count + 1 end
    layers[room.layer] = (layers[room.layer] or 0) + 1
    for _, _ in pairs(room.connections) do
      connection_count = connection_count + 1
    end
  end

  local waypoint_count = 0
  for _ in pairs(map.waypoints) do
    waypoint_count = waypoint_count + 1
  end

  local layer_list = {}
  for layer, count in pairs(layers) do
    table.insert(layer_list, { name = layer, rooms = count })
  end

  return {
    rooms = room_count,
    connections = connection_count,
    virtual_rooms = virtual_count,
    waypoints = waypoint_count,
    layers = layer_list,
    current_layer = map.current_layer,
    current_room_id = map.current_room_id,
    mapping_mode = true,
  }
end

-- Force save
function M.save()
  save_map()
  print("[mapper] Saved")
end

--------------------------------------------------------------------------------
-- Command
--------------------------------------------------------------------------------

local function register_command()
  if not command then return end
  -- The registry installs "^/map(?:\s+(.*))?$", which does not match /mapview
  -- or /mapper: those have no space after "/map".
  local id, err = command.register({
    name = "/map",
    usage = "/map [start|stop|status|resync|wp <name>|wps|delwp <name>|stats|find <name>|clear]",
    summary = "Room mapping and waypoints",
    description = "Learns room connections while mapping is on, tracks the "
      .. "current room, and stores named waypoints to walk back to. 'resync' "
      .. "recovers after moving faster than the mapper could follow.",
    accepts_args = true,
    handler = function(args)
      local words = {}
      for word in tostring(args or ""):gmatch("%S+") do
        words[#words + 1] = word
      end
      handle_map_command(words)
    end,
  })
  if id then
    command_id = id
  else
    print("[mapper] command registration failed: " .. tostring(err))
  end
end

local function unregister_command()
  -- The loader drops a plugin's commands on unload; unregistering here keeps a
  -- manual reload from colliding with its own leftover record.
  if command and command_id then
    pcall(command.unregister, command_id)
    command_id = nil
  end
end

--------------------------------------------------------------------------------
-- Plugin lifecycle
--------------------------------------------------------------------------------

function M.on_load()
  load_map()

  -- Register roominfo callback: it is the sole GMCP Room.* subscriber.
  local roominfo = plugin.get("roominfo")
  if roominfo and roominfo.on_room_change then
    roominfo_callback_id = roominfo.on_room_change(on_roominfo_change)
  end
  if roominfo and roominfo.on_room_contents then
    contents_callback_id = roominfo.on_room_contents(on_contents)
  end
  if roominfo and roominfo.on_room_info then
    frame_callback_id = roominfo.on_room_info(on_shared_frame)
  end

  register_command()

  -- Seed from roominfo's current state. Room.Info fires on room entry only, so
  -- a mapper loaded (or reloaded) mid-session would otherwise have no current
  -- room until the player next moved -- and mapview's correlation, which starts
  -- from the current room, would colour nothing while the player stood still.
  if roominfo and roominfo.is_synced and roominfo.is_synced() then
    local here = roominfo.room and roominfo.room() or nil
    on_roominfo_change(here, nil)
    -- Loaded while in the sea: start this run's map where you stand.
    if sea_layer_of(here) then
      sea_step(here, roominfo.exits and roominfo.exits() or {}, true)
    end
  end

  local stats = M.stats()
  local persist_note = has_store and "" or " (no persistence)"
  print("[mapper] Loaded: " .. stats.rooms .. " rooms, " .. stats.waypoints .. " waypoints" .. persist_note)
end

function M.on_unload()
  save_map()

  -- Unregister roominfo callback
  if roominfo_callback_id then
    local roominfo = plugin.get("roominfo")
    if roominfo and roominfo.off_room_change then
      roominfo.off_room_change(roominfo_callback_id)
    end
    roominfo_callback_id = nil
  end
  if contents_callback_id then
    local roominfo = plugin.get("roominfo")
    if roominfo and roominfo.off_room_contents then
      roominfo.off_room_contents(contents_callback_id)
    end
    contents_callback_id = nil
  end
  if frame_callback_id then
    local roominfo = plugin.get("roominfo")
    if roominfo and roominfo.off_room_info then roominfo.off_room_info(frame_callback_id) end
    frame_callback_id = nil
  end

  unregister_command()

  print("[mapper] Saved and unloaded")
end

return M
