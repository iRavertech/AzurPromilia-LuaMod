-- Which catalog files are enabled: persisted choice, dependency-resolved snapshot,
-- queued changes (applied by the service host), and saved per-feature options.
local storage = require("ext.services.storage")
local logs = require("ext.services.logs")
local json = require("ext.utils.json")
local catalog = require("config.default.lua_catalog")
local M = {}
local APPLIED = "__EXT_APPLIED_FILE_SELECTION"
local DRAFT = "__EXT_LUA_MANAGER_DRAFT"
local SETTINGS = "runtime/settings/lua_enabled.json"

-- The layout is the single source of physical paths; the catalog only adds metadata.
do
  local layout = rawget(_G, "__EXT_LAYOUT")
  local modules = layout and layout.definition and layout.definition.modules or {}
  for name, entry in pairs(catalog.entries) do
    entry.id = name
    entry.path = entry.path or (modules[name] and modules[name][2]) or (name:gsub("%.", "/") .. ".lua")
  end
end

local function copy(value)
  if type(value) ~= "table" then return value end
  local result = {}; for key, item in pairs(value) do result[key] = copy(item) end
  return result
end
local function array(set)
  local result = {}; for name, enabled in pairs(set) do if enabled then result[#result + 1] = name end end
  table.sort(result); return result
end
local function explicit_set(names)
  local result = {}
  for _, name in ipairs(names or {}) do
    if not catalog.entries[name] then return nil, "文件不存在：" .. tostring(name) end
    if not catalog.entries[name].core and not catalog.entries[name].retired then result[name] = true end
  end
  return result
end
function M.Catalog() return catalog end
local resolver = require("ext.foundation.activation.resolver")
function M.Resolve(names, options)
  return resolver.Resolve(catalog, names, options)
end
function M.Persist(snapshot)
  local names = #snapshot.explicit == 0 and "[]" or json.encode(snapshot.explicit)
  local raw = '{"schema_version":2,"explicit":' .. names .. ',"options":' .. json.encode(snapshot.options or {}) .. '}\n'
  return storage.AtomicWrite(storage.Path(SETTINGS), raw)
end
function M.ReadPersisted()
  local path = storage.Path(SETTINGS)
  if storage.Exists(path) then
    local value, err = storage.ReadJson(path, 131072)
    if not value or value.schema_version ~= 2 or type(value.explicit) ~= "table" then
      return nil, err or "Lua 勾选配置格式不正确"
    end
    return M.Resolve(value.explicit, value.options)
  end
  -- First start: seed the editable settings file from the shipped defaults.
  local defaults = require("ext.utils.config")("selection")
  local snapshot, err = M.Resolve(defaults.explicit or {}, defaults.options or {})
  if snapshot then
    local protected, saved, save_error = pcall(M.Persist, snapshot)
    if not protected or saved ~= true then
      logs.Append("warning", "lua_manager", "config", "默认勾选配置未能写入", tostring(protected and save_error or saved))
    end
  end
  return snapshot, err
end
function M.Applied()
  local value = rawget(_G, APPLIED)
  if value then
    local retired=false
    for name,entry in pairs(catalog.entries)do
      if entry.retired and (value.effective[name] or value.manual[name])then retired=true;break end
    end
    for _,id in ipairs(catalog.retired_options or {})do if value.options[id]~=nil then retired=true;break end end
    if retired then
      local normalized,err=M.Resolve(value.explicit,value.options)
      if normalized then value=normalized;rawset(_G,APPLIED,value)
      else logs.Append("error","lua_manager","retire","文件退役配置归一化失败",err)end
    end
    return value
  end
  local persisted, err = M.ReadPersisted()
  if not persisted then
    logs.Append("warning", "lua_manager", "config", "勾选配置读取失败，使用空白配置", err)
    persisted = assert(M.Resolve({}))
  end
  rawset(_G, APPLIED, persisted)
  return persisted
end
function M.Commit(snapshot)
  rawset(_G, APPLIED, snapshot)
end
function M.View()
  local draft = rawget(_G, DRAFT)
  return draft and draft.snapshot or M.Applied()
end
function M.IsEffective(name)
  local loading=rawget(_G,"__EXT_LOADING_FILE_SELECTION")
  return (loading or M.Applied()).effective[name] == true
end
function M.HasAny(names)
  for _, name in ipairs(names or {}) do if M.IsEffective(name) then return true end end
  return false
end
local function monotonic()
  return require("ext.services.clock").Monotonic()
end
local function queue(names, options, message)
  local snapshot, err = M.Resolve(names, options)
  if not snapshot then return false, err end
  rawset(_G, DRAFT, {snapshot = snapshot, at = monotonic() + 0.15})
  rawset(_G, "__EXT_LUA_MANAGER_MESSAGE", message or "正在应用…")
  return true
end
-- Same-root reload of the current selection (picks up edited module files).
function M.RequestReload()
  local view = M.View()
  return queue(copy(view.explicit), copy(view.options), "正在重载…")
end
local function remove_with_dependents(manual, removed)
  for name in pairs(manual) do
    local one = M.Resolve({name})
    for target in pairs(removed) do
      if one and one.effective[target] then manual[name] = nil; break end
    end
  end
end
function M.SetFile(name, enabled)
  local entry = catalog.entries[name]
  if not entry or entry.core or entry.retired then return false, "必要组件或已退役文件不能单独启用" end
  if enabled and entry.selectable==false then return false,"辅助文件由对应功能自动勾选" end
  local view = M.View()
  local manual = assert(explicit_set(view.explicit))
  if enabled then manual[name] = true
  else remove_with_dependents(manual, {[name] = true}) end
  return queue(array(manual), view.options)
end
function M.SetDirectory(prefix, enabled)
  local view = M.View()
  local manual, removed = assert(explicit_set(view.explicit)), {}
  for name, entry in pairs(catalog.entries) do
    if not entry.core and not entry.retired and entry.path:sub(1, #prefix) == prefix then
      if enabled then
        if entry.selectable~=false then manual[name]=true end
      else removed[name]=true end
    end
  end
  if not enabled then remove_with_dependents(manual, removed) end
  return queue(array(manual), view.options)
end
-- Logical UI groups select their declared files, independent of source layout.
function M.SetFiles(names, enabled)
  if type(names)~="table" then return false,"文件列表格式不正确" end
  local view=M.View()
  local manual,removed=assert(explicit_set(view.explicit)),{}
  for _,name in ipairs(names)do
    local entry=catalog.entries[name]
    if not entry then return false,"文件不存在："..tostring(name)end
    if not entry.core and not entry.retired then
      if enabled then
        if entry.selectable~=false then manual[name]=true end
      else removed[name]=true end
    end
  end
  if not enabled then remove_with_dependents(manual,removed)end
  return queue(array(manual),view.options)
end
function M.DirectoryState(prefix)
  local total, enabled = 0, 0
  for name, entry in pairs(catalog.entries) do
    if not entry.core and not entry.retired and (entry.selectable~=false or M.View().effective[name])
        and entry.path:sub(1, #prefix) == prefix then
      total = total + 1
      if M.View().effective[name] then enabled = enabled + 1 end
    end
  end
  return enabled == 0 and "off" or enabled == total and "on" or "mixed", total
end
function M.Pending() return rawget(_G, DRAFT) ~= nil end
function M.ClearPending() rawset(_G, DRAFT, nil) end
function M.ApplyQueued()
  local draft = rawget(_G, DRAFT)
  if not draft or monotonic() < draft.at or rawget(_G, "__EXT_RELOADING") then return end
  M.ClearPending()
  local ok, _, err = require("ext.loader"):ReloadFiles(draft.snapshot, true)
  rawset(_G, "__EXT_LUA_MANAGER_MESSAGE", ok and "已应用" or "应用失败，请查看日志")
  if not ok then
    pcall(function() require("ext.services.logs").Append("error", "lua_manager", "apply", "Lua 勾选应用失败", err) end)
  end
end
function M.SetOption(id, enabled)
  local definitions = require("ext.ui.options").Definitions()
  local definition = definitions[id]
  if not definition then return false, "开关不存在" end
  if not M.IsEffective(definition.module) then
    local entry=catalog.entries[definition.module]
    return false,"请先启用 "..(entry and entry.path or definition.module:gsub("%.","/")..".lua")
  end
  if M.Pending() then return false,"请等待文件勾选应用完成后再调整运行参数" end
  if definition.session_only then
    if not require("ext.ui.options").Ready(id) then return false,"请先启用文件并选择对象" end
    local changed,err=require("ext.ui.options").Set(id,enabled)
    if changed then logs.Append("info",definition.module,"option",(require("ext.ui.options").Presentation(id,enabled))) end
    return changed,err
  end
  local view = M.Applied()
  local options = copy(view.options)
  options[id] = enabled == true
  local previous_value, readable = require("ext.ui.options").Get(id)
  if not readable then return false,"当前运行参数读取失败" end
  local applied, err = require("ext.ui.options").Set(id, enabled)
  if not applied then return false, err end
  local protected, next_snapshot, save_error = xpcall(function()
    local resolved,resolve_error=M.Resolve(view.explicit,options)
    if not resolved then return nil,resolve_error end
    local saved,error_message=M.Persist(resolved)
    if saved~=true then return nil,error_message or "运行参数保存未确认" end
    return resolved
  end,debug.traceback)
  if not protected or not next_snapshot then
    local cause=protected and save_error or next_snapshot
    local rollback_ok, restored, rollback_error=pcall(function()return require("ext.ui.options").Set(id,previous_value)end)
    if not rollback_ok or restored~=true then
      local reason=tostring(rollback_ok and rollback_error or restored)
      logs.Append("error",definition.module,"option_rollback_failed","运行参数保存及恢复未确认",tostring(cause).."\n"..reason)
      return false,tostring(cause).."；运行参数恢复失败："..reason
    end
    return false,cause
  end
  M.Commit(next_snapshot)
  logs.Append("info", definition.module, "option", (require("ext.ui.options").Presentation(id,enabled)))
  return true
end
function M.ApplyOptions(snapshot)
  local runtime_options = require("ext.ui.options")
  local definitions = runtime_options.Definitions()
  for id, enabled in pairs(snapshot.options or {}) do
    local definition = definitions[id]
    -- One-shot actions require an explicit click, never a saved boot preference.
    if definition and definition.restore ~= false and not definition.session_only
        and snapshot.effective[definition.module] then
      local protected, applied, err = pcall(runtime_options.Set, id, enabled)
      if not protected or not applied then
        pcall(logs.Append,"warning",definition.module,"option_restore",
          "运行参数未恢复，请重新设置",tostring(protected and err or applied))
      end
    end
  end
  return true
end
return M
