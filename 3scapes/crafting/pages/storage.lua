-- Storage page: the storage keeper (keeper.lua). How full storage is and
-- how fast it fills, how much room your working stock needs, what the
-- keeper would free and how, its settings, and what it has done.
local keeper = require("keeper")
local pagelib = require("pagelib")
local state = require("state")

local C, RESET = pagelib.C, pagelib.RESET
local M = {}

local MODE_TEXT = {
  off = "Off",
  advise = "Advise: shows the plan, you click",
  auto = "Auto: frees room by itself",
}

-- Where mud commands go; tests replace it.
M.send = function(cmd) mud.send(cmd) end

local function hours_text(h)
  if not h then return "not filling" end
  if h < 1 then return math.max(1, math.floor(h * 60)) .. " minutes" end
  if h < 48 then return string.format("%.1f hours", h) end
  return math.floor(h / 24) .. " days"
end

-- Plain text in lines of at most `width` columns, broken at spaces.
local function wrap(text, width)
  local out, cur = {}, ""
  for word in tostring(text):gmatch("%S+") do
    if cur ~= "" and #cur + 1 + #word > width then
      out[#out + 1] = cur
      cur = word
    else
      cur = cur == "" and word or (cur .. " " .. word)
    end
  end
  if cur ~= "" then out[#out + 1] = cur end
  return out
end

local function rate(n) return pagelib.fmt_num(math.floor(n + 0.5)) .. "/h" end

-- Puts a command on the input line for the player to finish (tests replace it).
M.prefill = function(text) input.set_text(text) end

-- A menu whose items change one keeper setting: the preset values (those
-- the start/target rule allows), then one to type any value.
local function choice(title, key, values, suffix)
  local items, set = {}, keeper.settings()
  local function pick(v)
    return { activate = function()
      local ok, msg = keeper.set_number(key, v)
      if ok then M.save() else M.tell(msg) end
    end }
  end
  for _, v in ipairs(values) do
    local allowed = not (key == "start" and v <= set.target)
      and not (key == "target" and v >= set.start)
    if allowed then items[#items + 1] = { label = tostring(v) .. (suffix or ""), value = pick(v) } end
  end
  items[#items + 1] = { label = "Type a value...",
    value = { activate = function() M.prefill("/craft storage set " .. key .. " ") end } }
  return { title = title, items = items }
end

-- Messages to the player (tests replace it).
M.tell = function(text) buffer.color_print(nil, "DAA520", text) end

local function toggle(key)
  return function()
    keeper.set(key, not keeper.settings()[key])
    M.save()
  end
end

-- Saving goes through init.lua's store; replaced there.
M.save = function() end

local function on_off(v) return v and (C.bright_green .. "on" .. RESET) or (C.dim .. "off" .. RESET) end

local function settings_table(lines, actions, width, set)
  local modes = {}
  for _, m in ipairs({ "off", "advise", "auto" }) do
    modes[#modes + 1] = { label = MODE_TEXT[m],
      value = { activate = function() keeper.set("mode", m); M.save() end } }
  end
  pagelib.add_table(lines, width, {
    { title = "Setting", w = 22 }, { title = "Now", w = "*" }, { title = "Change", w = 10 },
  }, {
    { "Mode", MODE_TEXT[set.mode] or set.mode },
    { "Start at", set.start .. "% full, or when production stalls" },
    { "Clear down to", set.target .. "% full" },
    { "Keep hours of use", set.hours .. " hours of what you use" },
    { "Inputs kept for", set.crafts .. " repeat crafts or building rounds" },
    { "Fill buy orders", on_off(set.fill) },
    { "Post sell orders", on_off(set.sell) },
    { "Discard when stalled", on_off(set.discard) },
    { "Lowest price", set.floor .. (set.floor == 1 and " coin" or " coins") .. " each" },
  }, actions, {
    { { label = "Mode", menu = { title = "Storage keeper", items = modes } } },
    { { label = "Set", menu = choice("Start at", "start", { 80, 85, 90, 95, 98 }, "%") } },
    { { label = "Set", menu = choice("Clear down to", "target", { 60, 70, 75, 80, 85, 90 }, "%") } },
    { { label = "Set", menu = choice("Hours of use to keep", "hours", { 4, 8, 12, 24, 48 }, "h") } },
    { { label = "Set", menu = choice("Crafts or rounds of inputs", "crafts", { 1, 3, 5, 10, 20 }) } },
    { { label = "Toggle", activate = toggle("fill") } },
    { { label = "Toggle", activate = toggle("sell") } },
    { { label = "Toggle", activate = toggle("discard") } },
    { { label = "Set", menu = choice("Never sell below", "floor", { 1, 2, 5, 10, 25, 50, 100 }) } },
  })
end

local function space_block(add, width, sp)
  add(pagelib.kv(width, "Storage", pagelib.meter(sp.used, sp.cap, 40)))
  add(pagelib.kv(width, "Arriving", rate(sp.rin) .. "   using " .. rate(sp.rout)
    .. "   full in " .. hours_text(sp.full_in)))
  add(pagelib.kv(width, "Room needed", pagelib.fmt_num(sp.recommended) .. " (stock you keep "
    .. pagelib.fmt_num(sp.need) .. " + headroom " .. pagelib.fmt_num(sp.headroom) .. ")"))
  add(pagelib.kv(width, "Verdict", sp.verdict))
end

-- The material marks menu: protect, clear, or judge it on its use.
local function mark_menu(name)
  local function pick(mark)
    return { activate = function() keeper.set_mark(name, mark); M.save() end }
  end
  return { title = pagelib.title(name), items = {
    { label = "Judge on its use", value = pick(nil) },
    { label = "Protect: never touch it", value = pick("protect") },
    { label = "Clear it: keep none", value = pick("dump") },
  } }
end

local function plan_block(lines, actions, add, width, plan, set)
  local head
  if set.mode == "off" then
    head = "The keeper is off. This is what it would free."
  elseif plan.trigger then
    head = (plan.stalled and (C.red .. "Production is waiting for space. " .. RESET) or "")
      .. "Freeing " .. pagelib.fmt_num(plan.goal) .. " to reach " .. set.target .. "%."
  else
    head = "Nothing to do until storage reaches " .. set.start .. "%. Surplus it would free:"
  end
  add(head)
  if #plan.rows == 0 then
    add(C.dim .. "No surplus: everything you hold is needed." .. RESET)
    return
  end
  for i, r in ipairs(plan.rows) do
    if i > 24 then break end
    local how = {}
    for _, st in ipairs(r.steps or {}) do how[#how + 1] = st.text end
    local idle = #how == 0
    if idle then
      how[1] = r.spare and plan.trigger and "spare; not needed this time"
        or "no buyer; held until a stall"
    end
    local b = { { label = "...", menu = mark_menu(r.name), hover = "Protect or clear this material" } }
    if set.mode == "advise" and not idle then
      table.insert(b, 1, { label = "Do", activate = function()
        for _, st in ipairs(r.steps) do keeper.run_step(r, st, M.send) end
        M.save()
      end, hover = "Send these steps now" })
    end
    local keep = r.keep == math.huge and "all" or pagelib.fmt_num(r.keep)
    pagelib.action_row(lines, actions, width, b, C.white .. pagelib.title(r.name) .. RESET
      .. "  have " .. pagelib.fmt_num(r.have) .. ", keep " .. keep .. ": " .. r.why)
    -- What it does, wrapped under the row so nothing is cut.
    for _, l in ipairs(wrap("-> " .. table.concat(how, ", then "), width - 4)) do
      add("    " .. (idle and C.dim or "") .. l .. (idle and RESET or ""))
    end
  end
  if plan.trigger and plan.short > 0 then
    add(C.yellow .. pagelib.fmt_num(plan.short) .. " more would cut into stock you use; "
      .. "nothing else is spare." .. RESET)
  end
end

local function marks_block(add, width, set)
  local marked = {}
  for k in pairs(set.protect) do marked[#marked + 1] = pagelib.title(k) .. " (protected)" end
  for k in pairs(set.dump) do marked[#marked + 1] = pagelib.title(k) .. " (clear)" end
  if #marked == 0 then return end
  table.sort(marked)
  add(pagelib.kv(width, "Marked", table.concat(marked, ", ")))
end

function M.lines(width)
  width = pagelib.page_width(width)
  local s = state.get()
  local set = keeper.settings()
  local lines, actions = { pagelib.header(width, "Storage Keeper") }, {}
  local function add(text) lines[#lines + 1] = pagelib.trunc(text, width) end

  if (s.stock_cap or 0) <= 0 then
    add("Waiting for storage figures from Craft.State.")
    return lines, actions
  end
  -- While materials are being learned nothing is touched, so a setting
  -- changes nothing yet: say so first.
  local left, count = keeper.learning(s)
  if count > 0 then
    add(C.yellow .. "Learning your flows: " .. count .. " of " .. #s.materials
      .. " materials, ready in about " .. math.max(1, math.ceil(left / 60)) .. " minutes." .. RESET)
    add(C.dim .. "Until then the keeper touches nothing, so changing a setting shows no change"
      .. " in the plan yet." .. RESET)
    add("")
  end
  space_block(add, width, keeper.space(s))
  add("")
  add(pagelib.header(width, "Settings"))
  settings_table(lines, actions, width, set)
  marks_block(add, width, set)
  add("")
  add(pagelib.header(width, "Plan"))
  plan_block(lines, actions, add, width, keeper.plan(s), set)

  local sug = keeper.suggestions(s)
  if #sug > 0 then
    add("")
    add(pagelib.header(width, "Suggested limits"))
    for _, g in ipairs(sug) do
      pagelib.action_row(lines, actions, width, {
        { label = "Set limit", activate = function() keeper.accept_suggestion(g, M.send); M.save() end,
          hover = "Ask the mud to throw this away as it arrives, past the limit" },
      }, " " .. pagelib.title(g.key) .. ": discarded " .. g.times .. " times; keep at most "
        .. g.limit .. " (" .. g.cmd .. ")")
    end
  end

  local log = keeper.data().log
  if #log > 0 then
    add("")
    add(pagelib.header(width, "Done lately"))
    for i = 1, math.min(8, #log) do
      add(C.dim .. os.date("%H:%M", log[i].t) .. RESET .. " " .. log[i].text)
    end
  end
  return lines, actions
end

return M
