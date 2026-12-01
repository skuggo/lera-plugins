-- atlas_mudmap: the map data built from the mudlib (mudmap), shipped in
-- data/mudmap/. The index is read at start; an area's file only the first
-- time one of its rooms or the area itself is asked for. The mapper asks
-- this layer for rooms the player has not walked (mapper.set_shipped).
--
-- Each file is checked before use: its format and version, and its room
-- count against the index. A file that fails is skipped, said once.
local M = {}

local INDEX_FORMAT, INDEX_VERSION = "mudmap-index", 1

-- A layer reading modules under `prefix` ("data.mudmap." in the plugin).
function M.new(prefix)
  prefix = prefix or "data.mudmap."
  local L = {}
  local index = nil
  local areas = {}      -- area name -> {rooms = {id -> room}, links = {id -> list}, mode}
  local bad = {}        -- area name -> true once it failed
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

  -- Every shipped area name.
  function L.area_names()
    local out = {}
    for name in pairs(index and index.areas or {}) do out[#out + 1] = name end
    table.sort(out)
    return out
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
        x = tonumber(r.x) or 0, y = tonumber(r.y) or 0, layer = r.layer or "default",
        virtual = false, last_seen = 0, desc = r.desc, shipped = true }
    end
    local links = {}
    for id, list in pairs(data.links or {}) do links[tonumber(id)] = list end
    areas[name] = { rooms = rooms, links = links,
      mode = type(data.area) == "table" and data.area.mode or "fixed" }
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

  return L
end

return M
