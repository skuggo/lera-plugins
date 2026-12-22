-- atlas_names: colour markup comes off a name, your own name wins, and two
-- shipped areas that would show the same name are told apart by owner.
package.path = "3scapes/atlas/?.lua;" .. package.path

local failures = 0
local function check(name, ok, detail)
  print("CASE " .. name .. ": " .. (ok and "PASS" or ("FAIL" .. (detail and (" - " .. tostring(detail)) or ""))))
  if not ok then failures = failures + 1 end
end

local names = require("atlas_names")
check("markup_comes_off", names.plain("@hired:Grocery Store@") == "Grocery Store")
check("no_shipped_map_shows_the_plain_name", names.label(nil, "@hired:Grocery Store@") == "Grocery Store")

local owners = { ["@hired:Grocery Store@"] = "Tuesdai", ["@higreen:Grocery Store@"] = "Sioux",
  ["Kyoto"] = "Dozy" }
names.set_shipped({
  area_names = function() return { "@higreen:Grocery Store@", "@hired:Grocery Store@", "Kyoto" } end,
  area_owner = function(n) return owners[n] end,
})
check("clashing_names_get_their_owner", names.label(nil, "@hired:Grocery Store@") == "Grocery Store (Tuesdai)",
  names.label(nil, "@hired:Grocery Store@"))
check("each_its_own", names.label(nil, "@higreen:Grocery Store@") == "Grocery Store (Sioux)")
check("a_unique_name_stays_plain", names.label(nil, "Kyoto") == "Kyoto")
local m = { get_area = function() return { display = "My shop" } end }
check("your_own_name_still_wins", names.label(m, "@hired:Grocery Store@") == "My shop")

if failures > 0 then print(failures .. " FAILURES"); os.exit(1) end
print("ALL PASS")
