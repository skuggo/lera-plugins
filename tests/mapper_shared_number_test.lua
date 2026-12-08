-- mapper shared numbers: the game reports one number for every cell of a
-- server the explorer counts as one room (the mages' astral plane is all
-- 60500). The shipped map has each cell; the commands sent place you.
package.path = "3scapes/?.lua;3scapes/atlas/?.lua;generic/?.lua;" .. package.path

local failures = 0
local function check(name, ok, detail)
  print("CASE " .. name .. ": " .. (ok and "PASS" or ("FAIL" .. (detail and (" - " .. tostring(detail)) or ""))))
  if not ok then failures = failures + 1 end
end

-- ---- stubs ------------------------------------------------------------------
local clock = 1000
lera = { time = function() return clock end }
local stored = nil
store = {
  load = function() end,
  get = function() return stored end,
  set = function(d) stored = d end,
  save = function() end,
  path = function() return "/tmp" end,
}
local ri_state = { room = nil, room_id = nil, area = nil, exits = {}, dest = {}, monsters = {} }
local ri_change, ri_frame = {}, {}
local fake_roominfo = {
  room = function() return ri_state.room end,
  room_id = function() return ri_state.room_id end,
  area = function() return ri_state.area end,
  exits = function() return ri_state.exits end,
  exit_destinations = function() return ri_state.dest end,
  is_synced = function() return ri_state.room_id ~= nil end,
  monsters = function() return ri_state.monsters end,
  on_room_change = function(fn) ri_change[#ri_change + 1] = fn; return #ri_change end,
  off_room_change = function() return true end,
  on_room_contents = function() return 1 end,
  off_room_contents = function() return true end,
  on_room_info = function(fn) ri_frame[#ri_frame + 1] = fn; return #ri_frame end,
  off_room_info = function() return true end,
}
plugin = { get = function(name)
  if name == "roominfo" then return fake_roominfo end
end }
ui = { box = function() end, rect = function(x, y, w, h) return { x = x, y = y, w = w, h = h } end,
  text = function() end }
local real_require = require
require = function(name)
  if name == "command" then return { register = function() return 1 end, unregister = function() return true end } end
  return real_require(name)
end

-- The tower (10) has a rift into cell A; A, B and C are a row of cells
-- (west to east), all reported as 60500 (also shipped, as the server).
local A, B, C, SHARED = 1000000001, 1000000002, 1000000003, 60500
package.loaded["sfx.index"] = { format = "mudmap-index", version = 1,
  areas = { Mages = { file = "mages", rooms = 5 } },
  rooms = { [10] = "Mages", [SHARED] = "Mages", [A] = "Mages", [B] = "Mages", [C] = "Mages" } }
package.loaded["sfx.mages"] = { format = "atlas-area", version = 1, mudmap = 1,
  area = { name = "Mages", mode = "fixed" },
  rooms = {
    [10] = { name = "Nexus", exits = { "d" }, connections = {}, path = "m/nexus" },
    [SHARED] = { name = "Astral", exits = {}, connections = {}, path = "m/astral/vr" },
    [A] = { name = "A thinning in the Veil", exits = { "e" }, connections = { e = B },
      path = "m/astral/vr:8.17", standin = true, shares = SHARED },
    [B] = { name = "The Astral Plane", exits = { "w", "e" }, connections = { w = A, e = C },
      path = "m/astral/vr:9.17", standin = true, shares = SHARED },
    [C] = { name = "The Astral Plane", exits = { "w" }, connections = { w = B },
      path = "m/astral/vr:10.17", standin = true, shares = SHARED },
  },
  links = { [10] = { { command = "rift", to = A, kind = "action" } },
    [A] = { { command = "rift", to = 10, kind = "action" } } } }
local layer = require("atlas_mudmap").new("sfx.")

local mp = require("mapper")
mp.on_load()
mp.set_shipped(layer)

local last = nil
local function frame(id, name, exits, dest)
  local changed = id ~= ri_state.room_id or name ~= ri_state.room
  ri_state.room_id, ri_state.room, ri_state.area = id, name, "Mages"
  ri_state.exits, ri_state.dest = exits or {}, dest or {}
  if changed then for _, fn in ipairs(ri_change) do fn(name, last) end end
  for _, fn in ipairs(ri_frame) do fn({ room = name, room_id = id }) end
  last = name
end

check("the_layer_knows_the_cells", layer.cells_sharing(SHARED) and layer.cells_sharing(SHARED)[B]
  and layer.cells_sharing(10) == nil)

frame(10, "Nexus", { "down" }, { down = 0 })
mp.on_input("rift")
clock = clock + 1
frame(SHARED, "A thinning in the Veil", { "east" }, { east = SHARED })
check("the_rift_leads_to_its_cell", mp.current_room().id == A, tostring(mp.current_room().id))
check("the_shared_number_is_not_bound", layer.room(SHARED) and layer.is_standin(A))

mp.on_input("look")
mp.on_input("east")
clock = clock + 1
frame(SHARED, "The Astral Plane", { "west", "east" }, { west = SHARED, east = SHARED })
check("east_moves_one_cell", mp.current_room().id == B, tostring(mp.current_room().id))
check("the_shared_number_is_no_way", mp.get_room(B) and mp.get_room(B).connections.e == C,
  tostring(mp.get_room(B) and mp.get_room(B).connections.e))

-- Two moves sent at once (a speedwalk): each frame takes the next.
mp.on_send("e")
mp.on_send("w")
clock = clock + 1
frame(SHARED, "The Astral Plane", { "west" }, { west = SHARED })
check("the_first_of_two_moves", mp.current_room().id == C, tostring(mp.current_room().id))
frame(SHARED, "The Astral Plane", { "west", "east" }, { west = SHARED, east = SHARED })
check("the_second_of_two_moves", mp.current_room().id == B, tostring(mp.current_room().id))

-- A snapshot sent again without a move keeps you where you are.
frame(SHARED, "The Astral Plane", { "west", "east" }, { west = SHARED, east = SHARED })
check("a_repeated_snapshot_stays", mp.current_room().id == B, tostring(mp.current_room().id))

mp.on_input("west")
frame(SHARED, "A thinning in the Veil", { "east" }, { east = SHARED })
mp.on_input("rift")
frame(10, "Nexus", { "down" }, { down = 0 })
check("out_by_the_rift", mp.current_room().id == 10, tostring(mp.current_room().id))

if failures > 0 then print(failures .. " FAILURES"); os.exit(1) end
print("ALL PASS")
