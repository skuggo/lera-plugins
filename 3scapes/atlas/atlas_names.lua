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

-- The shipped map (atlas_mudmap), once given: two areas that would show
-- the same name are told apart by whose folder they are in.
local shipped, clashes = nil, nil
function M.set_shipped(mm)
  shipped, clashes = mm, nil
end

-- Plain names more than one shipped area shows.
local function clash_set()
  if clashes then return clashes end
  clashes = {}
  local seen = {}
  for _, n in ipairs(shipped and shipped.area_names and shipped.area_names() or {}) do
    local p = M.plain(n)
    if seen[p] then clashes[p] = true end
    seen[p] = true
  end
  return clashes
end

-- Area `name` as shown: your own name for it, else its plain name, with
-- its owner added when another area shows the same ("Grocery Store
-- (Tuesdai)"). `m` is the mapper (may be nil).
function M.label(m, name)
  local a = m and m.get_area and m.get_area(name)
  if a and a.display then return a.display end
  local p = M.plain(name)
  local owner = shipped and shipped.area_owner and clash_set()[p] and shipped.area_owner(name)
  return owner and (p .. " (" .. owner .. ")") or p
end

return M
