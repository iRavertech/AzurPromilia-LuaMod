-- 问题：游戏自带调试/GM 各页面的类都有哪些成员（也就是这些面板能做什么）？
-- 级别：L0（只读：只列成员名，不调用、不实例化）
-- 参数：types（逗号分隔的完整类名，默认查调试相关的 10 个）
-- 可见影响：无
--
-- 运行：python LuaMod\probes\probe.py eval LuaMod\probes\scripts\debug\debug_surface_members.lua
-- 规范：LuaMod\probes\PROBE_RULES.md
local ctx, args = ...

local TYPES = {
  "Lens.Tools.RuntimeDebug.Systems.RuntimeDebugSystem",
  "Lens.Tools.RuntimeDebug.RuntimeDebugActionHelper",
  "Lens.Gameplay.Modules.BigWorld.DebugCmdManager",
  "AzurEngine.Streamix.Debug",
  "Lens.Gameplay.Tools.RuntimeDebug.RuntimeDebugOverlay",
  "Gameplay.Modules.BigWorld.Manager.DebugManager",
}
if args and type(args.types) == "string" and args.types ~= "" then
  TYPES = {}
  for name in string.gmatch(args.types, "[^,]+") do TYPES[#TYPES + 1] = name end
end

local function sorted_names(set, sequence)
  local out = {}
  if type(set) == "table" then
    if sequence then
      for i = 1, #set do out[#out + 1] = tostring(set[i]) end
    else
      for k, v in pairs(set) do if v then out[#out + 1] = tostring(k) end end
    end
  end
  table.sort(out)
  return out
end

local report = {}
for _, type_name in ipairs(TYPES) do
  local ok, handle = ctx.Try(function() return ctx.Native.class(type_name) end)
  if not ok or handle == nil then
    report[type_name] = { found = false }
  else
    local okm, methods = ctx.Try(function() return ctx.Native.methods(handle) end)
    local okf, fields = ctx.Try(function() return ctx.Native.fields(handle) end)
    local okp, props = ctx.Try(function() return ctx.Native.props(handle) end)
    report[type_name] = {
      found = true,
      methods = okm and sorted_names(methods, false) or {},
      fields = okf and sorted_names(fields, true) or {},
      props = okp and sorted_names(props, false) or {},
    }
  end
  ctx.Yield({ stage = type_name })
end
ctx.Log("%d types", #TYPES)
return report
