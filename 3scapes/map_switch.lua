-- Map switch: one map pane that shows either mapview's map or the atlas
-- (with its own [Top] / [3D] views), switched by a button on the pane's
-- bottom border. The choice is remembered.
--
-- The atlas keeps one set of buttons and pick state, so it draws in one
-- place at a time: while its full popup is open (/atlas, or Atlas in the
-- Windows launcher), this pane shows mapview's map and goes back after.
--
-- Use: wm.assign("map", plugin.get("map_switch").pane, { title = ... }).
local M = { name = "map_switch", version = "1.0", priority = 75 }

local mode = "mapview"           -- "mapview" or "atlas"
local last_w, last_h = 0, 0      -- the pane's size at the last draw
local button = nil               -- { x, w } of the switch on the bottom border

local function atlas() return plugin.get("atlas") end
local function mapview() return plugin.get("mapview") or plugin.get("mapper") end

-- Whether the atlas may draw here now: chosen, loaded, and not open in its
-- own popup.
local function atlas_here()
  local a = atlas()
  if mode ~= "atlas" or not a or not a.render then return false end
  return not (a.is_open and a.is_open())
end

-- What the pane draws: the atlas or mapview's map.
local function current()
  if atlas_here() then return atlas() end
  return mapview()
end

local function save()
  store.set({ mode = mode })
  store.save()
end

-- Show `m` ("mapview" or "atlas") in the pane.
function M.set_mode(m)
  if m ~= "atlas" and m ~= "mapview" then return false end
  mode = m
  save()
  if ui and ui.dirty then ui.dirty() end
  return true
end

function M.mode() return mode end

function M.toggle()
  return M.set_mode(mode == "atlas" and "mapview" or "atlas")
end

-- The pane's title: what it shows.
function M.title()
  if atlas_here() then return "Atlas" end
  local mp = plugin.get("mapper")
  if mp and mp.is_mapping and mp.is_mapping() then return "Map [MAPPING]" end
  return "Map"
end

local function rect_xywh(rect)
  if type(rect.x) == "function" then return rect:x(), rect:y(), rect:w(), rect:h() end
  return rect.x, rect.y, rect.w, rect.h
end

-- The switch's text: where a click takes you.
local function button_text()
  if mode == "atlas" then return "[Map]" end
  return "[Atlas]"
end

M.pane = {}

function M.pane.render(rect, opts)
  local view = current()
  if view and view.render then view.render(rect, opts) end
  local x, y, w, h = rect_xywh(rect)
  last_w, last_h = w, h
  button = nil
  -- Only with room for it beside the border's corners, and only when the
  -- atlas is loaded to switch to.
  local text = button_text()
  if not atlas() or w < #text + 4 or h < 3 then return end
  local bx = w - #text - 2
  button = { x = bx, w = #text }
  ui.text(ui.rect(x + bx, y + h - 1, #text, 1), text)
end

-- A click on the switch toggles; anything else goes to what is shown.
function M.pane.on_pointer(event)
  local fx = event.fx or (event.x + 0.5)
  local fy = event.fy or (event.y + 0.5)
  if button and fy >= last_h - 1 and fx >= button.x and fx < button.x + button.w then
    if event.kind == "up" and (event.button == nil or event.button == "left") then M.toggle() end
    return true
  end
  local view = current()
  if view and view.on_pointer then return view.on_pointer(event) end
  return false
end

function M.pane.on_wheel(event)
  local view = current()
  if view and view.on_wheel then return view.on_wheel(event) end
  return false
end

function M.pane.scroll(lines)
  local view = current()
  if view and view.scroll then return view.scroll(lines) end
  return false
end

local command_id = nil

function M.on_load()
  store.load()
  local data = store.get()
  if type(data) == "table" and (data.mode == "atlas" or data.mode == "mapview") then
    mode = data.mode
  end
  local ok, command = pcall(require, "command")
  if ok and command then
    command_id = command.register({
      name = "/mapswitch",
      usage = "/mapswitch [atlas|map]",
      summary = "Show the atlas or the normal map in the map pane",
      description = "The map pane shows mapview's map or the atlas (with its Top and 3D "
        .. "views). Click [Atlas] or [Map] on the pane's bottom border, or name one here; "
        .. "with nothing named it switches.",
      accepts_args = true,
      handler = function(args)
        local a = tostring(args or ""):match("^%s*(%S*)")
        if a == "atlas" then M.set_mode("atlas")
        elseif a == "map" or a == "mapview" then M.set_mode("mapview")
        else M.toggle() end
        print("[map] the map pane shows " .. (mode == "atlas" and "the atlas" or "the normal map"))
      end,
    })
  end
end

function M.on_unload()
  save()
  if command_id then
    local ok, command = pcall(require, "command")
    if ok and command then pcall(command.unregister, command_id) end
    command_id = nil
  end
end

return M
