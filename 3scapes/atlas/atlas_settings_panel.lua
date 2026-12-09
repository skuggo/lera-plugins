-- atlas_settings_panel: the [Settings] column beside the map, like the
-- tree: one row per display setting (click to change it) and one per area
-- on the map shown (click to step its colour). Drawn with ui.text, rows
-- worked out by rows() so a click maps back to what it changes.
local settings = require("atlas_settings")

local M = {}

M.WIDTH = 30

local NAME_TEXT = { hover = "where you point", all = "all, zoomed in", off = "off" }

local ROWS = {
  { key = "names", label = "Room names" },
  { key = "borders", label = "Area borders" },
  { key = "waypoints", label = "Waypoints" },
  { key = "stairs", label = "Stair marks" },
  { key = "kinds", label = "Shop, pub and guild colours" },
  { key = "stubs", label = "Unwalked exits" },
  { key = "link_labels", label = "Link commands" },
  { key = "details", label = "Room details" },
  { key = "route_preview", label = "Route preview" },
  { key = "interiors", label = "Interiors on the map" },
  { key = "legend", label = "Area letters and legend" },
  { key = "high_mortal", label = "High mortal ways in walks" },
}

-- The panel's rows for a map showing `areas` (this area first, then its
-- neighbours): {text, key} for settings, {text, area} for colours, and
-- plain headings.
function M.rows(areas)
  local out = { { text = "Display" } }
  for _, r in ipairs(ROWS) do
    local v = settings.get(r.key)
    local shown = r.key == "names" and NAME_TEXT[v] or (v and "on" or "off")
    out[#out + 1] = { text = " " .. r.label .. ": " .. shown, key = r.key }
  end
  -- Forget the walked layout of every area seen to change (undoable).
  out[#out + 1] = { text = " Reset all changing areas", action = "reset_changing" }
  out[#out + 1] = { text = "" }
  out[#out + 1] = { text = "Area colours (click)" }
  for _, name in ipairs(areas or {}) do
    out[#out + 1] = { text = " ## " .. name, area = name }
  end
  return out
end

-- A click on row `i` of `rows`: change that setting or colour; an action
-- row returns its action for the atlas to carry out.
function M.click(rows, i)
  local r = rows and rows[i]
  if not r then return false end
  if r.action then return r.action end
  if r.key then return settings.cycle(r.key) end
  if r.area then
    settings.next_colour(r.area)
    return true
  end
  return false
end

-- Draw `rows` in the column at (x, y), w by h cells. An area row's "##"
-- is a swatch in its colour, headings are bold (ui.text_ansi; plain
-- ui.text where it is missing).
function M.render(rows, x, y, w, h)
  for i, r in ipairs(rows) do
    if i > h then break end
    local rect = ui.rect(x, y + i - 1, w, 1)
    local text = r.text
    if ui.text_ansi and r.area then
      local c = settings.colour_for(r.area)
      text = string.format(" \27[38;2;%d;%d;%dm##\27[0m %s", c.r, c.g, c.b, r.area)
      ui.text_ansi(rect, text)
    elseif ui.text_ansi and not r.key and not r.action and r.text ~= "" then
      ui.text_ansi(rect, "\27[1m" .. text .. "\27[0m")
    else
      ui.text(rect, text)
    end
  end
end

return M
