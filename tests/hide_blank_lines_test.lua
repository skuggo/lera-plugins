-- hide_blank_lines: blank lines hide, except one above and one below a
-- yellow section header.
package.path = "generic/?.lua;" .. package.path
local printed = {}
print = function(s) printed[#printed + 1] = s end
local M = require("hide_blank_lines")
local fails = 0
local function check(name, ok)
  io.stdout:write(string.format("CASE %s: %s\n", name, ok and "PASS" or "FAIL"))
  if not ok then fails = fails + 1 end
end
local Y, R = "\27[33m", "\27[0m"

-- Feed lines; return what reaches the screen, printed blanks included.
local function run(lines)
  M._reset(); printed = {}
  local shown = {}
  local real_print = print
  print = function(s) shown[#shown + 1] = s end
  for _, l in ipairs(lines) do
    local out = M.on_line(l)
    if out then shown[#shown + 1] = out end
  end
  print = real_print
  return shown
end

local s = run({ "a line.", "", "b line.", "   " })
check("plain blank lines hide", #s == 2 and s[1] == "a line." and s[2] == "b line.")

s = run({ "end of a section.", " ", Y .. "Commands" .. R, " ", "In the hall:" })
check("a header keeps a blank above and below",
  #s == 5 and s[2] == "" and s[3] == Y .. "Commands" .. R and s[4] == " ")

s = run({ "text.", Y .. "Winning" .. R, "more text." })
check("no blank is made where the page had none", #s == 3)

s = run({ "x.", "", "\27[1;33mThe spoils" .. R, "" })
check("bright yellow headers count", #s == 4 and s[2] == "")

s = run({ "x.", "", Y .. "You have gained 50 experience points." .. R, "" })
check("a yellow sentence is not a header", #s == 2)

s = run({ "x.", "", "\27[32mSieges" .. R, "" })
check("a header in another colour is not a section header", #s == 2)

if fails > 0 then print(fails .. " FAILURE(S)") os.exit(1) end
io.stdout:write("hide_blank_lines_test: all cases passed\n")
