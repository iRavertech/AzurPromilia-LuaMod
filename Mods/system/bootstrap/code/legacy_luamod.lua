-- Bootstrap-owned compatibility layer for the pre-architecture mod API (LUAMOD.*) used
-- by Mods\mods\*.lua. Loaded directly by ext_preload.lua, never through require, so the
-- registrations survive managed same-root reloads. New code belongs in features/ and
-- uses ext.utils.lifecycle, ext.utils.keyboard and UpdateBeat instead.
local Factory = {}

local function load_cfg(path)
  local cfg = {}
  local file = io.open(path, "r")
  if not file then return cfg end
  for line in file:lines() do
    line = line:gsub("#.*$", "")
    local key, value = line:match("^%s*([%w_%.]+)%s*=%s*(.-)%s*$")
    if key and value ~= "" then cfg[key] = value end
  end
  file:close()
  return cfg
end

local HOTKEYS = {
  { key = "F6",  name = "costume_prev"  },
  { key = "F7",  name = "costume_next"  },
  { key = "F9",  name = "costume_apply" },
  { key = "F10", name = "costume_dump"  },
}

function Factory.Install(context)
  local root, beat, text_log = context.root, context.beat, context.log
  local handlers = {}
  local api = { version = context.version, ticks = {} }

  local function log(fmt, ...)
    local ok, text = pcall(string.format, fmt, ...)
    text_log("info", ok and text or tostring(fmt))
  end
  api.log = log
  function api.register_tick(fn)
    assert(type(fn) == "function", "tick handler must be a function")
    table.insert(api.ticks, fn)
  end
  function api.on_hotkey(name, fn) handlers[name] = fn end
  api.cfg = load_cfg(root .. "/costume.cfg")

  -- This file runs inside the game's LuaEnv constructor. A CS.<type> access before the
  -- constructor has finished makes xLua bind that type through its stripped reflection
  -- path for good, so CS is first probed FIRST_PROBE_TICK ticks (~1.5 s) later.
  -- Scripts in Mods\mods\ must follow the same rule: no CS.* at load time; gate it
  -- behind LUAMOD.cs_ready().
  local FIRST_PROBE_TICK = 90
  local csOk, csTries = false, 0
  function api.cs_ready()
    if csOk then return true end
    csTries = csTries + 1
    if pcall(function() return CS.UnityEngine.Time.realtimeSinceStartup end) then
      csOk = true
      log("CS side usable (after %d probes)", csTries)
    end
    return csOk
  end

  local keys, inputReported = nil, false
  local function ensure_input()
    if keys then return true end
    local ok, kc, inp = pcall(function()
      local KC = CS.UnityEngine.KeyCode
      return { F6 = KC.F6, F7 = KC.F7, F9 = KC.F9, F10 = KC.F10 }, CS.UnityEngine.Input
    end)
    if not ok or not kc or not inp then return false end
    local probeOk = pcall(function() return inp.GetKeyDown(kc.F10) end)
    if not probeOk then
      if not inputReported then
        inputReported = true
        log("UnityEngine.Input unavailable (Input System only?) - legacy hotkeys disabled")
      end
      return false
    end
    keys = kc
    if not inputReported then
      inputReported = true
      log("input polling ok (F6/F7/F9/F10 active)")
    end
    return true
  end
  local function poll_hotkeys()
    -- Nothing to dispatch to: do not poll (and do not log) the costume keys at all.
    if next(handlers) == nil or not ensure_input() then return end
    local input = CS.UnityEngine.Input
    for _, hotkey in ipairs(HOTKEYS) do
      if input.GetKeyDown(keys[hotkey.key]) then
        local fn = handlers[hotkey.name]
        if fn then
          local ok, err = pcall(fn)
          if not ok then log("hotkey %s failed: %s", hotkey.key, tostring(err)) end
        else
          log("hotkey %s (%s): no handler registered yet", hotkey.key, hotkey.name)
        end
      end
    end
  end

  local tickCount = 0
  local listener = assert(beat:CreateListener(function()
    tickCount = tickCount + 1
    rawset(_G, "LUAMOD_TICK_COUNT", tickCount)
    if tickCount == 60 then log("tick alive (60 frames)") end
    if csOk or (tickCount >= FIRST_PROBE_TICK and tickCount % 30 == 0 and api.cs_ready()) then
      local ok, err = pcall(poll_hotkeys)
      if not ok then log("hotkey poll error: %s", tostring(err)) end
    end
    local ticks = api.ticks
    for index = 1, #ticks do
      local ok, err = pcall(ticks[index])
      if not ok then log("tick[%d] error: %s", index, tostring(err)) end
    end
  end, nil), "legacy listener was not created")
  assert(beat:AddListener(listener) ~= false, "legacy listener registration not confirmed")
  rawset(_G, "LUAMOD", api)

  return {
    api = api,
    -- Drops every registration; used when the mods folder is re-run on the same instance.
    Reset = function()
      api.ticks = {}
      for name in pairs(handlers) do handlers[name] = nil end
    end,
    Remove = function()
      local removed = beat:RemoveListener(listener)
      if rawget(_G, "LUAMOD") == api then rawset(_G, "LUAMOD", nil) end
      return removed ~= false
    end,
  }
end

return Factory
