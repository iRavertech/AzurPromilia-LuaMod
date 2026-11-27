-- Keyboard polling through the legacy UnityEngine.Input class (xLua CS access).
-- The CS table is populated while the game's LuaEnv is still starting, and a build that
-- ships only the Input System makes these calls throw, so every access is guarded and a
-- failed probe is retried instead of being cached forever.
local M = {}
local input, codes
local available, checked_at = false, nil
local RETRY_SECONDS = 1

local function resolve()
  if input ~= nil then return true end
  local ok, class, enum = pcall(function() return CS.UnityEngine.Input, CS.UnityEngine.KeyCode end)
  if not ok or class == nil or enum == nil then return false end
  input, codes = class, enum
  return true
end

function M.Available()
  if available then return true end
  local now = os.clock()
  if checked_at and now - checked_at < RETRY_SECONDS then return false end
  checked_at = now
  if not resolve() then return false end
  local ok = pcall(function() return input.GetKeyDown(codes.F1) end)
  available = ok
  return available
end

-- KeyCode.F1, KeyCode.Alpha1, KeyCode.LeftControl ... resolved on first use.
M.KeyCode = setmetatable({}, { __index = function(cache, name)
  if not resolve() then return nil end
  local ok, value = pcall(function() return codes[name] end)
  if ok and value ~= nil then rawset(cache, name, value); return value end
  return nil
end })

function M.GetKeyDown(code)
  if code == nil or not M.Available() then return false end
  local ok, value = pcall(input.GetKeyDown, code)
  return ok and value == true
end

function M.GetKey(code)
  if code == nil or not M.Available() then return false end
  local ok, value = pcall(input.GetKey, code)
  return ok and value == true
end

function M.GetKeyUp(code)
  if code == nil or not M.Available() then return false end
  local ok, value = pcall(input.GetKeyUp, code)
  return ok and value == true
end

-- True while every listed modifier is held and `code` went down this frame.
function M.GetChordDown(code, modifiers)
  if not M.GetKeyDown(code) then return false end
  for _, modifier in ipairs(modifiers or {}) do
    if not M.GetKey(modifier) then return false end
  end
  return true
end

-- A press detector for callers that do not run every frame (the framework tick does not):
-- Input.GetKeyDown is true for one rendered frame only, so a tick that skips that frame
-- never sees the press. The detector compares the held state between its own calls and
-- also accepts GetKeyDown, so a press is reported exactly once however the frames fall.
--   local pressed = keyboard.Edge()      -- one detector per caller
--   if pressed(code) then ... end        -- call once per tick per key
function M.Edge()
  local held = {}
  return function(code)
    if code == nil or not M.Available() then return false end
    local ok_down, down = pcall(input.GetKeyDown, code)
    local ok_held, now = pcall(input.GetKey, code)
    down, now = ok_down and down == true, ok_held and now == true
    local before = held[code] == true
    held[code] = now
    return not before and (now or down)
  end
end

return M
