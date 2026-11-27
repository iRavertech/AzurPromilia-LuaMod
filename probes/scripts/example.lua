-- 问题：UnityEngine.Screen 能不能用？当前分辨率是多少？（最小模板，照着改）
-- 级别：L0（只读）
-- 参数：无
-- 可见影响：无
--
-- 运行：python LuaMod\probes\probe.py eval LuaMod\probes\scripts\example.lua
-- 规范：LuaMod\probes\PROBE_RULES.md
local ctx, args = ...

-- Lookup 不会抛错；看 info.reachable 才知道类型是不是真的绑定上了。
local screen, info = ctx.Lookup("UnityEngine.Screen")

local size
if info.reachable then
  local ok, width, height = ctx.Try(function() return screen.width, screen.height end)
  size = ok and { width = width, height = height } or { error = width }
end

ctx.Frames(2)   -- 让出两帧（真正耗时的循环里要用 ctx.Yield 分帧）
ctx.Log("Screen reachable: %s", tostring(info.reachable))
return { screen = info, size = size, elapsed = ctx.Elapsed() }
