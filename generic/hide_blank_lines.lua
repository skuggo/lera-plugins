-- Hide blank output lines while keeping them in the scrollback buffer.
-- Lines containing only whitespace or ANSI control sequences are hidden,
-- except around a section header: a short line drawn wholly in yellow (as
-- help pages draw "@yellow:Commands@") keeps one blank line above it and
-- one below it, so sections stay apart.

local M = {}
M.name = "hide_blank_lines"
M.version = "1.1"

local SGR = "\27%[([0-9;]*)m"
local CSI = "\27%[[0-9;?]*[ -/]*[@-~]"

-- A blank line was hidden and nothing visible has come since.
local held_blank = false
-- The last visible line was a header; the next blank line is shown.
local after_header = false

-- Strip CSI escape sequences before deciding whether a line has visible text.
local function visible_text(line)
  return ((line or ""):gsub(CSI, ""))
end

-- Whether an SGR parameter list sets a yellow foreground (33 or bright 93).
local function sets_yellow(params)
  for p in (params .. ";"):gmatch("([0-9]*);") do
    if p == "33" or p == "93" then return true end
  end
  return false
end

-- A section header: its first visible character is drawn yellow, no other
-- colour starts before its text ends, and its text is short and does not
-- end like a sentence. Yellow chat or combat lines end in punctuation.
local function is_header(line, text)
  local trimmed = text:match("^%s*(.-)%s*$")
  if #trimmed == 0 or #trimmed > 40 or trimmed:find("[%.!?,;:]$") then
    return false
  end
  local at = line:find(trimmed, 1, true)
  if not at then return false end
  local yellow = false
  for params in line:sub(1, at - 1):gmatch(SGR) do
    yellow = sets_yellow(params)
  end
  return yellow
end

function M.on_line(line)
  local text = visible_text(line)
  if text:match("^%s*$") then
    if after_header then
      after_header = false
      return line
    end
    held_blank = true
    return nil
  end
  local header = is_header(line or "", text)
  if header and held_blank then
    print("")
  end
  held_blank = false
  after_header = header
  return line
end

-- Test hook: forget what the last lines were.
function M._reset()
  held_blank = false
  after_header = false
end

return M
