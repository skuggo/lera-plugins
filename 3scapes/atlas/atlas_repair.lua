-- atlas_repair: what may be wrong with an area's map, and the safe fixes.
--
-- check(area) lists problems as {text, fix}: `fix` is set only for the safe
-- ones (dropping a waypoint, a learned link or an exit that points at no
-- room), which '/atlas check fix' applies. The rest only report, with the
-- command that would mend them, because only you can tell which side of a
-- disagreement is right. Every fix goes through mapper's repairs, so
-- '/atlas undo' takes it back.
local M = {}

local REVERSE = { n = "s", s = "n", e = "w", w = "e", ne = "sw", sw = "ne", nw = "se", se = "nw",
  u = "d", d = "u", up = "down", down = "up", ["in"] = "out", out = "in" }

local function mapper()
  return plugin.get("mapper")
end

local function sorted_ids(a)
  local ids = {}
  for id in pairs(a.rooms) do ids[#ids + 1] = id end
  table.sort(ids)
  return ids
end

local function sorted_dirs(room)
  local dirs = {}
  for dir in pairs(room.connections or {}) do dirs[#dirs + 1] = dir end
  table.sort(dirs)
  return dirs
end

-- Waypoints on rooms no longer on the map.
local function lost_waypoints(m, out)
  for _, wp in ipairs(m.list_waypoints and m.list_waypoints() or {}) do
    if not wp.place and not m.get_room(wp.room_id) and m.remove_waypoint then
      out[#out + 1] = { text = "waypoint " .. wp.name .. " is on a room no longer mapped",
        fix = function() return m.remove_waypoint(wp.name) end }
    end
  end
end

-- Learned links out of use (failed twice) or into rooms no longer mapped.
local function bad_links(m, ids, out)
  for _, id in ipairs(ids) do
    local room = m.get_room(id)
    for _, l in ipairs(m.links and m.links(id) or {}) do
      local why = not m.get_room(l.to) and "leads to a room no longer mapped"
        or (l.usable == false and (l.fails or 0) > 0 and "failed twice") or nil
      if why then
        out[#out + 1] = { text = room.name .. ": learned link '" .. l.command .. "' " .. why,
          fix = function() return m.delete_link(id, l.to) end }
      end
    end
  end
end

-- An exit and the way back that disagree: A's east leads to B, but B's
-- west leads to C, not A. One of the two was recorded wrong.
local function disagreements(m, a, ids, out)
  for _, id in ipairs(ids) do
    local room = m.get_room(id)
    for _, dir in ipairs(sorted_dirs(room)) do
      local dest = m.get_room(room.connections[dir])
      local back = REVERSE[dir]
      local other = dest and back and dest.connections and dest.connections[back]
      if other and other ~= id and m.get_room(other) and id < (room.connections[dir]) then
        out[#out + 1] = { text = string.format("%s %s leads to %s, but its %s leads to %s, "
          .. "not back (stand in the wrong one: /atlas room exit <dir> forget)",
          room.name, dir, dest.name, back, m.get_room(other).name) }
      end
    end
  end
end

-- Groups split from a generic area ("Unknown: ...") that an exit joins to
-- another group of the same: probably one place.
local function touching_groups(m, a, ids, out)
  local told = {}
  for _, id in ipairs(ids) do
    local room = m.get_room(id)
    if room.raw_area then
      for _, dir in ipairs(sorted_dirs(room)) do
        local dest = m.get_room(room.connections[dir])
        if dest and dest.raw_area == room.raw_area and dest.area ~= room.area
            and not told[dest.area] then
          told[dest.area] = true
          out[#out + 1] = { text = "an exit joins this area to " .. dest.area
            .. " (to join them: stand there, /atlas room move " .. room.area .. " group)" }
        end
      end
    end
  end
end

-- Rooms of this area with the same name and the same exits, side by side:
-- maybe one room recorded twice.
local function doubles(m, ids, out)
  local by = {}
  for _, id in ipairs(ids) do
    local room = m.get_room(id)
    local exits = {}
    for _, d in ipairs(room.exits or {}) do exits[#exits + 1] = d end
    table.sort(exits)
    local key = room.name .. "|" .. table.concat(exits, ",")
    by[key] = by[key] or {}
    table.insert(by[key], id)
  end
  local keys = {}
  for key in pairs(by) do keys[#keys + 1] = key end
  table.sort(keys)
  for _, key in ipairs(keys) do
    local list = by[key]
    if #list > 1 and #list <= 3 then
      local adjacent = false
      for _, x in ipairs(list) do
        for _, dest in pairs(m.get_room(x).connections or {}) do
          for _, y in ipairs(list) do if dest == y then adjacent = true end end
        end
      end
      if not adjacent then
        out[#out + 1] = { text = string.format("%d rooms named %s with the same exits (ids %s): "
          .. "maybe one place; '/atlas room forget' drops a wrong one",
          #list, m.get_room(list[1]).name, table.concat(list, ", ")) }
      end
    end
  end
end

-- The problems in area `name`'s map; {} when there are none.
function M.check(name)
  local m = mapper()
  local a = m and m.get_area and m.get_area(name)
  if not a then return {} end
  local ids = sorted_ids(a)
  local out = {}
  lost_waypoints(m, out)
  bad_links(m, ids, out)
  disagreements(m, a, ids, out)
  touching_groups(m, a, ids, out)
  doubles(m, ids, out)
  return out
end

-- Apply the safe fixes among `problems`. Returns how many were made.
function M.fix(problems)
  local n = 0
  for _, p in ipairs(problems or {}) do
    if p.fix and p.fix() then n = n + 1 end
  end
  return n
end

return M
