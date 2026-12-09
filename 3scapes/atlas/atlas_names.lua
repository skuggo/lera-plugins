-- atlas_names: how an area's name is shown. The game sends some names with
-- its colour markup ("@hired:Grocery Store@"); the map shows "Grocery
-- Store". A name of your own (/atlas name) wins.
local M = {}

-- `name` without the game's colour markup.
function M.plain(name)
  if type(name) ~= "string" then return name end
  local out = name:gsub("@[%w%+]+:", ""):gsub("@", "")
  return out
end

-- Area `name` as shown: your own name for it, else its plain name.
-- `m` is the mapper (may be nil).
function M.label(m, name)
  local a = m and m.get_area and m.get_area(name)
  return (a and a.display) or M.plain(name)
end

return M
