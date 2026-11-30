-- Craft.Refining stations of kind "extractor" (players/skuggis/crafting
-- include/gmcp.h, 2026-11-30) show on the Jobs page under Raw Materials:
-- what the round yields and when it finishes, or why it waits.
package.path = "3scapes/crafting/?.lua;" .. package.path
lera = { time = function() return 1000 end }

local state = require("state")

state.apply("Refining", { stations = {
  { building = "Bone Pit", kind = "extractor", material = "calcified bone, marrow",
    due = 1600, duration = 1200, reason = "" },
  { building = "Venom Den", kind = "extractor", material = "", due = 0, duration = 0,
    reason = "waiting for stockpile space (cinv)" },
  { building = "Ore Refinery", kind = "refinery", material = "iron", due = 1300,
    duration = 600, reason = "" },
}, clock = 0 })

local lines = require("pages.jobs").lines(72)
local text = table.concat(lines, "\n")
assert(text:find("Raw Materials", 1, true), "no Raw Materials section")
assert(text:find("Bone Pit", 1, true) and text:find("calcified bone, marrow", 1, true),
  "extractor or its yield missing")
assert(text:find("10m", 1, true), "ETA missing")
assert(text:find("waiting for stockpile space", 1, true), "wait reason missing")
assert(not text:find("Ore Refinery", 1, true), "refineries belong on the Refinery page")
for _, l in ipairs(lines) do
  assert(#l:gsub("\27%[[%d;]*m", "") <= 72, "line wider than 72: " .. l)
end

-- No extractors: no section.
state.apply("Refining", { stations = {}, clock = 0 })
text = table.concat(require("pages.jobs").lines(72), "\n")
assert(not text:find("Raw Materials", 1, true), "empty section shown")
print("Raw material jobs: PASS")
