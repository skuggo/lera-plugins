-- The atlas test stub records each vector call and can drop them for a
-- terminal without the GUI layer.
local stubs = dofile("tests/atlas_stubs.lua")
local failures = 0
local function check(name, ok)
  print("CASE " .. name .. ": " .. (ok and "PASS" or "FAIL"))
  if not ok then failures = failures + 1 end
end

ui = stubs.ui()
local r = ui.rect(0, 0, 10, 10)
ui.line(r, 1, 1, 2, 2, { dash = 0.5 })
ui.polygon(r, { 1, 1, 2, 1, 2, 2 })
ui.label(r, 1, 1, "climb tree")
check("records_each_kind", #stubs.drawn() == 3 and #stubs.drawn("line") == 1
  and stubs.drawn("label")[1].text == "climb tree" and stubs.drawn("line")[1].opts.dash == 0.5)
check("short_polygon_errors", not pcall(ui.polygon, r, { 1, 1, 2, 2 }))
ui = stubs.ui({ vectors = false })
check("terminal_has_no_vector_calls", ui.line == nil and ui.polygon == nil and #stubs.drawn() == 0)

if failures > 0 then print(failures .. " FAILURES"); os.exit(1) end
print("ALL PASS")
