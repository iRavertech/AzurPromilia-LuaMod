-- 问题：给定的每个 CS 类型，通过 xLua 能不能访问到？指定的静态成员能不能读？
-- 级别：L0（只读）
-- 参数：types（类型全名列表）；members（可选，{ ["类型全名"] = { "静态成员名", ... } }）
-- 可见影响：无
-- 例：{ types = { "UnityEngine.Screen" }, members = { ["UnityEngine.Screen"] = { "width" } } }
return function(ctx, args)
  local types = type(args.types) == "table" and args.types or {}
  local members = type(args.members) == "table" and args.members or {}
  local result, reachable = {}, 0
  for index, name in ipairs(types) do
    local value, info = ctx.Lookup(name)
    if info.reachable then
      reachable = reachable + 1
      for _, member in ipairs(type(members[name]) == "table" and members[name] or {}) do
        info.members = info.members or {}
        local ok, got = ctx.Try(function() return value[member] end)
        info.members[member] = ok and { lua_type = type(got), text = ctx.SafeValue(got) } or { error = got }
      end
    end
    result[name] = info
    if index % 16 == 0 then ctx.Yield({ done = index, total = #types }) end
  end
  ctx.Log("%d / %d types reachable", reachable, #types)
  return { reachable = reachable, total = #types, types = result }
end
