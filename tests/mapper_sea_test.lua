-- The Sea of Chaos: every room shares one game number, so the mapper places
-- its rooms by dead reckoning from the directions sent, one area per layer,
-- afresh each run, and keeps none of it.
package.path = "3scapes/?.lua;3scapes/atlas/?.lua;generic/?.lua;tests/?.lua;" .. package.path

local failures = 0
local out = print
local function check(name, ok, detail)
  out("CASE " .. name .. ": " .. (ok and "PASS" or ("FAIL" .. (detail and (" - " .. tostring(detail)) or ""))))
  if not ok then failures = failures + 1 end
end

local clock = 1000
lera = { time = function() return clock end }
local stored = nil
store = { load = function() end, get = function() return stored end, set = function(d) stored = d end,
  save = function() end, path = function() return "/tmp" end }
local ri = { room = nil, room_id = nil, area = nil, exits = {}, dest = {} }
local change_cbs, contents_cbs, info_cbs = {}, {}, {}
local fake_roominfo = {
  room = function() return ri.room end,
  room_id = function() return ri.room_id end,
  area = function() return ri.area end,
  exits = function() return ri.exits end,
  exit_destinations = function() return ri.dest end,
  is_synced = function() return ri.room_id ~= nil end,
  monsters = function() return {} end,
  on_room_change = function(fn) change_cbs[#change_cbs + 1] = fn; return #change_cbs end,
  off_room_change = function() return true end,
  on_room_contents = function(fn) contents_cbs[#contents_cbs + 1] = fn; return #contents_cbs end,
  on_room_info = function(fn) info_cbs[#info_cbs + 1] = fn; return #info_cbs end,
  off_room_info = function() return true end,
  off_room_contents = function() return true end,
}
plugin = { get = function(name) if name == "roominfo" then return fake_roominfo end end }
ui = { box = function() end, rect = function(x, y, w, h) return { x = x, y = y, w = w, h = h } end,
  text = function() end }
local real_require = require
require = function(name)
  if name == "command" then return { register = function() return 1 end, unregister = function() return true end } end
  return real_require(name)
end
print = function() end

local SEA_NUM = 4242
local DOCK = 266

local function fresh(saved)
  package.loaded["mapper"] = nil
  stored = saved
  change_cbs, contents_cbs, info_cbs = {}, {}, {}
  local mp = require("mapper")
  mp.on_load()
  return mp
end

-- Enter a room the way the game does: Room.Info (skipped when it looks the
-- same as the last one; roominfo reports a change only for a new name or
-- number), then Room.Contents marked as an entry. `late`: Room.Info comes
-- after the entry instead.
local last_sig, last_ident = nil, nil
local late = false
local function enter(id, name, area, exits, dest)
  local sig = id .. "|" .. name .. "|" .. table.concat(exits or {}, ",")
  local function info()
    if sig == last_sig then return end
    ri.room_id, ri.room, ri.area, ri.exits, ri.dest = id, name, area, exits or {}, dest or {}
    if id .. "|" .. name ~= last_ident then
      for _, fn in ipairs(change_cbs) do fn(name, nil) end
    end
    for _, fn in ipairs(info_cbs) do fn({ room = name }) end
    last_sig, last_ident = sig, id .. "|" .. name
  end
  local function contents()
    for _, fn in ipairs(contents_cbs) do fn({ entry = true }) end
  end
  if late then contents(); info() else info(); contents() end
end

local function sea_room(layer, exits)
  enter(SEA_NUM, "Layer " .. ({ "one", "two", "three" })[layer] .. " of the Sea of Chaos", "The Sea of Chaos", exits,
    {})
end

local function count(t) local n = 0 for _ in pairs(t or {}) do n = n + 1 end return n end

local mp = fresh(nil)
enter(DOCK, "A swirling Sea of Chaos", "The Sea of Chaos", { "enter" }, {})
mp.on_input("enter")
sea_room(1, { "e", "s" })
local start = mp.current_room()
check("entering_the_sea_places_you", start ~= nil and mp.is_sea_cell(start.id))
check("on_a_layer_area", start and start.area == "Sea of Chaos: layer 1", start and start.area)
check("never_linked_to_the_dock", count(mp.get_room(DOCK).connections) == 0)

mp.on_input("e")
sea_room(1, { "w", "e" })
local east = mp.current_room()
check("a_move_makes_a_new_cell", east and east.id ~= start.id)
check("linked_back_the_way_you_came", east and east.connections.w == start.id)
check("and_forward_from_the_start", mp.get_room(start.id).connections.e == east.id)

-- Same name and same exits: the game skips Room.Info, the entry still counts.
mp.on_input("e")
sea_room(1, { "w", "e" })
local east2 = mp.current_room()
check("a_lookalike_room_is_still_a_move", east2 and east2.id ~= east.id
  and east2.connections.w == east.id)

-- A command that is not an exit of the room moved you nowhere.
mp.on_input("kill crab")
mp.on_input("w")
sea_room(1, { "w", "e" })
check("non_moves_are_skipped", mp.current_room().id == east.id)

-- A blocked move stays queued; the next real move must not take its place.
mp.on_input("e")
mp.on_line("A corrupted crab blocks your way!")
mp.on_input("w")
sea_room(1, { "e", "s" })
check("a_blocked_move_is_not_taken_for_the_next", mp.current_room().id == start.id)

-- A move sent long ago that never happened is dropped.
mp.on_input("s")          -- refused with no line the mapper knows
clock = clock + 30
mp.on_input("e")
sea_room(1, { "w", "e" })
check("a_stale_move_is_dropped", mp.current_room().id == east.id)

-- A typo's "What?" must not cost the move typed after it.
mp.on_input("e")
mp.on_line("What?")
sea_room(1, { "w", "e" })
check("a_typo_does_not_drop_the_next_move", mp.current_room().id == east2.id,
  table.concat(mp.sea_trace(), " | "))
-- A direction with no exit here is what "What?" answers.
mp.on_input("n")
mp.on_line("What?")
mp.on_input("w")
sea_room(1, { "w", "e" })
check("what_drops_the_move_that_has_no_exit", mp.current_room().id == east.id)
mp.on_input("w")
sea_room(1, { "e", "s" })
mp.on_input("e")
sea_room(1, { "w", "e" })

-- Back to the start: the same cell, not a new one.
mp.on_input("w")
sea_room(1, { "e", "s" })
check("walking_back_finds_the_same_cell", mp.current_room().id == start.id)

-- In a corridor both ways look alike: only the block line tells.
mp.on_input("e"); sea_room(1, { "w", "e" })
mp.on_input("e"); sea_room(1, { "w", "e" })
mp.on_input("e")
mp.on_line("A corrupted crab blocks your way!")
mp.on_input("w"); sea_room(1, { "w", "e" })
check("a_block_in_a_corridor_is_not_a_move", mp.current_room().id == east.id)
mp.on_input("w"); sea_room(1, { "e", "s" })

-- Through the portal to layer 2 and back again.
mp.on_input("portal")
sea_room(2, { "n" })
local up = mp.current_room()
check("a_portal_starts_the_next_layer", up and up.area == "Sea of Chaos: layer 2", up and up.area)
mp.on_input("n")
sea_room(2, { "s", "portal" })
mp.on_input("s")
sea_room(2, { "n" })
mp.on_input("portal")
sea_room(1, { "e", "s" })
check("the_portal_back_lands_where_you_left", mp.current_room().id == start.id)

-- Out of the sea: the dock is placed by its own number, unlinked to cells.
enter(DOCK, "A swirling Sea of Chaos", "The Sea of Chaos", { "enter" }, {})
check("leaving_returns_to_real_rooms", mp.current_room().id == DOCK)
check("the_dock_keeps_no_sea_link", count(mp.get_room(DOCK).connections) == 0)

-- A new run starts afresh.
mp.on_input("enter")
sea_room(1, { "n" })
check("a_new_run_forgets_the_old_one", mp.get_room(east.id) == nil
  and mp.current_room().id == start.id)

-- A move with no direction sent (a flee): lost, the layer starts again.
mp.on_input("n")
sea_room(1, { "s" })
local north = mp.current_room().id
sea_room(1, { "w", "n", "e" })
check("lost_restarts_the_layer", mp.get_room(north) == nil and mp.current_room() ~= nil)

-- Nothing of the sea survives a reload (made from outside the sea).
enter(DOCK, "A swirling Sea of Chaos", "The Sea of Chaos", { "enter" }, {})
mp.on_unload()
check("the_save_held_sea_cells", stored ~= nil)
mp = fresh(stored)
check("no_sea_cell_is_kept", mp.get_room(start.id) == nil)
check("no_layer_area_is_kept", mp.get_area("Sea of Chaos: layer 1") == nil)

-- Loaded while standing in the sea: the run starts where you stand.
ri.room_id, ri.room, ri.area, ri.exits = SEA_NUM, "Layer 3 of the Sea of Chaos", "The Sea of Chaos", { "e" }
last_sig, last_ident = nil, nil
mp = fresh(nil)
local here = mp.current_room()
check("loading_in_the_sea_places_you", here ~= nil and here.area == "Sea of Chaos: layer 3")
mp.on_input("e")
sea_room(3, { "w" })
check("and_the_map_grows_from_there", mp.current_room() and mp.current_room().id ~= here.id)

-- Following someone: you send nothing; the leader's leave line says where.
local function follow_case(label)
  last_sig, last_ident = nil, nil
  ri.room_id, ri.room = nil, nil
  mp = fresh(nil)
  enter(DOCK, "A swirling Sea of Chaos", "The Sea of Chaos", { "enter" }, {})
  mp.on_line("Skuggis leaves enter.")
  sea_room(1, { "e", "s" })
  local f0 = mp.current_room()
  mp.on_line("Bosse leaves following Skuggis.")
  mp.on_line("Skuggis leaves east.")
  sea_room(1, { "w", "e" })
  local f1 = mp.current_room()
  check(label .. "_a_follower_moves_with_the_leader", f1 and f0 and f1.id ~= f0.id
    and f1.connections.w == f0.id, table.concat(mp.sea_trace(), " | "))
  mp.on_line("Skuggis leaves east.")
  sea_room(1, { "w", "e" })
  mp.on_line("Skuggis leaves west.")
  sea_room(1, { "w", "e" })
  check(label .. "_and_back_onto_the_same_room", mp.current_room().id == f1.id)
  check(label .. "_the_first_room_keeps_its_exits", mp.get_room(f0.id).connections.s ~= nil)
end
follow_case("in_order")

-- Room.Info after the entry (or a frame that lags a room): the same map.
late = true
last_sig, last_ident = nil, nil
ri.room_id, ri.room = nil, nil
mp = fresh(nil)
enter(DOCK, "A swirling Sea of Chaos", "The Sea of Chaos", { "enter" }, {})
mp.on_input("enter")
sea_room(1, { "e", "s" })
local l0 = mp.current_room()
check("late_frames_start_a_run", l0 and l0.area == "Sea of Chaos: layer 1", l0 and l0.area)
mp.on_input("e"); sea_room(1, { "w", "e" })
local l1 = mp.current_room()
check("late_frames_still_move", l1 and l1.id ~= l0.id and l1.connections.w == l0.id)
check("late_frames_fix_the_exits", l1 and l1.connections.e ~= nil and l1.connections.s == nil)
mp.on_input("e"); sea_room(1, { "w", "e" })
mp.on_input("w"); sea_room(1, { "w", "e" })
check("late_frames_walk_back", mp.current_room().id == l1.id)
mp.on_input("portal"); sea_room(2, { "portal", "n" })
local l2 = mp.current_room()
check("late_frames_follow_a_portal", l2 and l2.area == "Sea of Chaos: layer 2", l2 and l2.area)
follow_case("late")
check("no_false_lost_in_late_order", (function()
  for _, t in ipairs(mp.sea_trace()) do if t:find("lost") then return false end end
  return true end)(), table.concat(mp.sea_trace(), " | "))

out(failures == 0 and "ALL PASS" or (failures .. " FAILURES"))
os.exit(failures == 0 and 0 or 1)
