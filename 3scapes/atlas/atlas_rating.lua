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
    if level then got.level = tonumber(level) end
    local w, c = words:match("^(.-)%s*%[(.-)%]$")
    got.words, got.coder = w or words, c or got.coder
    -- Guild and open rooms end here; the rest goes on to the class ranges.
    -- Either way the answer ends at the boot line or after WAIT seconds.
    return true
  end
  local level = p:match("^%s*Recommended Player Level:%s*(%d+)%s*$")
  if level then
    got.level = tonumber(level)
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

-- "Easy as Pie, class 1,200-45,000": the rating as one short line; nil
-- when there is none.
function M.text(r)
  if type(r) ~= "table" then return nil end
  local out = r.words or "?"
  if r.level then out = out .. ", level " .. r.level end
  if r.low and r.high then out = out .. ", class " .. r.low .. "-" .. r.high end
  return out
end

-- The rating's words, ranked easy (1) to deadly, for sorting; nil unknown.
local ORDER = { "Like taking Candy from a Baby", "Piece of Cake", "A Walk in the Park",
  "Should be a Breeze", "Easy as Pie", "Take Heed", "Be on Guard", "Use Vigilance",
  "Look before you Leap", "Threatening", "Precarious", "Ominous", "Dangerous",
  "Enter At Own Risk!", "Can of Whoopass!", "Death becomes you.", "R.I.P." }
function M.rank(r)
  if type(r) ~= "table" or not r.words then return nil end
  for i, w in ipairs(ORDER) do
    if r.words == w then return i end
  end
  return nil
end

function M.reset()
  asking, asked = nil, {}
end

function M.is_asking()
  return asking ~= nil
end

return M
