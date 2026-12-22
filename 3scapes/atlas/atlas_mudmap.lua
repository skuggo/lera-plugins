-- atlas_mudmap: the map data built from the mudlib (mudmap), shipped in
-- data/mudmap/. The index is read at start; an area's file only the first
-- time one of its rooms or the area itself is asked for. The mapper asks
-- this layer for rooms the player has not walked (mapper.set_shipped).
--
-- Each file is checked before use: its format and version, and its room
-- count against the index. A file that fails is skipped, said once.
local M = {}
local hell = require("atlas_hell")

local INDEX_FORMAT, INDEX_VERSION = "mudmap-index", 1

-- A layer reading modules under `prefix` ("data.mudmap." in the plugin).
function M.new(prefix)
  prefix = prefix or "data.mudmap."
  local L = {}
  local index = nil
  local areas = {}      -- area name -> {rooms = {id -> room}, links = {id -> list}, mode}
  local bad = {}        -- area name -> true once it failed
  -- Rooms nobody had entered when the data was built have a stand-in id
  -- (r.standin); once the game sends a room's real number, bind() swaps
  -- it in: stand-in id -> real number.
  local remap = {}
  local apply_remap
  local ok, idx = pcall(require, prefix .. "index")
  if ok and type(idx) == "table" and idx.format == INDEX_FORMAT
      and idx.version == INDEX_VERSION and type(idx.areas) == "table"
      and type(idx.rooms) == "table" then
    index = idx
  end

  function L.available()
    return index ~= nil
  end

  -- The area room `id` is in, or nil.
  function L.area_of_room(id)
    return index and index.rooms[tonumber(id)] or nil
  end

  -- Whether shipped area `name` changes its layout between loads (from the
  -- index; no area file is read).
  function L.area_changing(name)
    local entry = index and index.areas[name]
    return type(entry) == "table" and entry.changing == true
  end

  -- Rooms whose name holds `q`, or whose kind ("shop", "pub", "guild") is
  -- `q`: { id, name, area, kind } each. The search index loads on the first
  -- search; area files are never read for it.
  local search = nil
  function L.search(q)
    if search == nil then
      local fine, data = pcall(require, prefix .. "search_index")
      search = (fine and type(data) == "table" and data.format == "mudmap-search"
        and data.version == 1 and type(data.names) == "table") and data or false
    end
    if not search or type(q) ~= "string" or not q:find("%S") then return {} end
    q = q:lower()
    local kinds = type(search.kinds) == "table" and search.kinds or {}
    local out = {}
    for id, name in pairs(search.names) do
      if name:lower():find(q, 1, true) or kinds[id] == q then
        out[#out + 1] = { id = remap[id] or id, name = name, area = L.area_of_room(remap[id] or id),
          kind = kinds[id] }
      end
    end
    return out
  end

  -- How many rooms shipped area `name` has, or nil (index only).
  function L.area_rooms(name)
    local entry = index and index.areas[name]
    return type(entry) == "table" and tonumber(entry.rooms) or nil
  end

  -- Shipped area `name`'s level from its .rating, or nil (index only).
  function L.area_level(name)
    local entry = index and index.areas[name]
    return type(entry) == "table" and tonumber(entry.level) or nil
  end

  -- Shipped area `name`'s realm and creator from the game's area list,
  -- as { realm =, creator = }, or nil (index only; none for hidden areas).
  function L.area_info(name)
    local entry = index and index.areas[name]
    if type(entry) ~= "table" then return nil end
    local realm, creator = entry.realm, entry.creator
    if type(realm) ~= "string" and type(creator) ~= "string" then return nil end
    return { realm = type(realm) == "string" and realm or nil,
             creator = type(creator) == "string" and creator or nil }
  end

  -- How shipped area `name` changes ("visit", "boot", "reset", "time"),
  -- or nil (from the index; no area file is read).
  function L.area_changes(name)
    local entry = index and index.areas[name]
    return type(entry) == "table" and type(entry.changes) == "string" and entry.changes or nil
  end

  -- The wizard whose folder holds most of shipped area `name` ("Tuesdai"),
  -- or nil for domain and core areas.
  function L.area_owner(name)
    local entry = index and index.areas[name]
    return type(entry) == "table" and type(entry.owner) == "string" and entry.owner or nil
  end

  -- Each guild's hall room, where 'guild' from a house lands (guild -> id).
  function L.guild_halls()
    local h = index and index.guild_halls
    return type(h) == "table" and h or {}
  end

  -- Every shipped area name.
  function L.area_names()
    local out = {}
    for name in pairs(index and index.areas or {}) do out[#out + 1] = name end
    table.sort(out)
    return out
  end

  -- Every stand-in id in loaded area `a` becomes its real number: the
  -- room, the ways that lead to it and the links out of it.
  apply_remap = function(a)
    if next(remap) == nil then return end
    for sid, real in pairs(remap) do
      local r = a.rooms[sid]
      if r then
        a.rooms[sid], a.rooms[real] = nil, r
        r.id, r.standin = real, nil
      end
      if a.links[sid] then a.links[sid], a.links[real] = nil, a.links[sid] end
    end
    for _, r in pairs(a.rooms) do
      for dir, to in pairs(r.connections) do
        local real = remap[tonumber(to)]
        if real then r.connections[dir] = real end
      end
    end
    for _, list in pairs(a.links) do
      for _, l in ipairs(list) do
        local real = remap[tonumber(l.to)]
        if real then l.to = real end
      end
    end
  end

  -- The shipped rooms the game reports as number `real` (a set of ids),
  -- or nil: the cells of a server whose rooms all share one number.
  function L.cells_sharing(real)
    real = tonumber(real)
    local name = real and L.area_of_room(real)
    local a = name and L.area(name)
    if not a then return nil end
    if a.sharing == nil then
      a.sharing = {}
      for id, r in pairs(a.rooms) do
        if r.shares then
          a.sharing[r.shares] = a.sharing[r.shares] or {}
          a.sharing[r.shares][id] = true
        end
      end
    end
    return a.sharing[real]
  end

  -- Whether `id` is a stand-in: a room the game has not numbered yet.
  function L.is_standin(id)
    local r = L.room(id)
    return r ~= nil and r.standin == true
  end

  -- Stand-in `sid` is the room the game numbers `real`. False when either
  -- is not as it should be (no such stand-in, `real` already shipped).
  function L.bind(real, sid)
    real, sid = tonumber(real), tonumber(sid)
    if not index or not real or not sid or index.rooms[real] or not L.is_standin(sid) then
      return false
    end
    remap[sid] = real
    index.rooms[real], index.rooms[sid] = index.rooms[sid], nil
    for _, a in pairs(areas) do apply_remap(a) end
    return true
  end

  -- Area `name`'s rooms and links, loading its file the first time; nil
  -- when there is no such area or its file is damaged.
  function L.area(name)
    if not index or bad[name] then return nil end
    if areas[name] then return areas[name] end
    local entry = index.areas[name]
    if type(entry) ~= "table" or type(entry.file) ~= "string" then return nil end
    local fine, data = pcall(require, prefix .. entry.file)
    local count = 0
    if fine and type(data) == "table" and type(data.rooms) == "table" then
      for _ in pairs(data.rooms) do count = count + 1 end
    end
    if not fine or type(data) ~= "table" or data.format ~= "atlas-area" or data.version ~= 1
        or data.mudmap ~= 1 or count ~= entry.rooms then
      bad[name] = true
      print("[atlas] map data for " .. name .. " is damaged; skipped")
      return nil
    end
    local rooms = {}
    for id, r in pairs(data.rooms) do
      id = tonumber(id)
      rooms[id] = { id = id, name = r.name or "Unknown", area = name,
        exits = r.exits or {}, connections = r.connections or {},
        x = tonumber(r.x) or 0, y = tonumber(r.y) or 0, z = tonumber(r.z) or 0,
        -- A grid room's x/y/z are its true place on its grid (mapper.grid_at).
        grid = r.grid == true or nil, layer = r.layer or "default",
        -- Reached through a Chaos object that moves (mapper.keeps_link).
        moving_entry = r.moving_entry == true or nil,
        virtual = false, last_seen = 0, desc = r.desc, shipped = true,
        -- The Hell cubes' exit words are shuffled every week.
        changing = (r.changing == true or hell.in_cube(r.path)) or nil,
        about = type(r.about) == "string" and r.about or nil,
        kind = type(r.kind) == "string" and r.kind or nil,
        -- Its mudlib path: the Hell cube reads its place from it.
        path = type(r.path) == "string" and r.path or nil,
        standin = r.standin == true or nil,
        -- The number the game reports for it: every cell of a server the
        -- explorer counts as one room (the mages' astral plane) shares it.
        shares = tonumber(r.shares),
        -- Where it lies when its ways cannot say (a shifting maze, Kyoto's
        -- streets walked by facing): {map = submap or nil, x, y}.
        place = type(r.place) == "table" and tonumber(r.place.x) and
          { map = type(r.place.map) == "string" and r.place.map or nil,
            x = tonumber(r.place.x), y = tonumber(r.place.y) or 0 } or nil,
        -- When what is walked here goes stale: "boot", "reset" or "time".
        changes = type(r.changes) == "string" and r.changes or nil }
    end
    -- A Hell cube room's exits by the way they go ("n", "d" ...), not by
    -- the room file's words, which mean another way every week.
    for _, room in pairs(rooms) do
      if room.changing and hell.in_cube(room.path) then
        local conn = {}
        for word, dest in pairs(room.connections) do
          local to = rooms[tonumber(dest)]
          local way = to and hell.way_to(room.path, to.path)
          conn[way and way:sub(1, 1) or word] = dest
        end
        room.connections = conn
      end
    end
    local links = {}
    for id, list in pairs(data.links or {}) do links[tonumber(id)] = list end
    -- Only modes the mapper knows; whether the layout changes is its own flag.
    local info = type(data.area) == "table" and data.area or {}
    areas[name] = { rooms = rooms, links = links,
      mode = (info.mode == "grid") and "grid" or "fixed", changing = info.changing == true }
    apply_remap(areas[name])
    return areas[name]
  end

  -- Room `id` from the shipped data, or nil.
  function L.room(id)
    id = tonumber(id)
    local name = L.area_of_room(id)
    local a = name and L.area(name)
    return a and a.rooms[id] or nil
  end

  -- The shipped links out of room `id` (a list, maybe empty).
  function L.links(id)
    id = tonumber(id)
    local name = L.area_of_room(id)
    local a = name and L.area(name)
    return a and a.links[id] or {}
  end

  -- Area `name` in the atlas export format, for mapper.import_area.
  function L.export(name)
    local a = L.area(name)
    if not a then return nil end
    -- Copies: the import keeps these tables in your map, and later walking
    -- must not change the shipped data.
    local function copy(t)
      local c = {}
      for k, v in pairs(t or {}) do c[k] = type(v) == "table" and copy(v) or v end
      return c
    end
    local rooms = {}
    for id, r in pairs(a.rooms) do
      rooms[id] = { name = r.name, exits = copy(r.exits), connections = copy(r.connections),
        desc = r.desc, x = r.x, y = r.y, layer = r.layer }
    end
    return { format = "atlas-area", version = 1, area = { name = name, mode = a.mode },
      rooms = rooms, links = copy(a.links) }
  end

  -- How much data there is: areas, rooms (from the index, nothing loaded).
  function L.summary()
    local areas, rooms = 0, 0
    for _ in pairs(index and index.areas or {}) do areas = areas + 1 end
    for _ in pairs(index and index.rooms or {}) do rooms = rooms + 1 end
    return areas, rooms
  end

  return L
end

return M
