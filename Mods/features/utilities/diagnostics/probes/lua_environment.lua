-- 问题：游戏自己的 Lua 环境里有什么？（全局变量、已加载的包、搜索器；只列名字和类型）
-- 级别：L0（只读）
-- 参数：无
-- 可见影响：无
return function(ctx)
  local globals, count = {}, 0
  for name, value in pairs(_G) do
    if type(name) == "string" then
      globals[name] = type(value)
      count = count + 1
    end
  end
  ctx.Yield({ stage = "globals", count = count })
  local loaded = {}
  for name in pairs(package.loaded) do
    if type(name) == "string" then loaded[#loaded + 1] = name end
  end
  table.sort(loaded)
  local cs_cached = {}
  local cs = rawget(_G, "CS")
  if type(cs) == "table" then
    -- only what xLua already cached on the CS table; nothing new is looked up
    for name, value in pairs(cs) do
      if type(name) == "string" then cs_cached[name] = type(value) end
    end
  end
  ctx.Log("%d globals, %d loaded packages", count, #loaded)
  return { lua_version = _VERSION, globals = globals, loaded = loaded, searchers = #package.searchers,
    path = package.path, cpath = package.cpath, cs_cached = cs_cached }
end
