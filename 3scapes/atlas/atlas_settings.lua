-- atlas_settings: what the atlas draws, and each area's colour.
--
-- Kept in the plugin's own store (atlas.json) as { settings = {...},
-- colours = { area name = {r, g, b} } }, so mapper's save never changes.
-- An area with no colour of its own gets one from a fixed palette, picked
-- by its name, so it is the same every session.
local M = {}

local DEFAULTS = {
  names = "hover",     -- "hover": where you stand and point; "all"; "off"
  borders = true,      -- exits into another area: a line and its name; rooms outlined
  waypoints = true,    -- waypoint and place names
  stairs = true,       -- ^ and v on rooms with stairs
  kinds = true,        -- shop, pub, guild rooms coloured, $ P G inside (shipped map)
  stubs = true,        -- faint stubs for exits never walked
  link_labels = true,  -- commands on hidden and special links
  details = true,      -- the box beside the room under the pointer
  route_preview = true, -- the way a click would walk, drawn on the map
  interiors = true,    -- small interiors (towers, shops) beside their door, not as submaps
  legend = true,       -- neighbouring areas as letters at their exits, named in a legend
  high_mortal = false, -- walks and made routes may take ways only high mortals pass
}
local NAME_MODES = { "hover", "all", "off" }

-- Readable on the dark map, apart from each other and from the room grey.
local PALETTE = {
  { r = 230, g = 120, b = 90 }, { r = 110, g = 200, b = 120 }, { r = 100, g = 160, b = 240 },
  { r = 225, g = 190, b = 80 }, { r = 200, g = 120, b = 220 }, { r = 90, g = 205, b = 205 },
  { r = 240, g = 150, b = 180 }, { r = 170, g = 210, b = 90 }, { r = 150, g = 130, b = 240 },
  { r = 230, g = 160, b = 60 },
}
local NAMED = {
  red = { r = 225, g = 80, b = 70 }, green = { r = 90, g = 200, b = 100 },
  blue = { r = 90, g = 140, b = 240 }, yellow = { r = 230, g = 210, b = 70 },
  orange = { r = 240, g = 150, b = 50 }, purple = { r = 170, g = 110, b = 230 },
  pink = { r = 240, g = 140, b = 190 }, cyan = { r = 80, g = 210, b = 220 },
  white = { r = 235, g = 235, b = 235 }, grey = { r = 150, g = 150, b = 150 },
  gray = { r = 150, g = 150, b = 150 }, brown = { r = 170, g = 120, b = 70 },
}

local values, colours = {}, {}
-- Daily backups of the map, newest first: {day, at, data} (mapper's
-- save_data). Kept here, in the atlas's own store: the plugin sandbox has
-- no file access, and the map's own file stays small.
local backups = {}
M.BACKUPS_KEPT = 3
-- Routes '/atlas routes make' made (atlas_autoroutes), registered again
-- each session: {hub, name, room, path, back}.
local autoroutes = {}
-- The Hell cube's words for this week (atlas_hell export): {week, words}.
local hell = {}

local function save()
  if not (store and store.set and store.save) then return end
  local s = {}
  for k, v in pairs(values) do s[k] = v end
  store.set({ settings = s, colours = colours, backups = backups, autoroutes = autoroutes,
    hell = hell })
  store.save()
end

-- Read the store; anything missing or of the wrong type takes its default.
function M.load()
  values, colours, backups, autoroutes, hell = {}, {}, {}, {}, {}
  local data = {}
  if store and store.load and store.get then
    store.load()
    data = store.get() or {}
  end
  local s = type(data.settings) == "table" and data.settings or {}
  for k, v in pairs(DEFAULTS) do
    values[k] = type(s[k]) == type(v) and s[k] or v
  end
  for _, bk in ipairs(type(data.backups) == "table" and data.backups or {}) do
    if type(bk) == "table" and type(bk.day) == "string" and type(bk.data) == "table" then
      backups[#backups + 1] = bk
    end
  end
  for _, r in ipairs(type(data.autoroutes) == "table" and data.autoroutes or {}) do
    if type(r) == "table" and type(r.name) == "string" and type(r.path) == "string" then
      autoroutes[#autoroutes + 1] = r
    end
  end
  if type(data.hell) == "table" then hell = data.hell end
  for name, c in pairs(type(data.colours) == "table" and data.colours or {}) do
    if type(c) == "table" and tonumber(c.r) and tonumber(c.g) and tonumber(c.b) then
      colours[name] = { r = c.r, g = c.g, b = c.b }
    end
  end
end

-- The Hell cube's words kept from this week (atlas_hell export).
function M.hell() return hell end

function M.set_hell(t)
  hell = type(t) == "table" and t or {}
  save()
end

-- The routes made by '/atlas routes make'.
function M.autoroutes()
  return autoroutes
end

function M.set_autoroutes(list)
  autoroutes = type(list) == "table" and list or {}
  save()
end

-- The backups, newest first: {day, at, data}.
function M.backups()
  return backups
end

-- Keep `data` as the backup of `day`, unless that day has one; only the
-- newest BACKUPS_KEPT stay. True when one was kept.
function M.add_backup(day, at, data)
  if backups[1] and backups[1].day == day then return false end
  table.insert(backups, 1, { day = day, at = at, data = data })
  while #backups > M.BACKUPS_KEPT do table.remove(backups) end
  save()
  return true
end

function M.get(key)
  local v = values[key]
  if v == nil then v = DEFAULTS[key] end
  return v
end

function M.set(key, value)
  if DEFAULTS[key] == nil then return false end
  values[key] = value
  save()
  return true
end

function M.toggle(key)
  return M.set(key, not M.get(key))
end

-- Room names: hover -> all -> off -> hover.
function M.cycle(key)
  if key ~= "names" then return M.toggle(key) end
  local now = M.get("names")
  for i, mode in ipairs(NAME_MODES) do
    if mode == now then return M.set("names", NAME_MODES[i % #NAME_MODES + 1]) end
  end
  return M.set("names", "hover")
end

local function hash(name)
  local h = 0
  for i = 1, #name do h = (h * 31 + name:byte(i)) % 1000003 end
  return h
end

local function palette_index(c)
  for i, p in ipairs(PALETTE) do
    if p.r == c.r and p.g == c.g and p.b == c.b then return i end
  end
end

-- Area `name`'s colour {r, g, b, a}: its own, else its palette colour.
function M.colour_for(name)
  local c = colours[name] or PALETTE[hash(tostring(name)) % #PALETTE + 1]
  return { r = c.r, g = c.g, b = c.b, a = 255 }
end

-- Set area `name`'s colour from a name ("red") or "#rrggbb"; nil clears it.
-- False for a colour it does not know.
function M.set_colour(name, spec)
  if spec == nil then
    colours[name] = nil
    save()
    return true
  end
  spec = tostring(spec):lower()
  local c = NAMED[spec]
  local r, g, b = spec:match("^#?(%x%x)(%x%x)(%x%x)$")
  if r then c = { r = tonumber(r, 16), g = tonumber(g, 16), b = tonumber(b, 16) } end
  if not c then return false end
  colours[name] = { r = c.r, g = c.g, b = c.b }
  save()
  return true
end

-- Step area `name` to the next palette colour.
function M.next_colour(name)
  local i = palette_index(M.colour_for(name)) or 0
  local c = PALETTE[i % #PALETTE + 1]
  colours[name] = { r = c.r, g = c.g, b = c.b }
  save()
end

-- The colour names set_colour knows, sorted, for help text.
function M.colour_names()
  local out = {}
  for k in pairs(NAMED) do if k ~= "gray" then out[#out + 1] = k end end
  table.sort(out)
  return out
end


return M
