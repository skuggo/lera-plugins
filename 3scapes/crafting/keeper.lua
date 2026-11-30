-- Storage keeper: keeps room in the crafting stockpile so buildings never
-- stall on "waiting for stockpile space", without auto-scrapping crafts.
--
-- It learns, from the stock Craft.State reports, how fast each material
-- comes in and goes out (smoothed per hour, saved between sessions), works
-- out what each one is needed for (repeat recipes, known recipes, the
-- material reserve, hours of use), how much room that takes, and which
-- surplus is worth least to you. Surplus goes the best way first: fill a
-- buyer's open order, post a sell order under the cheapest seller, and only
-- when production is actually stalled, discard.
--
-- Modes: "off", "advise" (shows the plan, one click per step) and "auto"
-- (sends the steps itself, a few per minute at most). Pure logic here;
-- pages/storage.lua draws it and init.lua drives tick().
local recipe_inputs = require("recipe_inputs")

local M = {}

M.TAU = 6 * 3600          -- rate smoothing: half the weight is the last ~4h
M.LEARN = 1800            -- a material seen for less than this is left alone
M.ACT_EVERY = 60          -- at most one batch of commands a minute
M.BATCH = 3               -- commands in one batch
M.SAMPLE_EVERY = 120      -- one stock sample every two minutes
M.SELL_COOLDOWN = 6 * 3600
M.PENDING_FOR = 1800      -- our own removals stop counting after this
M.SUGGEST_AFTER = 3       -- discards of one material before a limit is offered
M.LOG_MAX = 20

local DEFAULTS = {
  mode = "advise", start = 95, target = 85, hours = 12, crafts = 5,
  fill = true, sell = true, discard = true, floor = 1,
  protect = {}, dump = {},
}

local data          -- the saved record: settings, rates, log, memory
local now_fn = function() return lera.time() end

local function key_of(name) return tostring(name or ""):lower() end

local function title(s)
  return (tostring(s or ""):gsub("(%a)([%w']*)", function(a, b) return a:upper() .. b end))
end

local function blank()
  local settings = {}
  for k, v in pairs(DEFAULTS) do settings[k] = type(v) == "table" and {} or v end
  return { settings = settings, rates = {}, pending = {}, tried = {}, sold = {},
    discards = {}, suggested = {}, log = {}, next_act = 0, last_sample = 0 }
end

-- The saved record, created on first use. `saved` (from store) wins where
-- it has a value, so a new setting gets its default.
function M.load(saved)
  data = blank()
  if type(saved) == "table" then
    for k, v in pairs(saved) do
      if k == "settings" and type(v) == "table" then
        for sk, sv in pairs(v) do data.settings[sk] = sv end
      elseif data[k] ~= nil then
        data[k] = v
      end
    end
  end
  return data
end

function M.data() return data or M.load() end
function M.settings() return M.data().settings end
function M.set_clock(fn) now_fn = fn end

function M.set(key, value)
  local s = M.settings()
  if DEFAULTS[key] == nil then return false end
  s[key] = value
  return true
end

-- The number settings a player can type: name -> { key, low, high, what }.
M.NUMBERS = {
  start = { "start", 50, 100, "start at, % full" },
  target = { "target", 10, 99, "clear down to, % full" },
  hours = { "hours", 1, 168, "hours of use to keep" },
  crafts = { "crafts", 0, 100, "crafts of repeat inputs to keep" },
  floor = { "floor", 0, 1000000000, "lowest price, coins each" },
}
M.NUMBERS.clear, M.NUMBERS.price = M.NUMBERS.target, M.NUMBERS.floor

-- Sets number setting `name` from typed `text`. Returns ok and a message
-- to show: the new value, or why it was refused.
function M.set_number(name, text)
  local spec = M.NUMBERS[tostring(name or ""):lower()]
  if not spec then
    return false, "Settings you can type: start, target, hours, crafts, floor."
  end
  local key, low, high, what = spec[1], spec[2], spec[3], spec[4]
  local n = tonumber((tostring(text or ""):gsub("[%%,%s]", "")))
  if not n or n ~= math.floor(n) or n < low or n > high then
    return false, "The " .. what .. " must be a whole number from " .. low .. " to " .. high .. "."
  end
  local set = M.settings()
  if key == "target" and n >= set.start then
    return false, "Clear down to must be below start at (" .. set.start .. "%)."
  end
  if key == "start" and n <= set.target then
    return false, "Start at must be above clear down to (" .. set.target .. "%)."
  end
  set[key] = n
  return true, "Storage keeper: " .. what .. " is now " .. n .. "."
end

-- A material's standing: "protect" (never touched), "dump" (keep none) or
-- nil (judged on its use).
function M.set_mark(name, mark)
  local s, k = M.settings(), key_of(name)
  s.protect[k], s.dump[k] = nil, nil
  if mark == "protect" then s.protect[k] = true end
  if mark == "dump" then s.dump[k] = true end
end

function M.mark(name)
  local s, k = M.settings(), key_of(name)
  if s.protect[k] then return "protect" end
  if s.dump[k] then return "dump" end
end

local function log(text)
  local d = M.data()
  table.insert(d.log, 1, { t = now_fn(), text = text })
  while #d.log > M.LOG_MAX do table.remove(d.log) end
end

-- ---------------------------------------------------------------------
-- Learning the flows
-- ---------------------------------------------------------------------

local function stock_of(s)
  local stock = {}
  for _, row in ipairs(s.materials or {}) do
    if row.name then stock[key_of(row.name)] = (stock[key_of(row.name)] or 0) + (row.qty or 0) end
  end
  return stock
end

-- Folds one stock reading into every material's in and out rate (units an
-- hour, smoothed over TAU). What the keeper itself took out is not use.
function M.sample(s, now)
  local d = M.data()
  now = now or now_fn()
  if (s.stock_cap or 0) <= 0 or #(s.materials or {}) == 0 then return false end
  local stock = stock_of(s)
  for k in pairs(d.rates) do stock[k] = stock[k] or 0 end
  -- While production waits for space nothing moves, and zero flow would read
  -- as "nothing uses it": such readings teach nothing, and the learning
  -- clock waits with them.
  local blocked = M.stalled(s)
  for k, qty in pairs(stock) do
    local r = d.rates[k]
    if not r then
      d.rates[k] = { q = qty, t = now, rin = 0, rout = 0, since = now }
    else
      local dt = (now - r.t) / 3600
      if blocked then
        r.since = r.since + (now - r.t)
        r.q, r.t = qty, now
      elseif dt >= 1 / 60 then
        local delta, ours = qty - r.q, 0
        local p = d.pending[k]
        if p and now - p.t > M.PENDING_FOR then d.pending[k], p = nil, nil end
        if p and delta < 0 then
          ours = math.min(p.n, -delta)
          p.n = p.n - ours
          if p.n <= 0 then d.pending[k] = nil end
        end
        local gain = delta > 0 and delta or 0
        local use = delta < 0 and (-delta - ours) or 0
        -- Smoothed over TAU, but a plain average while the record is young:
        -- starting from zero, a bare smoothing reads early use far too low.
        local a = math.max(1 - math.exp(-(now - r.t) / M.TAU),
          (now - r.t) / math.max(1, now - r.since))
        r.rin = r.rin + a * (gain / dt - r.rin)
        r.rout = r.rout + a * (use / dt - r.rout)
        r.q, r.t = qty, now
      end
    end
  end
  d.last_sample = now
  return true
end

-- Seconds until every material held has been watched for LEARN, and how
-- many are still being learned (0, 0 once all are known).
function M.learning(s, now)
  local d, left, count = M.data(), 0, 0
  local uses = M.uses(s)
  now = now or now_fn()
  for _, m in ipairs(s.materials or {}) do
    local r = d.rates[key_of(m.name)]
    -- Only what something uses has to be watched; the rest is spare now.
    if not uses[key_of(m.name)] then r = { since = -math.huge } end
    local wait = r and (r.since + M.LEARN - now) or M.LEARN
    if wait > 0 then
      count = count + 1
      left = math.max(left, wait)
    end
  end
  return left, count
end

-- ---------------------------------------------------------------------
-- What each material is for
-- ---------------------------------------------------------------------

-- ({ [key] = { recipes = n, repeat_need = units, feeds = units } }) from
-- known recipes, the repeat plan and what built buildings burn per round
-- (Craft.State "feeds"). Repeat recipes and buildings keep `crafts` crafts
-- or rounds of their inputs.
function M.uses(s)
  local out, by_name = {}, {}
  local crafts = M.settings().crafts
  for _, m in ipairs(s.materials or {}) do
    local feeds = tonumber(m.feeds) or 0
    if feeds > 0 then
      local k = key_of(m.name)
      out[k] = out[k] or { recipes = 0, repeat_need = 0 }
      out[k].feeds = feeds
      out[k].repeat_need = out[k].repeat_need + feeds * crafts
    end
  end
  for _, list in pairs(s.recipes_known or {}) do
    for _, recipe in ipairs(list) do
      if recipe.name then
        local inputs = recipe_inputs.parse(recipe.materials) or {}
        by_name[key_of(recipe.name)] = inputs
        for _, input in ipairs(inputs) do
          local k = key_of(input.name)
          out[k] = out[k] or { recipes = 0, repeat_need = 0 }
          out[k].recipes = out[k].recipes + 1
        end
      end
    end
  end
  for _, rule in ipairs(s.repeat_rules or {}) do
    for _, input in ipairs(by_name[key_of(rule.recipe)] or {}) do
      local k = key_of(input.name)
      out[k] = out[k] or { recipes = 0, repeat_need = 0 }
      out[k].repeat_need = out[k].repeat_need + input.qty * crafts
    end
  end
  return out
end

-- How many of material `k` (holding `qty`) to keep, and why.
function M.keep(k, qty, use, s, now)
  local set, r = M.settings(), M.data().rates[k]
  if set.protect[k] then return math.huge, "protected" end
  if set.dump[k] then return 0, "marked to clear" end
  -- Nothing of yours uses it (no recipe you know, no building that burns
  -- it): spare at once, no need to watch it first.
  if not use and not (r and r.rout >= 0.5) then return 0, "nothing uses it" end
  if not r or (now or now_fn()) - r.since < M.LEARN then return qty, "still learning" end
  local hours = math.ceil(r.rout * set.hours)
  local reserve = use and use.repeat_need > 0 and ((s.automation or {}).reserve or 0) or 0
  local need = use and use.repeat_need or 0
  local keep = math.max(hours, reserve, need)
  if keep == hours and hours > 0 then
    return keep, set.hours .. "h of use"
  elseif keep == need and need > 0 then
    return keep, (use.feeds and use.feeds > 0) and "your buildings burn it" or "repeat recipes"
  elseif keep > 0 then
    return keep, "reserve"
  end
  return 0, "recipes use it, none lately"
end

-- ---------------------------------------------------------------------
-- Space
-- ---------------------------------------------------------------------

-- Whether production is held for space: storage at its cap, or any status
-- the mud sends saying so.
function M.stalled(s)
  if (s.stock_cap or 0) > 0 and (s.stock_used or 0) >= s.stock_cap then return true end
  local function says(v)
    return type(v) == "string" and v:lower():find("stockpile", 1, true) ~= nil
  end
  for _, list in ipairs({ s.queues or {}, s.repeat_rules or {} }) do
    for _, row in ipairs(list) do
      if type(row) == "table" then
        for _, v in pairs(row) do if says(v) then return true end end
      end
    end
  end
  for _, row in pairs(s.refining or {}) do
    if type(row) == "table" then
      for _, v in pairs(row) do if says(v) then return true end end
    end
  end
  return false
end

-- The space picture: used and cap, arrivals and use an hour, hours until
-- full, the room your working stock needs, and a verdict.
function M.space(s, now)
  local d, set = M.data(), M.settings()
  local uses = M.uses(s)
  local rin, rout, need, learning = 0, 0, 0, false
  local stock = stock_of(s)
  for k, r in pairs(d.rates) do
    rin, rout = rin + r.rin, rout + r.rout
    local keep, why = M.keep(k, stock[k] or 0, uses[k], s, now)
    if why == "still learning" then learning = true end
    if keep ~= math.huge then need = need + keep end
  end
  local used, cap = s.stock_used or 0, s.stock_cap or 0
  local net = rin - rout
  local out = { used = used, cap = cap, rin = rin, rout = rout, net = net,
    need = need, learning = learning }
  if net > 0 and cap > used then out.full_in = (cap - used) / net end
  -- Room to work in: the stock you keep plus an hour of arrivals between
  -- clean-ups, never under a twentieth of the cap.
  out.headroom = math.max(math.ceil(rin), math.ceil(cap * 0.05))
  out.recommended = need + out.headroom
  local goal = math.floor(cap * set.target / 100)
  if cap <= 0 then
    out.verdict = "No storage figures yet."
  elseif out.recommended > cap then
    out.verdict = "Too small: your working stock needs about " .. out.recommended
      .. ". Upgrade storage, or keep fewer hours."
  elseif out.recommended > goal then
    out.verdict = "Tight: clear-down to " .. set.target .. "% cuts into stock you use."
      .. " A target of " .. math.min(98, math.ceil(100 * out.recommended / cap)) .. "% fits."
  else
    out.verdict = "Enough room: what you use needs about "
      .. math.ceil(100 * out.recommended / cap) .. "% of storage; the rest is surplus."
  end
  return out
end

-- ---------------------------------------------------------------------
-- The plan
-- ---------------------------------------------------------------------

local function orders_for(s, k)
  local buys, low_sell = {}, nil
  for _, o in ipairs(s.material_orders or {}) do
    if key_of(o.material_name) == k and (tonumber(o.qty) or 0) > 0 then
      local price = tonumber(o.price) or 0
      if o.type == "buy" then
        buys[#buys + 1] = o
      elseif o.type == "sell" and (not low_sell or price < low_sell) then
        low_sell = price
      end
    end
  end
  table.sort(buys, function(a, b) return (tonumber(a.price) or 0) > (tonumber(b.price) or 0) end)
  return buys, low_sell
end

-- The cheapest-first steps that take up to `amt` of material `m` out.
local function disposal(s, m, k, amt, discard_ok, now)
  local d, set = M.data(), M.settings()
  local steps, name = {}, k
  local buys, low_sell = orders_for(s, k)
  for _, o in ipairs(buys) do
    if amt <= 0 then break end
    local price = tonumber(o.price) or 0
    if set.fill and price >= set.floor and not d.tried[tostring(o.id)] then
      local n = math.min(amt, tonumber(o.qty))
      steps[#steps + 1] = { kind = "fill", n = n, id = o.id, price = price,
        cmd = "cmarket fill " .. o.id .. " " .. n,
        text = "fill buy order #" .. o.id .. ": " .. n .. " at " .. price }
      amt = amt - n
    end
  end
  local sold_at = d.sold[k]
  if amt > 0 and set.sell and low_sell and not (sold_at and now - sold_at < M.SELL_COOLDOWN) then
    local price = math.max(set.floor, low_sell - 1)
    steps[#steps + 1] = { kind = "sell", n = amt, price = price,
      cmd = "cmarket sell " .. amt .. " " .. name .. " " .. price,
      text = "sell " .. amt .. " at " .. price .. " (cheapest seller " .. low_sell .. ")" }
    amt = 0
  end
  if amt > 0 and set.discard and discard_ok then
    steps[#steps + 1] = { kind = "discard", n = amt, cmd = "cdiscard " .. amt .. " " .. name,
      text = "discard " .. amt }
    amt = 0
  end
  return steps, amt
end

-- What to free and how: ({ trigger, stalled, goal, rows }). Each row is a
-- surplus material { name, have, keep, why, surplus, steps, left }. Rows
-- with steps come in the order they should run; the rest is surplus with
-- no taker yet. Without a trigger the rows still show what would go.
function M.plan(s, now)
  now = now or now_fn()
  local set = M.settings()
  local used, cap = s.stock_used or 0, s.stock_cap or 0
  local stalled = M.stalled(s)
  local trigger = set.mode ~= "off" and cap > 0
    and (stalled or used >= math.ceil(cap * set.start / 100))
  local goal = trigger and math.max(0, used - math.floor(cap * set.target / 100)) or 0
  local discard_ok = stalled or (cap > 0 and used >= math.ceil(cap * 0.99))
  local uses, d = M.uses(s), M.data()

  local cands = {}
  for _, m in ipairs(s.materials or {}) do
    local k = key_of(m.name)
    local have = m.qty or 0
    local keep, why = M.keep(k, have, uses[k], s, now)
    if have > keep then
      local r = d.rates[k] or { rout = 0 }
      local unused = not uses[k] and r.rout < 0.5
      cands[#cands + 1] = { name = m.name, key = k, have = have, keep = keep, why = why,
        surplus = have - keep, unused = unused,
        cover = r.rout > 0 and have / r.rout or math.huge }
    end
  end
  -- Worth least first: nothing uses it, then the most hours of cover, then
  -- the biggest pile.
  table.sort(cands, function(a, b)
    if a.unused ~= b.unused then return a.unused end
    if a.cover ~= b.cover then return a.cover > b.cover end
    if a.surplus ~= b.surplus then return a.surplus > b.surplus end
    return a.key < b.key
  end)

  local left = goal
  for _, c in ipairs(cands) do
    local amt = trigger and math.min(c.surplus, left) or c.surplus
    if amt > 0 then
      c.steps, c.left = disposal(s, c, c.key, amt, discard_ok, now)
      if trigger then left = left - (amt - c.left) end
    else
      c.steps, c.left, c.spare = {}, 0, true
    end
  end
  return { trigger = trigger, stalled = stalled, goal = goal, short = math.max(0, left),
    rows = cands }
end

-- ---------------------------------------------------------------------
-- Acting
-- ---------------------------------------------------------------------

-- Records step `st` of material `row` as sent: what it frees, so the
-- learned rates do not count it as use, and what not to repeat.
local function note_sent(row, st, now)
  local d = M.data()
  local p = d.pending[row.key] or { n = 0, t = now }
  p.n, p.t = p.n + st.n, now
  d.pending[row.key] = p
  if st.kind == "fill" then d.tried[tostring(st.id)] = now end
  if st.kind == "sell" then d.sold[row.key] = now end
  if st.kind == "discard" then d.discards[row.key] = (d.discards[row.key] or 0) + 1 end
  log(title(row.name) .. ": " .. st.text .. " (" .. row.why .. ").")
end

-- Sends one step (Advise's click). `send` is mud.send.
function M.run_step(row, st, send, now)
  now = now or now_fn()
  send(st.cmd)
  note_sent(row, st, now)
end

-- Auto mode: when the plan triggers and a minute has passed, send the
-- first BATCH steps. Returns how many were sent.
function M.act(s, send, now)
  local d, set = M.data(), M.settings()
  now = now or now_fn()
  if set.mode ~= "auto" or now < (d.next_act or 0) then return 0 end
  local plan = M.plan(s, now)
  if not plan.trigger then return 0 end
  local sent = 0
  for _, row in ipairs(plan.rows) do
    for _, st in ipairs(row.steps or {}) do
      if sent >= M.BATCH then break end
      M.run_step(row, st, send, now)
      sent = sent + 1
    end
  end
  if sent > 0 then d.next_act = now + M.ACT_EVERY end
  return sent
end

-- Materials the keeper keeps discarding: a server-side limit
-- ("cdiscard <name> > N") stops them filling storage at all.
function M.suggestions(s, now)
  local d, out, uses = M.data(), {}, M.uses(s)
  local stock = stock_of(s)
  for k, n in pairs(d.discards) do
    if n >= M.SUGGEST_AFTER and not d.suggested[k] then
      local keep = M.keep(k, stock[k] or 0, uses[k], s, now)
      keep = keep == math.huge and 0 or keep
      out[#out + 1] = { key = k, times = n, limit = keep,
        cmd = "cdiscard " .. k .. " > " .. keep }
    end
  end
  table.sort(out, function(a, b) return a.times > b.times end)
  return out
end

function M.accept_suggestion(sug, send)
  send(sug.cmd)
  M.data().suggested[sug.key] = true
  log("Set a server limit: " .. sug.cmd .. ".")
end

-- The periodic step from init.lua: sample every SAMPLE_EVERY, act in auto.
-- Returns whether the saved record changed, and how many steps were sent
-- (their log lines are the newest that many).
function M.tick(s, send, now)
  local d = M.data()
  now = now or now_fn()
  local changed = false
  if now - (d.last_sample or 0) >= M.SAMPLE_EVERY then changed = M.sample(s, now) or changed end
  local sent = M.act(s, send, now)
  return changed or sent > 0, sent
end

M.log = log
return M
