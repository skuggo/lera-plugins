-- atlas_library: every mapped area, searchable, with export and import.
--
-- Each entry carries its room count, the share of its rooms explored
-- (visited rooms against those plus the rooms seen through an exit), its
-- last visit, map mode, notes and submaps. Picking one pins it in the atlas
-- panel. An export is a plain Lua table literal; import reads it back with
-- a parser that accepts only tables, strings, numbers and booleans, so a
-- map file can never run code.
local layout = require("atlas_layout")
local rating = require("atlas_rating")
local area_names = require("atlas_names")

local M = {}

local function mapper()
  return plugin.get("mapper")
end

local query = nil   -- the library popup's search
local ROOMS_SHOWN = 40   -- room matches listed under a search
-- How the areas are ordered: "visit" (last visited first), "name", or for a
-- wizard "level" (the shipped map's level, low first, none last).
local sort_by = "visit"
local SORTS = { visit = true, level = "wizard", name = true }
local shown_rows = {}
local offset = 0     -- rows scrolled off the top
local visible = 1    -- rows the popup has room for

-- Visited rooms against visited plus seen-through-an-exit, and how many
-- exits lead to a room never visited. Rooms only the shipped map knows are
-- not visited; when it knows the whole area (`total` rooms), the share is
-- of those and what is left is the rooms not yet walked.
local function explored(m, a, total)
  local visited, seen = 0, {}
  for id in pairs(a.rooms) do
    local room = m.get_room(id)
    if room and not room.shipped then
      visited = visited + 1
      for _, dest in pairs(room.connections or {}) do
        if not a.rooms[dest] and not m.get_room(dest) then seen[dest] = true end
      end
    end
  end
  if total and total > 0 then
    total = math.max(total, visited)
    return visited / total, total - visited
  end
  local unvisited = 0
  for _ in pairs(seen) do unvisited = unvisited + 1 end
  if visited + unvisited == 0 then return 0, 0 end
  return visited / (visited + unvisited), unvisited
end

-- The list entry of a shipped area you have not walked, from the index
-- alone: its file is not read just to list it.
local function index_entry(name, total, level)
  return { name = name, rooms = total, explored = 0, left = total, last_seen = 0,
    mode = "map", submaps = {}, submap_keys = {}, level = level }
end

-- A wizard's search of "20-40" or "25" is a level range, not a name.
local function level_range(q)
  if not rating.is_wizard() then return nil end
  local lo, hi = (q or ""):match("^%s*(%d+)%s*%-%s*(%d+)%s*$")
  if not lo then lo = (q or ""):match("^%s*(%d+)%s*$"); hi = lo end
  if not lo then return nil end
  lo, hi = tonumber(lo), tonumber(hi)
  if lo > hi then lo, hi = hi, lo end
  return lo, hi
end

-- Area `name`'s { realm =, creator = } from the shipped map, or nil.
local function info_of(m, name)
  return m and m.shipped_info and m.shipped_info(name) or nil
end

-- Whether area `a` matches `q` by name, display name, notes, or the realm
-- and creator in `info` (from info_of).
local function matches(a, q, info)
  if not q or q == "" then return true end
  q = q:lower()
  -- Not ipairs over {name, display, notes}: a missing display name would
  -- end the loop before the notes.
  for _, key in ipairs({ "name", "display", "notes" }) do
    local field = a[key]
    if type(field) == "string" and field:lower():find(q, 1, true) then return true end
  end
  for _, key in ipairs({ "realm", "creator" }) do
    local field = info and info[key]
    if type(field) == "string" and field:lower():find(q, 1, true) then return true end
  end
  return false
end

-- The areas matching `q` (name, display name or notes), last visited first.
function M.entries(q)
  local m = mapper()
  if not m or not m.areas then return {} end
  local out = {}
  local lo, hi = level_range(q)
  for _, name in ipairs(m.areas()) do
    local level = m.shipped_level and m.shipped_level(name) or nil
    local total = m.shipped_room_count and m.shipped_room_count(name) or nil
    local own = not m.has_own_area or m.has_own_area(name)
    local wanted = true
    -- Shipped Unknown groups you never walked (a room or two each, mostly
    -- workrooms) show only when searched for.
    if not own and name:sub(1, 9) == "Unknown: " and (not q or q == "") then wanted = false end
    if lo then wanted = level ~= nil and level >= lo and level <= hi end
    local a
    if wanted and not own and total then
      -- Never walked: listed by name from the index, its file left unread.
      if lo or matches({ name = name }, q, info_of(m, name)) then out[#out + 1] = index_entry(name, total, level) end
    elseif wanted then
      a = m.get_area(name)
      if a and not lo and not matches(a, q, info_of(m, name)) then a = nil end
    end
    if a then
      local count = 0
      for _ in pairs(a.rooms) do count = count + 1 end
      local subs, keys, by_label = {}, {}, {}
      local l = count > 0 and layout.build(name)
      for key, info in pairs(l and l.submaps or {}) do
        subs[#subs + 1] = info.label
        by_label[info.label] = key
      end
      table.sort(subs)
      for i, label in ipairs(subs) do keys[i] = by_label[label] end
      local share, left = explored(m, a, total)
      out[#out + 1] = { name = name, display = a.display, rooms = count,
        explored = share, left = left, last_seen = a.last_seen or 0, mode = a.mode,
        notes = a.notes, submaps = subs, submap_keys = keys, rating = a.rating,
        level = level }
    end
  end
  table.sort(out, function(x, y)
    if sort_by == "level" then
      local lx, ly = x.level or math.huge, y.level or math.huge
      if lx ~= ly then return lx < ly end
    elseif sort_by == "visit" and x.last_seen ~= y.last_seen then
      return x.last_seen > y.last_seen
    end
    return x.name < y.name
  end)
  return out
end

-- Order the list by `how` ("visit", "name", a wizard's "level"); false for
-- another.
function M.set_sort(how)
  if not SORTS[how] or (SORTS[how] == "wizard" and not rating.is_wizard()) then return false end
  sort_by = how
  offset = 0
  return true
end

function M.sort()
  return sort_by
end

-- "42 rooms, 85% explored, 3 exits left, Chaos, by Isaiah":
-- area `name` in one line, for the map's title; nil for an area not mapped.
function M.summary(name)
  local m = mapper()
  local a = m and m.get_area and m.get_area(name)
  if not a then return nil end
  local count = 0
  for _ in pairs(a.rooms) do count = count + 1 end
  local share, left = explored(m, a)
  local out = count .. " rooms, " .. math.floor(share * 100 + 0.5) .. "% explored"
  if left > 0 then out = out .. ", " .. left .. (left == 1 and " exit" or " exits") .. " left" end
  local info = info_of(m, name)
  if info and info.realm then out = out .. ", " .. info.realm end
  if info and info.creator then out = out .. ", by " .. info.creator end
  return out
end

-- Bring area `name` (and `submap`) up in the atlas panel and keep it there.
function M.pick(name, submap)
  local atlas = plugin.get("atlas") or (rawget(_G, "package") and rawget(_G, "package").loaded["init"])
  if atlas and atlas.pin then atlas.pin(name, submap) end
  -- The library popup is in the map's place: bring the map back.
  if atlas and atlas.open then atlas.open() end
end

-- Bring room `id` up in the atlas panel, centred, its box showing.
function M.pick_room(id)
  local atlas = plugin.get("atlas") or (rawget(_G, "package") and rawget(_G, "package").loaded["init"])
  if atlas and atlas.focus then atlas.focus(id) end
  if atlas and atlas.open then atlas.open() end
end

function M.forget(name)
  local m = mapper()
  return m and m.forget_area and m.forget_area(name) or false
end

-- Export ----------------------------------------------------------------

-- One line, so it can be pasted into a command: no newlines between
-- entries, and a newline inside a string written as \n.
local function serialize(v, indent, out)
  local t = type(v)
  if t == "string" then
    out[#out + 1] = (string.format("%q", v):gsub("\\\n", "\\n"))
  elseif t == "number" or t == "boolean" then
    out[#out + 1] = tostring(v)
  elseif t == "table" then
    local keys = {}
    for k in pairs(v) do keys[#keys + 1] = k end
    table.sort(keys, function(a, b)
      if type(a) == type(b) then return a < b end
      return type(a) == "number"
    end)
    out[#out + 1] = "{"
    for _, k in ipairs(keys) do
      local kv = v[k]
      local kt, vt = type(k), type(kv)
      if (kt == "string" or kt == "number") and vt ~= "function" and vt ~= "userdata" then
        out[#out + 1] = "["
        serialize(k, "", out)
        out[#out + 1] = "]="
        serialize(kv, "", out)
        out[#out + 1] = ","
      end
    end
    out[#out + 1] = "}"
  else
    out[#out + 1] = "nil"
  end
end

-- Area `name` as text to save or share; nil when there is no such area.
function M.export(name)
  local m = mapper()
  local data = m and m.export_area and m.export_area(name)
  if not data then return nil end
  local out = {}
  serialize(data, "", out)
  return table.concat(out)
end

-- Import: a parser for plain data only ------------------------------------

local function parser(text)
  local pos = 1
  local p = {}
  local function skip()
    while true do
      local s, e = text:find("^%s+", pos)
      if s then pos = e + 1 end
      local c1, c2 = text:find("^%-%-[^\n]*", pos)
      if c1 then pos = c2 + 1 elseif not s then return end
    end
  end
  local function fail(what) error({ atlas_parse = what .. " at " .. pos }, 0) end
  function p.value()
    skip()
    local c = text:sub(pos, pos)
    if c == "{" then return p.table() end
    if c == '"' or c == "'" then return p.string() end
    local num = text:match("^%-?%d+%.?%d*[eE]?[%-+]?%d*", pos)
    if num and num ~= "" and num ~= "-" then
      pos = pos + #num
      return tonumber(num) or fail("bad number")
    end
    for word, val in pairs({ ["true"] = true, ["false"] = false }) do
      if text:sub(pos, pos + #word - 1) == word then
        pos = pos + #word
        return val
      end
    end
    fail("unexpected input")
  end
  function p.string()
    local q = text:sub(pos, pos)
    local out = {}
    pos = pos + 1
    while pos <= #text do
      local c = text:sub(pos, pos)
      if c == q then
        pos = pos + 1
        return table.concat(out)
      elseif c == "\\" then
        local n = text:sub(pos + 1, pos + 1)
        local esc = { n = "\n", t = "\t", r = "\r", ["\\"] = "\\", ['"'] = '"', ["'"] = "'",
          ["\n"] = "\n" }
        local d = text:match("^%d%d?%d?", pos + 1)
        if d then
          out[#out + 1] = string.char(tonumber(d) % 256)
          pos = pos + 1 + #d
        elseif esc[n] then
          out[#out + 1] = esc[n]
          pos = pos + 2
        else
          fail("bad escape")
        end
      else
        out[#out + 1] = c
        pos = pos + 1
      end
    end
    fail("unfinished string")
  end
  function p.table()
    pos = pos + 1
    local t, n = {}, 0
    while true do
      skip()
      local c = text:sub(pos, pos)
      if c == "}" then
        pos = pos + 1
        return t
      end
      local key
      if c == "[" then
        pos = pos + 1
        key = p.value()
        skip()
        if text:sub(pos, pos) ~= "]" then fail("expected ]") end
        pos = pos + 1
        skip()
        if text:sub(pos, pos) ~= "=" then fail("expected =") end
        pos = pos + 1
      else
        local ident = text:match("^[%a_][%w_]*", pos)
        local after = ident and text:match("^%s*=", pos + #ident)
        if ident and after and ident ~= "true" and ident ~= "false" then
          key = ident
          pos = pos + #ident + #after
        end
      end
      local v = p.value()
      if key == nil then
        n = n + 1
        key = n
      end
      t[key] = v
      skip()
      local sep = text:sub(pos, pos)
      if sep == "," or sep == ";" then pos = pos + 1 elseif sep ~= "}" then fail("expected , or }") end
    end
  end
  function p.parse()
    local v = p.value()
    skip()
    if pos <= #text then fail("trailing input") end
    return v
  end
  return p
end

-- Read an export back in. Returns the area name, or nil and why.
function M.import(text)
  if type(text) ~= "string" then return nil, "nothing to import" end
  local ok, data = pcall(function() return parser(text).parse() end)
  if not ok then
    return nil, type(data) == "table" and data.atlas_parse or tostring(data)
  end
  local m = mapper()
  if not m or not m.import_area then return nil, "mapper is not loaded" end
  -- A whole map: every area in it, merged one by one.
  if type(data) == "table" and data.format == "atlas-areas" and type(data.areas) == "table" then
    local names, added, merged = {}, 0, 0
    for _, area in ipairs(data.areas) do
      local name, a, mg = m.import_area(area)
      if name then
        names[#names + 1] = name
        added, merged = added + (a or 0), merged + (mg or 0)
      end
    end
    if #names == 0 then return nil, "no areas in the file" end
    return #names .. " areas", added, merged
  end
  return m.import_area(data)
end

-- Every area as text to save or share.
function M.export_all()
  local m = mapper()
  local data = m and m.export_all and m.export_all()
  if not data then return nil end
  local out = {}
  serialize(data, "", out)
  return table.concat(out)
end

-- The library popup -------------------------------------------------------

function M.set_query(q)
  query = q
  offset = 0
end

-- The popup's wheel: move the list by `lines`, keeping a full page shown.
function M.scroll(lines)
  local most = math.max(0, #shown_rows - visible)
  offset = math.max(0, math.min(most, offset + math.floor(lines or 0)))
  if ui and ui.dirty then ui.dirty() end
end

function M.rows()
  return shown_rows
end

local function age(seconds, last)
  if not last or last <= 0 then return "never" end
  if seconds < 3600 then return math.floor(seconds / 60) .. "m" end
  if seconds < 86400 then return math.floor(seconds / 3600) .. "h" end
  return math.floor(seconds / 86400) .. "d"
end

-- The Resets column: when what you walk in an area stops holding.
local RESETS = { visit = "per visit", boot = "reboot", reset = "on reset", time = "timer",
  changes = "changes" }

-- The Map column: how the atlas keeps an area. "map" is an area known
-- only from the shipped index, never walked.
local MAP_WORDS = { map = "unwalked", per_boot = "per boot", dont_map = "off" }

-- Colours (SGR codes) for the list.
local SGR = { header = "1;4", dim = "90", name = "97", sub = "36", green = "32",
  yellow = "33", cyan = "96", magenta = "35", match = "1" }

local function paint(code, text)
  return code and ("\27[" .. code .. "m" .. text .. "\27[0m") or text
end

-- `text` cut or padded to `n` cells (UTF-8 aware), right-aligned with `right`.
local function fit(text, n, right)
  local out, used = {}, 0
  for ch in tostring(text):gmatch("[%z\1-\127\194-\244][\128-\191]*") do
    if used >= n then break end
    out[#out + 1] = ch
    used = used + 1
  end
  local pad = string.rep(" ", n - used)
  return right and (pad .. table.concat(out)) or (table.concat(out) .. pad)
end

-- How full an area is explored, as a colour.
local function seen_colour(share)
  if share >= 0.995 then return SGR.green end
  if share >= 0.5 then return SGR.cyan end
  if share > 0 then return SGR.yellow end
  return SGR.dim
end

-- One row from its cells { text, width, right, colour }: the plain text
-- (for clicks and tests) and the coloured one.
local function row_of(cells)
  local plain, ansi = {}, {}
  for i, c in ipairs(cells) do
    local t = c.width and fit(c.text, c.width, c.right) or tostring(c.text)
    plain[i], ansi[i] = t, paint(c.colour, t)
  end
  return table.concat(plain, " "), table.concat(ansi, " ")
end

-- The cells of area `e`'s line, its name `nw` cells wide.
local function area_cells(m, e, nw, wiz, now)
  local kind = m and m.area_changes and m.area_changes(e.name)
  local walked = e.last_seen and e.last_seen > 0
  local share = math.floor(e.explored * 100 + 0.5)
  local cells = { { text = e.display or area_names.plain(e.name), width = nw,
    colour = walked and SGR.name or SGR.dim } }
  if wiz then cells[#cells + 1] = { text = e.level and ("L" .. e.level) or "", width = 4, right = true } end
  cells[#cells + 1] = { text = e.rooms, width = 5, right = true }
  cells[#cells + 1] = { text = share .. "%", width = 5, right = true,
    colour = seen_colour(e.explored) }
  cells[#cells + 1] = { text = e.left, width = 4, right = true,
    colour = e.left == 0 and SGR.green or nil }
  cells[#cells + 1] = { text = age(now - (e.last_seen or 0), e.last_seen), width = 6,
    right = true, colour = not walked and SGR.dim or (now - e.last_seen < 3600 and SGR.cyan) or nil }
  cells[#cells + 1] = { text = " " .. (RESETS[kind or ""] or "never"), width = 10,
    colour = not kind and SGR.dim or kind == "visit" and SGR.magenta or SGR.yellow }
  cells[#cells + 1] = { text = MAP_WORDS[e.mode] or e.mode, width = 8, colour = SGR.dim }
  if e.notes then cells[#cells + 1] = { text = " " .. e.notes } end
  return cells
end

-- The header row over area lines with names `nw` cells wide.
local function header_of(nw, wiz)
  local cells = { { text = "Area", width = nw } }
  if wiz then cells[#cells + 1] = { text = "Lvl", width = 4, right = true } end
  for _, c in ipairs({ { "Rooms", 5, true }, { "Seen", 5, true }, { "Left", 4, true },
      { "Visit", 6, true }, { " Resets", 10 }, { "Map", 8 } }) do
    cells[#cells + 1] = { text = c[1], width = c[2], right = c[3] }
  end
  local plain = row_of(cells)
  return plain, paint(SGR.header, plain)
end

-- The name column's width: the longest name, between 16 cells and what the
-- popup leaves beside the other columns.
local function name_width(entries, w, wiz)
  local rest = (wiz and 5 or 0) + 6 + 6 + 5 + 7 + 11 + 9
  local longest = 4
  for _, e in ipairs(entries) do
    local n = #(e.display or area_names.plain(e.name)):gsub("[\128-\191]", "")
    if n > longest then longest = n end
  end
  return math.max(16, math.min(longest, w - rest))
end

-- One line per area under a header row: name, a wizard's level (shipped
-- map), rooms, share explored, exits left, last visit, when it resets,
-- how the map is kept, and notes; submaps indented under their area.
-- With a search, the rooms whose name, note, description or monsters seen
-- match follow. `rect` is the popup's inside: the popup draws the frame.
function M.render(rect)
  local x, y, w, h
  if type(rect.x) == "function" then x, y, w, h = rect:x(), rect:y(), rect:w(), rect:h()
  else x, y, w, h = rect.x, rect.y, rect.w, rect.h end
  shown_rows = {}
  local m = mapper()
  local now = lera.time()
  local wiz = rating.is_wizard()
  local entries = M.entries(query)
  local nw = name_width(entries, w, wiz)
  for _, e in ipairs(entries) do
    local text, ansi = row_of(area_cells(m, e, nw, wiz, now))
    shown_rows[#shown_rows + 1] = { name = e.name, text = text, ansi = ansi }
    for i, sub in ipairs(e.submaps) do
      local t = "    > " .. sub
      shown_rows[#shown_rows + 1] = { name = e.name, submap = e.submap_keys[i],
        text = t, ansi = paint(SGR.sub, t) }
    end
  end
  local found = query and m and m.search_rooms and m.search_rooms(query) or {}
  if #found > 0 then
    local t = "Rooms matching '" .. query .. "':"
    shown_rows[#shown_rows + 1] = { text = t, ansi = paint(SGR.match, t) }
    for i = 1, math.min(#found, ROOMS_SHOWN) do
      local f = found[i]
      shown_rows[#shown_rows + 1] = { room = f.id,
        text = string.format("  %s (%s): %s", f.name or "?", f.area or "Ungrouped", f.why) }
    end
    if #found > ROOMS_SHOWN then
      local more = "  ... " .. (#found - ROOMS_SHOWN) .. " more"
      shown_rows[#shown_rows + 1] = { text = more, ansi = paint(SGR.dim, more) }
    end
  end
  local header, header_ansi = header_of(nw, wiz)
  M.draw_row(ui.rect(x, y, w, 1), header, header_ansi)
  -- Row i of the list sits on pane row i, under the header.
  visible = math.max(1, h - 1)
  offset = math.max(0, math.min(offset, #shown_rows - visible))
  for i = 1, visible do
    local row = shown_rows[offset + i]
    if not row then break end
    M.draw_row(ui.rect(x, y + i, w, 1), row.text, row.ansi)
  end
end

-- One row, coloured where the client draws ANSI (it stops at the rect's
-- edge), else plain and cut to the rect.
function M.draw_row(r, text, ansi)
  if ansi and ui.text_ansi then
    ui.text_ansi(r, ansi)
  else
    local w = type(r.w) == "function" and r:w() or r.w
    ui.text(r, w and text:sub(1, w) or text)
  end
end

-- A click on a row brings its area up in the panel.
function M.on_pointer(event)
  if event.kind ~= "up" or event.button ~= "left" then return event.kind == "down" end
  local row = event.y >= 1 and event.y <= visible and shown_rows[offset + event.y]
  if row and row.room then
    M.pick_room(row.room)
  elseif row and row.name then
    M.pick(row.name, row.submap)
  end
  return true
end

return M
