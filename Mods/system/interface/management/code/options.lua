-- Saved on/off parameters of enabled features.
--   id = { module = "ext....", label = "…",
--          get = function(m) return m.IsEnabled() end,
--          set = function(m, v) return m.SetEnabled(v) end,
--          session_only = true,   -- never saved
--          restore = false,       -- saved, but not re-applied at start
--          invert_display = true }
-- `module` must be an enabled catalog entry; reading a page never loads a feature.
local M = {}
local definitions = {
}
function M.Definitions()
  local result = {}; for id, value in pairs(definitions) do result[id] = value end
  local menu = package.loaded["ext.ui.feature_menu"]
  if type(menu) == "table" and type(menu.OptionBindings) == "function" then
    for id, value in pairs(menu.OptionBindings()) do result[id] = value end
  end
  return result
end
-- Presentation follows the visible effect; saved values retain module semantics.
function M.Presentation(id,value)
  local definition=M.Definitions()[id]
  if not definition then return nil,false end
  local enabled=value==true
  if definition.invert_display then enabled=not enabled end
  return definition.label..(enabled and "：开"or "：关"),enabled
end
-- Selection and actual module loading belong to Lua management; failed or pending
-- loads stay unavailable here.
local function module_for(definition)
  local selection=require("ext.activation.selection")
  if selection.Pending() then return nil,"正在应用 Lua，请稍后操作" end
  if not selection.IsEffective(definition.module) then
    return nil,"请先启用对应功能"
  end
  local module=package.loaded[definition.module]
  if type(module)~="table" then return nil,"功能尚未加载，请检查 Lua 加载结果" end
  return module
end
function M.Ready(id)
  local definition=M.Definitions()[id]
  if not definition then return false end
  return module_for(definition)~=nil
end
function M.Get(id)
  local definition = M.Definitions()[id]
  if not definition then return false, false end
  local module,err=module_for(definition)
  if module==nil then return false,false,err end
  local ok, enabled = pcall(definition.get, module)
  return ok and enabled == true, ok
end
function M.Set(id, enabled)
  local definition = M.Definitions()[id]
  if not definition then return false, "未知参数" end
  local module,err=module_for(definition)
  if module==nil then return false,err end
  local ok, changed, message = pcall(definition.set, module, enabled == true)
  if not ok then return false, changed end
  if changed == false then return false, message or "模块未接受变更" end
  local value, readable = M.Get(id)
  if not readable or value ~= (enabled == true) then return false, "参数状态回读不一致" end
  return true
end
return M
