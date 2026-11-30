-- The storage keeper (3scapes/crafting/keeper.lua): learns material flows,
-- keeps what you need, and frees the rest the best way first.
package.path = "3scapes/crafting/?.lua;" .. package.path
local now = 100000
lera = { time = function() return now end }

local keeper = require("keeper")

local function case(name, fn)
  keeper.load(nil)
  now = 100000
  fn()
  print("CASE " .. name .. ": PASS")
end

-- A crafting record: `mats` is { name = qty }, cap and used as given.
local function rec(mats, cap, extra)
  local s = { materials = {}, stock_cap = cap or 1000, stock_used = 0,
    recipes_known = { chaos = {} }, repeat_rules = {}, material_orders = {},
    queues = {}, automation = { reserve = 0 } }
  for name, qty in pairs(mats) do
    s.materials[#s.materials + 1] = { name = name, qty = qty }
    s.stock_used = s.stock_used + qty
  end
  for k, v in pairs(extra or {}) do s[k] = v end
  return s
end

-- Feeds `hours` of hourly samples, `step(h)` giving the stock at hour h.
local function learn(hours, step, cap, extra)
  local s
  for h = 0, hours do
    s = rec(step(h), cap, extra)
    keeper.sample(s, now)
    now = now + 3600
  end
  return s
end

local function sent_list()
  local out = {}
  return out, function(cmd) out[#out + 1] = cmd end
end

case("a used material is left alone while learning; an unused one is spare at once", function()
  local s = rec({ ["rot fungus"] = 900, ["venom sacs"] = 90 }, 1000)
  s.materials[1].feeds, s.materials[2].feeds = 0, 0
  for _, m in ipairs(s.materials) do if m.name == "venom sacs" then m.feeds = 2 end end
  keeper.sample(s, now)
  local plan = keeper.plan(s, now)
  assert(#plan.rows == 1 and plan.rows[1].key == "rot fungus", "wrong rows while learning")
  assert(plan.rows[1].why == "nothing uses it")
  local left, count = keeper.learning(s, now)
  assert(count == 1 and left > 0, "learning count " .. count)
end)

case("readings taken while production is stalled teach nothing", function()
  local s = rec({ ["venom sacs"] = 100 }, 100)
  s.materials[1].feeds = 2
  for i = 0, 20 do
    keeper.sample(s, now)
    now = now + 120
  end
  local r = keeper.data().rates["venom sacs"]
  assert(now - r.since < 300, "the learning clock ran during a stall")
  local keep = keeper.keep("venom sacs", 100, keeper.uses(s)["venom sacs"], s, now)
  assert(keep == 100, "a stall made a burnt material look spare: keep " .. keep)
end)

case("what buildings burn is kept for the set rounds", function()
  local s = learn(3, function() return { ["venom sacs"] = 60 } end, 1000)
  s.materials[1].feeds = 2
  local keep, why = keeper.keep("venom sacs", 60, keeper.uses(s)["venom sacs"], s, now)
  assert(keep == 10 and why == "your buildings burn it", keep .. " " .. why)
end)

case("arrivals and use are learned per hour", function()
  learn(12, function(h) return { ["rot fungus"] = 100 + 40 * h, ["iron ore"] = 500 - 10 * h } end)
  local r = keeper.data().rates
  assert(r["rot fungus"].rin > 15 and r["rot fungus"].rout == 0, "arrivals not learned")
  assert(r["iron ore"].rout > 3 and r["iron ore"].rin == 0, "use not learned")
end)

case("half an hour of samples already reads the real rate", function()
  for i = 0, 15 do
    keeper.sample(rec({ ["iron ore"] = 1000 - 2 * i }), now)
    now = now + 120
  end
  local r = keeper.data().rates["iron ore"].rout
  assert(r > 50 and r < 70, "use read as " .. r .. "/h, really 60/h")
  local left, count = keeper.learning(rec({ ["iron ore"] = 970 }), now)
  assert(count == 0 and left == 0, "still learning after half an hour")
end)

case("repeat recipes keep their inputs for the set number of crafts", function()
  local extra = { recipes_known = { chaos = { { name = "Stim", materials = "4x Iron Ore" } } },
    repeat_rules = { { building = "Lab", recipe = "Stim" } } }
  local s = learn(3, function() return { ["iron ore"] = 100 } end, 1000, extra)
  local keep, why = keeper.keep("iron ore", 100, keeper.uses(s)["iron ore"], s, now)
  assert(keep == 20 and why == "repeat recipes", "kept " .. keep .. " for " .. why)
end)

case("hours of use set what is kept", function()
  local s = learn(24, function(h) return { ["iron ore"] = 2000 - 10 * h } end, 5000)
  local keep, why = keeper.keep("iron ore", 1760, nil, s, now)
  assert(why == "12h of use" and keep > 60 and keep < 140, "kept " .. keep .. " for " .. why)
end)

case("unused surplus goes first, to a buyer before a sell order", function()
  local s = learn(3, function() return { ["rot fungus"] = 600, ["iron ore"] = 380 } end, 1000)
  s.material_orders = {
    { id = 7, type = "buy", material_name = "rot fungus", qty = 50, price = 4 },
    { id = 8, type = "sell", material_name = "rot fungus", qty = 10, price = 6 },
  }
  local plan = keeper.plan(s, now)
  assert(plan.trigger, "98% full did not trigger")
  assert(plan.goal == 130, "goal " .. plan.goal)
  local first = plan.rows[1]
  assert(first.key == "rot fungus", "wrong material first: " .. first.key)
  assert(first.steps[1].cmd == "cmarket fill 7 50", first.steps[1].cmd)
  assert(first.steps[2].cmd == "cmarket sell 80 rot fungus 5", first.steps[2].cmd)
end)

case("discard only when production is held for space", function()
  local s = learn(3, function() return { ["rot fungus"] = 960 } end, 1000)
  local plan = keeper.plan(s, now)
  assert(plan.trigger and #plan.rows[1].steps == 0, "discarded before a stall")
  s.queues = { { building = "Mine", status = "waiting for stockpile space (cinv)" } }
  plan = keeper.plan(s, now)
  assert(plan.stalled, "stall text not seen")
  assert(plan.rows[1].steps[1].cmd == "cdiscard 110 rot fungus", plan.rows[1].steps[1].cmd)
end)

case("protected materials are never touched, marked ones are cleared", function()
  local s = learn(3, function() return { ["rot fungus"] = 600, ["void crystal"] = 380 } end, 1000)
  keeper.set_mark("rot fungus", "protect")
  keeper.set_mark("Void Crystal", "dump")
  local plan = keeper.plan(s, now)
  for _, row in ipairs(plan.rows) do assert(row.key ~= "rot fungus", "protected one planned") end
  assert(plan.rows[1].key == "void crystal" and plan.rows[1].keep == 0)
end)

case("advise sends nothing; auto sends a few a minute", function()
  local s = learn(3, function() return { ["rot fungus"] = 990 } end, 1000)
  s.queues = { { status = "waiting for stockpile space" } }
  s.material_orders = {
    { id = 1, type = "buy", material_name = "rot fungus", qty = 10, price = 2 },
    { id = 2, type = "buy", material_name = "rot fungus", qty = 10, price = 3 },
    { id = 3, type = "buy", material_name = "rot fungus", qty = 10, price = 1 },
    { id = 4, type = "buy", material_name = "rot fungus", qty = 10, price = 1 },
  }
  local cmds, send = sent_list()
  assert(keeper.act(s, send, now) == 0 and #cmds == 0, "advise acted")
  keeper.set("mode", "auto")
  assert(keeper.act(s, send, now) == 3, "auto did not send a batch")
  assert(cmds[1] == "cmarket fill 2 10", "best price not first: " .. cmds[1])
  assert(keeper.act(s, send, now + 10) == 0, "acted again inside a minute")
  local again = keeper.plan(s, now + 61)
  for _, st in ipairs(again.rows[1].steps) do
    assert(st.id ~= 1 and st.id ~= 2 and st.id ~= 3, "a tried order was offered again")
  end
end)

case("what the keeper removes is not learned as use", function()
  learn(3, function() return { ["rot fungus"] = 900 } end, 1000)
  local s = rec({ ["rot fungus"] = 900 }, 1000, { queues = { { status = "stockpile" } } })
  keeper.set("mode", "auto")
  local _, send = sent_list()
  keeper.act(s, send, now)
  now = now + 600
  keeper.sample(rec({ ["rot fungus"] = 900 - 50 }, 1000), now)
  assert(keeper.data().rates["rot fungus"].rout == 0, "own discard counted as use")
end)

case("space: needs and a verdict", function()
  local s = learn(24, function(h) return { ["iron ore"] = 3000 - 100 * h } end, 1000)
  local sp = keeper.space(s, now)
  assert(sp.rout > 50, "use per hour " .. sp.rout)
  assert(sp.recommended > sp.cap and sp.verdict:find("Too small", 1, true), sp.verdict)
  s = learn(24, function() return { ["iron ore"] = 100 } end, 1000)
  sp = keeper.space(s, now)
  assert(sp.verdict:find("Enough room", 1, true), sp.verdict)
end)

case("a material discarded again and again gets a server limit offered", function()
  local s = learn(3, function() return { ["rot fungus"] = 990 } end, 1000)
  keeper.data().discards["rot fungus"] = 3
  local sug = keeper.suggestions(s, now)
  assert(#sug == 1 and sug[1].cmd == "cdiscard rot fungus > 0", sug[1] and sug[1].cmd)
  local cmds, send = sent_list()
  keeper.accept_suggestion(sug[1], send)
  assert(cmds[1] == "cdiscard rot fungus > 0" and #keeper.suggestions(s, now) == 0)
end)

case("saved settings survive a reload; new settings get defaults", function()
  keeper.set("start", 90)
  local saved = keeper.data()
  saved.settings.hours = nil
  keeper.load(saved)
  assert(keeper.settings().start == 90 and keeper.settings().hours == 12)
end)



case("typed values are checked, presets and custom alike", function()
  assert(keeper.set_number("hours", "7"))
  assert(keeper.settings().hours == 7)
  assert(keeper.set_number("floor", "1,250") and keeper.settings().floor == 1250)
  assert(keeper.set_number("start", "92%") and keeper.settings().start == 92)
  local ok, msg = keeper.set_number("hours", "0")
  assert(not ok and msg:find("1 to 168", 1, true), msg)
  ok, msg = keeper.set_number("hours", "2.5")
  assert(not ok, "a fraction was taken")
  ok, msg = keeper.set_number("target", "95")
  assert(not ok and msg:find("below start", 1, true), msg)
  ok, msg = keeper.set_number("colour", "3")
  assert(not ok and msg:find("start, target", 1, true), msg)
  assert(keeper.set_number("clear", "70") and keeper.settings().target == 70, "alias")
end)

-- The Storage page: draws within the width, its clicks act locally.
do
  keeper.load(nil)
  now = 100000
  local state = require("state")
  local pagelib = require("pagelib")
  local page = require("pages.storage")
  local sent = {}
  page.send = function(cmd) sent[#sent + 1] = cmd end
  local saves = 0
  page.save = function() saves = saves + 1 end
  page.tell = function() end

  for h = 0, 3 do
    state.apply("State", { stock_used = 990, stock_cap = 1000,
      materials = { { name = "rot fungus", qty = 990 } } })
    keeper.sample(state.get(), now)
    now = now + 3600
  end
  state.apply("Market", { material_orders = {
    { id = 9, type = "buy", material_name = "rot fungus", qty = 40, price = 3 } } })

  for _, width in ipairs({ 72, 106 }) do
    local lines = page.lines(width)
    for _, l in ipairs(lines) do
      assert(pagelib.visible_width(l) <= width, "line wider than " .. width .. ": " .. l)
    end
  end
  local lines, actions = page.lines(72)
  local text = table.concat(lines, "\n")
  assert(text:find("Storage Keeper", 1, true) and text:find("Room needed", 1, true))
  assert(not text:find("Learning your flows", 1, true), "learning shown after learning")
  state.apply("State", { stock_used = 990, stock_cap = 1000,
    materials = { { name = "rot fungus", qty = 990 }, { name = "new dust", qty = 5, feeds = 1 } } })
  local fresh = table.concat(page.lines(72), "\n")
  assert(fresh:find("Learning your flows: 1 of 2 materials, ready in about 30 minutes", 1, true),
    fresh)
  state.apply("State", { stock_used = 990, stock_cap = 1000,
    materials = { { name = "rot fungus", qty = 990 } } })
  assert(text:find("Rot Fungus", 1, true) and text:find("fill buy order #9", 1, true), text)

  -- The plan's Do button sends its steps; a settings choice changes a setting.
  local did, chose = false, false
  for _, spans in pairs(actions) do
    for _, b in ipairs(spans) do
      if b.hover == "Send these steps now" and not did then b.activate(); did = true end
      if type(b.menu) == "table" and b.menu.title == "Start at" and not chose then
        b.menu.items[1].value.activate(); chose = true
      end
    end
  end
  assert(did and sent[1] == "cmarket fill 9 40", "Do sent " .. tostring(sent[1]))
  assert(chose and keeper.settings().start == 90 and saves >= 2, "setting not changed")

  -- Every number menu ends with a typed value, which prefills the command.
  local typed
  page.prefill = function(text) typed = text end
  for _, spans in pairs(actions) do
    for _, b in ipairs(spans) do
      if type(b.menu) == "table" and b.menu.title == "Hours of use to keep" then
        local last = b.menu.items[#b.menu.items]
        assert(last.label == "Type a value...", last.label)
        last.value.activate()
      end
    end
  end
  assert(typed == "/craft storage set hours ", tostring(typed))
  print("CASE the Storage page draws and acts: PASS")
end
print("ALL PASS")
