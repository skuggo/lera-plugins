-- atlas_rating: each area's rating, read from the game's own 'rating'
-- command. No mudlib change: the first time you stand in an area with no
-- rating stored (and are neither fighting nor walking a route), the atlas
-- sends 'rating' once and reads the answer:
--   AREA NAME: <name> [<coder>]
--   AREA RATING -> <words>
--   Monster class range since inception: <low> to <high>
-- ("This area has no rating." and the guild rooms' "Caution is Advised"
-- are kept too). Those lines are taken out of your output, since you did
-- not ask; anything else the command prints goes through. A stored rating
-- is asked again after REFRESH seconds, as the class range grows.
local M = {}

-- How long the answer may take, and how often an area is asked again.
local WAIT = 5
M.REFRESH = 7 * 86400

local asking = nil    -- {area, at, got}: the answer being read
local asked = {}      -- area -> time asked this session (never twice at once)
local wizard = nil    -- true once the game showed this character a level

local function mapper()
  return plugin.get("mapper")
end

-- Whether area `name` should be asked now.
function M.wants(name, now)
  local m = mapper()
  local a = m and m.get_area and m.get_area(name)
  if not a or asking or asked[name] then return false end
  if a.mode == "dont_map" then return false end
  local r = a.rating
  return not r or (now - (r.at or 0)) >= M.REFRESH
end

-- Send 'rating' for area `name`.
function M.ask(name, now)
  asked[name] = now
  asking = { area = name, at = now, got = {} }
  mud.send("rating")
  -- An answer with no boot line (guild rooms, open areas) ends on its own.
  if timer and timer.after then
    timer.after((WAIT + 1) * 1000, function() M.tick(lera.time()) end)
  end
end

local function number(text)
  return tonumber((text or ""):gsub(",", ""), 10)
end

-- Store what was read, if anything.
local function finish()
  local a = asking
  asking = nil
  if not a or not next(a.got) then return end
  local m = mapper()
  a.got.at = a.at
  if m and m.set_area_info then m.set_area_info(a.area, "rating", a.got) end
end

-- One plain output line. True when it was part of the answer, so it is
-- kept out of your output.
function M.on_line(p, now)
  if not asking then return false end
  if now - asking.at > WAIT then
    finish()
    return false
  end
  local got = asking.got
  local name, coder = p:match("AREA NAME:%s*(.-)%s*%[(.-)%]%s*$")
  if name then
    got.name, got.coder = name, coder
    return true
  end
  local words = p:match("AREA RATING%s*%->%s*(.-)%s*$")
  if words then
    -- The guild rooms' line carries the coder in brackets, and a wizard's
    -- carries a recommended level in front.
    local level = p:match("Recommended Player Level:%s*(%d+)")
    if level then got.level, wizard = tonumber(level), true end
    local w, c = words:match("^(.-)%s*%[(.-)%]$")
    got.words, got.coder = w or words, c or got.coder
    -- Guild and open rooms end here; the rest goes on to the class ranges.
    -- Either way the answer ends at the boot line or after WAIT seconds.
    return true
  end
  local level = p:match("^%s*Recommended Player Level:%s*(%d+)%s*$")
  if level then
    got.level, wizard = tonumber(level), true
    return true
  end
  local lo, hi = p:match("Monster class range since inception:%s*([%d,]+)%s+to%s+([%d,]+)")
  if lo then
    got.low, got.high = number(lo), number(hi)
    return true
  end
  if p:find("Monster class range for this boot", 1, true) then
    finish()
    return true
  end
  if p:find("This area has no rating", 1, true) then
    got.words = "No rating"
    finish()
    return true
  end
  -- A wizard sees the room's file first.
  if p:match("^[%w_]+/[%w_/.]+$") then return true end
  return false
end

-- Give up on an answer that did not come.
function M.tick(now)
  if asking and now - asking.at > WAIT then finish() end
end

-- Whether this character is a wizard: the game shows an area's level
-- ("Recommended Player Level") only to wizards, so one stored level says so.
-- Asked on every frame: settled once (only the areas you walked can hold
-- a rating, so the shipped ones are never read), then true as soon as the
-- game shows a level.
function M.is_wizard()
  if wizard ~= nil then return wizard end
  local m = mapper()
  wizard = false
  for _, name in ipairs(m and m.areas and m.areas() or {}) do
    if not m.has_own_area or m.has_own_area(name) then
      local a = m.get_area and m.get_area(name)
      if a and type(a.rating) == "table" and a.rating.level then
        wizard = true
        break
      end
    end
  end
  return wizard
end

function M.set_wizard(on)
  wizard = on
end

-- The rating as one short line, nil when there is nothing to show. Players
-- see an area by its name only: the game's rating words depend on their
-- level and go stale, and the level itself is never shown to them. A
-- wizard sees the level the game gave.
function M.text(r)
  if type(r) ~= "table" or not r.level or not M.is_wizard() then return nil end
  return "level " .. r.level
end

function M.reset()
  asking, asked = nil, {}
end

function M.is_asking()
  return asking ~= nil
end

return M
