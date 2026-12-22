-- atlas_hover: what the details strip under the map says about a room (the
-- one under the pointer, else the one you stand in).
--
-- Name and area, the description the mapper read from the game's text
-- (wrapped, at most DESC_LINES lines), the exits with the ones never walked
-- marked, monsters seen there and how long ago, your note, when you were
-- last there, and the way there from where you stand. Each line is
-- {text, colour key}; atlas_view draws them.
local M = {}
local area_names = require("atlas_names")

-- The box's width in cells, its frame included.
M.WIDTH = 46
local TEXT_W = M.WIDTH - 4
local DESC_LINES = 6
local SEEN_SHOWN = 4

-- `text` broken into lines of at most `w` characters, on spaces where it
-- can; a word longer than a line is cut.
-- What the map knows a room is, in words (mapper.shipped_kind).
M.KIND_TEXT = { shop = "A shop.", pub = "A pub.", guild = "A guild or advancement room." }

function M.wrap(text, w)
  local out, line = {}, ""
  for word in tostring(text or ""):gmatch("%S+") do
    while #word > w do
      if line ~= "" then out[#out + 1] = line; line = "" end
      out[#out + 1] = word:sub(1, w)
      word = word:sub(w + 1)
    end
    if line == "" then line = word
    elseif #line + 1 + #word <= w then line = line .. " " .. word
    else out[#out + 1] = line; line = word end
  end
  if line ~= "" then out[#out + 1] = line end
  return out
end

-- How long ago `seconds` was, in words.
function M.ago(seconds)
  seconds = math.max(0, math.floor(seconds or 0))
  if seconds < 60 then return "just now" end
  if seconds < 3600 then return math.floor(seconds / 60) .. "m ago" end
  if seconds < 86400 then return math.floor(seconds / 3600) .. "h ago" end
  return math.floor(seconds / 86400) .. "d ago"
end

local function add(out, text, colour)
  out[#out + 1] = { text = text, colour = colour or "text" }
end

local function add_wrapped(out, text, colour, most, w)
  w = w or TEXT_W
  local lines = M.wrap(text, w)
  for i, l in ipairs(lines) do
    if most and i > most then
      out[#out].text = out[#out].text:sub(1, w - 3) .. "..."
      break
    end
    add(out, l, colour)
  end
end

-- The exits line: each exit, those never walked (their room unknown)
-- marked with "?".
-- How an exit is named, (room id, dir, dest) -> text or nil: the Hell
-- cube's "north (yonder)". Set by the atlas.
local label_hook = nil
function M.set_exit_label(fn) label_hook = fn end

local function exits_text(m, room)
  local dirs = {}
  for _, dir in ipairs(room.exits or {}) do dirs[#dirs + 1] = dir end
  if #dirs == 0 then
    for dir in pairs(room.connections or {}) do dirs[#dirs + 1] = dir end
    table.sort(dirs)
  end
  if #dirs == 0 then return "Exits: none listed" end
  local parts, left = {}, 0
  for _, dir in ipairs(dirs) do
    local dest = room.connections and room.connections[dir]
    local name = label_hook and dest and label_hook(room.id, dir, dest) or dir
    if dest and m.get_room(dest) then
      parts[#parts + 1] = name
    else
      parts[#parts + 1] = name .. "?"
      left = left + 1
    end
  end
  return "Exits: " .. table.concat(parts, ", ")
    .. (left > 0 and ("  (? = not walked yet)") or "")
end

-- The monsters seen in `room`, newest first, with how long ago.
local function seen_text(room, now)
  local names = {}
  for name in pairs(room.seen or {}) do names[#names + 1] = name end
  if #names == 0 then return nil end
  table.sort(names, function(a, b)
    if room.seen[a] ~= room.seen[b] then return room.seen[a] > room.seen[b] end
    return a < b
  end)
  local parts = {}
  for i = 1, math.min(SEEN_SHOWN, #names) do
    parts[#parts + 1] = names[i] .. " (" .. M.ago(now - room.seen[names[i]]) .. ")"
  end
  if #names > SEEN_SHOWN then parts[#parts + 1] = "+" .. (#names - SEEN_SHOWN) .. " more" end
  return "Seen: " .. table.concat(parts, ", ")
end

-- The lines for room `id`. opts.now is the time, opts.current the room you
-- stand in, opts.route the way there (atlas_route.find's result, false when
-- there is none, nil when not worked out), opts.width the line width and
-- opts.desc_lines how many lines the description may take.
function M.lines(m, id, opts)
  opts = opts or {}
  local room = m and m.get_room(id)
  if not room then return {} end
  local w = opts.width or TEXT_W
  local now = opts.now or 0
  local out = {}
  local area = m.get_area and room.area and m.get_area(room.area)
  local area_name = area and area.display or area_names.plain(room.area) or "Ungrouped"
  if opts.width then
    -- A wide strip: name, area and where you stand to it on one line, so
    -- nothing that matters falls off the bottom.
    local where
    if id == opts.current then where = "you are here"
    elseif opts.route then
      local steps = #opts.route.steps
      where = "click to walk: " .. steps .. (steps == 1 and " step" or " steps")
    elseif opts.route == false then where = "no known way there"
    end
    if (room.last_seen or 0) > 0 and id ~= opts.current then
      where = (where and where .. ", " or "") .. "last here " .. M.ago(now - room.last_seen)
    end
    add(out, ((room.name or "?") .. "  -  " .. area_name
      .. (where and ("   (" .. where .. ")") or "")):sub(1, w), "title")
  else
    add(out, (room.name or "?"):sub(1, w), "title")
    add(out, area_name:sub(1, w), "muted")
  end
  if opts.marks then add(out, ("Marked: " .. opts.marks):sub(1, w), "route") end
  if room.desc then
    add_wrapped(out, room.desc, "text", opts.desc_lines or DESC_LINES, w)
  else
    add(out, "No description yet: look here to record it.", "muted")
  end
  add_wrapped(out, exits_text(m, room), "text", nil, w)
  local seen = seen_text(room, now)
  if seen then add_wrapped(out, seen, "monster", 2, w) end
  if room.note then add_wrapped(out, "Note: " .. room.note, "note", 3, w) end
  local kind = m.shipped_kind and M.KIND_TEXT[m.shipped_kind(id) or ""]
  if kind then add(out, kind:sub(1, w), "note") end
  local about = m.shipped_about and m.shipped_about(id)
  if about then add_wrapped(out, "Map: " .. about, "muted", 3, w) end
  if opts.width then return out end
  if id == opts.current then
    add(out, "You are here.", "here")
  else
    if (room.last_seen or 0) > 0 then add(out, "Last here " .. M.ago(now - room.last_seen), "muted") end
    if opts.route then
      local n = #opts.route.steps
      add(out, "Click to walk: " .. n .. (n == 1 and " step" or " steps"), "route")
    elseif opts.route == false then
      add(out, "No known way there from here.", "muted")
    end
  end
  return out
end

return M
