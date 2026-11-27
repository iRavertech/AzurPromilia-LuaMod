-- 问题：这一版是不是开发版？游戏自带的调试层（Lua debug 模块、xLua 调试绑定、URP 运行时调试器）能不能用？
-- 级别：L0（只读：静态属性、已加载的 Lua 表、类型可达性，不调用任何会改状态的函数）
-- 参数：无
-- 可见影响：无
--
-- 运行：python LuaMod\probes\probe.py eval LuaMod\probes\scripts\debug\debug_layer_inventory.lua
-- 规范：LuaMod\probes\PROBE_RULES.md
local ctx, args = ...

local report = {}

-- 1) 构建类型
local function static_of(type_name, member)
  local value, info = ctx.Lookup(type_name)
  if not (info and info.reachable) then return { missing = type_name } end
  local ok, got = ctx.Try(function() return value[member] end)
  if not ok then return { error = tostring(got):match("^[^\n]*") } end
  return { value = ctx.SafeValue(got), lua_type = type(got) }
end

report.build = {
  isDebugBuild = static_of("UnityEngine.Debug", "isDebugBuild"),
  developerConsoleEnabled = static_of("UnityEngine.Debug", "developerConsoleEnabled"),
  isEditor = static_of("UnityEngine.Application", "isEditor"),
  version = static_of("UnityEngine.Application", "version"),
}
ctx.Yield({ stage = "build" })

-- 2) 游戏自己的 Lua 调试模块（包名里带 debug / gm / console / cheat 的已加载模块）
local suspects = {}
for name in pairs(package.loaded) do
  local low = string.lower(tostring(name))
  if low:find("debug") or low:find("^gm") or low:find("%.gm") or low:find("console") or low:find("cheat") then
    suspects[#suspects + 1] = tostring(name)
  end
end
table.sort(suspects)
report.lua_modules = suspects

local function describe(value)
  if type(value) ~= "table" then return { lua_type = type(value) } end
  local keys, n = {}, 0
  for k, v in pairs(value) do
    n = n + 1
    if n <= 40 then keys[#keys + 1] = tostring(k) .. ":" .. type(v) end
  end
  table.sort(keys)
  return { lua_type = "table", entries = n, keys = keys }
end
report.lua_debug_actions = describe(package.loaded["debug.debugActions"])
report.lua_external_debugger = describe(package.loaded["debug.luaExternalDebugger"])
ctx.Yield({ stage = "lua" })

-- 3) xLua 能不能直接碰到调试窗口的 C# 侧
local CS = rawget(_G, "CS")
local function reach(path)
  local cur, walked = CS, {}
  for part in string.gmatch(path, "[^%.]+") do
    if type(cur) ~= "table" then return { broken_at = part, walked = walked } end
    walked[#walked + 1] = part
    local ok, nxt = pcall(function() return cur[part] end)
    if not ok then return { error = tostring(nxt):match("^[^\n]*"), walked = walked } end
    cur = nxt
  end
  local members, n = {}, 0
  if type(cur) == "table" then
    for k, v in pairs(cur) do
      n = n + 1
      if n <= 40 and type(k) == "string" then members[#members + 1] = k .. ":" .. type(v) end
    end
    table.sort(members)
  end
  return { lua_type = type(cur), member_count = n, members = members }
end
report.xlua = {
  runtime_debug_system = reach("Lens.Tools.RuntimeDebug.Systems.RuntimeDebugSystem"),
  runtime_debug_helper = reach("Lens.Tools.RuntimeDebug.RuntimeDebugActionHelper"),
  battle_debug_cmds = reach("Lens.Gameplay.Modules.BigWorld.DebugCmdManager"),
}
ctx.Yield({ stage = "xlua" })

-- 4) Unity 渲染调试器（URP Rendering Debugger）
local dm, info = ctx.Lookup("UnityEngine.Rendering.DebugManager")
report.urp_debugger = { reachable = info and info.reachable or false }
if info and info.reachable then
  local ok, inst = ctx.Try(function() return dm.instance end)
  if ok and inst ~= nil then
    local ok2, ui = ctx.Try(function() return inst.displayRuntimeUI end)
    report.urp_debugger.displayRuntimeUI = ok2 and tostring(ui) or tostring(ui):match("^[^\n]*")
  end
end

ctx.Log("isDebugBuild=%s, %d debug lua modules", tostring(report.build.isDebugBuild.value), #suspects)
return report
