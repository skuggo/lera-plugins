-- atlas_perf: '/atlas perf' times the atlas's own work inside the client, so
-- a slow spot is measured, not guessed. The first call wraps the timed
-- functions and starts counting; the second prints calls, total and slowest
-- time per piece, and puts the functions back.
local M = {}

local wrapped = nil   -- {{tbl, key, original}} while timing
local stats = {}      -- label -> {calls, total, max} in seconds
local started = nil

local function clock()
  return os and os.clock and os.clock() or 0
end

-- Replace tbl[key] with a timed copy labelled `label`.
local function wrap(tbl, key, label)
  local f = tbl and tbl[key]
  if type(f) ~= "function" then return end
  local s = { calls = 0, total = 0, max = 0 }
  stats[label] = s
  tbl[key] = function(...)
    local t0 = clock()
    local r = { f(...) }
    local dt = clock() - t0
    s.calls, s.total = s.calls + 1, s.total + dt
    if dt > s.max then s.max = dt end
    return unpack(r)
  end
  wrapped[#wrapped + 1] = { tbl, key, f }
end

function M.running()
  return wrapped ~= nil
end

-- Start timing: `targets` is a list of {table, key, label}.
function M.start(targets)
  if wrapped then return false end
  wrapped, stats, started = {}, {}, clock()
  for _, t in ipairs(targets) do wrap(t[1], t[2], t[3]) end
  return true
end

-- Stop timing; the report as lines, slowest total first.
function M.stop()
  if not wrapped then return { "[atlas] perf is not running; '/atlas perf' starts it" } end
  for i = #wrapped, 1, -1 do
    local w = wrapped[i]
    w[1][w[2]] = w[3]
  end
  wrapped = nil
  local labels = {}
  for label in pairs(stats) do labels[#labels + 1] = label end
  table.sort(labels, function(a, b) return stats[a].total > stats[b].total end)
  local span = clock() - (started or clock())
  local out = { string.format("[atlas] perf over %.0f s of client CPU time:", span) }
  for _, label in ipairs(labels) do
    local s = stats[label]
    if s.calls > 0 then
      out[#out + 1] = string.format("  %-22s %6d calls  %8.1f ms total  %6.2f ms avg  %6.1f ms max",
        label, s.calls, s.total * 1000, s.total * 1000 / s.calls, s.max * 1000)
    end
  end
  if #out == 1 then out[2] = "  nothing ran while timing" end
  return out
end

return M
