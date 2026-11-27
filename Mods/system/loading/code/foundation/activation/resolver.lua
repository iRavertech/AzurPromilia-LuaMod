-- Pure dependency resolution. No storage, UI, game API, globals or listeners.
local M = {}
local dependencySchema = require("ext.foundation.activation.dependency_schema")
local function copy(value)
  if type(value) ~= "table" then return value end
  local result = {}; for key, item in pairs(value) do result[key] = copy(item) end
  return result
end
local function array(set)
  local result = {}; for name, enabled in pairs(set) do if enabled then result[#result + 1] = name end end
  table.sort(result); return result
end
local function explicit_set(catalog, names)
  local result = {}
  for _, name in ipairs(names or {}) do
    if not catalog.entries[name] then return nil, "文件不存在：" .. tostring(name) end
    if not catalog.entries[name].core and not catalog.entries[name].retired then result[name] = true end
  end
  return result
end
function M.Resolve(catalog, names, options)
  if type(names)~="table" or (options~=nil and type(options)~="table") then
    return nil,"勾选配置格式不正确"
  end
  for key,value in pairs(options or {}) do
    if type(key)~="string" or type(value)~="boolean" then return nil,"开关配置必须是布尔值" end
  end
  local manual, err = explicit_set(catalog, names)
  if not manual then return nil, err end
  local effective, order, visiting, required_by = {}, {}, {}, {}
  local function visit(name, owner)
    local entry = catalog.entries[name]
    if not entry then return false, "缺少前置文件：" .. name end
    if entry.retired then return true end
    if owner then
      required_by[name] = required_by[name] or {}
      required_by[name][owner] = true
    end
    if visiting[name] then return false, "前置依赖成环：" .. name end
    if effective[name] then return true end
    visiting[name] = true
    for _, dependency in ipairs(entry[dependencySchema.InitializationKey()] or {}) do
      local ok, message = visit(dependency, name)
      if not ok then return false, message end
    end
    visiting[name] = nil
    effective[name] = true
    order[#order + 1] = name
    return true
  end
  for _, name in ipairs(catalog.core or {}) do
    local ok, message = visit(name)
    if not ok then return nil, message end
  end
  for _, name in ipairs(array(manual)) do
    local ok, message = visit(name)
    if not ok then return nil, message end
  end
  -- Passive page helpers are enabled prerequisites, loaded when the page opens.
  -- They may refer back to an already loaded controller without an init cycle.
  local frontier = {}; for name in pairs(effective) do frontier[#frontier + 1] = name end
  local function allow_late(name, owner)
    local entry = catalog.entries[name]
    if not entry then return false, "缺少页面前置：" .. name end
    if entry.retired then return true end
    required_by[name] = required_by[name] or {}; required_by[name][owner] = true
    if effective[name] then return true end
    effective[name] = true; frontier[#frontier + 1] = name
    for _, dependency in ipairs(entry[dependencySchema.InitializationKey()] or {}) do
      local ok, message = allow_late(dependency, name)
      if not ok then return false, message end
    end
    return true
  end
  local index = 1
  while index <= #frontier do
    local owner = frontier[index]; index = index + 1
    for _,field in ipairs(dependencySchema.DeferredFields()) do
      for _, dependency in ipairs(catalog.entries[owner][field] or {}) do
        local ok, message = allow_late(dependency, owner)
        if not ok then return nil, message end
      end
    end
  end
  local retained_options=copy(options or {})
  for _,id in ipairs(catalog.retired_options or {})do retained_options[id]=nil end
  return {
    schema_version = 2, explicit = array(manual), manual = manual,
    effective = effective, order = order, required_by = required_by,
    options = retained_options,
  }
end
return M
