-- Shared test stubs for the atlas tests: a `ui` that records the vector
-- drawing calls (ui.line / ui.polygon / ui.label) so a test can count and
-- inspect what a view drew. Usage:
--   local stubs = dofile("tests/atlas_stubs.lua")
--   ui = stubs.ui()          -- install; stubs.drawn() lists recorded calls
local M = {}

local drawn = {}

-- A fresh recording `ui`; `vectors = false` leaves the drawing calls out,
-- the way a terminal without the GUI layer sees it.
function M.ui(opts)
  drawn = {}
  local u = {
    box = function() end,
    text = function() end,
    fill = function() end,
    rect = function(x, y, w, h) return { x = x, y = y, w = w, h = h } end,
  }
  if not (opts and opts.vectors == false) then
    u.line = function(rect, x0, y0, x1, y1, o)
      drawn[#drawn + 1] = { kind = "line", rect = rect, x0 = x0, y0 = y0, x1 = x1, y1 = y1,
        opts = o or {} }
    end
    u.polygon = function(rect, pts, o)
      if #pts < 6 then error("ui.polygon needs at least three x, y points") end
      drawn[#drawn + 1] = { kind = "polygon", rect = rect, pts = pts, opts = o or {} }
    end
    u.label = function(rect, x, y, text, o)
      drawn[#drawn + 1] = { kind = "label", rect = rect, x = x, y = y, text = text,
        opts = o or {} }
    end
  end
  return u
end

-- Every call recorded since the last M.ui(), optionally only one kind.
function M.drawn(kind)
  if not kind then return drawn end
  local out = {}
  for _, d in ipairs(drawn) do
    if d.kind == kind then out[#out + 1] = d end
  end
  return out
end

function M.clear()
  drawn = {}
end

return M
