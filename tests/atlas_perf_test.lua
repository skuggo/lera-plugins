-- atlas perf: '/atlas perf' times named functions and puts them back.
package.path = "3scapes/atlas/?.lua;" .. package.path

local failures = 0
local function check(name, ok, detail)
  print("CASE " .. name .. ": " .. (ok and "PASS" or ("FAIL" .. (detail and (" - " .. tostring(detail)) or ""))))
  if not ok then failures = failures + 1 end
end

local perf = require("atlas_perf")
local mod = { work = function(a, b) return a + b, "two" end }
local original = mod.work
check("not_running_at_first", not perf.running())
perf.start({ { mod, "work", "work" }, { mod, "missing", "missing" } })
check("start_wraps_the_function", mod.work ~= original and perf.running())
local x, y = mod.work(2, 3)
mod.work(1, 1)
check("a_wrapped_function_still_returns_everything", x == 5 and y == "two")
local report = perf.stop()
check("stop_puts_the_function_back", mod.work == original and not perf.running())
check("the_report_counts_the_calls", report[2] and report[2]:find("work", 1, true)
  and report[2]:find("2 calls", 1, true), report[2])
check("a_function_never_called_is_left_out", #report == 2, #report)
check("stopping_twice_says_it_is_not_running", perf.stop()[1]:find("not running", 1, true))

if failures > 0 then print(failures .. " FAILURES"); os.exit(1) end
print("ALL PASS")
